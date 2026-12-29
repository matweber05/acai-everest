import { useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { toast } from 'sonner';
import { Briefcase, Pencil, Plus } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useRepresentatives, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDate } from '@/lib/format';
import { REP_STATUS_LABEL } from '@/lib/labels';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { ConfirmDialog } from '@/components/ui/confirm';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Segmented, Spinner } from '@/components/ui/misc';
import { Table, TBody, TD, TH, THead, TR } from '@/components/ui/table';
import type { Representative } from '@/types/db';
import { CommissionsSection } from '@/features/commissions/CommissionsPage';

const TONE = { active: 'success', pending: 'warning', inactive: 'neutral' } as const;

export default function RepresentativesPage() {
  const { storeId } = useStore();
  const [params, setParams] = useSearchParams();
  const section = params.has('aba') ? 'comissoes' : 'equipe';
  const { data = [], isLoading, error, refetch } = useRepresentatives(storeId);
  const [edit, setEdit] = useState<Representative | 'new' | null>(null);
  const [off, setOff] = useState<Representative | null>(null);
  const setActive = useRpc<Record<string, unknown>>('admin_set_representative_active');

  const toggle = (r: Representative, active: boolean) => setActive.mutateAsync({ p_store: storeId, p_id: r.id, p_active: active })
    .then(() => { toast.success(active ? 'Representante reativado' : 'Representante desativado'); setOff(null); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <>
      <PageHeader title="Representantes" description="Quem prospecta e atende clientes. Eles só enxergam os próprios leads e a própria carteira."
        actions={section === 'equipe' && <Button onClick={() => setEdit('new')}><Plus className="h-4 w-4" />Novo representante</Button>} />
      <Segmented ariaLabel="Área" className="mb-4" value={section} onChange={(v) => setParams(v === 'comissoes' ? { aba: 'geral' } : {}, { replace: true })}
        options={[{ value: 'equipe', label: 'Equipe' }, { value: 'comissoes', label: 'Comissões' }]} />
      {section === 'comissoes' ? <CommissionsSection /> : <Card>
        {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : data.length === 0 ? (
          <EmptyState icon={<Briefcase className="h-7 w-7" />} title="Nenhum representante cadastrado"
            action={<Button onClick={() => setEdit('new')}><Plus className="h-4 w-4" />Cadastrar representante</Button>} />
        ) : (
          <Table>
            <THead><tr><TH>Representante</TH><TH>Situação</TH><TH className="hidden text-right sm:table-cell">Leads abertos</TH><TH className="hidden text-right lg:table-cell">Convertidos</TH><TH className="text-right">Ações</TH></tr></THead>
            <TBody>
              {data.map((r) => (
                <TR key={r.id}>
                  <TD>
                    <div className="font-medium">{r.name}</div>
                    <div className="text-[12px] text-ink-muted">{r.email}{r.phone ? ` · ${r.phone}` : ''} · desde {formatDate(r.created_at)}</div>
                    <div className="mt-1 flex gap-3 text-[12.5px] font-medium text-acai-700">
                      <Link to={`/leads?rep=${r.id}`} className="hover:underline">Ver leads ({r.leads_count})</Link>
                      <Link to={`/clientes?rep=${r.id}`} className="hover:underline">Ver carteira</Link>
                    </div>
                  </TD>
                  <TD><Badge tone={TONE[r.status]}>{REP_STATUS_LABEL[r.status]}</Badge></TD>
                  <TD className="hidden text-right tabular sm:table-cell">{r.open_leads_count}</TD>
                  <TD className="hidden text-right tabular lg:table-cell">{r.converted_count}</TD>
                  <TD className="text-right">
                    <div className="inline-flex gap-1">
                      <Button size="sm" variant="secondary" onClick={() => setEdit(r)} aria-label={`Editar ${r.name}`}><Pencil className="h-4 w-4" /></Button>
                      {r.status === 'inactive'
                        ? <Button size="sm" variant="ghost" loading={setActive.isPending} onClick={() => toggle(r, true)}>Reativar</Button>
                        : <Button size="sm" variant="ghost" onClick={() => setOff(r)}>Desativar</Button>}
                    </div>
                  </TD>
                </TR>
              ))}
            </TBody>
          </Table>
        )}
      </Card>}
      {edit && <RepresentativeDialog storeId={storeId} rep={edit === 'new' ? null : edit} onClose={() => setEdit(null)} />}
      <ConfirmDialog open={!!off} onOpenChange={(o) => { if (!o) setOff(null); }} title={`Desativar ${off?.name ?? ''}?`}
        message="A pessoa perde o acesso. Os leads e clientes continuam vinculados a ela até você transferir." confirmLabel="Desativar"
        loading={setActive.isPending} onConfirm={() => { if (off) toggle(off, false); }} />
    </>
  );
}

function RepresentativeDialog({ storeId, rep, onClose }: { storeId: string; rep: Representative | null; onClose: () => void }) {
  const [form, setForm] = useState({ name: rep?.name ?? '', email: rep?.email ?? '', phone: rep?.phone ?? '' });
  const save = useRpc<Record<string, unknown>, string>('admin_save_representative');
  const set = (k: keyof typeof form) => (e: React.ChangeEvent<HTMLInputElement>) => setForm((f) => ({ ...f, [k]: e.target.value }));
  const onSave = () => save.mutateAsync({ p_store: storeId, p_id: rep?.id ?? null, p_name: form.name, p_email: form.email, p_phone: form.phone })
    .then(() => { toast.success(rep ? 'Representante atualizado' : 'Representante cadastrado', { description: rep ? undefined : 'Se a pessoa ainda não tem conta, peça para abrir o app e tocar em “Criar conta” com este e-mail.' }); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(o) => { if (!o && !save.isPending) onClose(); }} title={rep ? 'Editar representante' : 'Novo representante'} size="md"
      footer={<><Button variant="secondary" onClick={onClose} disabled={save.isPending}>Cancelar</Button><Button onClick={onSave} loading={save.isPending} disabled={form.name.trim().length < 2 || !form.email.includes('@')}>Salvar</Button></>}>
      <div className="space-y-3">
        <Field label="Nome" required>{(p) => <Input {...p} maxLength={160} value={form.name} onChange={set('name')} />}</Field>
        <Field label="E-mail" required hint={rep?.user_id ? 'Não pode mudar: a pessoa já criou a conta.' : 'É o e-mail de acesso.'}>{(p) => <Input {...p} type="email" disabled={!!rep?.user_id} value={form.email} onChange={set('email')} />}</Field>
        <Field label="Telefone">{(p) => <Input {...p} inputMode="tel" maxLength={30} value={form.phone} onChange={set('phone')} />}</Field>
      </div>
    </Dialog>
  );
}
