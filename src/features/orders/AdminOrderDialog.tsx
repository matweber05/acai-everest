import { useState } from 'react';
import { toast } from 'sonner';
import { useCustomers, useRpc, useStockPosition } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { newRequestId } from '@/lib/utils';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { OrderForm, orderDraft, orderTotals, orderableProducts } from './OrderForm';

/** Pedido emitido pelo administrador: já nasce aprovado. */
export function AdminOrderDialog({ storeId, presetCustomer = '', onClose, onCreated }: {
  storeId: string; presetCustomer?: string; onClose: () => void; onCreated?: (id: string) => void;
}) {
  const stock = useStockPosition(storeId);
  const customers = useCustomers(storeId);
  const active = (customers.data ?? []).filter((c) => c.active);
  const products = orderableProducts(stock.data ?? []);
  const [customerId, setCustomerId] = useState(presetCustomer);
  const [draft, setDraft] = useState(() => orderDraft());
  // a mesma chave em novas tentativas: se o envio anterior chegou a gravar, não duplica
  const [requestId] = useState(newRequestId);
  const create = useRpc<Record<string, unknown>, { id: string; number: number }>('admin_create_order');
  const { payload, valid } = orderTotals(draft, products, true);
  const customer = active.find((c) => c.id === customerId);
  const address = customer ? [customer.address, [customer.city, customer.state].filter(Boolean).join(' - ')].filter(Boolean).join(', ') : '';

  const send = () => create.mutateAsync({
    p_store: storeId, p_request_id: requestId,
    p_data: { ...payload, customer_id: customerId, delivery_address: payload.delivery_address || address },
  }).then((r) => { toast.success(`Pedido #${r.number} emitido`); onClose(); onCreated?.(r.id); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(v) => { if (!v && !create.isPending) onClose(); }} title="Novo pedido" size="lg"
      description="Já sai aprovado. O estoque é baixado quando você converter em venda."
      footer={<>
        <Button variant="secondary" onClick={onClose} disabled={create.isPending}>Voltar</Button>
        <Button onClick={send} loading={create.isPending} disabled={!valid || !customer}>Emitir pedido</Button>
      </>}>
      {stock.error || customers.error ? <ErrorState error={stock.error ?? customers.error} /> : stock.isLoading || customers.isLoading ? <Spinner /> : (
        <div className="space-y-3">
          <Field label="Cliente" required>
            {(p) => <Select {...p} value={customerId} onChange={(e) => setCustomerId(e.target.value)}><option value="">Escolha o cliente</option>{active.map((c) => <option key={c.id} value={c.id}>#{c.code} · {c.trade_name || c.name}</option>)}</Select>}
          </Field>
          {customer && !draft.delivery_address && address && <p className="text-[12.5px] text-ink-muted">Entrega no endereço do cadastro: {address}</p>}
          <OrderForm value={draft} onChange={setDraft} products={products} editablePrice />
        </div>
      )}
    </Dialog>
  );
}
