import { useState } from 'react';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useRepCustomers, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { parseDecimal, todayISO } from '@/lib/format';
import { CustomerPicker } from '@/components/CustomerPicker';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Textarea } from '@/components/ui/form';
import { useIntelFn, type Quote } from './data';

/** Registra (ou corrige) um orçamento já enviado. Nada é enviado ao cliente por aqui. */
export function QuoteDialog({ storeId, quote, customerId, onClose }: { storeId: string; quote?: Quote; customerId?: string; onClose: () => void }) {
  const fn = useIntelFn();
  const isRep = useAuth().role === 'representative';
  const save = useRpc<Record<string, unknown>>(fn('save_quote'));
  const [customer, setCustomer] = useState(quote?.customer_id ?? customerId ?? '');
  const [amount, setAmount] = useState(quote ? String(quote.amount).replace('.', ',') : '');
  const [sent, setSent] = useState(quote?.sent_on ?? todayISO());
  const [valid, setValid] = useState(quote?.valid_until ?? '');
  const [notes, setNotes] = useState(quote?.notes ?? '');

  async function onSave() {
    const value = parseDecimal(amount);
    if (!customer) { toast.error('Escolha o cliente.'); return; }
    if (!(value > 0)) { toast.error('Informe o valor do orçamento.'); return; }
    try {
      await save.mutateAsync({ p_store: storeId, p_data: { id: quote?.id, customer_id: customer, amount: value, sent_on: sent, valid_until: valid, notes } });
      toast.success(quote ? 'Orçamento atualizado' : 'Orçamento registrado');
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} title={quote ? `Orçamento #${quote.number}` : 'Registrar orçamento enviado'}
      description="Sem resposta dentro do prazo, ele vira um alerta na Inteligência Comercial."
      footer={<><Button variant="secondary" onClick={onClose}>Cancelar</Button><Button onClick={() => void onSave()} loading={save.isPending}>Salvar</Button></>}>
      <div className="space-y-4">
        {!customerId && !quote && (isRep ? <RepCustomerSelect storeId={storeId} value={customer} onChange={setCustomer} />
          : <CustomerPicker value={customer} onChange={setCustomer} />)}
        <div className="grid gap-3 sm:grid-cols-3">
          <Field label="Valor (R$)" required>{(p) => <Input {...p} inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="0,00" />}</Field>
          <Field label="Enviado em" required>{(p) => <Input {...p} type="date" max={todayISO()} value={sent} onChange={(e) => setSent(e.target.value)} />}</Field>
          <Field label="Válido até">{(p) => <Input {...p} type="date" min={sent} value={valid} onChange={(e) => setValid(e.target.value)} />}</Field>
        </div>
        <Field label="Observação">{(p) => <Textarea {...p} maxLength={1000} value={notes} onChange={(e) => setNotes(e.target.value)} />}</Field>
      </div>
    </Dialog>
  );
}

function RepCustomerSelect({ storeId, value, onChange }: { storeId: string; value: string; onChange: (id: string) => void }) {
  const { data = [] } = useRepCustomers(storeId);
  return (
    <Field label="Cliente" required>
      {(p) => (
        <Select {...p} value={value} onChange={(e) => onChange(e.target.value)}>
          <option value="">Escolha um cliente da sua carteira</option>
          {data.filter((c) => c.active).map((c) => <option key={c.id} value={c.id}>{c.trade_name || c.name} (#{c.code})</option>)}
        </Select>
      )}
    </Field>
  );
}
