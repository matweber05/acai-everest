import { useState } from 'react';
import { toast } from 'sonner';
import { useQuery } from '@tanstack/react-query';
import { Plus, Send, Trash2 } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { supabase } from '@/lib/supabase';
import { unwrap, useWrite } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { formatDate } from '@/lib/format';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Input, Switch } from '@/components/ui/form';
import { ErrorState, Spinner } from '@/components/ui/misc';

interface Recipient { name: string; phone: string }
interface Settings { enabled: boolean; recipients: Recipient[]; log: { date: string; phone: string; status: string; error: string | null }[] }

const STATUS: Record<string, string> = { sent: 'Enviado', failed: 'Falhou', retry: 'Vai tentar de novo', sending: 'Enviando' };

export function DailyReportTab() {
  const { storeId } = useStore();
  const q = useQuery({ queryKey: ['daily-report', storeId], queryFn: () => unwrap<Settings>(supabase.rpc('admin_report_settings', { p_store: storeId })) });
  if (q.error) return <Card><ErrorState error={q.error} onRetry={() => q.refetch()} /></Card>;
  if (!q.data) return <Spinner />;
  return <ReportForm initial={q.data} reload={() => q.refetch()} />;
}

function ReportForm({ initial, reload }: { initial: Settings; reload: () => Promise<unknown> }) {
  const { storeId } = useStore();
  const [enabled, setEnabled] = useState(initial.enabled);
  const [people, setPeople] = useState<Recipient[]>(initial.recipients.length ? initial.recipients : [{ name: '', phone: '' }]);
  const [testing, setTesting] = useState(false);
  const save = useWrite((v: { enabled: boolean; recipients: Recipient[] }) => supabase.rpc('admin_save_report_settings', { p_store: storeId, p_enabled: v.enabled, p_recipients: v.recipients }));
  const set = (i: number, x: Partial<Recipient>) => setPeople((list) => list.map((p, j) => (j === i ? { ...p, ...x } : p)));

  async function persist() {
    await save.mutateAsync({ enabled, recipients: people.filter((p) => p.phone.trim()) });
    await reload();
  }
  async function onSave() {
    try { await persist(); toast.success('Resumo diário salvo'); } catch (e) { toast.error(errorMessage(e)); }
  }
  async function onTest() {
    setTesting(true);
    try {
      await persist();
      const { data, error } = await supabase.functions.invoke<{ sent: number; failed: number; error: string | null }>('daily-report', { body: { store_id: storeId } });
      if (error) throw new Error((await error.context?.json?.().catch(() => null))?.message ?? 'Não foi possível enviar o teste.');
      if (data?.failed) toast.error(`A Meta recusou o envio: ${data.error}`);
      else if (data?.sent) toast.success(`Teste enviado para ${data.sent} número(s)`);
      else toast.error('Nada foi enviado. Cadastre um destinatário e confira o WhatsApp.');
    } catch (e) { toast.error(errorMessage(e)); } finally { setTesting(false); }
  }

  return (
    <Card>
      <CardHeader title="Resumo diário no WhatsApp" description="Todo dia às 9h (horário de Brasília): vendas do dia anterior e repasses dos apps a receber." />
      <CardBody className="space-y-4">
        <div className="max-w-sm"><Switch checked={enabled} onChange={setEnabled} label="Enviar todo dia" /></div>
        <div className="space-y-2">
          <p className="text-[13px] font-medium text-ink-muted">Quem recebe</p>
          {people.map((p, i) => (
            <div key={i} className="flex flex-col gap-2 sm:flex-row">
              <Input aria-label="Nome" placeholder="Nome" value={p.name} onChange={(e) => set(i, { name: e.target.value })} className="sm:w-60" />
              <Input aria-label="WhatsApp" placeholder="DDD e número" inputMode="tel" value={p.phone} onChange={(e) => set(i, { phone: e.target.value })} className="sm:w-52" />
              <Button variant="secondary" aria-label="Remover" onClick={() => setPeople((l) => l.filter((_, j) => j !== i))}><Trash2 className="h-4 w-4" /></Button>
            </div>
          ))}
          <Button variant="secondary" size="sm" onClick={() => setPeople((l) => [...l, { name: '', phone: '' }])}><Plus className="h-4 w-4" />Adicionar</Button>
        </div>
        <div className="flex flex-wrap gap-2">
          <Button onClick={onSave} loading={save.isPending && !testing}>Salvar</Button>
          <Button variant="secondary" onClick={onTest} loading={testing}><Send className="h-4 w-4" />Salvar e enviar teste agora</Button>
        </div>
        {initial.log.length > 0 && (
          <ul className="border-t border-line pt-3 text-[13px] text-ink-muted">
            {initial.log.map((l) => <li key={`${l.date}-${l.phone}`}>{formatDate(l.date)} · {l.phone} · {STATUS[l.status] ?? l.status}{l.error ? ` (${l.error})` : ''}</li>)}
          </ul>
        )}
      </CardBody>
    </Card>
  );
}
