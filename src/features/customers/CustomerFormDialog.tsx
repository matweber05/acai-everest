import { useEffect } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { toast } from 'sonner';
import { useStore } from '@/contexts/AuthContext';
import { useWrite } from '@/lib/api';
import { supabase } from '@/lib/supabase';
import { errorMessage } from '@/lib/errors';
import { digitsOnly, formatDocument } from '@/lib/format';
import { PAYMENT_LABEL } from '@/lib/labels';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Switch, Textarea } from '@/components/ui/form';
import type { Customer } from '@/types/db';

const schema = z.object({
  person_type: z.enum(['pf', 'pj']),
  name: z.string().trim().min(2, 'Informe o nome ou razão social').max(160),
  trade_name: z.string().max(160).optional(),
  document: z.string().optional(),
  contact_name: z.string().max(120).optional(),
  phone_landline: z.string().max(30).optional().refine((v) => !v || digitsOnly(v).length >= 8, 'Telefone incompleto'),
  phone_mobile: z.string().max(30).optional().refine((v) => !v || digitsOnly(v).length >= 10, 'Celular incompleto'),
  website: z.string().max(200).optional(),
  email: z.string().trim().optional().refine((v) => !v || z.string().email().safeParse(v).success, 'E-mail inválido'),
  address: z.string().max(300).optional(),
  city: z.string().max(80).optional(),
  state: z.string().trim().optional().refine((v) => !v || /^[A-Za-z]{2}$/.test(v), 'UF com 2 letras'),
  payment_method: z.string().optional(),
  payment_terms: z.string().max(200).optional(),
  payment_day: z.string().optional().refine((v) => !v || (/^\d{1,2}$/.test(v) && +v >= 1 && +v <= 31), 'Dia de 1 a 31'),
  notes: z.string().max(1000).optional(),
  active: z.boolean(),
}).superRefine((v, ctx) => {
  const d = digitsOnly(v.document);
  const need = v.person_type === 'pf' ? 11 : 14;
  if (d && d.length !== need) ctx.addIssue({ code: 'custom', path: ['document'], message: v.person_type === 'pf' ? 'CPF deve ter 11 dígitos' : 'CNPJ deve ter 14 dígitos' });
});
type FormValues = z.infer<typeof schema>;

export function CustomerFormDialog({ open, onOpenChange, customer, onSaved }: {
  open: boolean; onOpenChange: (v: boolean) => void; customer: Customer | null;
  /** Chamado após salvar; recebe o cliente (com o código gerado). */
  onSaved?: (c: { id: string; code: string; name: string }) => void;
}) {
  const { storeId } = useStore();
  const save = useWrite<Record<string, unknown>, { id: string; code: string; name: string }>((v) => customer
    ? supabase.from('customers').update(v).eq('id', customer.id).select('id, code, name').single()
    : supabase.from('customers').insert({ ...v, store_id: storeId }).select('id, code, name').single());
  const { register, handleSubmit, reset, watch, setValue, formState: { errors } } = useForm<FormValues>({ resolver: zodResolver(schema) });
  const type = watch('person_type');

  useEffect(() => {
    if (open) reset({
      person_type: customer?.person_type ?? 'pj', name: customer?.name ?? '', trade_name: customer?.trade_name ?? '',
      document: formatDocument(customer?.document), contact_name: customer?.contact_name ?? '', phone_landline: customer?.phone_landline ?? '', phone_mobile: customer?.phone_mobile ?? '', website: customer?.website ?? '',
      email: customer?.email ?? '', address: customer?.address ?? '', city: customer?.city ?? '', state: customer?.state ?? '', payment_method: customer?.payment_method ?? '', payment_terms: customer?.payment_terms ?? '', payment_day: customer?.payment_day ? String(customer.payment_day) : '', notes: customer?.notes ?? '', active: customer?.active ?? true,
    });
  }, [open, customer, reset]);

  async function onSubmit(v: FormValues) {
    const payload = {
      person_type: v.person_type, name: v.name.trim(), trade_name: v.person_type === 'pj' ? v.trade_name?.trim() || null : null,
      document: digitsOnly(v.document) || null, contact_name: v.contact_name?.trim() || null, phone_landline: v.phone_landline?.trim() || null, phone_mobile: v.phone_mobile?.trim() || null,
      website: v.person_type === 'pj' ? v.website?.trim() || null : null,
      email: v.email?.trim() || null, address: v.address?.trim() || null, city: v.city?.trim() || null, state: v.state?.trim().toUpperCase() || null, payment_method: v.payment_method || null, payment_terms: v.payment_terms?.trim() || null, payment_day: v.payment_day ? Number(v.payment_day) : null, notes: v.notes?.trim() || null, active: v.active,
    };
    try {
      const saved = await save.mutateAsync(payload);
      toast.success(customer ? 'Cliente atualizado' : `Cliente cadastrado — código ${saved.code}`);
      onOpenChange(false);
      onSaved?.(saved);
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open={open} onOpenChange={(v) => !save.isPending && onOpenChange(v)} title={customer ? `Editar cliente #${customer.code}` : 'Novo cliente'}
      description={customer ? undefined : 'O código de 4 dígitos é gerado automaticamente ao salvar.'} size="md"
      footer={<><Button variant="secondary" onClick={() => onOpenChange(false)} disabled={save.isPending}>Cancelar</Button><Button loading={save.isPending} onClick={handleSubmit(onSubmit)}>Salvar</Button></>}>
      <form className="space-y-3" onSubmit={handleSubmit(onSubmit)} noValidate>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Tipo de cliente">
            {(a) => <Select {...a} {...register('person_type')}><option value="pj">Pessoa jurídica (CNPJ)</option><option value="pf">Pessoa física (CPF)</option></Select>}
          </Field>
          <Field label={type === 'pf' ? 'CPF' : 'CNPJ'} error={errors.document?.message}>
            {(a) => <Input {...a} inputMode="numeric" placeholder="Opcional" {...register('document')} />}
          </Field>
        </div>
        <Field label={type === 'pf' ? 'Nome completo' : 'Razão social'} required error={errors.name?.message}>{(a) => <Input {...a} {...register('name')} autoFocus />}</Field>
        {type === 'pj' && <Field label="Nome fantasia">{(a) => <Input {...a} placeholder="Ex.: Buffet Alegria" {...register('trade_name')} />}</Field>}
        <Field label="Contato" error={errors.contact_name?.message}>{(a) => <Input {...a} placeholder="Pessoa de contato" {...register('contact_name')} />}</Field>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Telefone celular" error={errors.phone_mobile?.message}>{(a) => <Input {...a} inputMode="tel" placeholder="(11) 99999-9999" {...register('phone_mobile')} />}</Field>
          <Field label="Telefone fixo" error={errors.phone_landline?.message}>{(a) => <Input {...a} inputMode="tel" placeholder="(11) 3333-4444" {...register('phone_landline')} />}</Field>
        </div>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="E-mail" error={errors.email?.message}>{(a) => <Input {...a} type="email" inputMode="email" {...register('email')} />}</Field>
          {type === 'pj' && <Field label="Site">{(a) => <Input {...a} inputMode="url" placeholder="www.exemplo.com.br" {...register('website')} />}</Field>}
        </div>
        <Field label="Endereço">{(a) => <Input {...a} placeholder="Opcional" {...register('address')} />}</Field>
        <div className="grid gap-3 sm:grid-cols-[1fr_90px]">
          <Field label="Cidade">{(a) => <Input {...a} {...register('city')} />}</Field>
          <Field label="UF" error={errors.state?.message}>{(a) => <Input {...a} maxLength={2} {...register('state')} />}</Field>
        </div>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Forma de pagamento">
            {(a) => <Select {...a} {...register('payment_method')}><option value="">Não definida</option>{Object.entries(PAYMENT_LABEL).filter(([k]) => k !== 'app').map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>}
          </Field>
          <Field label="Condições de pagamento" error={errors.payment_terms?.message}>{(a) => <Input {...a} placeholder="Ex.: boleto 30 dias" {...register('payment_terms')} />}</Field>
        </div>
        <Field label="Dia de pagamento" error={errors.payment_day?.message} hint="Dia do mês em que o cliente costuma pagar. O sistema usa como vencimento dos pedidos e avisa quando estiver chegando.">
          {(a) => <Input {...a} inputMode="numeric" maxLength={2} placeholder="Ex.: 10 (todo dia 10)" {...register('payment_day')} />}
        </Field>
        <Field label="Observações">{(a) => <Textarea {...a} rows={2} placeholder="Dias de entrega, condições de pagamento…" {...register('notes')} />}</Field>
        {customer && <Switch checked={watch('active')} onChange={(v) => setValue('active', v)} label="Cliente ativo" description="Inativos não podem receber novos pedidos." />}
        <button type="submit" className="hidden" aria-hidden tabIndex={-1} />
      </form>
    </Dialog>
  );
}
