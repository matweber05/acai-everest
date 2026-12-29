import { useEffect, useRef } from 'react';
import { useNavigate } from 'react-router-dom';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { useWaOverview } from '@/lib/api';
import { chatTitle } from './chatTitle';
import { preview } from './media';
import { beep, unlockSound } from './sound';
import { arrivals, isUnread, seedSeen, snapshot, useSeen } from './unread';

function StoreWatcher({ storeId }: { storeId: string }) {
  const { data } = useWaOverview(storeId);
  const { store, setStoreId } = useAuth();
  const navigate = useNavigate();
  const previous = useRef<Map<string, number>>();
  const seen = useSeen(storeId);

  useEffect(() => {
    if (!data) return;
    const rows = data.conversations;
    seedSeen(storeId, rows);
    const fresh = arrivals(previous.current, rows);
    previous.current = snapshot(rows);
    if (!fresh.length) return;
    void beep();
    for (const c of fresh) {
      // já está olhando essa conversa: basta o apito
      const open = !document.hidden && new URLSearchParams(window.location.search).get('conversa') === c.id;
      if (open) continue;
      const title = `Nova mensagem de ${chatTitle(c)}`;
      const body = c.last_direction === 'in' ? preview(c.last_message) : undefined;
      const go = () => { if (store?.id !== storeId) setStoreId(storeId); navigate(`/whatsapp?conversa=${c.id}`); };
      toast.message(title, { id: `wa-${c.id}`, description: body, duration: 10_000, action: { label: 'Abrir', onClick: go } });
      if (document.hidden && 'Notification' in window && Notification.permission === 'granted') {
        const n = new Notification(title, { body, tag: `wa-${c.id}`, icon: '/favicon.png' });
        n.onclick = () => { window.focus(); go(); n.close(); };
      }
    }
  }, [data]); // eslint-disable-line react-hooks/exhaustive-deps

  // contador no título da aba, para quem está em outra
  const unread = data?.conversations.filter((c) => isUnread(c, seen)).length ?? 0;
  useEffect(() => {
    if (!unread) return;
    const before = document.title;
    document.title = `(${unread}) ${before}`;
    return () => { document.title = before; };
  }, [unread]);
  return null;
}

/** Avisa de mensagem nova em qualquer tela. O banco só devolve ao representante as conversas da carteira dele. */
export function WaNotifier() {
  const { memberships } = useAuth();
  useEffect(() => {
    const events = ['pointerdown', 'keydown'] as const;
    events.forEach((e) => window.addEventListener(e, unlockSound));
    return () => events.forEach((e) => window.removeEventListener(e, unlockSound));
  }, []);
  return <>{memberships.filter((m) => m.role === 'admin' || m.role === 'representative').map((m) => <StoreWatcher key={m.store.id} storeId={m.store.id} />)}</>;
}
