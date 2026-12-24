import { useState } from 'react';
import { toast } from 'sonner';
import { Plus } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { PAYMENT_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, parseDecimal, todayISO } from '@/lib/format';
import { numToInput } from '@/lib/validation';
import { newRequestId } from '@/lib/utils';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Textarea } from '@/components/ui/form';
import type { PaymentMethod, Sale, SaleReceipt } from '@/types/db';

/** Recebimentos da venda: histórico, novo recebimento e estorno (só admin). */
export function ReceiptsCard({ sale, receipts }: { sale: Sale; receipts: SaleReceipt[] }) {
  const { isAdmin } = useStore();
  const [adding, setAdding] = useState(false);
  const [reversing, setReversing] = useState<SaleReceipt | null>(null);
  const net = sale.total - sale.returned_amount;
  const open = Math.round((net - sale.received_amount) * 100) / 100;
  const confirmed = sale.status === 'confirmed';
  const reversed = new Set(receipts.map((r) => r.reverses_receipt_id));

  return (
    <Card>
      <CardHeader title="Recebimentos"
        description={confirmed ? `${formatBRL(sale.received_amount)} de ${formatBRL(net)}${open > 0 ? ` · faltam ${formatBRL(open)}` : ''}` : undefined} />
      <CardBody>
        {!receipts.length ? <p className="text-sm text-ink-muted">Nenhum recebimento registrado.</p> : (
          <ul className="divide-y divide-line text-sm">
            {receipts.map((r) => (
              <li key={r.id} className="flex items-start justify-between gap-3 py-2 first:pt-0 last:pb-0">
                <div className="min-w-0">
                  <div className="font-medium">{formatDate(r.received_at)} · {r.return_id ? 'Reembolso' : r.reverses_receipt_id ? 'Estorno' : r.payment_method ? PAYMENT_LABEL[r.payment_method] : 'Recebimento'}</div>
                  <div className="break-words text-[12.5px] text-ink-muted">{[r.profiles?.full_name, r.notes].filter(Boolean).join(' · ')}</div>
                </div>
                <div className="shrink-0 text-right">
                  <div className={`font-semibold tabular ${r.amount < 0 ? 'text-red-600' : reversed.has(r.id) ? 'text-ink-soft line-through' : ''}`}>{formatBRL(r.amount)}</div>
                  {isAdmin && confirmed && r.amount > 0 && !reversed.has(r.id) && (
                    <button type="button" className="text-[12.5px] font-medium text-acai-700 hover:underline" onClick={() => setReversing(r)}>Estornar</button>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
        {confirmed && open > 0 && <Button size="sm" variant="success" className="mt-3 w-full sm:w-auto" onClick={() => setAdding(true)}><Plus className="h-4 w-4" />Registrar recebimento</Button>}
      </CardBody>
      {adding && <AddDialog sale={sale} open={open} onClose={() => setAdding(false)} />}
      {reversing && <ReverseDialog sale={sale} receipt={reversing} onClose={() => setReversing(null)} />}
    </Card>
  );
}

function AddDialog({ sale, open, onClose }: { sale: Sale; open: number; onClose: () => void }) {
  const { storeId } = useStore();
  const register = useRpc<Record<string, unknown>>('register_sale_receipt');
  const [requestId] = useState(newRequestId);
  const [amount, setAmount] = useState(() => numToInput(open, 2));
  const [date, setDate] = useState(todayISO());
  const [method, setMethod] = useState<PaymentMethod | ''>(sale.payment_method ?? '');
  const [notes, setNotes] = useState('');
  const value = parseDecimal(amount);
  const error = !(value > 0) ? 'Informe um valor maior que zero' : value > open ? `O saldo é ${formatBRL(open)}` : null;

  async function save() {
    try {
      await register.mutateAsync({ p_store: storeId, p_sale: sale.id, p_amount: value, p_received_date: date || null, p_payment_method: method || null, p_notes: notes || null, p_request_id: requestId });
      toast.success('Recebimento registrado');
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !register.isPending) onClose(); }} title="Registrar recebimento" size="sm"
      footer={<><Button variant="secondary" onClick={onClose} disabled={register.isPending}>Voltar</Button><Button loading={register.isPending} disabled={!!error} onClick={save}>Registrar</Button></>}>
      <div className="space-y-3">
        <Field label="Valor (R$)" required error={error ?? undefined}>{(a) => <Input {...a} inputMode="decimal" autoFocus value={amount} onChange={(e) => setAmount(e.target.value)} />}</Field>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Data">{(a) => <Input {...a} type="date" max={todayISO()} value={date} onChange={(e) => setDate(e.target.value)} />}</Field>
          <Field label="Forma">{(a) => <Select {...a} value={method} onChange={(e) => setMethod(e.target.value as PaymentMethod | '')}><option value="">Não definida</option>{Object.entries(PAYMENT_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>}</Field>
        </div>
        <Field label="Observações">{(a) => <Textarea {...a} rows={2} maxLength={300} value={notes} onChange={(e) => setNotes(e.target.value)} />}</Field>
      </div>
    </Dialog>
  );
}

function ReverseDialog({ sale, receipt, onClose }: { sale: Sale; receipt: SaleReceipt; onClose: () => void }) {
  const { storeId } = useStore();
  const reverse = useRpc<Record<string, unknown>>('reverse_sale_receipt');
  const [reason, setReason] = useState('');
  const [due, setDue] = useState('');
  const needsDue = !sale.due_date;

  async function save() {
    try {
      await reverse.mutateAsync({ p_store: storeId, p_receipt: receipt.id, p_reason: reason, p_due_date: needsDue ? due : null });
      toast.success('Recebimento estornado');
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  if (needsDue && !sale.customer_id) {
    return (
      <Dialog open onOpenChange={(v) => { if (!v) onClose(); }} title="Estornar recebimento" size="sm" footer={<Button variant="secondary" onClick={onClose}>Voltar</Button>}>
        <p className="text-sm text-ink-muted">Venda sem cliente não pode ficar em aberto. Se o dinheiro não entrou, cancele a venda.</p>
      </Dialog>
    );
  }
  return (
    <Dialog open onOpenChange={(v) => { if (!v && !reverse.isPending) onClose(); }} title={`Estornar ${formatBRL(receipt.amount)}?`} size="sm" description="O recebimento continua no histórico, com o estorno ao lado."
      footer={<><Button variant="secondary" onClick={onClose} disabled={reverse.isPending}>Voltar</Button><Button variant="danger" loading={reverse.isPending} disabled={reason.trim().length < 3 || (needsDue && !due)} onClick={save}>Estornar</Button></>}>
      <div className="space-y-3">
        <Field label="Motivo" required>{(a) => <Textarea {...a} rows={2} maxLength={300} autoFocus value={reason} onChange={(e) => setReason(e.target.value)} />}</Field>
        {needsDue && <Field label="Novo vencimento" required hint="A venda passa a ficar em aberto até esta data.">{(a) => <Input {...a} type="date" min={todayISO()} value={due} onChange={(e) => setDue(e.target.value)} />}</Field>}
      </div>
    </Dialog>
  );
}
