import { useEffect, useState } from 'react';
import { Plus, RefreshCw, Trash2 } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useRepresentatives, useWaTemplates } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { LEAD_SEGMENT_LABEL, LEAD_STATUS_LABEL, PRODUCT_INTEREST_LABEL } from '@/lib/labels';
import { supabase } from '@/lib/supabase';
import { waAdmin } from '@/features/whatsapp/api';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Switch, Textarea } from '@/components/ui/form';
import { TRIGGER_HINT, TRIGGER_LABEL, VARIABLES, type Automation, type Step, type Trigger } from './data';

const EXAMPLE: Record<string, string> = { nome: 'Carla', empresa: 'Lanches da Carla', nome_vendedor: 'Matheus', produto_interesse: 'açaí e sorvetes' };
const fill = (t: string) => t.replace(/\{\{\s*([a-z_]+)\s*\}\}/g, (all, k) => EXAMPLE[k] ?? all);
const emptyStep = (): Step => ({ delay_hours: 24, at_time: null, message: '', template_name: null, template_language: null, variables: {} });
type Draft = Pick<Automation, 'name' | 'trigger_kind' | 'filters' | 'fallbacks' | 'require_approval' | 'pause_on_manual' | 'steps'> & { id?: string };

export function AutomationDialog({ storeId, automation, onClose }: { storeId: string; automation: Automation | Draft | null; onClose: () => void }) {
  const qc = useQueryClient();
  const [form, setForm] = useState<Draft>(automation ?? { name: '', trigger_kind: 'quote_sent', filters: {}, fallbacks: { nome: 'tudo bem', nome_vendedor: 'a equipe SAVIA' },
    require_approval: true, pause_on_manual: true, steps: [emptyStep()] });
  const { data: templates = [] } = useWaTemplates(storeId);
  const { data: reps = [] } = useRepresentatives(storeId);
  const [busy, setBusy] = useState(false);
  const [syncError, setSyncError] = useState<string | null>(null);
  const usable = templates.filter((t) => t.supported);
  const sync = async () => {
    try { await waAdmin({ action: 'templates', store_id: storeId }); setSyncError(null); await qc.invalidateQueries({ queryKey: ['wa-templates'] }); }
    catch (e) { setSyncError(errorMessage(e)); }
  };
  useEffect(() => { void sync(); }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const set = (patch: Partial<Draft>) => setForm((f) => ({ ...f, ...patch }));
  const setStep = (i: number, patch: Partial<Step>) => setForm((f) => ({ ...f, steps: f.steps.map((s, x) => (x === i ? { ...s, ...patch } : s)) }));
  const setFilter = (k: string, v: string) => set({ filters: { ...form.filters, [k]: v } });

  const save = async () => {
    setBusy(true);
    const { error } = await supabase.rpc('admin_fu_save', { p_store: storeId, p_data: form });
    setBusy(false);
    if (error) { toast.error(errorMessage(error)); return; }
    toast.success('Automação salva.');
    await qc.invalidateQueries({ queryKey: ['follow-up'] });
    onClose();
  };

  return (
    <Dialog open onOpenChange={(o) => { if (!o) onClose(); }} size="lg" title={form.id ? 'Editar automação' : 'Nova automação'}
      footer={<><Button variant="secondary" onClick={onClose}>Cancelar</Button><Button loading={busy} disabled={form.name.trim().length < 2} onClick={() => void save()}>Salvar</Button></>}>
      <div className="space-y-5">
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Nome" required>{(p) => <Input {...p} value={form.name} maxLength={80} onChange={(e) => set({ name: e.target.value })} />}</Field>
          <Field label="Gatilho" hint={TRIGGER_HINT[form.trigger_kind]}>
            {(p) => <Select {...p} value={form.trigger_kind} onChange={(e) => set({ trigger_kind: e.target.value as Trigger })}>
              {Object.entries(TRIGGER_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </Select>}
          </Field>
        </div>

        <fieldset className="grid gap-3 sm:grid-cols-2">
          <legend className="mb-2 text-sm font-semibold">Filtros (opcionais)</legend>
          <Field label="Segmento">{(p) => <Select {...p} value={form.filters.segment ?? ''} onChange={(e) => setFilter('segment', e.target.value)}><option value="">Todos</option>{Object.entries(LEAD_SEGMENT_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select>}</Field>
          <Field label="Cidade">{(p) => <Input {...p} value={form.filters.city ?? ''} onChange={(e) => setFilter('city', e.target.value)} placeholder="Todas" />}</Field>
          <Field label="Produto de interesse">{(p) => <Select {...p} value={form.filters.product ?? ''} onChange={(e) => setFilter('product', e.target.value)}><option value="">Todos</option>{Object.entries(PRODUCT_INTEREST_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select>}</Field>
          <Field label="Estágio do lead">{(p) => <Select {...p} value={form.filters.stage ?? ''} onChange={(e) => setFilter('stage', e.target.value)}><option value="">Todos</option>{Object.entries(LEAD_STATUS_LABEL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select>}</Field>
          <Field label="Vendedor">{(p) => <Select {...p} value={form.filters.representative_id ?? ''} onChange={(e) => setFilter('representative_id', e.target.value)}><option value="">Todos</option>{reps.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</Select>}</Field>
        </fieldset>

        <div className="space-y-3">
          <div className="flex items-center justify-between gap-2">
            <h3 className="text-sm font-semibold">Etapas</h3>
            <Button size="sm" variant="ghost" onClick={() => void sync()}><RefreshCw className="h-4 w-4" />Atualizar modelos</Button>
          </div>
          {syncError && <p className="text-[12.5px] text-red-600">{syncError}</p>}
          {!usable.length && <p className="rounded-xl bg-amber-50 p-3 text-[13px] text-amber-900">Nenhum modelo aprovado pela Meta. Fora da janela de 24h a mensagem será bloqueada até haver um.</p>}
          {form.steps.map((s, i) => {
            const key = s.template_name ? `${s.template_name}|${s.template_language}` : '';
            const template = usable.find((t) => `${t.name}|${t.language}` === key);
            const setVar = (component: 'header' | 'body', index: number, v: string) => {
              const list = [...(s.variables[component] ?? [])];
              list[index] = v;
              setStep(i, { variables: { ...s.variables, [component]: list } });
            };
            return (
              <div key={i} className="space-y-3 rounded-xl border border-line p-3" role="group" aria-label={`Etapa ${i + 1}`}>
                <div className="flex items-center justify-between">
                  <p className="text-[13.5px] font-semibold">Etapa {i + 1}</p>
                  {form.steps.length > 1 && <Button size="sm" variant="ghost" aria-label={`Remover etapa ${i + 1}`} onClick={() => set({ steps: form.steps.filter((_, x) => x !== i) })}><Trash2 className="h-4 w-4" /></Button>}
                </div>
                <div className="grid gap-3 sm:grid-cols-2">
                  <Field label="Esperar (horas)" hint={i === 0 ? 'Depois do gatilho' : 'Depois da etapa anterior'}>
                    {(p) => <Input {...p} type="number" min={0} max={8760} value={s.delay_hours} onChange={(e) => setStep(i, { delay_hours: Math.max(0, Number(e.target.value)) })} />}
                  </Field>
                  <Field label="Horário (opcional)">{(p) => <Input {...p} type="time" value={s.at_time?.slice(0, 5) ?? ''} onChange={(e) => setStep(i, { at_time: e.target.value || null })} />}</Field>
                </div>
                <Field label="Modelo aprovado (janela de 24h fechada)">
                  {(p) => <Select {...p} value={key} onChange={(e) => {
                    const t = usable.find((x) => `${x.name}|${x.language}` === e.target.value);
                    setStep(i, { template_name: t?.name ?? null, template_language: t?.language ?? null, variables: {} });
                  }}>
                    <option value="">Sem modelo</option>
                    {s.template_name && !template && <option value={key}>{s.template_name} (não aprovado)</option>}
                    {usable.map((t) => <option key={`${t.name}|${t.language}`} value={`${t.name}|${t.language}`}>{t.name} ({t.language})</option>)}
                  </Select>}
                </Field>
                {s.template_name && !template && <p className="text-[12.5px] text-red-600">Este modelo não está aprovado.</p>}
                {template && (
                  <>
                    <p className="whitespace-pre-wrap rounded-lg bg-surface px-3 py-2 text-[12.5px]">{template.body}</p>
                    <div className="grid gap-3 sm:grid-cols-2">
                      {template.variables.map((v) => {
                        const index = template.variables.filter((x) => x.component === v.component).indexOf(v);
                        return (
                          <Field key={`${v.component}:${v.key}`} label={`Variável {{${v.key}}}${v.component === 'header' ? ' (título)' : ''}`}>
                            {(p) => <Select {...p} value={s.variables[v.component]?.[index] ?? ''} onChange={(e) => setVar(v.component, index, e.target.value)}>
                              <option value="">Escolha</option>
                              {VARIABLES.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                            </Select>}
                          </Field>
                        );
                      })}
                    </div>
                  </>
                )}
                <Field label="Texto livre (usado se o contato falou nas últimas 24h)" hint={`Variáveis: ${VARIABLES.map(([v]) => `{{${v}}}`).join(' ')}`}>
                  {(p) => <Textarea {...p} rows={3} maxLength={1000} value={s.message ?? ''} onChange={(e) => setStep(i, { message: e.target.value })} />}
                </Field>
                {s.message && <p className="whitespace-pre-wrap rounded-lg bg-[#d9fdd3] px-3 py-2 text-[12.5px]" aria-label="Prévia">{fill(s.message)}</p>}
              </div>
            );
          })}
          {form.steps.length < 10 && <Button variant="secondary" size="sm" onClick={() => set({ steps: [...form.steps, emptyStep()] })}><Plus className="h-4 w-4" />Adicionar etapa</Button>}
        </div>

        <fieldset className="grid gap-3 sm:grid-cols-2">
          <legend className="mb-2 text-sm font-semibold">Se faltar o dado, usar</legend>
          {VARIABLES.map(([v, label]) => (
            <Field key={v} label={label} hint={form.fallbacks[v] ? undefined : 'Vazio: o envio é bloqueado.'}>
              {(p) => <Input {...p} value={form.fallbacks[v] ?? ''} maxLength={60} onChange={(e) => set({ fallbacks: { ...form.fallbacks, [v]: e.target.value } })} />}
            </Field>
          ))}
        </fieldset>

        <div className="space-y-3">
          <Switch checked={form.require_approval} onChange={(v) => set({ require_approval: v })} label="Exigir aprovação antes de cada envio" description="O vendedor responsável ou um administrador aprova." />
          <Switch checked={form.pause_on_manual} onChange={(v) => set({ pause_on_manual: v })} label="Pausar quando a equipe escrever para o contato" />
          <p className="text-[12.5px] text-ink-muted">Sempre: resposta pausa, compra encerra e pedido para parar cancela. Sem resposta, a cadência termina na última etapa.</p>
        </div>
      </div>
    </Dialog>
  );
}
