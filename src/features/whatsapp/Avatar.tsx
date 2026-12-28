/** Iniciais do contato (a Meta não entrega a foto de perfil). */
export function Avatar({ name }: { name: string }) {
  const initials = name.replace(/[^\p{L}\s]/gu, '').trim().split(/\s+/).slice(0, 2).map((w) => w[0]).join('').toUpperCase();
  return <span aria-hidden className="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-[#dfe5e7] text-sm font-semibold text-[#54656f]">{initials || '#'}</span>;
}
