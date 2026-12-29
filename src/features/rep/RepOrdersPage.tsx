import { useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { ClipboardList, Plus } from 'lucide-react';
import { useOrder, useOrders, useRepCustomers, useRepProducts, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate } from '@/lib/format';
import { ORDER_STATUS_LABEL } from '@/lib/labels';
import { newRequestId } from '@/lib/utils';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { ConfirmDialog } from '@/components/ui/confirm';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { OrderForm, orderDraft, orderTotals } from '@/features/orders/OrderForm';
import { OrderBadge, OrderView } from '@/features/orders/OrderView';
import type { OrderDetail, OrderStatus } from '@/types/db';

export function RepOrdersPage({ storeId }: { storeId: string }) {
  const { data = [], isLoading, error, refetch } = useOrders('rep', storeId);
  const [params, setParams] = useSearchParams();
  const [status, setStatus] = useState<'' | OrderStatus>('');
  const openId = params.get('pedido');
  const setOpenId = (id: string | null) => setParams(id ? { pedido: id } : {}, { replace: true });
  const [creating, setCreating] = useState(false);
  const preset = params.get('cliente') ?? '';
  const closeForm = () => { setCreating(false); if (preset) setParams({}, { replace: true }); };
  const rows = data.filter((o) => !status || o.status === status);
  const { slice, page, pages, setPage, total } = usePagination(rows);

  return (
    <>
      <PageHeader title="Meus Pedidos" actions={<Button onClick={() => setCreating(true)}><Plus className="h-4 w-4" />Solicitar pedido</Button>} />
      <Card>
        <div className="border-b border-line p-4">
          <Select className="sm:w-60" value={status} onChange={(e) => setStatus(e.target.value as typeof status)} aria-label="Situação">
            <option value="">Todas as situações</option>
            {(Object.keys(ORDER_STATUS_LABEL) as OrderStatus[]).map((s) => <option key={s} value={s}>{ORDER_STATUS_LABEL[s]} ({data.filter((o) => o.status === s).length})</option>)}
          </Select>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
          <EmptyState icon={<ClipboardList className="h-7 w-7" />} title={data.length ? 'Nenhum pedido nesta situação' : 'Você ainda não tem pedidos'} />
        ) : (
          <>
            <Table>
              <THead><tr><TH className="hidden sm:table-cell">Nº</TH><TH>Cliente</TH><TH className="hidden sm:table-cell">Criado em</TH><TH>Situação</TH><TH className="text-right">Total</TH></tr></THead>
              <TBody>
                {slice.map((o) => (
                  <TR key={o.id} className="cursor-pointer" onClick={() => setOpenId(o.id)}>
                    <TD className="hidden font-semibold sm:table-cell">#{o.number}</TD>
                    <TD>
                      <button type="button" className="text-left font-medium hover:text-acai-700" onClick={(e) => { e.stopPropagation(); setOpenId(o.id); }}>{o.customer_name}</button>
                      <div className="text-[12px] text-ink-muted sm:hidden">#{o.number}</div>
                    </TD>
                    <TD className="hidden whitespace-nowrap text-ink-muted sm:table-cell">{formatDate(o.created_at)}</TD>
                    <TD><OrderBadge status={o.status} /></TD>
                    <TD className="text-right font-semibold tabular">{formatBRL(o.total)}</TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="pedidos" />
          </>
        )}
      </Card>
      {(creating || preset) && <RepOrderFormDialog storeId={storeId} presetCustomer={preset} onClose={closeForm} />}
      {openId && <RepOrderDialog key={openId} storeId={storeId} id={openId} onClose={() => setOpenId(null)} />}
    </>
  );
}

function RepOrderDialog({ storeId, id, onClose }: { storeId: string; id: string; onClose: () => void }) {
  const { data: o, isLoading, error } = useOrder('rep', storeId, id);
  const [editing, setEditing] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const cancel = useRpc<Record<string, unknown>>('rep_cancel_order');

  if (o && editing) return <RepOrderFormDialog storeId={storeId} order={o} onClose={() => setEditing(false)} />;
  const editable = o && (o.status === 'DRAFT' || o.status === 'NEEDS_REVISION');
  const cancellable = o && (editable || o.status === 'PENDING_APPROVAL');
  return (
    <Dialog open onOpenChange={(v) => { if (!v) onClose(); }} title={o ? `Pedido #${o.number}` : 'Pedido'} size="lg"
      footer={<>
        {cancellable && <Button variant="ghost" onClick={() => setCancelling(true)}>Cancelar pedido</Button>}
        <Button variant="secondary" onClick={onClose}>Fechar</Button>
        {editable && <Button onClick={() => setEditing(true)}>Editar e enviar</Button>}
      </>}>
      {o ? <OrderView order={o} /> : isLoading ? <Spinner /> : <ErrorState error={error} />}
      <ConfirmDialog open={cancelling} onOpenChange={setCancelling} title="Cancelar este pedido?" message="Não pode ser desfeito." confirmLabel="Cancelar pedido" loading={cancel.isPending}
        onConfirm={() => cancel.mutateAsync({ p_store: storeId, p_order: id }).then(() => { toast.success('Pedido cancelado'); setCancelling(false); }).catch((e) => toast.error(errorMessage(e)))} />
    </Dialog>
  );
}

export function RepOrderFormDialog({ storeId, order, presetCustomer = '', onClose }: { storeId: string; order?: OrderDetail; presetCustomer?: string; onClose: () => void }) {
  const catalog = useRepProducts(storeId);
  const customers = useRepCustomers(storeId);
  const active = (customers.data ?? []).filter((c) => c.active);
  const [customerId, setCustomerId] = useState(order?.customer_id ?? presetCustomer);
  const [draft, setDraft] = useState(() => orderDraft(order));
  // a mesma chave em novas tentativas: se o envio anterior chegou a gravar, não duplica
  const [requestId] = useState(newRequestId);
  const save = useRpc<Record<string, unknown>, { number: number; status: OrderStatus }>('rep_save_order');
  const products = catalog.data?.products ?? [];
  const max = catalog.data?.max_discount_pct ?? 0;
  const { payload, valid, totals, discount } = orderTotals(draft, products, false);
  const customer = active.find((c) => c.id === customerId);
  const address = customer ? [customer.address, [customer.city, customer.state].filter(Boolean).join(' - ')].filter(Boolean).join(', ') : '';
  const ok = valid && !!customer && (discount || 0) <= Math.round(totals.subtotal * max) / 100;

  const send = (submit: boolean) => save.mutateAsync({
    p_store: storeId, p_order: order?.id ?? null, p_submit: submit, p_request_id: requestId,
    p_data: { ...payload, customer_id: customerId, delivery_address: payload.delivery_address || address },
  }).then((r) => { toast.success(r.status === 'PENDING_APPROVAL' ? `Pedido #${r.number} enviado para aprovação` : `Rascunho #${r.number} salvo`); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !save.isPending) onClose(); }} title={order ? `Editar pedido #${order.number}` : 'Solicitar pedido'} size="lg"
      description="O pedido só vira venda depois da aprovação."
      footer={<>
        <Button variant="ghost" onClick={onClose} disabled={save.isPending}>Voltar</Button>
        <Button variant="secondary" onClick={() => send(false)} disabled={!ok || save.isPending}>Salvar rascunho</Button>
        <Button onClick={() => send(true)} loading={save.isPending} disabled={!ok}>Enviar para aprovação</Button>
      </>}>
      {catalog.error || customers.error ? <ErrorState error={catalog.error ?? customers.error} /> : catalog.isLoading || customers.isLoading ? <Spinner /> : (
        <div className="space-y-3">
          <Field label="Cliente" required>
            {(p) => <Select {...p} value={customerId} onChange={(e) => setCustomerId(e.target.value)}><option value="">Escolha um cliente da sua carteira</option>{active.map((c) => <option key={c.id} value={c.id}>#{c.code} · {c.trade_name || c.name}</option>)}</Select>}
          </Field>
          {customer && !draft.delivery_address && address && <p className="text-[12.5px] text-ink-muted">Entrega no endereço do cadastro: {address}</p>}
          <OrderForm value={draft} onChange={setDraft} products={products} maxDiscountPct={max} />
        </div>
      )}
    </Dialog>
  );
}
