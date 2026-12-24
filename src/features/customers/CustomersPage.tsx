import { useMemo, useState } from 'react';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { Download, Pencil, Phone, Plus, ShoppingBag, Users } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useCustomers, useRepresentatives } from '@/lib/api';
import { downloadCSV } from '@/lib/csv';
import { PAYMENT_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, formatDocument } from '@/lib/format';
import { DueBadge } from '@/components/DueBadge';
import { Card } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Select } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, SearchInput, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import { CustomerFormDialog } from './CustomerFormDialog';
import type { Customer, CustomerSummary } from '@/types/db';

export default function CustomersPage() {
  const { storeId, isAdmin } = useStore();
  const { data: reps = [] } = useRepresentatives(storeId, isAdmin);
  const [params, setParams] = useSearchParams();
  const rep = params.get('rep') ?? '';
  const navigate = useNavigate();
  const { data = [], isLoading, error, refetch } = useCustomers(storeId);
  const [q, setQ] = useState('');
  const [status, setStatus] = useState<'active' | 'inactive' | 'all'>('active');
  const [edit, setEdit] = useState<{ open: boolean; c: Customer | null }>({ open: false, c: null });

  const rows = useMemo(() => {
    const t = q.trim().toLowerCase();
    const td = t.replace(/\D/g, '');
    return data.filter((c) =>
      (status === 'all' || (status === 'active' ? c.active : !c.active))
      && (!rep || (rep === 'none' ? !c.representative_id : c.representative_id === rep))
      && (!t || c.code === t.replace(/^#/, '') || `${c.name} ${c.trade_name ?? ''} ${c.contact_name ?? ''}`.toLowerCase().includes(t)
        || (td.length >= 3 && (c.document ?? '').includes(td))));
  }, [data, q, status, rep]);
  const { slice, page, pages, setPage, total } = usePagination(rows);

  return (
    <>
      <PageHeader title="Clientes" description="Buffets, revendedores e demais clientes. Cada um tem um código de 4 dígitos para lançar pedidos."
        actions={<>
          <Button variant="secondary" disabled={!rows.length} onClick={() => downloadCSV('clientes', rows, [
            { header: 'Código', value: (r: CustomerSummary) => r.code }, { header: 'Tipo', value: (r) => (r.person_type === 'pf' ? 'Pessoa física' : 'Pessoa jurídica') },
            { header: 'Nome / razão social', value: (r) => r.name }, { header: 'Nome fantasia', value: (r) => r.trade_name }, { header: 'CPF/CNPJ', value: (r) => formatDocument(r.document) },
            { header: 'Contato', value: (r) => r.contact_name }, { header: 'Celular', value: (r) => r.phone_mobile }, { header: 'Telefone fixo', value: (r) => r.phone_landline }, { header: 'Site', value: (r) => r.website }, { header: 'E-mail', value: (r) => r.email },
            { header: 'Endereço', value: (r) => r.address }, { header: 'Cidade', value: (r) => r.city }, { header: 'UF', value: (r) => r.state },
            { header: 'Representante', value: (r) => reps.find((x) => x.id === r.representative_id)?.name ?? '' }, { header: 'Forma de pagamento', value: (r) => (r.payment_method ? PAYMENT_LABEL[r.payment_method] : '') }, { header: 'Condições', value: (r) => r.payment_terms }, { header: 'Situação', value: (r) => (r.active ? 'Ativo' : 'Inativo') },
            { header: 'Pedidos', value: (r) => r.orders_count }, { header: 'Total comprado', value: (r) => r.total_spent },
            { header: 'Dia de pagamento', value: (r) => r.payment_day }, { header: 'A receber', value: (r) => r.open_amount }, { header: 'Em atraso', value: (r) => r.overdue_amount },
            { header: 'Último pedido', value: (r) => (r.last_order_at ? formatDate(r.last_order_at) : '') },
          ])}><Download className="h-4 w-4" />CSV</Button>
          <Button onClick={() => setEdit({ open: true, c: null })}><Plus className="h-4 w-4" />Novo cliente</Button>
        </>} />
      <Card>
        <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
          <SearchInput className="flex-1" placeholder="Buscar por nome, código ou CPF/CNPJ" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar cliente" />
          {isAdmin && reps.length > 0 && (
            <Select className="sm:w-52" value={rep} onChange={(e) => setParams(e.target.value ? { rep: e.target.value } : {}, { replace: true })} aria-label="Representante">
              <option value="">Todas as carteiras</option><option value="none">Sem representante</option>
              {reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
            </Select>
          )}
          <Select className="sm:w-40" value={status} onChange={(e) => setStatus(e.target.value as typeof status)} aria-label="Situação">
            <option value="active">Ativos</option><option value="inactive">Inativos</option><option value="all">Todos</option>
          </Select>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
          <EmptyState icon={<Users className="h-7 w-7" />} title={data.length ? 'Nenhum cliente encontrado' : 'Nenhum cliente cadastrado'}
            description={data.length ? undefined : 'Cadastre o primeiro cliente para lançar pedidos de revenda.'}
            action={!data.length ? <Button onClick={() => setEdit({ open: true, c: null })}><Plus className="h-4 w-4" />Cadastrar cliente</Button> : undefined} />
        ) : (
          <>
            <Table>
              <THead><tr><TH>Código</TH><TH>Cliente</TH><TH className="hidden md:table-cell">Contato</TH><TH className="hidden text-right sm:table-cell">Pedidos</TH><TH className="hidden text-right lg:table-cell">Total comprado</TH><TH className="hidden lg:table-cell">Último pedido</TH><TH className="text-right">Ações</TH></tr></THead>
              <TBody>
                {slice.map((c) => (
                  <TR key={c.id} className="cursor-pointer" onClick={() => navigate(`/clientes/${c.id}`)}>
                    <TD><span className="rounded-lg bg-acai-50 px-2 py-1 font-mono text-[13px] font-bold tracking-wider text-acai-800">{c.code}</span></TD>
                    <TD>
                      <Link to={`/clientes/${c.id}`} className="font-medium hover:text-acai-700" onClick={(e) => e.stopPropagation()}>{c.trade_name || c.name}</Link>
                      <div className="flex flex-wrap items-center gap-x-2 text-[12px] text-ink-muted">
                        {c.trade_name && <span>{c.name}</span>}
                        <span>{formatDocument(c.document) || (c.person_type === 'pf' ? 'Pessoa física' : 'Pessoa jurídica')}</span>
                        {!c.active && <Badge>Inativo</Badge>}
                        {c.overdue_amount > 0 ? <Badge tone="danger">{formatBRL(c.overdue_amount)} em atraso</Badge> : c.next_due_date && c.open_amount > 0 ? <DueBadge due={c.next_due_date} /> : null}
                      </div>
                    </TD>
                    <TD className="hidden md:table-cell">
                      <div>{c.contact_name ?? '—'}</div>
                      {(c.phone_mobile || c.phone_landline) && <a href={`tel:${(c.phone_mobile || c.phone_landline)!.replace(/\D/g, '')}`} onClick={(e) => e.stopPropagation()} className="inline-flex items-center gap-1 text-[12px] text-ink-muted hover:text-acai-700"><Phone className="h-3 w-3" />{c.phone_mobile || c.phone_landline}</a>}
                    </TD>
                    <TD className="hidden text-right tabular sm:table-cell">{c.orders_count}</TD>
                    <TD className="hidden text-right font-semibold tabular lg:table-cell">{formatBRL(c.total_spent)}</TD>
                    <TD className="hidden whitespace-nowrap text-ink-muted lg:table-cell">{c.last_order_at ? formatDate(c.last_order_at) : '—'}</TD>
                    <TD className="text-right">
                      <div className="inline-flex gap-1" onClick={(e) => e.stopPropagation()}>
                        {c.active && <Link to={`/vendas/nova?cliente=${c.id}`}><Button size="sm" variant="ghost" aria-label={`Lançar pedido para ${c.name}`}><ShoppingBag className="h-4 w-4" /><span className="hidden xl:inline">Pedido</span></Button></Link>}
                        <Button size="sm" variant="secondary" onClick={() => setEdit({ open: true, c })} aria-label={`Editar ${c.name}`}><Pencil className="h-4 w-4" /></Button>
                      </div>
                    </TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="clientes" />
          </>
        )}
      </Card>
      <CustomerFormDialog open={edit.open} customer={edit.c} onOpenChange={(open) => setEdit((e) => ({ ...e, open }))} />
    </>
  );
}
