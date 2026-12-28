import { useState } from 'react';
import { BellRing, Volume2, VolumeX } from 'lucide-react';
import { toast } from 'sonner';
import { Button } from '@/components/ui/button';
import { beep, isMuted, setMuted, unlockSound } from './sound';

export function AlertSettings() {
  const [muted, set] = useState(isMuted);
  const [permission, setPermission] = useState(() => ('Notification' in window ? Notification.permission : 'denied'));
  return (
    <>
      <Button variant="secondary" size="sm" aria-pressed={!muted} onClick={() => { setMuted(!muted); set(!muted); unlockSound(); if (muted) void beep(); }}>
        {muted ? <VolumeX className="h-4 w-4" /> : <Volume2 className="h-4 w-4" />}{muted ? 'Som desligado' : 'Som ligado'}
      </Button>
      {permission === 'default' && (
        <Button variant="secondary" size="sm" onClick={() => void Notification.requestPermission().then((p) => { setPermission(p); if (p === 'granted') toast.success('Avisos do navegador ativados.'); })}>
          <BellRing className="h-4 w-4" />Ativar avisos no computador
        </Button>
      )}
    </>
  );
}
