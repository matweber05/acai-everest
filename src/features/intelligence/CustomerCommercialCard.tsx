import { useState } from 'react';
import { Link } from 'react-router-dom';
import { Plus } from 'lucide-react';
import { formatDate, formatDateTime } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { KIND_LABEL, PRIORITY, STATUS_LABEL, useCustomerHistory } from './data';
import { QuoteDialog } from './QuoteDialog';
import { QuoteList } from './QuoteList';

/** Orçamentos, alertas e contatos na ficha do cliente. */
export function CustomerCommercialCard({ storeId, customerId, active }: { storeId: string; customerId: string; active: boolean }) {
  const { data, isLoading, error } = useCustomerHistory(storeId, customerId);
  const [adding, setAdding] = useState(false);
  return (
    <section className="space-y-4" aria-label="Acompanhamento comercial">
      <div>
        <div className="flex items-center justify-between gap-2">
          <h3 className="text-sm font-semibold">Orçamentos</h3>
          {active && <Button size="sm" variant="secondary" onClick={() => setAdding(true)}><Plus className="h-4 w-4" />Registrar orçamento</Button>}
        </div>
        {error ? <ErrorState error={error} /> : isLoading || !data ? <Spinner /> : data.quotes.length === 0
          ? <p className="mt-2 text-sm text-ink-muted">Nenhum orçamento registrado.</p>
          : <QuoteList storeId={storeId} quotes={data.quotes} />}
      </div>
      {!!data?.opportunities.length && (
        <div>
          <h3 className="mb-1 text-sm font-semibold">Alertas comerciais</h3>
          <ul className="divide-y divide-line">
            {data.opportunities.map((o) => (
              <li key={o.id} className="py-2 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <Badge tone={PRIORITY[o.priority].tone}>{PRIORITY[o.priority].label}</Badge>
                  <Link to={`/inteligencia?oportunidade=${o.id}`} className="font-medium hover:text-acai-700">{KIND_LABEL[o.kind]}</Link>
                  <span className="text-[12px] text-ink-muted">{STATUS_LABEL[o.status]} · {formatDate(o.created_at)}</span>
                </div>
                <div className="text-[12.5px] text-ink-muted">{o.reason}</div>
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!data?.contacts.length && (
        <div>
          <h3 className="mb-1 text-sm font-semibold">Contatos registrados</h3>
          <ul className="divide-y divide-line">
            {data.contacts.map((c) => (
              <li key={c.id} className="py-2 text-sm">{c.note}<div className="text-[12px] text-ink-muted">{c.user_name ?? '—'} · {formatDateTime(c.created_at)}</div></li>
            ))}
          </ul>
        </div>
      )}
      {adding && <QuoteDialog storeId={storeId} customerId={customerId} onClose={() => setAdding(false)} />}
    </section>
  );
}
