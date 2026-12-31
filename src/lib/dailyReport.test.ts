import { describe, expect, it } from 'vitest';
import { payoutDay, reportVariables, type ReportSale } from '../../supabase/functions/_shared/report';
import { payoutDate } from './payout';

const sale = (day: string, x: Partial<ReportSale> = {}): ReportSale => ({ channel: '99food', day, total: 10, returned_amount: 0, due_date: null, ...x });

describe('resumo diário', () => {
  it('calcula o repasse como o app, em todas as regras', () => {
    const rules = [null, { keeta: { cycle: 'weekly', weekday: 0 } }, { keeta: { cycle: 'weekly', weekday: 5 } }, { keeta: { cycle: 'delay', days: 30 } }, { keeta: { cycle: 'monthly', day: 10 } }, { keeta: { cycle: 'x' } }];
    for (const r of rules) for (let i = 0; i < 400; i++) {
      const day = new Date(Date.UTC(2026, 0, 1 + i, 12)).toISOString().slice(0, 10);
      expect(payoutDay('keeta', day, r)).toBe(payoutDate('keeta', `${day}T12:00:00-03:00`, r)!.toISOString().slice(0, 10));
    }
    expect(payoutDay('balcao', '2026-12-01')).toBeNull();
  });
  it('monta as vendas de ontem e os repasses', () => {
    expect(reportVariables({ today: '2027-01-01', rules: null, recipients: [], sales: [
      sale('2026-12-31', { total: 1200 }), sale('2026-12-31', { channel: 'balcao', total: 50.5 }),
      sale('2026-12-28', { channel: 'keeta', total: 20, returned_amount: 5 }), sale('2026-12-27', { total: 999 }),
    ] })).toEqual(['31/12', 'R$ 1.250,50 em 2 vendas', '06/01: R$ 1.215,00 (99Food R$ 1.200,00, Keeta R$ 15,00)']);
  });
  it('dia sem venda e sem repasse', () => {
    expect(reportVariables({ today: '2027-01-01', rules: null, recipients: [], sales: [] })).toEqual(['31/12', 'nenhuma venda lançada', 'nada a receber no momento']);
  });
});
