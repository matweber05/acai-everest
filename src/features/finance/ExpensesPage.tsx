import { useEffect, useMemo, useState } from 'react';
import { Navigate } from 'react-router-dom';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { toast } from 'sonner';
import { Landmark, Pencil, Plus, Repeat, Trash2 } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useExpenses, useWrite } from '@/lib/api';
import { supabase } from '@/lib/supabase';
import { errorMessage } from '@/lib/errors';
import { EXPENSE_CATEGORY_LABEL } from '@/lib/labels';
import { formatBRL, formatDate, parseDecimal, todayISO } from '@/lib/format';
import { Card } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Dialog } from '@/components/ui/dialog';
import { ConfirmDialog } from '@/components/ui/confirm';
import { Field, Input, Select, Textarea } from '@/components/ui/form';
import { FinanceTabs } from './FinanceTabs';
import { EmptyState, ErrorState, PageHeader, SearchInput, Spinner } from '@/components/ui/misc';
import { Pagination, Table, TBody, TD, TH, THead, TR, usePagination } from '@/components/ui/table';
import type { Expense, ExpenseCategory } from '@/types/db';

const CATEGORIES = Object.keys(EXPENSE_CATEGORY_LABEL) as ExpenseCategory[];
const schema = z.object({
  description: z.string().trim().min(2, 'Informe a descrição').max(160),
  category: z.enum(CATEGORIES as [ExpenseCategory, ...ExpenseCategory[]]),
  amount: z.string().refine((v) => { const n = parseDecimal(v); return !Number.isNaN(n) && n > 0 && n < 1e9; }, 'Informe um valor maior que zero'),
  expense_date: z.string().min(1, 'Informe a data'),
  recurrence: z.enum(['none', 'monthly']),
  ends_on: z.string().optional(),
  notes: z.string().max(500).optional(),
}).refine((v) => !v.ends_on || v.recurrence === 'monthly', { path: ['ends_on'], message: 'Só despesas mensais têm data final' })
  .refine((v) => !v.ends_on || v.ends_on >= v.expense_date, { path: ['ends_on'], message: 'A data final não pode ser antes do início' });
type FormValues = z.infer<typeof schema>;

function ExpenseDialog({ open, onOpenChange, expense }: { open: boolean; onOpenChange: (v: boolean) => void; expense: Expense | null }) {
  const { storeId } = useStore();
  const save = useWrite((v: Record<string, unknown>) => expense
    ? supabase.from('expenses').update(v).eq('id', expense.id).select('id').single()
    : supabase.from('expenses').insert({ ...v, store_id: storeId }).select('id').single());
  const { register, handleSubmit, reset, watch, formState: { errors } } = useForm<FormValues>({ resolver: zodResolver(schema) });
  useEffect(() => {
    if (open) reset({
      description: expense?.description ?? '', category: expense?.category ?? 'other', amount: expense ? String(expense.amount).replace('.', ',') : '',
      expense_date: expense?.expense_date ?? todayISO(), recurrence: expense?.recurrence ?? 'none', ends_on: expense?.ends_on ?? '', notes: expense?.notes ?? '',
    });
  }, [open, expense, reset]);
  const recurring = watch('recurrence') === 'monthly';

  async function onSubmit(v: FormValues) {
    const payload = {
      description: v.description.trim(), category: v.category, amount: parseDecimal(v.amount), expense_date: v.expense_date,
      recurrence: v.recurrence, ends_on: v.recurrence === 'monthly' && v.ends_on ? v.ends_on : null, notes: v.notes?.trim() || null,
    };
    try { await save.mutateAsync(payload); toast.success(expense ? 'Despesa atualizada' : 'Despesa cadastrada'); onOpenChange(false); }
    catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open={open} onOpenChange={(v) => !save.isPending && onOpenChange(v)} title={expense ? 'Editar despesa' : 'Nova despesa'} size="md"
      footer={<><Button variant="secondary" onClick={() => onOpenChange(false)} disabled={save.isPending}>Cancelar</Button><Button loading={save.isPending} onClick={handleSubmit(onSubmit)}>Salvar</Button></>}>
      <form className="space-y-3" onSubmit={handleSubmit(onSubmit)} noValidate>
        <Field label="Descrição" required error={errors.description?.message}>{(a) => <Input {...a} autoFocus placeholder="Ex.: Aluguel da loja" {...register('description')} />}</Field>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Categoria" required>{(a) => <Select {...a} {...register('category')}>{CATEGORIES.map((c) => <option key={c} value={c}>{EXPENSE_CATEGORY_LABEL[c]}</option>)}</Select>}</Field>
          <Field label="Valor (R$)" required error={errors.amount?.message}>{(a) => <Input {...a} inputMode="decimal" placeholder="0,00" {...register('amount')} />}</Field>
          <Field label="Repetição">{(a) => <Select {...a} {...register('recurrence')}><option value="none">Avulsa (uma vez)</option><option value="monthly">Todo mês (despesa fixa)</option></Select>}</Field>
          <Field label={recurring ? 'Primeira cobrança' : 'Data'} required error={errors.expense_date?.message}>{(a) => <Input {...a} type="date" {...register('expense_date')} />}</Field>
        </div>
        {recurring && (
          <Field label="Última cobrança" hint="Deixe em branco se não tem prazo para acabar. A despesa se repete no mesmo dia de cada mês." error={errors.ends_on?.message}>
            {(a) => <Input {...a} type="date" {...register('ends_on')} />}
          </Field>
        )}
        <Field label="Observações">{(a) => <Textarea {...a} rows={2} placeholder="Opcional" {...register('notes')} />}</Field>
        <button type="submit" className="hidden" aria-hidden tabIndex={-1} />
      </form>
    </Dialog>
  );
}

/** Valor da despesa no mês corrente (fixas contam todo mês em que estão vigentes). */
function activeThisMonth(e: Expense, monthStart: string, monthEnd: string) {
  if (e.recurrence === 'none') return e.expense_date >= monthStart && e.expense_date <= monthEnd;
  return e.expense_date <= monthEnd && (!e.ends_on || e.ends_on >= monthStart);
}

export default function ExpensesPage() {
  const { storeId, isAdmin } = useStore();
  const { data = [], isLoading, error, refetch } = useExpenses(storeId, isAdmin);
  const [q, setQ] = useState('');
  const [cat, setCat] = useState('');
  const [edit, setEdit] = useState<{ open: boolean; e: Expense | null }>({ open: false, e: null });
  const [del, setDel] = useState<Expense | null>(null);
  const remove = useWrite((id: string) => supabase.from('expenses').delete().eq('id', id).select('id').single());

  const today = todayISO();
  const monthStart = `${today.slice(0, 8)}01`;
  // último dia do mês corrente
  const [y, m] = today.split('-').map(Number);
  const lastDay = `${today.slice(0, 8)}${String(new Date(Date.UTC(y, m, 0)).getUTCDate()).padStart(2, '0')}`;

  const rows = useMemo(() => data.filter((e) => (!cat || e.category === cat) && (!q || `${e.description} ${e.notes ?? ''}`.toLowerCase().includes(q.toLowerCase()))), [data, q, cat]);
  const { slice, page, pages, setPage, total } = usePagination(rows);
  const month = useMemo(() => data.filter((e) => activeThisMonth(e, monthStart, lastDay)).reduce((s, e) => s + Math.round(e.amount * 100), 0) / 100, [data, monthStart, lastDay]);
  const fixed = useMemo(() => data.filter((e) => e.recurrence === 'monthly' && activeThisMonth(e, monthStart, lastDay)).reduce((s, e) => s + Math.round(e.amount * 100), 0) / 100, [data, monthStart, lastDay]);

  if (!isAdmin) return <Navigate to="/" replace />;

  return (
    <>
      <PageHeader title="Financeiro" description="Despesas: custos da operação que não são mercadoria, como aluguel, salários, energia e impostos. Entram no lucro líquido."
        actions={<Button onClick={() => setEdit({ open: true, e: null })}><Plus className="h-4 w-4" />Nova despesa</Button>} />
      <FinanceTabs />
      <div className="mb-4 grid grid-cols-2 gap-3">
        <Card className="p-4"><p className="text-[12.5px] font-medium text-ink-muted">Despesas deste mês</p><p className="mt-1 text-[22px] font-bold tabular">{formatBRL(month)}</p></Card>
        <Card className="p-4"><p className="text-[12.5px] font-medium text-ink-muted">Fixas mensais ativas</p><p className="mt-1 text-[22px] font-bold tabular">{formatBRL(fixed)}</p></Card>
      </div>
      <Card>
        <div className="flex flex-col gap-2 border-b border-line p-4 sm:flex-row">
          <SearchInput className="flex-1" placeholder="Buscar despesa" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Buscar despesa" />
          <Select className="sm:w-56" value={cat} onChange={(e) => setCat(e.target.value)} aria-label="Categoria">
            <option value="">Todas as categorias</option>{CATEGORIES.map((c) => <option key={c} value={c}>{EXPENSE_CATEGORY_LABEL[c]}</option>)}
          </Select>
        </div>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : rows.length === 0 ? (
          <EmptyState icon={<Landmark className="h-7 w-7" />} title={data.length ? 'Nenhuma despesa encontrada' : 'Nenhuma despesa cadastrada'}
            description={data.length ? undefined : 'Cadastre aluguel, salários, energia e outros custos para ver o lucro líquido de verdade.'}
            action={!data.length ? <Button onClick={() => setEdit({ open: true, e: null })}><Plus className="h-4 w-4" />Cadastrar despesa</Button> : undefined} />
        ) : (
          <>
            <Table>
              <THead><tr><TH>Despesa</TH><TH className="hidden sm:table-cell">Categoria</TH><TH>Data</TH><TH className="text-right">Valor</TH><TH className="text-right">Ações</TH></tr></THead>
              <TBody>
                {slice.map((e) => (
                  <TR key={e.id}>
                    <TD><div className="font-medium">{e.description}</div>{e.notes && <div className="max-w-xs truncate text-[12px] text-ink-muted">{e.notes}</div>}</TD>
                    <TD className="hidden sm:table-cell">{EXPENSE_CATEGORY_LABEL[e.category]}</TD>
                    <TD>
                      {e.recurrence === 'monthly'
                        ? <div><Badge tone="info"><Repeat className="mr-1 inline h-3 w-3" />Todo mês</Badge><div className="mt-0.5 text-[12px] text-ink-muted">desde {formatDate(e.expense_date)}{e.ends_on ? ` até ${formatDate(e.ends_on)}` : ''}</div></div>
                        : formatDate(e.expense_date)}
                    </TD>
                    <TD className="text-right tabular font-semibold">{formatBRL(e.amount)}</TD>
                    <TD className="text-right">
                      <div className="inline-flex gap-1">
                        <Button size="sm" variant="secondary" onClick={() => setEdit({ open: true, e })} aria-label={`Editar ${e.description}`}><Pencil className="h-4 w-4" /></Button>
                        <Button size="sm" variant="ghost" onClick={() => setDel(e)} aria-label={`Excluir ${e.description}`}><Trash2 className="h-4 w-4 text-red-600" /></Button>
                      </div>
                    </TD>
                  </TR>
                ))}
              </TBody>
            </Table>
            <Pagination page={page} pages={pages} total={total} onPage={setPage} label="despesas" />
          </>
        )}
      </Card>
      <ExpenseDialog open={edit.open} expense={edit.e} onOpenChange={(open) => setEdit((s) => ({ ...s, open }))} />
      <ConfirmDialog open={!!del} onOpenChange={(v) => !v && setDel(null)} title="Excluir despesa?" loading={remove.isPending}
        message={del ? `"${del.description}" será removida${del.recurrence === 'monthly' ? ' de todos os meses, inclusive os passados' : ''}. Para parar uma despesa fixa mantendo o histórico, edite e informe a última cobrança.` : ''}
        confirmLabel="Excluir"
        onConfirm={async () => { try { await remove.mutateAsync(del!.id); toast.success('Despesa excluída'); setDel(null); } catch (e) { toast.error(errorMessage(e)); } }} />
    </>
  );
}
