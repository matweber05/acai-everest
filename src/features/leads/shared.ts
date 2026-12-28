import { useState } from 'react';
import type { Tone } from '@/components/ui/badge';
import type { B2BLead, LeadStatus } from '@/types/db';

export const LEAD_TONE: Record<LeadStatus, Tone> = { new: 'warning', contacted: 'info', qualified: 'acai', waiting: 'info', won: 'success', lost: 'neutral' };

export type LeadsView = 'kanban' | 'list';

/** Kanban é o padrão; a escolha pela lista fica salva no aparelho. */
export function useLeadsView() {
  const [view, setViewState] = useState<LeadsView>(() => { try { return localStorage.getItem('acai.leadsView') === 'list' ? 'list' : 'kanban'; } catch { return 'kanban'; } });
  const setView = (v: LeadsView) => { setViewState(v); try { localStorage.setItem('acai.leadsView', v); } catch { /* sem armazenamento */ } };
  return [view, setView] as const;
}

export const fmtPhone = (d: string) => (d.length === 11 ? `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}` : `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`);

export const waLink = (l: Pick<B2BLead, 'whatsapp' | 'contact_name' | 'origin'>) =>
  `https://wa.me/55${l.whatsapp}?text=${encodeURIComponent(`Olá, ${l.contact_name.split(' ')[0]}! Aqui é da Açaí Everest. ${l.origin === 'whatsapp' ? 'Recebemos suas informações pelo WhatsApp e gostaria' : l.origin === 'landing' ? 'Recebemos seu cadastro pelo site e gostaria' : 'Gostaria'} de entender melhor o seu negócio.`)}`;

export const leadPlace = (l: Pick<B2BLead, 'city' | 'state'>) => [l.city, l.state].filter(Boolean).join(' - ');
