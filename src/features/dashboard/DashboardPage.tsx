import { useMemo, useState, type ReactNode } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import {
  AlertTriangle, ArrowDownToLine, ArrowUpFromLine, Boxes, CalendarClock, CircleDollarSign, PackageX, Package, ReceiptText,
  ShoppingCart, TrendingUp, Wallet,
} from 'lucide-react';
import {
  Bar, BarChart, CartesianGrid, LabelList, Legend, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from 'recharts';
import { useStore } from '@/contexts/AuthContext';
import { useQuickActions } from '@/contexts/QuickActions';
import { useDashboard, useProductSales } from '@/lib/api';
import { addDaysISO, todayISO, formatBRL, formatDate, formatDateTime, formatInt, formatPct, formatQty, shortDayLabel } from '@/lib/format';
import { periodFromPreset, PERIOD_LABEL, type PeriodPreset } from '@/lib/period';
import { grossMargin } from '@/lib/money';
import { REASON_LABEL } from '@/lib/labels';
import { cn } from '@/lib/utils';
import type { ProductSale } from '@/types/db';
import { SalesCompare } from './SalesCompare';
import { ReceivablesAlert } from '@/components/ReceivablesAlert';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Segmented, Skeleton } from '@/components/ui/misc';

// Paleta validada (scripts/validate_palette.js): entradas × saídas
const C_IN = '#6A9E38';
const C_OUT = '#91219F';
const C_MAIN = '#91219F';
const GRID = '#ECEDF0';
const AXIS = { fontSize: 12, fill: '#5B6170' };

function Stat({ icon, label, value, hint, tone = 'acai', to }: { icon: ReactNode; label: string; value: ReactNode; hint?: ReactNode; tone?: 'acai' | 'leaf' | 'mango' | 'red' | 'turq'; to?: string }) {
  const tones = {
    acai: 'bg-acai-50 text-acai-700', leaf: 'bg-leaf-50 text-leaf-700', mango: 'bg-mango-50 text-mango-700',
    red: 'bg-red-50 text-red-600', turq: 'bg-turq-50 text-turq-700',
  };
  const body = (
    <Card className={cn('h-full p-4 transition-shadow', to && 'hover:shadow-pop')}>
      <div className="flex items-start justify-between gap-2">
        <p className="text-[12.5px] font-medium text-ink-muted">{label}</p>
        <span className={cn('rounded-lg p-1.5', tones[tone])} aria-hidden>{icon}</span>
      </div>
      <div className="mt-1.5 text-[22px] font-bold tracking-tight text-ink tabular">{value}</div>
      {hint && <div className="mt-0.5 text-[12px] text-ink-muted">{hint}</div>}
    </Card>
  );
  return to ? <Link to={to} className="block rounded-2xl focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400">{body}</Link> : body;
}

function ChartTooltip({ active, payload, label, money = true }: { active?: boolean; payload?: { name: string; value: number; color: string }[]; label?: string; money?: boolean }) {
  if (!active || !payload?.length) return null;
  return (
    <div className="rounded-xl border border-line bg-white px-3 py-2 text-[12.5px] shadow-pop">
      {label && <div className="mb-1 font-semibold text-ink">{/^\d{4}-\d{2}-\d{2}$/.test(label) ? formatDate(label) : label}</div>}
      {payload.map((p) => (
        <div key={p.name} className="flex items-center gap-2 text-ink-muted">
          <span className="h-2 w-2 rounded-full" style={{ background: p.color }} />
          {p.name}: <b className="text-ink">{money ? formatBRL(p.value) : formatInt(p.value)}</b>
        </div>
      ))}
    </div>
  );
}

const plural = (n: number, one: string, many: string) => `${formatInt(n)} ${n === 1 ? one : many}`;

const moneyTick = (v: number) => (Math.abs(v) >= 1000 ? `R$ ${(v / 1000).toLocaleString('pt-BR', { maximumFractionDigits: 1 })} mil` : `R$ ${v.toLocaleString('pt-BR')}`);

// ---------- filtro próprio dos gráficos de série temporal ----------
type ChartPreset = 'day' | 'month' | 'year' | 'custom';
const CHART_PRESET_LABEL: Record<ChartPreset, string> = { day: 'Dia', month: 'Mês', year: 'Ano', custom: 'Personalizado' };
type Bucket = { key: string; label: string; in_value: number; out_value: number; revenue: number };

const MONTHS = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];
const MONTHS_FULL = ['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'];
const monthName = (ym: string) => `${MONTHS_FULL[Number(ym.slice(5, 7)) - 1]} de ${ym.slice(0, 4)}`;
const lastDayOfMonth = (ym: string) => addDaysISO(`${Number(ym.slice(5, 7)) === 12 ? Number(ym.slice(0, 4)) + 1 : ym.slice(0, 4)}-${String(Number(ym.slice(5, 7)) === 12 ? 1 : Number(ym.slice(5, 7)) + 1).padStart(2, '0')}-01`, -1);

function chartRange(preset: ChartPreset, f: { day: string; month: string; year: string; custom: { from: string; to: string } }) {
  if (preset === 'day') return { from: addDaysISO(f.day, -6), to: f.day };
  if (preset === 'month') return { from: `${f.month}-01`, to: lastDayOfMonth(f.month) };
  if (preset === 'year') return { from: `${f.year}-01-01`, to: `${f.year}-12-31` };
  return f.custom;
}

function useChartSeries(storeId: string) {
  const today = todayISO();
  const [preset, setPreset] = useState<ChartPreset>('day');
  const [day, setDay] = useState(today);
  const [month, setMonth] = useState(today.slice(0, 7));
  const [year, setYear] = useState(today.slice(0, 4));
  const [custom, setCustom] = useState(() => ({ from: addDaysISO(today, -29), to: today }));
  const range = useMemo(() => chartRange(preset, { day, month, year, custom }), [preset, day, month, year, custom]);
  const q = useDashboard(storeId, range.from, range.to);
  const spanDays = Math.round((Date.parse(range.to) - Date.parse(range.from)) / 86400000) + 1;
  const monthly = preset === 'year' || (preset === 'custom' && spanDays > 92);
  const series = useMemo<Bucket[]>(() => {
    const byDay = new Map((q.data?.daily ?? []).map((d) => [d.day, d]));
    const out: Bucket[] = [];
    if (!monthly) {
      for (let d = range.from; d <= range.to && out.length < 400; d = addDaysISO(d, 1)) {
        const r = byDay.get(d);
        out.push({ key: d, label: preset === 'month' ? d.slice(8) : shortDayLabel(d), in_value: r?.in_value ?? 0, out_value: r?.out_value ?? 0, revenue: r?.revenue ?? 0 });
      }
      return out;
    }
    const m = new Map<string, Bucket>();
    for (let d = range.from; d <= range.to && m.size < 400; d = addDaysISO(lastDayOfMonth(d.slice(0, 7)), 1)) {
      const k = d.slice(0, 7);
      m.set(k, { key: k, label: preset === 'year' ? MONTHS[Number(k.slice(5, 7)) - 1] : `${MONTHS[Number(k.slice(5, 7)) - 1]}/${k.slice(2, 4)}`, in_value: 0, out_value: 0, revenue: 0 });
    }
    for (const r of byDay.values()) {
      const b = m.get(r.day.slice(0, 7));
      if (b) { b.in_value += r.in_value; b.out_value += r.out_value; b.revenue += r.revenue; }
    }
    return [...m.values()];
  }, [q.data, monthly, range.from, range.to, preset]);
  const periodText = preset === 'day' ? `7 dias até ${formatDate(day)}`
    : preset === 'month' ? monthName(month)
    : preset === 'year' ? year
    : `${formatDate(range.from)} a ${formatDate(range.to)}${monthly ? ', por mês' : ''}`;
  const totalBuckets = preset === 'day' ? series.filter((b) => b.key === day) : series;
  const totals = totalBuckets.reduce((t, b) => ({ in_value: t.in_value + b.in_value, out_value: t.out_value + b.out_value, revenue: t.revenue + b.revenue }), { in_value: 0, out_value: 0, revenue: 0 });
  const totalsLabel = preset === 'day' ? ` em ${formatDate(day)}` : '';
  return { totals, totalsLabel, preset, setPreset, day, setDay, month, setMonth, year, setYear, custom, setCustom, series, monthly, periodText };
}
type ChartSeries = ReturnType<typeof useChartSeries>;

function ChartFilter({ c }: { c: ChartSeries }) {
  const field = 'h-8 px-2 text-[12.5px]';
  return (
    <div className="flex flex-col items-end gap-2">
      <Segmented ariaLabel="Período do gráfico" value={c.preset} onChange={c.setPreset}
        options={(['day', 'month', 'year', 'custom'] as ChartPreset[]).map((p) => ({ value: p, label: CHART_PRESET_LABEL[p] }))} />
      {c.preset === 'day' && (
        <Input type="date" aria-label="Dia final (mostra 7 dias até esta data)" value={c.day} onChange={(e) => e.target.value && c.setDay(e.target.value)} className={cn(field, 'w-[140px]')} />
      )}
      {c.preset === 'month' && (
        <Input type="month" aria-label="Mês" value={c.month} onChange={(e) => e.target.value && c.setMonth(e.target.value)} className={cn(field, 'w-[150px]')} />
      )}
      {c.preset === 'year' && (
        <Input type="number" aria-label="Ano" min={2000} max={2100} value={c.year} onChange={(e) => /^\d{4}$/.test(e.target.value) && c.setYear(e.target.value)} className={cn(field, 'w-[90px]')} />
      )}
      {c.preset === 'custom' && (
        <div className="flex items-center gap-1.5">
          <Input type="date" aria-label="Data inicial do gráfico" value={c.custom.from} max={c.custom.to} onChange={(e) => e.target.value && c.setCustom((x) => ({ ...x, from: e.target.value }))} className={cn(field, 'w-[136px]')} />
          <span className="text-ink-muted">a</span>
          <Input type="date" aria-label="Data final do gráfico" value={c.custom.to} min={c.custom.from} onChange={(e) => e.target.value && c.setCustom((x) => ({ ...x, to: e.target.value }))} className={cn(field, 'w-[136px]')} />
        </div>
      )}
    </div>
  );
}

function Totals({ items }: { items: { label: string; value: number; color: string }[] }) {
  return (
    <div className="mb-2 flex flex-wrap gap-x-6 gap-y-1">
      {items.map((i) => (
        <div key={i.label} className="text-[12.5px] text-ink-muted">
          <span className="mr-1.5 inline-block h-2 w-2 rounded-full" style={{ background: i.color }} />
          {i.label}: <b className="text-[15px] text-ink tabular">{formatBRL(i.value)}</b>
        </div>
      ))}
    </div>
  );
}

const chartDesc = (base: string, c: ChartSeries) => `${base} · ${c.periodText}`;

// ---------- vendas registradas ----------
const TOP_LIMIT = 8;

function TopProducts({ storeId, from, to, salesCount }: { storeId: string; from: string; to: string; salesCount: number }) {
  const [metric, setMetric] = useState<'quantity' | 'revenue'>('quantity');
  const [mode, setMode] = useState<'period' | 'compare'>('period');
  const { data, error, isLoading, refetch } = useProductSales(storeId, from, to);
  const byQty = metric === 'quantity';
  const rows = [...(data ?? [])].sort((a, b) => Number(b[metric]) - Number(a[metric])).slice(0, TOP_LIMIT);
  // Unidades diferentes (un, kg, L) não se somam: um total para cada.
  const units = new Map<string, number>();
  for (const p of data ?? []) units.set(p.unit, (units.get(p.unit) ?? 0) + Number(p.quantity));
  const valueText = (p: ProductSale) => (byQty ? formatQty(p.quantity, p.unit) : formatBRL(p.revenue));

  return (
    <Card>
      <CardHeader title="Vendas registradas" description={`Produtos por ${byQty ? 'quantidade' : 'receita'} ${mode === 'compare' ? 'em cada dia' : 'no período'}`}
        action={<Segmented ariaLabel="Ordenar produtos por" value={metric} onChange={setMetric}
          options={[{ value: 'quantity', label: 'Quantidade' }, { value: 'revenue', label: 'Receita' }]} />} />
      <CardBody>
        <Segmented ariaLabel="Modo de visualização" value={mode} onChange={setMode} className="mb-3"
          options={[{ value: 'period', label: 'No período' }, { value: 'compare', label: 'Comparar dias' }]} />
        {mode === 'compare' ? <SalesCompare storeId={storeId} metric={metric} />
          : error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Skeleton className="h-64 rounded-xl" /> : rows.length ? (<>
          <div className="mb-2 flex flex-wrap gap-x-6 gap-y-1 text-[12.5px] text-ink-muted">
            <div>Quantidade vendida: <b className="text-[15px] text-ink tabular">{[...units].map(([u, q]) => formatQty(q, u)).join(' · ')}</b></div>
            <div>Nº de vendas: <b className="text-[15px] text-ink tabular">{formatInt(salesCount)}</b></div>
          </div>
          <div style={{ height: Math.max(160, rows.length * 40) }} role="img"
            aria-label={`Vendas por produto: ${rows.map((p) => `${p.name}, ${valueText(p)}`).join('; ')}`}>
            <ResponsiveContainer>
              <BarChart data={rows} layout="vertical" margin={{ left: 0, right: 84 }}>
                <CartesianGrid horizontal={false} stroke={GRID} />
                <XAxis type="number" hide />
                <YAxis type="category" dataKey="name" tick={AXIS} width={130} axisLine={false} tickLine={false} interval={0} />
                <Tooltip cursor={{ fill: 'rgba(145,33,159,0.06)' }} content={({ active, payload }) => {
                  const p = payload?.[0]?.payload as ProductSale | undefined;
                  if (!active || !p) return null;
                  return (
                    <div className="rounded-xl border border-line bg-white px-3 py-2 text-[12.5px] text-ink-muted shadow-pop">
                      <div className="mb-1 font-semibold text-ink">{p.name}</div>
                      <div>Quantidade: <b className="text-ink">{formatQty(p.quantity, p.unit)}</b></div>
                      <div>Receita: <b className="text-ink">{formatBRL(p.revenue)}</b></div>
                    </div>
                  );
                }} />
                <Bar dataKey={metric} isAnimationActive={false} fill={C_MAIN} radius={[0, 4, 4, 0]} maxBarSize={22}>
                  <LabelList position="right" valueAccessor={(e: { payload?: ProductSale }) => (e.payload ? valueText(e.payload) : '')} style={{ fontSize: 12, fill: '#5B6170' }} />
                </Bar>
              </BarChart>
            </ResponsiveContainer>
          </div></>
        ) : <EmptyState title="Ainda sem vendas" />}
      </CardBody>
    </Card>
  );
}

export default function DashboardPage() {
  const { storeId, store, isAdmin } = useStore();
  const { openMovement } = useQuickActions();
  const navigate = useNavigate();
  const [preset, setPreset] = useState<PeriodPreset>('7d');
  const [custom, setCustom] = useState(() => { const p = periodFromPreset('30d'); return { from: p.from, to: p.to }; });
  const period = useMemo(() => periodFromPreset(preset, custom), [preset, custom]);
  const { data, isLoading, error, refetch, isFetching } = useDashboard(storeId, period.from, period.to);

  const flowChart = useChartSeries(storeId);
  const salesChart = useChartSeries(storeId);

  const k = data?.kpis;
  const margin = k ? grossMargin(k.revenue, k.cogs, k.cost_complete) : null;
  const isEmpty = k && k.active_skus === 0;
  const hasMovements = !!data?.daily.some((d) => d.in_count + d.out_count > 0);
  const flowHas = flowChart.series.some((d) => d.in_value + d.out_value > 0);
  const salesHas = salesChart.series.some((d) => d.revenue > 0);

  return (
    <>
      <PageHeader
        title="Visão geral"
        description={isFetching && !isLoading ? 'Atualizando…' : `${store.name} · ${formatDate(period.from)} a ${formatDate(period.to)}`}
        actions={
          <div className="flex flex-wrap items-center gap-2">
            <Segmented ariaLabel="Período" value={preset} onChange={setPreset}
              options={(['today', '7d', '30d', 'custom'] as PeriodPreset[]).map((p) => ({ value: p, label: PERIOD_LABEL[p] }))} />
            {preset === 'custom' && (
              <div className="flex items-center gap-1.5">
                <Input type="date" aria-label="Data inicial" value={custom.from} max={custom.to} onChange={(e) => e.target.value && setCustom((c) => ({ ...c, from: e.target.value }))} className="h-9 w-[150px]" />
                <span className="text-ink-muted">a</span>
                <Input type="date" aria-label="Data final" value={custom.to} min={custom.from} onChange={(e) => e.target.value && setCustom((c) => ({ ...c, to: e.target.value }))} className="h-9 w-[150px]" />
              </div>
            )}
          </div>
        }
      />

      <ReceivablesAlert />

      {/* Atalhos */}
      <div className="mb-5 grid grid-cols-2 gap-2 sm:grid-cols-4 [&>button]:h-auto [&>button]:min-h-12 [&>button]:whitespace-normal [&>button]:py-2 [&>button]:text-[13.5px] sm:[&>button]:text-[15px]">
        {isAdmin && <Button variant="secondary" size="lg" onClick={() => navigate('/produtos?novo=1')}><Package className="h-5 w-5 shrink-0 text-turq-700" />Adicionar produto</Button>}
        <Button variant="secondary" size="lg" onClick={() => openMovement('in')}><ArrowDownToLine className="h-5 w-5 shrink-0 text-leaf-600" />Registrar entrada</Button>
        <Button variant="secondary" size="lg" onClick={() => openMovement('out')}><ArrowUpFromLine className="h-5 w-5 shrink-0 text-acai-600" />Registrar saída</Button>
        <Button variant="secondary" size="lg" onClick={() => navigate('/vendas/nova')}><ReceiptText className="h-5 w-5 shrink-0 text-mango-600" />Lançar venda</Button>
      </div>

      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : isLoading || !k || !data ? (
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">{Array.from({ length: 8 }).map((_, i) => <Skeleton key={i} className="h-[104px] rounded-2xl" />)}</div>
      ) : isEmpty ? (
        <Card>
          <EmptyState
            icon={<Boxes className="h-7 w-7" />}
            title="Vamos começar o seu estoque"
            description={<>1. Cadastre os produtos, insumos e embalagens. 2. Registre o estoque inicial de cada um (motivo “Estoque inicial”). 3. A partir daí, lance compras, vendas e saídas — o painel se atualiza sozinho.</>}
            action={isAdmin ? <Button onClick={() => navigate('/produtos?novo=1')}><Package className="h-4 w-4" />Cadastrar primeiro produto</Button> : undefined}
          />
        </Card>
      ) : (
        <div className="space-y-5">
          {/* Indicadores de estoque */}
          <section aria-label="Indicadores de estoque" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat icon={<Package className="h-4 w-4" />} label="SKUs ativos" value={formatInt(k.active_skus)} hint={`${formatInt(k.stock_skus)} com estoque próprio`} to="/produtos" />
            <Stat icon={<Wallet className="h-4 w-4" />} label="Valor do estoque (custo)" value={formatBRL(k.stock_value)} tone="turq" to="/estoque" />
            <Stat icon={<AlertTriangle className="h-4 w-4" />} label="Abaixo do mínimo" value={formatInt(k.below_min)} tone={k.below_min ? 'mango' : 'leaf'} hint={k.below_min ? 'precisam de reposição' : 'tudo em dia'} to="/estoque?status=low" />
            <Stat icon={<PackageX className="h-4 w-4" />} label="Sem estoque" value={formatInt(k.out_of_stock)} tone={k.out_of_stock ? 'red' : 'leaf'} to="/estoque?status=out" />
          </section>

          <Card className="p-4">
            <div className="flex flex-wrap items-center gap-x-6 gap-y-2">
              <span className="text-[12.5px] font-medium text-ink-muted">Quantidade em estoque por unidade:</span>
              {k.qty_by_unit.length === 0 ? <span className="text-sm text-ink-muted">—</span> : k.qty_by_unit.map((u) => (
                <span key={u.unit} className="text-sm"><b className="tabular text-ink">{formatQty(u.quantity, u.unit)}</b> <span className="text-ink-muted">({u.skus} {u.skus === 1 ? 'item' : 'itens'})</span></span>
              ))}
            </div>
          </Card>

          {/* Indicadores do período */}
          <section aria-label="Indicadores do período" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat icon={<ReceiptText className="h-4 w-4" />} label="Receita bruta" value={formatBRL(k.revenue)} hint={`${plural(k.sales_count, 'venda', 'vendas')} · ticket médio ${formatBRL(k.avg_ticket)}`} tone="mango" to="/vendas" />
            <Stat icon={<CircleDollarSign className="h-4 w-4" />} label="Custo dos produtos vendidos" value={k.sales_count ? formatBRL(k.cogs) : '—'}
              hint={k.sales_missing_cost ? `${k.sales_missing_cost} venda(s) com item sem custo` : 'pelo custo médio'} />
            <Stat icon={<TrendingUp className="h-4 w-4" />} label="Margem bruta estimada" tone="leaf"
              value={margin ? formatBRL(margin.value) : '—'}
              hint={margin ? `${formatPct(margin.pct)} da receita · não é lucro líquido` : k.sales_count ? 'dados de custo insuficientes' : 'sem vendas no período'} />
            <Stat icon={<ShoppingCart className="h-4 w-4" />} label="Compras recebidas" value={formatBRL(k.purchases_total)} hint={plural(k.purchases_count, 'compra recebida', 'compras recebidas')} tone="turq" to="/compras" />
          </section>

          <div className="grid gap-5 lg:grid-cols-2">
            <Card>
              <CardHeader title="Entradas × saídas" description={chartDesc('Valor movimentado, a preço de custo', flowChart)} action={<ChartFilter c={flowChart} />} />
              <CardBody>
                {flowHas ? (<>
                  <Totals items={[{ label: `Total de entradas${flowChart.totalsLabel}`, value: flowChart.totals.in_value, color: C_IN }, { label: `Total de saídas${flowChart.totalsLabel}`, value: flowChart.totals.out_value, color: C_OUT }]} />
                  <div className="h-64" role="img" aria-label="Gráfico de barras de entradas e saídas por dia">
                    <ResponsiveContainer>
                      <BarChart data={flowChart.series} barGap={2} margin={{ left: 0, right: 8, top: 16 }}>
                        <CartesianGrid vertical={false} stroke={GRID} />
                        <XAxis dataKey="label" tick={AXIS} axisLine={false} tickLine={false} minTickGap={4} interval="preserveStartEnd" />
                        <YAxis tickFormatter={moneyTick} tick={AXIS} axisLine={false} tickLine={false} width={88} />
                        <Tooltip content={<ChartTooltip />} cursor={{ fill: 'rgba(145,33,159,0.06)' }} />
                        <Legend iconType="circle" iconSize={8} wrapperStyle={{ fontSize: 12.5 }} />
                        <Bar dataKey="in_value" name="Entradas" fill={C_IN} radius={[4, 4, 0, 0]} maxBarSize={22} />
                        <Bar dataKey="out_value" name="Saídas" fill={C_OUT} radius={[4, 4, 0, 0]} maxBarSize={22} />
                      </BarChart>
                    </ResponsiveContainer>
                  </div></>
                ) : <EmptyState title="Sem movimentações no período" description="Registre entradas e saídas para ver o gráfico." />}
              </CardBody>
            </Card>

            <Card>
              <CardHeader title="Evolução das vendas" description={chartDesc('Receita bruta', salesChart)} action={<ChartFilter c={salesChart} />} />
              <CardBody>
                {salesHas ? (<>
                  <Totals items={[{ label: `Total vendido${salesChart.totalsLabel}`, value: salesChart.totals.revenue, color: C_MAIN }]} />
                  <div className="h-64" role="img" aria-label="Gráfico de vendas por dia">
                    <ResponsiveContainer>
                      <BarChart data={salesChart.series} margin={{ left: 0, right: 8, top: 16 }}>
                        <CartesianGrid vertical={false} stroke={GRID} />
                        <XAxis dataKey="label" tick={AXIS} axisLine={false} tickLine={false} minTickGap={4} interval="preserveStartEnd" />
                        <YAxis tickFormatter={moneyTick} tick={AXIS} axisLine={false} tickLine={false} width={88} />
                        <Tooltip content={<ChartTooltip />} cursor={{ fill: 'rgba(145,33,159,0.06)' }} />
                        <Bar dataKey="revenue" name="Receita" fill={C_MAIN} radius={[4, 4, 0, 0]} maxBarSize={28} />
                      </BarChart>
                    </ResponsiveContainer>
                  </div></>
                ) : <EmptyState title="Nenhuma venda no período" description="Lance vendas em “Lançar venda”." />}
              </CardBody>
            </Card>

            <TopProducts storeId={storeId} from={period.from} to={period.to} salesCount={k.sales_count} />

            <Card>
              <CardHeader title="Estoque por categoria" description="Valor a preço de custo" />
              <CardBody>
                {data.by_category.some((c) => c.value > 0) ? (
                  <div style={{ height: Math.max(160, data.by_category.length * 40) }} role="img" aria-label="Gráfico de valor do estoque por categoria">
                    <ResponsiveContainer>
                      <BarChart data={data.by_category} layout="vertical" margin={{ left: 0, right: 16 }}>
                        <CartesianGrid horizontal={false} stroke={GRID} />
                        <XAxis type="number" tickFormatter={moneyTick} tick={AXIS} axisLine={false} tickLine={false} />
                        <YAxis type="category" dataKey="category" tick={AXIS} width={130} axisLine={false} tickLine={false} />
                        <Tooltip content={<ChartTooltip />} cursor={{ fill: 'rgba(145,33,159,0.06)' }} />
                        <Bar dataKey="value" name="Valor" fill="#21A99A" radius={[0, 4, 4, 0]} maxBarSize={22} />
                      </BarChart>
                    </ResponsiveContainer>
                  </div>
                ) : <EmptyState title="Sem valor em estoque" description="Os valores aparecem após registrar entradas com custo." />}
              </CardBody>
            </Card>

            <Card className="lg:col-span-2">
              <CardHeader title="Evolução do valor do estoque" description="Valor a custo no fim de cada dia" />
              <CardBody>
                {hasMovements || k.stock_value > 0 ? (
                  <div className="h-56" role="img" aria-label="Gráfico da evolução do valor do estoque">
                    <ResponsiveContainer>
                      <LineChart data={data.daily} margin={{ left: 0, right: 8, top: 16 }}>
                        <CartesianGrid vertical={false} stroke={GRID} />
                        <XAxis dataKey="day" tickFormatter={shortDayLabel} tick={AXIS} axisLine={false} tickLine={false} minTickGap={12} />
                        <YAxis tickFormatter={moneyTick} tick={AXIS} axisLine={false} tickLine={false} width={88} />
                        <Tooltip content={<ChartTooltip />} />
                        <Line type="monotone" dataKey="stock_value" name="Valor do estoque" stroke={C_MAIN} strokeWidth={2} dot={false} activeDot={{ r: 4 }} />
                      </LineChart>
                    </ResponsiveContainer>
                  </div>
                ) : <EmptyState title="Sem histórico ainda" />}
              </CardBody>
            </Card>
          </div>

          {/* Seções operacionais */}
          <div className="grid gap-5 lg:grid-cols-3">
            <Card>
              <CardHeader title="Precisam de reposição" action={<Link to="/estoque?status=low" className="text-[13px] font-medium text-acai-700 hover:underline">Ver todos</Link>} />
              <CardBody className="px-0 pb-2">
                {data.critical.length === 0 ? <p className="px-5 pb-3 text-sm text-ink-muted">Nenhum item abaixo do mínimo.</p> : (
                  <ul className="divide-y divide-line">
                    {data.critical.map((c) => (
                      <li key={c.id}><Link to={`/produtos/${c.id}`} className="flex items-center justify-between gap-3 px-5 py-2.5 text-sm hover:bg-surface">
                        <span className="min-w-0 truncate font-medium">{c.name}</span>
                        <span className="shrink-0 text-right">
                          <Badge tone={c.status === 'out' ? 'danger' : 'warning'}>{formatQty(c.quantity, c.unit)}</Badge>
                          <span className="ml-1.5 text-[12px] text-ink-muted">mín. {formatQty(c.min_stock)}</span>
                        </span>
                      </Link></li>
                    ))}
                  </ul>
                )}
              </CardBody>
            </Card>

            <Card>
              <CardHeader title="Validade" description={`Alertas: ${store.expiry_alert_days.join(', ')} dias`} action={<Link to="/estoque?aba=lotes" className="text-[13px] font-medium text-acai-700 hover:underline">Ver lotes</Link>} />
              <CardBody className="px-0 pb-2">
                {k.expired_lots > 0 && (
                  <p className="mx-5 mb-2 flex items-center gap-2 rounded-xl bg-red-50 px-3 py-2 text-[13px] text-red-700"><CalendarClock className="h-4 w-4" />{k.expired_lots} lote(s) vencido(s) — registre a baixa.</p>
                )}
                {data.expiring.length === 0 ? <p className="px-5 pb-3 text-sm text-ink-muted">Nenhum lote próximo do vencimento.</p> : (
                  <ul className="divide-y divide-line">
                    {data.expiring.map((l) => (
                      <li key={l.lot_id} className="flex items-center justify-between gap-3 px-5 py-2.5 text-sm">
                        <span className="min-w-0">
                          <span className="block truncate font-medium">{l.name}</span>
                          <span className="text-[12px] text-ink-muted">{l.lot_code ? `Lote ${l.lot_code} · ` : ''}{formatQty(l.remaining, l.unit)}</span>
                        </span>
                        <Badge tone={l.days < 0 ? 'danger' : l.days <= 7 ? 'warning' : 'info'}>
                          {l.days < 0 ? `Venceu ${formatDate(l.expiry_date)}` : l.days === 0 ? 'Vence hoje' : `${l.days} dia(s)`}
                        </Badge>
                      </li>
                    ))}
                  </ul>
                )}
              </CardBody>
            </Card>

            <Card>
              <CardHeader title="Últimas movimentações" action={<Link to="/movimentacoes" className="text-[13px] font-medium text-acai-700 hover:underline">Histórico</Link>} />
              <CardBody className="px-0 pb-2">
                {data.recent.length === 0 ? <p className="px-5 pb-3 text-sm text-ink-muted">Nenhuma movimentação ainda.</p> : (
                  <ul className="divide-y divide-line">
                    {data.recent.map((m) => (
                      <li key={m.id} className="flex items-center gap-3 px-5 py-2.5 text-sm">
                        <span className={cn('rounded-lg p-1.5', m.direction === 'in' ? 'bg-leaf-50 text-leaf-700' : 'bg-acai-50 text-acai-700')} aria-label={m.direction === 'in' ? 'Entrada' : 'Saída'}>
                          {m.direction === 'in' ? <ArrowDownToLine className="h-3.5 w-3.5" /> : <ArrowUpFromLine className="h-3.5 w-3.5" />}
                        </span>
                        <span className="min-w-0 flex-1">
                          <span className="block truncate font-medium">{m.product}</span>
                          <span className="text-[12px] text-ink-muted">{REASON_LABEL[m.reason]} · {formatDateTime(m.occurred_at)}{m.user ? ` · ${m.user}` : ''}</span>
                        </span>
                        <span className="shrink-0 font-semibold tabular">{m.direction === 'in' ? '+' : '−'}{formatQty(m.quantity, m.unit)}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </CardBody>
            </Card>
          </div>
        </div>
      )}
    </>
  );
}
