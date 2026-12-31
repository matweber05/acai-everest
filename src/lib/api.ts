// Camada de acesso a dados. Toda leitura passa pelo RLS do Supabase;
// toda operação de estoque passa por funções RPC transacionais no banco.
import { keepPreviousData, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { supabase } from './supabase';
import type { PayoutSale } from './payouts';
import { addDaysISO, todayISO } from './format';
import { APP_CHANNELS } from './labels';
import type { TotalsSale } from './salesTotals';
import type {
  AdminCommercialMetrics, AppNotification, AuditLog, B2BLead, CommercialMetrics, Category, CustomerSummary, Receivable, Dashboard, Direction, InventoryCount, ProductSale, InventoryCountItem, Lot, MemberRole, Movement, MovementReason, Order, OrderCheck, OrderDetail, OrderProduct, CommercialActivity, RepCustomer, RepOrder, Representative,
  WaConversationDetail, WaLookup, WaOverview, WaTemplate, Expense, Financials, Purchase, PurchaseItem, PurchaseStatus, Recipe, RecipeItem, Sale, SaleReceipt, SaleReturn, SaleItem, SaleStatus, StockPosition, Supplier, Unit,
} from '@/types/db';

export async function unwrap<T>(p: PromiseLike<{ data: unknown; error: unknown }>): Promise<T> {
  const { data, error } = await p;
  if (error) throw error;
  return data as T;
}

// ---------- cadastros ----------
export const useUnits = (storeId: string) =>
  useQuery({
    queryKey: ['units', storeId],
    queryFn: () => unwrap<Unit[]>(supabase.from('units').select('*').eq('store_id', storeId).order('code')),
    staleTime: 5 * 60_000,
  });

export const useCategories = (storeId: string) =>
  useQuery({
    queryKey: ['categories', storeId],
    queryFn: () => unwrap<Category[]>(supabase.from('categories').select('*').eq('store_id', storeId).order('sort_order').order('name')),
    staleTime: 5 * 60_000,
  });

export const useSuppliers = (storeId: string) =>
  useQuery({
    queryKey: ['suppliers', storeId],
    queryFn: () => unwrap<Supplier[]>(supabase.from('suppliers').select('*').eq('store_id', storeId).order('name')),
  });

export const useCustomers = (storeId: string, enabled = true) =>
  useQuery({
    queryKey: ['customers', storeId],
    enabled,
    queryFn: () => unwrap<CustomerSummary[]>(supabase.from('v_customer_summary').select('*').eq('store_id', storeId).order('name')),
  });

/** Pedidos de clientes com vencimento e ainda não recebidos (base dos alertas). */
export const useReceivables = (storeId: string) =>
  useQuery({
    queryKey: ['receivables', storeId],
    enabled: !!storeId,
    refetchInterval: 5 * 60_000,
    queryFn: () => unwrap<Receivable[]>(supabase.from('v_receivables').select('*').eq('store_id', storeId).order('due_date').limit(500)),
  });

export const useCustomer = (id?: string) =>
  useQuery({
    queryKey: ['customer', id],
    enabled: !!id,
    queryFn: () => unwrap<CustomerSummary>(supabase.from('v_customer_summary').select('*').eq('id', id!).single()),
  });

/** Lista completa de itens com saldo (uma loja tem dezenas/centenas de itens). */
export const useStockPosition = (storeId: string) =>
  useQuery({
    queryKey: ['stock', storeId],
    queryFn: () => unwrap<StockPosition[]>(supabase.from('v_stock_position').select('*').eq('store_id', storeId).order('name')),
  });

export const useProduct = (storeId: string, id?: string) =>
  useQuery({
    queryKey: ['stock', storeId, 'product', id],
    enabled: !!id,
    queryFn: () => unwrap<StockPosition>(supabase.from('v_stock_position').select('*').eq('id', id!).single()),
  });

export const useLots = (storeId: string, opts: { productId?: string; onlyOpen?: boolean } = {}) =>
  useQuery({
    queryKey: ['lots', storeId, opts],
    queryFn: () => {
      let q = supabase.from('v_lots').select('*').eq('store_id', storeId);
      if (opts.productId) q = q.eq('product_id', opts.productId);
      if (opts.onlyOpen !== false) q = q.gt('remaining_qty', 0);
      return unwrap<Lot[]>(q.order('expiry_date', { ascending: true, nullsFirst: false }).order('received_at'));
    },
  });

export const useRecipe = (storeId: string, productId?: string) =>
  useQuery({
    queryKey: ['recipe', storeId, productId],
    enabled: !!productId,
    queryFn: async () => {
      const recipe = await unwrap<Recipe | null>(supabase.from('recipes').select('*').eq('product_id', productId!).maybeSingle());
      const items = recipe
        ? await unwrap<RecipeItem[]>(supabase.from('recipe_items').select('*').eq('recipe_id', recipe.id).order('sort_order'))
        : [];
      return { recipe, items };
    },
  });

// ---------- movimentações ----------
export interface MovementFilters {
  productId?: string; direction?: Direction | ''; reason?: MovementReason | ''; userId?: string;
  from?: string; to?: string; categoryId?: string;
}
const PAGE = 25;

function applyMovementFilters<Q extends { eq: (c: string, v: unknown) => Q; gte: (c: string, v: unknown) => Q; lt: (c: string, v: unknown) => Q }>(q: Q, f: MovementFilters): Q {
  if (f.productId) q = q.eq('product_id', f.productId);
  if (f.direction) q = q.eq('direction', f.direction);
  if (f.reason) q = q.eq('reason', f.reason);
  if (f.userId) q = q.eq('created_by', f.userId);
  if (f.categoryId) q = q.eq('category_id', f.categoryId);
  if (f.from) q = q.gte('occurred_at', `${f.from}T00:00:00-03:00`);
  if (f.to) q = q.lt('occurred_at', new Date(new Date(`${f.to}T00:00:00-03:00`).getTime() + 86_400_000).toISOString());
  return q;
}

export const useMovements = (storeId: string, f: MovementFilters, page: number) =>
  useQuery({
    queryKey: ['movements', storeId, f, page],
    placeholderData: keepPreviousData,
    queryFn: async () => {
      const q = applyMovementFilters(supabase.from('v_movements').select('*', { count: 'exact' }).eq('store_id', storeId), f)
        .order('occurred_at', { ascending: false }).order('created_at', { ascending: false })
        .range((page - 1) * PAGE, page * PAGE - 1);
      const { data, error, count } = await q;
      if (error) throw error;
      return { rows: (data ?? []) as Movement[], total: count ?? 0, pages: Math.max(1, Math.ceil((count ?? 0) / PAGE)) };
    },
  });

/** Busca todas as movimentações filtradas (para CSV/relatório). Limite de segurança: 10 mil. */
export async function fetchAllMovements(storeId: string, f: MovementFilters) {
  const rows: Movement[] = [];
  for (let from = 0; from < 10_000; from += 1000) {
    const { data, error } = await applyMovementFilters(supabase.from('v_movements').select('*').eq('store_id', storeId), f)
      .order('occurred_at', { ascending: false }).range(from, from + 999);
    if (error) throw error;
    rows.push(...((data ?? []) as Movement[]));
    if (!data || data.length < 1000) break;
  }
  return rows;
}

// ---------- vendas ----------
export interface SaleFilters { from?: string; to?: string; status?: SaleStatus | ''; channel?: string; customerId?: string }

function applySaleFilters<Q>(query: Q, f: SaleFilters): Q {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  let q = query as any;
  if (f.status) q = q.eq('status', f.status);
  if (f.customerId) q = q.eq('customer_id', f.customerId);
  if (f.channel) q = q.eq('channel', f.channel);
  if (f.from) q = q.gte('sold_at', `${f.from}T00:00:00-03:00`);
  if (f.to) q = q.lt('sold_at', new Date(new Date(`${f.to}T00:00:00-03:00`).getTime() + 86_400_000).toISOString());
  return q as Q;
}

export const useSales = (storeId: string, f: SaleFilters, page: number) =>
  useQuery({
    queryKey: ['sales', storeId, f, page],
    placeholderData: keepPreviousData,
    queryFn: async () => {
      const q = applySaleFilters(supabase.from('sales').select('*, profiles:created_by(full_name), customers(code, name)', { count: 'exact' }).eq('store_id', storeId), f);
      const { data, error, count } = await q.order('sold_at', { ascending: false }).range((page - 1) * PAGE, page * PAGE - 1);
      if (error) throw error;
      return { rows: (data ?? []) as Sale[], total: count ?? 0, pages: Math.max(1, Math.ceil((count ?? 0) / PAGE)) };
    },
  });

/** Todas as vendas filtradas (não só a página), com o necessário para somar. */
export const useSalesForTotals = (storeId: string, f: SaleFilters) =>
  useQuery({
    queryKey: ['sales', storeId, 'totals', f],
    queryFn: async () => {
      const rows: TotalsSale[] = [];
      for (let start = 0; ; start += 1000) {
        const q = applySaleFilters(supabase.from('sales').select('channel, sold_at, status, total, returned_amount').eq('store_id', storeId), f);
        const page = await unwrap<TotalsSale[]>(q.order('id').range(start, start + 999));
        rows.push(...page);
        if (page.length < 1000) return rows;
      }
    },
  });

export const useSale = (id?: string) =>
  useQuery({
    queryKey: ['sale', id],
    enabled: !!id,
    queryFn: async () => {
      const sale = await unwrap<Sale>(supabase.from('sales').select('*, profiles:created_by(full_name), customers(code, name)').eq('id', id!).single());
      const items = await unwrap<SaleItem[]>(supabase.from('sale_items').select('*, products(name, units(code))').eq('sale_id', id!).order('sort_order'));
      const receipts = await unwrap<SaleReceipt[]>(supabase.from('sale_receipts').select('*, profiles:created_by(full_name)').eq('sale_id', id!).order('received_at').order('created_at'));
      const returns = await unwrap<SaleReturn[]>(supabase.from('sale_returns').select('*, profiles:created_by(full_name), sale_return_items(sale_item_id, quantity)').eq('sale_id', id!).order('returned_at'));
      return { sale, items, receipts, returns };
    },
  });

// ---------- compras ----------
export const usePurchases = (storeId: string, f: { status?: PurchaseStatus | ''; supplierId?: string; from?: string; to?: string }, page: number) =>
  useQuery({
    queryKey: ['purchases', storeId, f, page],
    placeholderData: keepPreviousData,
    queryFn: async () => {
      let q = supabase.from('purchases').select('*, suppliers(name)', { count: 'exact' }).eq('store_id', storeId);
      if (f.status) q = q.eq('status', f.status);
      if (f.supplierId) q = q.eq('supplier_id', f.supplierId);
      if (f.from) q = q.gte('purchase_date', f.from);
      if (f.to) q = q.lte('purchase_date', f.to);
      const { data, error, count } = await q.order('purchase_date', { ascending: false }).order('number', { ascending: false })
        .range((page - 1) * PAGE, page * PAGE - 1);
      if (error) throw error;
      return { rows: (data ?? []) as Purchase[], total: count ?? 0, pages: Math.max(1, Math.ceil((count ?? 0) / PAGE)) };
    },
  });

export const usePurchase = (id?: string) =>
  useQuery({
    queryKey: ['purchase', id],
    enabled: !!id,
    queryFn: async () => {
      const purchase = await unwrap<Purchase>(supabase.from('purchases').select('*, suppliers(name)').eq('id', id!).single());
      const items = await unwrap<PurchaseItem[]>(
        supabase.from('purchase_items').select('*, products(name, sku, track_expiry, units(code))').eq('purchase_id', id!).order('sort_order'));
      return { purchase, items };
    },
  });

// ---------- inventário ----------
export const useInventoryCounts = (storeId: string) =>
  useQuery({
    queryKey: ['inventory', storeId],
    queryFn: () => unwrap<(InventoryCount & { inventory_count_items: { count: number }[] })[]>(
      supabase.from('inventory_counts').select('*, inventory_count_items(count)').eq('store_id', storeId).order('created_at', { ascending: false }).limit(100)),
  });

export const useInventoryCount = (id?: string) =>
  useQuery({
    queryKey: ['inventory-count', id],
    enabled: !!id,
    queryFn: async () => {
      const count = await unwrap<InventoryCount>(supabase.from('inventory_counts').select('*').eq('id', id!).single());
      const items = await unwrap<InventoryCountItem[]>(supabase.from('inventory_count_items').select('*').eq('inventory_count_id', id!));
      return { count, items };
    },
  });

// ---------- dashboard / relatórios ----------
export const useDashboard = (storeId: string, from: string, to: string) =>
  useQuery({
    queryKey: ['dashboard', storeId, from, to],
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<Dashboard>(supabase.rpc('get_dashboard', { p_store: storeId, p_from: from, p_to: to })),
  });

// Todos os produtos vendidos no período (o top_products do dashboard só traz os 8 maiores por receita).
export const useProductSales = (storeId: string, from: string, to: string) =>
  useQuery({
    queryKey: ['dashboard', storeId, from, to, 'products'],
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<ProductSale[]>(supabase.rpc('report_product_sales', { p_store: storeId, p_from: from, p_to: to })),
  });

export const useExpenses = (storeId: string, enabled = true) =>
  useQuery({
    queryKey: ['expenses', storeId],
    enabled,
    queryFn: () => unwrap<Expense[]>(supabase.from('expenses').select('*').eq('store_id', storeId).order('expense_date', { ascending: false })),
  });

export const useFinancials = (storeId: string, from: string, to: string, enabled = true) =>
  useQuery({
    queryKey: ['financials', storeId, from, to],
    enabled,
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<Financials>(supabase.rpc('get_financials', { p_store: storeId, p_from: from, p_to: to })),
  });

/** Vendas de app que ainda podem ter repasse a cair: até 120 dias atrás (limite das regras de repasse). */
export const usePayoutSales = (storeId: string) =>
  useQuery({
    queryKey: ['financials', storeId, 'payouts', todayISO()],
    queryFn: async () => {
      const since = `${addDaysISO(todayISO(), -120)}T00:00:00-03:00`;
      const rows: PayoutSale[] = [];
      for (let start = 0; ; start += 1000) {
        const page = await unwrap<PayoutSale[]>(supabase.from('sales').select('channel, sold_at, total, returned_amount')
          .eq('store_id', storeId).eq('status', 'confirmed').is('due_date', null).in('channel', [...APP_CHANNELS])
          .gte('sold_at', since).order('id').range(start, start + 999));
        rows.push(...page);
        if (page.length < 1000) return rows;
      }
    },
  });

// ---------- usuários ----------
export const useMembers = (storeId: string) =>
  useQuery({
    queryKey: ['members', storeId],
    queryFn: () => unwrap<{ user_id: string; role: MemberRole; active: boolean; created_at: string; profiles: { full_name: string | null; email: string | null } }[]>(
      supabase.from('store_members').select('user_id, role, active, created_at, profiles(full_name, email)').eq('store_id', storeId).order('created_at')),
  });

export const useInvites = (storeId: string, enabled: boolean) =>
  useQuery({
    queryKey: ['invites', storeId],
    enabled,
    queryFn: () => unwrap<{ id: string; email: string; role: MemberRole; created_at: string }[]>(
      supabase.from('store_invites').select('id, email, role, created_at').eq('store_id', storeId).is('accepted_at', null).order('created_at')),
  });

export const useAuditLogs = (storeId: string, enabled: boolean) =>
  useQuery({
    queryKey: ['audit', storeId],
    enabled,
    queryFn: () => unwrap<AuditLog[]>(supabase.from('audit_logs').select('*').eq('store_id', storeId).order('created_at', { ascending: false }).limit(200)),
  });

// ---------- leads B2B (só administradores; ver migration 018) ----------
export const useLeads = (enabled: boolean) =>
  useQuery({
    queryKey: ['b2b-leads'],
    enabled,
    refetchInterval: 2 * 60_000,
    queryFn: () => unwrap<B2BLead[]>(supabase.rpc('list_b2b_leads')),
  });

// ---------- WhatsApp ----------
export const useWaOverview = (storeId: string, enabled = true) =>
  useQuery({
    queryKey: ['wa-overview', storeId],
    enabled: enabled && !!storeId,
    refetchInterval: 8_000,
    refetchIntervalInBackground: true, // o aviso de mensagem nova precisa chegar com a aba em segundo plano
    queryFn: () => unwrap<WaOverview>(supabase.rpc('admin_wa_overview', { p_store: storeId })),
  });

export const useWaConversation = (storeId: string, id?: string | null) =>
  useQuery({
    queryKey: ['wa-conversation', storeId, id],
    enabled: !!storeId && !!id,
    refetchInterval: 4_000,
    queryFn: () => unwrap<WaConversationDetail>(supabase.rpc('admin_wa_conversation', { p_store: storeId, p_id: id })),
  });

export const useWaTemplates = (storeId: string) =>
  useQuery({
    queryKey: ['wa-templates', storeId],
    queryFn: () => unwrap<WaTemplate[]>(supabase.rpc('wa_templates', { p_store: storeId })),
  });

export const useWaLookup = (storeId: string, phone: string, leadId?: string, customerId?: string) =>
  useQuery({
    queryKey: ['wa-lookup', storeId, phone, leadId, customerId],
    enabled: !!storeId && phone.replace(/\D/g, '').length >= 10,
    queryFn: () => unwrap<WaLookup>(supabase.rpc('admin_wa_lookup', { p_store: storeId, p_phone: phone, p_lead: leadId ?? null, p_customer: customerId ?? null })),
  });

// ---------- comercial (representantes, carteira) ----------
export const useRepresentatives = (storeId: string, enabled = true) =>
  useQuery({
    queryKey: ['representatives', storeId],
    enabled: enabled && !!storeId,
    queryFn: () => unwrap<Representative[]>(supabase.rpc('admin_list_representatives', { p_store: storeId })),
  });

export const useLeadHistory = (scope: 'admin' | 'rep', storeId: string, leadId: string) =>
  useQuery({
    queryKey: ['lead-history', scope, storeId, leadId],
    enabled: !!storeId,
    queryFn: () => unwrap<CommercialActivity[]>(supabase.rpc(`${scope}_lead_history`, { p_store: storeId, p_lead: leadId })),
  });

export const useRepLeads = (storeId: string) =>
  useQuery({
    queryKey: ['rep-leads', storeId],
    refetchInterval: 2 * 60_000,
    queryFn: () => unwrap<B2BLead[]>(supabase.rpc('rep_list_leads', { p_store: storeId })),
  });

export const useRepCustomers = (storeId: string) =>
  useQuery({
    queryKey: ['rep-customers', storeId],
    queryFn: () => unwrap<RepCustomer[]>(supabase.rpc('rep_list_customers', { p_store: storeId })),
  });

export const useRepOrders = (storeId: string, customerId: string) =>
  useQuery({
    queryKey: ['rep-orders', storeId, customerId],
    queryFn: () => unwrap<RepOrder[]>(supabase.rpc('rep_customer_orders', { p_store: storeId, p_customer: customerId })),
  });

// ---------- pedidos ----------
export const useOrders = (scope: 'staff' | 'rep', storeId: string, enabled = true) =>
  useQuery({
    queryKey: ['orders', scope, storeId],
    enabled: enabled && !!storeId,
    refetchInterval: 2 * 60_000,
    queryFn: () => unwrap<Order[]>(supabase.rpc(`${scope}_list_orders`, { p_store: storeId })),
  });

export const useOrder = (scope: 'staff' | 'rep', storeId: string, id: string | null) =>
  useQuery({
    queryKey: ['order', scope, storeId, id],
    enabled: !!id,
    queryFn: () => unwrap<OrderDetail>(supabase.rpc(`${scope}_get_order`, { p_store: storeId, p_order: id })),
  });

export const useOrderCheck = (storeId: string, id: string, enabled: boolean) =>
  useQuery({
    queryKey: ['order-check', storeId, id],
    enabled,
    queryFn: () => unwrap<OrderCheck>(supabase.rpc('admin_check_order', { p_store: storeId, p_order: id })),
  });

export const useRepProducts = (storeId: string) =>
  useQuery({
    queryKey: ['rep-products', storeId],
    queryFn: () => unwrap<{ max_discount_pct: number; products: OrderProduct[] }>(supabase.rpc('rep_list_products', { p_store: storeId })),
  });

// ---------- indicadores e notificações ----------
export const useCommercialDashboard = (storeId: string, filters: Record<string, string | null>) =>
  useQuery({
    queryKey: ['commercial', storeId, filters],
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<AdminCommercialMetrics>(supabase.rpc('admin_commercial_dashboard', { p_store: storeId, ...filters })),
  });

export const useRepDashboard = (storeId: string, from: string, to: string) =>
  useQuery({
    queryKey: ['rep-dashboard', storeId, from, to],
    placeholderData: keepPreviousData,
    queryFn: () => unwrap<CommercialMetrics>(supabase.rpc('rep_dashboard', { p_store: storeId, p_from: from, p_to: to })),
  });

/** As 30 mais recentes; o RLS devolve só as do usuário. */
export const useNotifications = (storeId: string) =>
  useQuery({
    queryKey: ['notifications', storeId],
    enabled: !!storeId,
    refetchInterval: 60_000,
    queryFn: () => unwrap<AppNotification[]>(supabase.from('notifications').select('*').eq('store_id', storeId).order('id', { ascending: false }).limit(30)),
  });

export function useMarkNotifications(storeId: string) {
  const qc = useQueryClient();
  return useMutation({
    /** sem id, marca todas */
    mutationFn: (id?: number) => {
      const q = supabase.from('notifications').update({ read_at: new Date().toISOString() }).eq('store_id', storeId).is('read_at', null);
      return unwrap(id == null ? q : q.eq('id', id));
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['notifications', storeId] }),
  });
}

// ---------- escrita ----------
/** Chama uma função RPC do banco e atualiza todas as telas em caso de sucesso. */
export function useRpc<TArgs extends Record<string, unknown>, TResult = unknown>(fn: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (args: TArgs) => unwrap<TResult>(supabase.rpc(fn, args)),
    onSuccess: () => qc.invalidateQueries(),
  });
}

/** Mutação genérica (insert/update em cadastros), com invalidação global. */
export function useWrite<TArgs, TResult = unknown>(fn: (args: TArgs) => PromiseLike<{ data: unknown; error: unknown }>) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (args: TArgs) => unwrap<TResult>(fn(args)),
    onSuccess: () => qc.invalidateQueries(),
  });
}
