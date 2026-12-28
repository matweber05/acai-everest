// Acesso ao banco (funções RPC) e à Graph API. Os segredos só existem aqui, no servidor.
import { DEFAULT_GRAPH_VERSION, toGraphMessage, type InboundMedia, type Outbound, type OutboundMedia } from './meta.ts';

export interface Env {
  supabaseUrl: string; serviceKey: string; anonKey: string;
  appSecret: string; verifyToken: string; accessToken: string; phoneNumberId: string; wabaId: string;
  graphVersion: string; graphBaseUrl: string; storeId: string | null; workerSecret: string;
}

export function readEnv(get: (k: string) => string | undefined): Env {
  const v = (k: string) => get(k)?.trim() ?? '';
  return {
    supabaseUrl: v('SUPABASE_URL'), serviceKey: v('SUPABASE_SERVICE_ROLE_KEY'), anonKey: v('SUPABASE_ANON_KEY'),
    appSecret: v('META_APP_SECRET'), verifyToken: v('META_VERIFY_TOKEN'), accessToken: v('WHATSAPP_ACCESS_TOKEN'),
    phoneNumberId: v('WHATSAPP_PHONE_NUMBER_ID'), wabaId: v('WHATSAPP_BUSINESS_ACCOUNT_ID'),
    graphVersion: v('WHATSAPP_GRAPH_VERSION') || DEFAULT_GRAPH_VERSION,
    graphBaseUrl: v('WHATSAPP_GRAPH_BASE_URL') || 'https://graph.facebook.com',
    storeId: v('WHATSAPP_STORE_ID') || null, workerSecret: v('FOLLOWUP_WORKER_SECRET'),
  };
}

export class RpcError extends Error {
  constructor(public status: number, public code: string, message: string) { super(message); }
}

/** Sem `userToken`, chama como service_role. */
export async function rpc<T = unknown>(env: Env, fn: string, args: Record<string, unknown>, userToken?: string): Promise<T> {
  const res = await fetch(`${env.supabaseUrl}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      apikey: userToken ? env.anonKey : env.serviceKey,
      authorization: userToken ?? `Bearer ${env.serviceKey}`,
    },
    body: JSON.stringify(args),
  });
  const text = await res.text();
  const data = text ? JSON.parse(text) : null;
  if (!res.ok) throw new RpcError(res.status, data?.code ?? '', data?.message ?? `HTTP ${res.status}`);
  return data as T;
}

export const graph = (env: Env, path: string, init: RequestInit = {}) =>
  fetch(`${env.graphBaseUrl}/${env.graphVersion}/${path}`, {
    ...init,
    // em upload (FormData) o fetch monta o content-type sozinho
    headers: { authorization: `Bearer ${env.accessToken}`, ...(init.body instanceof FormData ? {} : { 'content-type': 'application/json' }) },
    signal: init.signal ?? AbortSignal.timeout(10_000),
  });

export const MEDIA_BUCKET = 'whatsapp-media';
const MEDIA_MAX = 16 * 1024 * 1024;
const storage = (env: Env, path: string, init: RequestInit = {}) =>
  fetch(`${env.supabaseUrl}/storage/v1/object/${MEDIA_BUCKET}/${path.split('/').map(encodeURIComponent).join('/')}`, {
    ...init,
    headers: { apikey: env.serviceKey, authorization: `Bearer ${env.serviceKey}`, ...init.headers },
    signal: AbortSignal.timeout(30_000),
  });

/** Sobe o arquivo para a Meta. Nada foi enviado ao contato ainda, então repetir é seguro. */
async function uploadMedia(env: Env, media: OutboundMedia): Promise<{ id: string } | { error: string; retry: boolean }> {
  try {
    const file = await storage(env, media.path);
    if (!file.ok) return { error: `Arquivo indisponível (HTTP ${file.status}).`, retry: file.status >= 500 };
    const form = new FormData();
    form.set('messaging_product', 'whatsapp');
    form.set('type', media.mime);
    form.set('file', new Blob([await file.arrayBuffer()], { type: media.mime }), media.filename);
    const res = await graph(env, `${env.phoneNumberId}/media`, { method: 'POST', body: form, signal: AbortSignal.timeout(30_000) });
    const data = await res.json().catch(() => null);
    if (res.ok && data?.id) return { id: data.id };
    return { error: `A Meta recusou o arquivo (HTTP ${res.status}${data?.error?.code ? ` · código ${data.error.code}` : ''}).`, retry: res.status === 429 || res.status >= 500 };
  } catch {
    return { error: 'Não foi possível enviar o arquivo à Meta.', retry: true };
  }
}

/** Baixa um anexo recebido e guarda no bucket privado. A Meta só mantém o arquivo por 7 dias. */
export async function fetchMedia(env: Env, waMessageId: string, target: { store_id: string; conversation_id: string }, media: InboundMedia) {
  if (!env.accessToken) return false;
  const info = await graph(env, `${media.meta_id}?phone_number_id=${encodeURIComponent(env.phoneNumberId)}`);
  const d = await info.json().catch(() => null);
  if (!info.ok || !d?.url) return false;
  if (Number(d.file_size) > MEDIA_MAX) {
    await rpc(env, 'wa_set_media', { p_wa_message_id: waMessageId, p_media: { too_large: true } });
    return false;
  }
  const file = await fetch(d.url, { headers: { authorization: `Bearer ${env.accessToken}` }, signal: AbortSignal.timeout(30_000) });
  if (!file.ok) return false;
  const bytes = await file.arrayBuffer();
  if (bytes.byteLength > MEDIA_MAX) return false;
  const mime = String(d.mime_type ?? media.mime ?? 'application/octet-stream').split(';')[0].trim();
  // o navegador não deve interpretar o que um desconhecido mandou como página
  const safe = /^(image\/(jpeg|png|webp)|audio\/[\w.+-]+|video\/(mp4|3gpp)|application\/pdf)$/.test(mime) ? mime : 'application/octet-stream';
  const path = `${target.store_id}/${target.conversation_id}/in-${media.meta_id}`;
  const up = await storage(env, path, { method: 'POST', headers: { 'content-type': safe, 'x-upsert': 'true' }, body: bytes });
  if (!up.ok) return false;
  await rpc(env, 'wa_set_media', { p_wa_message_id: waMessageId, p_media: { path, mime, size: bytes.byteLength } });
  return true;
}

/** Envia a fila de uma conversa. Cada mensagem é pega uma única vez no banco. */
export async function dispatch(env: Env, conversationId: string) {
  if (!env.accessToken || !env.phoneNumberId) return { sent: 0, failed: 0 };
  const queue = await rpc<Outbound[]>(env, 'wa_claim_outbox', { p_conversation: conversationId });
  let sent = 0, failed = 0;
  for (const m of queue) {
    let ok = false, waMessageId: string | null = null, error: string | null = null, retry = false;
    let mediaId: string | undefined;
    if (m.media) {
      const up = await uploadMedia(env, m.media);
      if ('error' in up) {
        await rpc(env, 'wa_mark_sent', { p_message: m.id, p_ok: false, p_wa_message_id: null, p_error: up.error, p_retry: up.retry });
        failed++; console.error('whatsapp upload failed', m.id, up.error);
        continue;
      }
      mediaId = up.id;
    }
    try {
      const res = await graph(env, `${env.phoneNumberId}/messages`, { method: 'POST', body: JSON.stringify(toGraphMessage(m, mediaId)) });
      const data = await res.json().catch(() => null);
      ok = res.ok;
      waMessageId = data?.messages?.[0]?.id ?? null;
      if (!ok) {
        // só o código e o título da Meta: nada de token ou texto do cliente no registro
        error = `HTTP ${res.status}${data?.error?.code ? ` · código ${data.error.code}` : ''}${data?.error?.type ? ` · ${data.error.type}` : ''}`;
        retry = res.status === 429 || res.status >= 500;
      }
    } catch {
      // sem resposta não sabemos se chegou: não reenvia sozinho, para não duplicar
      error = 'Sem resposta da API da Meta.';
    }
    await rpc(env, 'wa_mark_sent', { p_message: m.id, p_ok: ok, p_wa_message_id: waMessageId, p_error: error, p_retry: retry });
    if (ok) sent++; else { failed++; console.error('whatsapp send failed', m.id, error); }
  }
  return { sent, failed };
}
