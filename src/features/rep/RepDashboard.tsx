import { useSearchParams } from 'react-router-dom';
import { useStore } from '@/contexts/AuthContext';
import { useRepDashboard } from '@/lib/api';
import { addDaysISO, formatBRL, formatInt, formatPct, todayISO } from '@/lib/format';
import { Card } from '@/components/ui/card';
import { ErrorState, PageHeader, Segmented, Spinner } from '@/components/ui/misc';
import { RepCommissions } from './RepCommissions';
import { CommercialCharts, Metrics, PeriodFilter } from '@/features/commercial/parts';
import { useCommercialPeriod } from '@/features/commercial/usePeriod';

/** Situação de hoje, com os valores do mês corrente. */
export function RepDashboard({ storeId }: { storeId: string }) {
  const today = todayISO();
  const monthStart = addDaysISO(today, 1 - Number(today.slice(8, 10)));
  const { data: d, error, refetch } = useRepDashboard(storeId, monthStart, today);
  const { store } = useStore();
  return (
    <>
      <PageHeader title="Dashboard" description={store.name} />
      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : !d ? <Spinner /> : (
        <div className="space-y-4">
          <Metrics items={[
            ['Leads atribuídos', formatInt(d.now.leads_assigned)],
            ['Em negociação', formatInt(d.now.leads_negotiating)],
            ['Convertidos', formatInt(d.now.leads_converted)],
            ['Clientes ativos', formatInt(d.now.active_customers)],
          ]} />
          <h2 className="text-sm font-semibold">Este mês</h2>
          <Metrics items={[
            ['Pedidos enviados', formatInt(d.period.orders_sent)],
            ['Aguardando aprovação', formatInt(d.now.pending_orders), 'no total'],
            ['Pedidos solicitados', formatBRL(d.period.orders_value), `${formatInt(d.period.orders_approved)} aprovado(s)`],
            ['Vendas efetivadas', formatBRL(d.period.sales_value), `${formatInt(d.period.sales_count)} venda(s)`],
          ]} />
        </div>
      )}
    </>
  );
}

export function RepPerformance({ storeId }: { storeId: string }) {
  const [params, setParams] = useSearchParams();
  const tab = params.get('aba') === 'comissoes' ? 'comissoes' : 'comercial';
  return (
    <>
      <PageHeader title="Meu Desempenho" />
      <Segmented ariaLabel="Seção" className="mb-4" value={tab} onChange={(v) => setParams({ aba: v }, { replace: true })}
        options={[{ value: 'comercial', label: 'Comercial' }, { value: 'comissoes', label: 'Minhas comissões' }]} />
      {tab === 'comissoes' ? <RepCommissions storeId={storeId} /> : <RepCommercial storeId={storeId} />}
    </>
  );
}

function RepCommercial({ storeId }: { storeId: string }) {
  const period = useCommercialPeriod();
  const { data: d, error, refetch } = useRepDashboard(storeId, period.from, period.to);
  return (
    <>
      <div className="mb-4"><PeriodFilter period={period} /></div>
      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : !d ? <Spinner /> : (
        <div className="space-y-4">
          <Metrics items={[
            ['Leads recebidos', formatInt(d.period.leads)],
            ['Taxa de conversão', formatPct(d.period.conversion_rate), 'dos leads recebidos no período'],
            ['Pedidos solicitados', formatBRL(d.period.orders_value), `${formatInt(d.period.orders_sent)} enviado(s), ${formatInt(d.period.orders_approved)} aprovado(s)`],
            ['Vendas efetivadas', formatBRL(d.period.sales_value), `${formatInt(d.period.sales_count)} venda(s)`],
          ]} />
          <CommercialCharts data={d} />
        </div>
      )}
    </>
  );
}
