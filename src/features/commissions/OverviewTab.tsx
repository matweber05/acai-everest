import { useState } from 'react';
import { Link } from 'react-router-dom';
import { toast } from 'sonner';
import { format, parseISO } from 'date-fns';
import { ptBR } from 'date-fns/locale';
import { Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { useStore } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatInt, formatPct, parseDecimal } from '@/lib/format';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import { Metrics, PeriodFilter } from '@/features/commercial/parts';
import { useCommercialPeriod } from '@/features/commercial/usePeriod';
import { useCommissionDashboard, usePendingCosts, type PendingCost } from './data';

const ratio = (part: number, whole: number) => (whole > 0 ? formatPct(Math.round((part / whole) * 1000) / 10) : '—');

export function OverviewTab() {
  const { storeId } = useStore();
  const period = useCommercialPeriod();
  const { data: d, error, refetch } = useCommissionDashboard(storeId, period.from, period.to);
  const { data: pending = [] } = usePendingCosts(storeId);
  const [informing, setInforming] = useState<PendingCost | null>(null);

  return (
    <div className="space-y-4">
      <PeriodFilter period={period} />
      {pending.length > 0 && (
        <Card className="border-mango-300">
          <CardHeader title="Vendas sem custo: comissão não calculada" description="Informe o custo dos produtos para calcular. A venda não é alterada." />
          <CardBody>
            <ul className="divide-y divide-line text-sm">
              {pending.map((p) => (
                <li key={p.sale_id} className="flex flex-wrap items-center justify-between gap-2 py-2">
                  <span><Link className="font-semibold hover:text-acai-700" to={`/vendas/${p.sale_id}`}>Venda #{p.number}</Link> · {p.customer_name} · {p.representative_name} · recebido {formatBRL(p.pending_amount)}</span>
                  <Button size="sm" variant="secondary" onClick={() => setInforming(p)}>Informar custo</Button>
                </li>
              ))}
            </ul>
          </CardBody>
        </Card>
      )}
      {error ? <Card><ErrorState error={error} onRetry={() => refetch()} /></Card> : !d ? <Spinner /> : (
        <>
          <h2 className="text-sm font-semibold">Saldo de hoje</h2>
          <Metrics items={[
            ['A aprovar', formatBRL(d.pending)], ['Aprovado a pagar', formatBRL(d.approved), 'já com débitos descontados'],
            ['Saldo em aberto', formatBRL(Math.round((d.pending + d.approved) * 100) / 100)], ['Pago no período', formatBRL(d.paid)],
          ]} />
          <h2 className="text-sm font-semibold">No período</h2>
          <Metrics items={[
            ['Comissões geradas', formatBRL(d.generated), `${formatInt(d.sales_count)} venda(s)`],
            ['Lucro bruto recebido', formatBRL(d.gross_profit), 'base das comissões'],
            ['Comissão sobre o lucro', ratio(d.generated, d.gross_profit)],
            ['Estornado', formatBRL(d.reversed), d.cancelled > 0 ? `${formatBRL(d.cancelled)} cancelado` : undefined],
          ]} />
          {d.monthly.length > 0 && (
            <Card>
              <CardHeader title="Comissões por mês" />
              <CardBody>
                <div className="h-56">
                  <ResponsiveContainer width="100%" height="100%">
                    <BarChart data={d.monthly} margin={{ left: 0, right: 4 }}>
                      <CartesianGrid vertical={false} stroke="#ECEDF0" />
                      <XAxis dataKey="month" tickFormatter={(m: string) => format(parseISO(`${m}-01`), 'MMM/yy', { locale: ptBR })} tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} />
                      <YAxis tick={{ fontSize: 12, fill: '#5B6170' }} tickLine={false} axisLine={false} width={64} />
                      <Tooltip formatter={(v) => formatBRL(Number(v))} labelFormatter={(m) => format(parseISO(`${m}-01`), 'MMMM yyyy', { locale: ptBR })} />
                      <Bar dataKey="commission" name="Comissão" fill="#91219F" radius={[4, 4, 0, 0]} maxBarSize={56} />
                    </BarChart>
                  </ResponsiveContainer>
                </div>
              </CardBody>
            </Card>
          )}
          <Card>
            <CardHeader title="Por representante" />
            {!d.by_representative.length ? <p className="px-5 pb-5 text-sm text-ink-muted">Nenhum representante cadastrado.</p> : (
              <Table>
                <THead><tr><TH>Representante</TH><TH className="hidden text-right md:table-cell">Lucro bruto</TH><TH className="text-right">Gerada</TH><TH className="hidden text-right sm:table-cell">Paga</TH><TH className="hidden text-right lg:table-cell">A aprovar</TH><TH className="text-right">A pagar</TH></tr></THead>
                <TBody>
                  {d.by_representative.map((r) => (
                    <TR key={r.id}>
                      <TD className="font-medium">{r.name}</TD>
                      <TD className="hidden text-right tabular md:table-cell">{formatBRL(r.gross_profit)}</TD>
                      <TD className="text-right tabular">{formatBRL(r.generated)}</TD>
                      <TD className="hidden text-right tabular sm:table-cell">{formatBRL(r.paid)}</TD>
                      <TD className="hidden text-right tabular lg:table-cell">{formatBRL(r.pending)}</TD>
                      <TD className="text-right font-semibold tabular">{formatBRL(r.approved)}</TD>
                    </TR>
                  ))}
                </TBody>
              </Table>
            )}
          </Card>
          {d.by_customer.length > 0 && (
            <Card>
              <CardHeader title="Rentabilidade por cliente" description="Os 20 com maior lucro bruto recebido no período. Logística não está incluída." />
              <Table>
                <THead><tr><TH>Cliente</TH><TH className="hidden text-right sm:table-cell">Lucro bruto</TH><TH className="text-right">Comissão</TH><TH className="text-right">Após comissão</TH></tr></THead>
                <TBody>
                  {d.by_customer.map((c) => (
                    <TR key={c.id}>
                      <TD><Link to={`/clientes/${c.id}`} className="font-medium hover:text-acai-700">{c.name}</Link><div className="text-[12px] text-ink-muted">{c.representative}</div></TD>
                      <TD className="hidden text-right tabular sm:table-cell">{formatBRL(c.gross_profit)}</TD>
                      <TD className="text-right tabular">{formatBRL(c.commission)}</TD>
                      <TD className="text-right font-semibold tabular">{formatBRL(Math.round((c.gross_profit - c.commission) * 100) / 100)}</TD>
                    </TR>
                  ))}
                </TBody>
              </Table>
            </Card>
          )}
        </>
      )}
      {informing && <CostDialog sale={informing} onClose={() => setInforming(null)} />}
      {d && !d.sales_count && <p className="text-sm text-ink-muted">Sem comissões no período. Datas anteriores a {formatDate(period.from)} ficam de fora.</p>}
    </div>
  );
}

function CostDialog({ sale, onClose }: { sale: PendingCost; onClose: () => void }) {
  const { storeId } = useStore();
  const save = useRpc<Record<string, unknown>>('admin_reprocess_commission');
  const [cost, setCost] = useState('');
  const [reason, setReason] = useState('');
  const value = parseDecimal(cost);
  async function submit() {
    try {
      await save.mutateAsync({ p_store: storeId, p_sale: sale.sale_id, p_cost: value, p_reason: reason });
      toast.success('Comissão calculada');
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }
  return (
    <Dialog open onOpenChange={(v) => { if (!v && !save.isPending) onClose(); }} title={`Custo da venda #${sale.number}`} size="sm"
      description={`Venda de ${formatBRL(sale.total)}. Custo já apurado: ${formatBRL(sale.known_cost)}.`}
      footer={<><Button variant="secondary" onClick={onClose} disabled={save.isPending}>Voltar</Button><Button loading={save.isPending} disabled={!(value >= sale.known_cost) || reason.trim().length < 3} onClick={submit}>Calcular</Button></>}>
      <div className="space-y-3">
        <Field label="Custo total dos produtos (R$)" required>{(a) => <Input {...a} inputMode="decimal" autoFocus value={cost} onChange={(e) => setCost(e.target.value)} />}</Field>
        <Field label="Justificativa" required>{(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} />}</Field>
      </div>
    </Dialog>
  );
}
