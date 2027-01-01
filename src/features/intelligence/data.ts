import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { supabase } from '@/lib/supabase';
import { unwrap } from '@/lib/api';
import { useAuth } from '@/contexts/AuthContext';
import type { Tone } from '@/components/ui/badge';

export type Kind = 'inactive' | 'repurchase' | 'drop' | 'rise' | 'quote';
export type Priority = 'high' | 'medium' | 'opportunity';
export type OppStatus = 'new' | 'viewed' | 'in_progress' | 'treated' | 'dismissed' | 'resolved';
export type QuoteStatus = 'open' | 'answered' | 'accepted' | 'refused' | 'expired' | 'cancelled';
export type Action = 'start' | 'contact' | 'task' | 'task_done' | 'treat' | 'dismiss';

interface Period { from: string; to: string; value: number; orders: number }
export interface Evidence {
  last_purchase_on?: string; days_since?: number; limit_days?: number;
  median_days?: number; intervals?: number; expected_on?: string; window_days?: number;
  period_days?: number; current?: Period; previous?: Period; value_pct?: number | null; orders_pct?: number | null;
  quantities?: { unit: string; current: number; previous: number }[];
  number?: number; amount?: number; sent_on?: string; valid_until?: string | null; business_days?: number;
}
export interface Opportunity {
  id: string; kind: Kind; priority: Priority; status: OppStatus; reason: string; evidence: Evidence; quote_id: string | null;
  dismiss_reason: string | null; next_action_on: string | null; next_action_note: string | null;
  created_at: string; updated_at: string; closed_at: string | null;
  customer_id: string; customer_code: string; customer_name: string; contact_name: string | null; phone: string | null;
  representative_id: string | null; representative_name: string | null; opted_out: boolean;
  last_purchase_at: string | null; last_contact_at: string | null;
}
export interface Quote {
  id: string; number: number; customer_id: string; customer_name: string; customer_code: string; amount: number;
  sent_on: string; valid_until: string | null; status: QuoteStatus; notes: string | null; created_by_name: string | null;
}
export interface CustomerHistory {
  quotes: Quote[]; opportunities: Opportunity[];
  contacts: { id: number; note: string; created_at: string; user_name: string | null }[];
}
export interface OpportunityDetail extends Opportunity, Omit<CustomerHistory, 'opportunities'> {
  events: { id: number; action: string; note: string | null; created_at: string; user_name: string | null }[];
  sales: { id: string; number: number; sold_at: string; total: number; status: string }[];
}
export interface OpportunityList {
  rows: Opportunity[]; total: number; page_size: number; today: string; enabled: boolean; last_refresh_at: string | null; has_history: boolean;
  summary: { priority: Priority; kind: Kind; count: number }[];
}
export interface Filters { status: string; kind: string; priority: string; representative: string; days: string; search: string }
export interface IntelSettings {
  enabled: boolean; inactivity_days: number; repurchase_min_intervals: number; repurchase_window_days: number; period_days: number;
  drop_pct: number; high_drop_pct: number; rise_pct: number; min_period_orders: number; quote_wait_days: number; quote_high_amount: number;
  sla_days: number; attribution_days: number; last_refresh_at: string | null;
}
export interface IntelMetrics {
  generated: number; by_kind: { kind: Kind; count: number }[]; treated: number; treated_on_time: number; avg_hours_to_action: number | null;
  with_sale: number; treated_revenue: number | null; dismissed: { reason: string; count: number }[];
  open_by_seller: { name: string | null; count: number }[]; sla_days: number; attribution_days: number;
}
export interface Preview { total: number; rows: { kind: Kind; priority: Priority; customer_name: string; reason: string }[] }

export const KIND_LABEL: Record<Kind, string> = {
  inactive: 'Sem comprar', repurchase: 'Recompra', drop: 'Queda de consumo', rise: 'Aumento de consumo', quote: 'Orçamento sem resposta',
};
export const PRIORITY: Record<Priority, { label: string; tone: Tone }> = {
  high: { label: 'Alta', tone: 'danger' }, medium: { label: 'Média', tone: 'warning' }, opportunity: { label: 'Oportunidade', tone: 'success' },
};
export const STATUS_LABEL: Record<OppStatus, string> = {
  new: 'Novo', viewed: 'Visualizado', in_progress: 'Em andamento', treated: 'Tratado', dismissed: 'Dispensado', resolved: 'Resolvido automaticamente',
};
export const QUOTE_STATUS: Record<QuoteStatus, { label: string; tone: Tone }> = {
  open: { label: 'Em aberto', tone: 'info' }, answered: { label: 'Respondido', tone: 'acai' }, accepted: { label: 'Aceito', tone: 'success' },
  refused: { label: 'Recusado', tone: 'danger' }, expired: { label: 'Expirado', tone: 'neutral' }, cancelled: { label: 'Cancelado', tone: 'neutral' },
};
export const EVENT_LABEL: Record<string, string> = {
  created: 'Alerta gerado', updated: 'Alerta atualizado', viewed: 'Visualizado', started: 'Atendimento iniciado', contact: 'Contato registrado',
  task: 'Tarefa criada', task_done: 'Tarefa concluída', treated: 'Marcado como tratado', dismissed: 'Dispensado', resolved: 'Resolvido automaticamente',
};

/** Equipe usa intel_*; o representante usa rep_intel_*, que só enxerga a própria carteira. */
export function useIntelFn() {
  const rep = useAuth().role === 'representative';
  return (name: 'list' | 'get' | 'act' | 'customer' | 'quotes' | 'save_quote' | 'quote_status') => `${rep ? 'rep_' : ''}intel_${name}`;
}

const rpc = <T,>(fn: string, args: Record<string, unknown>) => unwrap<T>(supabase.rpc(fn, args));

export function useOpportunities(storeId: string, filters: Filters, page: number) {
  const fn = useIntelFn()('list');
  return useQuery({
    queryKey: ['intel', 'list', storeId, filters, page], placeholderData: keepPreviousData,
    queryFn: () => rpc<OpportunityList>(fn, { p_store: storeId, p_filters: filters, p_page: page }),
  });
}
export function useOpportunity(storeId: string, id: string) {
  const fn = useIntelFn()('get');
  return useQuery({ queryKey: ['intel', 'get', storeId, id], queryFn: () => rpc<OpportunityDetail>(fn, { p_store: storeId, p_id: id }) });
}
export function useCustomerHistory(storeId: string, customerId: string) {
  const fn = useIntelFn()('customer');
  return useQuery({ queryKey: ['intel', 'customer', storeId, customerId], queryFn: () => rpc<CustomerHistory>(fn, { p_store: storeId, p_customer: customerId }) });
}
export function useQuotes(storeId: string, status: string) {
  const fn = useIntelFn()('quotes');
  return useQuery({ queryKey: ['intel', 'quotes', storeId, status], queryFn: () => rpc<Quote[]>(fn, { p_store: storeId, p_status: status || null }) });
}
export const useIntelSettings = (storeId: string) =>
  useQuery({ queryKey: ['intel', 'settings', storeId], queryFn: () => rpc<IntelSettings>('admin_intel_settings', { p_store: storeId }) });
export const useIntelMetrics = (storeId: string, from: string, to: string) =>
  useQuery({ queryKey: ['intel', 'metrics', storeId, from, to], queryFn: () => rpc<IntelMetrics>('admin_intel_metrics', { p_store: storeId, p_from: from, p_to: to }) });
