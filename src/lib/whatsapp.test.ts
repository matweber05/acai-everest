// Adaptador da Meta (roda o mesmo código das Edge Functions).
import { createHmac } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { parseTemplates, parseWebhook, toGraphMessage, validSignature } from '../../supabase/functions/_shared/meta';
import { arrivals, isUnread, snapshot } from '../features/whatsapp/unread';
import { readEnv } from '../../supabase/functions/_shared/runtime';
import { handleWorker } from '../../supabase/functions/_shared/worker';
import { handleWebhook } from '../../supabase/functions/_shared/webhook';

const payload = (value: Record<string, unknown>, phoneId = 'PN1') => ({
  object: 'whatsapp_business_account',
  entry: [{ id: 'WABA', changes: [{ field: 'messages', value: { metadata: { phone_number_id: phoneId }, ...value } }] }],
});
const env = readEnv((k) => ({ META_APP_SECRET: 's3gredo', META_VERIFY_TOKEN: 'verifica', WHATSAPP_PHONE_NUMBER_ID: 'PN1' })[k]);
const noop = () => {};

describe('assinatura', () => {
  const raw = new TextEncoder().encode('{"a":"á"}');
  const good = `sha256=${createHmac('sha256', 's3gredo').update(raw).digest('hex')}`;
  it('aceita só o HMAC do corpo original', async () => {
    expect(await validSignature(raw, good, 's3gredo')).toBe(true);
    expect(await validSignature(new TextEncoder().encode('{"a":"a"}'), good, 's3gredo')).toBe(false);
    expect(await validSignature(raw, good, 'outro')).toBe(false);
    expect(await validSignature(raw, null, 's3gredo')).toBe(false);
  });
});

describe('webhook', () => {
  it('responde à verificação da Meta só com o token certo', async () => {
    const url = 'https://x/w?hub.mode=subscribe&hub.challenge=42&hub.verify_token=';
    const ok = await handleWebhook(new Request(`${url}verifica`), env, noop);
    expect([ok.status, await ok.text()]).toEqual([200, '42']);
    expect((await handleWebhook(new Request(`${url}errado`), env, noop)).status).toBe(403);
    expect((await handleWebhook(new Request(url), readEnv(() => undefined), noop)).status).toBe(403);
  });
  it('recusa evento sem assinatura e não aceita sem configuração', async () => {
    const req = () => new Request('https://x/w', { method: 'POST', body: '{}' });
    expect((await handleWebhook(req(), env, noop)).status).toBe(401);
    expect((await handleWebhook(req(), readEnv(() => undefined), noop)).status).toBe(503);
  });
});

describe('parseWebhook', () => {
  it('lê botão, anúncio e identificadores', () => {
    const { messages } = parseWebhook(payload({
      contacts: [{ wa_id: '5511970000001', user_id: 'BR.1', profile: { name: 'Ana' } }],
      messages: [{
        from: '5511970000001', from_user_id: 'BR.1', id: 'wamid.1', timestamp: '1798416000', type: 'interactive',
        interactive: { type: 'list_reply', list_reply: { id: 'seg:acaiteria', title: 'Açaiteria' } },
        referral: { source_type: 'ad', source_id: '123', headline: 'Oferta', intruso: 'x' },
      }],
    }), 'PN1');
    expect(messages[0]).toMatchObject({ waId: '5511970000001', userId: 'BR.1', replyId: 'seg:acaiteria', text: 'Açaiteria', profile: 'Ana' });
    expect(messages[0].referral).toEqual({ source_type: 'ad', source_id: '123', headline: 'Oferta' });
  });
  it('aceita contato sem telefone, ignora outro número e reações, e não inventa anúncio', () => {
    const m = { from_user_id: 'BR.9', id: 'wamid.2', type: 'text', text: { body: 'oi' } };
    expect(parseWebhook(payload({ messages: [m] }), 'PN1').messages[0]).toMatchObject({ waId: null, userId: 'BR.9', referral: null });
    expect(parseWebhook(payload({ messages: [m] }, 'OUTRO'), 'PN1').messages).toEqual([]);
    expect(parseWebhook(payload({ messages: [{ ...m, type: 'reaction' }] }), 'PN1').messages).toEqual([]);
    expect(parseWebhook({ entry: 'x' }, 'PN1')).toEqual({ messages: [], statuses: [] });
  });
  it('lê avisos de entrega', () => {
    const { statuses } = parseWebhook(payload({ statuses: [{ id: 'wamid.3', status: 'failed', errors: [{ code: 131047, title: 'Re-engagement' }] }] }), 'PN1');
    expect(statuses).toEqual([{ id: 'wamid.3', status: 'failed', error: '131047 Re-engagement' }]);
  });
});

describe('toGraphMessage', () => {
  const base = { id: 1, to: '5511970000001', recipient: null, body: 'Pergunta' };
  const opts = (n: number) => Array.from({ length: n }, (_, i) => ({ id: `o${i}`, title: `Opção ${i}` }));
  it('texto, botões e lista', () => {
    expect(toGraphMessage({ ...base, payload: null })).toMatchObject({ type: 'text', to: '5511970000001' });
    expect(toGraphMessage({ ...base, payload: { options: opts(2) } })).toMatchObject({ interactive: { type: 'button' } });
    expect(toGraphMessage({ ...base, payload: { button: 'Ver opções', options: opts(7) } })).toMatchObject({ interactive: { type: 'list' } });
  });
  it('sem telefone usa recipient', () => {
    const m = toGraphMessage({ ...base, to: null, recipient: 'BR.1', payload: null });
    expect(m).toMatchObject({ recipient: 'BR.1' });
    expect(m).not.toHaveProperty('to');
  });
});

describe('modelos', () => {
  const approved = (components: unknown[], extra = {}) => ({ name: 'n', language: 'pt_BR', status: 'APPROVED', category: 'UTILITY', components, ...extra });
  it('lê variáveis em ordem e ignora o que não está aprovado', () => {
    const [t, ...rest] = parseTemplates([
      approved([{ type: 'HEADER', format: 'TEXT', text: 'Oi {{nome}}' }, { type: 'BODY', text: '{{2}} e {{1}} e {{2}}' }]),
      approved([{ type: 'BODY', text: 'x' }], { status: 'PENDING' }),
    ]);
    expect(rest).toEqual([]);
    expect(t.variables).toEqual([{ component: 'header', key: 'nome' }, { component: 'body', key: '1' }, { component: 'body', key: '2' }]);
    expect(t.supported).toBe(true);
  });
  it('marca como não suportado o que precisa de mídia ou parte variável no botão', () => {
    const body = { type: 'BODY', text: 'x' };
    const flags = parseTemplates([
      approved([{ type: 'HEADER', format: 'IMAGE' }, body]),
      approved([body, { type: 'BUTTONS', buttons: [{ type: 'URL', url: 'https://x/{{1}}' }] }]),
      approved([body], { category: 'AUTHENTICATION' }),
    ]).map((t) => t.supported);
    expect(flags).toEqual([false, false, false]);
  });
  it('monta o envio do modelo', () => {
    expect(toGraphMessage({ id: 1, to: '55', recipient: null, body: '', payload: null, template: { name: 'n', language: 'pt_BR', components: [] } }))
      .toMatchObject({ type: 'template', template: { name: 'n', language: { code: 'pt_BR' } } });
  });
});

describe('anexos', () => {
  const base = { id: 1, to: '5511999990000', recipient: null, body: '', payload: null };
  it('lê áudio, documento e legenda recebidos', () => {
    const { messages } = parseWebhook(payload({ messages: [
      { from: '5511999990000', id: 'a', type: 'audio', audio: { id: '111', mime_type: 'audio/ogg; codecs=opus', voice: true } },
      { from: '5511999990000', id: 'b', type: 'document', document: { id: '222', mime_type: 'application/pdf', filename: 'pedido.pdf', caption: 'meu pedido' } },
      { from: '5511999990000', id: 'c', type: 'text', text: { body: 'oi' } },
    ] }), 'PN1');
    expect(messages.map((m) => m.media)).toEqual([
      { kind: 'audio', meta_id: '111', mime: 'audio/ogg', filename: null, voice: true, caption: null },
      { kind: 'document', meta_id: '222', mime: 'application/pdf', filename: 'pedido.pdf', voice: false, caption: 'meu pedido' },
      null,
    ]);
  });
  it('monta mensagem de voz e documento', () => {
    const media = { path: 'p', filename: 'catalogo.pdf' };
    expect(toGraphMessage({ ...base, media: { ...media, kind: 'audio', mime: 'audio/ogg', voice: true } }, 'M1')).toMatchObject({ type: 'audio', audio: { id: 'M1', voice: true } });
    expect(toGraphMessage({ ...base, media: { ...media, kind: 'document', mime: 'application/pdf', caption: 'Segue' } }, 'M2'))
      .toMatchObject({ type: 'document', document: { id: 'M2', caption: 'Segue', filename: 'catalogo.pdf' } });
  });
});

describe('não lidas', () => {
  const row = (id: string, last: string | null, is_test = false) => ({ id, is_test, last_inbound_at: last });
  it('avisa só o que chegou depois da leitura anterior', () => {
    const first = [row('a', '2026-12-28T10:00:00+00:00'), row('b', null)];
    expect(arrivals(undefined, first)).toEqual([]);
    const next = [row('a', '2026-12-28T10:00:00+00:00'), row('b', '2026-12-28T10:05:00+00:00'), row('c', '2026-12-28T10:06:00+00:00'), row('t', '2026-12-28T10:07:00+00:00', true)];
    expect(arrivals(snapshot(first), next).map((c) => c.id)).toEqual(['b', 'c']);
  });
  it('não lida é a mensagem mais nova que a última vista', () => {
    const c = row('a', '2026-12-28T10:00:00.5+00:00');
    expect(isUnread(c, null)).toBe(false);
    expect(isUnread(c, {})).toBe(true);
    expect(isUnread(c, { a: c.last_inbound_at! })).toBe(false);
    expect(isUnread(c, { a: '2026-12-28T09:00:00+00:00' })).toBe(true);
  });
});

describe('agendador de follow-up', () => {
  const call = (secret: string, header?: string, method = 'POST') => handleWorker(
    new Request('https://x/worker', { method, headers: header ? { 'x-worker-secret': header } : {} }),
    readEnv((k) => ({ FOLLOWUP_WORKER_SECRET: secret })[k]));
  const secret = 'um-segredo-bem-longo-de-teste-0001';
  it('só atende com o segredo certo', async () => {
    expect((await call('', 'x')).status).toBe(503);
    expect((await call('curto', 'curto')).status).toBe(503);
    expect((await call(secret)).status).toBe(401);
    expect((await call(secret, `${secret}x`)).status).toBe(401);
    expect((await call(secret, secret, 'GET')).status).toBe(405);
  });
});
