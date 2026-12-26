import { useState } from 'react';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { format, parseISO } from 'date-fns';
import { ptBR } from 'date-fns/locale';
import { Bar, BarChart, CartesianGrid, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { unwrap } from '@/lib/api';
import { supabase } from '@/lib/supabase';
import { PAYMENT_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, formatInt, formatPct } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Select } from '@/components/ui/form';
import { EmptyState, ErrorState, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { Metrics, PeriodFilter } from '@/features/commercial/parts';
import { useCommercialPeriod } from '@/features/commercial/usePeriod';
import { KIND_LABEL, STATUS_LABEL, STATUS_TONE, TYPE_LABEL, type CommissionRow } from '@/features/commissions/data';
import type { PaymentMethod } from '@/types/db';

interface Summary {
  generated: number; gross_profit: number; received: number; received_total: number; pending: number; approved: number;
  sales_count: number; sales_value: number; customers_new: number; customers_reactivated: number; customers_recurring: number;
  monthly: { month: string; generated: number; received: number }[];
}
type Row = Omit<CommissionRow, 'representative_name' | 'sale_id' | 'payment_method' | 'paid_amount'>;
interface Payment { id: string; amount: number; payment_date: string; payment_method: PaymentMethod; reference: string | null }

/** Minhas comissões: só leitura, sempre do representante logado. */
export function RepCommissions({ storeId }: { storeId: string }) {
  const period = useCommercialPeriod();
  const [status, setStatus] = useState('');
  const rpc = <T,>(fn: string, args: Record<string, unknown>) => ({
    queryKey: ['rep-commissions', fn, storeId, args], placeholderData: keepPreviousData,
    queryFn: () => unwrap<T>(supabase.rpc(fn, { p_store: storeId, ...args })),
  });
  const summary = useQuery(rpc<Summary>('rep_get_commission_summary', { p_from: period.from, p_to: period.to }));
  const list = useQuery(rpc<Row[]>('rep_list_commissions', { p_from: period.from, p_to: period.to, p_status: status || null }));
  const payments = useQuery(rpc<Payment[]>('rep_list_commission_payments', {}));
  const rows = list.data ?? [];
  const pg = usePagination(rows);
  const d = summary.data;
  const month = (m: string) => format(parseISO(`${m}-01`), 'MMM/yy', { locale: ptBR });
  const error = summary.error ?? list.error ?? payments.error;

  if (error) return <Card><ErrorState error={error} onRetry={() => { summary.refetch(); list.refetch(); payments.refetch(); }} /></Card>;
  if (!d) return <Spinner />;

  return (
    <div className="space-y-4">
      <h2 className="text-sm font-semibold">Saldo de hoje</h2>
      <Metrics items={[
        ['A aprovar', formatBRL(d.pending)], ['Aprovado', formatBRL(d.approved)],
        ['Saldo a receber', formatBRL(Math.round((d.pending + d.approved) * 100) / 100), d.approved < 0 ? 'há um débito a compensar' : undefined],
        ['Já recebido', formatBRL(d.received_total), 'desde o início'],
      ]} />
      <PeriodFilter period={period} />
      <Metrics items={[
        ['Comissões geradas', formatBRL(d.generated)], ['Comissões recebidas', formatBRL(d.received)],
        ['Lucro bruto gerado', formatBRL(d.gross_profit), 'base das comissões'], ['Vendas realizadas', formatBRL(d.sales_value), `${formatInt(d.sales_count)} venda(s)`],
      ]} />
      <Metrics items={[
        ['Clientes conquistados', formatInt(d.customers_new), 'primeira compra'], ['Clientes reativados', formatInt(d.customers_reactivated)], ['Clientes recorrentes', formatInt(d.customers_recurring)],
      ]} />
      {d.monthly.some((m) => m.generated || m.received) && (
        <Card>
          <CardHeader title="Histórico mensal" description="Últimos 12 meses." />
          <CardBody>
            <div className="h-56">
              <ResponsiveContainer width="100%" height="100%">
                <BarChart data={d.monthly} margin={{ left: 0, right: 4 }}>
                  <CartesianGrid vertical={false} stroke="#ECEDF0" />
                  <XAxis dataKey="month" tickFormatter={month} tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} minTickGap={8} />
                  <YAxis tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} width={56} />
                  <Tooltip formatter={(v) => formatBRL(Number(v))} labelFormatter={(m) => month(String(m))} />
                  <Legend />
                  <Bar dataKey="generated" name="Geradas" fill="#91219F" radius={[4, 4, 0, 0]} />
                  <Bar dataKey="received" name="Recebidas" fill="#6A9E38" radius={[4, 4, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            </div>
          </CardBody>
        </Card>
      )}
      <Card>
        <CardHeader title="Comissões do período" action={
          <Select aria-label="Situação" value={status} onChange={(e) => { setStatus(e.target.value); pg.setPage(1); }}>
            <option value="">Todas</option>{Object.entries(STATUS_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </Select>} />
        {!list.data ? <Spinner /> : !rows.length ? <EmptyState title="Nenhuma comissão" description="Elas aparecem quando um cliente da sua carteira paga." /> : (
          <>
            <Table>
              <THead><tr><TH>Cliente e venda</TH><TH className="hidden md:table-cell">Tipo</TH><TH className="hidden text-right lg:table-cell">Recebido</TH><TH className="hidden text-right lg:table-cell">Lucro bruto</TH><TH className="hidden text-right md:table-cell">%</TH><TH className="text-right">Comissão</TH><TH className="hidden sm:table-cell">Situação</TH></tr></THead>
              <TBody>
                {pg.slice.map((r) => {
                  const off = r.status === 'CANCELLED' || r.status === 'REVERSED';
                  const badge = <Badge tone={STATUS_TONE[r.status]}>{STATUS_LABEL[r.status]}</Badge>;
                  return (
                    <TR key={r.id}>
                      <TD><div className="font-medium">{r.customer_name}</div><div className="text-[12px] text-ink-muted">Venda #{r.sale_number} · {formatDate(r.created_at)}{r.kind !== 'receipt' ? ` · ${KIND_LABEL[r.kind]}` : ''}<span className="md:hidden"> · {TYPE_LABEL[r.type]} {formatPct(r.rate)}</span></div><div className="text-[12px] text-ink-muted lg:hidden">Recebido {formatBRL(r.received_amount)} · lucro {formatBRL(r.gross_profit_amount)}</div></TD>
                      <TD className="hidden md:table-cell">{TYPE_LABEL[r.type]}</TD>
                      <TD className="hidden text-right tabular lg:table-cell">{formatBRL(r.received_amount)}</TD>
                      <TD className="hidden text-right tabular lg:table-cell">{formatBRL(r.gross_profit_amount)}</TD>
                      <TD className="hidden text-right tabular md:table-cell">{formatPct(r.rate)}</TD>
                      <TD className={`text-right font-semibold tabular ${off ? 'text-ink-soft line-through' : r.amount < 0 ? 'text-red-600' : ''}`}>{formatBRL(r.amount)}<div className="mt-1 sm:hidden">{badge}</div></TD>
                      <TD className="hidden sm:table-cell">{badge}</TD>
                    </TR>
                  );
                })}
              </TBody>
            </Table>
            <Pagination page={pg.page} pages={pg.pages} total={rows.length} onPage={pg.setPage} label="lançamentos" />
          </>
        )}
      </Card>
      <Card>
        <CardHeader title="Pagamentos recebidos" />
        <CardBody>
          {!payments.data?.length ? <p className="text-sm text-ink-muted">Nenhum pagamento ainda.</p> : (
            <ul className="divide-y divide-line text-sm">
              {payments.data.map((p) => (
                <li key={p.id} className="flex justify-between gap-3 py-2"><span>{formatDate(p.payment_date + 'T12:00:00')} · {PAYMENT_LABEL[p.payment_method]}{p.reference ? ` · ${p.reference}` : ''}</span><b className="tabular">{formatBRL(p.amount)}</b></li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>
    </div>
  );
}
