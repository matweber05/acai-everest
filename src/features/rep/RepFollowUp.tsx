import { useRepFollowUp } from '@/features/followup/data';
import { ExecutionList } from '@/features/followup/ExecutionList';
import { Card } from '@/components/ui/card';
import { ErrorState, PageHeader, Spinner } from '@/components/ui/misc';

export function RepFollowUp({ storeId }: { storeId: string }) {
  const { data, isLoading, error } = useRepFollowUp(storeId);
  return (
    <>
      <PageHeader title="Follow-ups" description="Acompanhamentos dos seus contatos." />
      {error ? <ErrorState error={error} /> : isLoading || !data ? <Spinner /> : (
        <Card><ExecutionList storeId={storeId} items={data.executions} role="rep" canManage={data.can_manage} empty="Aguardando primeiras execuções." /></Card>
      )}
    </>
  );
}
