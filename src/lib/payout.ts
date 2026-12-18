import { STORE_TZ } from '@/lib/format';
import { isAppChannel } from '@/lib/labels';

/**
 * Regra de repasse de um canal de aplicativo (configurável por loja em Configurações → Repasses).
 *  - weekly:  vendas de segunda a domingo; o repasse cai no `weekday` (0=dom … 3=qua … 6=sáb) da semana seguinte.
 *  - delay:   `days` dias corridos após a venda.
 *  - monthly: dia `day` (1–28) do mês seguinte ao da venda.
 */
export type PayoutRule =
  | { cycle: 'weekly'; weekday: number }
  | { cycle: 'delay'; days: number }
  | { cycle: 'monthly'; day: number };
export type PayoutRules = Record<string, PayoutRule>;

/** Padrão quando a loja ainda não configurou o canal. iFood e 99Food variam conforme o plano contratado. */
export const DEFAULT_PAYOUT_RULE: PayoutRule = { cycle: 'weekly', weekday: 3 };

export const WEEKDAY_NAME = ['domingo', 'segunda-feira', 'terça-feira', 'quarta-feira', 'quinta-feira', 'sexta-feira', 'sábado'];

export function isValidRule(r: unknown): r is PayoutRule {
  if (!r || typeof r !== 'object') return false;
  const x = r as Record<string, unknown>;
  const int = (v: unknown, lo: number, hi: number) => Number.isInteger(v) && (v as number) >= lo && (v as number) <= hi;
  return (x.cycle === 'weekly' && int(x.weekday, 0, 6)) || (x.cycle === 'delay' && int(x.days, 0, 120)) || (x.cycle === 'monthly' && int(x.day, 1, 28));
}

/** Regra efetiva do canal: a salva pela loja (se válida) ou o padrão. Só canais de aplicativo têm repasse. */
export function ruleFor(channel: string, stored?: Record<string, unknown> | null): PayoutRule | null {
  if (!isAppChannel(channel)) return null;
  const s = stored?.[channel];
  return isValidRule(s) ? s : DEFAULT_PAYOUT_RULE;
}

export function describeRule(r: PayoutRule): string {
  if (r.cycle === 'weekly') return `vendas de segunda a domingo, repasse na ${WEEKDAY_NAME[r.weekday]} da semana seguinte.`;
  if (r.cycle === 'delay') return r.days === 0 ? 'repasse no mesmo dia da venda.' : `repasse ${r.days} dia(s) após a venda.`;
  return `vendas do mês, repasse no dia ${r.day} do mês seguinte.`;
}

/** Data civil de um instante no fuso da loja. */
function civilDate(d: Date): { y: number; m: number; d: number } {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat('en-CA', { timeZone: STORE_TZ, year: 'numeric', month: '2-digit', day: '2-digit' })
      .formatToParts(d).map((x) => [x.type, x.value]),
  );
  return { y: +p.year, m: +p.month, d: +p.day };
}

/**
 * Data prevista do repasse (meio-dia UTC do dia civil, p/ evitar virada de fuso) ou null se o canal não tem repasse.
 * `stored` = stores.payout_rules da loja.
 */
export function payoutDate(channel: string, soldAt: string | Date, stored?: Record<string, unknown> | null): Date | null {
  const rule = ruleFor(channel, stored);
  if (!rule) return null;
  const c = civilDate(typeof soldAt === 'string' ? new Date(soldAt) : soldAt);
  const DAY = 86_400_000;
  if (rule.cycle === 'delay') return new Date(Date.UTC(c.y, c.m - 1, c.d + rule.days, 12));
  if (rule.cycle === 'monthly') return new Date(Date.UTC(c.y, c.m, rule.day, 12));
  const dow = new Date(Date.UTC(c.y, c.m - 1, c.d, 12)).getUTCDay();
  const weekEnd = Date.UTC(c.y, c.m - 1, c.d + ((7 - dow) % 7), 12); // domingo fecha a semana
  const daysAfter = (rule.weekday % 7 || 7); // 1..7 dias após o domingo
  return new Date(weekEnd + daysAfter * DAY);
}

const fmt = new Intl.DateTimeFormat('pt-BR', { timeZone: 'UTC', weekday: 'long', day: '2-digit', month: '2-digit', year: 'numeric' });
const fmtShort = new Intl.DateTimeFormat('pt-BR', { timeZone: 'UTC', weekday: 'short', day: '2-digit', month: '2-digit' });
export const formatPayout = (d: Date) => fmt.format(d);
export const formatPayoutShort = (d: Date) => fmtShort.format(d).replace('.', '');
