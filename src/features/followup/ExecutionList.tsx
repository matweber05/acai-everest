import { useState } from 'react';
import { MessageCircle } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { Link } from 'react-router-dom';
import { toast } from 'sonner';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDateTime } from '@/lib/format';
import { supabase } from '@/lib/supabase';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Textarea } from '@/components/ui/form';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import { EXEC_STATUS, MESSAGE_STATUS, type Execution } from './data';

type Action = 'pause' | 'cancel' | 'resume' | 'approve' | 'result' | 'run_now';
const ASK: Partial<Record<Action, { title: string; label: string; button: string; required?: boolean }>> = {
  pause: { title: 'Pausar follow-up', label: 'Motivo', button: 'Pausar' },
  cancel: { title: 'Cancelar follow-up', label: 'Motivo', button: 'Cancelar follow-up' },
  result: { title: 'Registrar resultado', label: 'O que aconteceu?', button: 'Salvar', required: true },
};
const active = ['scheduled', 'awaiting_approval'];
const stopped = ['paused', 'blocked', 'error'];

export function ExecutionList({ storeId, items, role = 'admin', canManage = true, reps, empty = 'Nenhum follow-up.' }: {
  storeId: string; items: Execution[]; role?: 'admin' | 'rep'; canManage?: boolean; reps?: { id: string; name: string }[]; empty?: string;
}) {
  const qc = useQueryClient();
  const [asking, setAsking] = useState<{ e: Execution; action: Action } | null>(null);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState<string | null>(null);

  const run = async (e: Execution, action: Action | 'assign', extra: Record<string, unknown> = {}) => {
    setBusy(e.id);
    const { error } = await supabase.rpc(role === 'admin' ? 'admin_fu_action' : 'rep_fu_action', { p_store: storeId, p_id: e.id, p_action: action, ...extra });
    setBusy(null);
    if (error) { toast.error(errorMessage(error)); return; }
    setAsking(null); setNote('');
    toast.success('Follow-up atualizado.');
    await qc.invalidateQueries();
  };
  const ask = asking && ASK[asking.action];

  if (!items.length) return <p className="px-4 py-8 text-center text-[13.5px] text-ink-muted">{empty}</p>;
  return (
    <>
      <ul className="divide-y divide-line">
        {items.map((e) => (
          <li key={e.id} className="space-y-2 p-4">
            <div className="flex flex-wrap items-start justify-between gap-2">
              <div className="min-w-0">
                <p className="truncate text-[14.5px] font-semibold text-ink">{e.contact_label}</p>
                <p className="text-[12.5px] text-ink-muted">{[e.automation_name, e.representative_name ?? 'sem responsável', e.phone && `+${e.phone}`].filter(Boolean).join(' · ')}</p>
              </div>
              <div className="flex flex-wrap gap-1">
                <Badge tone={EXEC_STATUS[e.status].tone}>{EXEC_STATUS[e.status].label}</Badge>
                {e.replied_at && <Badge tone="success">Respondeu</Badge>}
                {e.converted_at && <Badge tone="success">Convertido · {formatBRL(e.converted_value ?? 0)}</Badge>}
                {e.is_test && <Badge tone="danger">Teste</Badge>}
              </div>
            </div>
            {(e.next_run_at || e.stop_reason) && (
              <p className="text-[13px]">{e.next_run_at ? <>Próxima mensagem (etapa {e.next_position}): <strong>{formatDateTime(e.next_run_at)}</strong></> : <span className="text-ink-muted">Motivo: {e.stop_reason}</span>}</p>
            )}
            {active.includes(e.status) && e.preview && <p className="whitespace-pre-wrap rounded-lg bg-[#d9fdd3] px-3 py-2 text-[13px] text-[#111b21]">{e.preview}</p>}
            {e.result && <p className="text-[13px]"><span className="text-ink-muted">Resultado:</span> {e.result}</p>}
            {e.history.some((h) => h.sent_at) && (
              <details className="text-[12.5px]">
                <summary className="cursor-pointer text-acai-700">Histórico de mensagens</summary>
                <ul className="mt-1 space-y-1">
                  {e.history.filter((h) => h.sent_at).map((h) => (
                    <li key={h.position} className="rounded-lg bg-surface px-2 py-1">
                      <span className="font-medium">Etapa {h.position}</span> · {formatDateTime(h.sent_at!)} · {MESSAGE_STATUS[h.status ?? ''] ?? h.status}{h.error ? ` · ${h.error}` : ''}
                      <p className="text-ink-muted">{h.body}</p>
                    </li>
                  ))}
                </ul>
              </details>
            )}
            <div className="flex flex-wrap items-center gap-2">
              {e.status === 'awaiting_approval' && canManage && <Button size="sm" loading={busy === e.id} onClick={() => void run(e, 'approve')}>Aprovar envio</Button>}
              {e.is_test && e.status === 'scheduled' && <Button size="sm" loading={busy === e.id} onClick={() => void run(e, 'run_now')}>Adiantar etapa</Button>}
              {active.includes(e.status) && canManage && <Button size="sm" variant="secondary" onClick={() => setAsking({ e, action: 'pause' })}>Pausar</Button>}
              {stopped.includes(e.status) && role === 'admin' && <Button size="sm" variant="secondary" loading={busy === e.id} onClick={() => void run(e, 'resume')}>Retomar</Button>}
              {[...active, ...stopped].includes(e.status) && canManage && <Button size="sm" variant="ghost" onClick={() => setAsking({ e, action: 'cancel' })}>Cancelar</Button>}
              <Button size="sm" variant="ghost" onClick={() => { setNote(e.result ?? ''); setAsking({ e, action: 'result' }); }}>Registrar resultado</Button>
              {e.conversation_id && <Link className="inline-flex items-center gap-1 text-[13px] font-medium text-acai-700" to={`/whatsapp?conversa=${e.conversation_id}`}><MessageCircle className="h-4 w-4" />Abrir conversa</Link>}
              {role === 'rep' && !e.conversation_id && e.phone && <StartConversationButton storeId={storeId} variant="ghost"
                initial={{ phone: e.phone.replace(/^55/, ''), name: e.contact_label, leadId: e.lead_id ?? undefined, customerId: e.customer_id ?? undefined }} />}
              {reps && (
                <select aria-label={`Responsável por ${e.contact_label}`} className="ml-auto h-8 rounded-lg border border-line bg-white px-2 text-[12.5px]" value={e.representative_id ?? ''}
                  onChange={(x) => void run(e, 'assign', { p_representative: x.target.value || null })}>
                  <option value="">Sem responsável</option>
                  {reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
                </select>
              )}
            </div>
          </li>
        ))}
      </ul>
      {ask && asking && (
        <Dialog open onOpenChange={(o) => { if (!o) { setAsking(null); setNote(''); } }} title={ask.title} description={asking.e.contact_label}
          footer={<><Button variant="secondary" onClick={() => { setAsking(null); setNote(''); }}>Voltar</Button>
            <Button loading={busy === asking.e.id} disabled={ask.required && !note.trim()} onClick={() => void run(asking.e, asking.action, { p_note: note })}>{ask.button}</Button></>}>
          <Field label={ask.label}>{(p) => <Textarea {...p} rows={3} maxLength={300} value={note} onChange={(x) => setNote(x.target.value)} />}</Field>
        </Dialog>
      )}
    </>
  );
}
