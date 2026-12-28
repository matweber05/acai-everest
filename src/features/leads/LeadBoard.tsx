import { useState, type ReactNode } from 'react';
import { KanbanSquare, List, MapPin, UserRound } from 'lucide-react';
import { cn } from '@/lib/utils';
import { LEAD_SEGMENT_LABEL, LEAD_STATUS_LABEL, LEAD_VOLUME_LABEL, QUALIFICATION_LABEL, QUALIFICATION_TONE } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Select } from '@/components/ui/form';
import { Segmented } from '@/components/ui/misc';
import { fmtPhone, LEAD_TONE, leadPlace, type LeadsView } from './shared';
import type { B2BLead, LeadStatus } from '@/types/db';

const STATUSES = Object.keys(LEAD_STATUS_LABEL) as LeadStatus[];

const COLUMN_TONE: Record<LeadStatus, string> = {
  new: 'border-t-mango-400', contacted: 'border-t-turq-400', qualified: 'border-t-acai-500', waiting: 'border-t-mango-600', won: 'border-t-leaf-500', lost: 'border-t-gray-300',
};

function daysAgo(iso: string) {
  const d = Math.floor((Date.now() - new Date(iso).getTime()) / 86400000);
  return d <= 0 ? 'hoje' : d === 1 ? 'ontem' : `há ${d} dias`;
}

export function LeadsViewToggle({ value, onChange }: { value: LeadsView; onChange: (v: LeadsView) => void }) {
  return (
    <Segmented ariaLabel="Visualização" value={value} onChange={onChange} options={[
      { value: 'kanban', label: <span className="inline-flex items-center gap-1.5"><KanbanSquare className="h-4 w-4" />Kanban</span> },
      { value: 'list', label: <span className="inline-flex items-center gap-1.5"><List className="h-4 w-4" />Lista</span> },
    ]} />
  );
}

export function QualificationBadges({ lead }: { lead: B2BLead }) {
  return (
    <>
      {lead.is_test && <Badge tone="danger">Teste</Badge>}
      {lead.qualification_status && <Badge tone={QUALIFICATION_TONE[lead.qualification_status]}>{QUALIFICATION_LABEL[lead.qualification_status]}</Badge>}
      {lead.out_of_coverage && <Badge tone="warning">Fora da área</Badge>}
    </>
  );
}

interface BoardProps {
  rows: B2BLead[];
  onOpen: (l: B2BLead) => void;
  onMove: (l: B2BLead, status: LeadStatus) => void;
  /** Botão de WhatsApp do cartão. */
  whatsapp: (l: B2BLead) => ReactNode;
  /** Nome do representante; sem a função, o cartão não mostra o responsável. */
  ownerName?: (l: B2BLead) => string | undefined;
  /** Situações para onde o lead pode ir (a atual sempre aparece). Vazio trava o cartão. */
  targets?: (l: B2BLead) => LeadStatus[];
}

/** Quadro por situação. Arraste o cartão para outra coluna (ou use o seletor no celular/teclado). */
export function LeadBoard({ rows, onOpen, onMove, whatsapp, ownerName, targets = () => STATUSES }: BoardProps) {
  const [dragId, setDragId] = useState<string | null>(null);
  const [over, setOver] = useState<LeadStatus | null>(null);
  const dragged = rows.find((r) => r.id === dragId);

  return (
    <div className="flex snap-x scroll-px-4 gap-3 overflow-x-auto p-4 pb-5" role="list" aria-label="Quadro de leads">
      {STATUSES.map((st) => {
        const items = rows.filter((l) => l.status === st);
        return (
          <section key={st} role="listitem" aria-label={`${LEAD_STATUS_LABEL[st]}: ${items.length}`}
            onDragOver={(e) => { if (dragged && targets(dragged).includes(st)) { e.preventDefault(); setOver(st); } }}
            onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setOver((o) => (o === st ? null : o)); }}
            onDrop={(e) => { e.preventDefault(); setDragId(null); setOver(null); if (dragged) onMove(dragged, st); }}
            className={cn('flex min-h-[18rem] w-[19rem] shrink-0 grow snap-start flex-col rounded-2xl border border-t-4 border-line bg-surface/70 transition-colors', COLUMN_TONE[st], over === st && 'bg-acai-50 ring-2 ring-acai-300')}>
            <header className="flex items-center justify-between px-3 py-2.5">
              <h3 className="text-[13px] font-bold text-ink">{LEAD_STATUS_LABEL[st]}</h3>
              <Badge tone={LEAD_TONE[st]}>{items.length}</Badge>
            </header>
            <ul className="flex flex-1 flex-col gap-2 px-2 pb-2">
              {items.map((l) => {
                const allowed = targets(l);
                const locked = allowed.length === 0;
                return (
                  <li key={l.id} draggable={!locked} onDragStart={(e) => { setDragId(l.id); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', l.id); }} onDragEnd={() => { setDragId(null); setOver(null); }}
                    className={cn('rounded-xl border border-line bg-white shadow-card transition hover:border-acai-300 hover:shadow-pop', !locked && 'cursor-grab active:cursor-grabbing', dragId === l.id && 'opacity-40')}>
                    <button type="button" onClick={() => onOpen(l)} className="block w-full rounded-t-xl px-3 pb-2.5 pt-3 text-left focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400">
                      <span className="flex items-baseline justify-between gap-2">
                        <span className="min-w-0 truncate text-[14px] font-semibold text-ink" title={l.business_name}>{l.business_name}</span>
                        <span className="shrink-0 text-[11.5px] text-ink-soft">{daysAgo(l.created_at)}</span>
                      </span>
                      <span className="mt-0.5 flex items-center justify-between gap-2 text-[12.5px] text-ink-muted">
                        <span className="min-w-0 truncate" title={l.contact_name}>{l.contact_name}</span>
                        <span className="shrink-0 tabular-nums">{fmtPhone(l.whatsapp)}</span>
                      </span>
                      <span className="mt-2 flex flex-wrap gap-1.5 empty:hidden">
                        {l.segment && <Badge tone="acai">{LEAD_SEGMENT_LABEL[l.segment]}</Badge>}
                        {l.monthly_volume && <Badge>{LEAD_VOLUME_LABEL[l.monthly_volume]}</Badge>}
                        <QualificationBadges lead={l} />
                      </span>
                      <span className="mt-2 flex flex-wrap items-center justify-between gap-x-3 gap-y-1 text-[12px] text-ink-soft">
                        <span className="flex min-w-0 items-center gap-1"><MapPin className="h-3 w-3 shrink-0" aria-hidden /><span className="truncate">{leadPlace(l) || '—'}</span></span>
                        {ownerName && (
                          <span className={cn('flex min-w-0 items-center gap-1', !l.representative_id && 'font-semibold text-mango-700')}>
                            <UserRound className="h-3 w-3 shrink-0" aria-hidden /><span className="truncate">{ownerName(l) ?? 'Sem responsável'}</span>
                          </span>
                        )}
                      </span>
                      {l.internal_note && <span className="mt-2 line-clamp-2 rounded-lg bg-surface px-2 py-1 text-[12px] text-ink-muted">{l.internal_note}</span>}
                    </button>
                    <div className="flex items-center gap-2 border-t border-line px-3 py-2">
                      <Select aria-label={`Mover ${l.business_name} para`} disabled={locked} className="h-7 min-w-0 flex-1 !rounded-lg !py-0 !pl-2 !pr-7 text-[12px] [background-position:right_0.4rem_center]" value={l.status} onChange={(e) => onMove(l, e.target.value as LeadStatus)}>
                        {STATUSES.filter((x) => x === l.status || allowed.includes(x)).map((x) => <option key={x} value={x}>{LEAD_STATUS_LABEL[x]}</option>)}
                      </Select>
                      {whatsapp(l)}
                    </div>
                  </li>
                );
              })}
              {items.length === 0 && <li className="flex flex-1 items-center justify-center rounded-xl border border-dashed border-line px-3 py-8 text-center text-[12.5px] text-ink-soft">Nenhum lead</li>}
            </ul>
          </section>
        );
      })}
    </div>
  );
}
