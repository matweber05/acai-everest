import { Field, Input, Select, Textarea } from '@/components/ui/form';
import { formatDocument } from '@/lib/format';
import { LEAD_SEGMENT_LABEL } from '@/lib/labels';
import type { B2BLead } from '@/types/db';

export type LeadValues = Record<'contact_name' | 'business_name' | 'whatsapp' | 'email' | 'cnpj' | 'segment' | 'city' | 'state' | 'message', string>;

export const leadValues = (l?: B2BLead): LeadValues => ({
  contact_name: l?.contact_name ?? '', business_name: l?.business_name ?? '', whatsapp: l?.whatsapp ?? '', email: l?.email ?? '',
  cnpj: formatDocument(l?.cnpj), segment: l?.segment ?? '', city: l?.city ?? '', state: l?.state ?? '', message: l?.message ?? '',
});

export const leadIncomplete = (v: LeadValues) => v.contact_name.trim().length < 3 || v.business_name.trim().length < 2 || v.whatsapp.replace(/\D/g, '').length < 10;

/** Campos do lead. A validação definitiva é feita no banco. */
export function LeadForm({ value, onChange }: { value: LeadValues; onChange: (v: LeadValues) => void }) {
  const set = (k: keyof LeadValues) => (e: React.ChangeEvent<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>) => onChange({ ...value, [k]: e.target.value });
  return (
    <div className="space-y-3">
      <Field label="Estabelecimento" required>{(p) => <Input {...p} maxLength={120} value={value.business_name} onChange={set('business_name')} />}</Field>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="Contato" required>{(p) => <Input {...p} maxLength={120} value={value.contact_name} onChange={set('contact_name')} />}</Field>
        <Field label="WhatsApp" required>{(p) => <Input {...p} inputMode="tel" placeholder="(11) 99999-9999" value={value.whatsapp} onChange={set('whatsapp')} />}</Field>
        <Field label="E-mail">{(p) => <Input {...p} type="email" maxLength={160} value={value.email} onChange={set('email')} />}</Field>
        <Field label="CNPJ">{(p) => <Input {...p} inputMode="numeric" value={value.cnpj} onChange={set('cnpj')} />}</Field>
      </div>
      <div className="grid gap-3 sm:grid-cols-[1fr_1fr_90px]">
        <Field label="Segmento">{(p) => <Select {...p} value={value.segment} onChange={set('segment')}><option value="">Não informado</option>{Object.entries(LEAD_SEGMENT_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>}</Field>
        <Field label="Cidade">{(p) => <Input {...p} maxLength={80} value={value.city} onChange={set('city')} />}</Field>
        <Field label="UF">{(p) => <Input {...p} maxLength={2} value={value.state} onChange={set('state')} />}</Field>
      </div>
      <Field label="Informações do contato">{(p) => <Textarea {...p} rows={2} maxLength={1000} value={value.message} onChange={set('message')} />}</Field>
    </div>
  );
}
