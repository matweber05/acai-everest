// Resumo diário para os administradores: vendas de ontem e repasses dos apps a receber.
// Sem dependências: roda no Deno (Edge Functions) e nos testes (Node).
import { safeEqual } from './meta.ts';
import { graph, rpc, type Env } from './runtime.ts';

export const TEMPLATE = { name: 'resumo_diario', language: 'pt_BR' };
/** O texto que a Meta precisa aprovar, com os exemplos que ela exige. */
export const TEMPLATE_DEFINITION = {
  ...TEMPLATE, category: 'UTILITY',
  components: [{
    type: 'BODY',
    text: 'Bom dia! Resumo do Açaí Everest.\nVendas de ontem ({{1}}): {{2}}.\nRepasses dos apps a receber: {{3}}.\nValores das vendas, sem as taxas dos apps.',
    example: { body_text: [['31/12', 'R$ 1.250,50 em 2 vendas', '06/01: R$ 1.215,00 (99Food R$ 1.200,00, Keeta R$ 15,00)']] },
  }],
};

const APPS: Record<string, string> = { ifood: 'iFood', '99food': '99Food', keeta: 'Keeta' };

export interface ReportSale { channel: string; day: string; total: number; returned_amount: number; due_date: string | null }
export interface ReportData { today: string; rules: Record<string, unknown> | null; recipients: { name: string; phone: string }[]; sales: ReportSale[] }

const DAY = 86_400_000;
const at = (iso: string) => new Date(`${iso}T12:00:00Z`);
const iso = (ms: number) => new Date(ms).toISOString().slice(0, 10);
const br = (d: string) => `${d.slice(8)}/${d.slice(5, 7)}`;
const money = (cents: number) => `R$ ${(cents / 100).toFixed(2).replace('.', ',').replace(/\B(?=(\d{3})+(?!\d))/g, '.')}`;
const net = (s: ReportSale) => Math.round(s.total * 100) - Math.round(s.returned_amount * 100);

/** Mesma regra de src/lib/payout.ts (um teste compara as duas). Padrão: semana seg–dom, paga na quarta seguinte. */
export function payoutDay(channel: string, day: string, rules?: Record<string, unknown> | null): string | null {
  if (!(channel in APPS)) return null;
  const r = (rules?.[channel] ?? {}) as { cycle?: string; weekday?: number; days?: number; day?: number };
  const int = (v: unknown, lo: number, hi: number): v is number => Number.isInteger(v) && (v as number) >= lo && (v as number) <= hi;
  const d = at(day);
  if (r.cycle === 'delay' && int(r.days, 0, 120)) return iso(d.getTime() + r.days * DAY);
  if (r.cycle === 'monthly' && int(r.day, 1, 28)) return iso(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, r.day, 12));
  const weekday = r.cycle === 'weekly' && int(r.weekday, 0, 6) ? r.weekday : 3;
  const sunday = d.getTime() + ((7 - d.getUTCDay()) % 7) * DAY;
  return iso(sunday + (weekday || 7) * DAY);
}

/** As três variáveis do modelo. A Meta não aceita quebra de linha dentro delas. */
export function reportVariables(data: ReportData): [string, string, string] {
  const yesterday = iso(at(data.today).getTime() - DAY);
  let total = 0, count = 0;
  const payouts = new Map<string, Map<string, number>>();
  for (const s of data.sales) {
    if (s.day === yesterday) { total += net(s); count++; }
    const date = s.due_date == null ? payoutDay(s.channel, s.day, data.rules) : null;
    if (!date || date < data.today || net(s) <= 0) continue;
    const channels = payouts.get(date) ?? new Map<string, number>();
    channels.set(s.channel, (channels.get(s.channel) ?? 0) + net(s));
    payouts.set(date, channels);
  }
  const list = [...payouts].sort(([a], [b]) => a.localeCompare(b)).map(([date, channels]) => {
    const rows = [...channels].sort(([, a], [, b]) => b - a);
    const sum = rows.reduce((a, [, c]) => a + c, 0);
    return `${date === data.today ? 'hoje' : br(date)}: ${money(sum)} (${rows.map(([c, v]) => `${APPS[c]} ${money(v)}`).join(', ')})`;
  });
  return [br(yesterday), count ? `${money(total)} em ${count} venda${count > 1 ? 's' : ''}` : 'nenhuma venda lançada', list.join('; ') || 'nada a receber no momento'];
}

async function send(env: Env, phone: string, variables: string[]) {
  try {
    const res = await graph(env, `${env.phoneNumberId}/messages`, { method: 'POST', body: JSON.stringify({
      messaging_product: 'whatsapp', to: phone, type: 'template',
      template: { name: TEMPLATE.name, language: { code: TEMPLATE.language }, components: [{ type: 'body', parameters: variables.map((text) => ({ type: 'text', text })) }] },
    }) });
    if (res.ok) return { status: 'sent', error: null };
    const data = await res.json().catch(() => null);
    return { status: res.status === 429 || res.status >= 500 ? 'retry' : 'failed', error: `HTTP ${res.status}${data?.error?.code ? ` · código ${data.error.code}` : ''}` };
  } catch {
    // sem resposta não sabemos se chegou: não repete, para não duplicar
    return { status: 'failed', error: 'Sem resposta da API da Meta.' };
  }
}

/** Cria o modelo na conta do WhatsApp. Repetir é inofensivo: a Meta recusa o nome repetido. */
async function createTemplate(env: Env) {
  if (!env.wabaId) return json({ message: 'A integração com a Meta não está configurada.' }, 409);
  const res = await graph(env, `${env.wabaId}/message_templates`, { method: 'POST', body: JSON.stringify(TEMPLATE_DEFINITION) });
  const data = await res.json().catch(() => null);
  return json({ ok: res.ok, status: data?.status ?? null, category: data?.category ?? null, error: res.ok ? null : `HTTP ${res.status} · ${data?.error?.code ?? '?'} · ${data?.error?.error_user_msg ?? data?.error?.message ?? ''}` });
}

/** Situação do modelo na Meta (APPROVED, PENDING, REJECTED…). Só lê. */
async function templateStatus(env: Env) {
  if (!env.wabaId) return json({ message: 'A integração com a Meta não está configurada.' }, 409);
  const res = await graph(env, `${env.wabaId}/message_templates?name=${TEMPLATE.name}&fields=name,language,status,category,rejected_reason`);
  const data = await res.json().catch(() => null);
  return json({ ok: res.ok, templates: data?.data ?? [] });
}

const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-headers': 'authorization, x-client-info, apikey, content-type', 'access-control-allow-methods': 'POST, OPTIONS' };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...CORS, 'content-type': 'application/json' } });

/** Do agendador (x-worker-secret): envia o resumo do dia. De um admin logado: manda um teste agora. */
export async function handleReport(req: Request, env: Env): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (req.method !== 'POST') return json({ message: 'Método não permitido.' }, 405);
  const secret = req.headers.get('x-worker-secret');
  const auth = req.headers.get('authorization');
  if (secret !== null ? env.workerSecret.length < 24 || !safeEqual(secret, env.workerSecret) : !auth) return json({ message: 'Não autorizado.' }, 401);
  if (!env.accessToken || !env.phoneNumberId) return json({ message: 'A integração com a Meta não está configurada.' }, 409);
  try {
    // só o dono do segredo do agendador cria o modelo (uma vez, na publicação)
    if (secret !== null && new URL(req.url).searchParams.get('action') === 'create_template') return await createTemplate(env);
    if (secret !== null && new URL(req.url).searchParams.get('action') === 'template_status') return await templateStatus(env);
    let stores: string[];
    if (secret !== null) {
      stores = (await rpc<{ store_id: string }[]>(env, 'report_pending', {})).map((s) => s.store_id);
    } else {
      const body = await req.json().catch(() => null) as { store_id?: string } | null;
      if (!body?.store_id) return json({ message: 'Pedido inválido.' }, 400);
      // a função do banco confere, com o token do usuário, se é admin da loja
      await rpc(env, 'admin_report_settings', { p_store: body.store_id }, auth!);
      stores = [body.store_id];
    }
    let sent = 0, failed = 0, error: string | null = null;
    for (const store of stores) {
      const data = await rpc<ReportData>(env, 'report_data', { p_store: store });
      const variables = reportVariables(data);
      for (const { phone } of data.recipients) {
        const key = { p_store: store, p_date: data.today, p_phone: phone };
        if (secret !== null && !await rpc<boolean>(env, 'report_claim', key)) continue;
        const r = await send(env, phone, variables);
        if (secret !== null) await rpc(env, 'report_mark', { ...key, p_status: r.status, p_error: r.error });
        if (r.status === 'sent') sent++; else { failed++; error = r.error; }
      }
    }
    return json({ sent, failed, error });
  } catch (e) {
    const err = e as { code?: string; message?: string };
    console.error('daily report failed', err.code);
    const known = ['28000', '42501'].includes(err.code ?? '');
    return json({ message: known ? err.message : 'Não foi possível enviar o resumo.' }, known ? 403 : 500);
  }
}
