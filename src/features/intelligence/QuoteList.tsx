import { useState } from 'react';
import { toast } from 'sonner';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Select } from '@/components/ui/form';
import { QUOTE_STATUS, useIntelFn, type Quote, type QuoteStatus } from './data';
import { QuoteDialog } from './QuoteDialog';

export function QuoteList({ storeId, quotes, showCustomer }: { storeId: string; quotes: Quote[]; showCustomer?: boolean }) {
  const fn = useIntelFn();
  const setStatus = useRpc<Record<string, unknown>>(fn('quote_status'));
  const [editing, setEditing] = useState<Quote | null>(null);

  const change = (id: string, status: string) => setStatus.mutateAsync({ p_store: storeId, p_id: id, p_status: status })
    .then(() => toast.success('Orçamento atualizado')).catch((e) => toast.error(errorMessage(e)));

  return (
    <>
      <ul className="divide-y divide-line">
        {quotes.map((q) => (
          <li key={q.id} className="flex flex-col gap-2 py-3 text-sm sm:flex-row sm:items-center sm:justify-between">
            <div className="min-w-0">
              <div className="flex flex-wrap items-center gap-2">
                <b>#{q.number}</b>{showCustomer && <span className="font-medium">{q.customer_name}</span>}
                <b className="tabular">{formatBRL(q.amount)}</b>
                <Badge tone={QUOTE_STATUS[q.status].tone}>{QUOTE_STATUS[q.status].label}</Badge>
              </div>
              <div className="text-[12.5px] text-ink-muted">
                Enviado em {formatDate(q.sent_on)}{q.valid_until && ` · válido até ${formatDate(q.valid_until)}`}{q.created_by_name && ` · ${q.created_by_name}`}
              </div>
              {q.notes && <div className="text-[12.5px] text-ink-muted">{q.notes}</div>}
            </div>
            {(q.status === 'open' || q.status === 'answered') && (
              <div className="flex shrink-0 gap-2">
                {q.status === 'open' && <Button size="sm" variant="secondary" onClick={() => setEditing(q)}>Editar</Button>}
                <Select aria-label={`Situação do orçamento ${q.number}`} className="h-9 w-44 text-sm" value="" disabled={setStatus.isPending}
                  onChange={(e) => { if (e.target.value) void change(q.id, e.target.value); }}>
                  <option value="">Marcar como…</option>
                  {(Object.keys(QUOTE_STATUS) as QuoteStatus[]).filter((s) => s !== 'open' && s !== q.status)
                    .map((s) => <option key={s} value={s}>{QUOTE_STATUS[s].label}</option>)}
                </Select>
              </div>
            )}
          </li>
        ))}
      </ul>
      {editing && <QuoteDialog storeId={storeId} quote={editing} onClose={() => setEditing(null)} />}
    </>
  );
}
