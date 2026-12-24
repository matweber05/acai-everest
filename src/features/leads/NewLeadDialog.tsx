import { useState } from 'react';
import { toast } from 'sonner';
import { useRpc } from '@/lib/api';
import { errorMessage } from '@/lib/errors';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Select } from '@/components/ui/form';
import { LeadForm, leadIncomplete, leadValues } from './LeadForm';
import type { Representative } from '@/types/db';

/** Cadastro manual. Com `reps`, é o administrador escolhendo o responsável; sem, é o próprio representante. */
export function NewLeadDialog({ storeId, reps, onClose }: { storeId: string; reps?: Representative[]; onClose: () => void }) {
  const [values, setValues] = useState(leadValues());
  const [rep, setRep] = useState('');
  const create = useRpc<Record<string, unknown>, string>(reps ? 'admin_create_lead' : 'rep_create_lead');
  const save = () => create.mutateAsync({ p_store: storeId, p_data: values, ...(reps ? { p_representative: rep || null } : {}) })
    .then(() => { toast.success('Lead cadastrado.'); onClose(); })
    .catch((e) => toast.error(errorMessage(e)));

  return (
    <Dialog open onOpenChange={(o) => { if (!o && !create.isPending) onClose(); }} title="Novo lead" size="lg"
      footer={<><Button variant="secondary" onClick={onClose} disabled={create.isPending}>Cancelar</Button><Button onClick={save} loading={create.isPending} disabled={leadIncomplete(values)}>Cadastrar</Button></>}>
      <div className="space-y-3">
        <LeadForm value={values} onChange={setValues} />
        {reps && (
          <Field label="Representante responsável">
            {(p) => <Select {...p} value={rep} onChange={(e) => setRep(e.target.value)}><option value="">Sem responsável</option>{reps.filter((r) => r.status !== 'inactive').map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}</Select>}
          </Field>
        )}
      </div>
    </Dialog>
  );
}
