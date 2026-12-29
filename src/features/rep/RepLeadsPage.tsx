import { useState } from 'react';
import { toast } from 'sonner';
import { useQueryClient } from '@tanstack/react-query';
import { Inbox, MessageCircle, Plus, UserPlus } from 'lucide-react';
import { useRepLeads, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDate } from '@/lib/format';
import { LEAD_STATUS_LABEL } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { ConvertLeadDialog } from '@/features/leads/ConvertLeadDialog';
import { LeadBoard, LeadsViewToggle } from '@/features/leads/LeadBoard';
import { LeadForm, leadIncomplete, leadValues } from '@/features/leads/LeadForm';
import { LeadHistory } from '@/features/leads/LeadHistory';
import { NewLeadDialog } from '@/features/leads/NewLeadDialog';
import { fmtPhone, LEAD_TONE, leadPlace, useLeadsView } from '@/features/leads/shared';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import type { B2BLead, LeadStatus } from '@/types/db';

const STATUSES = Object.keys(LEAD_STATUS_LABEL) as LeadStatus[];

export function RepLeadsPage({ storeId }: { storeId: string }) {
  const { data = [], isLoading, error, refetch } = useRepLeads(storeId);
  const [q, setQ] = useState('');
  const [status, setStatus] = useState<'' | LeadStatus>('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [creating, setCreating] = useState(false);
  const [convert, setConvert] = useState<B2BLead | null>(null);

  const [view, setView] = useLeadsView();

  const t = q.trim().toLowerCase();
  const rows = data.filter((l) => (view === 'kanban' || !status || l.status === status)
    && (!t || `${l.business_name} ${l.contact_name} ${l.city ?? ''} ${l.whatsapp}`.toLowerCase().includes(t)));
  const { slice, page, pages, setPage, total } = usePagination(rows);
  const open = data.find((l) => l.id === openId);

  return (
    <>
      <PageHeader title="Meus Leads" actions={<><LeadsViewToggle value={view} onChange={setView} /><Button onClick={() => setCreating(true)}><Plus className="h-4 w-4" />Novo lead</Button></>} />
      <Card>
        <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
          <SearchInput className="flex-1" placeholder="Buscar por nome, empresa, cidade ou WhatsApp" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar lead" />
          {view === 'list' && (
            <Select className="sm:w-56" value={status} onChange={(e) => setStatus(e.target.value as typeof status)} aria-label="Situação">
              <option value="">Todas as situações</option>
              {STATUSES.map((s) => <option key={s} value={s}>{LEAD_STATUS_LABEL[s]} ({data.filter((l) => l.status === s).length})</option>)}
            </Select>
          )}
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : view === 'kanban' && data.length > 0 ? (
          <Board storeId={storeId} rows={rows} onOpen={(l) => setOpenId(l.id)} onConvert={setConvert} />
        ) : rows.length === 0 ? (
          <EmptyState icon={<Inbox className="h-7 w-7" />} title={data.length ? 'Nenhum lead encontrado' : 'Você ainda não tem leads'}
            description={data.length ? undefined : 'Cadastre um contato ou aguarde a distribuição pelo administrador.'} />
        ) : (
          <>
            <Table>
              <THead><tr><TH>Estabelecimento</TH><TH className="hidden md:table-cell">Contato</TH><TH className="hidden lg:table-cell">Recebido</TH><TH>Situação</TH></tr></THead>
              <TBody>
                {slice.map((l) => (
                  <TR key={l.id} className="cursor-pointer" onClick={() => setOpenId(l.id)}>
                    <TD>
                      <button type="button" className="text-left font-medium hover:text-acai-700" onClick={(e) => { e.stopPropagation(); setOpenId(l.id); }}>{l.business_name}</button>
                      <div className="text-[12px] text-ink-muted">{leadPlace(l)}</div>
                    </TD>
                    <TD className="hidden md:table-cell"><div>{l.contact_name}</div><div className="text-[12px] text-ink-muted">{fmtPhone(l.whatsapp)}</div></TD>
                    <TD className="hidden whitespace-nowrap text-ink-muted lg:table-cell">{formatDate(l.created_at)}</TD>
                    <TD><Badge tone={LEAD_TONE[l.status]}>{LEAD_STATUS_LABEL[l.status]}</Badge></TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="leads" />
          </>
        )}
      </Card>
      {creating && <NewLeadDialog storeId={storeId} onClose={() => setCreating(false)} />}
      {open && <RepLeadDialog key={open.id} storeId={storeId} lead={open} onClose={() => setOpenId(null)} onConvert={() => { setOpenId(null); setConvert(open); }} />}
      {convert && <ConvertLeadDialog key={convert.id} lead={convert} asRep onClose={() => setConvert(null)} />}
    </>
  );
}

/** Quadro do representante. Converter passa pelo cadastro do cliente, e quem já é cliente não muda de coluna. */
function Board({ storeId, rows, onOpen, onConvert }: { storeId: string; rows: B2BLead[]; onOpen: (l: B2BLead) => void; onConvert: (l: B2BLead) => void }) {
  const qc = useQueryClient();
  const save = useRpc<Record<string, unknown>>('rep_update_lead');

  const move = (lead: B2BLead, status: LeadStatus) => {
    if (lead.status === status) return;
    if (status === 'won') { onConvert(lead); return; }
    const values = leadValues(lead);
    // o servidor regrava o cadastro junto com a situação: sem os dados obrigatórios, completa antes
    if (leadIncomplete(values)) { toast.info('Complete o cadastro do lead para mudar a situação.'); onOpen(lead); return; }
    const key = ['rep-leads', storeId];
    const snapshot = qc.getQueryData<B2BLead[]>(key);
    qc.setQueryData<B2BLead[]>(key, (old) => old?.map((l) => (l.id === lead.id ? { ...l, status } : l)));
    save.mutate({ p_store: storeId, p_lead: lead.id, p_data: values, p_status: status }, {
      onSuccess: () => toast.success(`${lead.business_name} → ${LEAD_STATUS_LABEL[status]}`),
      onError: (e) => { qc.setQueryData(key, snapshot); toast.error(errorMessage(e)); },
    });
  };

  return (
    <LeadBoard rows={rows} onOpen={onOpen} onMove={move} targets={(l) => (l.customer_id ? [] : STATUSES)}
      whatsapp={(l) => (
        <StartConversationButton storeId={storeId} initial={{ phone: l.whatsapp, name: l.contact_name, company: l.business_name, leadId: l.id }}
          aria-label={`WhatsApp de ${l.contact_name}`} variant="ghost" className="!h-7 !w-7 shrink-0 !px-0 bg-leaf-100 !text-leaf-700 hover:!bg-leaf-300">
          <MessageCircle className="h-4 w-4" />
        </StartConversationButton>
      )} />
  );
}

function RepLeadDialog({ storeId, lead, onClose, onConvert }: { storeId: string; lead: B2BLead; onClose: () => void; onConvert: () => void }) {
  const [values, setValues] = useState(leadValues(lead));
  const [status, setStatus] = useState<LeadStatus>(lead.status);
  const save = useRpc<Record<string, unknown>>('rep_update_lead');
  const onSave = () => save.mutateAsync({ p_store: storeId, p_lead: lead.id, p_data: values, p_status: status })
    .then(() => { toast.success('Lead atualizado.'); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));
  const converted = !!lead.customer_id;

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title={lead.business_name}
      footer={<><Button variant="secondary" onClick={onClose}>Fechar</Button><Button onClick={onSave} loading={save.isPending} disabled={leadIncomplete(values)}>Salvar</Button></>}>
      <div className="space-y-4">
        <div className="flex flex-wrap gap-2">
          <StartConversationButton storeId={storeId} initial={{ phone: lead.whatsapp, name: lead.contact_name, company: lead.business_name, leadId: lead.id }} />
          {converted ? <Badge tone="success">Já é cliente</Badge> : <Button variant="secondary" size="sm" onClick={onConvert}><UserPlus className="h-4 w-4" />Cadastrar como cliente</Button>}
        </div>
        <Field label="Situação do atendimento">
          {(p) => (
            <Select {...p} value={status} disabled={converted} onChange={(e) => setStatus(e.target.value as LeadStatus)}>
              {STATUSES.filter((s) => s !== 'won' || lead.status === 'won').map((s) => <option key={s} value={s}>{LEAD_STATUS_LABEL[s]}</option>)}
            </Select>
          )}
        </Field>
        <LeadForm value={values} onChange={setValues} />
        <LeadHistory scope="rep" storeId={storeId} leadId={lead.id} />
      </div>
    </Dialog>
  );
}
