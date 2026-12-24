import { useState } from 'react';
import { toast } from 'sonner';
import { CheckCircle2, Download } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useRepresentatives, useRpc } from '@/lib/api';
import { downloadCSV } from '@/lib/csv';
import { errorMessage } from '@/lib/errors';
import { PAYMENT_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, formatPct } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Input, Select } from '@/components/ui/form';
import { EmptyState, ErrorState, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { CommissionDialog } from './CommissionDialog';
import { KIND_LABEL, STATUS_LABEL, STATUS_TONE, TYPE_LABEL, useCommissions, type CommissionRow } from './data';

export function EntriesTab() {
  const { storeId } = useStore();
  const [f, setF] = useState({ representative: '', customer: '', from: '', to: '', type: '', status: '', sale: '', payment_method: '' });
  const [selected, setSelected] = useState<string[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const { data: reps = [] } = useRepresentatives(storeId);
  const { data: rows, error, refetch } = useCommissions(storeId, f);
  const approve = useRpc<Record<string, unknown>, number>('admin_approve_commissions');
  const pg = usePagination(rows ?? []);
  const set = (k: keyof typeof f) => (e: { target: { value: string } }) => { setF((v) => ({ ...v, [k]: e.target.value })); setSelected([]); pg.setPage(1); };
  const pendingIds = (rows ?? []).filter((r) => r.status === 'PENDING').map((r) => r.id);
  const chosen = selected.filter((id) => pendingIds.includes(id));

  async function approveSelected() {
    try {
      const n = await approve.mutateAsync({ p_store: storeId, p_ids: chosen });
      toast.success(`${n} lançamento(s) aprovado(s)`);
      setSelected([]);
    } catch (e) { toast.error(errorMessage(e)); }
  }

  const exportCsv = () => downloadCSV<CommissionRow>('comissoes', rows ?? [], [
    { header: 'Data', value: (r) => formatDate(r.created_at) }, { header: 'Representante', value: (r) => r.representative_name },
    { header: 'Cliente', value: (r) => r.customer_name }, { header: 'Venda', value: (r) => r.sale_number },
    { header: 'Tipo', value: (r) => TYPE_LABEL[r.type] }, { header: 'Lançamento', value: (r) => KIND_LABEL[r.kind] },
    { header: 'Forma de pagamento', value: (r) => (r.payment_method ? PAYMENT_LABEL[r.payment_method] : '') },
    { header: 'Recebido', value: (r) => r.received_amount }, { header: 'Lucro bruto', value: (r) => r.gross_profit_amount },
    { header: 'Percentual', value: (r) => r.rate }, { header: 'Comissão', value: (r) => r.amount },
    { header: 'Paga', value: (r) => r.paid_amount }, { header: 'Situação', value: (r) => STATUS_LABEL[r.status] },
  ]);

  const select = (label: string, k: keyof typeof f, all: string, options: [string, string][]) => (
    <Select aria-label={label} value={f[k]} onChange={set(k)}><option value="">{all}</option>{options.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select>
  );

  return (
    <div className="space-y-3">
      <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
        {select('Representante', 'representative', 'Todos os representantes', reps.map((r) => [r.id, r.name]))}
        {select('Situação', 'status', 'Todas as situações', Object.entries(STATUS_LABEL))}
        {select('Tipo', 'type', 'Todos os tipos', Object.entries(TYPE_LABEL))}
        {select('Forma de pagamento', 'payment_method', 'Todas as formas', Object.entries(PAYMENT_LABEL))}
        <Input aria-label="Cliente" placeholder="Cliente" value={f.customer} onChange={set('customer')} />
        <Input aria-label="Número da venda" placeholder="Nº da venda" inputMode="numeric" value={f.sale} onChange={set('sale')} />
        <Input type="date" aria-label="De" value={f.from} onChange={set('from')} />
        <Input type="date" aria-label="Até" value={f.to} onChange={set('to')} />
      </div>
      <div className="flex flex-wrap gap-2">
        <Button onClick={approveSelected} loading={approve.isPending} disabled={!chosen.length}><CheckCircle2 className="h-4 w-4" />Aprovar selecionadas{chosen.length ? ` (${chosen.length})` : ''}</Button>
        {pendingIds.length > 0 && <Button variant="ghost" onClick={() => setSelected(chosen.length === pendingIds.length ? [] : pendingIds)}>{chosen.length === pendingIds.length ? 'Limpar seleção' : `Selecionar as ${pendingIds.length} pendentes`}</Button>}
        <Button variant="secondary" onClick={exportCsv} disabled={!rows?.length}><Download className="h-4 w-4" />Exportar CSV</Button>
      </div>
      <Card>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : !rows ? <Spinner /> : !rows.length ? <EmptyState title="Nenhuma comissão" description="Elas aparecem quando uma venda de cliente com representante recebe pagamento." /> : (
          <>
            <Table>
              <THead><tr><TH><span className="sr-only">Selecionar</span></TH><TH>Representante e cliente</TH><TH className="hidden md:table-cell">Venda</TH><TH className="hidden lg:table-cell">Tipo</TH><TH className="hidden text-right xl:table-cell">Recebido</TH><TH className="hidden text-right xl:table-cell">Lucro bruto</TH><TH className="hidden text-right lg:table-cell">%</TH><TH className="text-right">Comissão</TH><TH className="hidden sm:table-cell">Situação</TH></tr></THead>
              <TBody>
                {pg.slice.map((r) => (
                  <TR key={r.id} className="cursor-pointer" onClick={() => setOpen(r.id)}>
                    <TD onClick={(e) => e.stopPropagation()}>{r.status === 'PENDING' && <input type="checkbox" className="h-4 w-4 accent-acai-700" aria-label={`Selecionar venda ${r.sale_number}`} checked={selected.includes(r.id)} onChange={(e) => setSelected((s) => (e.target.checked ? [...s, r.id] : s.filter((x) => x !== r.id)))} />}</TD>
                    <TD><button type="button" className="text-left font-medium hover:text-acai-700" onClick={(e) => { e.stopPropagation(); setOpen(r.id); }}>{r.representative_name}</button><div className="text-[12px] text-ink-muted">{r.customer_name} · {formatDate(r.created_at)}{r.kind !== 'receipt' ? ` · ${KIND_LABEL[r.kind]}` : ''}</div></TD>
                    <TD className="hidden md:table-cell">#{r.sale_number}</TD>
                    <TD className="hidden lg:table-cell">{TYPE_LABEL[r.type]}</TD>
                    <TD className="hidden text-right tabular xl:table-cell">{formatBRL(r.received_amount)}</TD>
                    <TD className="hidden text-right tabular xl:table-cell">{formatBRL(r.gross_profit_amount)}</TD>
                    <TD className="hidden text-right tabular lg:table-cell">{formatPct(r.rate)}</TD>
                    <TD className={`text-right font-semibold tabular ${r.status === 'CANCELLED' || r.status === 'REVERSED' ? 'text-ink-soft line-through' : r.amount < 0 ? 'text-red-600' : ''}`}>{formatBRL(r.amount)}<div className="mt-1 sm:hidden"><Badge tone={STATUS_TONE[r.status]}>{STATUS_LABEL[r.status]}</Badge></div></TD>
                    <TD className="hidden sm:table-cell"><Badge tone={STATUS_TONE[r.status]}>{STATUS_LABEL[r.status]}</Badge></TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={pg.page} pages={pg.pages} total={rows.length} onPage={pg.setPage} label="lançamentos" />
          </>
        )}
      </Card>
      {open && <CommissionDialog id={open} onClose={() => setOpen(null)} />}
    </div>
  );
}
