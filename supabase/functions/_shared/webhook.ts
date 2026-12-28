import { parseWebhook, safeEqual, validSignature } from './meta.ts';
import { dispatch, fetchMedia, rpc, type Env } from './runtime.ts';

const MAX_BODY = 512 * 1024;

/** `background` deixa o envio terminar depois de a Meta receber o 200. */
export async function handleWebhook(req: Request, env: Env, background: (p: Promise<unknown>) => void): Promise<Response> {
  if (req.method === 'GET') {
    const q = new URL(req.url).searchParams;
    const ok = env.verifyToken !== '' && q.get('hub.mode') === 'subscribe' && safeEqual(q.get('hub.verify_token') ?? '', env.verifyToken);
    return ok ? new Response(q.get('hub.challenge') ?? '', { status: 200, headers: { 'content-type': 'text/plain' } })
              : new Response('Forbidden', { status: 403 });
  }
  if (req.method !== 'POST') return new Response('Method not allowed', { status: 405 });
  if (!env.appSecret || !env.phoneNumberId) return new Response('Integração não configurada.', { status: 503 });
  if (Number(req.headers.get('content-length') ?? 0) > MAX_BODY) return new Response('Payload too large', { status: 413 });
  const raw = new Uint8Array(await req.arrayBuffer());
  if (raw.byteLength > MAX_BODY) return new Response('Payload too large', { status: 413 });
  if (!(await validSignature(raw, req.headers.get('x-hub-signature-256'), env.appSecret))) return new Response('Unauthorized', { status: 401 });

  let body: unknown;
  try { body = JSON.parse(new TextDecoder().decode(raw)); } catch { return new Response('Bad request', { status: 400 }); }
  const { messages, statuses } = parseWebhook(body, env.phoneNumberId);

  const conversations = new Set<string>();
  let failed = false;
  const downloads: (() => Promise<unknown>)[] = [];
  for (const m of messages) {
    try {
      const r = await rpc<{ conversation_id: string | null }>(env, 'wa_ingest', {
        p_store: env.storeId, p_wa_id: m.waId, p_user_id: m.userId, p_message_id: m.messageId, p_type: m.type, p_text: m.text,
        p_reply_id: m.replyId, p_profile: m.profile, p_referral: m.referral, p_sent_at: m.sentAt,
      });
      if (r.conversation_id) conversations.add(r.conversation_id);
      if (m.media) {
        const media = m.media;
        const target = await rpc<{ store_id: string; conversation_id: string; media: { path?: string } } | null>(env, 'wa_set_media', { p_wa_message_id: m.messageId, p_media: media });
        if (target && !target.media.path) downloads.push(() => fetchMedia(env, m.messageId, target, media));
      }
    } catch (e) {
      // 22023 = mensagem que o banco recusa: repetir não adianta
      const code = (e as { code?: string }).code;
      console.error('whatsapp ingest failed', m.messageId, code);
      if (code !== '22023') failed = true;
    }
  }
  for (const s of statuses) {
    await rpc(env, 'wa_mark_status', { p_wa_message_id: s.id, p_status: s.status, p_error: s.error })
      .catch((e) => console.error('whatsapp status failed', s.id, e.code));
  }
  if (conversations.size || downloads.length) {
    background((async () => {
      for (const download of downloads) await download().catch((e) => console.error('whatsapp media failed', e.code ?? e.name));
      for (const id of conversations) await dispatch(env, id).catch((e) => console.error('whatsapp dispatch failed', id, e.code));
    })());
  }
  // 500 faz a Meta reenviar; o que já foi processado é ignorado pelo id da mensagem
  return failed ? new Response('Retry', { status: 500 }) : new Response('OK', { status: 200 });
}
