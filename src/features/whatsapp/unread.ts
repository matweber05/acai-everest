// Mensagens não lidas: por navegador, comparando a última mensagem do contato com a última vista.
import { useSyncExternalStore } from 'react';

export interface Incoming { id: string; is_test: boolean; last_inbound_at: string | null }
export type Seen = Record<string, string>;

const at = (iso: string | null | undefined) => (iso ? Date.parse(iso) : 0);

/** `seen` nulo = ainda não carregado: nada é marcado como não lido. */
export const isUnread = (c: Incoming, seen: Seen | null) => !!seen && !c.is_test && at(c.last_inbound_at) > at(seen[c.id]);

/** Conversas que receberam mensagem desde a leitura anterior. Na primeira leitura não há aviso. */
export function arrivals<T extends Incoming>(previous: Map<string, number> | undefined, rows: T[]): T[] {
  if (!previous) return [];
  return rows.filter((c) => !c.is_test && at(c.last_inbound_at) > (previous.get(c.id) ?? 0));
}
export const snapshot = (rows: Incoming[]) => new Map(rows.map((c) => [c.id, at(c.last_inbound_at)]));

const cache = new Map<string, Seen | null>();
const listeners = new Set<() => void>();
const key = (storeId: string) => `wa-seen:${storeId}`;

export function readSeen(storeId: string): Seen | null {
  if (!cache.has(storeId)) {
    let v: Seen | null = null;
    try { v = JSON.parse(localStorage.getItem(key(storeId)) ?? 'null'); } catch { /* sem armazenamento */ }
    cache.set(storeId, v);
  }
  return cache.get(storeId)!;
}
function write(storeId: string, seen: Seen) {
  cache.set(storeId, seen);
  try { localStorage.setItem(key(storeId), JSON.stringify(seen)); } catch { /* sem armazenamento */ }
  listeners.forEach((l) => l());
}

/** No primeiro acesso deste navegador, o que já existe conta como visto. */
export function seedSeen(storeId: string, rows: Incoming[]) {
  if (!readSeen(storeId)) write(storeId, Object.fromEntries(rows.map((c) => [c.id, c.last_inbound_at ?? ''])));
}
export function markSeen(storeId: string, id: string, lastInboundAt: string | null) {
  const seen = readSeen(storeId);
  if (seen && lastInboundAt && at(lastInboundAt) > at(seen[id])) write(storeId, { ...seen, [id]: lastInboundAt });
}

const subscribe = (l: () => void) => { listeners.add(l); return () => { listeners.delete(l); }; };
export const useSeen = (storeId: string) => useSyncExternalStore(subscribe, () => readSeen(storeId), () => null);
