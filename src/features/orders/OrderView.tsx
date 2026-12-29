import { formatBRL, formatDateTime, formatQty } from '@/lib/format';
import { ORDER_ACTION_LABEL, ORDER_STATUS_LABEL } from '@/lib/labels';
import { Badge, type Tone } from '@/components/ui/badge';
import type { OrderDetail, OrderStatus } from '@/types/db';

const TONE: Record<OrderStatus, Tone> = {
  DRAFT: 'neutral', PENDING_APPROVAL: 'warning', NEEDS_REVISION: 'danger', APPROVED: 'info', REJECTED: 'danger',
  PROCESSING: 'acai', SHIPPED: 'acai', DELIVERED: 'success', CANCELLED: 'neutral',
};
export const OrderBadge = ({ status }: { status: OrderStatus }) => <Badge tone={TONE[status]}>{ORDER_STATUS_LABEL[status]}</Badge>;

/** Resumo, itens e histórico de um pedido (mesma visão para equipe e representante). */
export function OrderView({ order: o }: { order: OrderDetail }) {
  const note = o.events.find((e) => e.notes && ['revision_requested', 'rejected', 'cancelled', 'approved'].includes(e.action));
  return (
    <div className="space-y-4 text-sm">
      <div className="flex flex-wrap items-center gap-2">
        <OrderBadge status={o.status} />
        <span className="text-ink-muted">#{o.customer_code} · {o.customer_name} · {o.representative_name ? `representante ${o.representative_name}` : 'sem representante'}{o.sale_number ? ` · venda #${o.sale_number}` : ''}</span>
      </div>
      {note && <p className="rounded-xl bg-mango-100 p-3"><b>{ORDER_ACTION_LABEL[note.action]}:</b> {note.notes}</p>}
      <ul className="divide-y divide-line rounded-xl border border-line">
        {o.items.map((i, n) => (
          <li key={n} className="flex justify-between gap-3 px-3 py-2">
            <span>{i.name}<span className="block text-[12px] text-ink-muted">{formatQty(i.quantity, i.unit)} × {formatBRL(i.unit_price)}</span></span>
            <b className="tabular">{formatBRL(i.subtotal)}</b>
          </li>
        ))}
      </ul>
      <dl className="space-y-1">
        <div className="flex justify-between"><dt>Subtotal</dt><dd className="tabular">{formatBRL(o.subtotal)}</dd></div>
        <div className="flex justify-between"><dt>Desconto</dt><dd className="tabular">{formatBRL(o.discount)}</dd></div>
        <div className="flex justify-between text-base font-bold"><dt>Total</dt><dd className="tabular">{formatBRL(o.total)}</dd></div>
      </dl>
      {[['Condição comercial', o.commercial_terms], ['Endereço de entrega', o.delivery_address], ['Observações', o.notes]].map(([k, v]) => v && (
        <div key={k}><div className="text-[12px] text-ink-muted">{k}</div><div className="whitespace-pre-wrap break-words">{v}</div></div>
      ))}
      <section className="border-t border-line pt-3" aria-label="Histórico">
        <h3 className="mb-2 font-semibold">Histórico</h3>
        <ul className="space-y-1">
          {o.events.map((e) => (
            <li key={e.id} className="text-[13px]">
              <span className="text-ink-muted">{formatDateTime(e.created_at)}{e.user_name ? ` · ${e.user_name}` : ''} — </span>{ORDER_ACTION_LABEL[e.action] ?? e.action}
              {e.notes && <span className="text-ink-muted">: {e.notes}</span>}
            </li>
          ))}
        </ul>
      </section>
    </div>
  );
}
