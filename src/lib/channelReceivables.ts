import { APP_CHANNELS } from '@/lib/labels';
import { toCents } from '@/lib/money';
import { payoutDate } from '@/lib/payout';

export interface ReceivableSale {
  channel: string; sold_at: string; due_date: string | null; paid_at: string | null;
  total: number; returned_amount: number; received_amount: number;
}
export interface ChannelReceivable { channel: string; sales: number; payout: number; credit: number; total: number }

/** Maior distância possível entre a venda e o repasse (regra `delay` vai até 120 dias). */
export const MAX_PAYOUT_DAYS = 120;

/**
 * Quanto cada canal tem previsto para entrar entre `from` e `to` (AAAA-MM-DD, inclusive):
 *  - venda a prazo (com vencimento): saldo em aberto, quando o vencimento cai no período;
 *  - venda de aplicativo sem vencimento: valor líquido de devoluções, quando o repasse cai no período.
 * Espera só vendas confirmadas. Valores em reais.
 */
export function receivableByChannel(sales: ReceivableSale[], from: string, to: string, rules?: Record<string, unknown> | null): ChannelReceivable[] {
  const apps: readonly string[] = APP_CHANNELS;
  const map = new Map<string, { sales: number; payout: number; credit: number }>();
  for (const s of sales) {
    let date: string | null = null;
    let cents = 0;
    const credit = s.due_date != null;
    if (credit) {
      if (s.paid_at) continue;
      date = s.due_date;
      cents = toCents(s.total) - toCents(s.returned_amount) - toCents(s.received_amount);
    } else if (apps.includes(s.channel)) {
      date = payoutDate(s.channel, s.sold_at, rules)!.toISOString().slice(0, 10);
      cents = toCents(s.total) - toCents(s.returned_amount);
    }
    if (!date || date < from || date > to || cents <= 0) continue;
    const row = map.get(s.channel) ?? { sales: 0, payout: 0, credit: 0 };
    row.sales += 1;
    row[credit ? 'credit' : 'payout'] += cents;
    map.set(s.channel, row);
  }
  return [...map]
    .map(([channel, r]) => ({ channel, sales: r.sales, payout: r.payout / 100, credit: r.credit / 100, total: (r.payout + r.credit) / 100 }))
    .sort((a, b) => b.total - a.total);
}
