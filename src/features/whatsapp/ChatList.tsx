import { useState } from 'react';
import { MessageCirclePlus } from 'lucide-react';
import { QUALIFICATION_LABEL, QUALIFICATION_TONE, WA_SOURCE_LABEL } from '@/lib/labels';
import { cn } from '@/lib/utils';
import { Badge } from '@/components/ui/badge';
import { Select } from '@/components/ui/form';
import { SearchInput } from '@/components/ui/misc';
import type { WaConversationRow } from '@/types/db';
import { Avatar } from './Avatar';
import { chatTitle } from './chatTitle';
import { preview } from './media';
import { dayLabel } from './MessageList';
import { isUnread, useSeen } from './unread';

const when = (iso: string) => (dayLabel(iso) === 'Hoje' ? new Date(iso).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' }) : dayLabel(iso));
/** Esperando resposta da equipe. */
const waiting = (c: WaConversationRow) => c.mode === 'human' && c.last_direction === 'in' && !c.opted_out_at;

type Filter = 'all' | 'waiting' | 'team' | 'bot';
const FILTERS: [Filter, string][] = [['all', 'Todas'], ['waiting', 'Aguardando'], ['team', 'Com a equipe'], ['bot', 'Com a Lila']];

export function ChatList({ storeId, rows: all, openId, onOpen, onNew }: { storeId: string; rows: WaConversationRow[]; openId: string | null; onOpen: (id: string) => void; onNew: () => void }) {
  const seen = useSeen(storeId);
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [qualification, setQualification] = useState('');
  const [source, setSource] = useState('');
  const t = q.trim().toLowerCase();
  const rows = all.filter((c) => (filter === 'all' || (filter === 'waiting' ? waiting(c) : filter === 'team' ? c.mode === 'human' : c.mode === 'bot'))
    && (!qualification || c.qualification_status === qualification) && (!source || c.source === source)
    && (!t || `${chatTitle(c)} ${c.contact_name ?? ''} ${c.profile_name ?? ''} ${c.wa_id} ${c.phone ?? ''} ${c.representative_name ?? ''}`.toLowerCase().includes(t)));

  return (
    <div className="flex min-h-0 flex-1 flex-col bg-white">
      <div className="space-y-2 border-b border-black/10 px-3 py-2.5">
        <div className="flex items-center gap-2">
          <SearchInput className="flex-1" placeholder="Pesquisar conversa" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar conversa" />
          <button type="button" onClick={onNew} className="grid h-10 w-10 shrink-0 place-items-center rounded-full text-[#54656f] hover:bg-black/5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400" aria-label="Nova conversa" title="Nova conversa"><MessageCirclePlus className="h-6 w-6" /></button>
        </div>
        <div className="flex flex-wrap gap-1.5">
          {FILTERS.map(([v, label]) => (
            <button key={v} type="button" aria-pressed={filter === v} onClick={() => setFilter(v)}
              className={cn('rounded-full px-3 py-1 text-[12.5px] font-medium', filter === v ? 'bg-[#d9fdd3] text-[#008069]' : 'bg-[#f0f2f5] text-[#54656f] hover:bg-[#e9edef]')}>
              {label}{v === 'waiting' && all.some(waiting) ? ` ${all.filter(waiting).length}` : ''}
            </button>
          ))}
        </div>
        <div className="grid grid-cols-2 gap-2">
          <Select value={qualification} onChange={(e) => setQualification(e.target.value)} aria-label="Qualificação">
            <option value="">Qualificação</option>
            {Object.entries(QUALIFICATION_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </Select>
          <Select value={source} onChange={(e) => setSource(e.target.value)} aria-label="Origem">
            <option value="">Origem</option>
            {Object.entries(WA_SOURCE_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </Select>
        </div>
      </div>
      {rows.length === 0 ? (
        <p className="px-6 py-10 text-center text-[13.5px] text-[#667781]">{all.length ? 'Nenhuma conversa encontrada. Ajuste os filtros.' : 'Nenhuma conversa ainda. As mensagens recebidas aparecem aqui.'}</p>
      ) : (
        <ul className="min-h-0 flex-1 overflow-y-auto" aria-label="Conversas">
          {rows.map((c) => (
            <li key={c.id}>
              <button type="button" onClick={() => onOpen(c.id)} aria-current={openId === c.id}
                className={cn('flex w-full items-center gap-3 px-3 text-left hover:bg-[#f5f6f6] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-acai-400', openId === c.id && 'bg-[#f0f2f5]')}>
                <Avatar name={chatTitle(c)} />
                <span className="min-w-0 flex-1 border-b border-black/5 py-2.5">
                  <span className="flex items-baseline justify-between gap-2">
                    <span className={cn('truncate text-[15.5px] text-[#111b21]', isUnread(c, seen) && 'font-bold')}>{chatTitle(c)}</span>
                    <span className={cn('shrink-0 text-[11.5px]', waiting(c) || isUnread(c, seen) ? 'font-semibold text-[#00a884]' : 'text-[#667781]')}>{when(c.updated_at)}</span>
                  </span>
                  <span className="flex items-center justify-between gap-2">
                    <span className="truncate text-[13px] text-[#667781]">{c.last_direction === 'out' ? '✓ ' : ''}{preview(c.last_message)}</span>
                    {isUnread(c, seen) ? <span className="shrink-0 rounded-full bg-[#25d366] px-2 py-0.5 text-[10.5px] font-bold text-white">nova</span>
                      : waiting(c) && <span className="h-3 w-3 shrink-0 rounded-full bg-[#25d366]" aria-label="Aguardando resposta" />}
                  </span>
                  <span className="block truncate text-[12px] text-[#667781]">{c.representative_name ? `Representante: ${c.representative_name}` : 'Sem representante'}</span>
                  <span className="mt-1 flex flex-wrap gap-1">
                    <Badge tone={QUALIFICATION_TONE[c.qualification_status]}>{QUALIFICATION_LABEL[c.qualification_status]}</Badge>
                    {c.failed_count > 0 && <Badge tone="danger">Falha no envio</Badge>}
                    {c.opted_out_at && <Badge tone="danger">Parou</Badge>}
                    {c.is_test && <Badge tone="danger">Teste</Badge>}
                  </span>
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
