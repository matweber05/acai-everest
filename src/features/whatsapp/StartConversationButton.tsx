import { useState, type ReactNode } from 'react';
import { MessageCircle } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { toast } from 'sonner';
import { errorMessage } from '@/lib/errors';
import { supabase } from '@/lib/supabase';
import { Button, type ButtonProps } from '@/components/ui/button';
import type { WaLookup } from '@/types/db';
import { NewConversationDialog, type ConversationContact } from './NewConversationDialog';

/** Botão de WhatsApp de lead e cliente: abre o chat do CRM. Sem conversa ainda, abre o cadastro dela. */
export function StartConversationButton({ storeId, initial, children, ...button }: { storeId: string; initial: ConversationContact; children?: ReactNode } & ButtonProps) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const navigate = useNavigate();
  const go = (id: string) => navigate(`/whatsapp?conversa=${id}`);
  const onClick = async () => {
    setBusy(true);
    const { data, error } = await supabase.rpc('admin_wa_lookup', { p_store: storeId, p_phone: initial.phone ?? '', p_lead: initial.leadId ?? null, p_customer: initial.customerId ?? null });
    setBusy(false);
    if (error) { toast.error(errorMessage(error)); return; }
    const found = (data as WaLookup).conversation;
    if (found) go(found.id); else setOpen(true);
  };
  return (
    <>
      <Button variant="success" size="sm" {...button} loading={busy} onClick={() => void onClick()}>
        {children ?? <><MessageCircle className="h-4 w-4" />WhatsApp</>}
      </Button>
      {open && <NewConversationDialog storeId={storeId} initial={initial} onClose={() => setOpen(false)} onDone={go} />}
    </>
  );
}
