import { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { toast } from 'sonner';
import { Check, ExternalLink } from 'lucide-react';
import { useAuth } from '@/contexts/AuthContext';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatBRL, formatDate, formatDateTime, formatPct, formatQty, todayISO } from '@/lib/format';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Textarea } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';
import { StartConversationButton } from '@/features/whatsapp/StartConversationButton';
import { EVENT_LABEL, KIND_LABEL, PRIORITY, QUOTE_STATUS, STATUS_LABEL, useIntelFn, useOpportunity, type Action, type Opportunity } from './data';
import { QuoteList } from './QuoteList';

const signed = (v: number | null | undefined) => (v == null ? '—' : `${v > 0 ? '+' : ''}${formatPct(v)}`);

/** Os números que levaram ao alerta. */
export function EvidenceView({ o }: { o: Opportunity }) {
  const e = o.evidence;
  if (e.current && e.previous) {
    const range = (p: { from: string; to: string }) => `${formatDate(p.from)} a ${formatDate(p.to)}`;
    const rows: [string, string, string, string][] = [
      ['Valor', formatBRL(e.previous.value), formatBRL(e.current.value), signed(e.value_pct)],
      ['Compras', String(e.previous.orders), String(e.current.orders), signed(e.orders_pct)],
      ...(e.quantities ?? []).map((q): [string, string, string, string] =>
        [`Quantidade (${q.unit})`, formatQty(q.previous), formatQty(q.current), q.previous > 0 ? signed(Math.round((q.current - q.previous) * 1000 / q.previous) / 10) : '—']),
    ];
    return (
      <div className="overflow-x-auto">
        <table className="w-full text-sm">
          <thead>
            <tr className="text-left text-[12px] text-ink-muted">
              <th className="py-1 font-medium" />
              <th className="px-2 py-1 font-medium">Anterior<br />{range(e.previous)}</th>
              <th className="px-2 py-1 font-medium">Atual<br />{range(e.current)}</th>
              <th className="py-1 text-right font-medium">Variação</th>
            </tr>
          </thead>
          <tbody className="tabular">
            {rows.map(([k, a, b, v]) => <tr key={k} className="border-t border-line"><td className="py-1.5">{k}</td><td className="px-2">{a}</td><td className="px-2">{b}</td><td className="text-right">{v}</td></tr>)}
          </tbody>
        </table>
      </div>
    );
  }
  const items: [string, string][] = o.kind === 'quote'
    ? [['Valor', formatBRL(e.amount)], ['Enviado em', formatDate(e.sent_on)], ['Dias úteis sem resposta', `${e.business_days} (prazo: ${e.limit_days})`],
       ['Situação', QUOTE_STATUS.open.label], ['Válido até', e.valid_until ? formatDate(e.valid_until) : 'Sem validade']]
    : [['Última compra', formatDate(e.last_purchase_on)], ['Dias sem comprar', String(e.days_since)],
       ...(o.kind === 'repurchase'
         ? [['Intervalo habitual (mediana)', `${e.median_days} dias`], ['Intervalos considerados', String(e.intervals)], ['Previsão de recompra', formatDate(e.expected_on)]] as [string, string][]
         : [['Limite da regra', `${e.limit_days} dias`]] as [string, string][])];
  return (
    <dl className="grid grid-cols-2 gap-3 sm:grid-cols-3">
      {items.map(([k, v]) => <div key={k}><dt className="text-[12px] text-ink-muted">{k}</dt><dd className="text-sm font-semibold tabular">{v}</dd></div>)}
    </dl>
  );
}

type Form = 'contact' | 'task' | 'treat' | 'dismiss';
const FORMS: Record<Form, { button: string; label: string; confirm: string }> = {
  contact: { button: 'Registrar contato', label: 'Como foi o contato?', confirm: 'Registrar' },
  task: { button: 'Criar tarefa', label: 'O que fazer?', confirm: 'Criar tarefa' },
  treat: { button: 'Marcar como tratado', label: 'Observação (opcional)', confirm: 'Marcar como tratado' },
  dismiss: { button: 'Dispensar', label: 'Motivo para dispensar', confirm: 'Dispensar' },
};

export function OpportunityDialog({ storeId, id, onClose }: { storeId: string; id: string; onClose: () => void }) {
  const { role, isAdmin } = useAuth();
  const isRep = role === 'representative';
  const navigate = useNavigate();
  const { data: o, isLoading, error } = useOpportunity(storeId, id);
  const act = useRpc<Record<string, unknown>>(useIntelFn()('act'));
  const [form, setForm] = useState<Form | null>(null);
  const [note, setNote] = useState('');
  const [due, setDue] = useState(todayISO());
  const open = !!o && ['new', 'viewed', 'in_progress'].includes(o.status);

  async function run(action: Action, done: string) {
    try {
      await act.mutateAsync({ p_store: storeId, p_id: id, p_action: action, p_data: { note, due_on: action === 'task' ? due : null } });
      toast.success(done);
      setForm(null); setNote('');
      if (action === 'treat' || action === 'dismiss') onClose();
    } catch (e) { toast.error(errorMessage(e)); }
  }

  return (
    <Dialog open onOpenChange={(v) => { if (!v) onClose(); }} size="lg" title={o ? o.customer_name : 'Oportunidade'}
      description={o && [`#${o.customer_code}`, o.contact_name, o.representative_name ? `responsável: ${o.representative_name}` : 'sem responsável'].filter(Boolean).join(' · ')}>
      {error ? <ErrorState error={error} /> : isLoading || !o ? <Spinner /> : (
        <div className="space-y-5">
          <div>
            <div className="mb-2 flex flex-wrap items-center gap-2">
              <Badge tone={PRIORITY[o.priority].tone}>{PRIORITY[o.priority].label}</Badge>
              <Badge tone="acai">{KIND_LABEL[o.kind]}</Badge>
              <Badge>{STATUS_LABEL[o.status]}</Badge>
              {o.opted_out && <Badge tone="danger">Pediu para não receber mensagens</Badge>}
            </div>
            <p className="text-[15px] font-medium">{o.reason}</p>
            {o.dismiss_reason && <p className="mt-1 text-sm text-ink-muted">Motivo da dispensa: {o.dismiss_reason}</p>}
          </div>
          <EvidenceView o={o} />

          {o.next_action_on && open && (
            <div className="flex items-center justify-between gap-3 rounded-xl bg-mango-100 px-3 py-2 text-sm">
              <span><b>Tarefa para {formatDate(o.next_action_on)}:</b> {o.next_action_note}</span>
              <Button size="sm" variant="secondary" loading={act.isPending} onClick={() => void run('task_done', 'Tarefa concluída')}><Check className="h-4 w-4" />Concluir</Button>
            </div>
          )}

          <div className="flex flex-wrap gap-2">
            <Button size="sm" variant="secondary" onClick={() => navigate(isRep ? `/carteira?cliente=${o.customer_id}` : `/clientes/${o.customer_id}`)}>
              <ExternalLink className="h-4 w-4" />Abrir cliente
            </Button>
            {(isAdmin || isRep) && <StartConversationButton storeId={storeId}
              initial={{ phone: (o.phone ?? '').replace(/\D/g, ''), name: o.contact_name ?? o.customer_name, company: o.customer_name, customerId: o.customer_id }} />}
            {open && o.status !== 'in_progress' && <Button size="sm" variant="secondary" loading={act.isPending} onClick={() => void run('start', 'Em andamento')}>Iniciar atendimento</Button>}
            {open && (Object.keys(FORMS) as Form[]).map((f) => (
              <Button key={f} size="sm" variant={form === f ? 'primary' : 'secondary'} onClick={() => { setForm(form === f ? null : f); setNote(''); }}>{FORMS[f].button}</Button>
            ))}
          </div>

          {open && form && (
            <div className="space-y-3 rounded-xl border border-line p-3">
              {form === 'task' && <Field label="Para quando?">{(p) => <Input {...p} type="date" min={todayISO()} value={due} onChange={(e) => setDue(e.target.value)} />}</Field>}
              <Field label={FORMS[form].label}>{(p) => <Textarea {...p} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />}</Field>
              <div className="flex justify-end">
                <Button size="sm" loading={act.isPending}
                  onClick={() => void run(form, { contact: 'Contato registrado', task: 'Tarefa criada', treat: 'Marcado como tratado', dismiss: 'Alerta dispensado' }[form])}>
                  {FORMS[form].confirm}
                </Button>
              </div>
            </div>
          )}

          {o.quotes.length > 0 && <section><h3 className="text-sm font-semibold">Orçamentos</h3><QuoteList storeId={storeId} quotes={o.quotes} /></section>}

          <section>
            <h3 className="mb-1 text-sm font-semibold">Últimas vendas</h3>
            {o.sales.length === 0 ? <p className="text-sm text-ink-muted">Nenhuma venda registrada.</p> : (
              <ul className="divide-y divide-line">
                {o.sales.map((s) => (
                  <li key={s.id} className="flex justify-between gap-2 py-1.5 text-sm">
                    <span>#{s.number} · {formatDate(s.sold_at)}{s.status !== 'confirmed' && ' · cancelada'}</span>
                    <b className={`tabular ${s.status !== 'confirmed' ? 'text-ink-soft line-through' : ''}`}>{formatBRL(s.total)}</b>
                  </li>
                ))}
              </ul>
            )}
          </section>

          <section>
            <h3 className="mb-1 text-sm font-semibold">Histórico deste alerta</h3>
            <ul className="space-y-1.5">
              {o.events.map((e) => (
                <li key={e.id} className="text-[12.5px]">
                  <b>{EVENT_LABEL[e.action] ?? e.action}</b> · {e.user_name ?? 'Sistema'} · {formatDateTime(e.created_at)}
                  {e.note && <div className="text-ink-muted">{e.note}</div>}
                </li>
              ))}
            </ul>
          </section>
        </div>
      )}
    </Dialog>
  );
}
