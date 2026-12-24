import { useState } from 'react';
import { toast } from 'sonner';
import { useLeadHistory, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDateTime } from '@/lib/format';
import { LEAD_ORIGIN_LABEL, LEAD_STATUS_LABEL } from '@/lib/labels';
import { Button } from '@/components/ui/button';
import { Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import type { CommercialActivity, LeadStatus } from '@/types/db';

function describe(a: CommercialActivity) {
  const status = (s?: string | null) => (s ? LEAD_STATUS_LABEL[s as LeadStatus] : '—');
  switch (a.kind) {
    case 'created': return `Lead cadastrado (${a.details.origin ? LEAD_ORIGIN_LABEL[a.details.origin] : '—'})${a.details.representative ? ` para ${a.details.representative}` : ''}`;
    case 'status': return `${status(a.details.from)} → ${status(a.details.to)}`;
    case 'assignment': return a.details.to ? `Atribuído a ${a.details.to}${a.details.from ? ` (antes: ${a.details.from})` : ''}` : `Atribuição removida (era ${a.details.from})`;
    case 'conversion': return 'Convertido em cliente';
    case 'transfer': return 'Cliente transferido';
    default: return 'Observação';
  }
}

/** Histórico do lead, visível ao administrador e ao representante responsável. */
export function LeadHistory({ scope, storeId, leadId }: { scope: 'admin' | 'rep'; storeId: string; leadId: string }) {
  const { data = [], isLoading, error } = useLeadHistory(scope, storeId, leadId);
  const add = useRpc<Record<string, unknown>>(`${scope}_add_lead_note`);
  const [note, setNote] = useState('');
  const save = () => add.mutateAsync({ p_store: storeId, p_lead: leadId, p_note: note })
    .then(() => setNote('')).catch((e) => toast.error(errorMessage(e)));

  return (
    <section className="space-y-3 border-t border-line pt-4" aria-label="Histórico">
      <h3 className="text-sm font-semibold">Histórico</h3>
      <div className="flex flex-col gap-2 sm:flex-row sm:items-end">
        <Textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} aria-label="Nova observação" placeholder="Ex.: liguei, pediu proposta para a próxima semana" />
        <Button variant="secondary" onClick={save} loading={add.isPending} disabled={!note.trim()}>Adicionar</Button>
      </div>
      {error ? <ErrorState error={error} /> : isLoading ? <Spinner /> : (
        <ul className="space-y-2">
          {data.map((a) => (
            <li key={a.id} className="rounded-xl bg-surface px-3 py-2 text-sm">
              <div className="text-[12px] text-ink-muted">{formatDateTime(a.created_at)}{a.user_name ? ` · ${a.user_name}` : ''}</div>
              <div className="whitespace-pre-wrap break-words">{a.note ?? describe(a)}</div>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
