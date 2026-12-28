import type { B2BLead } from '@/types/db';

export const fmtPhone = (d: string) => (d.length === 11 ? `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}` : `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`);

export const waLink = (l: Pick<B2BLead, 'whatsapp' | 'contact_name' | 'origin'>) =>
  `https://wa.me/55${l.whatsapp}?text=${encodeURIComponent(`Olá, ${l.contact_name.split(' ')[0]}! Aqui é da Açaí Everest. ${l.origin === 'whatsapp' ? 'Recebemos suas informações pelo WhatsApp e gostaria' : l.origin === 'landing' ? 'Recebemos seu cadastro pelo site e gostaria' : 'Gostaria'} de entender melhor o seu negócio.`)}`;

export const leadPlace = (l: Pick<B2BLead, 'city' | 'state'>) => [l.city, l.state].filter(Boolean).join(' - ');
