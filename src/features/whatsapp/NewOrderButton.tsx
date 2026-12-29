import { useState } from 'react';
import { ShoppingCart } from 'lucide-react';
import { useStore } from '@/contexts/AuthContext';
import { useLeads, useRepLeads } from '@/lib/api';
import { Button } from '@/components/ui/button';
import { ConvertLeadDialog } from '@/features/leads/ConvertLeadDialog';
import { AdminOrderDialog } from '@/features/orders/AdminOrderDialog';
import { RepOrderFormDialog } from '@/features/rep/RepOrdersPage';
import type { B2BLead } from '@/types/db';

/**
 * "Fazer novo pedido" dentro da conversa. Quem ainda é só lead é cadastrado como cliente antes;
 * depois do cadastro o pedido abre sozinho.
 */
export function NewOrderButton({ storeId, customerId, leadId }: { storeId: string; customerId: string | null; leadId: string | null }) {
  const { isAdmin, role } = useStore();
  const [open, setOpen] = useState(false);
  // operador não emite nem solicita pedido
  if (!isAdmin && role !== 'representative') return null;
  const asRep = !isAdmin;
  const close = () => setOpen(false);

  return (
    <>
      <Button size="sm" variant="secondary" onClick={() => setOpen(true)} aria-label="Fazer novo pedido"><ShoppingCart className="h-4 w-4" /><span className="hidden md:inline">Fazer novo pedido</span></Button>
      {open && (!customerId && leadId ? <ConvertFirst storeId={storeId} leadId={leadId} asRep={asRep} onClose={close} />
        : asRep ? <RepOrderFormDialog storeId={storeId} presetCustomer={customerId ?? ''} onClose={close} />
        : <AdminOrderDialog storeId={storeId} presetCustomer={customerId ?? ''} onClose={close} />)}
    </>
  );
}

type ConvertProps = { storeId: string; leadId: string; onClose: () => void };
const ConvertFirst = ({ asRep, ...p }: ConvertProps & { asRep: boolean }) => (asRep ? <RepConvert {...p} /> : <AdminConvert {...p} />);
function AdminConvert({ leadId, onClose }: ConvertProps) {
  return <Convert lead={useLeads(true).data?.find((l) => l.id === leadId)} onClose={onClose} />;
}
function RepConvert({ storeId, leadId, onClose }: ConvertProps) {
  return <Convert lead={useRepLeads(storeId).data?.find((l) => l.id === leadId)} asRep onClose={onClose} />;
}
// cancelar fecha tudo; cadastrar atualiza a conversa, que passa a ter cliente e troca este diálogo pelo do pedido
function Convert({ lead, asRep, onClose }: { lead?: B2BLead; asRep?: boolean; onClose: () => void }) {
  const [converted, setConverted] = useState(false);
  return lead && !converted ? <ConvertLeadDialog lead={lead} asRep={asRep} onClose={onClose} onDone={() => setConverted(true)} /> : null;
}
