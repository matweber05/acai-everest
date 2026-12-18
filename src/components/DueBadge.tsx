import { Badge } from '@/components/ui/badge';
import { dueStatus, dueText } from '@/lib/receivables';

/** Situação de um vencimento em aberto: atrasado, vence hoje, em breve ou no prazo. */
export function DueBadge({ due }: { due: string }) {
  const s = dueStatus(due);
  const tone = s === 'overdue' ? 'danger' : s === 'today' ? 'warning' : s === 'soon' ? 'info' : 'neutral';
  return <Badge tone={tone}>{dueText(due)}</Badge>;
}
