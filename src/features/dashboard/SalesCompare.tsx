import { useState } from 'react';
import { Bar, BarChart, CartesianGrid, LabelList, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { useDashboard, useProductSales } from '@/lib/api';
import { addDaysISO, todayISO, formatBRL, formatDate, formatInt, formatPct, formatQty, shortDayLabel } from '@/lib/format';
import { compareSales, variation, type ComparedProduct } from '@/lib/salesCompare';
import { cn } from '@/lib/utils';
import { Input } from '@/components/ui/form';
import { EmptyState, ErrorState, Skeleton } from '@/components/ui/misc';

// Mesmo par validado do gráfico de entradas × saídas.
const C_A = '#6A9E38';
const C_B = '#91219F';
const TOP_LIMIT = 8;

function useDaySales(storeId: string, day: string) {
  const totals = useDashboard(storeId, day, day);
  const products = useProductSales(storeId, day, day);
  return {
    kpis: totals.data?.kpis,
    products: products.data,
    error: totals.error ?? products.error,
    // Ao trocar a data, não mostra os números do dia anterior com o rótulo do novo.
    loading: totals.isLoading || products.isLoading || totals.isPlaceholderData || products.isPlaceholderData,
    refetch: () => { void totals.refetch(); void products.refetch(); },
  };
}

function Variation({ a, b }: { a: number; b: number }) {
  const v = variation(a, b);
  if (v == null) return <span className="text-ink-muted">—</span>;
  return <span className={cn('font-semibold', v > 0 && 'text-leaf-700', v < 0 && 'text-red-600', v === 0 && 'text-ink-muted')}>{v > 0 ? '+' : ''}{formatPct(v)}</span>;
}

export function SalesCompare({ storeId, metric }: { storeId: string; metric: 'quantity' | 'revenue' }) {
  const today = todayISO();
  const [dayA, setDayA] = useState(() => addDaysISO(today, -1));
  const [dayB, setDayB] = useState(today);
  const a = useDaySales(storeId, dayA);
  const b = useDaySales(storeId, dayB);

  const name = (d: string) => (d === today ? 'Hoje' : d === addDaysISO(today, -1) ? 'Ontem' : formatDate(d));
  // Na legenda, a data curta acompanha "Hoje"/"Ontem"; em outro ano, mostra a data inteira.
  const legend = (d: string) => (name(d) === formatDate(d) ? formatDate(d) : `${name(d)} (${shortDayLabel(d)})`);

  const error = a.error ?? b.error;
  const loading = a.loading || b.loading;
  const rows = compareSales(a.products ?? [], b.products ?? [], metric).slice(0, TOP_LIMIT);
  const valueText = (v: number, unit: string) => (metric === 'quantity' ? formatQty(v, unit) : formatBRL(v));
  const field = 'h-8 w-[140px] px-2 text-[12.5px]';

  return (
    <>
      <div className="mb-3 flex flex-wrap items-center gap-2 text-[12.5px] text-ink-muted">
        <span className="h-2 w-2 rounded-full" style={{ background: C_A }} aria-hidden />
        <Input type="date" aria-label="Primeiro dia da comparação" value={dayA} onChange={(e) => e.target.value && setDayA(e.target.value)} className={field} />
        <span>comparado com</span>
        <span className="h-2 w-2 rounded-full" style={{ background: C_B }} aria-hidden />
        <Input type="date" aria-label="Segundo dia da comparação" value={dayB} onChange={(e) => e.target.value && setDayB(e.target.value)} className={field} />
      </div>

      {error ? <ErrorState error={error} onRetry={() => { a.refetch(); b.refetch(); }} /> : loading || !a.kpis || !b.kpis ? <Skeleton className="h-64 rounded-xl" /> : (
        <>
          <table className="mb-3 w-full text-[12.5px] tabular">
            <thead>
              <tr className="text-ink-muted">
                <th className="py-1 text-left font-medium"><span className="sr-only">Indicador</span></th>
                <th className="py-1 text-right font-medium">{name(dayA)}</th>
                <th className="py-1 text-right font-medium">{name(dayB)}</th>
                <th className="py-1 text-right font-medium">Variação</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-line border-t border-line">
              {[
                { label: 'Nº de vendas', a: a.kpis.sales_count, b: b.kpis.sales_count, format: formatInt },
                { label: 'Receita bruta', a: a.kpis.revenue, b: b.kpis.revenue, format: formatBRL },
                { label: 'Ticket médio', a: a.kpis.avg_ticket, b: b.kpis.avg_ticket, format: formatBRL },
              ].map((r) => (
                <tr key={r.label}>
                  <th scope="row" className="py-1.5 text-left font-medium text-ink-muted">{r.label}</th>
                  <td className="py-1.5 text-right text-ink">{r.format(r.a)}</td>
                  <td className="py-1.5 text-right text-ink">{r.format(r.b)}</td>
                  <td className="py-1.5 text-right"><Variation a={Number(r.a)} b={Number(r.b)} /></td>
                </tr>
              ))}
            </tbody>
          </table>

          {rows.length ? (
            <div style={{ height: Math.max(200, rows.length * 52 + 32) }} role="img"
              aria-label={`Vendas por produto, ${legend(dayA)} e ${legend(dayB)}: ${rows.map((p) => `${p.name}, ${valueText(p.a, p.unit)} e ${valueText(p.b, p.unit)}`).join('; ')}`}>
              <ResponsiveContainer>
                <BarChart data={rows} layout="vertical" barGap={2} margin={{ left: 0, right: 84 }}>
                  <CartesianGrid horizontal={false} stroke="#ECEDF0" />
                  <XAxis type="number" hide />
                  <YAxis type="category" dataKey="name" tick={{ fontSize: 12, fill: '#5B6170' }} width={130} axisLine={false} tickLine={false} interval={0} />
                  <Tooltip cursor={{ fill: 'rgba(145,33,159,0.06)' }} content={({ active, payload }) => {
                    const p = payload?.[0]?.payload as ComparedProduct | undefined;
                    if (!active || !p) return null;
                    return (
                      <div className="rounded-xl border border-line bg-white px-3 py-2 text-[12.5px] text-ink-muted shadow-pop">
                        <div className="mb-1 font-semibold text-ink">{p.name}</div>
                        <div>{legend(dayA)}: <b className="text-ink">{valueText(p.a, p.unit)}</b></div>
                        <div>{legend(dayB)}: <b className="text-ink">{valueText(p.b, p.unit)}</b></div>
                        <div>Variação: <Variation a={p.a} b={p.b} /></div>
                      </div>
                    );
                  }} />
                  <Legend iconType="circle" iconSize={8} wrapperStyle={{ fontSize: 12.5 }} />
                  {([['a', dayA, C_A], ['b', dayB, C_B]] as const).map(([key, day, color]) => (
                    <Bar key={key} dataKey={key} name={legend(day)} isAnimationActive={false} fill={color} radius={[0, 4, 4, 0]} maxBarSize={18}>
                      <LabelList position="right" valueAccessor={(e: { payload?: ComparedProduct }) => (e.payload ? valueText(e.payload[key], e.payload.unit) : '')} style={{ fontSize: 11.5, fill: '#5B6170' }} />
                    </Bar>
                  ))}
                </BarChart>
              </ResponsiveContainer>
            </div>
          ) : <EmptyState title="Sem vendas nesses dias" />}
        </>
      )}
    </>
  );
}
