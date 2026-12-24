import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { unwrap } from '@/lib/api';
import { supabase } from '@/lib/supabase';
import type { PaymentMethod } from '@/types/db';

export type CommissionType = 'FIRST_PURCHASE' | 'RECURRING' | 'REACTIVATION';
export type CommissionStatus = 'PENDING' | 'APPROVED' | 'PAID' | 'CANCELLED' | 'REVERSED';
export type LineKind = 'receipt' | 'reversal' | 'adjustment';

export const TYPE_LABEL: Record<CommissionType, string> = { FIRST_PURCHASE: 'Primeira compra', RECURRING: 'Recompra', REACTIVATION: 'Reativação' };
export const STATUS_LABEL: Record<CommissionStatus, string> = { PENDING: 'Pendente', APPROVED: 'Aprovada', PAID: 'Paga', CANCELLED: 'Cancelada', REVERSED: 'Estornada' };
export const STATUS_TONE = { PENDING: 'warning', APPROVED: 'info', PAID: 'success', CANCELLED: 'neutral', REVERSED: 'neutral' } as const;
export const KIND_LABEL: Record<LineKind, string> = { receipt: 'Recebimento', reversal: 'Estorno', adjustment: 'Ajuste' };

export interface CommissionRow {
  id: string; created_at: string; representative_name: string; customer_name: string; sale_id: string; sale_number: number;
  payment_method: PaymentMethod | null; type: CommissionType; received_amount: number; gross_profit_amount: number; rate: number;
  amount: number; paid_amount: number; status: CommissionStatus; kind: LineKind;
}
export interface CommissionDetail {
  commission: { id: string; commission_type: CommissionType; commission_rate: number; status: CommissionStatus };
  representative_name: string; customer_name: string; cancelled_reason: string | null;
  sale: { id: string; number: number; sold_at: string; status: string; total: number; returned_amount: number; received_amount: number; cost: number; cost_informed: boolean; cost_reason: string | null };
  policy: { name: string; effective_from: string; inactive_days: number; exception: boolean };
  lines: { id: string; created_at: string; received_amount: number; gross_profit_amount: number; amount: number; paid_amount: number; status: CommissionStatus; kind: LineKind }[];
  events: { created_at: string; type: string; amount: number | null; description: string | null; user: string | null }[];
  payments: { payment_date: string; amount: number; status: 'CONFIRMED' | 'CANCELLED'; reference: string | null }[];
}
export interface CommissionDashboard {
  generated: number; gross_profit: number; sales_count: number; reversed: number; cancelled: number; paid: number; pending: number; approved: number;
  by_representative: { id: string; name: string; gross_profit: number; generated: number; paid: number; pending: number; approved: number }[];
  by_customer: { id: string; name: string; representative: string; gross_profit: number; commission: number }[];
  monthly: { month: string; commission: number; gross_profit: number }[];
}
export interface CommissionPayment {
  id: string; representative_name: string; amount: number; payment_method: PaymentMethod; payment_date: string; reference: string | null;
  notes: string | null; status: 'CONFIRMED' | 'CANCELLED'; cancel_reason: string | null; user: string | null;
}
export interface PendingCost { sale_id: string; number: number; sold_at: string; known_cost: number; total: number; customer_name: string; representative_name: string; pending_amount: number }
export interface CommissionPolicy {
  id: string; representative_id: string | null; name: string; first_purchase_rate: number; recurring_rate: number; reactivation_rate: number;
  inactive_days: number; enabled: boolean; inherit: boolean; effective_from: string; created_at: string;
}

// todas sob 'commissions': o useRpc invalida tudo depois de qualquer gravação
function useCommissionRpc<T>(storeId: string, fn: string, args: Record<string, unknown> = {}, enabled = true) {
  return useQuery({
    queryKey: ['commissions', fn, storeId, args],
    enabled: enabled && !!storeId,
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<T>(supabase.rpc(fn, { p_store: storeId, ...args })),
  });
}
export const useCommissionDashboard = (storeId: string, from: string, to: string) => useCommissionRpc<CommissionDashboard>(storeId, 'admin_get_commission_dashboard', { p_from: from, p_to: to });
export const useCommissions = (storeId: string, filters: Record<string, string>) => useCommissionRpc<CommissionRow[]>(storeId, 'admin_list_commissions', { p_filters: filters });
export const useCommission = (storeId: string, id: string) => useCommissionRpc<CommissionDetail>(storeId, 'admin_get_commission', { p_commission: id });
export const useCommissionPayments = (storeId: string) => useCommissionRpc<CommissionPayment[]>(storeId, 'admin_list_commission_payments');
export const usePendingCosts = (storeId: string) => useCommissionRpc<PendingCost[]>(storeId, 'admin_list_commission_pending');
export const usePolicies = (storeId: string) => useQuery({
  queryKey: ['commissions', 'policies', storeId],
  queryFn: () => unwrap<CommissionPolicy[]>(supabase.from('commission_policies').select('*').eq('store_id', storeId).order('effective_from', { ascending: false }).order('created_at', { ascending: false }).limit(500)),
});
