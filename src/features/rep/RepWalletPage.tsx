import { useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { Users } from 'lucide-react';
import { useRepCustomers, useRepOrders, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatDocument } from '@/lib/format';
import { LEAD_ORIGIN_LABEL, SALE_STATUS_LABEL } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import { CustomerCommercialCard } from '@/features/intelligence/CustomerCommercialCard';
import type { RepCustomer } from '@/types/db';

export function RepWalletPage({ storeId }: { storeId: string }) {
  const { data = [], isLoading, error, refetch } = useRepCustomers(storeId);
  const [q, setQ] = useState('');
  const [params] = useSearchParams();
  const [openId, setOpenId] = useState<string | null>(params.get('cliente'));
  const t = q.trim().toLowerCase();
  const rows = data.filter((c) => !t || `${c.code} ${c.name} ${c.trade_name ?? ''} ${c.document ?? ''} ${c.city ?? ''}`.toLowerCase().includes(t));
  const { slice, page, pages, setPage, total } = usePagination(rows);
  const open = data.find((c) => c.id === openId);

  return (
    <>
      <PageHeader title="Minha Carteira" description="Clientes sob sua responsabilidade." />
      <Card>
        <div className="border-b border-line p-4">
          <SearchInput placeholder="Buscar por nome, código, CPF/CNPJ ou cidade" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar cliente" />
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
          <EmptyState icon={<Users className="h-7 w-7" />} title={data.length ? 'Nenhum cliente encontrado' : 'Sua carteira está vazia'}
            description={data.length ? undefined : 'Converta um lead em cliente para começar.'} />
        ) : (
          <>
            <Table>
              <THead><tr><TH>Cliente</TH><TH className="hidden md:table-cell">Cidade</TH><TH className="hidden text-right sm:table-cell">Pedidos</TH><TH>Último pedido</TH></tr></THead>
              <TBody>
                {slice.map((c) => (
                  <TR key={c.id} className="cursor-pointer" onClick={() => setOpenId(c.id)}>
                    <TD>
                      <button type="button" className="text-left font-medium hover:text-acai-700" onClick={(e) => { e.stopPropagation(); setOpenId(c.id); }}>{c.trade_name || c.name}</button>
                      <div className="text-[12px] text-ink-muted">#{c.code}{c.document ? ` · ${formatDocument(c.document)}` : ''}{!c.active && ' · inativo'}</div>
                    </TD>
                    <TD className="hidden md:table-cell">{[c.city, c.state].filter(Boolean).join(' - ') || '—'}</TD>
                    <TD className="hidden text-right tabular sm:table-cell">{c.orders_count}</TD>
                    <TD className="whitespace-nowrap text-ink-muted">{c.last_order_at ? formatDate(c.last_order_at) : '—'}</TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="clientes" />
          </>
        )}
      </Card>
      {open && <CustomerDialog key={open.id} storeId={storeId} customer={open} onClose={() => setOpenId(null)} />}
    </>
  );
}

const FIELDS = [
  ['trade_name', 'Nome fantasia', 160], ['contact_name', 'Contato', 120], ['phone_mobile', 'Telefone celular', 30], ['phone_landline', 'Telefone fixo', 30],
  ['email', 'E-mail', 160], ['website', 'Site', 200], ['address', 'Endereço', 300], ['city', 'Cidade', 80], ['state', 'UF', 2],
] as const;

function CustomerDialog({ storeId, customer: c, onClose }: { storeId: string; customer: RepCustomer; onClose: () => void }) {
  const [form, setForm] = useState<Record<string, string>>(() => Object.fromEntries(FIELDS.map(([k]) => [k, c[k] ?? ''])));
  const save = useRpc<Record<string, unknown>>('rep_update_customer');
  const orders = useRepOrders(storeId, c.id);
  const navigate = useNavigate();
  const onSave = () => save.mutateAsync({ p_store: storeId, p_customer: c.id, p_data: form })
    .then(() => { toast.success('Cliente atualizado'); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title={c.trade_name || c.name}
      description={[`#${c.code}`, c.name, formatDocument(c.document), c.origin && `origem: ${LEAD_ORIGIN_LABEL[c.origin]}`, `cliente desde ${formatDate(c.created_at)}`].filter(Boolean).join(' · ')}
      footer={<><Button variant="secondary" onClick={onClose}>Fechar</Button>
        {c.active && <Button variant="accent" onClick={() => navigate(`/pedidos?cliente=${c.id}`)}>Solicitar pedido</Button>}<Button onClick={onSave} loading={save.isPending}>Salvar</Button></>}>
      <div className="space-y-4">
        {(c.phone_mobile || c.phone_landline) && <StartConversationButton storeId={storeId}
          initial={{ phone: (c.phone_mobile || c.phone_landline || '').replace(/\D/g, ''), name: c.contact_name || c.name, company: c.trade_name || c.name, customerId: c.id }} />}
        <div className="grid gap-3 sm:grid-cols-2">
          {FIELDS.map(([k, label, max]) => (
            <Field key={k} label={label}>{(p) => <Input {...p} maxLength={max} value={form[k]} onChange={(e) => setForm((f) => ({ ...f, [k]: e.target.value }))} />}</Field>
          ))}
        </div>
        <div className="border-t border-line pt-4"><CustomerCommercialCard storeId={storeId} customerId={c.id} active={c.active} /></div>
        <section className="border-t border-line pt-4" aria-label="Histórico de pedidos">
          <h3 className="mb-2 text-sm font-semibold">Histórico de pedidos</h3>
          {orders.error ? <ErrorState error={orders.error} /> : orders.isLoading ? <Spinner /> : !orders.data?.length ? <p className="text-sm text-ink-muted">Nenhum pedido ainda.</p> : (
            <ul className="divide-y divide-line">
              {orders.data.map((o) => (
                <li key={o.id} className="flex items-center justify-between gap-2 py-2 text-sm">
                  <span>#{o.number} · {formatDate(o.sold_at)}</span>
                  <span className="flex items-center gap-2"><Badge tone={o.status === 'confirmed' ? 'success' : 'neutral'}>{SALE_STATUS_LABEL[o.status]}</Badge><b className="tabular">{formatBRL(o.total)}</b></span>
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>
    </Dialog>
  );
}
