import { APP_CHANNELS } from '@/lib/labels';
import { toCents } from '@/lib/money';
import { payoutDate } from '@/lib/payout';

export interface PayoutSale { channel: string; sold_at: string; total: number; returned_amount: number }
export interface Payout {
  /** data do repasse, AAAA-MM-DD */
  date: string;
  total: number;
  sales: number;
  /** primeiro e último dia de venda que compõem o repasse */
  soldFrom: string;
  soldTo: string;
  channels: { channel: string; sales: number; total: number }[];
}

const civil = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Sao_Paulo', year: 'numeric', month: '2-digit', day: '2-digit' });

/**
 * Repasses dos apps previstos de `today` em diante, por data. Espera vendas confirmadas e sem vencimento.
 * O valor é o das vendas menos devoluções; taxas do app não são descontadas.
 */
export function upcomingPayouts(sales: PayoutSale[], today: string, rules?: Record<string, unknown> | null): Payout[] {
  const apps: readonly string[] = APP_CHANNELS;
  const map = new Map<string, { soldFrom: string; soldTo: string; channels: Map<string, { sales: number; cents: number }> }>();
  for (const s of sales) {
    const cents = toCents(s.total) - toCents(s.returned_amount);
    if (!apps.includes(s.channel) || cents <= 0) continue;
    const date = payoutDate(s.channel, s.sold_at, rules)!.toISOString().slice(0, 10);
    if (date < today) continue;
    const sold = civil.format(new Date(s.sold_at));
    const p = map.get(date) ?? { soldFrom: sold, soldTo: sold, channels: new Map() };
    if (sold < p.soldFrom) p.soldFrom = sold;
    if (sold > p.soldTo) p.soldTo = sold;
    const c = p.channels.get(s.channel) ?? { sales: 0, cents: 0 };
    p.channels.set(s.channel, { sales: c.sales + 1, cents: c.cents + cents });
    map.set(date, p);
  }
  return [...map].sort(([a], [b]) => a.localeCompare(b)).map(([date, p]) => {
    const list = [...p.channels].sort(([, a], [, b]) => b.cents - a.cents);
    return {
      date, soldFrom: p.soldFrom, soldTo: p.soldTo,
      total: list.reduce((a, [, c]) => a + c.cents, 0) / 100,
      sales: list.reduce((a, [, c]) => a + c.sales, 0),
      channels: list.map(([channel, c]) => ({ channel, sales: c.sales, total: c.cents / 100 })),
    };
  });
}

