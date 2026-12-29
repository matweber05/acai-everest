import { Plus, Trash2 } from 'lucide-react';
import { formatBRL, parseDecimal } from '@/lib/format';
import { documentTotals } from '@/lib/money';
import { numToInput } from '@/lib/validation';
import { Button } from '@/components/ui/button';
import { Field, Input, Select, Textarea } from '@/components/ui/form';
import type { OrderDetail, OrderProduct, StockPosition } from '@/types/db';

const CAPTION = 'mb-1 block text-[12px] text-ink-muted';

export interface OrderDraft {
  lines: { product_id: string; qty: string; price: string }[];
  discount: string; commercial_terms: string; delivery_address: string; notes: string;
}

export const orderDraft = (o?: OrderDetail, address = ''): OrderDraft => ({
  lines: o?.items.map((i) => ({ product_id: i.product_id, qty: numToInput(i.quantity, 3), price: numToInput(i.unit_price, 2) })) ?? [{ product_id: '', qty: '1', price: '' }],
  discount: o?.discount ? numToInput(o.discount, 2) : '', commercial_terms: o?.commercial_terms ?? '',
  delivery_address: o?.delivery_address ?? address, notes: o?.notes ?? '',
});

/** Produtos que podem entrar num pedido, para quem enxerga o estoque (admin). */
export const orderableProducts = (stock: StockPosition[]): OrderProduct[] => stock
  .filter((p) => p.active && !p.is_demo && (p.item_type === 'finished' || p.item_type === 'resale'))
  .map((p) => ({ id: p.id, name: p.name, unit: p.unit_code, allows_decimal: p.allows_decimal, sale_price: p.sale_price ?? 0 }));

/** Prévia dos totais e o conteúdo enviado ao banco, que recalcula tudo. */
export function orderTotals(draft: OrderDraft, products: OrderProduct[], editablePrice: boolean) {
  const lines = draft.lines.map((l) => {
    const product = products.find((p) => p.id === l.product_id);
    const quantity = parseDecimal(l.qty);
    const unit = editablePrice ? parseDecimal(l.price) : product?.sale_price ?? 0;
    const error = !product ? 'Escolha o produto' : !(quantity > 0) ? 'Quantidade inválida'
      : !product.allows_decimal && !Number.isInteger(quantity) ? `"${product.unit}" não aceita fração` : !(unit >= 0) ? 'Preço inválido' : null;
    return { ...l, product, quantity, unit, error };
  });
  const discount = parseDecimal(draft.discount || '0');
  const totals = documentTotals(lines.map((l) => ({ quantity: l.quantity || 0, unit: l.unit || 0 })), Number.isNaN(discount) ? 0 : discount);
  const payload = {
    items: lines.map((l) => ({ product_id: l.product_id, quantity: l.quantity, ...(editablePrice ? { unit_price: l.unit } : {}) })),
    discount: discount || 0, commercial_terms: draft.commercial_terms, delivery_address: draft.delivery_address, notes: draft.notes,
  };
  const quantity = lines.reduce((s, l) => s + (l.quantity || 0), 0);
  return { lines, totals, discount, quantity, payload, valid: lines.length > 0 && lines.every((l) => !l.error) && discount >= 0 && discount <= totals.subtotal };
}

export function OrderForm({ value, onChange, products, editablePrice = false, maxDiscountPct }: {
  value: OrderDraft; onChange: (d: OrderDraft) => void; products: OrderProduct[]; editablePrice?: boolean;
  /** limite do representante; sem limite quando não informado */
  maxDiscountPct?: number;
}) {
  const { lines, totals, discount, quantity } = orderTotals(value, products, editablePrice);
  const limit = maxDiscountPct == null ? null : Math.round(totals.subtotal * maxDiscountPct) / 100;
  const patch = (i: number, v: Partial<OrderDraft['lines'][number]>) => onChange({ ...value, lines: value.lines.map((l, j) => (j === i ? { ...l, ...v } : l)) });
  const set = (k: 'discount' | 'commercial_terms' | 'delivery_address' | 'notes') => (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => onChange({ ...value, [k]: e.target.value });

  return (
    <div className="space-y-3">
      <ul className="space-y-2">
        {lines.map((l, i) => (
          <li key={i} className="rounded-xl border border-line p-3">
            <div className="grid grid-cols-[1fr_1fr_auto] items-end gap-2 sm:grid-cols-[1fr_90px_110px_auto]">
              <label className="col-span-3 sm:col-span-1">
                <span className={CAPTION}>Produto</span>
                <Select value={l.product_id} onChange={(e) => { const p = products.find((x) => x.id === e.target.value); patch(i, { product_id: e.target.value, price: p ? numToInput(p.sale_price, 2) : '' }); }}>
                  <option value="">Escolha o produto</option>
                  {products.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.unit})</option>)}
                </Select>
              </label>
              <label>
                <span className={CAPTION}>Quantidade</span>
                <Input inputMode="decimal" value={value.lines[i].qty} onChange={(e) => patch(i, { qty: e.target.value })} />
              </label>
              <label>
                <span className={CAPTION}>Preço (R$)</span>
                <Input inputMode="decimal" disabled={!editablePrice} value={editablePrice ? value.lines[i].price : l.product ? numToInput(l.product.sale_price, 2) : ''} onChange={(e) => patch(i, { price: e.target.value })} />
              </label>
              <Button variant="ghost" size="sm" aria-label="Remover item" disabled={value.lines.length === 1} onClick={() => onChange({ ...value, lines: value.lines.filter((_, j) => j !== i) })}><Trash2 className="h-4 w-4" /></Button>
            </div>
            {l.product_id && l.error && <p className="mt-1 text-[12px] text-red-600">{l.error}</p>}
          </li>
        ))}
      </ul>
      <Button variant="secondary" size="sm" onClick={() => onChange({ ...value, lines: [...value.lines, { product_id: '', qty: '1', price: '' }] })}><Plus className="h-4 w-4" />Adicionar item</Button>
      {maxDiscountPct !== 0 && (
        <Field label="Desconto (R$)" hint={limit == null ? undefined : `Máximo de ${maxDiscountPct}%: ${formatBRL(limit)}`}
          error={limit != null && discount > limit ? 'Acima do permitido' : discount > totals.subtotal ? 'Maior que o subtotal' : undefined}>
          {(p) => <Input {...p} inputMode="decimal" value={value.discount} onChange={set('discount')} />}
        </Field>
      )}
      <Field label="Condição comercial">{(p) => <Input {...p} maxLength={200} placeholder="Ex.: boleto 30 dias" value={value.commercial_terms} onChange={set('commercial_terms')} />}</Field>
      <Field label="Endereço de entrega">{(p) => <Input {...p} maxLength={400} value={value.delivery_address} onChange={set('delivery_address')} />}</Field>
      <Field label="Observações">{(p) => <Textarea {...p} rows={2} maxLength={1000} value={value.notes} onChange={set('notes')} />}</Field>
      <dl className="space-y-1 rounded-xl bg-surface p-3 text-sm">
        <div className="flex justify-between"><dt>Quantidade de produtos</dt><dd className="tabular">{quantity.toLocaleString('pt-BR')}</dd></div>
        <div className="flex justify-between"><dt>Subtotal</dt><dd className="tabular">{formatBRL(totals.subtotal)}</dd></div>
        <div className="flex justify-between"><dt>Desconto</dt><dd className="tabular">{formatBRL(totals.discount)}</dd></div>
        <div className="flex justify-between font-bold"><dt>Total</dt><dd className="tabular">{formatBRL(totals.total)}</dd></div>
      </dl>
    </div>
  );
}
