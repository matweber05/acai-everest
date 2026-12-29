import { useEffect, useState, type DragEvent } from 'react';
import { ArrowLeft, Bot, FileText, Info, UserRound, X } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useRpc, useWaConversation } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDateTime } from '@/lib/format';
import { cn } from '@/lib/utils';
import { QUALIFICATION_LABEL, QUALIFICATION_TONE, WA_SOURCE_LABEL } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { ErrorState, Spinner } from '@/components/ui/misc';
import type { WaMessage } from '@/types/db';
import { waAdmin } from './api';
import { Avatar } from './Avatar';
import { Composer, type MediaToSend } from './Composer';
import { fileProblem } from './media';
import { ChatScroll } from './MessageList';
import { NewConversationDialog } from './NewConversationDialog';
import { NewOrderButton } from './NewOrderButton';
import { markSeen, useSeen } from './unread';
import { WindowStatus } from './WindowStatus';

const headerButton = 'grid h-10 w-10 shrink-0 place-items-center rounded-full text-[#54656f] hover:bg-black/5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400';

/** O chat de uma conversa: cabeçalho, mensagens, barra de escrita e dados do contato. */
export function ConversationView({ storeId, id, title, onBack }: { storeId: string; id: string; title: string; onBack?: () => void }) {
  const qc = useQueryClient();
  const { data, isLoading, error } = useWaConversation(storeId, id);
  const take = useRpc<Record<string, unknown>>('admin_wa_take');
  const release = useRpc<Record<string, unknown>>('admin_wa_release');
  const send = useRpc<Record<string, unknown>>('admin_wa_send');
  const sendMedia = useRpc<Record<string, unknown>>('admin_wa_send_media');
  const [templating, setTemplating] = useState(false);
  const [info, setInfo] = useState(false);
  const [file, setFile] = useState<File | null>(null);
  // com a conversa na tela, o que chegou está lido
  const lastInbound = data?.conversation.last_inbound_at ?? null;
  const seen = useSeen(storeId);
  useEffect(() => {
    const mark = () => { if (!document.hidden) markSeen(storeId, id, lastInbound); };
    mark();
    document.addEventListener('visibilitychange', mark);
    return () => document.removeEventListener('visibilitychange', mark);
  }, [storeId, id, lastInbound, seen]);
  if (error) return <div className="flex-1"><ErrorState error={error} />{onBack && <div className="text-center"><Button variant="secondary" onClick={onBack}>Voltar</Button></div>}</div>;
  if (isLoading || !data) return <div className="grid flex-1 place-items-center"><Spinner /></div>;
  const c = data.conversation;
  const args = { p_store: storeId, p_id: id };
  const canWrite = c.mode === 'human' && data.window_open && !c.opted_out_at;

  // envia o que ficou na fila (conversas de teste não têm envio)
  const flush = async () => {
    if (!c.is_test) {
      try {
        const r = await waAdmin<{ failed: number }>({ action: 'dispatch', store_id: storeId, conversation_id: id });
        if (r.failed) toast.error('A Meta recusou o envio. Veja o motivo na mensagem.');
      } catch (e) { toast.error(errorMessage(e)); }
    }
    await qc.invalidateQueries();
  };
  const run = (p: Promise<unknown>, ok: string) => p.then(async () => { toast.success(ok); await flush(); }).catch((e) => toast.error(errorMessage(e)));
  const onText = async (text: string) => { await send.mutateAsync({ ...args, p_text: text }); void flush(); };
  const onMedia = async (m: MediaToSend) => { await sendMedia.mutateAsync({ ...args, ...m }); await flush(); };
  const onFetch = async (m: WaMessage) => {
    try {
      await waAdmin({ action: 'fetch_media', store_id: storeId, conversation_id: id, message_id: m.id });
      await qc.invalidateQueries({ queryKey: ['wa-conversation', storeId, id] });
    } catch (e) { toast.error(errorMessage(e)); }
  };
  const drop = (e: DragEvent) => {
    e.preventDefault();
    const f = e.dataTransfer.files[0];
    if (!f || !canWrite) return;
    const problem = fileProblem(f);
    if (problem) toast.error(problem); else setFile(f);
  };

  return (
    <div className="relative flex min-h-0 min-w-0 flex-1">
      <section className="flex min-w-0 flex-1 flex-col" aria-label={`Conversa com ${title}`} onDragOver={(e) => e.preventDefault()} onDrop={drop}>
        <header className="flex h-[60px] shrink-0 items-center gap-2 border-b border-black/10 bg-[#f0f2f5] px-2 sm:px-3">
          {onBack && <button type="button" className={`${headerButton} lg:hidden`} onClick={onBack} aria-label="Voltar para a lista"><ArrowLeft className="h-5 w-5" /></button>}
          <button type="button" className="flex min-w-0 flex-1 items-center gap-3 text-left" onClick={() => setInfo((v) => !v)}>
            <Avatar name={title} />
            <span className="min-w-0">
              <span className="block truncate text-[15.5px] font-medium text-[#111b21]">{title}</span>
              <span className="block truncate text-[12.5px] text-[#667781]">{[c.phone && `+${c.phone}`, data.representative_name ? `Representante: ${data.representative_name}` : 'Sem representante',
                // quem assumiu só aparece quando não é o próprio representante
                c.mode === 'bot' ? 'com a Lila' : data.assigned_name !== data.representative_name && `assumida por ${data.assigned_name ?? 'a equipe'}`,
                c.is_test && 'teste'].filter(Boolean).join(' · ')}</span>
            </span>
          </button>
          {!c.is_test && <span className="hidden shrink-0 xl:block"><WindowStatus lastInboundAt={c.last_inbound_at} /></span>}
          {!c.is_test && <NewOrderButton storeId={storeId} customerId={data.order_customer_id} leadId={c.lead_id} />}
          {c.mode === 'bot'
            ? <Button size="sm" aria-label="Assumir" loading={take.isPending} onClick={() => run(take.mutateAsync(args), 'Atendimento assumido. O bot não responde mais.')}><UserRound className="h-4 w-4" /><span className="hidden sm:inline">Assumir</span></Button>
            : !c.opted_out_at && <Button size="sm" variant="secondary" loading={release.isPending} onClick={() => run(release.mutateAsync(args), 'Conversa devolvida à Lila.')}><Bot className="h-4 w-4" /><span className="hidden sm:inline">Devolver à Lila</span></Button>}
          <button type="button" className={headerButton} onClick={() => setInfo((v) => !v)} aria-label="Dados do contato" aria-pressed={info}><Info className="h-5 w-5" /></button>
        </header>

        <ChatScroll messages={data.messages} onFetch={onFetch} />

        {canWrite ? (
          <Composer folder={`${storeId}/${id}`} file={file} onFile={setFile} onText={onText} onMedia={onMedia} />
        ) : (
          <div className="flex flex-wrap items-center justify-center gap-2 bg-[#f0f2f5] px-4 py-3 text-center text-[13px] text-[#54656f]">
            <p>{c.opted_out_at ? 'Este contato pediu para não receber mensagens.'
              : c.mode === 'bot' ? 'O bot está atendendo. Clique em Assumir para escrever.'
              : 'A janela de 24 horas está fechada: o texto livre fica bloqueado. Envie um modelo aprovado.'}</p>
            {!c.is_test && !c.opted_out_at && c.phone && <Button variant="secondary" size="sm" onClick={() => setTemplating(true)}><FileText className="h-4 w-4" />Enviar modelo aprovado</Button>}
          </div>
        )}
      </section>

      {info && (
        <aside className={cn('absolute inset-y-0 right-0 z-10 w-full max-w-xs space-y-3 overflow-y-auto border-l border-black/10 bg-white p-4 text-[13px] shadow-pop', onBack && '2xl:static 2xl:shadow-none')} aria-label="Dados do contato">
          <div className="flex items-center justify-between">
            <h2 className="text-[15px] font-semibold">Dados do contato</h2>
            <button type="button" className={headerButton} onClick={() => setInfo(false)} aria-label="Fechar dados"><X className="h-5 w-5" /></button>
          </div>
          <div className="flex flex-wrap gap-1.5">
            <Badge tone={QUALIFICATION_TONE[c.qualification_status]}>{QUALIFICATION_LABEL[c.qualification_status]}</Badge>
            <Badge tone="acai">{WA_SOURCE_LABEL[c.source]}</Badge>
            {c.opted_out_at && <Badge tone="danger">Pediu para parar</Badge>}
            {c.is_test ? <Badge tone="danger">Teste</Badge> : <WindowStatus lastInboundAt={c.last_inbound_at} />}
          </div>
          <p><span className="text-ink-muted">Representante:</span> {data.representative_name ?? 'sem representante'}</p>
          {c.handoff_reason && <p><span className="text-ink-muted">Motivo:</span> {c.handoff_reason}</p>}
          <p><span className="text-ink-muted">Primeira mensagem:</span> {formatDateTime(c.first_message_at)}</p>
          <p><span className="text-ink-muted">Privacidade:</span> {c.consent_at ? `aceitou o aviso ${c.privacy_notice_version} em ${formatDateTime(c.consent_at)}` : 'aviso ainda não aceito'}</p>
          {c.referral && <p><span className="text-ink-muted">Anúncio:</span> {[c.referral.headline, c.referral.source_id].filter(Boolean).join(' · ')}</p>}
          {!c.is_test && !c.opted_out_at && c.phone && <Button variant="secondary" size="sm" onClick={() => setTemplating(true)}><FileText className="h-4 w-4" />Enviar modelo aprovado</Button>}
        </aside>
      )}
      {templating && c.phone && (
        <NewConversationDialog storeId={storeId} initial={{ phone: c.phone.replace(/^55/, ''), name: c.profile_name ?? '', leadId: c.lead_id ?? undefined, customerId: c.customer_id ?? undefined }}
          onClose={() => setTemplating(false)} />
      )}
    </div>
  );
}
