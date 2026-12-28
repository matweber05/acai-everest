// Acesso ao banco (funções RPC) e à Graph API. Os segredos só existem aqui, no servidor.
import { DEFAULT_GRAPH_VERSION, toGraphMessage, type Outbound } from './meta.ts';

export interface Env {
  supabaseUrl: string; serviceKey: string; anonKey: string;
  appSecret: string; verifyToken: string; accessToken: string; phoneNumberId: string; wabaId: string;
  graphVersion: string; graphBaseUrl: string; storeId: string | null;
}

export function readEnv(get: (k: string) => string | undefined): Env {
  const v = (k: string) => get(k)?.trim() ?? '';
  return {
    supabaseUrl: v('SUPABASE_URL'), serviceKey: v('SUPABASE_SERVICE_ROLE_KEY'), anonKey: v('SUPABASE_ANON_KEY'),
    appSecret: v('META_APP_SECRET'), verifyToken: v('META_VERIFY_TOKEN'), accessToken: v('WHATSAPP_ACCESS_TOKEN'),
    phoneNumberId: v('WHATSAPP_PHONE_NUMBER_ID'), wabaId: v('WHATSAPP_BUSINESS_ACCOUNT_ID'),
    graphVersion: v('WHATSAPP_GRAPH_VERSION') || DEFAULT_GRAPH_VERSION,
    graphBaseUrl: v('WHATSAPP_GRAPH_BASE_URL') || 'https://graph.facebook.com',
    storeId: v('WHATSAPP_STORE_ID') || null,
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
    headers: { authorization: `Bearer ${env.accessToken}`, 'content-type': 'application/json' },
    signal: AbortSignal.timeout(10_000),
  });

/** Envia a fila de uma conversa. Cada mensagem é pega uma única vez no banco. */
export async function dispatch(env: Env, conversationId: string) {
  if (!env.accessToken || !env.phoneNumberId) return { sent: 0, failed: 0 };
  const queue = await rpc<Outbound[]>(env, 'wa_claim_outbox', { p_conversation: conversationId });
  let sent = 0, failed = 0;
  for (const m of queue) {
    let ok = false, waMessageId: string | null = null, error: string | null = null, retry = false;
    try {
      const res = await graph(env, `${env.phoneNumberId}/messages`, { method: 'POST', body: JSON.stringify(toGraphMessage(m)) });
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
