import { useMemo, useState } from 'react';
import { Download, Inbox, Mail, MessageCircle } from 'lucide-react';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useLeads, useRpc } from '@/lib/api';
import { downloadCSV } from '@/lib/csv';
import { errorMessage } from '@/lib/errors';
import { formatDate, formatDateTime, formatDocument } from '@/lib/format';
import { LEAD_HAS_BUSINESS_LABEL, LEAD_SEGMENT_LABEL, LEAD_STATUS_LABEL, LEAD_VOLUME_LABEL } from '@/lib/labels';
import { Badge, type Tone } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select, Textarea } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Segmented, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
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
      (tab === 'all' || l.status === tab) && (!segment || l.segment === segment) && (!uf || l.state === uf)
      && (!t || `${l.contact_name} ${l.business_name} ${l.email} ${l.city}`.toLowerCase().includes(t) || (td.length >= 3 && (l.whatsapp.includes(td) || (l.cnpj ?? '').includes(td)))));
  }, [data, tab, q, segment, uf]);
  const { slice, page, pages, setPage, total } = usePagination(rows);

  if (!isAdmin) return <EmptyState icon={<Inbox className="h-7 w-7" />} title="Acesso restrito" description="Apenas administradores podem ver os leads." />;

  return (
    <>
      <PageHeader title="Leads" description="Estabelecimentos que pediram contato pela landing page. Acompanhe o atendimento de cada um."
        actions={<Button variant="secondary" disabled={!rows.length} onClick={() => downloadCSV('leads', rows, [
          { header: 'Recebido em', value: (r: B2BLead) => formatDateTime(r.created_at) }, { header: 'Situação', value: (r) => LEAD_STATUS_LABEL[r.status] },
          { header: 'Responsável', value: (r) => r.contact_name }, { header: 'WhatsApp', value: (r) => fmtPhone(r.whatsapp) }, { header: 'E-mail', value: (r) => r.email },
          { header: 'Estabelecimento', value: (r) => r.business_name }, { header: 'CNPJ', value: (r) => formatDocument(r.cnpj) }, { header: 'Segmento', value: (r) => LEAD_SEGMENT_LABEL[r.segment] },
          { header: 'Cidade', value: (r) => r.city }, { header: 'UF', value: (r) => r.state }, { header: 'Negócio', value: (r) => LEAD_HAS_BUSINESS_LABEL[r.has_business] },
          { header: 'Demanda', value: (r) => LEAD_VOLUME_LABEL[r.monthly_volume] }, { header: 'Mensagem', value: (r) => r.message }, { header: 'Origem', value: (r) => r.source },
          { header: 'Campanha', value: (r) => r.campaign }, { header: 'Observação interna', value: (r) => r.internal_note },
        ])}><Download className="h-4 w-4" />CSV</Button>} />
      <Card>
        <div className="space-y-3 border-b border-line p-4">
          <Segmented ariaLabel="Situação" value={tab} onChange={setTab} options={[{ value: 'all', label: `Todos (${counts.all ?? 0})` },
            ...STATUSES.map((s) => ({ value: s, label: `${LEAD_STATUS_LABEL[s]} (${counts[s] ?? 0})` }))]} />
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
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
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
      {open && <LeadDialog key={open.id} lead={data.find((l) => l.id === open.id) ?? open} onClose={() => setOpen(null)} />}
    </>
  );
}

function Info({ label, children }: { label: string; children: React.ReactNode }) {
  return <div><dt className="text-[12px] font-medium text-ink-muted">{label}</dt><dd className="mt-0.5 break-words text-sm text-ink">{children || '—'}</dd></div>;
}

function LeadDialog({ lead, onClose }: { lead: B2BLead; onClose: () => void }) {
  const [status, setStatus] = useState<LeadStatus>(lead.status);
  const [note, setNote] = useState(lead.internal_note ?? '');
  const save = useRpc<{ p_id: string; p_status: string; p_note: string }>('update_b2b_lead');
  const dirty = status !== lead.status || note.trim() !== (lead.internal_note ?? '');

  const onSave = () => save.mutate({ p_id: lead.id, p_status: status, p_note: note }, {
    onSuccess: () => { toast.success('Lead atualizado.'); onClose(); },
    onError: (e) => toast.error(errorMessage(e)),
  });

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title={lead.business_name}
      description={`Recebido em ${formatDateTime(lead.created_at)}`}
      footer={<><Button variant="secondary" onClick={onClose}>Fechar</Button><Button onClick={onSave} loading={save.isPending} disabled={!dirty}>Salvar</Button></>}>
      <div className="space-y-5">
        <div className="flex flex-wrap gap-2">
          <a href={waLink(lead.whatsapp, lead.contact_name)} target="_blank" rel="noopener noreferrer"><Button variant="success" size="sm"><MessageCircle className="h-4 w-4" />Chamar no WhatsApp</Button></a>
          <a href={`mailto:${lead.email}`}><Button variant="secondary" size="sm"><Mail className="h-4 w-4" />Enviar e-mail</Button></a>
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
