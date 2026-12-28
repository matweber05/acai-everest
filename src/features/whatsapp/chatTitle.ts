import type { WaConversationRow } from '@/types/db';

export const chatTitle = (c: WaConversationRow) => c.business_name || c.contact_name || c.profile_name || c.wa_id;
