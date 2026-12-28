// O apito é gerado na hora (sem arquivo de áudio). O navegador só libera som depois de um clique ou tecla.
const MUTE = 'wa-mute';
let ctx: AudioContext | null = null;

export const isMuted = () => { try { return localStorage.getItem(MUTE) === '1'; } catch { return false; } };
export const setMuted = (v: boolean) => { try { localStorage.setItem(MUTE, v ? '1' : '0'); } catch { /* sem armazenamento */ } };

export function unlockSound() {
  ctx ??= new AudioContext();
  if (ctx.state === 'suspended') void ctx.resume().catch(() => undefined);
}

export async function beep() {
  if (isMuted()) return;
  // o clique do login já vale: basta a pessoa ter interagido alguma vez com a página
  if (navigator.userActivation?.hasBeenActive) unlockSound();
  if (!ctx) return;
  if (ctx.state !== 'running') await ctx.resume().catch(() => undefined);
  if (ctx.state !== 'running') return;
  // duas notas curtas
  [[880, 0], [1320, 0.14]].forEach(([frequency, start]) => {
    const osc = ctx!.createOscillator(), gain = ctx!.createGain(), t = ctx!.currentTime + start;
    osc.frequency.value = frequency;
    gain.gain.setValueAtTime(0.0001, t);
    gain.gain.exponentialRampToValueAtTime(0.25, t + 0.015);
    gain.gain.exponentialRampToValueAtTime(0.0001, t + 0.18);
    osc.connect(gain).connect(ctx!.destination);
    osc.start(t);
    osc.stop(t + 0.2);
  });
}
