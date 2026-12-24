import { format, parseISO } from 'date-fns';
import { ptBR } from 'date-fns/locale';
import { Bar, BarChart, CartesianGrid, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { formatBRL, formatDate, formatInt } from '@/lib/format';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Input } from '@/components/ui/form';
import { Segmented } from '@/components/ui/misc';
import type { CommercialMetrics, CommercialPoint } from '@/types/db';
import type { useCommercialPeriod } from './usePeriod';

export function PeriodFilter({ period: p }: { period: ReturnType<typeof useCommercialPeriod> }) {
  return (
    <div className="flex flex-wrap items-center gap-2">
      <Segmented ariaLabel="Período" value={p.preset} onChange={p.setPreset}
        options={[{ value: '30', label: '30 dias' }, { value: '90', label: '90 dias' }, { value: '365', label: '12 meses' }, { value: 'custom', label: 'Personalizado' }]} />
      {p.preset === 'custom' && (
        <>
          <Input type="date" aria-label="De" className="w-auto" value={p.custom.from} max={p.custom.to} onChange={(e) => e.target.value && p.setCustom({ ...p.custom, from: e.target.value })} />
          <Input type="date" aria-label="Até" className="w-auto" value={p.custom.to} min={p.custom.from} onChange={(e) => e.target.value && p.setCustom({ ...p.custom, to: e.target.value })} />
        </>
      )}
    </div>
  );
}

export function Metrics({ items }: { items: [label: string, value: string, hint?: string][] }) {
  return (
    <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
      {items.map(([label, value, hint]) => (
        <Card key={label} className="p-4">
          <p className="text-[12.5px] font-medium text-ink-muted">{label}</p>
          <p className="mt-1 text-[21px] font-bold tracking-tight text-ink tabular">{value}</p>
          {hint && <p className="mt-0.5 text-[12px] text-ink-muted">{hint}</p>}
        </Card>
      ))}
    </div>
  );
}

// mesma paleta validada do painel da loja
const PURPLE = '#91219F';
const GREEN = '#6A9E38';

function Chart({ title, data, unit, series, money }: {
  title: string; data: CommercialPoint[]; unit: CommercialMetrics['unit']; money?: boolean;
  series: { key: keyof CommercialPoint; name: string; color: string }[];
}) {
  const label = (iso: string) => format(parseISO(iso), unit === 'day' ? 'dd/MM' : 'MMM/yy', { locale: ptBR });
  const value = money ? formatBRL : formatInt;
  const empty = data.every((d) => series.every((s) => !d[s.key]));
  return (
    <Card>
      <CardHeader title={title} />
      <CardBody>
        {empty ? <p className="py-10 text-center text-sm text-ink-muted">Sem movimento no período.</p> : (
          <div className="h-60">
            <ResponsiveContainer width="100%" height="100%">
              <BarChart data={data} margin={{ left: -8, right: 4 }}>
                <CartesianGrid vertical={false} stroke="#ECEDF0" />
                <XAxis dataKey="bucket" tickFormatter={label} tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} minTickGap={16} />
                <YAxis allowDecimals={false} tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} width={money ? 64 : 36}
                  tickFormatter={(v: number) => (money && v >= 1000 ? `${(v / 1000).toLocaleString('pt-BR')} mil` : v.toLocaleString('pt-BR'))} />
                <Tooltip formatter={(v) => value(Number(v))} labelFormatter={(l) => (unit === 'day' ? formatDate(String(l)) : label(String(l)))} />
                <Legend />
                {series.map((s) => <Bar key={s.key} dataKey={s.key} name={s.name} fill={s.color} radius={[4, 4, 0, 0]} />)}
              </BarChart>
            </ResponsiveContainer>
          </div>
        )}
      </CardBody>
    </Card>
  );
}

export function CommercialCharts({ data }: { data: CommercialMetrics }) {
  const common = { data: data.series, unit: data.unit };
  return (
    <div className="grid gap-4 lg:grid-cols-2">
      <Chart {...common} title="Leads e conversões" series={[{ key: 'leads', name: 'Leads recebidos', color: PURPLE }, { key: 'converted', name: 'Convertidos em cliente', color: GREEN }]} />
      <Chart {...common} title="Pedidos enviados" series={[{ key: 'orders', name: 'Pedidos', color: PURPLE }]} />
      <div className="lg:col-span-2">
        <Chart {...common} money title="Pedidos solicitados × vendas efetivadas" series={[{ key: 'orders_value', name: 'Pedidos solicitados', color: PURPLE }, { key: 'sales_value', name: 'Vendas efetivadas', color: GREEN }]} />
      </div>
    </div>
  );
}
