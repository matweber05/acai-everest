import { describe, expect, it } from 'vitest';
import { dueStatus, dueText, nextPaymentDate } from './receivables';

describe('nextPaymentDate', () => {
  it('usa o dia ainda neste mês quando não passou', () => expect(nextPaymentDate(20, '2026-12-18')).toBe('2026-12-20'));
  it('hoje conta como neste mês', () => expect(nextPaymentDate(18, '2026-12-18')).toBe('2026-12-18'));
  it('vai para o mês seguinte quando já passou', () => expect(nextPaymentDate(10, '2026-12-18')).toBe('2027-01-10'));
  it('em meses curtos usa o último dia', () => {
    expect(nextPaymentDate(31, '2027-02-05')).toBe('2027-02-28');
    expect(nextPaymentDate(30, '2027-01-31')).toBe('2027-02-28');
  });
});

describe('dueStatus', () => {
  const today = '2026-12-18';
  it('classifica', () => {
    expect(dueStatus('2026-12-17', today)).toBe('overdue');
    expect(dueStatus('2026-12-18', today)).toBe('today');
    expect(dueStatus('2026-12-25', today)).toBe('soon');
    expect(dueStatus('2026-12-26', today)).toBe('later');
  });
  it('texto', () => {
    expect(dueText('2026-12-18', today)).toBe('vence hoje');
    expect(dueText('2026-12-20', today)).toBe('vence em 2 dias');
    expect(dueText('2026-12-15', today)).toBe('atrasado há 3 dias');
  });
});
