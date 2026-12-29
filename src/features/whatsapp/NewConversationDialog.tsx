import { useEffect, useRef, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useRepresentatives, useRpc, useWaLookup, useWaTemplates } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Switch } from '@/components/ui/form';
import { waAdmin } from './api';

export interface ConversationContact { phone?: string; name?: string; company?: string; leadId?: string; customerId?: string }

export function NewConversationDialog({ storeId, initial = {}, onClose, onDone }: {
  storeId: string; initial?: ConversationContact; onClose: () => void; onDone?: (conversationId: string) => void;
}) {
  const qc = useQueryClient();
  const { isAdmin } = useAuth();
  const [form, setForm] = useState({ phone: initial.phone ?? '', name: initial.name ?? '', company: initial.company ?? '', rep: '' });
  const [templateKey, setTemplateKey] = useState('');
  const [values, setValues] = useState<Record<string, string>>({});
  const [optIn, setOptIn] = useState(false);
  const [syncing, setSyncing] = useState(false);
  const [syncError, setSyncError] = useState<string | null>(null);
  const requestId = useRef(crypto.randomUUID());
  const lookup = useWaLookup(storeId, form.phone, initial.leadId, initial.customerId);
  const found = lookup.data;
  const { data: templates = [] } = useWaTemplates(storeId);
  const { data: reps = [] } = useRepresentatives(storeId, isAdmin);
  const start = useRpc<Record<string, unknown>, { conversation_id: string }>('admin_wa_start');

  const sync = async () => {
    setSyncing(true);
    try { await waAdmin({ action: 'templates', store_id: storeId }); setSyncError(null); await qc.invalidateQueries({ queryKey: ['wa-templates'] }); }
    catch (e) { setSyncError(errorMessage(e)); } finally { setSyncing(false); }
  };
  useEffect(() => { if (isAdmin) void sync(); }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const usable = templates.filter((t) => t.supported);
  const template = usable.find((t) => `${t.name}|${t.language}` === templateKey);
  const known = !!(found?.lead || found?.customer);
  const optedOut = !!found?.conversation?.opted_out;
  // representante só fala com contatos já cadastrados na própria carteira
  const blocked = !isAdmin && (!!found?.denied || (!!found?.valid && !known));
  const filled = template?.variables.every((v) => values[`${v.component}:${v.key}`]?.trim());
  const valid = !!found?.valid && !blocked && (known || form.name.trim().length >= 3) && (!template || (!!filled && optIn && !optedOut));
  const fill = (text: string, component: string) => text.replace(/\{\{\s*([a-z0-9_]+)\s*\}\}/gi, (all, key) => values[`${component}:${key}`] || all);

  const submit = () => start.mutateAsync({ p_store: storeId, p_data: {
    phone: form.phone, name: form.name, company: form.company, representative_id: form.rep || null,
    lead_id: initial.leadId ?? null, customer_id: initial.customerId ?? null, request_id: requestId.current, opt_in: optIn,
    template: template ? { name: template.name, language: template.language, values: Object.fromEntries((['header', 'body'] as const).map((c) =>
      [c, template.variables.filter((v) => v.component === c).map((v) => values[`${c}:${v.key}`])])) } : null,
  } }).then(async ({ conversation_id }) => {
    if (template) {
      // o modelo já está registrado; a falha no envio aparece no histórico
      try {
        const r = await waAdmin<{ sent: number; failed: number }>({ action: 'dispatch', store_id: storeId, conversation_id });
        if (r.failed) toast.error('A Meta recusou o envio. Veja o motivo no histórico.'); else toast.success('Modelo enviado.');
      } catch (e) { toast.error(`Mensagem na fila: ${errorMessage(e)}`); }
      await qc.invalidateQueries();
    } else toast.success('Contato salvo na caixa de entrada.');
    onClose(); onDone?.(conversation_id);
  }).catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title="Nova conversa"
      description="Para iniciar o contato, a Meta exige um modelo aprovado. Ela pode cobrar pelo envio."
      footer={<><Button variant="secondary" onClick={onClose}>Cancelar</Button><Button onClick={submit} loading={start.isPending} disabled={!valid}>{template ? 'Enviar modelo' : 'Salvar sem enviar'}</Button></>}>
      <div className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Telefone com DDD" required>{(a) => <Input {...a} inputMode="tel" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} />}</Field>
          <Field label="Nome do contato" required={!known}>{(a) => <Input {...a} maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} />}</Field>
          <Field label="Empresa">{(a) => <Input {...a} maxLength={120} value={form.company} disabled={known} onChange={(e) => setForm({ ...form, company: e.target.value })} />}</Field>
          {isAdmin && found?.valid && !known && (
            <Field label="Vendedor responsável">{(a) => (
              <Select {...a} value={form.rep} onChange={(e) => setForm({ ...form, rep: e.target.value })}>
                <option value="">Sem responsável</option>
                {reps.filter((r) => r.status !== 'inactive').map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </Select>
            )}</Field>
          )}
        </div>
        {blocked && <p className="rounded-xl bg-amber-50 p-3 text-[13px] text-amber-900" role="status">Só dá para conversar com contatos da sua carteira.</p>}
        {found?.valid && !blocked && (
          <p className="rounded-xl bg-surface p-3 text-[13px]" role="status">
            {known ? [found.lead && `Lead encontrado: ${found.lead.business_name} (${found.lead.contact_name})`,
              found.customer && `Cliente ${found.customer.code}: ${found.customer.name}`, `Vendedor: ${found.representative_name ?? 'sem responsável'}`].filter(Boolean).join(' · ')
              : 'Telefone sem cadastro: um novo lead será criado.'}
            {found.conversation && (optedOut ? ' Este contato pediu para não receber mensagens.'
              : ` Já existe uma conversa (janela de 24 h ${found.conversation.window_open ? 'aberta' : 'fechada'}).`)}
          </p>
        )}
        <div className="space-y-3 border-t border-line pt-4">
          <div className="flex items-end gap-2">
            <Field label="Modelo aprovado pela Meta" className="min-w-0 flex-1">{(a) => (
              <Select {...a} value={templateKey} disabled={optedOut} onChange={(e) => { setTemplateKey(e.target.value); setValues({}); }}>
                <option value="">Não enviar agora</option>
                {usable.map((t) => <option key={`${t.name}|${t.language}`} value={`${t.name}|${t.language}`}>{t.name} ({t.language})</option>)}
              </Select>
            )}</Field>
            {isAdmin && <Button variant="secondary" onClick={sync} loading={syncing} aria-label="Atualizar modelos"><RefreshCw className="h-4 w-4" /></Button>}
          </div>
          {syncError && <p className="text-[12.5px] text-ink-muted">Não foi possível atualizar os modelos: {syncError}</p>}
          {!syncError && !syncing && usable.length === 0 && <p className="text-[12.5px] text-ink-muted">Nenhum modelo aprovado disponível{isAdmin ? '. Crie e aprove um no Gerenciador do WhatsApp.' : '. Peça à administração.'}</p>}
          {template && (
            <>
              <div className="grid gap-3 sm:grid-cols-2">
                {template.variables.map((v) => (
                  <Field key={`${v.component}:${v.key}`} label={`${v.component === 'header' ? 'Título' : 'Texto'}: {{${v.key}}}`} required>
                    {(a) => <Input {...a} maxLength={500} value={values[`${v.component}:${v.key}`] ?? ''} onChange={(e) => setValues({ ...values, [`${v.component}:${v.key}`]: e.target.value })} />}
                  </Field>
                ))}
              </div>
              <div className="whitespace-pre-wrap break-words rounded-xl bg-acai-50 p-3 text-sm" aria-label="Prévia">
                {[template.header && fill(template.header, 'header'), fill(template.body, 'body'), template.footer].filter(Boolean).join('\n\n')}
              </div>
              <Switch checked={optIn} onChange={setOptIn} label="O contato autorizou receber nossas mensagens pelo WhatsApp" description="Exigência da Meta. Fica registrado quem confirmou e quando." />
            </>
          )}
        </div>
      </div>
    </Dialog>
  );
}
