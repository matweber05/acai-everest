import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { toast } from 'sonner';
import { ArrowLeft, Globe, Mail, MapPin, Pencil, Phone, ShoppingBag, Smartphone, Trash2 } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useCustomer, useRepresentatives, useRpc, useSales, useWrite } from '@/lib/api';
import { supabase } from '@/lib/supabase';
import { errorMessage } from '@/lib/errors';
import { PAYMENT_LABEL, SALE_STATUS_LABEL, channelLabel } from '@/lib/labels';
import { formatBRL, formatDate, formatDateTime, formatDocument } from '@/lib/format';
import { DueBadge } from '@/components/DueBadge';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Field, Select } from '@/components/ui/form';
import { Badge } from '@/components/ui/badge';
import { ConfirmDialog } from '@/components/ui/confirm';
import { EmptyState, ErrorState, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import { ContactFollowUp } from '@/features/followup/ContactFollowUp';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import { CustomerCommercialCard } from '@/features/intelligence/CustomerCommercialCard';
import { CustomerFormDialog } from './CustomerFormDialog';

export default function CustomerDetailPage() {
  const { id } = useParams();
  const navigate = useNavigate();
  const { storeId, isAdmin } = useStore();
  const { data: c, isLoading, error, refetch } = useCustomer(id);
  const [page, setPage] = useState(1);
  const orders = useSales(storeId, { customerId: id }, page);
  const [editing, setEditing] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const remove = useWrite(() => supabase.from('customers').delete().eq('id', id!));
  const { data: reps = [] } = useRepresentatives(storeId, isAdmin);
  const transfer = useRpc<Record<string, unknown>, number>('admin_transfer_customers');

  if (isLoading) return <Spinner />;
  if (error || !c) return <Card><ErrorState error={error} onRetry={() => refetch()} /></Card>;

  async function onTransfer(rep: string) {
    try { await transfer.mutateAsync({ p_store: storeId, p_customers: [id], p_representative: rep || null }); toast.success('Representante atualizado'); }
    catch (e) { toast.error(errorMessage(e)); }
  }

  async function onDelete() {
    try { await remove.mutateAsync(undefined); toast.success('Cliente excluído'); navigate('/clientes', { replace: true }); }
    catch (e) { toast.error(errorMessage(e)); setDeleting(false); }
  }

  return (
    <>
      <Link to="/clientes" className="mb-3 inline-flex items-center gap-1 text-sm font-medium text-ink-muted hover:text-acai-700"><ArrowLeft className="h-4 w-4" />Clientes</Link>
      <div className="mb-5 flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
        <div className="min-w-0">
          <div className="flex flex-wrap items-center gap-3">
            <span className="rounded-xl bg-acai-100 px-3 py-1 font-mono text-xl font-bold tracking-widest text-acai-900" aria-label={`Código ${c.code}`}>{c.code}</span>
            <h1 className="text-2xl font-bold tracking-tight text-acai-950">{c.trade_name || c.name}</h1>
            <Badge tone={c.active ? 'success' : 'neutral'}>{c.active ? 'Ativo' : 'Inativo'}</Badge>
          </div>
          <p className="mt-1 text-sm text-ink-muted">
            {c.trade_name && <>{c.name} · </>}{c.person_type === 'pf' ? 'Pessoa física' : 'Pessoa jurídica'}{c.document && <> · {formatDocument(c.document)}</>}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {isAdmin && c.orders_count === 0 && !orders.data?.total && <Button variant="secondary" onClick={() => setDeleting(true)} aria-label="Excluir cliente"><Trash2 className="h-4 w-4" /></Button>}
          {isAdmin && <StartConversationButton storeId={storeId} initial={{ phone: c.phone_mobile ?? c.phone_landline ?? '', name: c.contact_name ?? c.name, company: c.trade_name ?? c.name, customerId: c.id }} />}
          <Button variant="secondary" onClick={() => setEditing(true)}><Pencil className="h-4 w-4" />Editar</Button>
          {c.active && <Button variant="accent" onClick={() => navigate(`/vendas/nova?cliente=${c.id}`)}><ShoppingBag className="h-4 w-4" />Lançar pedido</Button>}
        </div>
      </div>

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        {[
          ['Pedidos', String(c.orders_count)], ['Total comprado', formatBRL(c.total_spent)],
          ['Ticket médio', formatBRL(c.avg_ticket)], ['Último pedido', c.last_order_at ? formatDate(c.last_order_at) : '—'],
          ['A receber', formatBRL(c.open_amount), c.overdue_amount > 0 ? `${formatBRL(c.overdue_amount)} em atraso` : c.next_due_date ? `próx. vencimento ${formatDate(c.next_due_date + 'T12:00:00')}` : ''],
        ].map(([k, v, hint]) => (
          <Card key={k} className={k === 'A receber' && c.overdue_amount > 0 ? 'border-red-300 bg-red-50/40' : undefined}><CardBody><div className="text-[12.5px] text-ink-muted">{k}</div><div className="mt-1 text-xl font-bold tabular text-acai-900">{v}</div>{hint && <div className={`text-[12px] ${k === 'A receber' && c.overdue_amount > 0 ? 'font-semibold text-red-700' : 'text-ink-muted'}`}>{hint}</div>}</CardBody></Card>
        ))}
      </div>

      {isAdmin && <div className="mb-5"><ContactFollowUp storeId={storeId} customerId={c.id} /></div>}

      <Card className="mb-5"><CardBody><CustomerCommercialCard storeId={storeId} customerId={c.id} active={c.active} /></CardBody></Card>

      <div className="grid gap-5 lg:grid-cols-3">
        <Card className="lg:col-span-2">
          <CardHeader title="Pedidos" description="Pedidos confirmados baixam o estoque; cancelados são estornados." />
          {orders.isLoading ? <Spinner /> : !orders.data?.rows.length ? (
            <EmptyState icon={<ShoppingBag className="h-7 w-7" />} title="Nenhum pedido ainda"
              action={c.active ? <Button onClick={() => navigate(`/vendas/nova?cliente=${c.id}`)}>Lançar primeiro pedido</Button> : undefined} />
          ) : (
            <>
              <Table>
                <THead><tr><TH>Nº</TH><TH>Data/hora</TH><TH className="hidden sm:table-cell">Pagamento</TH><TH>Situação</TH><TH className="hidden md:table-cell">Vencimento</TH><TH className="text-right">Total</TH></tr></THead>
                <TBody>
                  {orders.data.rows.map((s) => (
                    <TR key={s.id} className="cursor-pointer" onClick={() => navigate(`/vendas/${s.id}`)}>
                      <TD><Link to={`/vendas/${s.id}`} className="font-semibold hover:text-acai-700" onClick={(e) => e.stopPropagation()}>#{s.number}</Link><div className="text-[12px] text-ink-muted">{channelLabel(s.channel)}</div></TD>
                      <TD className="whitespace-nowrap">{formatDateTime(s.sold_at)}</TD>
                      <TD className="hidden text-ink-muted sm:table-cell">{s.payment_method ? PAYMENT_LABEL[s.payment_method] : '—'}</TD>
                      <TD><Badge tone={s.status === 'confirmed' ? 'success' : 'neutral'}>{SALE_STATUS_LABEL[s.status]}</Badge></TD>
                      <TD className="hidden md:table-cell">{s.status !== 'confirmed' || !s.due_date ? <span className="text-ink-muted">—</span> : s.paid_at ? <Badge tone="success">Recebido</Badge> : <div className="text-[12.5px]">{formatDate(s.due_date + 'T12:00:00')} <DueBadge due={s.due_date} />{s.received_amount > 0 && <div className="text-ink-muted">faltam {formatBRL(s.total - s.returned_amount - s.received_amount)}</div>}</div>}</TD>
                      <TD className={`text-right font-semibold tabular ${s.status === 'cancelled' ? 'text-ink-soft line-through' : ''}`}>{formatBRL(s.total)}</TD>
                    </TR>
                  ))}
                </TBody>
              </Table>
              <Pagination page={page} pages={orders.data.pages} total={orders.data.total} onPage={setPage} label="pedidos" />
            </>
          )}
        </Card>
        <Card className="h-fit">
          <CardHeader title="Dados do cliente" />
          <CardBody className="space-y-3 text-sm">
            <div><div className="text-[12px] text-ink-muted">Contato</div>{c.contact_name ?? '—'}</div>
            {c.phone_mobile && <a href={`tel:${c.phone_mobile.replace(/\D/g, '')}`} className="flex items-center gap-2 hover:text-acai-700"><Smartphone className="h-4 w-4 text-ink-muted" />{c.phone_mobile} <span className="text-[12px] text-ink-muted">celular</span></a>}
            {c.phone_landline && <a href={`tel:${c.phone_landline.replace(/\D/g, '')}`} className="flex items-center gap-2 hover:text-acai-700"><Phone className="h-4 w-4 text-ink-muted" />{c.phone_landline} <span className="text-[12px] text-ink-muted">fixo</span></a>}
            {c.website && <a href={/^https?:\/\//i.test(c.website) ? c.website : `https://${c.website}`} target="_blank" rel="noreferrer noopener" className="flex items-center gap-2 break-all hover:text-acai-700"><Globe className="h-4 w-4 shrink-0 text-ink-muted" />{c.website}</a>}
            {c.email && <a href={`mailto:${c.email}`} className="flex items-center gap-2 break-all hover:text-acai-700"><Mail className="h-4 w-4 shrink-0 text-ink-muted" />{c.email}</a>}
            {(c.address || c.city) && <p className="flex items-start gap-2"><MapPin className="mt-0.5 h-4 w-4 shrink-0 text-ink-muted" />{[c.address, [c.city, c.state].filter(Boolean).join(' - ')].filter(Boolean).join(', ')}</p>}
            {isAdmin && reps.length > 0 && (
              <Field label="Representante responsável">
                {(p) => (
                  <Select {...p} value={c.representative_id ?? ''} disabled={transfer.isPending} onChange={(e) => onTransfer(e.target.value)}>
                    <option value="">Sem representante</option>
                    {reps.filter((r) => r.status !== 'inactive' || r.id === c.representative_id).map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
                  </Select>
                )}
              </Field>
            )}
            <div><div className="text-[12px] text-ink-muted">Pagamento</div>{c.payment_method ? PAYMENT_LABEL[c.payment_method] : 'Não definido'}{c.payment_day && <span> · todo dia {c.payment_day}</span>}{c.payment_terms && <span className="text-ink-muted"> · {c.payment_terms}</span>}</div>
            {c.notes && <p className="rounded-xl bg-surface p-3 text-ink-muted">{c.notes}</p>}
            <p className="border-t border-line pt-3 text-[12px] text-ink-muted">Cliente desde {formatDate(c.created_at)}</p>
          </CardBody>
        </Card>
      </div>

      <CustomerFormDialog open={editing} onOpenChange={setEditing} customer={c} />
      <ConfirmDialog open={deleting} onOpenChange={setDeleting} title={`Excluir cliente ${c.code}?`}
        message="O cadastro será removido. Clientes com pedidos não podem ser excluídos (apenas inativados)." confirmLabel="Excluir" loading={remove.isPending} onConfirm={onDelete} />
    </>
  );
}
