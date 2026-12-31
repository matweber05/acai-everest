import { describe, expect, it } from 'vitest';
import { salesTotals, type TotalsSale } from './salesTotals';

const sale = (x: Partial<TotalsSale>): TotalsSale => ({ channel: '99food', sold_at: '2026-12-28T12:00:00-03:00', status: 'confirmed', total: 10, returned_amount: 0, ...x });

describe('salesTotals', () => {
  it('soma sem canceladas, desconta devoluções e separa por data de repasse', () => {
    const t = salesTotals([
      sale({ total: 0.1 }), sale({ total: 0.2 }), sale({ sold_at: '2026-12-27T23:00:00-03:00', returned_amount: 4 }),
      sale({ channel: 'balcao', total: 5 }), sale({ status: 'cancelled', total: 99 }),
    ], '');
    expect(t).toEqual({ count: 4, total: 11.3, returned: 4, payouts: [{ date: '2026-12-30', total: 6 }, { date: '2027-01-06', total: 0.3 }] });
  });
  it('soma as canceladas quando o filtro é só de canceladas', () => {
    expect(salesTotals([sale({ status: 'cancelled' })], 'cancelled')).toEqual({ count: 1, total: 10, returned: 0, payouts: [] });
  });
});
