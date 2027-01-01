import { useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { Lightbulb, Plus, RefreshCw } from 'lucide-react';
import { useAuth, useStore } from '@/contexts/AuthContext';
import { useRepresentatives, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDate, formatDateTime } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Segmented, Spinner } from '@/components/ui/misc';
import { Pagination } from '@/components/ui/table';
import { MetricsTab, SettingsTab } from './AdminTabs';
import { KIND_LABEL, PRIORITY, QUOTE_STATUS, STATUS_LABEL, useOpportunities, useQuotes, type Filters, type Kind, type OpportunityList, type Priority } from './data';
import { OpportunityDialog } from './OpportunityDialog';
import { QuoteDialog } from './QuoteDialog';
import { QuoteList } from './QuoteList';

type Tab = 'oportunidades' | 'orcamentos' | 'metricas' | 'regras';
const EMPTY: Filters = { status: 'open', kind: '', priority: '', representative: '', days: '', search: '' };

export default function IntelligencePage() {
  const { storeId, isAdmin } = useStore();
  const [params, setParams] = useSearchParams();
  const tab = (params.get('aba') as Tab) || 'oportunidades';
  const refresh = useRpc<Record<string, unknown>>('admin_intel_refresh');
  const [quoting, setQuoting] = useState(false);
  const isRep = useAuth().role === 'representative';

  const onRefresh = () => refresh.mutateAsync({ p_store: storeId }).then(() => toast.success('Alertas atualizados')).catch((e) => toast.error(errorMessage(e)));

  return (
    <>
      <PageHeader title="Inteligência Comercial" description={isRep ? 'Quem na sua carteira precisa de atenção, e por quê.' : 'Quais clientes precisam de atenção, e por quê.'}
        actions={<>
          {isAdmin && <Button variant="secondary" onClick={() => void onRefresh()} loading={refresh.isPending}><RefreshCw className="h-4 w-4" />Atualizar agora</Button>}
          <Button onClick={() => setQuoting(true)}><Plus className="h-4 w-4" />Registrar orçamento</Button>
        </>} />
      <Segmented className="mb-4" ariaLabel="Seções" value={tab} onChange={(v) => setParams(v === 'oportunidades' ? {} : { aba: v })}
        options={[
          { value: 'oportunidades', label: 'Oportunidades' }, { value: 'orcamentos', label: 'Orçamentos' },
          ...(isAdmin ? [{ value: 'metricas' as const, label: 'Métricas' }, { value: 'regras' as const, label: 'Regras' }] : []),
        ]} />
      {tab === 'orcamentos' ? <Quotes storeId={storeId} />
        : tab === 'metricas' && isAdmin ? <MetricsTab storeId={storeId} />
        : tab === 'regras' && isAdmin ? <SettingsTab storeId={storeId} />
        : <Opportunities storeId={storeId} />}
      {quoting && <QuoteDialog storeId={storeId} onClose={() => setQuoting(false)} />}
    </>
  );
}

function Quotes({ storeId }: { storeId: string }) {
  const [status, setStatus] = useState('open');
  const { data, isLoading, error, refetch } = useQuotes(storeId, status);
  return (
    <Card>
      <div className="border-b border-line p-4">
        <Select aria-label="Situação" className="sm:w-56" value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">Todas as situações</option>
          {Object.entries(QUOTE_STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
        </Select>
      </div>
      <div className="px-4">
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading || !data ? <Spinner />
          : data.length === 0 ? <EmptyState title="Nenhum orçamento" description="Registre os orçamentos enviados para acompanhar os que ficam sem resposta." />
          : <QuoteList storeId={storeId} quotes={data} showCustomer />}
      </div>
    </Card>
  );
}

const count = (s: OpportunityList['summary'], f: (x: OpportunityList['summary'][number]) => boolean) => s.filter(f).reduce((a, x) => a + x.count, 0);

function Opportunities({ storeId }: { storeId: string }) {
  const { isAdmin } = useAuth();
  const [params, setParams] = useSearchParams();
  const [filters, setFilters] = useState<Filters>(EMPTY);
  const [page, setPage] = useState(1);
  const { data, isLoading, error, refetch } = useOpportunities(storeId, filters, page);
  const { data: reps = [] } = useRepresentatives(storeId, isAdmin);
  const openId = params.get('oportunidade');
  const set = (p: Partial<Filters>) => { setFilters((f) => ({ ...f, ...p })); setPage(1); };
  const filtered = Object.entries(filters).some(([k, v]) => v !== EMPTY[k as keyof Filters]);

  if (error) return <Card><ErrorState error={error} onRetry={() => refetch()} /></Card>;
  if (isLoading || !data) return <Spinner />;

  return (
    <div className="space-y-4">
      <div className="grid grid-cols-3 gap-3">
        {(Object.keys(PRIORITY) as Priority[]).map((p) => (
          <button key={p} type="button" aria-pressed={filters.priority === p} onClick={() => set({ priority: filters.priority === p ? '' : p, status: 'open' })}
            className={`rounded-2xl border bg-white p-3 text-left shadow-card focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400 ${filters.priority === p ? 'border-acai-500 ring-1 ring-acai-500' : 'border-line'}`}>
            <Badge tone={PRIORITY[p].tone}>{PRIORITY[p].label}</Badge>
            <div className="mt-1 text-2xl font-bold tabular text-acai-900">{count(data.summary, (x) => x.priority === p)}</div>
          </button>
        ))}
      </div>
      <div className="flex flex-wrap gap-2">
        {(Object.keys(KIND_LABEL) as Kind[]).map((k) => (
          <button key={k} type="button" aria-pressed={filters.kind === k} onClick={() => set({ kind: filters.kind === k ? '' : k, status: 'open' })}
            className={`rounded-full border px-3 py-1 text-[12.5px] font-medium ${filters.kind === k ? 'border-acai-600 bg-acai-700 text-white' : 'border-line bg-white text-ink-muted'}`}>
            {KIND_LABEL[k]} <b className="tabular">{count(data.summary, (x) => x.kind === k)}</b>
          </button>
        ))}
      </div>

      <Card>
        <div className="space-y-2 border-b border-line p-4">
          <div className="flex flex-wrap items-baseline justify-between gap-2">
            <h2 className="text-[15px] font-semibold">Prioridades de hoje</h2>
            <span className="text-[12px] text-ink-muted">
              {data.last_refresh_at ? `Atualizado em ${formatDateTime(data.last_refresh_at)}` : 'Ainda não atualizado'}
              {!data.enabled && ' · atualização automática desligada'}
            </span>
          </div>
          <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
            <SearchInput placeholder="Cliente ou empresa" aria-label="Buscar cliente" value={filters.search} onChange={(e) => set({ search: e.target.value })} />
            <Select aria-label="Situação" value={filters.status} onChange={(e) => set({ status: e.target.value })}>
              <option value="open">Em aberto</option>
              {(['treated', 'dismissed', 'resolved'] as const).map((s) => <option key={s} value={s}>{STATUS_LABEL[s]}</option>)}
            </Select>
            <Select aria-label="Período em que o alerta surgiu" value={filters.days} onChange={(e) => set({ days: e.target.value })}>
              <option value="">Qualquer período</option>
              <option value="1">Surgidos nas últimas 24 h</option>
              <option value="7">Surgidos em 7 dias</option>
              <option value="30">Surgidos em 30 dias</option>
            </Select>
            {isAdmin && (
              <Select aria-label="Vendedor" value={filters.representative} onChange={(e) => set({ representative: e.target.value })}>
                <option value="">Todos os vendedores</option>
                <option value="none">Sem responsável</option>
                {reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </Select>
            )}
          </div>
          <p className="text-[12px] text-ink-muted">Ordem: prioridade; dentro dela, tarefas para hoje e depois quem espera há mais tempo.</p>
        </div>

        {data.rows.length === 0 ? (
          <EmptyState icon={<Lightbulb className="h-7 w-7" />}
            title={filtered ? 'Nada com esses filtros' : !data.has_history && !data.summary.length ? 'Ainda não há histórico suficiente'
              : !data.last_refresh_at ? 'As regras ainda não foram executadas' : 'Nenhuma oportunidade identificada'}
            description={!filtered && !data.last_refresh_at && data.has_history
              ? (isAdmin ? 'Toque em "Atualizar agora" ou ligue a atualização automática em Regras.' : 'Peça a um administrador para atualizar os alertas.') : undefined}
            action={filtered ? <Button variant="secondary" onClick={() => { setFilters(EMPTY); setPage(1); }}>Limpar filtros</Button> : undefined} />
        ) : (
          <ul className="divide-y divide-line">
            {data.rows.map((o) => (
              <li key={o.id}>
                <button type="button" onClick={() => setParams({ oportunidade: o.id })} className="block w-full px-4 py-3 text-left hover:bg-acai-50/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-acai-400">
                  <div className="flex flex-wrap items-center gap-2">
                    <Badge tone={PRIORITY[o.priority].tone}>{PRIORITY[o.priority].label}</Badge>
                    <b className="text-[14.5px]">{o.customer_name}</b>
                    <Badge tone="acai">{KIND_LABEL[o.kind]}</Badge>
                    {o.status !== 'new' && <Badge>{STATUS_LABEL[o.status]}</Badge>}
                    {o.next_action_on && <Badge tone={o.next_action_on <= data.today ? 'warning' : 'info'}>Tarefa {formatDate(o.next_action_on)}</Badge>}
                  </div>
                  <div className="mt-1 text-sm">{o.reason}</div>
                  <div className="mt-0.5 text-[12px] text-ink-muted">
                    Última compra: {o.last_purchase_at ? formatDate(o.last_purchase_at) : 'nenhuma'}
                    {o.last_contact_at && ` · último contato: ${formatDate(o.last_contact_at)}`}
                    {` · ${o.representative_name ?? 'sem responsável'}`}
                  </div>
                </button>
              </li>
            ))}
          </ul>
        )}
        <Pagination page={page} pages={Math.max(1, Math.ceil(data.total / data.page_size))} total={data.total} onPage={setPage} label="oportunidades" />
      </Card>
      {openId && <OpportunityDialog key={openId} storeId={storeId} id={openId}
        onClose={() => { setParams({}, { replace: true }); void refetch(); }} />}
    </div>
  );
}
