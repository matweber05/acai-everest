import { useState } from 'react';
import { Bot, FileText, Send, UserRound } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useRpc, useWaConversation } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDateTime } from '@/lib/format';
import { QUALIFICATION_LABEL, QUALIFICATION_TONE, WA_SOURCE_LABEL } from '@/lib/labels';
import { cn } from '@/lib/utils';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import type { WaMessage } from '@/types/db';
import { waAdmin } from './api';
import { NewConversationDialog } from './NewConversationDialog';
import { WindowStatus } from './WindowStatus';

const DELIVERY: Record<string, string> = { queued: 'na fila', sending: 'enviando', sent: 'enviada', delivered: 'entregue', read: 'lida', failed: 'falhou', test: 'teste' };

export function Bubbles({ messages }: { messages: WaMessage[] }) {
  return (
    <ul className="space-y-2" aria-label="Histórico da conversa">
      {messages.map((m) => (
        <li key={m.id} className={cn('flex', m.direction === 'out' ? 'justify-end' : 'justify-start')}>
          <div className={cn('max-w-[85%] rounded-2xl px-3 py-2 text-sm', m.direction === 'out' ? 'bg-acai-50' : 'bg-surface')}>
            <p className="whitespace-pre-wrap break-words">{m.body}</p>
            {m.payload?.options && <p className="mt-1 text-[12px] text-ink-muted">Opções: {m.payload.options.map((o) => o.title).join(' · ')}</p>}
            <p className={cn('mt-1 text-[11px]', m.status === 'failed' ? 'font-semibold text-red-600' : 'text-ink-soft')}>
              {[formatDateTime(m.created_at), m.direction === 'out' ? (m.author_name ?? 'Bot') : null, m.direction === 'out' ? DELIVERY[m.status] : null, m.error].filter(Boolean).join(' · ')}
            </p>
          </div>
        </li>
      ))}
    </ul>
  );
}

/** Histórico, origem e atendimento humano de uma conversa. */
export function ConversationView({ storeId, id }: { storeId: string; id: string }) {
  const qc = useQueryClient();
  const { data, isLoading, error } = useWaConversation(storeId, id);
  const take = useRpc<Record<string, unknown>>('admin_wa_take');
  const release = useRpc<Record<string, unknown>>('admin_wa_release');
  const send = useRpc<Record<string, unknown>>('admin_wa_send');
  const [text, setText] = useState('');
  const [templating, setTemplating] = useState(false);
  if (error) return <ErrorState error={error} />;
  if (isLoading || !data) return <Spinner />;
  const c = data.conversation;
  const args = { p_store: storeId, p_id: id };

  // envia o que ficou na fila (conversas de teste não têm envio)
  const flush = async () => {
    if (c.is_test) return;
    try {
      const r = await waAdmin<{ failed: number }>({ action: 'dispatch', store_id: storeId, conversation_id: id });
      if (r.failed) toast.error('A Meta recusou o envio. Veja o motivo no histórico.');
    } catch (e) { toast.error(errorMessage(e)); }
    await qc.invalidateQueries();
  };
  const run = (p: Promise<unknown>, ok: string) => p.then(async () => { toast.success(ok); await flush(); }).catch((e) => toast.error(errorMessage(e)));
  const onSend = () => send.mutateAsync({ ...args, p_text: text }).then(async () => { setText(''); await flush(); }).catch((e) => toast.error(errorMessage(e)));

  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-center gap-1.5">
        <Badge tone={QUALIFICATION_TONE[c.qualification_status]}>{QUALIFICATION_LABEL[c.qualification_status]}</Badge>
        <Badge tone="acai">{WA_SOURCE_LABEL[c.source]}</Badge>
        <Badge tone={c.mode === 'human' ? 'warning' : 'info'}>{c.mode === 'human' ? `Atendimento humano${data.assigned_name ? ` · ${data.assigned_name}` : ''}` : 'Com o bot'}</Badge>
        {c.opted_out_at && <Badge tone="danger">Pediu para parar</Badge>}
        {c.is_test && <Badge tone="danger">Teste</Badge>}
        {!c.is_test && <WindowStatus lastInboundAt={c.last_inbound_at} />}
      </div>
      <p className="text-[13px]"><span className="text-ink-muted">Vendedor responsável:</span> {data.representative_name ?? 'sem responsável'}</p>
      <p className="text-[12.5px] text-ink-muted">
        {[c.handoff_reason && `Motivo: ${c.handoff_reason}`, `Primeira mensagem em ${formatDateTime(c.first_message_at)}`,
          c.consent_at ? `Aceitou o aviso ${c.privacy_notice_version} em ${formatDateTime(c.consent_at)}` : 'Aviso de privacidade ainda não aceito',
          c.referral && `Anúncio: ${[c.referral.headline, c.referral.source_id].filter(Boolean).join(' · ')}`].filter(Boolean).join(' · ')}
      </p>
      <div className="max-h-80 overflow-y-auto rounded-xl border border-line p-3"><Bubbles messages={data.messages} /></div>
      {!c.is_test && !c.opted_out_at && c.phone && (
        <Button variant="secondary" size="sm" onClick={() => setTemplating(true)}><FileText className="h-4 w-4" />Enviar modelo aprovado</Button>
      )}
      {templating && c.phone && (
        <NewConversationDialog storeId={storeId} initial={{ phone: c.phone.replace(/^55/, ''), name: c.profile_name ?? '', leadId: c.lead_id ?? undefined, customerId: c.customer_id ?? undefined }}
          onClose={() => setTemplating(false)} />
      )}
      {c.mode === 'bot' ? (
        <Button variant="secondary" loading={take.isPending} onClick={() => run(take.mutateAsync(args), 'Atendimento assumido. O bot não responde mais.')}>
          <UserRound className="h-4 w-4" />Assumir atendimento
        </Button>
      ) : (
        <div className="space-y-2">
          {data.window_open && !c.opted_out_at ? (
            <div className="flex flex-col gap-2 sm:flex-row sm:items-end">
              <Textarea rows={2} maxLength={1000} value={text} onChange={(e) => setText(e.target.value)} aria-label="Resposta" placeholder="Escreva sua resposta" />
              <Button onClick={onSend} loading={send.isPending} disabled={!text.trim()}><Send className="h-4 w-4" />Enviar</Button>
            </div>
          ) : (
            <p className="rounded-xl bg-surface p-3 text-[13px] text-ink-muted">
              {c.opted_out_at ? 'Este contato pediu para não receber mensagens.' : 'A janela de 24 horas está fechada: o texto livre fica bloqueado. Envie um modelo aprovado.'}
            </p>
          )}
          {!c.opted_out_at && (
            <Button variant="secondary" size="sm" loading={release.isPending} onClick={() => run(release.mutateAsync(args), 'Conversa devolvida ao bot.')}>
              <Bot className="h-4 w-4" />Devolver ao bot
            </Button>
          )}
        </div>
      )}
    </div>
  );
}
