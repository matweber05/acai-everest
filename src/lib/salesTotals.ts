import { toCents } from '@/lib/money';
import { payoutDate } from '@/lib/payout';

export interface TotalsSale { channel: string; sold_at: string; status: string; total: number; returned_amount: number }

/**
 * Totais das vendas filtradas na lista. Canceladas só somam quando o filtro mostra apenas canceladas.
 * `payouts`: quanto das vendas confirmadas de aplicativo cai em cada data de repasse (AAAA-MM-DD).
 */
export function salesTotals(sales: TotalsSale[], status: string, rules?: Record<string, unknown> | null) {
  let count = 0, total = 0, returned = 0;
  const payouts = new Map<string, number>();
  for (const s of sales) {
    if (s.status === 'cancelled' && status !== 'cancelled') continue;
    const net = toCents(s.total) - toCents(s.returned_amount);
    count += 1;
    total += net;
    returned += toCents(s.returned_amount);
    const date = s.status === 'confirmed' ? payoutDate(s.channel, s.sold_at, rules) : null;
    if (date) {
      const key = date.toISOString().slice(0, 10);
      payouts.set(key, (payouts.get(key) ?? 0) + net);
    }
  }
  return {
    count, total: total / 100, returned: returned / 100,
    payouts: [...payouts].sort(([a], [b]) => a.localeCompare(b)).map(([date, cents]) => ({ date, total: cents / 100 })),
  };
}
