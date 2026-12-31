import { describe, expect, it } from 'vitest';
import { receivableByChannel, type ReceivableSale } from './channelReceivables';

const sale = (x: Partial<ReceivableSale>): ReceivableSale => ({
  channel: 'keeta', sold_at: '2026-12-09T15:00:00-03:00', due_date: null, paid_at: null,
  total: 100, returned_amount: 0, received_amount: 0, ...x,
});
/** Padrão: semana seg–dom, paga na quarta seguinte. Venda de 09/12 → 16/12. */
const run = (s: ReceivableSale[], from = '2026-12-16', to = '2026-12-16') => receivableByChannel(s, from, to);

describe('receivableByChannel', () => {
  it('conta a venda de app pela data do repasse, mesmo vendida antes do período', () => {
    expect(run([sale({ paid_at: '2026-12-09T15:00:00-03:00', received_amount: 100 })])).toEqual([{ channel: 'keeta', sales: 1, payout: 100, credit: 0, total: 100 }]);
    expect(run([sale({})], '2026-12-09', '2026-12-15')).toEqual([]);
  });
  it('usa a regra da loja', () => {
    expect(receivableByChannel([sale({})], '2026-12-11', '2026-12-11', { keeta: { cycle: 'delay', days: 2 } })[0].total).toBe(100);
  });
  it('venda a prazo entra pelo vencimento, só com o saldo', () => {
    const s = sale({ channel: 'revenda', due_date: '2026-12-16', returned_amount: 10, received_amount: 30.1 });
    expect(run([s])).toEqual([{ channel: 'revenda', sales: 1, payout: 0, credit: 59.9, total: 59.9 }]);
    expect(run([{ ...s, paid_at: '2026-12-10T10:00:00-03:00' }])).toEqual([]);
  });
  it('balcão à vista não tem nada a receber', () => {
    expect(run([sale({ channel: 'balcao' })], '2026-12-01', '2026-12-31')).toEqual([]);
  });
  it('soma por canal, desconta devoluções e ordena pelo total', () => {
    const rows = run([sale({ total: 0.1 }), sale({ total: 0.2 }), sale({ channel: 'ifood', total: 50, returned_amount: 5 })]);
    expect(rows.map((r) => [r.channel, r.total])).toEqual([['ifood', 45], ['keeta', 0.3]]);
  });
});
