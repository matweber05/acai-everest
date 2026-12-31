import { useMemo, useState, type ReactNode } from 'react';
import { Link, Navigate, useSearchParams } from 'react-router-dom';
import ExpensesPage from './ExpensesPage';
import { FinanceTabs } from './FinanceTabs';
import {
  AlertTriangle, ArrowDownToLine, Banknote, Download, Landmark, HandCoins, Percent, PiggyBank, Receipt, ShoppingCart, TrendingDown, TrendingUp, Wallet,
} from 'lucide-react';
import { CartesianGrid, Legend, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { useStore } from '@/contexts/AuthContext';
import { useChannelReceivableSales, useFinancials } from '@/lib/api';
import { receivableByChannel, type ChannelReceivable } from '@/lib/channelReceivables';
import { formatBRL, formatCost, formatDate, formatInt, formatPct, formatQty, shortDayLabel } from '@/lib/format';
import { periodFromPreset, PERIOD_LABEL, type PeriodPreset } from '@/lib/period';
import { downloadCSV, type CsvColumn } from '@/lib/csv';
import { channelLabel, EXPENSE_CATEGORY_LABEL, PAYMENT_LABEL, REASON_LABEL } from '@/lib/labels';
import { toCents } from '@/lib/money';
import { cn } from '@/lib/utils';
import type { FinRow, Financials, PaymentMethod } from '@/types/db';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Input, Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Segmented, Skeleton } from '@/components/ui/misc';
import { Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';

const C_REV = '#91219F';
const C_COST = '#E0A100';
const C_PROFIT = '#6A9E38';
const GRID = '#ECEDF0';
const AXIS = { fontSize: 12, fill: '#5B6170' };
/** Abaixo disto o produto é sinalizado como margem apertada. */
const LOW_MARGIN_PCT = 30;

const money = (cents: number) => cents / 100;
/** Lucro/margem de uma linha; null quando algum custo é desconhecido (mesma regra do restante do app). */
function profitOf(r: FinRow) {
  if (!r.cost_complete) return null;
  const profit = money(toCents(r.revenue) - toCents(r.cogs));
  return { profit, pct: r.revenue > 0 ? Math.round((profit / r.revenue) * 1000) / 10 : null };
}
const marginTone = (pct: number | null | undefined) => (pct == null ? 'neutral' : pct < 0 ? 'danger' : pct < LOW_MARGIN_PCT ? 'warning' : 'success') as 'neutral' | 'danger' | 'warning' | 'success';

function Stat({ icon, label, value, hint, tone = 'acai' }: { icon: ReactNode; label: string; value: ReactNode; hint?: ReactNode; tone?: 'acai' | 'leaf' | 'mango' | 'red' | 'turq' }) {
  const tones = { acai: 'bg-acai-50 text-acai-700', leaf: 'bg-leaf-50 text-leaf-700', mango: 'bg-mango-50 text-mango-700', red: 'bg-red-50 text-red-600', turq: 'bg-turq-50 text-turq-700' };
  return (
    <Card className="h-full p-4">
      <div className="flex items-start justify-between gap-2">
        <p className="text-[12.5px] font-medium text-ink-muted">{label}</p>
        <span className={cn('rounded-lg p-1.5', tones[tone])} aria-hidden>{icon}</span>
      </div>
      <div className="mt-1.5 text-[22px] font-bold tracking-tight text-ink tabular">{value}</div>
      {hint && <div className="mt-0.5 text-[12px] text-ink-muted">{hint}</div>}
    </Card>
  );
}

function MarginBadge({ pct }: { pct: number | null | undefined }) {
  return pct == null ? <span className="text-ink-soft">—</span> : <Badge tone={marginTone(pct)}>{formatPct(pct)}</Badge>;
}

type Tab = 'product' | 'category' | 'channel' | 'payment' | 'expenses' | 'losses' | 'pricing';
type Sort = 'revenue' | 'profit' | 'margin' | 'quantity';

export default function FinancePage() {
  const [params] = useSearchParams();
  return params.get('aba') === 'despesas' ? <ExpensesPage /> : <Summary />;
}

function Summary() {
  const { storeId, store, isAdmin } = useStore();
  const [preset, setPreset] = useState<PeriodPreset>('30d');
  const [custom, setCustom] = useState(() => { const p = periodFromPreset('30d'); return { from: p.from, to: p.to }; });
  const [tab, setTab] = useState<Tab>('product');
  const [sort, setSort] = useState<Sort>('profit');
  const period = useMemo(() => periodFromPreset(preset, custom), [preset, custom]);
  const { data, isLoading, error, refetch, isFetching } = useFinancials(storeId, period.from, period.to, isAdmin);

  if (!isAdmin) return <Navigate to="/" replace />;

  return (
    <>
      <PageHeader
        title="Financeiro"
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
      <FinanceTabs />
      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : isLoading || !data ? (
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">{Array.from({ length: 12 }).map((_, i) => <Skeleton key={i} className="h-[104px] rounded-2xl" />)}</div>
      ) : <Content d={data} period={period} tab={tab} setTab={setTab} sort={sort} setSort={setSort} />}
    </>
  );
}

function Content({ d, period, tab, setTab, sort, setSort }: { d: Financials; period: { from: string; to: string }; tab: Tab; setTab: (t: Tab) => void; sort: Sort; setSort: (s: Sort) => void }) {
  const k = d.kpis;
  // lucro parcial (só com custos conhecidos) para o resultado, mesmo quando há vendas sem custo
  const grossValue = money(toCents(k.revenue) - toCents(k.cogs));
  const grossPct = k.revenue > 0 ? Math.round((grossValue / k.revenue) * 1000) / 10 : null;
  // lucro líquido = lucro bruto − perdas − consumo interno − despesas operacionais
  const result = money(toCents(grossValue) - toCents(k.losses) - toCents(k.internal_use) - toCents(k.expenses_total));
  const netPct = k.revenue > 0 ? Math.round((result / k.revenue) * 1000) / 10 : null;
  const partial = !k.cost_complete;
  const partialHint = partial ? `parcial · ${formatInt(k.sales_missing_cost)} venda(s) sem custo` : undefined;

  if (k.sales_count === 0 && k.purchases_count === 0 && d.losses.length === 0 && k.receivable_count === 0 && k.expenses_total === 0) {
    // um período sem lançamentos (ex.: datas futuras) ainda pode ter repasses e vencimentos a receber
    return (
      <div className="space-y-5">
        <Card><EmptyState icon={<Wallet className="h-7 w-7" />} title="Sem movimentação financeira no período" description="Lance vendas e compras (ou escolha outro período) para ver receita, custos e lucro." /></Card>
        <Card><ReceivableByChannel period={period} /></Card>
      </div>
    );
  }

  return (
    <div className="space-y-5">
      {partial && (
        <div role="alert" className="flex items-start gap-2 rounded-2xl border border-mango-200 bg-mango-50 px-4 py-3 text-[13.5px] text-mango-800">
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
          <span>{formatInt(k.sales_missing_cost)} venda(s) do período têm item sem custo cadastrado. O lucro total considera só os custos conhecidos (parcial) e a margem desses produtos não é exibida. Cadastre o custo ou registre a compra dos insumos.</span>
        </div>
      )}

      <section aria-label="Resultado do período" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat icon={<Receipt className="h-4 w-4" />} label="Receita líquida" value={formatBRL(k.revenue)}
          hint={`${formatInt(k.sales_count)} venda(s)${k.discounts > 0 ? ` · ${formatBRL(k.discounts)} em descontos` : ''}${k.returns > 0 ? ` · ${formatBRL(k.returns)} devolvidos` : ''}`} />
        <Stat icon={<ShoppingCart className="h-4 w-4" />} label="Custo dos produtos vendidos" tone="mango" value={formatBRL(k.cogs)} hint={partialHint ?? 'CMV (custo médio)'} />
        <Stat icon={<TrendingUp className="h-4 w-4" />} label="Lucro bruto" tone={grossValue < 0 ? 'red' : 'leaf'} value={formatBRL(grossValue)} hint={partialHint ?? 'receita − custo'} />
        <Stat icon={<Percent className="h-4 w-4" />} label="Margem bruta" tone={marginTone(grossPct) === 'danger' ? 'red' : marginTone(grossPct) === 'warning' ? 'mango' : 'leaf'}
          value={grossPct == null ? '—' : formatPct(grossPct)} hint={partialHint ?? 'lucro bruto ÷ receita'} />
      </section>

      <section aria-label="Deduções do lucro" className="grid grid-cols-2 gap-3 lg:grid-cols-3">
        <Stat icon={<TrendingDown className="h-4 w-4" />} label="Perdas de estoque" tone={k.losses > 0 ? 'red' : 'leaf'} value={formatBRL(k.losses)} hint="perda, vencido, avaria e ajustes (a custo)" />
        <Stat icon={<HandCoins className="h-4 w-4" />} label="Consumo interno" tone="mango" value={formatBRL(k.internal_use)} hint="saídas de consumo (a custo)" />
        <Stat icon={<Landmark className="h-4 w-4" />} label="Despesas operacionais" tone="mango" value={formatBRL(k.expenses_total)}
          hint={k.expenses_total > 0 ? `${formatBRL(k.expenses_recurring)} fixas · ${formatBRL(k.expenses_oneoff)} avulsas` : <>nenhuma no período · <Link to="/financeiro?aba=despesas" className="underline">cadastrar</Link></>} />
      </section>

      <section aria-label="Lucro líquido e compras" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat icon={<PiggyBank className="h-4 w-4" />} label="Lucro líquido" tone={result < 0 ? 'red' : 'leaf'} value={formatBRL(result)}
          hint={partial ? 'parcial · há vendas sem custo' : 'lucro bruto − perdas − consumo − despesas'} />
        <Stat icon={<Percent className="h-4 w-4" />} label="Margem líquida" tone={result < 0 ? 'red' : 'leaf'} value={netPct == null ? '—' : formatPct(netPct)} hint="lucro líquido ÷ receita" />
        <Stat icon={<ArrowDownToLine className="h-4 w-4" />} label="Compras recebidas" tone="turq" value={formatBRL(k.purchases_total)}
          hint={`${formatInt(k.purchases_count)} compra(s)${k.purchases_freight > 0 ? ` · ${formatBRL(k.purchases_freight)} de frete` : ''} · já no custo`} />
        <Stat icon={<Receipt className="h-4 w-4" />} label="Ticket médio" value={formatBRL(k.avg_ticket)} hint={`${formatInt(k.items_sold)} item(ns) vendidos`} />
      </section>

      <section aria-label="Caixa e recebíveis" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat icon={<Banknote className="h-4 w-4" />} label="Recebido no período" tone="leaf" value={formatBRL(k.received_in_period)} hint="vendas à vista + recebimentos de clientes" />
        <Stat icon={<Wallet className="h-4 w-4" />} label="A receber (em aberto)" tone="turq" value={formatBRL(k.receivable_open)}
          hint={`${formatInt(k.receivable_count)} pedido(s)${k.receivable_due_7d > 0 ? ` · ${formatBRL(k.receivable_due_7d)} vence em 7 dias` : ''}`} />
        <Stat icon={<AlertTriangle className="h-4 w-4" />} label="Vencido" tone={k.receivable_overdue > 0 ? 'red' : 'leaf'} value={formatBRL(k.receivable_overdue)} hint={k.receivable_overdue > 0 ? 'cobrar clientes em atraso' : 'nada em atraso'} />
        <Stat icon={<ShoppingCart className="h-4 w-4" />} label="Estoque parado (custo)" value={formatBRL(k.stock_value)} hint="dinheiro investido em mercadoria" />
      </section>

      <Card>
        <CardHeader title="Receita, custo e lucro por dia" description="Custo = CMV das vendas do dia. Lucro = receita − custo." />
        <CardBody>
          <div className="h-[280px]" role="img" aria-label="Gráfico diário de receita, custo e lucro">
            <ResponsiveContainer width="100%" height="100%">
              <LineChart data={d.daily.map((x) => ({ day: x.day, Receita: x.revenue, Custo: x.cogs, Lucro: money(toCents(x.revenue) - toCents(x.cogs)) }))} margin={{ top: 8, right: 12, left: 0, bottom: 0 }}>
                <CartesianGrid stroke={GRID} vertical={false} />
                <XAxis dataKey="day" tickFormatter={shortDayLabel} tick={AXIS} tickLine={false} axisLine={false} minTickGap={24} />
                <YAxis tick={AXIS} tickLine={false} axisLine={false} width={64} tickFormatter={(v: number) => `R$ ${v.toLocaleString('pt-BR')}`} />
                <Tooltip formatter={(v: number) => formatBRL(v)} labelFormatter={(l: string) => formatDate(l)} />
                <Legend />
                <Line type="monotone" dataKey="Receita" stroke={C_REV} strokeWidth={2.5} dot={false} />
                <Line type="monotone" dataKey="Custo" stroke={C_COST} strokeWidth={2} dot={false} />
                <Line type="monotone" dataKey="Lucro" stroke={C_PROFIT} strokeWidth={2.5} dot={false} />
              </LineChart>
            </ResponsiveContainer>
          </div>
        </CardBody>
      </Card>

      <Card>
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-line p-3">
          <Segmented<Tab> ariaLabel="Detalhamento" value={tab} onChange={setTab} options={[
            { value: 'product', label: 'Por produto' }, { value: 'category', label: 'Por categoria' }, { value: 'channel', label: 'Por canal' },
            { value: 'payment', label: 'Por pagamento' }, { value: 'expenses', label: 'Despesas' }, { value: 'losses', label: 'Perdas' }, { value: 'pricing', label: 'Precificação' },
          ]} />
          {tab === 'product' && (
            <label className="flex items-center gap-2 text-[13px] text-ink-muted">Ordenar por
              <Select value={sort} onChange={(e) => setSort(e.target.value as Sort)} className="h-9 w-[160px]">
                <option value="profit">Maior lucro</option><option value="revenue">Maior receita</option>
                <option value="margin">Maior margem</option><option value="quantity">Mais vendidos</option>
              </Select>
            </label>
          )}
        </div>
        {tab === 'product' && <ByProduct d={d} sort={sort} totalProfit={grossValue} />}
        {tab === 'category' && <Grouped rows={d.by_category.map((r) => ({ ...r, label: r.name, sales: null }))} first="Categoria" file="categoria" total={d.kpis} />}
        {tab === 'channel' && <ReceivableByChannel period={period} />}
        {tab === 'channel' && <Grouped rows={d.by_channel.map((r) => ({ ...r, key: r.key, label: channelLabel(r.key), quantity: null }))} first="Canal" file="canal" total={d.kpis} period={period} salesHref={(r) => `/vendas?canal=${encodeURIComponent(r.key as string)}&de=${period.from}&ate=${period.to}&situacao=confirmed`} />}
        {tab === 'payment' && <Grouped rows={d.by_payment.map((r) => ({ ...r, label: PAYMENT_LABEL[r.key as PaymentMethod] ?? r.key, quantity: null }))} first="Forma de pagamento" file="pagamento" total={d.kpis} />}
        {tab === 'expenses' && <Expenses d={d} />}
        {tab === 'losses' && <Losses d={d} />}
        {tab === 'pricing' && <Pricing d={d} />}
      </Card>

      <p className="px-1 text-[12.5px] text-ink-muted">
        Lucro líquido = receita − custo dos produtos − perdas − consumo interno − despesas do período. Compras de estoque não entram direto (viram custo quando o produto é vendido).
        As despesas não são rateadas por produto. Vendas canceladas não entram.
      </p>
    </div>
  );
}

interface GroupRow extends FinRow { key?: string; label: string; quantity: number | null; sales: number | null }

function Grouped({ rows, first, file, total, period, salesHref }: { rows: GroupRow[]; first: string; file: string; total: Financials['kpis']; period?: { from: string; to: string }; salesHref?: (r: GroupRow) => string }) {
  const cols: CsvColumn<GroupRow>[] = [
    { header: first, value: (r) => r.label }, { header: 'Receita', value: (r) => r.revenue }, { header: 'Custo', value: (r) => (r.cost_complete ? r.cogs : null) },
    { header: 'Lucro', value: (r) => profitOf(r)?.profit }, { header: 'Margem %', value: (r) => profitOf(r)?.pct },
  ];
  if (!rows.length) return <EmptyState title="Sem vendas no período" />;
  return (
    <>
      <ExportBar onExport={() => downloadCSV(`financeiro-${file}.csv`, rows, cols)} />
      {period && <p className="px-4 pb-2 text-[13px] text-ink-muted">Vendas confirmadas de <strong>{formatDate(period.from)}</strong> a <strong>{formatDate(period.to)}</strong>{salesHref ? '. Clique no número de vendas para ver quais são.' : '.'}</p>}
      <Table>
        <THead><tr><TH>{first}</TH><TH className="text-right">{rows[0].sales != null ? 'Vendas' : 'Qtd.'}</TH><TH className="text-right">Receita</TH><TH className="text-right">% da receita</TH><TH className="text-right">Custo</TH><TH className="text-right">Lucro</TH><TH className="text-right">Margem</TH></tr></THead>
        <TBody>
          {rows.map((r) => {
            const p = profitOf(r);
            return (
              <TR key={r.label}>
                <TD className="font-medium">{r.label}</TD>
                <TD className="text-right tabular">{salesHref && r.sales != null ? <Link to={salesHref(r)} className="font-semibold text-acai-700 underline-offset-2 hover:underline" title="Ver as vendas deste canal no período">{formatInt(r.sales)}</Link> : formatInt(r.sales ?? r.quantity)}</TD>
                <TD className="text-right tabular">{formatBRL(r.revenue)}</TD>
                <TD className="text-right tabular text-ink-muted">{total.revenue > 0 ? formatPct(Math.round((r.revenue / total.revenue) * 1000) / 10) : '—'}</TD>
                <TD className="text-right tabular">{r.cost_complete ? formatBRL(r.cogs) : '—'}</TD>
                <TD className={cn('text-right tabular font-semibold', p && p.profit < 0 && 'text-red-600')}>{p ? formatBRL(p.profit) : '—'}</TD>
                <TD className="text-right"><MarginBadge pct={p?.pct} /></TD>
              </TR>
            );
          })}
        </TBody>
      </Table>
    </>
  );
}

function ReceivableByChannel({ period }: { period: { from: string; to: string } }) {
  const { storeId, store } = useStore();
  const { data, isLoading, error, refetch } = useChannelReceivableSales(storeId, period.from, period.to);
  const rows = useMemo(() => receivableByChannel(data ?? [], period.from, period.to, store.payout_rules), [data, period.from, period.to, store.payout_rules]);
  const sum = (k: 'payout' | 'credit' | 'total') => rows.reduce((a, r) => a + toCents(r[k]), 0) / 100;
  const cols: CsvColumn<ChannelReceivable>[] = [
    { header: 'Canal', value: (r) => channelLabel(r.channel) }, { header: 'Vendas', value: (r) => r.sales },
    { header: 'Repasse dos apps', value: (r) => r.payout }, { header: 'A prazo em aberto', value: (r) => r.credit }, { header: 'Total a receber', value: (r) => r.total },
  ];
  const sales = rows.reduce((a, r) => a + r.sales, 0);

  return (
    <section aria-label="A receber por canal" className="border-b border-line pb-2">
      <div className="px-4 pt-4">
        <h3 className="text-[15px] font-semibold text-ink">A receber por canal</h3>
        <p className="mt-0.5 text-[13px] text-ink-muted">
          Previsto para entrar de <strong>{formatDate(period.from)}</strong> a <strong>{formatDate(period.to)}</strong>, mesmo de vendas anteriores:
          repasses dos apps pela regra de cada um (<Link to="/configuracoes" className="underline">Configurações</Link> → Repasses dos apps) e saldo das vendas a prazo pelo vencimento.
          O repasse é uma previsão: o sistema não registra se o app já pagou.
        </p>
      </div>
      {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Skeleton className="m-4 h-24 rounded-xl" />
        : !rows.length ? <EmptyState title="Nada a receber neste período" /> : (
          <>
            <ExportBar onExport={() => downloadCSV('financeiro-a-receber-por-canal.csv', rows, cols)} />
            <Table>
              <THead><tr><TH>Canal</TH><TH className="text-right">Vendas</TH><TH className="text-right">Repasse dos apps</TH><TH className="text-right">A prazo em aberto</TH><TH className="text-right">Total a receber</TH></tr></THead>
              <TBody>
                {rows.map((r) => (
                  <TR key={r.channel}>
                    <TD className="font-medium">{channelLabel(r.channel)}</TD>
                    <TD className="text-right tabular">{formatInt(r.sales)}</TD>
                    <TD className="text-right tabular">{r.payout ? formatBRL(r.payout) : '—'}</TD>
                    <TD className="text-right tabular">{r.credit ? formatBRL(r.credit) : '—'}</TD>
                    <TD className="text-right tabular font-semibold">{formatBRL(r.total)}</TD>
                  </TR>
                ))}
                <TR>
                  <TD className="font-bold">Total</TD>
                  <TD className="text-right tabular font-bold">{formatInt(sales)}</TD>
                  <TD className="text-right tabular font-bold">{formatBRL(sum('payout'))}</TD>
                  <TD className="text-right tabular font-bold">{formatBRL(sum('credit'))}</TD>
                  <TD className="text-right tabular font-bold text-acai-700">{formatBRL(sum('total'))}</TD>
                </TR>
              </TBody>
            </Table>
          </>
        )}
    </section>
  );
}

function ExportBar({ onExport }: { onExport: () => void }) {
  return <div className="flex justify-end px-3 pt-3"><Button variant="secondary" size="sm" onClick={onExport}><Download className="h-4 w-4" />Exportar CSV</Button></div>;
}

function ByProduct({ d, sort, totalProfit }: { d: Financials; sort: Sort; totalProfit: number }) {
  const rows = useMemo(() => {
    const list = d.by_product.map((r) => ({ ...r, p: profitOf(r) }));
    const key = (r: (typeof list)[number]) => sort === 'revenue' ? r.revenue : sort === 'quantity' ? r.quantity : sort === 'margin' ? (r.p?.pct ?? -Infinity) : (r.p?.profit ?? -Infinity);
    return list.sort((a, b) => key(b) - key(a));
  }, [d.by_product, sort]);
  const cols: CsvColumn<(typeof rows)[number]>[] = [
    { header: 'SKU', value: (r) => r.sku }, { header: 'Produto', value: (r) => r.name }, { header: 'Categoria', value: (r) => r.category },
    { header: 'Quantidade', value: (r) => r.quantity }, { header: 'Receita', value: (r) => r.revenue }, { header: 'Custo', value: (r) => (r.cost_complete ? r.cogs : null) },
    { header: 'Lucro', value: (r) => r.p?.profit }, { header: 'Margem %', value: (r) => r.p?.pct },
    { header: 'Lucro unitário', value: (r) => (r.p ? Math.round((r.p.profit / r.quantity) * 100) / 100 : null) },
  ];
  if (!rows.length) return <EmptyState title="Sem vendas no período" />;
  return (
    <>
      <ExportBar onExport={() => downloadCSV('financeiro-produtos.csv', rows, cols)} />
      <Table>
        <THead><tr><TH>Produto</TH><TH className="text-right">Qtd.</TH><TH className="text-right">Receita</TH><TH className="text-right">Custo</TH><TH className="text-right">Lucro</TH><TH className="text-right">Lucro/un.</TH><TH className="text-right">Margem</TH><TH className="text-right">% do lucro</TH></tr></THead>
        <TBody>
          {rows.map((r) => (
            <TR key={r.product_id}>
              <TD><div className="font-medium">{r.name}</div><div className="text-[12px] text-ink-muted">{r.category} · {r.sku}</div></TD>
              <TD className="text-right tabular">{formatQty(r.quantity, r.unit)}</TD>
              <TD className="text-right tabular">{formatBRL(r.revenue)}</TD>
              <TD className="text-right tabular">{r.cost_complete ? formatBRL(r.cogs) : <span title="Custo não cadastrado">sem custo</span>}</TD>
              <TD className={cn('text-right tabular font-semibold', r.p && r.p.profit < 0 && 'text-red-600')}>{r.p ? formatBRL(r.p.profit) : '—'}</TD>
              <TD className="text-right tabular">{r.p ? formatBRL(r.p.profit / r.quantity) : '—'}</TD>
              <TD className="text-right"><MarginBadge pct={r.p?.pct} /></TD>
              <TD className="text-right tabular text-ink-muted">{r.p && totalProfit > 0 ? formatPct(Math.round((r.p.profit / totalProfit) * 1000) / 10) : '—'}</TD>
            </TR>
          ))}
        </TBody>
      </Table>
    </>
  );
}

function Expenses({ d }: { d: Financials }) {
  const total = d.kpis.expenses_total;
  if (!d.expenses.length) return <EmptyState icon={<Landmark className="h-7 w-7" />} title="Nenhuma despesa no período" description="Cadastre aluguel, salários, energia e outros custos para chegar ao lucro líquido."
    action={<Link to="/financeiro?aba=despesas"><Button><Landmark className="h-4 w-4" />Cadastrar despesas</Button></Link>} />;
  return (
    <>
      <div className="flex justify-end px-3 pt-3"><Link to="/financeiro?aba=despesas"><Button variant="secondary" size="sm">Gerenciar despesas</Button></Link></div>
      <Table>
        <THead><tr><TH>Categoria</TH><TH className="text-right">Lançamentos</TH><TH className="text-right">Valor</TH><TH className="text-right">% das despesas</TH><TH className="text-right">% da receita</TH></tr></THead>
        <TBody>
          {d.expenses.map((r) => (
            <TR key={r.category}><TD className="font-medium">{EXPENSE_CATEGORY_LABEL[r.category]}</TD><TD className="text-right tabular">{formatInt(r.count)}</TD>
              <TD className="text-right tabular font-semibold">{formatBRL(r.value)}</TD>
              <TD className="text-right tabular text-ink-muted">{total > 0 ? formatPct(Math.round((r.value / total) * 1000) / 10) : '—'}</TD>
              <TD className="text-right tabular text-ink-muted">{d.kpis.revenue > 0 ? formatPct(Math.round((r.value / d.kpis.revenue) * 1000) / 10) : '—'}</TD></TR>
          ))}
        </TBody>
      </Table>
    </>
  );
}

function Losses({ d }: { d: Financials }) {
  if (!d.losses.length) return <EmptyState title="Nenhuma perda ou consumo no período" description="Perdas, vencidos, avarias, consumo interno e ajustes de inventário aparecem aqui, valorizados a custo." />;
  return (
    <Table>
      <THead><tr><TH>Motivo</TH><TH className="text-right">Movimentações</TH><TH className="text-right">Valor (custo)</TH></tr></THead>
      <TBody>
        {d.losses.map((r) => (
          <TR key={r.reason}><TD className="font-medium">{REASON_LABEL[r.reason]}</TD><TD className="text-right tabular">{formatInt(r.count)}</TD>
            <TD className={cn('text-right tabular font-semibold', r.value > 0 && 'text-red-600')}>{formatBRL(r.value)}</TD></TR>
        ))}
      </TBody>
    </Table>
  );
}

function Pricing({ d }: { d: Financials }) {
  const rows = useMemo(() => d.pricing.map((r) => {
    const cost = r.cost != null && r.cost > 0 ? r.cost : null;
    const unitProfit = cost != null ? r.sale_price - cost : null;
    return { ...r, cost, unitProfit, pct: unitProfit != null ? Math.round((unitProfit / r.sale_price) * 1000) / 10 : null, markup: cost != null ? Math.round((unitProfit! / cost) * 1000) / 10 : null };
  }).sort((a, b) => (a.pct ?? 101) - (b.pct ?? 101)), [d.pricing]);
  const cols: CsvColumn<(typeof rows)[number]>[] = [
    { header: 'SKU', value: (r) => r.sku }, { header: 'Produto', value: (r) => r.name }, { header: 'Preço de venda', value: (r) => r.sale_price },
    { header: 'Custo atual', value: (r) => r.cost }, { header: 'Lucro unitário', value: (r) => r.unitProfit }, { header: 'Margem %', value: (r) => r.pct }, { header: 'Markup %', value: (r) => r.markup },
  ];
  if (!rows.length) return <EmptyState title="Nenhum produto com preço de venda" description="Cadastre o preço de venda dos produtos para ver a margem de catálogo." />;
  return (
    <>
      <p className="px-4 pt-3 text-[12.5px] text-ink-muted">Margem de catálogo hoje: preço de venda × custo atual (custo médio do estoque ou, nos produtos de ficha técnica, soma dos ingredientes). Ordenado da menor para a maior margem.</p>
      <ExportBar onExport={() => downloadCSV('financeiro-precificacao.csv', rows, cols)} />
      <Table>
        <THead><tr><TH>Produto</TH><TH className="text-right">Preço</TH><TH className="text-right">Custo atual</TH><TH className="text-right">Lucro/un.</TH><TH className="text-right">Margem</TH><TH className="text-right">Markup</TH></tr></THead>
        <TBody>
          {rows.map((r) => (
            <TR key={r.product_id}>
              <TD><div className="font-medium">{r.name}</div><div className="text-[12px] text-ink-muted">{r.category} · {r.recipe ? 'ficha técnica' : r.sku}</div></TD>
              <TD className="text-right tabular">{formatBRL(r.sale_price)}</TD>
              <TD className="text-right tabular">{r.cost != null ? formatCost(r.cost) : <span className="text-ink-soft">sem custo</span>}</TD>
              <TD className={cn('text-right tabular font-semibold', r.unitProfit != null && r.unitProfit < 0 && 'text-red-600')}>{r.unitProfit != null ? formatBRL(r.unitProfit) : '—'}</TD>
              <TD className="text-right"><MarginBadge pct={r.pct} /></TD>
              <TD className="text-right tabular text-ink-muted">{r.markup != null ? formatPct(r.markup) : '—'}</TD>
            </TR>
          ))}
        </TBody>
      </Table>
    </>
  );
}
