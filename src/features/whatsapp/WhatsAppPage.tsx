import { useState } from 'react';
import { MessageCircle, Plus } from 'lucide-react';
import { useSearchParams } from 'react-router-dom';
import { useStore } from '@/contexts/AuthContext';
import { useWaOverview } from '@/lib/api';
import { formatDateTime } from '@/lib/format';
import { QUALIFICATION_LABEL, QUALIFICATION_TONE, WA_SOURCE_LABEL } from '@/lib/labels';
import { Badge, type Tone } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Segmented, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import type { WaConversationRow, WaOverview } from '@/types/db';
import { ConnectionTab } from './ConnectionTab';
import { ConversationView } from './ConversationView';
import { NewConversationDialog } from './NewConversationDialog';
import { Simulator } from './Simulator';
import { WindowStatus } from './WindowStatus';

const STATUS: Record<WaOverview['status'], { label: string; tone: Tone }> = {
  not_connected: { label: 'Não conectado', tone: 'neutral' }, connected: { label: 'Conectado', tone: 'success' }, attention: { label: 'Atenção', tone: 'warning' },
};
type Tab = 'conversas' | 'simulador' | 'configuracao';

const title = (c: WaConversationRow) => c.business_name || c.contact_name || c.profile_name || c.wa_id;

export default function WhatsAppPage() {
  const { storeId } = useStore();
  const { data, isLoading, error, refetch } = useWaOverview(storeId);
  const [params, setParams] = useSearchParams();
  const [tab, setTab] = useState<Tab>('conversas');
  const [q, setQ] = useState('');
  const [qualification, setQualification] = useState('');
  const [source, setSource] = useState('');
  const [starting, setStarting] = useState(false);
  const openId = params.get('conversa');

  const all = data?.conversations ?? [];
  const t = q.trim().toLowerCase();
  const rows = all.filter((c) => (!qualification || c.qualification_status === qualification) && (!source || c.source === source)
    && (!t || `${title(c)} ${c.contact_name ?? ''} ${c.profile_name ?? ''} ${c.wa_id} ${c.phone ?? ''} ${c.representative_name ?? ''}`.toLowerCase().includes(t)));
  const { slice, page, pages, setPage, total } = usePagination(rows);
  const open = all.find((c) => c.id === openId);

  return (
    <>
      <PageHeader title="WhatsApp" description={<span className="inline-flex flex-wrap items-center gap-2">Pré-qualificação automática de contatos. {data && <Badge tone={STATUS[data.status].tone}>{STATUS[data.status].label}</Badge>}{data && !data.settings.enabled && <Badge>Respostas automáticas desligadas</Badge>}</span>}
        actions={<><Segmented ariaLabel="Seção" value={tab} onChange={setTab} options={[{ value: 'conversas', label: 'Conversas' }, { value: 'simulador', label: 'Simulador' }, { value: 'configuracao', label: 'Configuração' }]} /><Button onClick={() => setStarting(true)}><Plus className="h-4 w-4" />Nova conversa</Button></>} />
      {starting && <NewConversationDialog storeId={storeId} onClose={() => setStarting(false)} onDone={(id) => { setTab('conversas'); setParams({ conversa: id }); }} />}
      {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading || !data ? <Spinner /> : tab === 'simulador' ? (
        <Simulator storeId={storeId} conversations={all} />
      ) : tab === 'configuracao' ? (
        <ConnectionTab storeId={storeId} settings={data.settings} />
      ) : (
        <Card>
          <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
            <SearchInput className="flex-1" placeholder="Buscar por nome, estabelecimento ou telefone" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar conversa" />
            <Select className="sm:w-56" value={qualification} onChange={(e) => setQualification(e.target.value)} aria-label="Qualificação">
              <option value="">Qualquer qualificação</option>
              {Object.entries(QUALIFICATION_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>
            <Select className="sm:w-56" value={source} onChange={(e) => setSource(e.target.value)} aria-label="Origem">
              <option value="">Todas as origens</option>
              {Object.entries(WA_SOURCE_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>
          </div>
          {rows.length === 0 ? (
            <EmptyState icon={<MessageCircle className="h-7 w-7" />} title={all.length ? 'Nenhuma conversa encontrada' : 'Nenhuma conversa ainda'}
              description={all.length ? 'Ajuste os filtros.' : 'As mensagens recebidas aparecem aqui. Use o simulador para testar.'} />
          ) : (
            <>
              <Table>
                <THead><tr><TH>Contato</TH><TH className="hidden md:table-cell">Última mensagem</TH><TH className="hidden lg:table-cell">Origem</TH><TH>Situação</TH></tr></THead>
                <TBody>
                  {slice.map((c) => (
                    <TR key={c.id} className="cursor-pointer" onClick={() => setParams({ conversa: c.id })}>
                      <TD>
                        <button type="button" className="text-left font-medium hover:text-acai-700 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400">{title(c)}</button>
                        <div className="text-[12px] text-ink-muted">{[formatDateTime(c.updated_at), c.representative_name].filter(Boolean).join(' · ')}</div>
                      </TD>
                      <TD className="hidden max-w-xs truncate md:table-cell">{c.last_message}</TD>
                      <TD className="hidden lg:table-cell">{WA_SOURCE_LABEL[c.source]}</TD>
                      <TD><div className="flex flex-wrap gap-1">
                        <Badge tone={QUALIFICATION_TONE[c.qualification_status]}>{QUALIFICATION_LABEL[c.qualification_status]}</Badge>
                        {c.mode === 'human' && <Badge tone="warning">Com a equipe</Badge>}
                        {c.failed_count > 0 && <Badge tone="danger">Falha no envio</Badge>}
                        {c.opted_out_at && <Badge tone="danger">Parou</Badge>}
                        {c.is_test ? <Badge tone="danger">Teste</Badge> : <WindowStatus lastInboundAt={c.last_inbound_at} />}
                      </div></TD>
                    </TR>
                  ))}
                </TBody>
              </Table>
              <Pagination page={page} pages={pages} total={total} onPage={setPage} label="conversas" />
            </>
          )}
        </Card>
      )}
      {openId && (
        <Dialog open onOpenChange={(o) => { if (!o) setParams({}); }} size="lg" title={open ? title(open) : 'Conversa'} description={open?.phone ? `+${open.phone}` : undefined}>
          <ConversationView storeId={storeId} id={openId} />
        </Dialog>
      )}
    </>
  );
}
