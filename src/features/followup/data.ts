import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/lib/supabase';
import type { Tone } from '@/components/ui/badge';

export type Trigger = 'lead_no_reply' | 'quote_sent' | 'interest_no_purchase' | 'repurchase';
export type AutomationStatus = 'draft' | 'active' | 'paused' | 'archived';
export type ExecStatus = 'scheduled' | 'awaiting_approval' | 'paused' | 'completed' | 'cancelled' | 'blocked' | 'error';
export interface Step { position?: number; delay_hours: number; at_time: string | null; message: string | null; template_name: string | null; template_language: string | null; variables: { header?: string[]; body?: string[] } }
export interface Automation {
  id: string; name: string; status: AutomationStatus; trigger_kind: Trigger; filters: Record<string, string>; fallbacks: Record<string, string>;
  require_approval: boolean; pause_on_manual: boolean; updated_at: string; steps: Step[];
}
export interface Execution {
  id: string; automation_id: string; automation_name: string; trigger_kind: Trigger; contact_label: string; phone: string | null; conversation_id: string | null;
  lead_id: string | null; customer_id: string | null; representative_id: string | null; representative_name: string | null; status: ExecStatus;
  next_position: number | null; next_run_at: string | null; stop_reason: string | null; result: string | null; is_test: boolean;
  replied_at: string | null; converted_at: string | null; converted_value: number | null; updated_at: string; preview: string | null;
  history: { position: number; scheduled_at: string; job: string; status: string | null; body: string | null; error: string | null; sent_at: string | null }[];
}
export interface FollowUpSettings {
  sending_enabled: boolean; send_days: number[]; start_time: string; end_time: string; min_hours_between: number;
  max_per_contact_30d: number; attribution_days: number; reps_can_manage: boolean;
}
export interface Overview { settings: FollowUpSettings; automations: Automation[]; executions: Execution[] }
export interface Metrics {
  executions: number; scheduled: number; sent: number; delivered: number; delivered_contacts: number; replies: number;
  conversions: number; conversion_value: number; optouts: number; failures: { reason: string; count: number }[];
}

export const TRIGGER_LABEL: Record<Trigger, string> = {
  lead_no_reply: 'Lead sem resposta', quote_sent: 'Orçamento enviado', interest_no_purchase: 'Interessado sem compra', repurchase: 'Recompra',
};
export const TRIGGER_HINT: Record<Trigger, string> = {
  lead_no_reply: 'Entra sozinho quando a equipe envia um modelo e o contato não responde.',
  quote_sent: 'Entra quando você inclui o lead ou cliente pela ficha dele.',
  interest_no_purchase: 'Entra sozinho quando o lead é qualificado e não há venda.',
  repurchase: 'Entra sozinho na data provável de reposição, para clientes com ao menos 3 compras.',
};
export const AUTOMATION_STATUS: Record<AutomationStatus, { label: string; tone: Tone }> = {
  draft: { label: 'Rascunho', tone: 'neutral' }, active: { label: 'Ativa', tone: 'success' }, paused: { label: 'Pausada', tone: 'warning' }, archived: { label: 'Arquivada', tone: 'neutral' },
};
export const EXEC_STATUS: Record<ExecStatus, { label: string; tone: Tone }> = {
  scheduled: { label: 'Agendado', tone: 'info' }, awaiting_approval: { label: 'Aguardando aprovação', tone: 'warning' }, paused: { label: 'Pausado', tone: 'warning' },
  completed: { label: 'Concluído', tone: 'success' }, cancelled: { label: 'Cancelado', tone: 'neutral' }, blocked: { label: 'Bloqueado', tone: 'danger' }, error: { label: 'Erro', tone: 'danger' },
};
export const MESSAGE_STATUS: Record<string, string> = { queued: 'na fila', sending: 'enviando', sent: 'enviada', delivered: 'entregue', read: 'lida', failed: 'falhou', test: 'teste (não enviada)' };
export const VARIABLES: [string, string][] = [['nome', 'Primeiro nome do contato'], ['empresa', 'Empresa'], ['nome_vendedor', 'Nome do vendedor'], ['produto_interesse', 'Produto de interesse']];

const rpc = async <T,>(fn: string, args: Record<string, unknown>) => {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data as T;
};
export const useFollowUp = (storeId: string) =>
  useQuery({ queryKey: ['follow-up', storeId], enabled: !!storeId, refetchInterval: 20_000, queryFn: () => rpc<Overview>('admin_fu_overview', { p_store: storeId }) });
export const useContactFollowUp = (storeId: string, lead: string | null, customer: string | null) =>
  useQuery({ queryKey: ['follow-up-contact', storeId, lead, customer], enabled: !!storeId, queryFn: () => rpc<Execution[]>('admin_fu_contact', { p_store: storeId, p_lead: lead, p_customer: customer }) });
export const useRepFollowUp = (storeId: string) =>
  useQuery({ queryKey: ['follow-up-rep', storeId], refetchInterval: 30_000, queryFn: () => rpc<{ can_manage: boolean; executions: Execution[] }>('rep_fu_list', { p_store: storeId }) });
export const useMetrics = (storeId: string, from: string, to: string) =>
  useQuery({ queryKey: ['follow-up-metrics', storeId, from, to], queryFn: () => rpc<Metrics>('admin_fu_metrics', { p_store: storeId, p_from: from, p_to: to }) });
