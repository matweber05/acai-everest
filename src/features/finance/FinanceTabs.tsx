import { useSearchParams } from 'react-router-dom';
import { Segmented } from '@/components/ui/misc';

/** Abas do Financeiro: o resumo do período e o lançamento das despesas. */
export function FinanceTabs() {
  const [params, setParams] = useSearchParams();
  return (
    <Segmented ariaLabel="Seção do financeiro" className="mb-4" value={params.get('aba') === 'despesas' ? 'despesas' : 'resumo'}
      onChange={(v) => setParams(v === 'despesas' ? { aba: 'despesas' } : {}, { replace: true })}
      options={[{ value: 'resumo', label: 'Resumo' }, { value: 'despesas', label: 'Despesas' }]} />
  );
}
