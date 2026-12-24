import { useState } from 'react';
import { Link } from 'react-router-dom';
import { toast } from 'sonner';
import { useStore } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatDateTime, formatPct } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { KIND_LABEL, STATUS_LABEL, STATUS_TONE, TYPE_LABEL, useCommission } from './data';

const EVENT_LABEL: Record<string, string> = { generated: 'Gerada', approved: 'Aprovada', cancelled: 'Cancelada', paid: 'Paga', reversed: 'Estornada', adjusted: 'Ajuste', debit: 'Débito a compensar' };

export function CommissionDialog({ id, onClose }: { id: string; onClose: () => void }) {
  const { storeId } = useStore();
  const { data: d, error, refetch } = useCommission(storeId, id);
  const approve = useRpc<Record<string, unknown>>('admin_approve_commissions');
  const cancel = useRpc<Record<string, unknown>>('admin_cancel_commission');
  const [cancelling, setCancelling] = useState(false);
  const [reason, setReason] = useState('');
  const busy = approve.isPending || cancel.isPending;

  async function run(action: () => Promise<unknown>, done: string) {
    try { await action(); toast.success(done); setCancelling(false); } catch (e) { toast.error(errorMessage(e)); }
  }

  const hasPending = d?.lines.some((l) => l.status === 'PENDING');
  const canCancel = d && !d.cancelled_reason && d.lines.every((l) => l.paid_amount === 0) && d.lines.some((l) => l.status === 'PENDING' || l.status === 'APPROVED');
  const net = d ? Math.round((d.sale.total - d.sale.returned_amount) * 100) / 100 : 0;
  const profit = d ? Math.max(Math.round((net - d.sale.cost) * 100) / 100, 0) : 0;
  const row = (label: string, value: string) => <div className="flex justify-between gap-3"><dt className="text-ink-muted">{label}</dt><dd className="text-right tabular">{value}</dd></div>;

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !busy) onClose(); }} size="lg" title={d ? `Comissão da venda #${d.sale.number}` : 'Comissão'} description={d ? `${d.representative_name} · ${d.customer_name}` : undefined}
      footer={<>
        <Button variant="secondary" onClick={onClose} disabled={busy}>Fechar</Button>
        {canCancel && !cancelling && <Button variant="secondary" onClick={() => setCancelling(true)}>Cancelar comissão</Button>}
        {hasPending && !cancelling && <Button loading={approve.isPending} onClick={() => run(() => approve.mutateAsync({ p_store: storeId, p_ids: [id] }), 'Comissão aprovada')}>Aprovar</Button>}
        {cancelling && <Button variant="danger" loading={cancel.isPending} disabled={reason.trim().length < 3} onClick={() => run(() => cancel.mutateAsync({ p_store: storeId, p_commission: id, p_reason: reason }), 'Comissão cancelada')}>Confirmar cancelamento</Button>}
      </>}>
      {error ? <ErrorState error={error} onRetry={() => refetch()} /> : !d ? <Spinner /> : (
        <div className="space-y-4 text-sm">
          {cancelling && <Field label="Justificativa" required hint="Cancela toda a comissão desta venda, inclusive parcelas futuras.">{(a) => <Textarea {...a} rows={2} maxLength={300} autoFocus value={reason} onChange={(e) => setReason(e.target.value)} />}</Field>}
          {d.cancelled_reason && <p className="rounded-xl bg-surface px-3 py-2 text-ink-muted">Cancelada: {d.cancelled_reason}</p>}
          <section>
            <h3 className="mb-1 font-semibold">Memória de cálculo</h3>
            <dl className="space-y-1">
              {row('Total da venda', formatBRL(d.sale.total))}
              {d.sale.returned_amount > 0 && row('Devoluções', `-${formatBRL(d.sale.returned_amount)}`)}
              {row(d.sale.cost_informed ? 'Custo (informado pelo admin)' : 'Custo dos produtos', `-${formatBRL(d.sale.cost)}`)}
              {row('Lucro bruto da venda', formatBRL(profit))}
              {row(`${TYPE_LABEL[d.commission.commission_type]}: ${formatPct(d.commission.commission_rate)} do lucro`, formatBRL(Math.round(profit * d.commission.commission_rate) / 100))}
              {row('Recebido até agora', `${formatBRL(d.sale.received_amount)} de ${formatBRL(net)}`)}
              {row('Política aplicada', `${d.policy.name}, desde ${formatDate(d.policy.effective_from)}`)}
            </dl>
            {d.sale.cost_reason && <p className="mt-1 text-[12.5px] text-ink-muted">Justificativa do custo: {d.sale.cost_reason}</p>}
            <Link to={`/vendas/${d.sale.id}`} className="mt-1 inline-block font-medium text-acai-700 hover:underline">Abrir a venda e os recebimentos</Link>
          </section>
          <section>
            <h3 className="mb-1 font-semibold">Lançamentos da venda</h3>
            <ul className="divide-y divide-line">
              {d.lines.map((l) => (
                <li key={l.id} className="flex items-center justify-between gap-3 py-1.5">
                  <span>{formatDate(l.created_at)} · {KIND_LABEL[l.kind]} <span className="text-ink-muted">· recebido {formatBRL(l.received_amount)}</span></span>
                  <span className="flex shrink-0 items-center gap-2"><b className="tabular">{formatBRL(l.amount)}</b><Badge tone={STATUS_TONE[l.status]}>{STATUS_LABEL[l.status]}</Badge></span>
                </li>
              ))}
            </ul>
          </section>
          {d.payments.length > 0 && (
            <section>
              <h3 className="mb-1 font-semibold">Pagamentos ao representante</h3>
              <ul>{d.payments.map((p, i) => <li key={i} className={p.status === 'CANCELLED' ? 'text-ink-soft line-through' : ''}>{formatDate(p.payment_date + 'T12:00:00')} · {formatBRL(p.amount)}{p.reference ? ` · ${p.reference}` : ''}</li>)}</ul>
            </section>
          )}
          <section>
            <h3 className="mb-1 font-semibold">Histórico</h3>
            <ul className="space-y-0.5 text-[13px] text-ink-muted">
              {d.events.map((e, i) => <li key={i}>{formatDateTime(e.created_at)} · {EVENT_LABEL[e.type] ?? e.type}{e.amount != null ? ` ${formatBRL(e.amount)}` : ''}{e.user ? ` · ${e.user}` : ''}{e.description ? ` · ${e.description}` : ''}</li>)}
            </ul>
          </section>
        </div>
      )}
    </Dialog>
  );
}
