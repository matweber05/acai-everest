import { useState } from 'react';
import { toast } from 'sonner';
import { useStore } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { PAYMENT_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, parseDecimal, todayISO } from '@/lib/format';
import { numToInput } from '@/lib/validation';
import { newRequestId } from '@/lib/utils';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { ConfirmDialog } from '@/components/ui/confirm';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import { useCommissionDashboard, useCommissionPayments, type CommissionPayment } from './data';

export function PaymentsTab() {
  const { storeId } = useStore();
  const today = todayISO();
  const balances = useCommissionDashboard(storeId, today, today);
  const { data: payments, error, refetch } = useCommissionPayments(storeId);
  const cancel = useRpc<Record<string, unknown>>('admin_cancel_commission_payment');
  const [paying, setPaying] = useState<{ id: string; name: string; approved: number } | null>(null);
  const [cancelling, setCancelling] = useState<CommissionPayment | null>(null);

  async function onCancel(reason: string) {
    try {
      await cancel.mutateAsync({ p_store: storeId, p_payment: cancelling!.id, p_reason: reason });
      toast.success('Pagamento cancelado');
      setCancelling(null);
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <div className="space-y-4">
      <Card>
        <CardHeader title="Saldo aprovado" description="Aprove os lançamentos antes de pagar." />
        <CardBody>
          {!balances.data ? <Spinner /> : !balances.data.by_representative.length ? <p className="text-sm text-ink-muted">Nenhum representante cadastrado.</p> : (
            <ul className="divide-y divide-line text-sm">
              {balances.data.by_representative.map((r) => (
                <li key={r.id} className="flex flex-wrap items-center justify-between gap-2 py-2">
                  <span><b className="font-medium">{r.name}</b>{r.pending !== 0 && <span className="text-ink-muted"> · {formatBRL(r.pending)} a aprovar</span>}{r.approved < 0 && <span className="text-red-600"> · débito a compensar</span>}</span>
                  <span className="flex items-center gap-3"><b className="tabular">{formatBRL(r.approved)}</b><Button size="sm" disabled={!(r.approved > 0)} onClick={() => setPaying(r)}>Registrar pagamento</Button></span>
                </li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>
      <Card>
        <CardHeader title="Pagamentos registrados" />
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : !payments ? <Spinner /> : !payments.length ? <p className="px-5 pb-5 text-sm text-ink-muted">Nenhum pagamento ainda.</p> : (
          <Table>
            <THead><tr><TH>Data e representante</TH><TH className="hidden sm:table-cell">Forma</TH><TH className="text-right">Valor</TH><TH className="text-right">Situação</TH></tr></THead>
            <TBody>
              {payments.map((p) => (
                <TR key={p.id}>
                  <TD><div className="font-medium">{p.representative_name}</div><div className="text-[12px] text-ink-muted">{[formatDate(p.payment_date + 'T12:00:00'), p.reference, p.notes, p.cancel_reason && `cancelado: ${p.cancel_reason}`].filter(Boolean).join(' · ')}</div></TD>
                  <TD className="hidden text-ink-muted sm:table-cell">{PAYMENT_LABEL[p.payment_method]}</TD>
                  <TD className={`text-right font-semibold tabular ${p.status === 'CANCELLED' ? 'text-ink-soft line-through' : ''}`}>{formatBRL(p.amount)}</TD>
                  <TD className="text-right">{p.status === 'CANCELLED' ? <Badge tone="neutral">Cancelado</Badge> : <Button variant="ghost" size="sm" onClick={() => setCancelling(p)}>Cancelar</Button>}</TD>
                </TR>
              ))}
            </TBody>
          </Table>
        )}
      </Card>
      {paying && <PayDialog rep={paying} onClose={() => setPaying(null)} />}
      <ConfirmDialog open={!!cancelling} onOpenChange={(v) => !v && setCancelling(null)} requireReason title="Cancelar este pagamento?" confirmLabel="Cancelar pagamento"
        message="As comissões voltam a ficar aprovadas e em aberto. O registro permanece no histórico." loading={cancel.isPending} onConfirm={onCancel} />
    </div>
  );
}

function PayDialog({ rep, onClose }: { rep: { id: string; name: string; approved: number }; onClose: () => void }) {
  const { storeId } = useStore();
  const pay = useRpc<Record<string, unknown>>('admin_create_commission_payment');
  const [requestId] = useState(newRequestId);
  const [amount, setAmount] = useState(() => numToInput(rep.approved, 2));
  const [date, setDate] = useState(todayISO());
  const [method, setMethod] = useState('pix');
  const [reference, setReference] = useState('');
  const [notes, setNotes] = useState('');
  const value = parseDecimal(amount);
  const error = !(value > 0) ? 'Informe um valor maior que zero' : value > rep.approved ? `O saldo aprovado é ${formatBRL(rep.approved)}` : null;

  async function submit() {
    try {
      await pay.mutateAsync({ p_store: storeId, p_representative: rep.id, p_amount: value, p_method: method, p_date: date || null, p_reference: reference || null, p_notes: notes || null, p_request_id: requestId });
      toast.success('Pagamento registrado');
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !pay.isPending) onClose(); }} title={`Pagar ${rep.name}`} size="sm" description="Registra um pagamento já feito. O sistema não transfere dinheiro."
      footer={<><Button variant="secondary" onClick={onClose} disabled={pay.isPending}>Voltar</Button><Button loading={pay.isPending} disabled={!!error} onClick={submit}>Registrar</Button></>}>
      <div className="space-y-3">
        <Field label="Valor (R$)" required error={error ?? undefined}>{(a) => <Input {...a} inputMode="decimal" autoFocus value={amount} onChange={(e) => setAmount(e.target.value)} />}</Field>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Data">{(a) => <Input {...a} type="date" max={todayISO()} value={date} onChange={(e) => setDate(e.target.value)} />}</Field>
          <Field label="Forma">{(a) => <Select {...a} value={method} onChange={(e) => setMethod(e.target.value)}>{Object.entries(PAYMENT_LABEL).filter(([k]) => k !== 'app' && k !== 'invoiced').map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>}</Field>
        </div>
        <Field label="Comprovante ou referência">{(a) => <Input {...a} maxLength={120} value={reference} onChange={(e) => setReference(e.target.value)} />}</Field>
        <Field label="Observações">{(a) => <Textarea {...a} rows={2} maxLength={300} value={notes} onChange={(e) => setNotes(e.target.value)} />}</Field>
      </div>
    </Dialog>
  );
}
