import { addDaysISO, todayISO } from './format';

export type DueStatus = 'overdue' | 'today' | 'soon' | 'later';
/** Dias de antecedência para o aviso "vence em breve". */
export const DUE_SOON_DAYS = 7;

export function dueStatus(due: string, today = todayISO()): DueStatus {
  if (due < today) return 'overdue';
  if (due === today) return 'today';
  return due <= addDaysISO(today, DUE_SOON_DAYS) ? 'soon' : 'later';
}

/** Dias entre hoje e o vencimento (negativo = atrasado). */
export function daysUntil(due: string, today = todayISO()) {
  const a = Date.parse(`${due}T00:00:00Z`), b = Date.parse(`${today}T00:00:00Z`);
  return Math.round((a - b) / 86_400_000);
}

export function dueText(due: string, today = todayISO()) {
  const d = daysUntil(due, today);
  if (d === 0) return 'vence hoje';
  if (d === 1) return 'vence amanhã';
  if (d > 1) return `vence em ${d} dias`;
  return d === -1 ? 'venceu ontem' : `atrasado há ${-d} dias`;
}

/** Próxima data (>= `from`) em que cai o "dia X" do mês; em meses curtos usa o último dia. */
export function nextPaymentDate(day: number, from = todayISO()) {
  const [y, m, d] = from.split('-').map(Number);
  const pick = (yy: number, mm: number) => {
    const last = new Date(Date.UTC(yy, mm, 0)).getUTCDate();
    return `${yy}-${String(mm).padStart(2, '0')}-${String(Math.min(day, last)).padStart(2, '0')}`;
  };
  const thisMonth = pick(y, m);
  if (thisMonth >= from && d <= 31) return thisMonth;
  return m === 12 ? pick(y + 1, 1) : pick(y, m + 1);
}
