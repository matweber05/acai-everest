import { useState } from 'react';
import { toast } from 'sonner';
import { useStore } from '@/contexts/AuthContext';
import { useRepresentatives, useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDate, formatPct, parseDecimal, todayISO } from '@/lib/format';
import { numToInput } from '@/lib/validation';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input, Select, Switch } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { usePolicies, type CommissionPolicy } from './data';

const summary = (p: CommissionPolicy) => p.inherit ? 'Segue a política da loja'
  : !p.enabled ? 'Comissão desligada'
  : `${formatPct(p.first_purchase_rate)} primeira compra · ${formatPct(p.recurring_rate)} recompra · ${formatPct(p.reactivation_rate)} reativação · ${p.inactive_days} dias`;

export function RulesTab() {
  const { storeId } = useStore();
  const { data: policies, error, refetch } = usePolicies(storeId);
  const { data: reps = [] } = useRepresentatives(storeId);
  const [rep, setRep] = useState('');
  if (error) return <Card><ErrorState error={error} onRetry={() => refetch()} /></Card>;
  if (!policies) return <Spinner />;

  const now = new Date().toISOString();
  const current = (id: string | null) => policies.find((p) => p.representative_id === id && Date.parse(p.effective_from) <= Date.parse(now));
  const store = current(null) ?? policies.filter((p) => !p.representative_id).slice(-1)[0];
  const own = rep ? current(rep) : undefined;
  const shown = rep ? (own && !own.inherit ? own : store) : store;
  const repName = (id: string | null) => (id ? reps.find((r) => r.id === id)?.name ?? 'Representante' : 'Loja');

  return (
    <div className="grid gap-4 lg:grid-cols-2">
      <Card className="h-fit">
        <CardHeader title="Percentuais" description="Valem para vendas registradas a partir da vigência. Comissões já calculadas não mudam." />
        <CardBody className="space-y-3">
          <Field label="Aplicar a">{(a) => <Select {...a} value={rep} onChange={(e) => setRep(e.target.value)}><option value="">Toda a loja (padrão)</option>{reps.map((r) => <option key={r.id} value={r.id}>Exceção: {r.name}</option>)}</Select>}</Field>
          <PolicyForm key={`${rep}:${shown.id}`} rep={rep || null} base={shown} hasException={!!own && !own.inherit} />
        </CardBody>
      </Card>
      <Card className="h-fit">
        <CardHeader title="Histórico de versões" />
        <CardBody>
          <ul className="divide-y divide-line text-sm">
            {policies.slice(0, 30).map((p) => (
              <li key={p.id} className="py-2 first:pt-0">
                <div className="font-medium">{repName(p.representative_id)} <span className="font-normal text-ink-muted">· a partir de {formatDate(p.effective_from)}</span></div>
                <div className="text-[12.5px] text-ink-muted">{summary(p)}</div>
              </li>
            ))}
          </ul>
        </CardBody>
      </Card>
    </div>
  );
}

function PolicyForm({ rep, base, hasException }: { rep: string | null; base: CommissionPolicy; hasException: boolean }) {
  const { storeId } = useStore();
  const save = useRpc<Record<string, unknown>>('admin_save_commission_policy');
  const [v, setV] = useState(() => ({
    first: numToInput(base.first_purchase_rate, 2), recurring: numToInput(base.recurring_rate, 2), reactivation: numToInput(base.reactivation_rate, 2),
    days: String(base.inactive_days), enabled: base.enabled, from: todayISO(),
  }));
  const rates = [parseDecimal(v.first), parseDecimal(v.recurring), parseDecimal(v.reactivation)];
  const days = Number(v.days);
  const valid = rates.every((r) => r >= 0 && r <= 100) && Number.isInteger(days) && days >= 1 && days <= 3650;

  async function submit(data: Record<string, unknown>, done: string) {
    try { await save.mutateAsync({ p_store: storeId, p_data: data, p_representative: rep }); toast.success(done); }
    catch (e) { toast.error(errorMessage(e)); }
  }
  const rate = (label: string, k: 'first' | 'recurring' | 'reactivation') => (
    <Field label={label}>{(a) => <Input {...a} inputMode="decimal" value={v[k]} onChange={(e) => setV({ ...v, [k]: e.target.value })} />}</Field>
  );

  return (
    <>
      <div className="grid gap-3 sm:grid-cols-3">{rate('Primeira compra (%)', 'first')}{rate('Recompra (%)', 'recurring')}{rate('Reativação (%)', 'reactivation')}</div>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label="Dias sem comprar para reativação">{(a) => <Input {...a} inputMode="numeric" value={v.days} onChange={(e) => setV({ ...v, days: e.target.value })} />}</Field>
        <Field label="Vigência a partir de">{(a) => <Input {...a} type="date" min={todayISO()} value={v.from} onChange={(e) => setV({ ...v, from: e.target.value })} />}</Field>
      </div>
      <Switch checked={v.enabled} onChange={(enabled) => setV({ ...v, enabled })} label="Gerar comissão" description="Desligado, as próximas vendas não geram comissão." />
      <p className="text-[12.5px] text-ink-muted">Base de cálculo: lucro bruto recebido.</p>
      <div className="flex flex-wrap gap-2">
        <Button loading={save.isPending} disabled={!valid} onClick={() => submit({
          first_purchase_rate: rates[0], recurring_rate: rates[1], reactivation_rate: rates[2], inactive_days: days, enabled: v.enabled,
          // hoje = vale já; data futura = a partir da meia-noite dela
          effective_from: v.from > todayISO() ? new Date(`${v.from}T00:00:00`).toISOString() : null,
        }, 'Regras salvas')}>{rep ? 'Salvar exceção' : 'Salvar regras da loja'}</Button>
        {hasException && <Button variant="secondary" loading={save.isPending} onClick={() => submit({ inherit: true }, 'Voltou a seguir a loja')}>Remover exceção</Button>}
      </div>
    </>
  );
}
