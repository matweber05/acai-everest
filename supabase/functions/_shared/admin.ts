import { parseTemplates, type InboundMedia } from './meta.ts';
import { dispatch, fetchMedia, graph, rpc, type Env } from './runtime.ts';

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-headers': 'authorization, x-client-info, apikey, content-type',
  'access-control-allow-methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...CORS, 'content-type': 'application/json' } });

interface Check { label: string; ok: boolean; detail?: string }

/** Confere variáveis, número e inscrição do webhook. Nunca devolve valores de segredos. */
export async function checkConnection(env: Env) {
  const checks: Check[] = ([
    ['META_APP_SECRET', env.appSecret], ['META_VERIFY_TOKEN', env.verifyToken], ['WHATSAPP_ACCESS_TOKEN', env.accessToken],
    ['WHATSAPP_PHONE_NUMBER_ID', env.phoneNumberId], ['WHATSAPP_BUSINESS_ACCOUNT_ID', env.wabaId],
  ] as const).map(([label, v]) => ({ label, ok: v !== '', detail: v !== '' ? 'definida' : 'não definida' }));

  if (env.accessToken && env.phoneNumberId) {
    try {
      const res = await graph(env, `${env.phoneNumberId}?fields=display_phone_number,verified_name,platform_type,code_verification_status,quality_rating`);
      const d = await res.json().catch(() => null);
      checks.push({ label: 'Token e número na Graph API', ok: res.ok, detail: res.ok ? `${d?.display_phone_number ?? ''} ${d?.verified_name ?? ''}`.trim() : `HTTP ${res.status} · código ${d?.error?.code ?? '?'}` });
      if (res.ok) checks.push({ label: 'Número registrado na Cloud API', ok: d?.platform_type === 'CLOUD_API', detail: d?.platform_type ?? 'não informado' });
      if (env.wabaId) {
        const numbers = await graph(env, `${env.wabaId}/phone_numbers?fields=id&limit=100`);
        const n = await numbers.json().catch(() => null);
        checks.push({ label: 'Número pertence à conta (WABA)', ok: numbers.ok && !!n?.data?.some((x: { id: string }) => x.id === env.phoneNumberId) });
        const apps = await graph(env, `${env.wabaId}/subscribed_apps`);
        const a = await apps.json().catch(() => null);
        checks.push({ label: 'App inscrito nos webhooks da conta', ok: apps.ok && (a?.data?.length ?? 0) > 0 });
      }
    } catch {
      checks.push({ label: 'Token e número na Graph API', ok: false, detail: 'Sem resposta da Meta.' });
    }
  }
  const ok = checks.every((c) => c.ok);
  return { ok, checks };
}

export async function handleAdmin(req: Request, env: Env): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ message: 'Método não permitido.' }, 405);
  const auth = req.headers.get('authorization');
  if (!auth) return json({ message: 'Sessão expirada. Faça login novamente.' }, 401);
  const body = await req.json().catch(() => null) as { action?: string; store_id?: string; conversation_id?: string; message_id?: number } | null;
  if (!body?.store_id) return json({ message: 'Pedido inválido.' }, 400);
  try {
    if (body.action === 'dispatch' && body.conversation_id) {
      // a própria função do banco confere, com o token do usuário, se é admin da loja da conversa
      await rpc(env, 'admin_wa_conversation', { p_store: body.store_id, p_id: body.conversation_id }, auth);
      if (!env.accessToken || !env.phoneNumberId) return json({ message: 'A integração com a Meta não está configurada.' }, 409);
      return json(await dispatch(env, body.conversation_id));
    }
    if (body.action === 'fetch_media' && body.conversation_id && body.message_id) {
      const d = await rpc<{ messages: { id: number; direction: string; wa_message_id: string; media: InboundMedia | null }[] }>(env, 'admin_wa_conversation', { p_store: body.store_id, p_id: body.conversation_id }, auth);
      const m = d.messages.find((x) => x.id === body.message_id && x.direction === 'in');
      if (!m?.media?.meta_id) return json({ message: 'Anexo não encontrado.' }, 404);
      const ok = await fetchMedia(env, m.wa_message_id, { store_id: body.store_id, conversation_id: body.conversation_id }, m.media);
      return ok ? json({ ok }) : json({ message: 'Não foi possível baixar o arquivo da Meta.' }, 502);
    }
    if (body.action === 'check' || body.action === 'templates') {
      await rpc(env, 'admin_wa_templates', { p_store: body.store_id }, auth);
      if (await rpc<string>(env, 'wa_store', { p_store: env.storeId }) !== body.store_id) {
        return json({ message: 'O número do WhatsApp está ligado a outra loja.' }, 409);
      }
      if (body.action === 'templates') {
        if (!env.accessToken || !env.wabaId) return json({ message: 'A integração com a Meta não está configurada.' }, 409);
        const all: unknown[] = [];
        let after = '';
        // até 1000 modelos; o endereço da próxima página é montado aqui, com o token só no cabeçalho
        for (let page = 0; page < 10; page++) {
          const res = await graph(env, `${env.wabaId}/message_templates?status=APPROVED&limit=100&fields=name,language,status,category,components${after && `&after=${encodeURIComponent(after)}`}`);
          const d = await res.json().catch(() => null);
          if (!res.ok || !Array.isArray(d?.data)) return json({ message: `A Meta não devolveu os modelos (HTTP ${res.status}).` }, 502);
          all.push(...d.data);
          after = d.paging?.next ? d.paging.cursors?.after ?? '' : '';
          if (!after) break;
        }
        return json({ count: await rpc<number>(env, 'wa_save_templates', { p_store: env.storeId, p_items: parseTemplates(all) }) });
      }
      const result = await checkConnection(env);
      await rpc(env, 'wa_record_check', { p_store: env.storeId, p_ok: result.ok,
        p_detail: result.ok ? 'Tudo certo.' : result.checks.filter((c) => !c.ok).map((c) => c.label).join(', ') });
      return json(result);
    }
    return json({ message: 'Ação desconhecida.' }, 400);
  } catch (e) {
    const err = e as { status?: number; code?: string; message?: string };
    console.error('whatsapp admin failed', body.action, err.code);
    // mensagens de regra (P0001, 42501…) já vêm em português do banco
    const known = ['P0001', 'P0002', '22023', '28000', '42501'].includes(err.code ?? '');
    return json({ message: known ? err.message : 'Não foi possível concluir a operação.' }, known ? 403 : 500);
  }
}
