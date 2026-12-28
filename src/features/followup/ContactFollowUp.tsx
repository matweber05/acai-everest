import { useState } from 'react';
import { Repeat } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { useContactFollowUp, useFollowUp } from './data';
import { EnrollDialog } from './EnrollDialog';
import { ExecutionList } from './ExecutionList';

/** Follow-ups na ficha do lead ou do cliente. */
export function ContactFollowUp({ storeId, leadId, customerId }: { storeId: string; leadId?: string; customerId?: string }) {
  const { data = [] } = useContactFollowUp(storeId, leadId ?? null, customerId ?? null);
  const { data: overview } = useFollowUp(storeId);
  const [adding, setAdding] = useState(false);
  return (
    <section className="space-y-2" aria-label="Follow-up">
      <div className="flex items-center justify-between gap-2">
        <h3 className="text-sm font-semibold">Follow-up</h3>
        <Button size="sm" variant="secondary" onClick={() => setAdding(true)}><Repeat className="h-4 w-4" />Incluir em follow-up</Button>
      </div>
      <div className="overflow-hidden rounded-xl border border-line"><ExecutionList storeId={storeId} items={data} empty="Nenhum follow-up para este contato." /></div>
      {adding && overview && <EnrollDialog storeId={storeId} automations={overview.automations} lead={leadId} customer={customerId} onClose={() => setAdding(false)} />}
    </section>
  );
}
