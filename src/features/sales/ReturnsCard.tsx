import { useState } from 'react';
import { toast } from 'sonner';
import { Undo2 } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatQty, parseDecimal } from '@/lib/format';
import { newRequestId } from '@/lib/utils';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Switch, Textarea } from '@/components/ui/form';
import type { Sale, SaleItem, SaleReturn } from '@/types/db';

/** Devoluções da venda: histórico e nova devolução (só admin). */
export function ReturnsCard({ sale, items, returns }: { sale: Sale; items: SaleItem[]; returns: SaleReturn[] }) {
  const { isAdmin } = useStore();
  const [adding, setAdding] = useState(false);
  const returned = (itemId: string) => returns.flatMap((r) => r.sale_return_items).filter((i) => i.sale_item_id === itemId).reduce((a, i) => a + Number(i.quantity), 0);
  const remaining = items.map((i) => ({ item: i, left: Math.round((i.quantity - returned(i.id)) * 1000) / 1000 })).filter((x) => x.left > 0);
  const canReturn = isAdmin && sale.status === 'confirmed' && remaining.length > 0;
  if (!returns.length && !canReturn) return null;

  return (
    <Card>
      <CardHeader title="Devoluções" description={returns.length ? `${formatBRL(sale.returned_amount)} devolvido(s)` : undefined} />
      <CardBody>
        {!returns.length ? <p className="text-sm text-ink-muted">Nenhuma devolução.</p> : (
          <ul className="divide-y divide-line text-sm">
            {returns.map((r) => (
              <li key={r.id} className="flex items-start justify-between gap-3 py-2 first:pt-0 last:pb-0">
                <div className="min-w-0">
                  <div className="font-medium">{formatDate(r.returned_at)} · {r.sale_return_items.map((x) => {
                    const i = items.find((y) => y.id === x.sale_item_id);
                    return `${formatQty(x.quantity, i?.products?.units.code)} ${i?.products?.name ?? ''}`;
                  }).join(', ')}</div>
                  <div className="break-words text-[12.5px] text-ink-muted">{[r.profiles?.full_name, r.reason, r.restocked ? 'voltou ao estoque' : 'não voltou ao estoque'].filter(Boolean).join(' · ')}</div>
                </div>
                <div className="shrink-0 text-right">
                  <div className="font-semibold tabular">{formatBRL(r.total_amount)}</div>
                  {r.refund_amount > 0 && <div className="text-[12.5px] text-red-600">reembolso {formatBRL(r.refund_amount)}</div>}
                </div>
              </li>
            ))}
          </ul>
        )}
        {canReturn && <Button size="sm" variant="secondary" className="mt-3 w-full sm:w-auto" onClick={() => setAdding(true)}><Undo2 className="h-4 w-4" />Registrar devolução</Button>}
      </CardBody>
      {adding && <ReturnDialog sale={sale} remaining={remaining} onClose={() => setAdding(false)} />}
    </Card>
  );
}

function ReturnDialog({ sale, remaining, onClose }: { sale: Sale; remaining: { item: SaleItem; left: number }[]; onClose: () => void }) {
  const { storeId } = useStore();
  const save = useRpc<Record<string, unknown>, { amount: number; refund: number }>('admin_register_return');
  const [requestId] = useState(newRequestId);
  const [qty, setQty] = useState<Record<string, string>>({});
  const [reason, setReason] = useState('');
  const [restock, setRestock] = useState(true);

  const lines = remaining.map(({ item, left }) => {
    const raw = qty[item.id]?.trim() ?? '';
    const value = raw ? parseDecimal(raw) : 0;
    const error = !raw ? null : !(value >= 0) ? 'Quantidade inválida' : value > left ? `Restam ${formatQty(left, item.products?.units.code)}` : null;
    return { item, left, value, error };
  });
  const chosen = lines.filter((l) => l.value > 0);
  // mesma conta do banco: o desconto da venda é rateado entre os itens
  const estimate = chosen.reduce((a, l) => a + (sale.subtotal > 0 ? (l.item.total * l.value / l.item.quantity) * (sale.total / sale.subtotal) : 0), 0);
  const refund = Math.max(sale.received_amount - (sale.total - sale.returned_amount - estimate), 0);
  const blocked = !chosen.length || lines.some((l) => l.error) || reason.trim().length < 3;

  async function submit() {
    try {
      const r = await save.mutateAsync({ p_store: storeId, p_sale: sale.id, p_reason: reason, p_restock: restock, p_request_id: requestId,
        p_items: chosen.map((l) => ({ sale_item_id: l.item.id, quantity: l.value })) });
      toast.success('Devolução registrada', { description: r.refund > 0 ? `Devolver ${formatBRL(r.refund)} ao cliente.` : undefined });
      onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !save.isPending) onClose(); }} title="Registrar devolução" description="Não pode ser desfeita." size="md"
      footer={<><Button variant="secondary" onClick={onClose} disabled={save.isPending}>Voltar</Button><Button variant="danger" loading={save.isPending} disabled={blocked} onClick={submit}>Registrar devolução</Button></>}>
      <div className="space-y-3">
        {lines.map((l) => (
          <Field key={l.item.id} label={`${l.item.products?.name} (até ${formatQty(l.left, l.item.products?.units.code)})`} error={l.error ?? undefined}>
            {(a) => <Input {...a} inputMode="decimal" placeholder="0" value={qty[l.item.id] ?? ''} onChange={(e) => setQty((q) => ({ ...q, [l.item.id]: e.target.value }))} />}
          </Field>
        ))}
        <Switch checked={restock} onChange={setRestock} label="Voltar ao estoque" description="Desligue se a mercadoria foi perdida. Itens de ficha técnica nunca voltam." />
        <Field label="Motivo" required>{(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} />}</Field>
        {chosen.length > 0 && (
          <p className="rounded-xl bg-surface px-3 py-2 text-sm">Valor devolvido: <b className="tabular">{formatBRL(estimate)}</b>
            {refund > 0.004 ? <> · devolver ao cliente <b className="tabular text-red-600">{formatBRL(refund)}</b></> : ' · abate o que o cliente deve'}</p>
        )}
      </div>
    </Dialog>
  );
}
