import { useState } from 'react';
import { MessagesSquare } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { Button } from '@/components/ui/button';
import { NewConversationDialog, type ConversationContact } from './NewConversationDialog';

/** Usado nas telas de lead e de cliente. */
export function StartConversationButton({ storeId, initial }: { storeId: string; initial: ConversationContact }) {
  const [open, setOpen] = useState(false);
  const navigate = useNavigate();
  return (
    <>
      <Button variant="secondary" size="sm" onClick={() => setOpen(true)}><MessagesSquare className="h-4 w-4" />Conversa no CRM</Button>
      {open && <NewConversationDialog storeId={storeId} initial={initial} onClose={() => setOpen(false)} onDone={(id) => navigate(`/whatsapp?conversa=${id}`)} />}
    </>
  );
}
