import { useSearchParams } from 'react-router-dom';
import { Segmented } from '@/components/ui/misc';
import { OverviewTab } from './OverviewTab';
import { EntriesTab } from './EntriesTab';
import { PaymentsTab } from './PaymentsTab';
import { RulesTab } from './RulesTab';

const TABS = [{ value: 'geral', label: 'Visão geral' }, { value: 'lancamentos', label: 'Lançamentos' }, { value: 'pagamentos', label: 'Pagamentos' }, { value: 'regras', label: 'Regras' }] as const;
type Tab = (typeof TABS)[number]['value'];

/** Aba "Comissões" da tela de representantes; a seção aberta fica em ?aba=. */
export function CommissionsSection() {
  const [params, setParams] = useSearchParams();
  const tab = TABS.find((t) => t.value === params.get('aba'))?.value ?? 'geral';
  return (
    <>
      <p className="mb-3 text-[13px] text-ink-muted">Calculadas sobre o lucro bruto do que foi efetivamente recebido.</p>
      <Segmented<Tab> ariaLabel="Seção" className="mb-4" value={tab} onChange={(v) => setParams({ aba: v }, { replace: true })} options={[...TABS]} />
      {tab === 'geral' && <OverviewTab />}
      {tab === 'lancamentos' && <EntriesTab />}
      {tab === 'pagamentos' && <PaymentsTab />}
      {tab === 'regras' && <RulesTab />}
    </>
  );
}
