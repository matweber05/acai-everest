import { useMemo, useState } from 'react';
import { Download, Inbox, KanbanSquare, List, Mail, MapPin, MessageCircle, UserCheck, UserPlus } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useCustomer, useLeads, useRpc } from '@/lib/api';
import { downloadCSV } from '@/lib/csv';
import { errorMessage } from '@/lib/errors';
import { formatDate, formatDateTime, formatDocument } from '@/lib/format';
import { cn } from '@/lib/utils';
import { LEAD_HAS_BUSINESS_LABEL, LEAD_SEGMENT_LABEL, LEAD_STATUS_LABEL, LEAD_VOLUME_LABEL } from '@/lib/labels';
import { Badge, type Tone } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select, Textarea } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Segmented, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { ConvertLeadDialog } from './ConvertLeadDialog';
import type { B2BLead, LeadStatus } from '@/types/db';

const TONE: Record<LeadStatus, Tone> = { new: 'warning', contacted: 'info', qualified: 'acai', won: 'success', lost: 'neutral' };
const STATUSES = Object.keys(LEAD_STATUS_LABEL) as LeadStatus[];

const fmtPhone = (d: string) => (d.length === 11 ? `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}` : `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`);
const waLink = (d: string, name: string) => `https://wa.me/55${d}?text=${encodeURIComponent(`Olá, ${name.split(' ')[0]}! Aqui é da Açaí Everest. Recebemos seu cadastro pelo site e gostaria de entender melhor o seu negócio.`)}`;

export default function LeadsPage() {
  const { isAdmin } = useAuth();
  const { data = [], isLoading, error, refetch } = useLeads(isAdmin);
  const [tab, setTab] = useState<'all' | LeadStatus>('all');
  const [q, setQ] = useState('');
  const [segment, setSegment] = useState('');
  const [uf, setUf] = useState('');
  const [open, setOpen] = useState<B2BLead | null>(null);
  const [convert, setConvert] = useState<Conversion | null>(null);
  const [view, setViewState] = useState<'kanban' | 'list'>(() => { try { return localStorage.getItem('acai.leadsView') === 'list' ? 'list' : 'kanban'; } catch { return 'kanban'; } });
  const setView = (v: 'kanban' | 'list') => { setViewState(v); try { localStorage.setItem('acai.leadsView', v); } catch { /* sem armazenamento */ } };

  const counts = useMemo(() => {
    const c: Record<string, number> = { all: data.length };
    for (const l of data) c[l.status] = (c[l.status] ?? 0) + 1;
    return c;
  }, [data]);
  const ufs = useMemo(() => [...new Set(data.map((l) => l.state))].sort(), [data]);

  const rows = useMemo(() => {
    const t = q.trim().toLowerCase();
    const td = t.replace(/\D/g, '');
    return data.filter((l) =>
      (view === 'kanban' || tab === 'all' || l.status === tab) && (!segment || l.segment === segment) && (!uf || l.state === uf)
      && (!t || `${l.contact_name} ${l.business_name} ${l.email} ${l.city}`.toLowerCase().includes(t) || (td.length >= 3 && (l.whatsapp.includes(td) || (l.cnpj ?? '').includes(td)))));
  }, [data, view, tab, q, segment, uf]);
  const { slice, page, pages, setPage, total } = usePagination(rows);

  if (!isAdmin) return <EmptyState icon={<Inbox className="h-7 w-7" />} title="Acesso restrito" description="Apenas administradores podem ver os leads." />;

  return (
    <>
      <PageHeader title="Leads" description="Estabelecimentos que pediram contato pela landing page. Acompanhe o atendimento de cada um."
        actions={<><Segmented ariaLabel="Visualização" value={view} onChange={setView} options={[{ value: 'kanban', label: <span className="inline-flex items-center gap-1.5"><KanbanSquare className="h-4 w-4" />Kanban</span> }, { value: 'list', label: <span className="inline-flex items-center gap-1.5"><List className="h-4 w-4" />Lista</span> }]} /><Button variant="secondary" disabled={!rows.length} onClick={() => downloadCSV('leads', rows, [
          { header: 'Recebido em', value: (r: B2BLead) => formatDateTime(r.created_at) }, { header: 'Situação', value: (r) => LEAD_STATUS_LABEL[r.status] },
          { header: 'Responsável', value: (r) => r.contact_name }, { header: 'WhatsApp', value: (r) => fmtPhone(r.whatsapp) }, { header: 'E-mail', value: (r) => r.email },
          { header: 'Estabelecimento', value: (r) => r.business_name }, { header: 'CNPJ', value: (r) => formatDocument(r.cnpj) }, { header: 'Segmento', value: (r) => LEAD_SEGMENT_LABEL[r.segment] },
          { header: 'Cidade', value: (r) => r.city }, { header: 'UF', value: (r) => r.state }, { header: 'Negócio', value: (r) => LEAD_HAS_BUSINESS_LABEL[r.has_business] },
          { header: 'Demanda', value: (r) => LEAD_VOLUME_LABEL[r.monthly_volume] }, { header: 'Mensagem', value: (r) => r.message }, { header: 'Origem', value: (r) => r.source },
          { header: 'Campanha', value: (r) => r.campaign }, { header: 'Observação interna', value: (r) => r.internal_note },
        ])}><Download className="h-4 w-4" />CSV</Button></>} />
      <Card>
        <div className="space-y-3 border-b border-line p-4">
          {view === 'list' && <Segmented ariaLabel="Situação" value={tab} onChange={setTab} options={[{ value: 'all', label: `Todos (${counts.all ?? 0})` },
            ...STATUSES.map((s) => ({ value: s, label: `${LEAD_STATUS_LABEL[s]} (${counts[s] ?? 0})` }))]} />}
          <div className="flex flex-col gap-2 sm:flex-row">
            <SearchInput className="flex-1" placeholder="Buscar por nome, empresa, e-mail, cidade, WhatsApp ou CNPJ" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar lead" />
            <Select className="sm:w-52" value={segment} onChange={(e) => setSegment(e.target.value)} aria-label="Segmento">
              <option value="">Todos os segmentos</option>
              {Object.entries(LEAD_SEGMENT_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>
            <Select className="sm:w-48" value={uf} onChange={(e) => setUf(e.target.value)} aria-label="Estado">
              <option value="">Todos os estados</option>
              {ufs.map((u) => <option key={u} value={u}>{u}</option>)}
            </Select>
          </div>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : view === 'kanban' && data.length > 0 ? <Board rows={rows} onOpen={setOpen} onConvert={setConvert} /> : rows.length === 0 ? (
          <EmptyState icon={<Inbox className="h-7 w-7" />} title={data.length ? 'Nenhum lead encontrado' : 'Nenhum lead recebido ainda'}
            description={data.length ? 'Ajuste os filtros para ver outros leads.' : 'Quando alguém preencher o formulário da landing page, o cadastro aparece aqui.'} />
        ) : (
          <>
            <Table>
              <THead><tr><TH>Recebido</TH><TH>Estabelecimento</TH><TH className="hidden md:table-cell">Responsável</TH><TH className="hidden lg:table-cell">Local</TH><TH className="hidden lg:table-cell">Demanda</TH><TH>Situação</TH></tr></THead>
              <TBody>
                {slice.map((l) => (
                  <TR key={l.id} className="cursor-pointer" onClick={() => setOpen(l)}>
                    <TD className="whitespace-nowrap text-ink-muted">{formatDate(l.created_at)}</TD>
                    <TD>
                      <button type="button" className="text-left font-medium hover:text-acai-700 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400" onClick={(e) => { e.stopPropagation(); setOpen(l); }}>{l.business_name}</button>
                      <div className="text-[12px] text-ink-muted">{LEAD_SEGMENT_LABEL[l.segment]}</div>
                    </TD>
                    <TD className="hidden md:table-cell"><div>{l.contact_name}</div><div className="text-[12px] text-ink-muted">{fmtPhone(l.whatsapp)}</div></TD>
                    <TD className="hidden lg:table-cell">{l.city} - {l.state}</TD>
                    <TD className="hidden lg:table-cell">{LEAD_VOLUME_LABEL[l.monthly_volume]}</TD>
                    <TD><Badge tone={TONE[l.status]}>{LEAD_STATUS_LABEL[l.status]}</Badge></TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="leads" />
          </>
        )}
      </Card>
      {open && <LeadDialog key={open.id} lead={data.find((l) => l.id === open.id) ?? open} onClose={() => setOpen(null)} onConvert={(c) => { setOpen(null); setConvert(c); }} />}
      {convert && <ConvertLeadDialog key={convert.lead.id} {...convert} onClose={() => setConvert(null)} />}
    </>
  );
}

function Info({ label, children }: { label: string; children: React.ReactNode }) {
  return <div><dt className="text-[12px] font-medium text-ink-muted">{label}</dt><dd className="mt-0.5 break-words text-sm text-ink">{children || '—'}</dd></div>;
}

type Conversion = { lead: B2BLead; note?: string; onSkip?: () => void };

/** Atalho para o cadastro do cliente criado a partir do lead (troca de loja se preciso). */
function CustomerLink({ id }: { id: string }) {
  const { memberships, setStoreId } = useAuth();
  const navigate = useNavigate();
  const { data: c } = useCustomer(id);
  if (!c) return <p className="text-sm text-ink-muted">Já cadastrado como cliente.</p>;
  const loja = memberships.find((m) => m.store.id === c.store_id)?.store.name;
  return (
    <Button variant="secondary" size="sm" onClick={() => { setStoreId(c.store_id); navigate(`/clientes/${c.id}`); }}>
      <UserCheck className="h-4 w-4" />Ver cliente {c.code}{loja ? ` · ${loja}` : ''}
    </Button>
  );
}

function LeadDialog({ lead, onClose, onConvert }: { lead: B2BLead; onClose: () => void; onConvert: (c: Conversion | null) => void }) {
  const [status, setStatus] = useState<LeadStatus>(lead.status);
  const [note, setNote] = useState(lead.internal_note ?? '');
  const save = useRpc<{ p_id: string; p_status: string; p_note: string }>('update_b2b_lead');
  const dirty = status !== lead.status || note.trim() !== (lead.internal_note ?? '');

  const persist = () => save.mutateAsync({ p_id: lead.id, p_status: status, p_note: note })
    .then(() => { toast.success('Lead atualizado.'); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));
  // ao passar para "Virou cliente", pede confirmação do cadastro antes de salvar
  const onSave = () => {
    if (status === 'won' && lead.status !== 'won' && !lead.customer_id) onConvert({ lead, note, onSkip: () => { persist(); onConvert(null); } });
    else persist();
  };

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title={lead.business_name}
      description={`Recebido em ${formatDateTime(lead.created_at)}`}
      footer={<><Button variant="secondary" onClick={onClose}>Fechar</Button><Button onClick={onSave} loading={save.isPending} disabled={!dirty}>Salvar</Button></>}>
      <div className="space-y-5">
        <div className="flex flex-wrap gap-2">
          <a href={waLink(lead.whatsapp, lead.contact_name)} target="_blank" rel="noopener noreferrer"><Button variant="success" size="sm"><MessageCircle className="h-4 w-4" />Chamar no WhatsApp</Button></a>
          <a href={`mailto:${lead.email}`}><Button variant="secondary" size="sm"><Mail className="h-4 w-4" />Enviar e-mail</Button></a>
          {lead.customer_id ? <CustomerLink id={lead.customer_id} />
            : lead.status === 'won' && <Button variant="secondary" size="sm" onClick={() => onConvert({ lead })}><UserPlus className="h-4 w-4" />Cadastrar como cliente</Button>}
        </div>
        <dl className="grid gap-4 sm:grid-cols-2">
          <Info label="Responsável">{lead.contact_name}</Info>
          <Info label="WhatsApp">{fmtPhone(lead.whatsapp)}</Info>
          <Info label="E-mail">{lead.email}</Info>
          <Info label="CNPJ">{formatDocument(lead.cnpj)}</Info>
          <Info label="Segmento">{LEAD_SEGMENT_LABEL[lead.segment]}</Info>
          <Info label="Localização">{lead.city} - {lead.state}</Info>
          <Info label="Situação do negócio">{LEAD_HAS_BUSINESS_LABEL[lead.has_business]}</Info>
          <Info label="Demanda estimada">{LEAD_VOLUME_LABEL[lead.monthly_volume]}</Info>
          {lead.source && <Info label="Origem">{lead.source}{lead.campaign ? ` · ${lead.campaign}` : ''}</Info>}
        </dl>
        {lead.message && <div className="rounded-xl bg-surface p-3 text-sm"><p className="mb-1 text-[12px] font-medium text-ink-muted">Mensagem do cliente</p><p className="whitespace-pre-wrap break-words">{lead.message}</p></div>}
        <div className="grid gap-4 border-t border-line pt-4">
          <Field label="Situação do atendimento" hint={lead.status_changed_at ? `Alterada em ${formatDateTime(lead.status_changed_at)}` : undefined}>
            {(p) => <Select {...p} value={status} onChange={(e) => setStatus(e.target.value as LeadStatus)}>{STATUSES.map((s) => <option key={s} value={s}>{LEAD_STATUS_LABEL[s]}</option>)}</Select>}
          </Field>
          <Field label="Observação interna" hint="Visível só para administradores.">
            {(p) => <Textarea {...p} rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Ex.: liguei, pediu proposta para a próxima semana" />}
          </Field>
        </div>
      </div>
    </Dialog>
  );
}

const COLUMN_TONE: Record<LeadStatus, string> = {
  new: 'border-t-mango-400', contacted: 'border-t-turq-400', qualified: 'border-t-acai-500', won: 'border-t-leaf-500', lost: 'border-t-gray-300',
};

function daysAgo(iso: string) {
  const d = Math.floor((Date.now() - new Date(iso).getTime()) / 86400000);
  return d <= 0 ? 'hoje' : d === 1 ? 'ontem' : `há ${d} dias`;
}

/** Quadro por situação. Arraste o cartão para outra coluna (ou use "Mover para" no celular/teclado). */
function Board({ rows, onOpen, onConvert }: { rows: B2BLead[]; onOpen: (l: B2BLead) => void; onConvert: (c: Conversion | null) => void }) {
  const qc = useQueryClient();
  const move = useRpc<{ p_id: string; p_status: string; p_note: string }>('update_b2b_lead');
  const [dragId, setDragId] = useState<string | null>(null);
  const [over, setOver] = useState<LeadStatus | null>(null);

  const moveTo = (lead: B2BLead, status: LeadStatus) => {
    if (lead.status === status) return;
    if (status === 'won' && !lead.customer_id) onConvert({ lead, onSkip: () => { apply(lead, status); onConvert(null); } });
    else apply(lead, status);
  };

  const apply = (lead: B2BLead, status: LeadStatus) => {
    const snapshot = qc.getQueryData<B2BLead[]>(['b2b-leads']);
    // atualiza na hora; se o servidor recusar, volta ao estado anterior
    qc.setQueryData<B2BLead[]>(['b2b-leads'], (old) => old?.map((l) => (l.id === lead.id ? { ...l, status, status_changed_at: new Date().toISOString() } : l)));
    // a observação interna é reenviada para não ser apagada (a função substitui o valor)
    move.mutate({ p_id: lead.id, p_status: status, p_note: lead.internal_note ?? '' }, {
      onSuccess: () => toast.success(`${lead.business_name} → ${LEAD_STATUS_LABEL[status]}`),
      onError: (e) => { qc.setQueryData(['b2b-leads'], snapshot); toast.error(errorMessage(e)); },
    });
  };

  return (
    <div className="flex snap-x gap-3 overflow-x-auto p-4 pb-5 lg:grid lg:grid-cols-5 lg:overflow-visible" role="list" aria-label="Quadro de leads">
      {STATUSES.map((st) => {
        const items = rows.filter((l) => l.status === st);
        return (
          <section key={st} role="listitem" aria-label={`${LEAD_STATUS_LABEL[st]}: ${items.length}`}
            onDragOver={(e) => { if (dragId) { e.preventDefault(); setOver(st); } }}
            onDragLeave={() => setOver((o) => (o === st ? null : o))}
            onDrop={(e) => { e.preventDefault(); const l = rows.find((r) => r.id === dragId); setDragId(null); setOver(null); if (l) moveTo(l, st); }}
            className={cn('flex min-h-[18rem] w-[17rem] shrink-0 snap-start flex-col rounded-2xl border border-t-4 border-line bg-surface/70 transition-colors lg:w-auto lg:min-w-0', COLUMN_TONE[st], over === st && 'bg-acai-50 ring-2 ring-acai-300')}>
            <header className="flex items-center justify-between px-3 py-2.5">
              <h3 className="text-[13px] font-bold text-ink">{LEAD_STATUS_LABEL[st]}</h3>
              <Badge tone={TONE[st]}>{items.length}</Badge>
            </header>
            <ul className="flex flex-1 flex-col gap-2 px-2 pb-2">
              {items.map((l) => (
                <li key={l.id} draggable onDragStart={(e) => { setDragId(l.id); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', l.id); }} onDragEnd={() => { setDragId(null); setOver(null); }}
                  className={cn('cursor-grab rounded-xl border border-line bg-white p-3 shadow-card transition hover:border-acai-300 hover:shadow-pop active:cursor-grabbing', dragId === l.id && 'opacity-40')}>
                  <button type="button" onClick={() => onOpen(l)} className="block w-full text-left focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400 rounded-md">
                    <span className="block text-[14px] font-semibold leading-snug text-ink">{l.business_name}</span>
                    <span className="mt-0.5 block text-[12.5px] text-ink-muted">{l.contact_name} · {fmtPhone(l.whatsapp)}</span>
                    <span className="mt-2 flex flex-wrap gap-1.5">
                      <Badge tone="acai">{LEAD_SEGMENT_LABEL[l.segment]}</Badge>
                      <Badge>{LEAD_VOLUME_LABEL[l.monthly_volume]}</Badge>
                    </span>
                    <span className="mt-2 flex items-center justify-between text-[12px] text-ink-soft">
                      <span className="inline-flex items-center gap-1"><MapPin className="h-3 w-3" aria-hidden />{l.city} - {l.state}</span>
                      <span>{daysAgo(l.created_at)}</span>
                    </span>
                    {l.internal_note && <span className="mt-2 block line-clamp-2 rounded-lg bg-surface px-2 py-1 text-[12px] text-ink-muted">{l.internal_note}</span>}
                  </button>
                  <div className="mt-2 flex items-center gap-2 border-t border-line pt-2">
                    <a href={waLink(l.whatsapp, l.contact_name)} target="_blank" rel="noopener noreferrer" aria-label={`WhatsApp de ${l.contact_name}`}
                      className="inline-flex h-7 w-7 shrink-0 items-center justify-center rounded-lg bg-leaf-100 text-leaf-700 hover:bg-leaf-300"><MessageCircle className="h-4 w-4" /></a>
                    <Select aria-label={`Mover ${l.business_name} para`} className="h-7 !rounded-lg !py-0 !pl-2 !pr-7 text-[12px] [background-position:right_0.4rem_center]" value={l.status} onChange={(e) => moveTo(l, e.target.value as LeadStatus)}>
                      {STATUSES.map((x) => <option key={x} value={x}>{LEAD_STATUS_LABEL[x]}</option>)}
                    </Select>
                  </div>
                </li>
              ))}
              {items.length === 0 && <li className="flex flex-1 items-center justify-center rounded-xl border border-dashed border-line px-3 py-8 text-center text-[12.5px] text-ink-soft">Nenhum lead</li>}
            </ul>
          </section>
        );
      })}
    </div>
  );
}
