// Tipos que espelham o esquema do banco (supabase/migrations).
export type MemberRole = 'admin' | 'operator' | 'representative';
export type ItemType = 'resale' | 'ingredient' | 'packaging' | 'consumable' | 'finished';
export type StockMode = 'stock' | 'recipe';
export type Direction = 'in' | 'out';
export type MovementReason =
  | 'purchase' | 'manual_entry' | 'initial_stock' | 'return_in'
  | 'sale' | 'internal_use' | 'loss' | 'expired' | 'damage' | 'return_out'
  | 'inventory_adjustment' | 'reversal' | 'sale_cancel' | 'purchase_cancel';
export type PurchaseStatus = 'draft' | 'received' | 'cancelled';
export type SaleStatus = 'confirmed' | 'cancelled';
export type SaleChannel = 'balcao' | 'indicacao' | 'revenda' | 'ifood' | '99food' | 'keeta';
export type PaymentMethod = 'cash' | 'pix' | 'debit' | 'credit' | 'app' | 'invoiced' | 'transfer' | 'other';
export type InventoryStatus = 'open' | 'confirmed' | 'cancelled';
export type StockStatus = 'ok' | 'low' | 'out' | 'over' | 'recipe';

export interface Store {
  id: string;
  name: string;
  legal_name: string | null;
  phone: string | null;
  address: string | null;
  logo_path: string | null;
  timezone: string;
  allow_negative_stock: boolean;
  expiry_alert_days: number[];
  low_stock_alerts: boolean;
  display_prefs: { page_size?: number };
  payout_rules: Record<string, unknown>;
  max_order_discount_pct: number;
  created_at: string;
  updated_at: string;
}

export interface Profile { id: string; full_name: string | null; email: string | null }

export interface Membership {
  store_id: string;
  user_id: string;
  role: MemberRole;
  active: boolean;
  stores?: Store;
  profiles?: Profile;
}

export interface Unit { id: string; store_id: string; code: string; name: string; allows_decimal: boolean; active: boolean }
export interface Category { id: string; store_id: string; name: string; color: string | null; sort_order: number; active: boolean }

export interface Supplier {
  id: string;
  store_id: string;
  name: string;
  contact_name: string | null;
  phone: string | null;
  email: string | null;
  document: string | null;
  state_registration: string | null;
  address: string | null;
  notes: string | null;
  active: boolean;
  created_at: string;
  updated_at: string;
}

export interface Product {
  id: string;
  store_id: string;
  sku: string;
  barcode: string | null;
  name: string;
  description: string | null;
  category_id: string | null;
  item_type: ItemType;
  unit_id: string;
  stock_mode: StockMode;
  min_stock: number;
  max_stock: number | null;
  cost_price: number;
  sale_price: number | null;
  default_supplier_id: string | null;
  track_lots: boolean;
  track_expiry: boolean;
  active: boolean;
  is_demo: boolean;
  created_at: string;
  updated_at: string;
}

/** Linha da view v_stock_position */
export interface StockPosition extends Product {
  category_name: string | null;
  category_color: string | null;
  unit_code: string;
  allows_decimal: boolean;
  supplier_name: string | null;
  quantity: number;
  unit_cost: number;
  stock_value: number;
  last_movement_at: string | null;
  stock_status: StockStatus;
  next_expiry: string | null;
}

export interface Lot {
  id: string;
  store_id: string;
  product_id: string;
  lot_code: string | null;
  received_qty: number;
  remaining_qty: number;
  received_at: string;
  expiry_date: string | null;
  supplier_id: string | null;
  unit_cost: number;
  product_name: string;
  sku: string;
  unit_code: string;
  supplier_name: string | null;
  days_to_expiry: number | null;
}

export interface Movement {
  id: string;
  store_id: string;
  product_id: string;
  direction: Direction;
  reason: MovementReason;
  quantity: number;
  unit_cost: number;
  total_cost: number;
  balance_after: number;
  lot_id: string | null;
  supplier_id: string | null;
  document_ref: string | null;
  notes: string | null;
  occurred_at: string;
  purchase_id: string | null;
  sale_id: string | null;
  inventory_count_id: string | null;
  reverses_movement_id: string | null;
  reversed_by_movement_id: string | null;
  negative_override: boolean;
  created_by: string | null;
  created_at: string;
  product_name: string;
  sku: string;
  unit_code: string;
  created_by_name: string | null;
  supplier_name: string | null;
  lot_code: string | null;
  lot_expiry: string | null;
}

export interface Purchase {
  id: string;
  store_id: string;
  number: number;
  supplier_id: string | null;
  purchase_date: string;
  received_date: string | null;
  document_number: string | null;
  status: PurchaseStatus;
  subtotal: number;
  discount: number;
  freight: number;
  total: number;
  notes: string | null;
  created_at: string;
  received_at: string | null;
  cancel_reason: string | null;
  suppliers?: { name: string } | null;
}

export interface PurchaseItem {
  id: string;
  purchase_id: string;
  product_id: string;
  quantity: number;
  unit_cost: number;
  discount: number;
  total: number;
  landed_unit_cost: number | null;
  lot_code: string | null;
  expiry_date: string | null;
  products?: { name: string; sku: string; track_expiry: boolean; units: { code: string } };
}

export type PersonType = 'pf' | 'pj';

export interface Customer {
  id: string;
  store_id: string;
  representative_id: string | null;
  lead_id: string | null;
  city: string | null;
  state: string | null;
  code: string;
  person_type: PersonType;
  name: string;
  trade_name: string | null;
  document: string | null;
  contact_name: string | null;
  phone_landline: string | null;
  phone_mobile: string | null;
  website: string | null;
  email: string | null;
  address: string | null;
  payment_method: PaymentMethod | null;
  payment_terms: string | null;
  payment_day: number | null;
  notes: string | null;
  active: boolean;
  created_at: string;
  updated_at: string;
}

export interface CustomerSummary extends Customer {
  orders_count: number;
  total_spent: number;
  avg_ticket: number;
  last_order_at: string | null;
  open_amount: number;
  overdue_amount: number;
  next_due_date: string | null;
}

export interface Receivable {
  sale_id: string;
  store_id: string;
  number: number;
  sold_at: string;
  total: number;
  due_date: string;
  received_amount: number;
  open_amount: number;
  customer_id: string;
  customer_code: string;
  customer_name: string;
  customer_trade_name: string | null;
}

export interface SaleReceipt {
  id: string;
  sale_id: string;
  amount: number;
  received_at: string;
  payment_method: PaymentMethod | null;
  notes: string | null;
  reverses_receipt_id: string | null;
  return_id: string | null;
  profiles?: { full_name: string | null } | null;
}

export interface SaleReturn {
  id: string;
  returned_at: string;
  reason: string;
  restocked: boolean;
  total_amount: number;
  refund_amount: number;
  sale_return_items: { sale_item_id: string; quantity: number }[];
  profiles?: { full_name: string | null } | null;
}

export interface Sale {
  id: string;
  store_id: string;
  number: number;
  sold_at: string;
  status: SaleStatus;
  subtotal: number;
  discount: number;
  total: number;
  cost_total: number;
  cost_complete: boolean;
  payment_method: PaymentMethod | null;
  channel: string;
  external_ref: string | null;
  customer_id: string | null;
  due_date: string | null;
  paid_at: string | null;
  received_amount: number;
  returned_amount: number;
  returned_cost: number;
  notes: string | null;
  created_by: string | null;
  cancelled_at: string | null;
  cancel_reason: string | null;
  profiles?: { full_name: string | null } | null;
  customers?: { code: string; name: string } | null;
}

export interface SaleItem {
  id: string;
  sale_id: string;
  product_id: string;
  quantity: number;
  unit_price: number;
  discount: number;
  total: number;
  cost_total: number;
  cost_known: boolean;
  products?: { name: string; units: { code: string } };
}

export interface Recipe { id: string; store_id: string; product_id: string; yield_qty: number; notes: string | null; active: boolean }
export interface RecipeItem { id: string; recipe_id: string; ingredient_id: string; quantity: number; loss_pct: number; sort_order: number }

export interface InventoryCount {
  id: string;
  store_id: string;
  number: number;
  status: InventoryStatus;
  notes: string | null;
  created_at: string;
  confirmed_at: string | null;
}
export interface InventoryCountItem {
  id: string;
  product_id: string;
  theoretical_qty: number | null;
  counted_qty: number;
  difference: number | null;
  reason: string | null;
}

export interface AuditLog {
  id: number;
  user_id: string | null;
  action: string;
  entity: string;
  entity_id: string | null;
  details: Record<string, unknown>;
  created_at: string;
}

export interface Dashboard {
  period: { from: string; to: string; today: string };
  kpis: {
    active_skus: number;
    stock_skus: number;
    qty_by_unit: { unit: string; quantity: number; skus: number }[];
    stock_value: number;
    below_min: number;
    out_of_stock: number;
    expiring_lots: number;
    expired_lots: number;
    purchases_count: number;
    purchases_total: number;
    sales_count: number;
    revenue: number;
    cogs: number;
    cost_complete: boolean;
    sales_missing_cost: number;
    avg_ticket: number;
  };
  daily: {
    day: string; in_value: number; out_value: number; in_count: number; out_count: number;
    revenue: number; sales: number; stock_value: number;
  }[];
  top_products: { product_id: string; name: string; unit: string; quantity: number; revenue: number }[];
  by_category: { category: string; color: string | null; value: number; skus: number }[];
  critical: { id: string; name: string; unit: string; quantity: number; min_stock: number; status: StockStatus }[];
  expiring: { lot_id: string; product_id: string; name: string; lot_code: string | null; remaining: number; unit: string; expiry_date: string; days: number }[];
  recent: { id: string; product: string; direction: Direction; reason: MovementReason; quantity: number; unit: string; occurred_at: string; user: string | null }[];
}

/** Linha de report_product_sales (campos usados na tela). */
export interface ProductSale { product_id: string; name: string; unit: string; quantity: number; revenue: number }

/** Retorno de get_financials (somente administradores). */
export type ExpenseCategory = 'rent' | 'payroll' | 'utilities' | 'internet' | 'taxes' | 'marketing' | 'maintenance' | 'equipment' | 'fees' | 'other';
export interface Expense {
  id: string; store_id: string; description: string; category: ExpenseCategory; amount: number; expense_date: string;
  recurrence: 'none' | 'monthly'; ends_on: string | null; notes: string | null; created_at: string;
}
export interface FinRow { revenue: number; cogs: number; cost_complete: boolean }
export interface Financials {
  period: { from: string; to: string; today: string };
  kpis: {
    sales_count: number; gross_revenue: number; discounts: number; revenue: number; returns: number; cogs: number;
    cost_complete: boolean; sales_missing_cost: number; avg_ticket: number; items_sold: number;
    losses: number; internal_use: number;
    purchases_count: number; purchases_total: number; purchases_freight: number; purchases_discounts: number;
    received_in_period: number; receivable_open: number; receivable_overdue: number; receivable_due_7d: number; receivable_count: number;
    stock_value: number;
    expenses_total: number; expenses_recurring: number; expenses_oneoff: number;
  };
  daily: { day: string; sales: number; revenue: number; cogs: number; purchases: number }[];
  by_product: (FinRow & { product_id: string; name: string; sku: string; category: string; unit: string; quantity: number; sales: number })[];
  by_category: (FinRow & { name: string; quantity: number })[];
  by_channel: (FinRow & { key: string; sales: number })[];
  by_payment: (FinRow & { key: string; sales: number })[];
  expenses: { category: ExpenseCategory; value: number; count: number }[];
  losses: { reason: MovementReason; value: number; count: number }[];
  pricing: { product_id: string; name: string; sku: string; unit: string; category: string; sale_price: number; recipe: boolean; cost: number | null }[];
}

// ---------- leads B2B (landing page) ----------
export type LeadStatus = 'new' | 'contacted' | 'qualified' | 'waiting' | 'won' | 'lost';
export interface B2BLead {
  id: string;
  created_at: string;
  status: LeadStatus;
  contact_name: string;
  whatsapp: string;
  email: string | null;
  business_name: string;
  cnpj: string | null;
  // nulos só em leads cadastrados à mão; os do site sempre trazem tudo
  segment: 'acaiteria' | 'sorveteria' | 'restaurante' | 'lanchonete' | 'mercado' | 'cafeteria' | 'distribuidor' | 'outro' | null;
  city: string | null;
  state: string | null;
  has_business: 'operating' | 'planning' | null;
  monthly_volume: 'up_to_50' | '50_to_100' | '100_to_300' | '300_to_500' | 'over_500' | 'unknown' | null;
  message: string | null;
  source: string | null;
  campaign: string | null;
  internal_note: string | null;
  status_changed_at: string | null;
  customer_id: string | null;
  store_id: string | null;
  representative_id: string | null;
  assigned_at: string | null;
  assigned_by: string | null;
  origin: LeadOrigin;
  // preenchidos pela pré-qualificação do WhatsApp
  qualification_status: QualificationStatus | null;
  interested_products: ProductInterest[] | null;
  monthly_purchase_range: PurchaseRange | null;
  purchase_frequency: PurchaseFrequency | null;
  phone_e164: string | null;
  out_of_coverage: boolean;
  is_test: boolean;
  consent_at?: string | null;
  consent_version?: string | null;
}
export type LeadOrigin = 'landing' | 'admin' | 'representative' | 'whatsapp';

export type QualificationStatus = 'in_progress' | 'qualified' | 'needs_human' | 'incomplete';
export type ProductInterest = 'acai_sorvetes' | 'batatas' | 'salgados' | 'polpas' | 'outros' | 'catalogo';
export type PurchaseRange = 'up_to_500' | '500_1500' | '1500_3000' | '3000_5000' | 'over_5000' | 'unknown';
export type PurchaseFrequency = 'weekly' | 'biweekly' | 'monthly' | 'occasional' | 'starting' | 'unknown';
export type WaSource = 'organic' | 'meta_ads' | 'referral' | 'manual' | 'site';

export interface WaTemplate {
  name: string; language: string; category: string | null; body: string; header: string | null; footer: string | null;
  variables: { component: 'header' | 'body'; key: string }[]; supported: boolean;
}
export interface WaLookup {
  valid: boolean;
  denied?: boolean;
  lead?: { id: string; contact_name: string; business_name: string } | null;
  customer?: { id: string; code: string; name: string; contact_name: string | null } | null;
  conversation?: { id: string; opted_out: boolean; window_open: boolean } | null;
  representative_name?: string | null;
}

export interface WaSettings {
  enabled: boolean; company_name: string; privacy_policy_url: string | null; privacy_notice_version: string;
  coverage_areas: string[]; session_timeout_hours: number;
  lp_enabled: boolean; lp_template: string; catalog_path: string | null; catalog_name: string | null;
  last_check_at: string | null; last_check_ok: boolean | null; last_check_detail: string | null;
  last_webhook_at: string | null; last_success_at: string | null; last_error_at: string | null; last_error: string | null;
}
export interface WaConversation {
  id: string; is_test: boolean; wa_id: string; phone: string | null; profile_name: string | null; lead_id: string | null; customer_id: string | null;
  step: string; mode: 'bot' | 'human'; qualification_status: QualificationStatus; opted_out_at: string | null; handoff_reason: string | null;
  source: WaSource; consent_at: string | null; privacy_notice_version: string | null; first_message_at: string; last_inbound_at: string | null; updated_at: string;
}
export interface WaConversationRow extends WaConversation {
  contact_name: string | null; business_name: string | null; assigned_to: string | null; representative_name: string | null; last_message: string | null; last_direction: 'in' | 'out' | null; failed_count: number;
}
export interface WaMessage {
  id: number; direction: 'in' | 'out'; body: string; status: string; error: string | null; created_at: string; author_name: string | null;
  payload: { options?: { id: string; title: string }[] } | null;
  media?: WaMedia | null;
}
export interface WaMedia {
  kind: 'image' | 'audio' | 'document' | 'video'; path?: string; mime: string | null; filename: string | null;
  size?: number; voice?: boolean; caption?: string | null; too_large?: boolean;
}
export interface WaOverview { status: 'not_connected' | 'connected' | 'attention'; settings: WaSettings; conversations: WaConversationRow[] }
export interface WaConversationDetail {
  conversation: WaConversation & { answers: Record<string, { value: unknown; state?: string | null; raw: string; skipped?: boolean }>; referral: Record<string, string> | null };
  window_open: boolean; assigned_name: string | null; representative_name: string | null; order_customer_id: string | null; messages: WaMessage[];
}

export interface Representative {
  id: string; user_id: string | null; name: string; email: string; phone: string | null; created_at: string;
  status: 'active' | 'inactive' | 'pending';
  leads_count: number; open_leads_count: number; converted_count: number;
}
export interface CommercialActivity {
  id: number; kind: 'created' | 'status' | 'assignment' | 'conversion' | 'note' | 'transfer';
  details: { from?: string | null; to?: string | null; origin?: LeadOrigin; representative?: string | null };
  note: string | null; created_at: string; user_name: string | null;
}
export interface RepCustomer {
  id: string; code: string; person_type: PersonType; name: string; trade_name: string | null; document: string | null;
  contact_name: string | null; phone_mobile: string | null; phone_landline: string | null; email: string | null; website: string | null;
  address: string | null; city: string | null; state: string | null; active: boolean; created_at: string;
  origin: LeadOrigin | null; orders_count: number; last_order_at: string | null;
}
export interface RepOrder { id: string; number: number; sold_at: string; total: number; status: SaleStatus }

// ---------- pedidos (solicitações comerciais) ----------
export type OrderStatus = 'DRAFT' | 'PENDING_APPROVAL' | 'NEEDS_REVISION' | 'APPROVED' | 'REJECTED' | 'PROCESSING' | 'SHIPPED' | 'DELIVERED' | 'CANCELLED';
export interface Order {
  id: string; number: number; status: OrderStatus; customer_id: string; customer_name: string; customer_code: string; representative_id: string | null; representative_name: string | null;
  subtotal: number; discount: number; total: number; notes: string | null; delivery_address: string | null; commercial_terms: string | null;
  created_at: string; submitted_at: string | null; approved_at: string | null; converted_sale_id: string | null; sale_number: number | null;
}
export interface OrderItem { product_id: string; name: string; unit: string; allows_decimal: boolean; quantity: number; unit_price: number; discount: number; subtotal: number }
export interface OrderEvent { id: number; action: string; previous_status: OrderStatus | null; new_status: OrderStatus; notes: string | null; created_at: string; user_name: string | null }
export interface OrderDetail extends Order { items: OrderItem[]; events: OrderEvent[] }
export interface OrderProduct { id: string; name: string; unit: string; allows_decimal: boolean; sale_price: number }
export interface OrderCheck {
  negative_allowed: boolean; problems: string[];
  price_changes: { name: string; order_price: number; current_price: number | null }[];
  shortages: { name: string; unit: string; required: number; available: number }[];
}

// ---------- indicadores e notificações ----------
export interface CommercialNow {
  leads_assigned: number; leads_unassigned: number; leads_negotiating: number; leads_converted: number;
  active_customers: number; pending_orders: number; approved_orders: number;
}
export interface CommercialPeriod {
  leads: number; converted: number; conversion_rate: number | null;
  orders_sent: number; orders_pending: number; orders_approved: number; orders_value: number;
  sales_count: number; sales_value: number;
}
export interface CommercialPoint { bucket: string; leads: number; converted: number; orders: number; orders_value: number; sales_value: number }
export interface CommercialRep {
  id: string; name: string; active: boolean; leads: number; converted: number; conversion_rate: number | null; customers: number;
  orders_pending: number; orders_approved: number; orders_value: number; sales_count: number; sales_value: number;
}
export interface CommercialMetrics { unit: 'day' | 'month'; now: CommercialNow; period: CommercialPeriod; series: CommercialPoint[] }
export interface AdminCommercialMetrics extends CommercialMetrics { active_representatives: number; by_rep: CommercialRep[] }
export interface AppNotification { id: number; kind: string; title: string; body: string | null; link: string | null; created_at: string; read_at: string | null }
