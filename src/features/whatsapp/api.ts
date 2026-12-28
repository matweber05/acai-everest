import { supabase } from '@/lib/supabase';

/** Chama a Edge Function da integração. Os tokens da Meta ficam só nela. */
export async function waAdmin<T>(body: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.functions.invoke('whatsapp-admin', { body });
  if (!error) return data as T;
  const res = (error as { context?: Response }).context;
  const detail = res && typeof res.json === 'function' ? await res.json().catch(() => null) : null;
  throw new Error(detail?.message && res!.status !== 404 ? detail.message : 'A função da integração não está publicada ou não respondeu.');
}
