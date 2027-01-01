import { useEffect, useState } from 'react';
import { toast } from 'sonner';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { addDaysISO, formatBRL, parseDecimal, todayISO } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input, Switch } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { KIND_LABEL, PRIORITY, useIntelMetrics, useIntelSettings, type IntelSettings, type Preview } from './data';

export function MetricsTab({ storeId }: { storeId: string }) {
  const [from, setFrom] = useState(() => addDaysISO(todayISO(), -29));
  const [to, setTo] = useState(todayISO);
  const { data: m, isLoading, error } = useIntelMetrics(storeId, from, to);
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap gap-3">
        <Field label="De">{(p) => <Input {...p} type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} />}</Field>
        <Field label="Até">{(p) => <Input {...p} type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} />}</Field>
      </div>
      {error ? <ErrorState error={error} /> : isLoading || !m ? <Spinner /> : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-3">
            {[
              ['Alertas gerados', String(m.generated), 'no período'],
              [`Tratados com 1ª ação em até ${m.sla_days} dia(s)`, m.treated ? `${m.treated_on_time} de ${m.treated}` : '—', 'dos tratados'],
              ['Tempo médio até a 1ª ação', m.avg_hours_to_action == null ? '—' : `${String(m.avg_hours_to_action).replace('.', ',')} h`, ''],
              [`Alertas com venda nos ${m.attribution_days} dias seguintes`, m.generated ? `${Math.round(m.with_sale * 100 / m.generated)}%` : '—', m.generated ? `${m.with_sale} de ${m.generated}` : ''],
              ['Vendas após alerta tratado', m.treated_revenue == null ? '—' : formatBRL(m.treated_revenue), `até ${m.attribution_days} dias depois do tratamento`],
            ].map(([k, v, hint]) => (
              <Card key={k}><CardBody><div className="text-[12.5px] text-ink-muted">{k}</div><div className="mt-1 text-xl font-bold tabular text-acai-900">{v}</div><div className="text-[12px] text-ink-muted">{hint}</div></CardBody></Card>
            ))}
          </div>
          <p className="text-[12.5px] text-ink-muted">Venda após um alerta não significa venda causada por ele. Cada venda é contada uma única vez.</p>
          <div className="grid gap-4 lg:grid-cols-3">
            <Counts title="Gerados por tipo" rows={m.by_kind.map((k) => [KIND_LABEL[k.kind], k.count])} />
            <Counts title="Dispensados por motivo" rows={m.dismissed.map((d) => [d.reason, d.count])} />
            <Counts title="Abertos hoje por vendedor" rows={m.open_by_seller.map((s) => [s.name ?? 'Sem responsável', s.count])} />
          </div>
        </>
      )}
    </div>
  );
}

function Counts({ title, rows }: { title: string; rows: [string, number][] }) {
  return (
    <Card>
      <CardHeader title={title} />
      <CardBody>
        {rows.length === 0 ? <p className="text-sm text-ink-muted">Sem dados no período.</p> : (
          <ul className="divide-y divide-line">
            {rows.map(([k, n]) => <li key={k} className="flex justify-between gap-2 py-1.5 text-sm"><span>{k}</span><b className="tabular">{n}</b></li>)}
          </ul>
        )}
      </CardBody>
    </Card>
  );
}

type NumberKey = Exclude<keyof IntelSettings, 'enabled' | 'last_refresh_at'>;
const FIELDS: [NumberKey, string, string?][] = [
  ['inactivity_days', 'Sem comprar: alertar a partir de (dias)'],
  ['repurchase_min_intervals', 'Recompra: intervalos mínimos no histórico'],
  ['repurchase_window_days', 'Recompra: avisar quantos dias antes', 'Passado o mesmo número de dias da previsão, vira prioridade alta.'],
  ['period_days', 'Queda/aumento: tamanho do período (dias)'],
  ['drop_pct', 'Queda relevante: mais de (%)'],
  ['high_drop_pct', 'Queda acentuada (prioridade alta): a partir de (%)'],
  ['rise_pct', 'Aumento relevante: mais de (%)'],
  ['min_period_orders', 'Queda/aumento: compras mínimas no período de base', 'Anterior, na queda; atual, no aumento. O outro período precisa de ao menos 1.'],
  ['quote_wait_days', 'Orçamento: dias úteis sem resposta'],
  ['quote_high_amount', 'Orçamento relevante (prioridade alta): a partir de R$'],
  ['sla_days', 'Prazo para a primeira ação (dias)'],
  ['attribution_days', 'Janela para associar uma venda (dias)'],
];

export function SettingsTab({ storeId }: { storeId: string }) {
  const { data, isLoading, error } = useIntelSettings(storeId);
  const save = useRpc<Record<string, unknown>>('admin_intel_save_settings');
  const preview = useRpc<Record<string, unknown>, Preview>('admin_intel_preview');
  const [form, setForm] = useState<Record<string, string>>({});
  const [enabled, setEnabled] = useState(false);
  useEffect(() => {
    if (!data) return;
    setForm(Object.fromEntries(FIELDS.map(([k]) => [k, String(data[k]).replace('.', ',')])));
    setEnabled(data.enabled);
  }, [data]);

  if (error) return <ErrorState error={error} />;
  if (isLoading || !data) return <Spinner />;

  async function onSave() {
    const values = Object.fromEntries(FIELDS.map(([k]) => [k, parseDecimal(form[k])]));
    if (Object.values(values).some(Number.isNaN)) { toast.error('Preencha todos os limites com números.'); return; }
    try { await save.mutateAsync({ p_store: storeId, p_data: { ...values, enabled } }); toast.success('Regras salvas'); }
    catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <div className="space-y-4">
      <Card>
        <CardHeader title="Regras" description="Valores iniciais sugeridos. Ajuste conforme os dados reais da loja." />
        <CardBody className="space-y-4">
          <Switch checked={enabled} onChange={setEnabled} label="Atualização automática"
            description="Recalcula a cada venda, cancelamento ou devolução e na rotina diária. Nenhuma mensagem é enviada ao cliente." />
          <div className="grid gap-3 sm:grid-cols-2">
            {FIELDS.map(([k, label, hint]) => (
              <Field key={k} label={label} hint={hint}>{(p) => <Input {...p} inputMode="decimal" value={form[k] ?? ''} onChange={(e) => setForm((f) => ({ ...f, [k]: e.target.value }))} />}</Field>
            ))}
          </div>
          <div className="flex justify-end"><Button onClick={() => void onSave()} loading={save.isPending}>Salvar regras</Button></div>
        </CardBody>
      </Card>
      <Card>
        <CardHeader title="Simulação" description="O que as regras salvas apontariam hoje, sem gravar nada."
          action={<Button size="sm" variant="secondary" loading={preview.isPending}
            onClick={() => preview.mutateAsync({ p_store: storeId }).catch((e) => toast.error(errorMessage(e)))}>Simular</Button>} />
        <CardBody>
          {preview.data && (preview.data.total === 0 ? <p className="text-sm text-ink-muted">Nenhum alerta seria gerado.</p> : (
            <>
              <p className="mb-2 text-sm"><b>{preview.data.total}</b> alerta(s){preview.data.total > 100 && ' (mostrando os 100 primeiros)'}</p>
              <ul className="divide-y divide-line">
                {preview.data.rows.map((r, i) => (
                  <li key={i} className="py-2 text-sm">
                    <Badge tone={PRIORITY[r.priority].tone}>{PRIORITY[r.priority].label}</Badge> <b>{r.customer_name}</b> · {KIND_LABEL[r.kind]}
                    <div className="text-[12.5px] text-ink-muted">{r.reason}</div>
                  </li>
                ))}
              </ul>
            </>
          ))}
        </CardBody>
      </Card>
    </div>
  );
}
