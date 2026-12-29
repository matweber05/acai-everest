import { useState } from 'react';
import { CheckCircle2, XCircle } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDateTime } from '@/lib/format';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input, Switch, Textarea } from '@/components/ui/form';
import type { WaSettings } from '@/types/db';
import { waAdmin } from './api';
import { SiteLeadCard } from './SiteLeadCard';

interface CheckResult { ok: boolean; checks: { label: string; ok: boolean; detail?: string }[] }

export function ConnectionTab({ storeId, settings }: { storeId: string; settings: WaSettings }) {
  const qc = useQueryClient();
  const save = useRpc<Record<string, unknown>>('admin_wa_save_settings');
  const [form, setForm] = useState({ ...settings, privacy_policy_url: settings.privacy_policy_url ?? '', coverage: settings.coverage_areas.join('\n') });
  const [checking, setChecking] = useState(false);
  const [result, setResult] = useState<CheckResult | null>(null);
  const webhookUrl = `${import.meta.env.VITE_SUPABASE_URL}/functions/v1/whatsapp-webhook`;

  const onSave = () => save.mutateAsync({ p_store: storeId, p_data: {
    enabled: form.enabled, company_name: form.company_name, privacy_policy_url: form.privacy_policy_url,
    privacy_notice_version: form.privacy_notice_version, session_timeout_hours: form.session_timeout_hours,
    coverage_areas: form.coverage.split(/[\n,;]+/).map((x) => x.trim()).filter(Boolean),
  } }).then(() => toast.success('Configuração salva.')).catch((e) => toast.error(errorMessage(e)));

  const onCheck = async () => {
    setChecking(true);
    try { setResult(await waAdmin<CheckResult>({ action: 'check', store_id: storeId })); await qc.invalidateQueries(); }
    catch (e) { toast.error(errorMessage(e)); } finally { setChecking(false); }
  };

  return (
    <div className="grid gap-4 lg:grid-cols-2">
      <Card>
        <CardHeader title="Conexão com a Meta" description="Os tokens ficam só nos segredos do servidor e nunca aparecem aqui." />
        <CardBody className="space-y-3 text-sm">
          <p><span className="text-ink-muted">Endereço do webhook:</span> <span className="break-all font-medium">{webhookUrl}</span></p>
          <dl className="space-y-1 text-[13px] text-ink-muted">
            <div>Última verificação: {settings.last_check_at ? `${formatDateTime(settings.last_check_at)} — ${settings.last_check_detail}` : 'nunca'}</div>
            <div>Último evento recebido: {settings.last_webhook_at ? formatDateTime(settings.last_webhook_at) : 'nenhum'}</div>
            <div>Último erro: {settings.last_error_at ? `${formatDateTime(settings.last_error_at)} — ${settings.last_error}` : 'nenhum'}</div>
          </dl>
          <Button variant="secondary" onClick={onCheck} loading={checking}>Verificar conexão</Button>
          {result && (
            <ul className="space-y-1.5">
              {result.checks.map((c) => (
                <li key={c.label} className="flex items-start gap-2">
                  {c.ok ? <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-leaf-600" aria-label="ok" /> : <XCircle className="mt-0.5 h-4 w-4 shrink-0 text-red-600" aria-label="falhou" />}
                  <span className="break-words">{c.label}{c.detail ? <span className="text-ink-muted"> — {c.detail}</span> : null}</span>
                </li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>
      <Card>
        <CardHeader title="Atendimento automático" />
        <CardBody className="space-y-4">
          <Switch checked={form.enabled} onChange={(enabled) => setForm({ ...form, enabled })} label="Responder mensagens reais"
            description="Desligado, as mensagens são só registradas. O simulador funciona sempre." />
          <Field label="Nome usado nas mensagens">{(a) => <Input {...a} maxLength={60} value={form.company_name} onChange={(e) => setForm({ ...form, company_name: e.target.value })} />}</Field>
          <Field label="Política de privacidade (link)" hint="Obrigatório para ligar as respostas.">
            {(a) => <Input {...a} type="url" placeholder="https://" value={form.privacy_policy_url} onChange={(e) => setForm({ ...form, privacy_policy_url: e.target.value })} />}
          </Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="Versão do aviso">{(a) => <Input {...a} maxLength={20} value={form.privacy_notice_version} onChange={(e) => setForm({ ...form, privacy_notice_version: e.target.value })} />}</Field>
            <Field label="Horas até “incompleto”">{(a) => <Input {...a} type="number" min={1} max={168} value={form.session_timeout_hours} onChange={(e) => setForm({ ...form, session_timeout_hours: Number(e.target.value) })} />}</Field>
          </div>
          <Field label="Área atendida" hint="Uma por linha: UF (SP) ou cidade/UF. Vazio = todas. Quem está fora só é marcado, nunca descartado.">
            {(a) => <Textarea {...a} rows={3} value={form.coverage} onChange={(e) => setForm({ ...form, coverage: e.target.value })} />}
          </Field>
          <div className="flex justify-end"><Button onClick={onSave} loading={save.isPending}>Salvar</Button></div>
        </CardBody>
      </Card>
      <SiteLeadCard storeId={storeId} settings={settings} />
    </div>
  );
}
