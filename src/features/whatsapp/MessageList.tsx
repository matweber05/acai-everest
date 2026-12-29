import { useEffect, useRef, useState } from 'react';
import { AlertCircle, Check, CheckCheck, Clock, Download, FileText, Loader2, Mic } from 'lucide-react';
import { formatDate, formatDateTime } from '@/lib/format';
import { cn } from '@/lib/utils';
import type { WaMedia, WaMessage } from '@/types/db';
import { fileSize, useMediaUrl } from './media';

const time = (iso: string) => new Date(iso).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });
export const dayLabel = (iso: string) => {
  const day = new Date(iso).toDateString();
  if (day === new Date().toDateString()) return 'Hoje';
  if (day === new Date(Date.now() - 86_400_000).toDateString()) return 'Ontem';
  return formatDate(iso);
};

export function Ticks({ status }: { status: string }) {
  const icon = status === 'failed' ? <AlertCircle className="h-3.5 w-3.5 text-red-600" />
    : status === 'queued' || status === 'sending' ? <Clock className="h-3 w-3" />
    : status === 'sent' || status === 'test' ? <Check className="h-3.5 w-3.5" />
    : <CheckCheck className={cn('h-3.5 w-3.5', status === 'read' && 'text-[#53bdeb]')} />;
  const label: Record<string, string> = { queued: 'Na fila', sending: 'Enviando', sent: 'Enviada', delivered: 'Entregue', read: 'Lida', failed: 'Falhou', test: 'Teste' };
  return <span className="inline-flex" title={label[status]} aria-label={label[status]}>{icon}</span>;
}

function Attachment({ media, onFetch }: { media: WaMedia; onFetch?: () => Promise<void> }) {
  const { data: url, isError } = useMediaUrl(media);
  const [fetching, setFetching] = useState(false);
  const name = media.filename ?? 'arquivo';
  if (!media.path) {
    return (
      <div className="rounded-lg bg-black/5 px-3 py-2 text-[13px] text-[#667781]">
        {media.too_large ? 'Arquivo maior que 16 MB: peça para reenviar menor.' : 'Anexo recebido, ainda não baixado.'}
        {!media.too_large && onFetch && (
          <button type="button" disabled={fetching} className="ml-2 font-semibold text-[#027eb5]" onClick={() => { setFetching(true); void onFetch().finally(() => setFetching(false)); }}>
            {fetching ? 'Baixando…' : 'Baixar'}
          </button>
        )}
      </div>
    );
  }
  if (!url) return <div className="flex h-12 w-56 items-center justify-center text-[#667781]">{isError ? 'Anexo indisponível' : <Loader2 className="h-4 w-4 animate-spin" />}</div>;
  if (media.kind === 'image') return <a href={url} target="_blank" rel="noreferrer"><img src={url} alt={media.caption ?? 'Imagem'} className="max-h-72 w-full min-w-40 rounded-md object-cover" /></a>;
  if (media.kind === 'video') return <video controls preload="metadata" src={url} className="max-h-72 w-full rounded-md" />;
  if (media.kind === 'audio') {
    return (
      <div className="flex items-center gap-2">
        {media.voice && <Mic className="h-5 w-5 shrink-0 text-[#00a884]" aria-label="Mensagem de voz" />}
        <audio controls preload="metadata" src={url} className="h-10 w-60 min-w-0 max-w-full" />
      </div>
    );
  }
  return (
    <a href={url} target="_blank" rel="noreferrer" className="flex w-64 max-w-full items-center gap-3 rounded-lg bg-black/5 px-3 py-2.5 hover:bg-black/10">
      <FileText className="h-8 w-8 shrink-0 text-[#e5533d]" aria-hidden />
      <span className="min-w-0 flex-1">
        <span className="block truncate font-medium">{name}</span>
        <span className="text-[11.5px] uppercase text-[#667781]">{[name.includes('.') ? name.split('.').pop() : media.mime, fileSize(media.size)].filter(Boolean).join(' · ')}</span>
      </span>
      <Download className="h-4 w-4 shrink-0 text-[#667781]" aria-hidden />
    </a>
  );
}

/** Balões no padrão do WhatsApp: recebidas à esquerda, enviadas à direita, agrupadas por dia. */
export function Bubbles({ messages, onFetch }: { messages: WaMessage[]; onFetch?: (m: WaMessage) => Promise<void> }) {
  return (
    <ul className="flex flex-col gap-0.5" aria-label="Histórico da conversa">
      {messages.map((m, i) => {
        const prev = messages[i - 1];
        const newDay = !prev || new Date(prev.created_at).toDateString() !== new Date(m.created_at).toDateString();
        const first = newDay || prev.direction !== m.direction;
        const out = m.direction === 'out';
        const text = m.media ? m.media.caption : m.body;
        return (
          <li key={m.id} className="flex flex-col">
            {newDay && <span className="mx-auto my-2 rounded-lg bg-white px-3 py-1 text-[12px] font-medium text-[#54656f] shadow-sm">{dayLabel(m.created_at)}</span>}
            <div className={cn('relative min-w-0 max-w-[85%] rounded-lg px-2.5 py-1.5 text-[14.2px] leading-[1.35] text-[#111b21] shadow-[0_1px_0.5px_rgba(11,20,26,.13)] sm:max-w-[70%]',
              out ? 'self-end bg-[#d9fdd3]' : 'self-start bg-white', first && 'mt-1.5', first && (out ? 'rounded-tr-none' : 'rounded-tl-none'))}>
              {first && <span aria-hidden className={cn('absolute top-0 h-2.5 w-2', out ? '-right-2 bg-[#d9fdd3] [clip-path:polygon(0_0,100%_0,0_100%)]' : '-left-2 bg-white [clip-path:polygon(0_0,100%_0,100%_100%)]')} />}
              {out && first && <p className="text-[12.5px] font-semibold text-acai-700">{m.author_name ?? 'Lila'}</p>}
              {m.media && <div className="mb-1"><Attachment media={m.media} onFetch={onFetch && !out ? () => onFetch(m) : undefined} /></div>}
              {text && <p className="whitespace-pre-wrap break-words">{text}</p>}
              {m.payload?.options && (
                <div className="mt-1.5 space-y-px border-t border-black/10 pt-1 text-center text-[13.5px] text-[#027eb5]">
                  {m.payload.options.map((o) => <p key={o.id} className="py-0.5">{o.title}</p>)}
                </div>
              )}
              <p className="ml-6 mt-0.5 flex items-center justify-end gap-1 text-[11px] text-[#667781]" title={formatDateTime(m.created_at)}>
                {time(m.created_at)}{out && <Ticks status={m.status} />}
              </p>
              {m.error && <p className="text-[11.5px] font-semibold text-red-600">{m.error}</p>}
            </div>
          </li>
        );
      })}
    </ul>
  );
}

/** Área rolável que acompanha as mensagens novas, sem puxar quem está lendo o histórico. */
export function ChatScroll({ messages, onFetch }: { messages: WaMessage[]; onFetch?: (m: WaMessage) => Promise<void> }) {
  const ref = useRef<HTMLDivElement>(null);
  const stick = useRef(true);
  const last = messages[messages.length - 1];
  const toBottom = () => { if (stick.current && ref.current) ref.current.scrollTop = ref.current.scrollHeight; };
  useEffect(() => { if (last?.direction === 'out') stick.current = true; toBottom(); }, [last?.id, last?.direction]);
  return (
    <div ref={ref} onLoadCapture={toBottom} onScroll={(e) => { const el = e.currentTarget; stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80; }}
      className="min-h-0 flex-1 overflow-y-auto bg-[#efeae2] bg-[radial-gradient(rgba(11,20,26,.045)_1px,transparent_1px)] px-3 py-3 [background-size:18px_18px] sm:px-[6%]">
      <Bubbles messages={messages} onFetch={onFetch} />
    </div>
  );
}
