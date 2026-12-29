import { useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { ClipboardList, Plus } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useCustomer, useOrder, useOrderCheck, useOrders, useRpc, useStockPosition } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatQty, todayISO } from '@/lib/format';
import { ORDER_STATUS_LABEL, PAYMENT_LABEL } from '@/lib/labels';
import { nextPaymentDate } from '@/lib/receivables';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { ConfirmDialog } from '@/components/ui/confirm';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Switch, Textarea } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { AdminOrderDialog } from './AdminOrderDialog';
import { OrderForm, orderDraft, orderTotals, orderableProducts } from './OrderForm';
import { OrderBadge, OrderView } from './OrderView';
import type { OrderDetail, OrderStatus, PaymentMethod } from '@/types/db';

export default function OrdersPage() {
  const { storeId, isAdmin } = useStore();
  const { data = [], isLoading, error, refetch } = useOrders('staff', storeId);
  const [status, setStatus] = useState<'' | OrderStatus>(isAdmin ? 'PENDING_APPROVAL' : 'APPROVED');
  const [q, setQ] = useState('');
  const [params, setParams] = useSearchParams();
  const openId = params.get('pedido');
  const setOpenId = (id: string | null) => setParams(id ? { pedido: id } : {}, { replace: true });
  const [creating, setCreating] = useState(false);
  const t = q.trim().toLowerCase();
  const rows = data.filter((o) => (!status || o.status === status)
    && (!t || `${o.number} ${o.customer_name} ${o.customer_code} ${o.representative_name}`.toLowerCase().includes(t)));
  const { slice, page, pages, setPage, total } = usePagination(rows);
  const options = (Object.keys(ORDER_STATUS_LABEL) as OrderStatus[]).filter((s) => s !== 'DRAFT' && (isAdmin || !['PENDING_APPROVAL', 'NEEDS_REVISION', 'REJECTED'].includes(s)));

  return (
    <>
      <PageHeader title="Pedidos" description="Pedidos só viram venda, e baixam estoque, depois de aprovados e convertidos."
        actions={isAdmin && <Button onClick={() => setCreating(true)}><Plus className="h-4 w-4" />Novo pedido</Button>} />
      <Card>
        <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
          <SearchInput className="flex-1" placeholder="Buscar por número, cliente ou representante" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar pedido" />
          <Select className="sm:w-60" value={status} onChange={(e) => setStatus(e.target.value as typeof status)} aria-label="Situação">
            <option value="">Todas as situações</option>
            {options.map((s) => <option key={s} value={s}>{ORDER_STATUS_LABEL[s]} ({data.filter((o) => o.status === s).length})</option>)}
          </Select>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
          <EmptyState icon={<ClipboardList className="h-7 w-7" />} title="Nenhum pedido nesta situação" />
        ) : (
          <>
            <Table>
              <THead><tr><TH className="hidden sm:table-cell">Nº</TH><TH>Cliente</TH><TH className="hidden md:table-cell">Representante</TH><TH className="hidden sm:table-cell">Enviado em</TH><TH>Situação</TH><TH className="text-right">Total</TH></tr></THead>
              <TBody>
                {slice.map((o) => (
                  <TR key={o.id} className="cursor-pointer" onClick={() => setOpenId(o.id)}>
                    <TD className="hidden font-semibold sm:table-cell">#{o.number}</TD>
                    <TD>
                      <button type="button" className="text-left font-medium hover:text-acai-700" onClick={(e) => { e.stopPropagation(); setOpenId(o.id); }}>{o.customer_name}</button>
                      <div className="text-[12px] text-ink-muted sm:hidden">#{o.number}</div>
                    </TD>
                    <TD className="hidden md:table-cell">{o.representative_name ?? '—'}</TD>
                    <TD className="hidden whitespace-nowrap text-ink-muted sm:table-cell">{o.submitted_at ? formatDate(o.submitted_at) : '—'}</TD>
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
      {creating && <AdminOrderDialog storeId={storeId} onClose={() => setCreating(false)} onCreated={(id) => { setStatus('APPROVED'); setOpenId(id); }} />}
      {openId && <StaffOrderDialog key={openId} id={openId} onClose={() => setOpenId(null)} />}
    </>
  );
}

function StaffOrderDialog({ id, onClose }: { id: string; onClose: () => void }) {
  const { storeId, isAdmin } = useStore();
  const { data: o, isLoading, error } = useOrder('staff', storeId, id);
  const [editing, setEditing] = useState(false);
  const title = o ? `Pedido #${o.number}` : 'Pedido';

  if (!o) return <Dialog open onOpenChange={(v) => { if (!v) onClose(); }} title={title}>{isLoading ? <Spinner /> : <ErrorState error={error} />}</Dialog>;
  if (editing) return <EditDialog order={o} onClose={() => setEditing(false)} />;
  return (
    <Dialog open onOpenChange={(v) => { if (!v) onClose(); }} title={title} size="lg">
      <div className="space-y-4">
        <OrderView order={o} />
        {isAdmin && o.status === 'PENDING_APPROVAL' && <Review order={o} onEdit={() => setEditing(true)} />}
        {isAdmin && o.status === 'APPROVED' && o.representative_id && <Revise order={o} />}
        {o.status === 'APPROVED' && <Convert order={o} />}
        {(o.status === 'PROCESSING' || o.status === 'SHIPPED') && <Advance order={o} />}
        {o.converted_sale_id && <Link to={`/vendas/${o.converted_sale_id}`} className="inline-block font-medium text-acai-700 hover:underline">Ver venda #{o.sale_number}</Link>}
        {isAdmin && ['PENDING_APPROVAL', 'NEEDS_REVISION', 'APPROVED'].includes(o.status) && <Cancel order={o} />}
      </div>
    </Dialog>
  );
}

/** Executa uma ação do pedido e avisa o resultado. */
function useOrderAction(fn: string, success: string) {
  const rpc = useRpc<Record<string, unknown>>(fn);
  const { storeId } = useStore();
  const run = (order: string, args: Record<string, unknown> = {}) => rpc.mutateAsync({ p_store: storeId, p_order: order, ...args })
    .then(() => { toast.success(success); return true; })
    .catch((e) => { toast.error(errorMessage(e)); return false; });
  return { run, busy: rpc.isPending };
}

function Review({ order, onEdit }: { order: OrderDetail; onEdit: () => void }) {
  const { storeId } = useStore();
  const check = useOrderCheck(storeId, order.id, true);
  const [notes, setNotes] = useState('');
  const [keep, setKeep] = useState(false);
  const approve = useOrderAction('admin_review_order', 'Pedido aprovado');
  const revise = useOrderAction('admin_review_order', 'Ajustes solicitados');
  const reject = useOrderAction('admin_review_order', 'Pedido rejeitado');
  const c = check.data;
  const blocked = !c || c.problems.length > 0 || (c.shortages.length > 0 && !c.negative_allowed) || (c.price_changes.length > 0 && !keep);
  const busy = approve.busy || revise.busy || reject.busy;

  return (
    <section className="space-y-3 border-t border-line pt-4" aria-label="Análise">
      <h3 className="text-sm font-semibold">Análise</h3>
      {check.error ? <ErrorState error={check.error} /> : !c ? <Spinner /> : (
        <div className="space-y-2 text-sm">
          {c.problems.map((m) => <p key={m} className="rounded-xl bg-red-50 p-2 text-red-700">{m}</p>)}
          {c.shortages.map((s) => <p key={s.name} className="rounded-xl bg-red-50 p-2 text-red-700">Estoque de {s.name}: disponível {formatQty(s.available, s.unit)}, necessário {formatQty(s.required, s.unit)}.</p>)}
          {c.price_changes.map((p, i) => <p key={i} className="rounded-xl bg-mango-100 p-2">{p.name}: pedido a {formatBRL(p.order_price)}, cadastro em {p.current_price == null ? 'sem preço' : formatBRL(p.current_price)}.</p>)}
          {c.price_changes.length > 0 && <Switch checked={keep} onChange={setKeep} label="Aprovar com os preços do pedido" />}
          {!c.problems.length && !c.shortages.length && !c.price_changes.length && <p className="rounded-xl bg-leaf-50 p-2 text-leaf-700">Preços conferem e há estoque.</p>}
        </div>
      )}
      <Field label="Observação" hint="Obrigatória para pedir ajustes ou rejeitar. O representante vê.">
        {(p) => <Textarea {...p} rows={2} maxLength={1000} value={notes} onChange={(e) => setNotes(e.target.value)} />}
      </Field>
      <div className="flex flex-wrap gap-2">
        <Button onClick={() => approve.run(order.id, { p_action: 'approve', p_notes: notes, p_keep_prices: keep })} loading={approve.busy} disabled={blocked || busy}>Aprovar</Button>
        <Button variant="secondary" onClick={() => revise.run(order.id, { p_action: 'revise', p_notes: notes })} loading={revise.busy} disabled={notes.trim().length < 3 || busy}>Pedir ajustes</Button>
        <Button variant="danger" onClick={() => reject.run(order.id, { p_action: 'reject', p_notes: notes })} loading={reject.busy} disabled={notes.trim().length < 3 || busy}>Rejeitar</Button>
        <Button variant="ghost" onClick={onEdit} disabled={busy}>Editar pedido</Button>
      </div>
    </section>
  );
}

function Revise({ order }: { order: OrderDetail }) {
  const [open, setOpen] = useState(false);
  const act = useOrderAction('admin_review_order', 'Ajustes solicitados');
  return (
    <>
      <Button variant="ghost" size="sm" onClick={() => setOpen(true)}>Devolver para ajustes</Button>
      <ConfirmDialog open={open} onOpenChange={setOpen} title="Devolver para ajustes?" message="A aprovação é desfeita e o representante precisa reenviar." requireReason tone="primary" loading={act.busy}
        onConfirm={(reason) => act.run(order.id, { p_action: 'revise', p_notes: reason }).then((ok) => ok && setOpen(false))} />
    </>
  );
}

function Cancel({ order }: { order: OrderDetail }) {
  const [open, setOpen] = useState(false);
  const act = useOrderAction('admin_cancel_order', 'Pedido cancelado');
  return (
    <div className="border-t border-line pt-3">
      <Button variant="ghost" size="sm" onClick={() => setOpen(true)}>Cancelar pedido</Button>
      <ConfirmDialog open={open} onOpenChange={setOpen} title={`Cancelar o pedido #${order.number}?`} message="Não pode ser desfeito." requireReason confirmLabel="Cancelar pedido" loading={act.busy}
        onConfirm={(reason) => act.run(order.id, { p_reason: reason }).then((ok) => ok && setOpen(false))} />
    </div>
  );
}

function Convert({ order }: { order: OrderDetail }) {
  const { data: customer, isLoading } = useCustomer(order.customer_id);
  const [payment, setPayment] = useState<PaymentMethod | '' | null>(null);
  const [due, setDue] = useState<string | null>(null);
  const [open, setOpen] = useState(false);
  const act = useOrderAction('staff_convert_order', 'Venda registrada. Estoque atualizado.');
  // sugere o que está no cadastro do cliente até a pessoa mudar
  const method = payment ?? customer?.payment_method ?? '';
  const dueDate = due ?? (customer?.payment_day ? nextPaymentDate(customer.payment_day) : '');

  return (
    <section className="space-y-3 border-t border-line pt-4" aria-label="Converter em venda">
      <h3 className="text-sm font-semibold">Converter em venda</h3>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="Forma de pagamento">{(p) => <Select {...p} value={method} onChange={(e) => setPayment(e.target.value as PaymentMethod | '')}><option value="">Não definida</option>{Object.entries(PAYMENT_LABEL).filter(([k]) => k !== 'app').map(([k, l]) => <option key={k} value={k}>{l}</option>)}</Select>}</Field>
        <Field label="Vencimento" hint={dueDate ? 'Dia combinado para o pagamento.' : 'Sem vencimento, o valor conta como recebido agora.'}>{(p) => <Input {...p} type="date" min={todayISO()} value={dueDate} onChange={(e) => setDue(e.target.value)} />}</Field>
      </div>
      <Button onClick={() => setOpen(true)} disabled={isLoading}>Converter em venda</Button>
      <ConfirmDialog open={open} onOpenChange={setOpen} title="Registrar a venda?" message={`Venda de ${formatBRL(order.total)} para ${order.customer_name}. O estoque é baixado agora.`} confirmLabel="Registrar venda" tone="primary" loading={act.busy}
        onConfirm={() => act.run(order.id, { p_payment_method: method || null, p_due_date: dueDate || null }).then(() => setOpen(false))} />
    </section>
  );
}

function Advance({ order }: { order: OrderDetail }) {
  const act = useOrderAction('staff_advance_order', 'Situação atualizada');
  return (
    <div className="flex flex-wrap gap-2 border-t border-line pt-4">
      {order.status === 'PROCESSING' && <Button variant="secondary" loading={act.busy} onClick={() => act.run(order.id, { p_status: 'SHIPPED' })}>Marcar como enviado</Button>}
      <Button loading={act.busy} onClick={() => act.run(order.id, { p_status: 'DELIVERED' })}>Marcar como entregue</Button>
    </div>
  );
}

function EditDialog({ order, onClose }: { order: OrderDetail; onClose: () => void }) {
  const { storeId } = useStore();
  const { data: stock = [], isLoading } = useStockPosition(storeId);
  const products = orderableProducts(stock);
  const [draft, setDraft] = useState(() => orderDraft(order));
  const act = useOrderAction('admin_update_order', 'Pedido alterado');
  const { payload, valid } = orderTotals(draft, products, true);
  return (
    <Dialog open onOpenChange={(v) => { if (!v && !act.busy) onClose(); }} title={`Editar pedido #${order.number}`} size="lg" description="A alteração fica registrada no histórico."
      footer={<><Button variant="secondary" onClick={onClose} disabled={act.busy}>Voltar</Button><Button loading={act.busy} disabled={isLoading || !valid} onClick={() => act.run(order.id, { p_data: payload }).then((ok) => ok && onClose())}>Salvar</Button></>}>
      {isLoading ? <Spinner /> : <OrderForm value={draft} onChange={setDraft} products={products} editablePrice />}
    </Dialog>
  );
}
