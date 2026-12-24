import { Link } from 'react-router-dom';
import { CalendarClock } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useReceivables } from '@/lib/api';
import { formatBRL, formatDate } from '@/lib/format';
import { dueStatus } from '@/lib/receivables';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { DueBadge } from '@/components/DueBadge';

/** Alerta no dashboard: pagamentos de clientes vencidos, de hoje e dos próximos dias. */
export function ReceivablesAlert() {
  const { storeId } = useStore();
  const { data = [] } = useReceivables(storeId);
  const urgent = data.filter((r) => dueStatus(r.due_date) !== 'later');
  if (!urgent.length) return null;
  const sum = (st: string) => urgent.filter((r) => dueStatus(r.due_date) === st).reduce((a, r) => a + Number(r.open_amount), 0);
  const overdue = urgent.filter((r) => dueStatus(r.due_date) === 'overdue').length;
  const today = urgent.filter((r) => dueStatus(r.due_date) === 'today').length;
  return (
    <Card className={`mb-5 ${overdue ? 'border-red-300' : 'border-mango-300'}`}>
      <CardHeader title={<span className="inline-flex items-center gap-2"><CalendarClock className="h-4 w-4" />Pagamentos de clientes</span>}
        description={[overdue && `${overdue} atrasado(s) · ${formatBRL(sum('overdue'))}`, today && `${today} vence(m) hoje · ${formatBRL(sum('today'))}`,
          urgent.length - overdue - today > 0 && `${urgent.length - overdue - today} nos próximos dias · ${formatBRL(sum('soon'))}`].filter(Boolean).join('  |  ')}
        action={<Link to="/clientes" className="text-[13px] font-medium text-acai-700 hover:underline">Ver clientes</Link>} />
      <CardBody className="px-0 pb-2">
        <ul className="divide-y divide-line">
          {urgent.slice(0, 8).map((r) => (
            <li key={r.sale_id}>
              <Link to={`/vendas/${r.sale_id}`} className="flex items-center justify-between gap-3 px-5 py-2 text-sm hover:bg-surface">
                <span className="min-w-0 truncate"><span className="mr-2 font-mono text-[12.5px] font-bold text-acai-800">{r.customer_code}</span>{r.customer_trade_name || r.customer_name}
                  <span className="ml-2 text-[12px] text-ink-muted">pedido #{r.number} · {formatDate(r.due_date + 'T12:00:00')}</span></span>
                <span className="flex shrink-0 items-center gap-2"><DueBadge due={r.due_date} /><span className="font-semibold tabular">{formatBRL(r.open_amount)}</span></span>
              </Link>
            </li>
          ))}
        </ul>
        {urgent.length > 8 && <p className="px-5 pt-2 text-[12.5px] text-ink-muted">+ {urgent.length - 8} outros — veja na página de cada cliente.</p>}
      </CardBody>
    </Card>
  );
}
