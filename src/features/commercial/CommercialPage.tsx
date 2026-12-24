import { useState } from 'react';
import { Link } from 'react-router-dom';
import { useStore } from '@/contexts/AuthContext';
import { useCommercialDashboard, useRepresentatives } from '@/lib/api';
import { formatBRL, formatInt, formatPct } from '@/lib/format';
import { LEAD_ORIGIN_LABEL, LEAD_STATUS_LABEL, ORDER_STATUS_LABEL } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Card, CardHeader } from '@/components/ui/card';
import { Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Spinner } from '@/components/ui/misc';
import { Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import { CommercialCharts, Metrics, PeriodFilter } from './parts';
import { useCommercialPeriod } from './usePeriod';

export default function CommercialPage() {
  const { storeId } = useStore();
  const period = useCommercialPeriod();
  const [rep, setRep] = useState('');
  const [leadStatus, setLeadStatus] = useState('');
  const [origin, setOrigin] = useState('');
  const [orderStatus, setOrderStatus] = useState('');
  const { data: reps = [] } = useRepresentatives(storeId);
  const { data: d, error, refetch } = useCommercialDashboard(storeId, {
    p_from: period.from, p_to: period.to, p_representative: rep || null,
    p_lead_status: leadStatus || null, p_origin: origin || null, p_order_status: orderStatus || null,
  });

  const filter = (label: string, all: string, value: string, set: (v: string) => void, options: [string, string][]) => (
    <Select aria-label={label} value={value} onChange={(e) => set(e.target.value)}>
      <option value="">{all}</option>
      {options.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
    </Select>
  );

  return (
    <>
      <PageHeader title="Desempenho comercial" description="Pedidos solicitados e vendas efetivadas aparecem separados: pedido não é faturamento." />
      <div className="mb-4 space-y-2">
        <PeriodFilter period={period} />
        <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
          {filter('Representante', 'Todos os representantes', rep, setRep, reps.map((r) => [r.id, r.name]))}
          {filter('Origem do lead', 'Todas as origens', origin, setOrigin, Object.entries(LEAD_ORIGIN_LABEL))}
          {filter('Situação do lead', 'Leads em qualquer situação', leadStatus, setLeadStatus, Object.entries(LEAD_STATUS_LABEL))}
          {filter('Situação do pedido', 'Pedidos em qualquer situação', orderStatus, setOrderStatus, Object.entries(ORDER_STATUS_LABEL).filter(([k]) => k !== 'DRAFT'))}
        </div>
      </div>
      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : !d ? <Spinner /> : (
        <div className="space-y-4">
          <h2 className="text-sm font-semibold">Agora</h2>
          <Metrics items={[
            ['Representantes ativos', formatInt(d.active_representatives)],
            ['Leads sem representante', formatInt(d.now.leads_unassigned), 'em aberto'],
            ['Pedidos aguardando aprovação', formatInt(d.now.pending_orders)],
            ['Pedidos aprovados', formatInt(d.now.approved_orders), 'inclui os já faturados'],
          ]} />
          <h2 className="text-sm font-semibold">No período</h2>
          <Metrics items={[
            ['Leads atribuídos', formatInt(d.period.leads)],
            ['Taxa de conversão', formatPct(d.period.conversion_rate), 'dos leads atribuídos no período'],
            ['Pedidos solicitados', formatBRL(d.period.orders_value), `${formatInt(d.period.orders_sent)} enviado(s)`],
            ['Vendas efetivadas', formatBRL(d.period.sales_value), `${formatInt(d.period.sales_count)} venda(s)`],
          ]} />
          <CommercialCharts data={d} />
          <Card>
            <CardHeader title="Por representante" />
            {d.by_rep.length === 0 ? <EmptyState title="Nenhum representante cadastrado" action={<Link to="/representantes" className="font-medium text-acai-700 hover:underline">Cadastrar</Link>} /> : (
              <Table>
                <THead><tr><TH>Representante</TH><TH className="text-right">Leads</TH><TH className="text-right">Convertidos</TH><TH className="text-right">Conversão</TH><TH className="text-right">Clientes</TH><TH className="text-right">Pendentes</TH><TH className="text-right">Aprovados</TH><TH className="text-right">Pedidos (R$)</TH><TH className="text-right">Vendas (R$)</TH></tr></THead>
                <TBody>
                  {d.by_rep.map((r) => (
                    <TR key={r.id}>
                      <TD className="whitespace-nowrap font-medium">{r.name}{!r.active && <Badge tone="neutral" className="ml-2">Inativo</Badge>}</TD>
                      {[formatInt(r.leads), formatInt(r.converted), formatPct(r.conversion_rate), formatInt(r.customers), formatInt(r.orders_pending), formatInt(r.orders_approved), formatBRL(r.orders_value), formatBRL(r.sales_value)]
                        .map((v, i) => <TD key={i} className="whitespace-nowrap text-right tabular">{v}</TD>)}
                    </TR>
                  ))}
                </TBody>
              </Table>
            )}
          </Card>
        </div>
      )}
    </>
  );
}
