import { Badge } from '@/components/ui/badge';

/** Janela de 24 h da Meta, contada da última mensagem do contato. Quem bloqueia de fato é o banco. */
export function WindowStatus({ lastInboundAt }: { lastInboundAt: string | null }) {
  const left = lastInboundAt ? new Date(lastInboundAt).getTime() + 86_400_000 - Date.now() : 0;
  if (left <= 0) return <Badge>Janela fechada · só modelo</Badge>;
  const hours = Math.floor(left / 3_600_000);
  return <Badge tone={hours < 2 ? 'warning' : 'success'}>Janela aberta · {hours >= 1 ? `${hours} h` : `${Math.max(1, Math.round(left / 60_000))} min`} restantes</Badge>;
}
