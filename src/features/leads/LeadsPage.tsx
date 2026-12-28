import { useMemo, useState } from 'react';
import { Download, Inbox, KanbanSquare, List, Mail, MapPin, MessageCircle, Plus, UserCheck, UserPlus } from 'lucide-react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useCustomer, useLeads, useRepresentatives, useRpc } from '@/lib/api';
import { downloadCSV } from '@/lib/csv';
import { errorMessage } from '@/lib/errors';
import { formatDate, formatDateTime, formatDocument } from '@/lib/format';
import { cn } from '@/lib/utils';
import { ContactFollowUp } from '@/features/followup/ContactFollowUp';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import { LeadQualification } from '@/features/whatsapp/LeadQualification';
import { PRODUCT_INTEREST_LABEL, WA_SOURCE_LABEL, PURCHASE_FREQUENCY_LABEL, PURCHASE_RANGE_LABEL, QUALIFICATION_LABEL, QUALIFICATION_TONE, LEAD_HAS_BUSINESS_LABEL, LEAD_ORIGIN_LABEL, LEAD_SEGMENT_LABEL, LEAD_STATUS_LABEL, LEAD_VOLUME_LABEL } from '@/lib/labels';
import { Badge, type Tone } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select, Textarea } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Segmented, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { ConvertLeadDialog } from './ConvertLeadDialog';
import { LeadHistory } from './LeadHistory';
import { NewLeadDialog } from './NewLeadDialog';
import { fmtPhone, leadPlace } from './shared';
import type { B2BLead, LeadStatus, WaSource } from '@/types/db';

const TONE: Record<LeadStatus, Tone> = { new: 'warning', contacted: 'info', qualified: 'acai', waiting: 'info', won: 'success', lost: 'neutral' };
const STATUSES = Object.keys(LEAD_STATUS_LABEL) as LeadStatus[];

export default function LeadsPage() {
  const { isAdmin, store } = useAuth();
  const storeId = store?.id ?? '';
  const { data = [], isLoading, error, refetch } = useLeads(isAdmin);
  const { data: reps = [] } = useRepresentatives(storeId, isAdmin);
  const [params, setParams] = useSearchParams();
  const rep = params.get('rep') ?? '';
  const [creating, setCreating] = useState(false);
  const repName = (id: string | null) => reps.find((r) => r.id === id)?.name;
  const [tab, setTab] = useState<'all' | LeadStatus>('all');
  const [q, setQ] = useState('');
  const [segment, setSegment] = useState('');
  const [uf, setUf] = useState('');
  const [qualification, setQualification] = useState('');
  const [origin, setOrigin] = useState('');
  const [open, setOpen] = useState<B2BLead | null>(null);
  const [convert, setConvert] = useState<Conversion | null>(null);
  const [view, setViewState] = useState<'kanban' | 'list'>(() => { try { return localStorage.getItem('acai.leadsView') === 'list' ? 'list' : 'kanban'; } catch { return 'kanban'; } });
  const setView = (v: 'kanban' | 'list') => { setViewState(v); try { localStorage.setItem('acai.leadsView', v); } catch { /* sem armazenamento */ } };

  const counts = useMemo(() => {
    const c: Record<string, number> = { all: data.length };
    for (const l of data) c[l.status] = (c[l.status] ?? 0) + 1;
    return c;
  }, [data]);
  const ufs = useMemo(() => [...new Set(data.flatMap((l) => l.state ?? []))].sort(), [data]);

  const rows = useMemo(() => {
    const t = q.trim().toLowerCase();
    const td = t.replace(/\D/g, '');
    return data.filter((l) =>
      (view === 'kanban' || tab === 'all' || l.status === tab) && (!segment || l.segment === segment) && (!uf || l.state === uf)
      && (!qualification || l.qualification_status === qualification) && (!origin || l.origin === origin)
      && (!rep || (rep === 'none' ? !l.representative_id : l.representative_id === rep))
      && (!t || `${l.contact_name} ${l.business_name} ${l.email ?? ''} ${l.city ?? ''}`.toLowerCase().includes(t) || (td.length >= 3 && (l.whatsapp.includes(td) || (l.cnpj ?? '').includes(td)))));
  }, [data, view, tab, q, segment, uf, rep, qualification, origin]);
  const { slice, page, pages, setPage, total } = usePagination(rows);

  if (!isAdmin) return <EmptyState icon={<Inbox className="h-7 w-7" />} title="Acesso restrito" description="Apenas administradores podem ver os leads." />;

  return (
    <>
      <PageHeader title="Leads" description="Contatos do site e cadastrados à mão. Distribua entre os representantes e acompanhe o atendimento."
        actions={<><Segmented ariaLabel="Visualização" value={view} onChange={setView} options={[{ value: 'kanban', label: <span className="inline-flex items-center gap-1.5"><KanbanSquare className="h-4 w-4" />Kanban</span> }, { value: 'list', label: <span className="inline-flex items-center gap-1.5"><List className="h-4 w-4" />Lista</span> }]} /><Button onClick={() => setCreating(true)}><Plus className="h-4 w-4" />Novo lead</Button><Button variant="secondary" disabled={!rows.length} onClick={() => downloadCSV('leads', rows, [
          { header: 'Recebido em', value: (r: B2BLead) => formatDateTime(r.created_at) }, { header: 'Situação', value: (r) => LEAD_STATUS_LABEL[r.status] },
          { header: 'Responsável', value: (r) => r.contact_name }, { header: 'WhatsApp', value: (r) => fmtPhone(r.whatsapp) }, { header: 'E-mail', value: (r) => r.email },
          { header: 'Estabelecimento', value: (r) => r.business_name }, { header: 'CNPJ', value: (r) => formatDocument(r.cnpj) }, { header: 'Segmento', value: (r) => (r.segment ? LEAD_SEGMENT_LABEL[r.segment] : '') },
          { header: 'Cidade', value: (r) => r.city }, { header: 'UF', value: (r) => r.state }, { header: 'Negócio', value: (r) => (r.has_business ? LEAD_HAS_BUSINESS_LABEL[r.has_business] : '') },
          { header: 'Demanda', value: (r) => (r.monthly_volume ? LEAD_VOLUME_LABEL[r.monthly_volume] : '') }, { header: 'Mensagem', value: (r) => r.message }, { header: 'Origem', value: (r) => LEAD_ORIGIN_LABEL[r.origin] }, { header: 'Fonte', value: (r) => r.source }, { header: 'Representante', value: (r) => repName(r.representative_id) ?? '' },
          { header: 'Campanha', value: (r) => r.campaign }, { header: 'Qualificação', value: (r) => (r.qualification_status ? QUALIFICATION_LABEL[r.qualification_status] : '') },
          { header: 'Produtos de interesse', value: (r) => r.interested_products?.map((x) => PRODUCT_INTEREST_LABEL[x]).join(', ') },
          { header: 'Compra mensal declarada', value: (r) => (r.monthly_purchase_range ? PURCHASE_RANGE_LABEL[r.monthly_purchase_range] : '') },
          { header: 'Frequência', value: (r) => (r.purchase_frequency ? PURCHASE_FREQUENCY_LABEL[r.purchase_frequency] : '') }, { header: 'Observação interna', value: (r) => r.internal_note },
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
            <Select className="sm:w-60" value={rep} onChange={(e) => setParams(e.target.value ? { rep: e.target.value } : {}, { replace: true })} aria-label="Representante">
              <option value="">Todos os representantes</option><option value="none">Sem responsável</option>
              {reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
            </Select>
          </div>
          <div className="flex flex-col gap-2 sm:flex-row">
            <Select className="sm:w-60" value={qualification} onChange={(e) => setQualification(e.target.value)} aria-label="Qualificação">
              <option value="">Qualquer qualificação</option>
              {Object.entries(QUALIFICATION_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>
            <Select className="sm:w-60" value={origin} onChange={(e) => setOrigin(e.target.value)} aria-label="Origem">
              <option value="">Todas as origens</option>
              {Object.entries(LEAD_ORIGIN_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>
          </div>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : view === 'kanban' && data.length > 0 ? <Board rows={rows} repName={repName} onOpen={setOpen} onConvert={setConvert} /> : rows.length === 0 ? (
          <EmptyState icon={<Inbox className="h-7 w-7" />} title={data.length ? 'Nenhum lead encontrado' : 'Nenhum lead recebido ainda'}
            description={data.length ? 'Ajuste os filtros para ver outros leads.' : 'Os envios do site aparecem aqui. Você também pode cadastrar à mão.'} />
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
                      <div className="text-[12px] text-ink-muted">{[l.segment && LEAD_SEGMENT_LABEL[l.segment], repName(l.representative_id) ?? 'Sem responsável'].filter(Boolean).join(' · ')}</div>
                    </TD>
                    <TD className="hidden md:table-cell"><div>{l.contact_name}</div><div className="text-[12px] text-ink-muted">{fmtPhone(l.whatsapp)}</div></TD>
                    <TD className="hidden lg:table-cell">{leadPlace(l) || '—'}</TD>
                    <TD className="hidden lg:table-cell">{l.monthly_volume ? LEAD_VOLUME_LABEL[l.monthly_volume] : '—'}</TD>
                    <TD><div className="flex flex-wrap gap-1"><Badge tone={TONE[l.status]}>{LEAD_STATUS_LABEL[l.status]}</Badge><QualificationBadges lead={l} /></div></TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="leads" />
          </>
        )}
      </Card>
      {open && <LeadDialog key={open.id} lead={data.find((l) => l.id === open.id) ?? open} onClose={() => setOpen(null)} onConvert={(c) => { setOpen(null); setConvert(c); }} />}
      {creating && <NewLeadDialog storeId={storeId} reps={reps} onClose={() => setCreating(false)} />}
      {convert && <ConvertLeadDialog key={convert.lead.id} {...convert} onClose={() => setConvert(null)} />}
    </>
  );
}

function QualificationBadges({ lead }: { lead: B2BLead }) {
  return (
    <>
      {lead.is_test && <Badge tone="danger">Teste</Badge>}
      {lead.qualification_status && <Badge tone={QUALIFICATION_TONE[lead.qualification_status]}>{QUALIFICATION_LABEL[lead.qualification_status]}</Badge>}
      {lead.out_of_coverage && <Badge tone="warning">Fora da área</Badge>}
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
  const { data: reps = [] } = useRepresentatives(lead.store_id ?? '', !!lead.store_id);
  const assign = useRpc<Record<string, unknown>, number>('admin_assign_leads');
  const onAssign = (rep: string) => assign.mutateAsync({ p_store: lead.store_id, p_leads: [lead.id], p_representative: rep || null })
    .then(() => toast.success(rep ? 'Lead atribuído.' : 'Atribuição removida.'))
    .catch((e) => toast.error(errorMessage(e)));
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
          {lead.store_id && !lead.is_test && <StartConversationButton storeId={lead.store_id} initial={{ phone: lead.whatsapp, name: lead.contact_name, company: lead.business_name, leadId: lead.id }} />}
          {lead.email && <a href={`mailto:${lead.email}`}><Button variant="secondary" size="sm"><Mail className="h-4 w-4" />Enviar e-mail</Button></a>}
          {lead.customer_id ? <CustomerLink id={lead.customer_id} />
            : lead.status === 'won' && <Button variant="secondary" size="sm" onClick={() => onConvert({ lead })}><UserPlus className="h-4 w-4" />Cadastrar como cliente</Button>}
        </div>
        <dl className="grid gap-4 sm:grid-cols-2">
          <Info label="Responsável">{lead.contact_name}</Info>
          <Info label="WhatsApp">{fmtPhone(lead.whatsapp)}</Info>
          <Info label="E-mail">{lead.email}</Info>
          <Info label="CNPJ">{formatDocument(lead.cnpj)}</Info>
          <Info label="Segmento">{lead.segment && LEAD_SEGMENT_LABEL[lead.segment]}</Info>
          <Info label="Localização">{leadPlace(lead)}</Info>
          <Info label="Situação do negócio">{lead.has_business && LEAD_HAS_BUSINESS_LABEL[lead.has_business]}</Info>
          <Info label="Demanda estimada">{lead.monthly_volume && LEAD_VOLUME_LABEL[lead.monthly_volume]}</Info>
          <Info label="Origem">{[LEAD_ORIGIN_LABEL[lead.origin], lead.origin === 'whatsapp' ? WA_SOURCE_LABEL[lead.source as WaSource] : lead.source, lead.campaign].filter(Boolean).join(' · ')}</Info>
        </dl>
        {lead.message && <div className="rounded-xl bg-surface p-3 text-sm"><p className="mb-1 text-[12px] font-medium text-ink-muted">Mensagem / informações do contato</p><p className="whitespace-pre-wrap break-words">{lead.message}</p></div>}
        {(lead.origin === 'whatsapp' || lead.qualification_status) && <LeadQualification lead={lead} />}
        {lead.store_id && !lead.is_test && <ContactFollowUp storeId={lead.store_id} leadId={lead.id} />}
        <div className="grid gap-4 border-t border-line pt-4">
          {lead.store_id && (
            <Field label="Representante responsável" hint={lead.assigned_at ? `Atribuído em ${formatDateTime(lead.assigned_at)}` : undefined}>
              {(p) => (
                <Select {...p} value={lead.representative_id ?? ''} disabled={assign.isPending} onChange={(e) => onAssign(e.target.value)}>
                  <option value="">Sem responsável</option>
                  {reps.filter((r) => r.status !== 'inactive' || r.id === lead.representative_id).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
                </Select>
              )}
            </Field>
          )}
          <Field label="Situação do atendimento" hint={lead.status_changed_at ? `Alterada em ${formatDateTime(lead.status_changed_at)}` : undefined}>
            {(p) => <Select {...p} value={status} onChange={(e) => setStatus(e.target.value as LeadStatus)}>{STATUSES.map((s) => <option key={s} value={s}>{LEAD_STATUS_LABEL[s]}</option>)}</Select>}
          </Field>
          <Field label="Observação interna" hint="Visível só para administradores.">
            {(p) => <Textarea {...p} rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Anotações da administração" />}
          </Field>
        </div>
        {lead.store_id && <LeadHistory scope="admin" storeId={lead.store_id} leadId={lead.id} />}
      </div>
    </Dialog>
  );
}

const COLUMN_TONE: Record<LeadStatus, string> = {
  new: 'border-t-mango-400', contacted: 'border-t-turq-400', qualified: 'border-t-acai-500', waiting: 'border-t-mango-600', won: 'border-t-leaf-500', lost: 'border-t-gray-300',
};

function daysAgo(iso: string) {
  const d = Math.floor((Date.now() - new Date(iso).getTime()) / 86400000);
  return d <= 0 ? 'hoje' : d === 1 ? 'ontem' : `há ${d} dias`;
}

/** Quadro por situação. Arraste o cartão para outra coluna (ou use "Mover para" no celular/teclado). */
function Board({ rows, repName, onOpen, onConvert }: { rows: B2BLead[]; repName: (id: string | null) => string | undefined; onOpen: (l: B2BLead) => void; onConvert: (c: Conversion | null) => void }) {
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
    <div className="flex snap-x gap-3 overflow-x-auto p-4 pb-5 xl:grid xl:grid-cols-6 xl:overflow-visible" role="list" aria-label="Quadro de leads">
      {STATUSES.map((st) => {
        const items = rows.filter((l) => l.status === st);
        return (
          <section key={st} role="listitem" aria-label={`${LEAD_STATUS_LABEL[st]}: ${items.length}`}
            onDragOver={(e) => { if (dragId) { e.preventDefault(); setOver(st); } }}
            onDragLeave={() => setOver((o) => (o === st ? null : o))}
            onDrop={(e) => { e.preventDefault(); const l = rows.find((r) => r.id === dragId); setDragId(null); setOver(null); if (l) moveTo(l, st); }}
            className={cn('flex min-h-[18rem] w-[17rem] shrink-0 snap-start flex-col rounded-2xl border border-t-4 border-line bg-surface/70 transition-colors xl:w-auto xl:min-w-0', COLUMN_TONE[st], over === st && 'bg-acai-50 ring-2 ring-acai-300')}>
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
                      {l.segment && <Badge tone="acai">{LEAD_SEGMENT_LABEL[l.segment]}</Badge>}
                      {l.monthly_volume && <Badge>{LEAD_VOLUME_LABEL[l.monthly_volume]}</Badge>}
                      <QualificationBadges lead={l} />
                      <Badge tone={l.representative_id ? 'info' : 'warning'}>{repName(l.representative_id) ?? 'Sem responsável'}</Badge>
                    </span>
                    <span className="mt-2 flex items-center justify-between text-[12px] text-ink-soft">
                      <span className="inline-flex items-center gap-1"><MapPin className="h-3 w-3" aria-hidden />{leadPlace(l) || '—'}</span>
                      <span>{daysAgo(l.created_at)}</span>
                    </span>
                    {l.internal_note && <span className="mt-2 block line-clamp-2 rounded-lg bg-surface px-2 py-1 text-[12px] text-ink-muted">{l.internal_note}</span>}
                  </button>
                  <div className="mt-2 flex flex-wrap items-center gap-2 border-t border-line pt-2">
                    {l.store_id && !l.is_test && (
                      <StartConversationButton storeId={l.store_id} initial={{ phone: l.whatsapp, name: l.contact_name, company: l.business_name, leadId: l.id }}
                        aria-label={`WhatsApp de ${l.contact_name}`} variant="ghost" className="!h-7 !w-7 shrink-0 !px-0 bg-leaf-100 !text-leaf-700 hover:!bg-leaf-300">
                        <MessageCircle className="h-4 w-4" />
                      </StartConversationButton>
                    )}
                    <Select aria-label={`Mover ${l.business_name} para`} className="h-7 min-w-0 basis-full !rounded-lg !py-0 !pl-2 !pr-7 text-[12px] [background-position:right_0.4rem_center]" value={l.status} onChange={(e) => moveTo(l, e.target.value as LeadStatus)}>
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
