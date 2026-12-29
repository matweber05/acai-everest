import { useState } from 'react';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useCustomers, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { digitsOnly, formatDocument } from '@/lib/format';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select } from '@/components/ui/form';
import type { B2BLead } from '@/types/db';

type Result = { code: string; created: boolean };

/**
 * Confirmação para cadastrar o lead como cliente. "Só mudar a situação" é oferecido
 * apenas quando o lead ainda não está como "Virou cliente" (onSkip).
 */
export function ConvertLeadDialog({ lead, note, onClose, onSkip, onDone, asRep }: {
  lead: B2BLead; note?: string; onClose: () => void; onSkip?: () => void;
  /** chamado no lugar de onClose quando o cadastro dá certo */
  onDone?: () => void;
  /** conversão feita pelo representante: exige CPF/CNPJ e não consulta a lista de clientes */
  asRep?: boolean;
}) {
  const { memberships, store } = useAuth();
  // o lead já pertence a uma loja: só ela pode receber o cliente
  const stores = memberships.filter((m) => m.role === 'admin' && (!lead.store_id || m.store.id === lead.store_id)).map((m) => m.store);
  const [storeId, setStoreId] = useState(lead.store_id ?? store?.id ?? stores[0]?.id ?? '');
  const [form, setForm] = useState({
    name: lead.business_name, trade_name: lead.business_name, document: formatDocument(lead.cnpj),
    contact_name: lead.contact_name, phone_mobile: lead.whatsapp.replace(/^(\d{2})(\d+)(\d{4})$/, '($1) $2-$3'),
    email: lead.email ?? '', address: '', city: lead.city ?? '', state: lead.state ?? '',
  });
  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) => setForm((f) => ({ ...f, [k]: e.target.value }));
  const convert = useRpc<Record<string, unknown>, Result>(asRep ? 'rep_convert_lead' : 'convert_b2b_lead');
  const customers = useCustomers(storeId, !asRep);

  const doc = digitsOnly(form.document);
  const existing = doc ? customers.data?.find((c) => c.document === doc) : undefined;
  const nameError = form.name.trim().length < 2 ? 'Informe o nome ou razão social' : undefined;
  const docError = (asRep && !doc) || (doc && doc.length !== 11 && doc.length !== 14) ? 'Informe um CPF (11 dígitos) ou CNPJ (14 dígitos)' : undefined;

  const customer = { ...form, document: doc, person_type: doc.length === 11 ? 'pf' : 'pj', trade_name: doc.length === 11 ? '' : form.trade_name };
  const confirm = () => convert.mutate(asRep
    ? { p_store: storeId, p_lead: lead.id, p_customer: customer }
    : { p_lead_id: lead.id, p_store_id: storeId, p_note: note ?? null, p_customer: customer }, {
    onSuccess: (c) => { toast.success(c.created ? `Cliente cadastrado — código ${c.code}` : `Lead vinculado ao cliente ${c.code}`); (onDone ?? onClose)(); },
    onError: (e) => toast.error(errorMessage(e)),
  });

  return (
    <Dialog open onOpenChange={(o) => { if (!o && !convert.isPending) onClose(); }} size="md" title="Cadastrar como cliente?"
      description="Confira os dados. O lead será marcado como “Convertido”."
      footer={<>
        <Button variant="secondary" onClick={onClose} disabled={convert.isPending}>Cancelar</Button>
        {onSkip && <Button variant="secondary" onClick={onSkip} disabled={convert.isPending}>Só mudar a situação</Button>}
        <Button onClick={confirm} loading={convert.isPending} disabled={!storeId || (!asRep && customers.isLoading) || (!existing && (!!nameError || !!docError))}>{existing ? 'Vincular cliente' : 'Cadastrar cliente'}</Button>
      </>}>
      <div className="space-y-3">
        {!asRep && <Field label="Loja">
          {(p) => <Select {...p} value={storeId} onChange={(e) => setStoreId(e.target.value)}>{stores.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</Select>}
        </Field>}
        {existing && <p role="status" className="rounded-xl bg-surface p-3 text-sm">Esta loja já tem o cliente <strong>{existing.code} · {existing.name}</strong>{existing.active ? '' : ' (inativo)'} com este documento. O lead será vinculado a ele, sem alterar o cadastro.</p>}
        <Field label="CPF/CNPJ" error={docError}>{(p) => <Input {...p} inputMode="numeric" placeholder={asRep ? undefined : 'Opcional'} value={form.document} onChange={set('document')} />}</Field>
        {!existing && <>
          <Field label="Nome / razão social" required error={nameError}>{(p) => <Input {...p} maxLength={160} value={form.name} onChange={set('name')} />}</Field>
          <Field label="Nome fantasia">{(p) => <Input {...p} maxLength={160} value={form.trade_name} onChange={set('trade_name')} />}</Field>
          <Field label="Contato">{(p) => <Input {...p} maxLength={120} value={form.contact_name} onChange={set('contact_name')} />}</Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="Telefone celular">{(p) => <Input {...p} inputMode="tel" value={form.phone_mobile} onChange={set('phone_mobile')} />}</Field>
            <Field label="E-mail">{(p) => <Input {...p} type="email" value={form.email} onChange={set('email')} />}</Field>
          </div>
          <Field label="Endereço">{(p) => <Input {...p} maxLength={300} placeholder="Rua, número, bairro" value={form.address} onChange={set('address')} />}</Field>
          <div className="grid gap-3 sm:grid-cols-[1fr_90px]">
            <Field label="Cidade">{(p) => <Input {...p} maxLength={80} value={form.city} onChange={set('city')} />}</Field>
            <Field label="UF">{(p) => <Input {...p} maxLength={2} value={form.state} onChange={set('state')} />}</Field>
          </div>
        </>}
      </div>
    </Dialog>
  );
}
