-- =====================================================================
-- Migration 026: solicitações de pedido (orders)
-- Rollback: supabase/rollback/20261013000026_rollback.sql
--
-- Um pedido NÃO é uma venda: não baixa estoque nem gera faturamento. Só vira venda pela conversão (027).
-- As tabelas não têm grants: tudo passa pelas funções, que conferem perfil, dono e situação.
-- =====================================================================
alter table public.stores
  add column max_order_discount_pct numeric(5,2) not null default 0
  constraint max_order_discount_range check (max_order_discount_pct between 0 and 100);
grant update (max_order_discount_pct) on public.stores to authenticated;

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  number bigint not null,
  customer_id uuid not null,
  representative_id uuid not null,
  status text not null default 'DRAFT' check (status in
    ('DRAFT', 'PENDING_APPROVAL', 'NEEDS_REVISION', 'APPROVED', 'REJECTED', 'PROCESSING', 'SHIPPED', 'DELIVERED', 'CANCELLED')),
  subtotal numeric(14,2) not null default 0 check (subtotal >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  total numeric(14,2) not null default 0 check (total >= 0),
  notes text check (notes is null or length(notes) <= 1000),
  delivery_address text check (delivery_address is null or length(delivery_address) <= 400),
  commercial_terms text check (commercial_terms is null or length(commercial_terms) <= 200),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  submitted_at timestamptz,
  approved_at timestamptz,
  approved_by uuid references public.profiles(id) on delete set null,
  converted_sale_id uuid unique references public.sales(id),
  unique (id, store_id),
  unique (store_id, number),
  foreign key (customer_id, store_id) references public.customers(id, store_id),
  foreign key (representative_id, store_id) references public.representatives(id, store_id),
  constraint orders_discount_le_subtotal check (discount <= subtotal)
);
create index orders_store_status_idx on public.orders(store_id, status, created_at desc);
create index orders_representative_idx on public.orders(representative_id, created_at desc);
create index orders_customer_idx on public.orders(customer_id);
create trigger orders_updated before update on public.orders for each row execute function public.tg_set_updated_at();

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null,
  store_id uuid not null,
  product_id uuid not null references public.products(id),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),   -- preço no momento do pedido
  discount numeric(14,2) not null default 0 check (discount >= 0),
  subtotal numeric(14,2) not null check (subtotal >= 0),
  sort_order int not null default 0,
  foreign key (order_id, store_id) references public.orders(id, store_id) on delete cascade
);
create index order_items_order_idx on public.order_items(order_id);

-- Histórico de decisões e alterações do pedido (só inserção).
create table public.order_approvals (
  id bigint generated always as identity primary key,
  order_id uuid not null,
  store_id uuid not null,
  user_id uuid references public.profiles(id) on delete set null,
  action text not null check (action in ('created', 'edited', 'submitted', 'approved', 'rejected', 'revision_requested', 'converted', 'shipped', 'delivered', 'cancelled')),
  previous_status text,
  new_status text not null,
  notes text check (notes is null or length(notes) <= 1000),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  foreign key (order_id, store_id) references public.orders(id, store_id) on delete cascade
);
create index order_approvals_order_idx on public.order_approvals(order_id, id desc);

alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_approvals enable row level security;
revoke all on public.orders, public.order_items, public.order_approvals from anon, authenticated;
