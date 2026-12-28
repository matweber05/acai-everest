// Tradução entre a WhatsApp Cloud API e o CRM. Sem dependências: roda no Deno (Edge Functions) e nos testes (Node).

export const DEFAULT_GRAPH_VERSION = 'v27.0';

export interface Inbound {
  waId: string | null;      // telefone, quando a Meta envia
  userId: string | null;    // BSUID (identificador do usuário neste portfólio)
  messageId: string;
  type: string;
  text: string;
  replyId: string | null;
  profile: string | null;
  referral: Record<string, unknown> | null;
  sentAt: string | null;
  media: InboundMedia | null;
}
export interface InboundMedia { kind: 'image' | 'audio' | 'document' | 'video'; meta_id: string; mime: string | null; filename: string | null; voice: boolean; caption: string | null }

const MEDIA_KINDS = { image: 'image', audio: 'audio', document: 'document', video: 'video', sticker: 'image' } as const;
function mediaOf(m: Obj): InboundMedia | null {
  const kind = MEDIA_KINDS[m.type as keyof typeof MEDIA_KINDS];
  const d = kind ? m[m.type] as Obj | undefined : undefined;
  const id = str(d?.id, 200);
  if (!d || !id || !/^\d+$|^[\w-]+$/.test(id)) return null;
  return { kind, meta_id: id, mime: str(d.mime_type, 100)?.split(';')[0].trim() ?? null, filename: str(d.filename, 200), voice: d.voice === true, caption: str(d.caption, 1000) };
}
export interface Status { id: string; status: string; error: string | null }

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');

/** Comparação em tempo constante (para não vazar o segredo pelo tempo de resposta). */
export function safeEqual(a: string, b: string) {
  let diff = a.length ^ b.length;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ (b.charCodeAt(i % (b.length || 1)) || 0);
  return diff === 0;
}

/** Confere o cabeçalho X-Hub-Signature-256 sobre o corpo exatamente como chegou. */
export async function validSignature(rawBody: Uint8Array, header: string | null, appSecret: string) {
  if (!appSecret || !header?.startsWith('sha256=')) return false;
  const key = await crypto.subtle.importKey('raw', enc.encode(appSecret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return safeEqual(hex(await crypto.subtle.sign('HMAC', key, rawBody as BufferSource)), header.slice(7).toLowerCase());
}

type Obj = Record<string, any>; // eslint-disable-line @typescript-eslint/no-explicit-any
const list = (v: unknown): Obj[] => (Array.isArray(v) ? v.filter((x) => x && typeof x === 'object') : []);
const str = (v: unknown, max: number) => (typeof v === 'string' && v ? v.slice(0, max) : null);

const REFERRAL_KEYS = ['source_type', 'source_id', 'source_url', 'headline', 'body', 'media_type', 'ctwa_clid'];

/** Extrai só o que o CRM usa, e só do número configurado. */
export function parseWebhook(body: unknown, phoneNumberId: string): { messages: Inbound[]; statuses: Status[] } {
  const messages: Inbound[] = [];
  const statuses: Status[] = [];
  for (const entry of list((body as Obj)?.entry)) {
    for (const change of list(entry.changes)) {
      const v = change.value as Obj | undefined;
      if (change.field !== 'messages' || !v || v.metadata?.phone_number_id !== phoneNumberId) continue;
      const contacts = list(v.contacts);
      for (const m of list(v.messages)) {
        const waId = str(m.from, 20);
        const userId = str(m.from_user_id, 160);
        const id = str(m.id, 200);
        // reações e avisos do sistema não são resposta a uma pergunta
        if (!id || (!waId && !userId) || m.type === 'reaction' || m.type === 'system') continue;
        const contact = contacts.find((c) => (userId && c.user_id === userId) || (waId && c.wa_id === waId));
        const reply = m.interactive?.button_reply ?? m.interactive?.list_reply;
        const ref = m.referral as Obj | undefined;
        const seconds = Number(m.timestamp);
        messages.push({
          waId, userId, messageId: id, type: str(m.type, 30) ?? 'unknown',
          text: str(m.text?.body ?? reply?.title ?? m.button?.text, 1000) ?? '',
          replyId: str(reply?.id ?? m.button?.payload, 100),
          profile: str(contact?.profile?.name, 120),
          referral: ref ? Object.fromEntries(REFERRAL_KEYS.flatMap((k) => (str(ref[k], 500) ? [[k, str(ref[k], 500)]] : []))) : null,
          sentAt: Number.isFinite(seconds) && seconds > 0 ? new Date(seconds * 1000).toISOString() : null,
          media: mediaOf(m),
        });
      }
      for (const s of list(v.statuses)) {
        const id = str(s.id, 200);
        const status = str(s.status, 20);
        const err = list(s.errors)[0];
        if (id && status) statuses.push({ id, status, error: err ? `${err.code ?? ''} ${err.title ?? ''}`.trim() : null });
      }
    }
  }
  return { messages, statuses };
}

export interface Outbound {
  id: number;
  to: string | null;
  recipient: string | null;
  body: string;
  payload: { button?: string; options?: { id: string; title: string }[] } | null;
  template?: { name: string; language: string; components: unknown[] } | null;
  media?: OutboundMedia | null;
}
export interface OutboundMedia { kind: 'image' | 'audio' | 'document'; path: string; mime: string; filename: string; voice?: boolean; caption?: string }

/** Até 3 opções viram botões; acima disso, lista. Sem telefone, o envio usa `recipient` (BSUID).
 *  Anexo precisa do `mediaId` devolvido pelo upload na Meta. */
export function toGraphMessage(m: Outbound, mediaId?: string) {
  const base = { messaging_product: 'whatsapp', recipient_type: 'individual', ...(m.to ? { to: m.to } : { recipient: m.recipient }) };
  if (m.template) {
    const { name, language, components } = m.template;
    return { ...base, type: 'template', template: { name, language: { code: language }, ...(components.length ? { components } : {}) } };
  }
  if (m.media) {
    const { kind, filename, voice, caption } = m.media;
    const extra = kind === 'audio' ? (voice ? { voice: true } : {}) : { ...(caption ? { caption } : {}), ...(kind === 'document' ? { filename } : {}) };
    return { ...base, type: kind, [kind]: { id: mediaId, ...extra } };
  }
  const options = m.payload?.options;
  if (!options?.length) return { ...base, type: 'text', text: { preview_url: false, body: m.body.slice(0, 4096) } };
  const text = { text: m.body.slice(0, 1024) };
  const interactive = options.length <= 3 && !m.payload?.button
    ? { type: 'button', body: text, action: { buttons: options.map((o) => ({ type: 'reply', reply: { id: o.id, title: o.title.slice(0, 20) } })) } }
    : { type: 'list', body: text, action: { button: (m.payload?.button ?? 'Ver opções').slice(0, 20), sections: [{ rows: options.slice(0, 10).map((o) => ({ id: o.id, title: o.title.slice(0, 24) })) }] } };
  return { ...base, type: 'interactive', interactive };
}

export interface Template {
  name: string; language: string; category: string | null; body: string; header: string | null; footer: string | null;
  variables: { component: 'header' | 'body'; key: string }[]; supported: boolean;
}

const variablesOf = (text: string | null) => [...new Set([...(text ?? '').matchAll(/\{\{\s*([a-z0-9_]+)\s*\}\}/gi)].map((x) => x[1]))]
  .sort((a, b) => (/^\d+$/.test(a) && /^\d+$/.test(b) ? Number(a) - Number(b) : 0));

/**
 * Só os aprovados. Não são enviados por aqui (supported = false): cabeçalho com mídia,
 * botões com parte variável e modelos de autenticação.
 */
export function parseTemplates(data: unknown): Template[] {
  return list(data).filter((t) => t.status === 'APPROVED' && str(t.name, 512) && str(t.language, 20)).map((t) => {
    const parts = list(t.components);
    const part = (type: string) => parts.find((c) => c.type === type);
    const header = part('HEADER');
    const body = str(part('BODY')?.text, 1024) ?? '';
    const headerText = header?.format === 'TEXT' ? str(header.text, 60) : null;
    const dynamicButton = list(part('BUTTONS')?.buttons).some((b) =>
      (b.type === 'URL' && String(b.url).includes('{{')) || !['URL', 'QUICK_REPLY', 'PHONE_NUMBER'].includes(b.type));
    return {
      name: t.name, language: t.language, category: str(t.category, 40), body, header: headerText,
      footer: str(part('FOOTER')?.text, 60),
      variables: [
        ...variablesOf(headerText).map((key) => ({ component: 'header' as const, key })),
        ...variablesOf(body).map((key) => ({ component: 'body' as const, key })),
      ],
      supported: body !== '' && (!header || header.format === 'TEXT') && !dynamicButton && t.category !== 'AUTHENTICATION',
    };
  });
}
