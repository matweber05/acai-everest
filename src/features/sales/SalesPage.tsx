import { useState } from 'react';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { Download, Plus, ReceiptText } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useCustomers, useSales, useSalesForTotals, type SaleFilters } from '@/lib/api';
import { salesTotals } from '@/lib/salesTotals';
import { supabase } from '@/lib/supabase';
import { errorMessage } from '@/lib/errors';
import { CHANNEL_LABEL, PAYMENT_LABEL, SALE_STATUS_LABEL, channelLabel, isAppChannel } from '@/lib/labels';
import { formatBRL, formatDateTime, formatInt } from '@/lib/format';
import { formatPayoutShort, payoutDate } from '@/lib/payout';
import { downloadCSV } from '@/lib/csv';
import { Card } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Input, Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import type { Sale, SaleStatus } from '@/types/db';

export default function SalesPage() {
  const { storeId, store } = useStore();
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const { data: customers = [] } = useCustomers(storeId);
  const [f, setF] = useState<SaleFilters>({ customerId: params.get('cliente') || undefined, channel: params.get('canal') || undefined, from: params.get('de') || undefined, to: params.get('ate') || undefined, status: (params.get('situacao') as SaleStatus) || undefined });
  const [page, setPage] = useState(1);
  const { data, isLoading, error, refetch } = useSales(storeId, f, page);
  const [exporting, setExporting] = useState(false);

  async function exportCsv() {
    setExporting(true);
    try {
      let q = supabase.from('sales').select('*, profiles:created_by(full_name), customers(code, name)').eq('store_id', storeId);
      if (f.status) q = q.eq('status', f.status);
      if (f.channel) q = q.eq('channel', f.channel);
      if (f.customerId) q = q.eq('customer_id', f.customerId);
      if (f.from) q = q.gte('sold_at', `${f.from}T00:00:00-03:00`);
      if (f.to) q = q.lt('sold_at', new Date(new Date(`${f.to}T00:00:00-03:00`).getTime() + 86_400_000).toISOString());
      const { data: rows, error } = await q.order('sold_at', { ascending: false }).limit(10000);
      if (error) throw error;
      downloadCSV('vendas', (rows ?? []) as Sale[], [
        { header: 'Número', value: (r) => r.number }, { header: 'Data/hora', value: (r) => formatDateTime(r.sold_at) },
        { header: 'Canal', value: (r) => channelLabel(r.channel) }, { header: 'Cód. cliente', value: (r) => r.customers?.code }, { header: 'Cliente', value: (r) => r.customers?.name }, { header: 'Repasse previsto', value: (r) => { const d = payoutDate(r.channel, r.sold_at, store.payout_rules); return d ? d.toISOString().slice(0, 10) : ''; } }, { header: 'Situação', value: (r) => SALE_STATUS_LABEL[r.status] }, { header: 'Subtotal', value: (r) => r.subtotal },
        { header: 'Desconto', value: (r) => r.discount }, { header: 'Total', value: (r) => r.total },
        { header: 'Custo (CMV)', value: (r) => r.cost_total }, { header: 'Pagamento', value: (r) => (r.payment_method ? PAYMENT_LABEL[r.payment_method] : '') },
        { header: 'Responsável', value: (r) => r.profiles?.full_name }, { header: 'Observações', value: (r) => r.notes },
      ]);
    } catch (e) { toast.error(errorMessage(e)); } finally { setExporting(false); }
  }

  return (
    <>
      <PageHeader title="Vendas" description="Vendas confirmadas baixam o estoque automaticamente."
        actions={<>
          <Button variant="secondary" onClick={exportCsv} loading={exporting}><Download className="h-4 w-4" />CSV</Button>
          <Button variant="accent" onClick={() => navigate('/vendas/nova')}><Plus className="h-4 w-4" />Lançar venda</Button>
        </>} />
      <Card>
        <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
          <Input type="date" aria-label="De" value={f.from ?? ''} onChange={(e) => { setF({ ...f, from: e.target.value || undefined }); setPage(1); }} className="sm:w-44" />
          <Input type="date" aria-label="Até" value={f.to ?? ''} onChange={(e) => { setF({ ...f, to: e.target.value || undefined }); setPage(1); }} className="sm:w-44" />
          <Select value={f.status ?? ''} onChange={(e) => { setF({ ...f, status: e.target.value as SaleStatus | '' }); setPage(1); }} className="sm:w-48" aria-label="Situação">
            <option value="">Todas</option><option value="confirmed">Confirmadas</option><option value="cancelled">Canceladas</option>
          </Select>
          <Select value={f.channel ?? ''} onChange={(e) => { setF({ ...f, channel: e.target.value || undefined }); setPage(1); }} className="sm:w-48" aria-label="Canal">
            <option value="">Todos os canais</option>
            {Object.entries(CHANNEL_LABEL).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
          </Select>
          <Select value={f.customerId ?? ''} onChange={(e) => { setF({ ...f, customerId: e.target.value || undefined }); setPage(1); }} className="sm:w-56" aria-label="Cliente">
            <option value="">Todos os clientes</option>
            {customers.map((c) => <option key={c.id} value={c.id}>{c.code} · {c.trade_name || c.name}</option>)}
          </Select>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : !data?.rows.length ? (
          <EmptyState icon={<ReceiptText className="h-7 w-7" />} title="Nenhuma venda encontrada" description="Use “Lançar venda” para registrar." />
        ) : (
          <>
            <Totals storeId={storeId} f={f} rules={store.payout_rules} />
            <Table>
              <THead><tr><TH>Nº</TH><TH>Data/hora</TH><TH className="hidden sm:table-cell">Canal</TH><TH className="hidden md:table-cell">Cliente</TH><TH className="hidden sm:table-cell">Pagamento</TH><TH className="hidden lg:table-cell">Repasse</TH><TH className="hidden md:table-cell">Responsável</TH><TH>Situação</TH><TH className="text-right">Total</TH></tr></THead>
              <TBody>
                {data.rows.map((s) => (
                  <TR key={s.id} className="cursor-pointer" onClick={() => navigate(`/vendas/${s.id}`)}>
                    <TD><Link to={`/vendas/${s.id}`} className="font-semibold hover:text-acai-700" onClick={(e) => e.stopPropagation()}>#{s.number}</Link></TD>
                    <TD className="whitespace-nowrap">{formatDateTime(s.sold_at)}</TD>
                    <TD className="hidden sm:table-cell"><Badge tone={isAppChannel(s.channel) ? 'info' : 'neutral'}>{channelLabel(s.channel)}</Badge></TD>
                    <TD className="hidden md:table-cell">{s.customers ? <Link to={`/clientes/${s.customer_id}`} className="hover:text-acai-700" onClick={(e) => e.stopPropagation()}><span className="mr-1.5 font-mono text-[12px] font-bold text-acai-800">{s.customers.code}</span>{s.customers.name}</Link> : <span className="text-ink-muted">—</span>}</TD>
                    <TD className="hidden text-ink-muted sm:table-cell">{s.payment_method ? PAYMENT_LABEL[s.payment_method] : '—'}</TD>
                    <TD className="hidden whitespace-nowrap text-ink-muted lg:table-cell">{s.status === 'confirmed' && payoutDate(s.channel, s.sold_at, store.payout_rules) ? formatPayoutShort(payoutDate(s.channel, s.sold_at, store.payout_rules)!) : '—'}</TD>
                    <TD className="hidden text-ink-muted md:table-cell">{s.profiles?.full_name ?? '—'}</TD>
                    <TD><Badge tone={s.status === 'confirmed' ? 'success' : 'neutral'}>{SALE_STATUS_LABEL[s.status]}</Badge></TD>
                    <TD className={`text-right font-semibold tabular ${s.status === 'cancelled' ? 'text-ink-soft line-through' : ''}`}>{formatBRL(s.total)}</TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={data.pages} total={data.total} onPage={setPage} label="vendas" />
          </>
        )}
      </Card>
    </>
  );
}

function Totals({ storeId, f, rules }: { storeId: string; f: SaleFilters; rules: Record<string, unknown> }) {
  const { data, error } = useSalesForTotals(storeId, f);
  if (error) return <p role="alert" className="border-b border-line px-4 py-3 text-[13px] text-red-600">Não foi possível calcular o total: {errorMessage(error)}</p>;
  const t = data ? salesTotals(data, f.status ?? '', rules) : null;
  return (
    <div aria-label="Total das vendas filtradas" className="flex flex-wrap items-end gap-x-8 gap-y-2 border-b border-line bg-acai-50 px-4 py-3">
      <div>
        <p className="text-[12.5px] font-medium text-ink-muted">{f.status === 'cancelled' ? 'Total cancelado' : 'Total das vendas'}</p>
        <p className="text-[22px] font-bold tracking-tight text-ink tabular">{t ? formatBRL(t.total) : '…'}</p>
        {t && <p className="text-[12px] text-ink-muted">{formatInt(t.count)} venda(s){t.returned > 0 ? ` · já sem ${formatBRL(t.returned)} devolvidos` : ''}</p>}
      </div>
      {t?.payouts.map((p) => (
        <div key={p.date}>
          <p className="text-[12.5px] font-medium text-ink-muted">Repasse {formatPayoutShort(new Date(`${p.date}T12:00:00Z`))}</p>
          <p className="text-[17px] font-bold text-ink tabular">{formatBRL(p.total)}</p>
        </div>
      ))}
    </div>
  );
}
