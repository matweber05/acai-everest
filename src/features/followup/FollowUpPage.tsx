import { useState } from 'react';
import { Copy, FlaskConical, Pause, Pencil, Play, Plus, Repeat, Search, Archive } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useStore } from '@/contexts/AuthContext';
import { useRepresentatives, useWaOverview } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDateTime } from '@/lib/format';
import { supabase } from '@/lib/supabase';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Switch } from '@/components/ui/form';
import { EmptyState, ErrorState, PageHeader, Segmented, Spinner } from '@/components/ui/misc';
import { AutomationDialog } from './AutomationDialog';
import { AUTOMATION_STATUS, EXEC_STATUS, TRIGGER_LABEL, useFollowUp, useMetrics, type Automation, type ExecStatus, type FollowUpSettings } from './data';
import { EnrollDialog } from './EnrollDialog';
import { ExecutionList } from './ExecutionList';

type Tab = 'automacoes' | 'execucoes' | 'indicadores' | 'configuracao';
interface Simulated { label: string; phone: string | null; anchor_at: string; first_send: string | null }

export default function FollowUpPage() {
  const { storeId } = useStore();
  const qc = useQueryClient();
  const { data, isLoading, error, refetch } = useFollowUp(storeId);
  const { data: reps = [] } = useRepresentatives(storeId);
  const { data: wa } = useWaOverview(storeId);
  const [tab, setTab] = useState<Tab>('automacoes');
  const [editing, setEditing] = useState<Parameters<typeof AutomationDialog>[0]['automation'] | undefined>(undefined);
  const [testing, setTesting] = useState<Automation | null>(null);
  const [simulated, setSimulated] = useState<{ name: string; rows: Simulated[] } | null>(null);
  const [status, setStatus] = useState('');

  const call = async (fn: string, args: Record<string, unknown>, ok: string) => {
    const { error: e } = await supabase.rpc(fn, { p_store: storeId, ...args });
    if (e) { toast.error(errorMessage(e)); return false; }
    toast.success(ok);
    await qc.invalidateQueries({ queryKey: ['follow-up'] });
    return true;
  };
  const simulate = async (a: Automation) => {
    const { data: rows, error: e } = await supabase.rpc('admin_fu_simulate', { p_store: storeId, p_id: a.id });
    if (e) toast.error(errorMessage(e)); else setSimulated({ name: a.name, rows: rows as Simulated[] });
  };
  const executions = (data?.executions ?? []).filter((e) => !status || (status === 'attention' ? ['awaiting_approval', 'blocked', 'error'].includes(e.status) || (e.stop_reason === 'contato respondeu' && !e.result) : e.status === status));
  const attention = data?.executions.filter((e) => ['awaiting_approval', 'blocked', 'error'].includes(e.status)).length ?? 0;

  return (
    <>
      <PageHeader title="Follow-up" description={<span className="inline-flex flex-wrap items-center gap-2">Acompanhamento automático pelo WhatsApp.
        {data && <Badge tone={data.settings.sending_enabled ? 'success' : 'neutral'}>{data.settings.sending_enabled ? 'Envios ligados' : 'Envios desligados: nada é enviado'}</Badge>}</span>}
        actions={<Segmented ariaLabel="Seção" value={tab} onChange={setTab} options={[{ value: 'automacoes', label: 'Automações' }, { value: 'execucoes', label: `Execuções${attention ? ` (${attention})` : ''}` }, { value: 'indicadores', label: 'Indicadores' }, { value: 'configuracao', label: 'Configuração' }]} />} />
      {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading || !data ? <Spinner /> : tab === 'automacoes' ? (
        <div className="space-y-3">
          <div className="flex flex-wrap gap-2">
            <Button onClick={() => setEditing(null)}><Plus className="h-4 w-4" />Nova automação</Button>
            <Button variant="secondary" onClick={() => void call('admin_fu_seed', {}, 'Cadências sugeridas criadas como rascunho.')}>Criar cadências sugeridas</Button>
          </div>
          {!data.automations.length && <Card><EmptyState icon={<Repeat className="h-7 w-7" />} title="Nenhuma automação ainda" description="Comece pelas cadências sugeridas e ajuste textos e prazos." /></Card>}
          <ul className="space-y-3">
            {data.automations.map((a) => {
              const runs = data.executions.filter((e) => e.automation_id === a.id && !e.is_test);
              return (
                <li key={a.id}>
                  <Card>
                    <CardBody>
                      <div className="flex flex-wrap items-start justify-between gap-2">
                        <div>
                          <p className="text-[15px] font-semibold">{a.name}</p>
                          <p className="text-[12.5px] text-ink-muted">{TRIGGER_LABEL[a.trigger_kind]} · {a.steps.length} etapa(s): {a.steps.map((s) => `${s.delay_hours}h`).join(', ')} · atualizada em {formatDateTime(a.updated_at)}</p>
                          <p className="text-[12.5px] text-ink-muted">{runs.filter((e) => e.status === 'scheduled' || e.status === 'awaiting_approval').length} em andamento · {runs.length} no total{a.require_approval ? ' · exige aprovação' : ''}</p>
                        </div>
                        <Badge tone={AUTOMATION_STATUS[a.status].tone}>{AUTOMATION_STATUS[a.status].label}</Badge>
                      </div>
                      <div className="mt-3 flex flex-wrap gap-2">
                        {a.status !== 'archived' && <Button size="sm" variant="secondary" onClick={() => setEditing(a)}><Pencil className="h-4 w-4" />Editar</Button>}
                        {a.status === 'active' ? <Button size="sm" variant="secondary" onClick={() => void call('admin_fu_set_status', { p_id: a.id, p_status: 'paused' }, 'Automação pausada.')}><Pause className="h-4 w-4" />Pausar</Button>
                          : a.status !== 'archived' && <Button size="sm" onClick={() => void call('admin_fu_set_status', { p_id: a.id, p_status: 'active' }, 'Automação ativada.')}><Play className="h-4 w-4" />Ativar</Button>}
                        <Button size="sm" variant="ghost" onClick={() => setEditing({ ...a, id: undefined, name: `${a.name} (cópia)` })}><Copy className="h-4 w-4" />Duplicar</Button>
                        {a.status !== 'archived' && <>
                          <Button size="sm" variant="ghost" onClick={() => void simulate(a)}><Search className="h-4 w-4" />Simular</Button>
                          <Button size="sm" variant="ghost" onClick={() => setTesting(a)}><FlaskConical className="h-4 w-4" />Testar</Button>
                          <Button size="sm" variant="ghost" onClick={() => void call('admin_fu_set_status', { p_id: a.id, p_status: 'archived' }, 'Automação arquivada.')}><Archive className="h-4 w-4" />Arquivar</Button>
                        </>}
                      </div>
                    </CardBody>
                  </Card>
                </li>
              );
            })}
          </ul>
        </div>
      ) : tab === 'execucoes' ? (
        <Card>
          <div className="border-b border-line p-3">
            <Select className="sm:w-72" value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Situação">
              <option value="">Todas as situações</option>
              <option value="attention">Precisam de atenção</option>
              {(Object.keys(EXEC_STATUS) as ExecStatus[]).map((s) => <option key={s} value={s}>{EXEC_STATUS[s].label}</option>)}
            </Select>
          </div>
          <ExecutionList storeId={storeId} items={executions} reps={reps.filter((r) => r.status === 'active')} empty="Aguardando primeiras execuções." />
        </Card>
      ) : tab === 'indicadores' ? <Indicators storeId={storeId} /> : <Settings storeId={storeId} settings={data.settings} />}

      {editing !== undefined && <AutomationDialog storeId={storeId} automation={editing} onClose={() => setEditing(undefined)} />}
      {testing && <EnrollDialog storeId={storeId} automations={[testing]} conversations={(wa?.conversations ?? []).filter((c) => c.is_test).map((c) => ({ id: c.id, label: `${c.business_name || c.contact_name || 'Teste'} · +${c.wa_id}` }))} onClose={() => { setTesting(null); setTab('execucoes'); }} />}
      {simulated && (
        <Dialog open onOpenChange={(o) => { if (!o) setSimulated(null); }} title={`Simulação: ${simulated.name}`} description="Quem entraria com eventos dos últimos 30 dias. Nada é gravado nem enviado.">
          {!simulated.rows.length ? <p className="text-[13.5px] text-ink-muted">Nenhum contato atende ao gatilho agora.</p> : (
            <ul className="divide-y divide-line">{simulated.rows.map((r, i) => (
              <li key={i} className="py-2 text-[13.5px]"><strong>{r.label}</strong>{r.phone && ` · +${r.phone}`}<br /><span className="text-ink-muted">Evento em {formatDateTime(r.anchor_at)}{r.first_send && ` · primeira mensagem em ${formatDateTime(r.first_send)}`}</span></li>
            ))}</ul>
          )}
        </Dialog>
      )}
    </>
  );
}

const day = (d: Date) => new Intl.DateTimeFormat('en-CA').format(d);

function Indicators({ storeId }: { storeId: string }) {
  const [days, setDays] = useState(30);
  const { data: m, isLoading, error } = useMetrics(storeId, day(new Date(Date.now() - (days - 1) * 86_400_000)), day(new Date()));
  if (error) return <ErrorState error={error} />;
  if (isLoading || !m) return <Spinner />;
  const rate = m.delivered_contacts ? `${Math.min(100, Math.round((m.replies / m.delivered_contacts) * 100))}%` : 'Sem dados disponíveis';
  const items: [string, string | number][] = [['Agendados', m.scheduled], ['Enviados', m.sent], ['Entregues', m.delivered], ['Respostas', m.replies], ['Taxa de resposta', rate],
    ['Conversões', m.conversions], ['Vendas atribuídas', formatBRL(m.conversion_value)], ['Falhas e bloqueios', m.failures.reduce((t, f) => t + f.count, 0)], ['Pediram para parar', m.optouts]];
  return (
    <div className="space-y-3">
      <Select className="sm:w-56" value={days} onChange={(e) => setDays(Number(e.target.value))} aria-label="Período">
        <option value={7}>Últimos 7 dias</option><option value={30}>Últimos 30 dias</option><option value={90}>Últimos 90 dias</option>
      </Select>
      {!m.executions ? <Card><EmptyState icon={<Repeat className="h-7 w-7" />} title="Aguardando primeiras execuções" description="Os indicadores aparecem depois do primeiro follow-up real. Testes não contam." /></Card> : (
        <>
          <div className="grid grid-cols-2 gap-3 md:grid-cols-3">
            {items.map(([k, v]) => <Card key={k}><CardBody><p className="text-[12.5px] text-ink-muted">{k}</p><p className="mt-1 text-xl font-bold text-acai-900">{v}</p></CardBody></Card>)}
          </div>
          {m.failures.length > 0 && <Card><CardHeader title="Falhas por motivo" /><CardBody><ul className="text-[13.5px]">{m.failures.map((f) => <li key={f.reason} className="flex justify-between gap-3 py-1"><span>{f.reason}</span><strong>{f.count}</strong></li>)}</ul></CardBody></Card>}
          <p className="text-[12.5px] text-ink-muted">Resposta e conversão contam quando acontecem dentro do prazo de atribuição definido na configuração. Conversão é pedido aprovado ou venda registrada.</p>
        </>
      )}
    </div>
  );
}

const DAYS = ['Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'];

function Settings({ storeId, settings }: { storeId: string; settings: FollowUpSettings }) {
  const qc = useQueryClient();
  const [f, setF] = useState(settings);
  const [busy, setBusy] = useState(false);
  const set = (patch: Partial<FollowUpSettings>) => setF((x) => ({ ...x, ...patch }));
  const save = async () => {
    setBusy(true);
    const { error } = await supabase.rpc('admin_fu_save_settings', { p_store: storeId, p_data: f });
    setBusy(false);
    if (error) toast.error(errorMessage(error)); else { toast.success('Configuração salva.'); await qc.invalidateQueries({ queryKey: ['follow-up'] }); }
  };
  const num = (label: string, key: 'min_hours_between' | 'max_per_contact_30d' | 'attribution_days', hint?: string) => (
    <Field label={label} hint={hint}>{(p) => <Input {...p} type="number" min={1} value={f[key]} onChange={(e) => set({ [key]: Number(e.target.value) })} />}</Field>
  );
  return (
    <Card>
      <CardHeader title="Regras de envio" description="Valem para todas as automações desta loja." />
      <CardBody>
        <div className="max-w-xl space-y-4">
          <Switch checked={f.sending_enabled} onChange={(v) => set({ sending_enabled: v })} label="Enviar mensagens reais"
            description="Desligado, nada é enviado. Ao ligar, só entram eventos a partir desse momento." />
          <fieldset>
            <legend className="mb-1.5 text-[13px] font-medium">Dias de envio</legend>
            <div className="flex flex-wrap gap-1.5">
              {DAYS.map((label, i) => (
                <button key={label} type="button" aria-pressed={f.send_days.includes(i + 1)}
                  onClick={() => set({ send_days: f.send_days.includes(i + 1) ? f.send_days.filter((d) => d !== i + 1) : [...f.send_days, i + 1] })}
                  className={`rounded-lg border px-3 py-1.5 text-[13px] ${f.send_days.includes(i + 1) ? 'border-acai-600 bg-acai-600 text-white' : 'border-line bg-white text-ink-muted'}`}>{label}</button>
              ))}
            </div>
          </fieldset>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="Das">{(p) => <Input {...p} type="time" value={f.start_time.slice(0, 5)} onChange={(e) => set({ start_time: e.target.value })} />}</Field>
            <Field label="Até">{(p) => <Input {...p} type="time" value={f.end_time.slice(0, 5)} onChange={(e) => set({ end_time: e.target.value })} />}</Field>
            {num('Intervalo mínimo por contato (horas)', 'min_hours_between')}
            {num('Máximo por contato em 30 dias', 'max_per_contact_30d')}
            {num('Prazo de atribuição (dias)', 'attribution_days', 'Para contar resposta e venda')}
          </div>
          <Switch checked={f.reps_can_manage} onChange={(v) => set({ reps_can_manage: v })} label="Representantes podem aprovar, pausar e cancelar os próprios follow-ups" />
          <Button loading={busy} onClick={() => void save()}>Salvar</Button>
        </div>
      </CardBody>
    </Card>
  );
}
