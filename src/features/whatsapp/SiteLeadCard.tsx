import { useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { useRpc, useWaTemplates } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { supabase } from '@/lib/supabase';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input, Switch } from '@/components/ui/form';
import type { WaSettings } from '@/types/db';
import { waAdmin } from './api';
import { MEDIA_BUCKET } from './media';

/** Primeiro contato automático de quem preenche o formulário do site, e o catálogo enviado na resposta. */
export function SiteLeadCard({ storeId, settings }: { storeId: string; settings: WaSettings }) {
  const qc = useQueryClient();
  const save = useRpc<Record<string, unknown>>('admin_wa_save_lp');
  const { data: templates = [] } = useWaTemplates(storeId);
  const approved = templates.some((t) => t.name === settings.lp_template && t.language === 'pt_BR' && t.supported);
  const [busy, setBusy] = useState(false);

  const persist = (data: Record<string, unknown>, ok: string) =>
    save.mutateAsync({ p_store: storeId, p_data: { enabled: settings.lp_enabled, ...data } }).then(() => toast.success(ok));

  const toggle = (enabled: boolean) => persist({ enabled }, enabled ? 'Mensagem automática ligada.' : 'Mensagem automática desligada.')
    .catch((e) => toast.error(errorMessage(e)));

  const upload = async (file?: File) => {
    if (!file) return;
    if (file.type !== 'application/pdf' || file.size > 16 * 1024 * 1024) { toast.error('Envie um PDF de até 16 MB.'); return; }
    setBusy(true);
    try {
      const path = `${storeId}/catalogo/${crypto.randomUUID()}.pdf`;
      const { error } = await supabase.storage.from(MEDIA_BUCKET).upload(path, file, { contentType: file.type });
      if (error) throw error;
      await persist({ catalog_path: path, catalog_name: file.name, catalog_size: file.size }, 'Catálogo atualizado.');
    } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(false); }
  };

  const sync = async () => {
    setBusy(true);
    try { await waAdmin({ action: 'templates', store_id: storeId }); await qc.invalidateQueries({ queryKey: ['wa-templates'] }); }
    catch (e) { toast.error(errorMessage(e)); } finally { setBusy(false); }
  };

  return (
    <Card>
      <CardHeader title="Leads do site" description="A Lila chama quem preenche o formulário, manda o catálogo na resposta e passa para a equipe." />
      <CardBody className="space-y-4">
        <Switch checked={settings.lp_enabled} onChange={toggle} disabled={save.isPending} label="Enviar mensagem na hora"
          description={approved ? 'Vale para os cadastros feitos a partir de agora.' : `Aguardando a Meta aprovar o modelo ${settings.lp_template}.`} />
        {!approved && <Button size="sm" variant="ghost" onClick={() => void sync()} loading={busy}><RefreshCw className="h-4 w-4" />Atualizar modelos</Button>}
        <Field label="Catálogo (PDF)" hint={settings.catalog_name ? `Atual: ${settings.catalog_name}` : 'Nenhum catálogo enviado.'}>
          {(p) => <Input {...p} type="file" accept="application/pdf" disabled={busy} onChange={(e) => { void upload(e.target.files?.[0]); e.target.value = ''; }} />}
        </Field>
      </CardBody>
    </Card>
  );
}
