import { useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { errorMessage } from '@/lib/errors';
import { supabase } from '@/lib/supabase';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select, Switch } from '@/components/ui/form';
import { TRIGGER_LABEL, type Automation } from './data';

/** Inclui um lead, cliente ou conversa de teste numa automação. */
export function EnrollDialog({ storeId, automations, lead, customer, conversations, onClose }: {
  storeId: string; automations: Automation[]; lead?: string; customer?: string;
  conversations?: { id: string; label: string }[]; onClose: () => void;
}) {
  const qc = useQueryClient();
  const test = !!conversations;
  const options = automations.filter((a) => a.status !== 'archived' && (test || a.status === 'active'));
  const [automation, setAutomation] = useState(options.length === 1 ? options[0].id : '');
  const [conversation, setConversation] = useState('');
  const [optIn, setOptIn] = useState(false);
  const [busy, setBusy] = useState(false);

  const submit = async () => {
    setBusy(true);
    const { error } = await supabase.rpc('admin_fu_enroll', { p_store: storeId, p_automation: automation, p_lead: lead ?? null, p_customer: customer ?? null,
      p_conversation: conversation || null, p_opt_in: optIn });
    setBusy(false);
    if (error) { toast.error(errorMessage(error)); return; }
    toast.success(test ? 'Teste criado. Veja em Execuções.' : 'Follow-up agendado.');
    await qc.invalidateQueries();
    onClose();
  };
  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} title={test ? 'Testar automação' : 'Incluir em follow-up'}
      description={test ? 'Usa uma conversa do simulador. Nada é enviado.' : undefined}
      footer={<><Button variant="secondary" onClick={onClose}>Cancelar</Button><Button loading={busy} disabled={!automation || (test && !conversation)} onClick={() => void submit()}>Incluir</Button></>}>
      <div className="space-y-4">
        {!options.length && <p className="rounded-xl bg-surface p-3 text-[13px] text-ink-muted">Nenhuma automação ativa. Ative uma em Follow-up.</p>}
        <Field label="Automação">
          {(p) => <Select {...p} value={automation} onChange={(e) => setAutomation(e.target.value)}>
            <option value="">Escolha</option>
            {options.map((a) => <option key={a.id} value={a.id}>{a.name} ({TRIGGER_LABEL[a.trigger_kind]})</option>)}
          </Select>}
        </Field>
        {test ? (
          <Field label="Conversa de teste" hint={conversations!.length ? undefined : 'Crie uma em WhatsApp → Simulador.'}>
            {(p) => <Select {...p} value={conversation} onChange={(e) => setConversation(e.target.value)}>
              <option value="">Escolha</option>
              {conversations!.map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}
            </Select>}
          </Field>
        ) : (
          <Switch checked={optIn} onChange={setOptIn} label="O contato autorizou receber mensagens"
            description="Marque só se ele autorizou. Sem autorização registrada, o envio é bloqueado." />
        )}
      </div>
    </Dialog>
  );
}
