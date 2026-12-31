import { describe, expect, it } from 'vitest';
import { upcomingPayouts, type PayoutSale } from './payouts';

const sale = (day: string, x: Partial<PayoutSale> = {}): PayoutSale => ({ channel: '99food', sold_at: `${day}T12:00:00-03:00`, total: 10, returned_amount: 0, ...x });

describe('upcomingPayouts', () => {
  /** quinta, 31/12: a semana de 21–27/12 já foi paga na quarta 30/12 */
  const today = '2026-12-31';
  it('mostra o repasse de quarta com as vendas da semana, por canal', () => {
    const [p, ...rest] = upcomingPayouts([
      sale('2026-12-27', { total: 500 }), sale('2026-12-28', { total: 0.1 }), sale('2026-12-31', { total: 0.2 }),
      sale('2026-12-30', { channel: 'keeta', total: 20, returned_amount: 5 }), sale('2026-12-29', { channel: 'balcao' }),
    ], today);
    expect(rest).toEqual([]);
    expect(p).toEqual({ date: '2027-01-06', total: 15.3, sales: 3, soldFrom: '2026-12-28', soldTo: '2026-12-31',
      channels: [{ channel: 'keeta', sales: 1, total: 15 }, { channel: '99food', sales: 2, total: 0.3 }] });
  });
  it('separa as datas quando os apps têm regras diferentes', () => {
    const r = upcomingPayouts([sale('2026-12-28'), sale('2026-12-28', { channel: 'ifood' })], today, { ifood: { cycle: 'delay', days: 30 } });
    expect(r.map((p) => p.date)).toEqual(['2027-01-06', '2027-01-27']);
  });
  it('inclui o repasse que cai hoje', () => {
    expect(upcomingPayouts([sale('2026-12-27')], '2026-12-30')[0].date).toBe('2026-12-30');
  });
});
