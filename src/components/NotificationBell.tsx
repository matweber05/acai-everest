import { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { Bell } from 'lucide-react';
import { useAuth } from '@/contexts/AuthContext';
import { useMarkNotifications, useNotifications } from '@/lib/api';
import { formatDateTime } from '@/lib/format';
import { cn } from '@/lib/utils';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { EmptyState, ErrorState, Spinner } from '@/components/ui/misc';
import type { AppNotification } from '@/types/db';

export function NotificationBell({ className }: { className?: string }) {
  const { store } = useAuth();
  const storeId = store?.id ?? '';
  const { data = [], isLoading, error, refetch } = useNotifications(storeId);
  const mark = useMarkNotifications(storeId);
  const navigate = useNavigate();
  const [open, setOpen] = useState(false);
  const unread = data.filter((n) => !n.read_at).length;

  const go = (n: AppNotification) => {
    if (!n.read_at) mark.mutate(n.id);
    setOpen(false);
    if (n.link) navigate(n.link);
  };

  return (
    <>
      <button type="button" onClick={() => setOpen(true)} aria-label={unread ? `Notificações: ${unread} não lidas` : 'Notificações'}
        className={cn('relative rounded-lg p-2 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-mango-400', className)}>
        <Bell className="h-5 w-5" />
        {unread > 0 && <span className="absolute right-0 top-0 rounded-full bg-red-500 px-1 text-[10px] font-bold leading-4 text-white">{unread}</span>}
      </button>
      {open && (
        <Dialog open onOpenChange={setOpen} title="Notificações"
          footer={unread > 0 ? <Button variant="secondary" onClick={() => mark.mutate(undefined)} loading={mark.isPending}>Marcar todas como lidas</Button> : undefined}>
          {error ? <ErrorState error={error} onRetry={() => refetch()} /> : isLoading ? <Spinner /> : data.length === 0 ? (
            <EmptyState icon={<Bell className="h-7 w-7" />} title="Nenhuma notificação" />
          ) : (
            <ul className="divide-y divide-line">
              {data.map((n) => (
                <li key={n.id}>
                  <button type="button" onClick={() => go(n)} className="flex w-full gap-3 py-2.5 text-left hover:bg-acai-50/40">
                    <span aria-hidden className={cn('mt-1.5 h-2 w-2 shrink-0 rounded-full', n.read_at ? 'bg-transparent' : 'bg-acai-700')} />
                    <span className="min-w-0 text-sm">
                      <span className={cn('block', !n.read_at && 'font-semibold')}>{n.title}</span>
                      {n.body && <span className="block break-words text-ink-muted">{n.body}</span>}
                      <span className="block text-[12px] text-ink-muted">{formatDateTime(n.created_at)}</span>
                    </span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </Dialog>
      )}
    </>
  );
}
