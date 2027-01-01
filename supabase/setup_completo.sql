-- Açaí Everest — instalação completa do banco (cole no SQL Editor do Supabase e clique em Run).
-- Gerado a partir de supabase/migrations/. Execute UMA vez em um projeto novo.

-- ===================== supabase/migrations/20261013000001_schema.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 001: esquema principal
-- Convenções:
--   * Dinheiro: numeric(14,2). Custos unitários: numeric(14,4). Quantidades: numeric(14,3).
--   * Datas/horas: timestamptz (UTC no banco); datas de calendário: date.
--   * Isolamento multi-loja: toda tabela de negócio tem store_id.
--   * Fonte da verdade do estoque: stock_movements. stock_balances é um cache
--     mantido somente pelas funções transacionais (o cliente não escreve nele).
-- =====================================================================

create extension if not exists pgcrypto;
create extension if not exists pg_trgm;

-- ---------- Tipos ----------
create type public.member_role as enum ('admin', 'operator');
create type public.item_type as enum ('resale', 'ingredient', 'packaging', 'consumable', 'finished');
create type public.stock_mode as enum ('stock', 'recipe');
create type public.movement_direction as enum ('in', 'out');
create type public.movement_reason as enum (
  'purchase',            -- recebimento de compra
  'manual_entry',        -- entrada manual
  'initial_stock',       -- implantação / saldo inicial
  'return_in',           -- devolução de cliente (entrada)
  'sale',                -- venda
  'internal_use',        -- consumo interno
  'loss',                -- perda
  'expired',             -- produto vencido
  'damage',              -- avaria
  'return_out',          -- devolução ao fornecedor
  'inventory_adjustment',-- ajuste de inventário
  'reversal',            -- estorno de movimentação
  'sale_cancel',         -- estorno por cancelamento de venda
  'purchase_cancel'      -- estorno por cancelamento de compra
);
create type public.purchase_status as enum ('draft', 'received', 'cancelled');
create type public.sale_status as enum ('confirmed', 'cancelled');
create type public.payment_method as enum ('cash', 'pix', 'debit', 'credit', 'other');
create type public.inventory_status as enum ('open', 'confirmed', 'cancelled');

-- ---------- updated_at ----------
create or replace function public.tg_set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ---------- Lojas ----------
create table public.stores (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 2 and 120),
  legal_name text,
  phone text,
  address text,
  logo_path text,
  timezone text not null default 'America/Sao_Paulo',
  allow_negative_stock boolean not null default false,
  expiry_alert_days int[] not null default '{7,15,30}',
  low_stock_alerts boolean not null default true,
  display_prefs jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expiry_days_valid check (
    array_length(expiry_alert_days, 1) between 1 and 5
    and 0 < all(expiry_alert_days) and 366 > all(expiry_alert_days))
);
create trigger stores_updated before update on public.stores
  for each row execute function public.tg_set_updated_at();

-- ---------- Perfis ----------
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  email text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger profiles_updated before update on public.profiles
  for each row execute function public.tg_set_updated_at();

create table public.store_members (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role public.member_role not null default 'operator',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (store_id, user_id)
);
create index store_members_user_idx on public.store_members(user_id);
create trigger store_members_updated before update on public.store_members
  for each row execute function public.tg_set_updated_at();

-- Convites: quando alguém se cadastra com esse e-mail, entra automaticamente na loja.
create table public.store_invites (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  email text not null check (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  role public.member_role not null default 'operator',
  invited_by uuid references public.profiles(id),
  accepted_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index store_invites_pending_uq on public.store_invites(store_id, lower(email)) where accepted_at is null;

-- ---------- Cadastros ----------
create table public.units (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  code text not null check (length(trim(code)) between 1 and 12),
  name text not null check (length(trim(name)) between 1 and 40),
  allows_decimal boolean not null default true,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index units_store_code_uq on public.units(store_id, lower(code));
create trigger units_updated before update on public.units
  for each row execute function public.tg_set_updated_at();

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 60),
  color text check (color is null or color ~ '^#[0-9A-Fa-f]{6}$'),
  sort_order int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index categories_store_name_uq on public.categories(store_id, lower(name));
create trigger categories_updated before update on public.categories
  for each row execute function public.tg_set_updated_at();

create table public.suppliers (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 160),
  contact_name text,
  phone text,
  email text check (email is null or email = '' or email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  document text,
  address text,
  notes text,
  active boolean not null default true,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index suppliers_store_idx on public.suppliers(store_id, active);
create index suppliers_name_trgm on public.suppliers using gin (name gin_trgm_ops);
create trigger suppliers_updated before update on public.suppliers
  for each row execute function public.tg_set_updated_at();

create table public.products (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  sku text not null check (length(trim(sku)) between 1 and 40),
  barcode text check (barcode is null or length(trim(barcode)) between 4 and 32),
  name text not null check (length(trim(name)) between 2 and 160),
  description text,
  category_id uuid references public.categories(id),
  item_type public.item_type not null,
  unit_id uuid not null references public.units(id),
  stock_mode public.stock_mode not null default 'stock',
  min_stock numeric(14,3) not null default 0 check (min_stock >= 0),
  max_stock numeric(14,3) check (max_stock is null or max_stock >= 0),
  cost_price numeric(14,4) not null default 0 check (cost_price >= 0),
  sale_price numeric(14,2) check (sale_price is null or sale_price >= 0),
  default_supplier_id uuid references public.suppliers(id),
  track_lots boolean not null default false,
  track_expiry boolean not null default false,
  active boolean not null default true,
  is_demo boolean not null default false,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint max_ge_min check (max_stock is null or max_stock >= min_stock),
  -- produto por ficha técnica não tem estoque próprio, logo não controla lote
  constraint recipe_no_lots check (stock_mode = 'stock' or (not track_lots and not track_expiry)),
  constraint recipe_only_finished check (stock_mode = 'stock' or item_type = 'finished'),
  unique (id, store_id)
);
create unique index products_store_sku_uq on public.products(store_id, lower(sku));
create unique index products_store_barcode_uq on public.products(store_id, barcode) where barcode is not null;
create index products_store_active_idx on public.products(store_id, active);
create index products_category_idx on public.products(category_id);
create index products_name_trgm on public.products using gin (name gin_trgm_ops);
create trigger products_updated before update on public.products
  for each row execute function public.tg_set_updated_at();

-- ---------- Estoque ----------
-- Cache do saldo. Atualizado SOMENTE por public._apply_movement (security definer).
create table public.stock_balances (
  product_id uuid primary key references public.products(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  quantity numeric(14,3) not null default 0,
  avg_cost numeric(14,4) not null default 0 check (avg_cost >= 0),
  last_movement_at timestamptz,
  updated_at timestamptz not null default now()
);
create index stock_balances_store_idx on public.stock_balances(store_id);

create table public.stock_lots (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null references public.products(id),
  lot_code text,
  received_qty numeric(14,3) not null check (received_qty > 0),
  remaining_qty numeric(14,3) not null check (remaining_qty >= 0),
  received_at timestamptz not null default now(),
  expiry_date date,
  supplier_id uuid references public.suppliers(id),
  unit_cost numeric(14,4) not null default 0 check (unit_cost >= 0),
  purchase_id uuid,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  constraint remaining_le_received check (remaining_qty <= received_qty)
);
create index stock_lots_product_idx on public.stock_lots(product_id, expiry_date) where remaining_qty > 0;
create index stock_lots_store_expiry_idx on public.stock_lots(store_id, expiry_date) where remaining_qty > 0;

create table public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null references public.products(id),
  direction public.movement_direction not null,
  reason public.movement_reason not null,
  quantity numeric(14,3) not null check (quantity > 0),
  unit_cost numeric(14,4) not null default 0 check (unit_cost >= 0),
  total_cost numeric(14,2) generated always as (round(quantity * unit_cost, 2)) stored,
  balance_after numeric(14,3) not null,
  lot_id uuid references public.stock_lots(id),
  supplier_id uuid references public.suppliers(id),
  document_ref text,
  notes text,
  occurred_at timestamptz not null default now(),
  purchase_id uuid,
  sale_id uuid,
  sale_item_id uuid,
  inventory_count_id uuid,
  reverses_movement_id uuid references public.stock_movements(id),
  reversed_by_movement_id uuid references public.stock_movements(id),
  negative_override boolean not null default false,
  operation_id uuid not null, -- agrupa movimentos gerados pela mesma operação
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);
create index stock_movements_store_date_idx on public.stock_movements(store_id, occurred_at desc);
create index stock_movements_product_idx on public.stock_movements(product_id, occurred_at desc);
create index stock_movements_sale_idx on public.stock_movements(sale_id) where sale_id is not null;
create index stock_movements_purchase_idx on public.stock_movements(purchase_id) where purchase_id is not null;
create index stock_movements_creator_idx on public.stock_movements(store_id, created_by);
create unique index stock_movements_one_reversal_uq on public.stock_movements(reverses_movement_id) where reverses_movement_id is not null;

-- Alocação das saídas por lote (FEFO)
create table public.stock_movement_lots (
  movement_id uuid not null references public.stock_movements(id) on delete cascade,
  lot_id uuid not null references public.stock_lots(id),
  quantity numeric(14,3) not null check (quantity > 0),
  primary key (movement_id, lot_id)
);
create index stock_movement_lots_lot_idx on public.stock_movement_lots(lot_id);

-- Movimentações confirmadas são imutáveis (exceto marcação de estorno).
create or replace function public.tg_stock_movements_immutable() returns trigger
language plpgsql as $$
begin
  if current_setting('app.allow_demo_cleanup', true) = 'on' then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'Movimentações confirmadas não podem ser apagadas. Use estorno.' using errcode = 'P0001';
  end if;
  if (new.product_id, new.direction, new.reason, new.quantity, new.unit_cost, new.occurred_at, new.store_id)
     is distinct from (old.product_id, old.direction, old.reason, old.quantity, old.unit_cost, old.occurred_at, old.store_id)
     or (old.reversed_by_movement_id is not null and new.reversed_by_movement_id is distinct from old.reversed_by_movement_id) then
    raise exception 'Movimentações confirmadas não podem ser alteradas. Use estorno.' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger stock_movements_immutable before update or delete on public.stock_movements
  for each row execute function public.tg_stock_movements_immutable();

-- ---------- Numeração de documentos ----------
create table public.store_counters (
  store_id uuid not null references public.stores(id) on delete cascade,
  key text not null,
  value bigint not null default 0,
  primary key (store_id, key)
);

-- ---------- Compras ----------
create table public.purchases (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  number bigint not null,
  supplier_id uuid references public.suppliers(id),
  purchase_date date not null default current_date,
  received_date date,
  document_number text,
  status public.purchase_status not null default 'draft',
  subtotal numeric(14,2) not null default 0 check (subtotal >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  freight numeric(14,2) not null default 0 check (freight >= 0),
  total numeric(14,2) not null default 0 check (total >= 0),
  notes text,
  created_by uuid references public.profiles(id),
  received_by uuid references public.profiles(id),
  received_at timestamptz,
  cancelled_by uuid references public.profiles(id),
  cancelled_at timestamptz,
  cancel_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, number),
  constraint discount_le_subtotal check (discount <= subtotal)
);
create index purchases_store_date_idx on public.purchases(store_id, purchase_date desc);
create index purchases_supplier_idx on public.purchases(supplier_id);
create trigger purchases_updated before update on public.purchases
  for each row execute function public.tg_set_updated_at();

create table public.purchase_items (
  id uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references public.purchases(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_cost numeric(14,4) not null check (unit_cost >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  total numeric(14,2) not null check (total >= 0),
  landed_unit_cost numeric(14,4),   -- custo unitário final (rateio de desconto e frete)
  lot_code text,
  expiry_date date,
  sort_order int not null default 0
);
create index purchase_items_purchase_idx on public.purchase_items(purchase_id);
create index purchase_items_product_idx on public.purchase_items(product_id);

-- ---------- Vendas ----------
create table public.sales (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  number bigint not null,
  sold_at timestamptz not null default now(),
  status public.sale_status not null default 'confirmed',
  subtotal numeric(14,2) not null check (subtotal >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  total numeric(14,2) not null check (total >= 0),
  cost_total numeric(14,2) not null default 0,
  cost_complete boolean not null default false, -- todos os itens têm custo conhecido?
  payment_method public.payment_method,
  channel text not null default 'balcao', -- preparado p/ PDV/delivery no futuro
  external_ref text,
  notes text,
  created_by uuid references public.profiles(id),
  cancelled_by uuid references public.profiles(id),
  cancelled_at timestamptz,
  cancel_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, number),
  constraint sale_discount_le_subtotal check (discount <= subtotal)
);
create index sales_store_date_idx on public.sales(store_id, sold_at desc);
create unique index sales_external_ref_uq on public.sales(store_id, channel, external_ref) where external_ref is not null;
create trigger sales_updated before update on public.sales
  for each row execute function public.tg_set_updated_at();

create table public.sale_items (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  total numeric(14,2) not null check (total >= 0),
  cost_total numeric(14,2) not null default 0,
  cost_known boolean not null default false,
  sort_order int not null default 0
);
create index sale_items_sale_idx on public.sale_items(sale_id);
create index sale_items_product_idx on public.sale_items(product_id);

-- ---------- Fichas técnicas ----------
create table public.recipes (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null unique references public.products(id) on delete cascade,
  yield_qty numeric(14,3) not null default 1 check (yield_qty > 0),
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger recipes_updated before update on public.recipes
  for each row execute function public.tg_set_updated_at();

create table public.recipe_items (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null references public.recipes(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  ingredient_id uuid not null references public.products(id),
  quantity numeric(14,3) not null check (quantity > 0),
  loss_pct numeric(5,2) not null default 0 check (loss_pct >= 0 and loss_pct < 100),
  sort_order int not null default 0,
  unique (recipe_id, ingredient_id)
);

-- ---------- Inventário ----------
create table public.inventory_counts (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  number bigint not null,
  status public.inventory_status not null default 'open',
  notes text,
  created_by uuid references public.profiles(id),
  confirmed_by uuid references public.profiles(id),
  confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, number)
);
create trigger inventory_counts_updated before update on public.inventory_counts
  for each row execute function public.tg_set_updated_at();

create table public.inventory_count_items (
  id uuid primary key default gen_random_uuid(),
  inventory_count_id uuid not null references public.inventory_counts(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  product_id uuid not null references public.products(id),
  theoretical_qty numeric(14,3),  -- registrado no momento da confirmação
  counted_qty numeric(14,3) not null check (counted_qty >= 0),
  difference numeric(14,3),
  reason text,
  movement_id uuid references public.stock_movements(id),
  unique (inventory_count_id, product_id)
);

-- ---------- Auditoria e idempotência ----------
create table public.audit_logs (
  id bigint generated always as identity primary key,
  store_id uuid references public.stores(id) on delete cascade,
  user_id uuid,
  action text not null,
  entity text not null,
  entity_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index audit_logs_store_date_idx on public.audit_logs(store_id, created_at desc);

create table public.operation_requests (
  store_id uuid not null references public.stores(id) on delete cascade,
  request_id uuid not null,
  operation text not null,
  result jsonb not null,
  created_by uuid,
  created_at timestamptz not null default now(),
  primary key (store_id, request_id)
);

-- ===================== supabase/migrations/20261013000002_security.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 002: segurança (RLS, permissões, auditoria)
--
-- Modelo:
--   * O cliente (navegador/app) usa SOMENTE a anon key + JWT do usuário.
--   * Leitura: qualquer membro ativo da loja.
--   * Cadastros (produtos, categorias, fornecedores, unidades, fichas): só admin.
--   * Estoque, compras, vendas, inventário: escrita SOMENTE via funções RPC
--     (security definer) que validam perfil, loja e consistência.
-- =====================================================================

-- ---------- Funções auxiliares ----------
create or replace function public.current_role_in_store(p_store uuid)
returns public.member_role language sql stable security definer set search_path = public as $$
  select role from public.store_members
   where store_id = p_store and user_id = auth.uid() and active
$$;

create or replace function public.is_store_member(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and active)
$$;

create or replace function public.is_store_admin(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and active and role = 'admin')
$$;

-- Lança erro amigável se o usuário não tiver o perfil exigido.
create or replace function public._require_role(p_store uuid, p_admin_only boolean default false)
returns public.member_role language plpgsql stable security definer set search_path = public as $$
declare v_role public.member_role;
begin
  if auth.uid() is null then
    raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000';
  end if;
  v_role := public.current_role_in_store(p_store);
  if v_role is null then
    raise exception 'Você não tem acesso a esta loja.' using errcode = '42501';
  end if;
  if p_admin_only and v_role <> 'admin' then
    raise exception 'Apenas administradores podem realizar esta operação.' using errcode = '42501';
  end if;
  return v_role;
end $$;

create or replace function public._audit(p_store uuid, p_action text, p_entity text, p_entity_id uuid, p_details jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.audit_logs(store_id, user_id, action, entity, entity_id, details)
  values (p_store, auth.uid(), p_action, p_entity, p_entity_id, coalesce(p_details, '{}'::jsonb));
$$;

-- ---------- Novo usuário => perfil + convites pendentes ----------
create or replace function public.tg_handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare inv record;
begin
  insert into public.profiles(id, email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)))
  on conflict (id) do nothing;

  for inv in select * from public.store_invites
              where lower(email) = lower(new.email) and accepted_at is null loop
    insert into public.store_members(store_id, user_id, role)
    values (inv.store_id, new.id, inv.role)
    on conflict (store_id, user_id) do update set role = excluded.role, active = true;
    update public.store_invites set accepted_at = now() where id = inv.id;
    insert into public.audit_logs(store_id, user_id, action, entity, entity_id, details)
    values (inv.store_id, new.id, 'invite_accepted', 'store_members', new.id, jsonb_build_object('email', new.email, 'role', inv.role));
  end loop;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.tg_handle_new_user();

-- ---------- Consistência entre lojas (FKs apontando para a mesma loja) ----------
create or replace function public.tg_products_same_store() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.units where id = new.unit_id and store_id = new.store_id) then
    raise exception 'Unidade de medida inválida para esta loja.';
  end if;
  if new.category_id is not null and not exists (select 1 from public.categories where id = new.category_id and store_id = new.store_id) then
    raise exception 'Categoria inválida para esta loja.';
  end if;
  if new.default_supplier_id is not null and not exists (select 1 from public.suppliers where id = new.default_supplier_id and store_id = new.store_id) then
    raise exception 'Fornecedor inválido para esta loja.';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    if coalesce(current_setting('app.seeding_demo', true), '') <> 'on' then new.is_demo := false; end if;
  end if;
  if tg_op = 'UPDATE' then
    if new.store_id <> old.store_id then raise exception 'Não é permitido mudar a loja do produto.'; end if;
    -- Mudar o modelo de estoque de um item que já tem histórico quebraria a rastreabilidade
    if new.stock_mode <> old.stock_mode and exists (select 1 from public.stock_movements where product_id = new.id) then
      raise exception 'Não é possível mudar o modelo de estoque de um item com movimentações. Crie um novo item.';
    end if;
    if new.stock_mode = 'recipe' and old.stock_mode = 'stock' and exists (select 1 from public.recipe_items where ingredient_id = new.id) then
      raise exception 'Este item é ingrediente de outra ficha técnica.';
    end if;
  end if;
  return new;
end $$;
create trigger products_same_store before insert or update on public.products
  for each row execute function public.tg_products_same_store();

create or replace function public.tg_recipe_items_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_recipe record; v_ing record;
begin
  select r.*, p.stock_mode as product_mode into v_recipe
    from public.recipes r join public.products p on p.id = r.product_id where r.id = new.recipe_id;
  select * into v_ing from public.products where id = new.ingredient_id;
  if v_ing.id is null or v_ing.store_id <> v_recipe.store_id or new.store_id <> v_recipe.store_id then
    raise exception 'Ingrediente inválido para esta loja.';
  end if;
  if v_ing.stock_mode <> 'stock' then
    raise exception 'O ingrediente "%" é baixado por ficha técnica e não pode ser usado como ingrediente.', v_ing.name;
  end if;
  if new.ingredient_id = v_recipe.product_id then
    raise exception 'Um produto não pode ser ingrediente dele mesmo.';
  end if;
  return new;
end $$;
create trigger recipe_items_check before insert or update on public.recipe_items
  for each row execute function public.tg_recipe_items_check();

create or replace function public.tg_recipes_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.products where id = new.product_id and store_id = new.store_id) then
    raise exception 'Produto inválido para esta loja.';
  end if;
  return new;
end $$;
create trigger recipes_check before insert or update on public.recipes
  for each row execute function public.tg_recipes_check();

-- ---------- Auditoria automática de cadastros ----------
create or replace function public.tg_audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_store uuid; v_id uuid; v_changes jsonb := '{}'::jsonb; k text;
begin
  if tg_op = 'DELETE' then
    v_store := case when tg_table_name = 'stores' then (to_jsonb(old)->>'id')::uuid else (to_jsonb(old)->>'store_id')::uuid end;
    v_id := coalesce((to_jsonb(old)->>'id')::uuid, (to_jsonb(old)->>'user_id')::uuid);
    v_changes := to_jsonb(old);
  else
    v_store := case when tg_table_name = 'stores' then (to_jsonb(new)->>'id')::uuid else (to_jsonb(new)->>'store_id')::uuid end;
    v_id := coalesce((to_jsonb(new)->>'id')::uuid, (to_jsonb(new)->>'user_id')::uuid);
    if tg_op = 'UPDATE' then
      for k in select jsonb_object_keys(to_jsonb(new)) loop
        if k not in ('updated_at') and to_jsonb(new)->k is distinct from to_jsonb(old)->k then
          v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('de', to_jsonb(old)->k, 'para', to_jsonb(new)->k));
        end if;
      end loop;
      if v_changes = '{}'::jsonb then return new; end if;
    else
      v_changes := to_jsonb(new);
    end if;
  end if;
  if tg_op = 'DELETE' and tg_table_name = 'stores' then return old; end if;
  insert into public.audit_logs(store_id, user_id, action, entity, entity_id, details)
  values (v_store, auth.uid(), lower(tg_op), tg_table_name, v_id, v_changes);
  return case when tg_op = 'DELETE' then old else new end;
end $$;

create trigger audit_stores after update on public.stores for each row execute function public.tg_audit_row();
create trigger audit_store_members after insert or update or delete on public.store_members for each row execute function public.tg_audit_row();
create trigger audit_products after insert or update or delete on public.products for each row execute function public.tg_audit_row();
create trigger audit_categories after insert or update or delete on public.categories for each row execute function public.tg_audit_row();
create trigger audit_suppliers after insert or update or delete on public.suppliers for each row execute function public.tg_audit_row();
create trigger audit_units after insert or update or delete on public.units for each row execute function public.tg_audit_row();
create trigger audit_recipes after insert or update or delete on public.recipes for each row execute function public.tg_audit_row();

-- Impede exclusão física de produto com histórico (mensagem amigável; a FK também protegeria)
create or replace function public.tg_products_no_delete_with_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.allow_demo_cleanup', true) = 'on' then return old; end if;
  if exists (select 1 from public.stock_movements where product_id = old.id)
     or exists (select 1 from public.sale_items where product_id = old.id)
     or exists (select 1 from public.purchase_items where product_id = old.id)
     or exists (select 1 from public.recipe_items where ingredient_id = old.id) then
    raise exception 'Este item possui histórico e não pode ser excluído. Inative-o.' using errcode = 'P0001';
  end if;
  return old;
end $$;
create trigger products_no_delete before delete on public.products
  for each row execute function public.tg_products_no_delete_with_history();

-- Admin não pode remover o próprio acesso de admin se for o último
create or replace function public.tg_store_members_keep_admin() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_store uuid := coalesce(old.store_id, new.store_id);
begin
  if (tg_op = 'DELETE' and old.role = 'admin' and old.active)
     or (tg_op = 'UPDATE' and old.role = 'admin' and old.active and (new.role <> 'admin' or not new.active)) then
    if not exists (select 1 from public.store_members
                    where store_id = v_store and role = 'admin' and active and user_id <> old.user_id) then
      raise exception 'A loja precisa ter pelo menos um administrador ativo.';
    end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger store_members_keep_admin before update or delete on public.store_members
  for each row execute function public.tg_store_members_keep_admin();

-- ---------- RLS ----------
alter table public.stores enable row level security;
alter table public.profiles enable row level security;
alter table public.store_members enable row level security;
alter table public.store_invites enable row level security;
alter table public.units enable row level security;
alter table public.categories enable row level security;
alter table public.suppliers enable row level security;
alter table public.products enable row level security;
alter table public.stock_balances enable row level security;
alter table public.stock_lots enable row level security;
alter table public.stock_movements enable row level security;
alter table public.stock_movement_lots enable row level security;
alter table public.store_counters enable row level security;
alter table public.purchases enable row level security;
alter table public.purchase_items enable row level security;
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
alter table public.recipes enable row level security;
alter table public.recipe_items enable row level security;
alter table public.inventory_counts enable row level security;
alter table public.inventory_count_items enable row level security;
alter table public.audit_logs enable row level security;
alter table public.operation_requests enable row level security;

-- stores
create policy stores_select on public.stores for select to authenticated using (public.is_store_member(id));
create policy stores_update on public.stores for update to authenticated
  using (public.is_store_admin(id)) with check (public.is_store_admin(id));

-- profiles: o próprio usuário e colegas de loja
create policy profiles_select on public.profiles for select to authenticated using (
  id = auth.uid() or exists (
    select 1 from public.store_members a join public.store_members b on a.store_id = b.store_id
     where a.user_id = auth.uid() and a.active and b.user_id = profiles.id));
create policy profiles_update_self on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- store_members
create policy members_select on public.store_members for select to authenticated
  using (user_id = auth.uid() or public.is_store_member(store_id));
create policy members_update on public.store_members for update to authenticated
  using (public.is_store_admin(store_id)) with check (public.is_store_admin(store_id));
create policy members_delete on public.store_members for delete to authenticated
  using (public.is_store_admin(store_id));

-- convites
create policy invites_select on public.store_invites for select to authenticated using (public.is_store_admin(store_id));
create policy invites_insert on public.store_invites for insert to authenticated with check (public.is_store_admin(store_id));
create policy invites_delete on public.store_invites for delete to authenticated using (public.is_store_admin(store_id));

-- Cadastros: leitura para membros, escrita para admin
do $$
declare t text;
begin
  foreach t in array array['units','categories','suppliers','products','recipes','recipe_items'] loop
    execute format('create policy %1$s_select on public.%1$s for select to authenticated using (public.is_store_member(store_id))', t);
    execute format('create policy %1$s_insert on public.%1$s for insert to authenticated with check (public.is_store_admin(store_id))', t);
    execute format('create policy %1$s_update on public.%1$s for update to authenticated using (public.is_store_admin(store_id)) with check (public.is_store_admin(store_id))', t);
    execute format('create policy %1$s_delete on public.%1$s for delete to authenticated using (public.is_store_admin(store_id))', t);
  end loop;
  -- Tabelas operacionais: apenas leitura direta; escrita via RPC
  foreach t in array array['stock_balances','stock_lots','stock_movements','purchases','purchase_items',
                           'sales','sale_items','inventory_counts','inventory_count_items'] loop
    execute format('create policy %1$s_select on public.%1$s for select to authenticated using (public.is_store_member(store_id))', t);
  end loop;
end $$;

create policy stock_movement_lots_select on public.stock_movement_lots for select to authenticated using (
  exists (select 1 from public.stock_movements m where m.id = movement_id and public.is_store_member(m.store_id)));
create policy audit_select on public.audit_logs for select to authenticated using (public.is_store_admin(store_id));
-- store_counters e operation_requests: sem políticas => inacessíveis ao cliente.

-- ---------- Privilégios ----------
revoke all on all tables in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;

grant select on all tables in schema public to authenticated;
revoke select on public.store_counters, public.operation_requests from authenticated;
grant insert, update, delete on public.units, public.categories, public.suppliers, public.products,
  public.recipes, public.recipe_items, public.store_invites, public.store_members to authenticated;
grant update (name, legal_name, phone, address, logo_path, timezone, allow_negative_stock,
              expiry_alert_days, low_stock_alerts, display_prefs) on public.stores to authenticated;
grant update (full_name) on public.profiles to authenticated;
-- Ninguém do lado do cliente pode alterar o store_id/autor de um produto via update:
revoke update on public.products from authenticated;
grant update (sku, barcode, name, description, category_id, item_type, unit_id, stock_mode, min_stock, max_stock,
              cost_price, sale_price, default_supplier_id, track_lots, track_expiry, active) on public.products to authenticated;
revoke update on public.store_members from authenticated;
grant update (role, active) on public.store_members to authenticated;

grant execute on function public.is_store_member(uuid), public.is_store_admin(uuid),
  public.current_role_in_store(uuid) to authenticated;
-- Funções-gatilho precisam ser executáveis pelo papel que dispara o gatilho
grant execute on function public.tg_set_updated_at(), public.tg_audit_row(), public.tg_products_same_store(),
  public.tg_recipe_items_check(), public.tg_recipes_check(), public.tg_products_no_delete_with_history(),
  public.tg_store_members_keep_admin(), public.tg_stock_movements_immutable() to authenticated;

alter default privileges in schema public revoke execute on functions from public, anon;

-- ===================== supabase/migrations/20261013000003_stock_functions.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 003: funções transacionais de estoque
--
-- COMO O SALDO É CALCULADO
--   saldo(produto) = Σ quantidade das movimentações de entrada
--                  − Σ quantidade das movimentações de saída
--   stock_balances guarda esse valor já somado (cache), atualizado na MESMA
--   transação que insere a movimentação. public.check_stock_integrity() compara
--   o cache com a soma real e public.rebuild_stock_balances() reconstrói tudo.
--
-- CUSTO
--   Custo médio ponderado móvel. Entradas entram pelo custo informado; saídas
--   saem pelo custo médio do momento (fica gravado em unit_cost da movimentação).
--   Valor do estoque = Σ(entradas × custo) − Σ(saídas × custo gravado).
--
-- CONCORRÊNCIA
--   Toda operação trava (SELECT ... FOR UPDATE) as linhas de saldo envolvidas,
--   sempre em ordem crescente de product_id para evitar deadlock. Duas vendas
--   simultâneas do último item: a segunda espera a primeira terminar e então
--   recebe "Estoque insuficiente".
--
-- IDEMPOTÊNCIA
--   Cada chamada envia p_request_id (UUID gerado no cliente ao abrir o
--   formulário). Repetições (clique duplo, nova tentativa de rede) devolvem o
--   mesmo resultado sem gerar novas movimentações.
--
-- ESTORNO
--   Movimentações nunca são apagadas nem editadas. Um erro é corrigido com
--   uma movimentação de sentido oposto, mesma quantidade e mesmo custo,
--   ligada à original (reverses_movement_id / reversed_by_movement_id).
-- =====================================================================

-- ---------- utilidades ----------
create or replace function public._store_today(p_store uuid) returns date
language sql stable security definer set search_path = public as $$
  select (now() at time zone coalesce((select timezone from public.stores where id = p_store), 'America/Sao_Paulo'))::date
$$;

create or replace function public._next_number(p_store uuid, p_key text) returns bigint
language sql security definer set search_path = public as $$
  insert into public.store_counters(store_id, key, value) values (p_store, p_key, 1)
  on conflict (store_id, key) do update set value = public.store_counters.value + 1
  returning value
$$;

-- Retorna o resultado anterior se o request_id já foi processado (e trava o id).
create or replace function public._idem_begin(p_store uuid, p_request uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  if p_request is null then return null; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_store::text || p_request::text, 0));
  select result into v from public.operation_requests where store_id = p_store and request_id = p_request;
  return v;
end $$;

create or replace function public._idem_end(p_store uuid, p_request uuid, p_op text, p_result jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_request is not null then
    insert into public.operation_requests(store_id, request_id, operation, result, created_by)
    values (p_store, p_request, p_op, p_result, auth.uid());
  end if;
  return p_result;
end $$;

-- Garante a linha de saldo e trava produtos em ordem (anti-deadlock).
create or replace function public._lock_balances(p_store uuid, p_products uuid[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into public.stock_balances(product_id, store_id)
  select distinct p, p_store from unnest(p_products) p
  on conflict (product_id) do nothing;
  perform 1 from public.stock_balances
   where product_id = any(p_products) and store_id = p_store
   order by product_id for update;
end $$;

-- Formata quantidade no padrão brasileiro (1.050 -> "1,05")
create or replace function public._fmt_qty(p numeric) returns text language sql immutable as $$
  select replace(rtrim(rtrim(to_char(p, 'FM999999999990.000'), '0'), '.'), '.', ',')
$$;

-- ---------- núcleo: aplica UMA movimentação ----------
create or replace function public._apply_movement(
  p_store uuid,
  p_product uuid,
  p_direction public.movement_direction,
  p_reason public.movement_reason,
  p_qty numeric,
  p_op uuid,
  p_unit_cost numeric default null,
  p_occurred_at timestamptz default null,
  p_supplier uuid default null,
  p_document_ref text default null,
  p_notes text default null,
  p_lot_code text default null,
  p_expiry date default null,
  p_lot_id uuid default null,
  p_purchase_id uuid default null,
  p_sale_id uuid default null,
  p_sale_item_id uuid default null,
  p_inventory_id uuid default null,
  p_reverses uuid default null
) returns public.stock_movements
language plpgsql security definer set search_path = public as $$
declare
  v_prod public.products;
  v_unit public.units;
  v_store public.stores;
  v_bal public.stock_balances;
  v_orig public.stock_movements;
  v_mov public.stock_movements;
  v_cost numeric;
  v_new_qty numeric;
  v_new_avg numeric;
  v_lot_id uuid;
  v_negative boolean := false;
  v_lot record;
  v_take numeric;
  v_rem numeric;
  v_allocs jsonb := '[]'::jsonb;
  v_lot_sum numeric;
  v_untracked numeric;
  v_expired_sum numeric;
  v_today date;
  v_alloc record;
begin
  if p_qty is null or p_qty <= 0 then
    raise exception 'A quantidade deve ser maior que zero.' using errcode = '22023';
  end if;
  select * into v_prod from public.products where id = p_product and store_id = p_store;
  if v_prod.id is null then raise exception 'Produto não encontrado nesta loja.' using errcode = 'P0002'; end if;
  if v_prod.stock_mode = 'recipe' then
    raise exception '"%" é baixado por ficha técnica e não tem estoque próprio.', v_prod.name using errcode = '22023';
  end if;
  select * into v_unit from public.units where id = v_prod.unit_id;
  if not v_unit.allows_decimal and p_qty <> trunc(p_qty) then
    raise exception 'A unidade "%" não aceita quantidades fracionadas.', v_unit.code using errcode = '22023';
  end if;
  select * into v_store from public.stores where id = p_store;
  v_today := public._store_today(p_store);

  if p_reverses is not null then
    select * into v_orig from public.stock_movements where id = p_reverses and store_id = p_store for update;
  end if;

  perform public._lock_balances(p_store, array[p_product]);
  select * into v_bal from public.stock_balances where product_id = p_product for update;

  -- custo
  v_cost := coalesce(p_unit_cost,
                     case when v_bal.avg_cost > 0 then v_bal.avg_cost else v_prod.cost_price end, 0);
  if v_cost < 0 then raise exception 'O custo não pode ser negativo.' using errcode = '22023'; end if;

  if p_direction = 'in' then
    v_new_qty := v_bal.quantity + p_qty;
    v_new_avg := case when v_bal.quantity <= 0 then v_cost
                      else round((v_bal.quantity * v_bal.avg_cost + p_qty * v_cost) / v_new_qty, 4) end;

    if v_orig.id is not null then
      -- estorno de uma saída: devolve aos mesmos lotes
      for v_alloc in select * from public.stock_movement_lots where movement_id = v_orig.id loop
        update public.stock_lots set remaining_qty = remaining_qty + v_alloc.quantity where id = v_alloc.lot_id;
        v_allocs := v_allocs || jsonb_build_object('lot_id', v_alloc.lot_id, 'qty', v_alloc.quantity);
      end loop;
    elsif v_prod.track_lots or v_prod.track_expiry then
      if v_prod.track_expiry and p_expiry is null and p_reason not in ('inventory_adjustment') then
        raise exception 'Informe a data de validade de "%".', v_prod.name using errcode = '22023';
      end if;
      insert into public.stock_lots(store_id, product_id, lot_code, received_qty, remaining_qty, received_at,
                                    expiry_date, supplier_id, unit_cost, purchase_id, created_by)
      values (p_store, p_product, nullif(trim(coalesce(p_lot_code, '')), ''), p_qty, p_qty,
              coalesce(p_occurred_at, now()), p_expiry, p_supplier, v_cost, p_purchase_id, auth.uid())
      returning id into v_lot_id;
    end if;
  else
    v_new_qty := v_bal.quantity - p_qty;
    v_new_avg := v_bal.avg_cost;
    if v_orig.id is not null and v_orig.direction = 'in' then
      -- estorno de entrada: remove o valor que entrou
      v_new_avg := case when v_new_qty > 0
                        then greatest(round((v_bal.quantity * v_bal.avg_cost - p_qty * v_cost) / v_new_qty, 4), 0)
                        else v_bal.avg_cost end;
    end if;

    if v_new_qty < 0 then
      if v_store.allow_negative_stock then
        v_negative := true;
      else
        raise exception 'Estoque insuficiente para "%": disponível % %, solicitado % %.',
          v_prod.name, public._fmt_qty(greatest(v_bal.quantity,0)), v_unit.code,
          public._fmt_qty(p_qty), v_unit.code
          using errcode = 'P0001', hint = 'insufficient_stock';
      end if;
    end if;

    if v_prod.track_lots or v_prod.track_expiry or exists (select 1 from public.stock_lots where product_id = p_product and remaining_qty > 0) then
      if v_orig.id is not null and v_orig.direction = 'in' and v_orig.lot_id is not null then
        select * into v_lot from public.stock_lots where id = v_orig.lot_id for update;
        if v_lot.remaining_qty < p_qty then
          raise exception 'Não é possível estornar: o lote desta entrada já foi parcialmente consumido (restam % de %).',
            public._fmt_qty(v_lot.remaining_qty), public._fmt_qty(p_qty) using errcode = 'P0001';
        end if;
        update public.stock_lots set remaining_qty = remaining_qty - p_qty where id = v_lot.id;
        v_allocs := v_allocs || jsonb_build_object('lot_id', v_lot.id, 'qty', p_qty);
      else
        select coalesce(sum(remaining_qty), 0),
               coalesce(sum(remaining_qty) filter (where expiry_date < v_today), 0)
          into v_lot_sum, v_expired_sum
          from public.stock_lots where product_id = p_product and remaining_qty > 0;
        v_untracked := greatest(v_bal.quantity - v_lot_sum, 0);
        v_rem := p_qty;
        -- FEFO: lote escolhido primeiro, depois o que vence antes
        for v_lot in
          select * from public.stock_lots
           where product_id = p_product and remaining_qty > 0
             and (p_reason <> 'sale' or expiry_date is null or expiry_date >= v_today or id = p_lot_id)
           order by (id = p_lot_id) desc nulls last, expiry_date asc nulls last, received_at asc
           for update
        loop
          exit when v_rem <= 0;
          v_take := least(v_rem, v_lot.remaining_qty);
          update public.stock_lots set remaining_qty = remaining_qty - v_take where id = v_lot.id;
          v_allocs := v_allocs || jsonb_build_object('lot_id', v_lot.id, 'qty', v_take);
          v_rem := v_rem - v_take;
        end loop;
        if v_rem > v_untracked and not v_negative then
          if p_reason = 'sale' and v_expired_sum > 0 then
            raise exception 'Estoque válido insuficiente para "%": há % % em lotes vencidos. Registre a baixa como "Produto vencido".',
              v_prod.name, public._fmt_qty(v_expired_sum), v_unit.code
              using errcode = 'P0001', hint = 'expired_lots';
          end if;
          raise exception 'Estoque insuficiente nos lotes de "%".', v_prod.name using errcode = 'P0001', hint = 'insufficient_stock';
        end if;
      end if;
    end if;
  end if;

  insert into public.stock_movements(
    store_id, product_id, direction, reason, quantity, unit_cost, balance_after, lot_id, supplier_id,
    document_ref, notes, occurred_at, purchase_id, sale_id, sale_item_id, inventory_count_id,
    reverses_movement_id, negative_override, operation_id, created_by)
  values (
    p_store, p_product, p_direction, p_reason, p_qty, v_cost, v_new_qty,
    coalesce(v_lot_id, case when jsonb_array_length(v_allocs) = 1 then (v_allocs->0->>'lot_id')::uuid end),
    p_supplier, nullif(trim(coalesce(p_document_ref, '')), ''), nullif(trim(coalesce(p_notes, '')), ''),
    coalesce(p_occurred_at, now()), p_purchase_id, p_sale_id, p_sale_item_id, p_inventory_id,
    p_reverses, v_negative, p_op, auth.uid())
  returning * into v_mov;

  insert into public.stock_movement_lots(movement_id, lot_id, quantity)
  select v_mov.id, (a->>'lot_id')::uuid, sum((a->>'qty')::numeric)
    from jsonb_array_elements(v_allocs) a group by 1, 2;

  update public.stock_balances
     set quantity = v_new_qty, avg_cost = greatest(coalesce(v_new_avg, 0), 0),
         last_movement_at = now(), updated_at = now()
   where product_id = p_product;

  if v_orig.id is not null then
    update public.stock_movements set reversed_by_movement_id = v_mov.id where id = v_orig.id;
  end if;

  if v_negative then
    perform public._audit(p_store, 'negative_stock_override', 'stock_movements', v_mov.id,
      jsonb_build_object('product', v_prod.name, 'balance_after', v_new_qty, 'quantity', p_qty));
  end if;
  return v_mov;
end $$;

-- ---------- Entrada manual ----------
create or replace function public.register_entry(
  p_store uuid, p_product uuid, p_quantity numeric, p_unit_cost numeric,
  p_supplier uuid default null, p_occurred_at timestamptz default null, p_document_ref text default null,
  p_lot_code text default null, p_expiry date default null, p_notes text default null,
  p_reason public.movement_reason default 'manual_entry', p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_mov public.stock_movements;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason not in ('manual_entry', 'initial_stock', 'return_in') then
    raise exception 'Motivo de entrada inválido.' using errcode = '22023';
  end if;
  if p_unit_cost is null or p_unit_cost < 0 then
    raise exception 'Informe o custo unitário (pode ser zero).' using errcode = '22023';
  end if;
  if p_supplier is not null and not exists (select 1 from public.suppliers where id = p_supplier and store_id = p_store) then
    raise exception 'Fornecedor inválido.' using errcode = '22023';
  end if;
  if p_occurred_at is not null and p_occurred_at > now() + interval '5 minutes' then
    raise exception 'A data da entrada não pode estar no futuro.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.products where id = p_product and store_id = p_store and active) then
    raise exception 'Produto inativo ou inexistente.' using errcode = '22023';
  end if;
  v_mov := public._apply_movement(p_store, p_product, 'in', p_reason, p_quantity, gen_random_uuid(),
    p_unit_cost => p_unit_cost, p_occurred_at => p_occurred_at, p_supplier => p_supplier,
    p_document_ref => p_document_ref, p_notes => p_notes, p_lot_code => p_lot_code, p_expiry => p_expiry);
  return public._idem_end(p_store, p_request_id, 'register_entry',
    jsonb_build_object('movement_id', v_mov.id, 'balance_after', v_mov.balance_after));
end $$;

-- ---------- Saída manual ----------
create or replace function public.register_exit(
  p_store uuid, p_product uuid, p_quantity numeric, p_reason public.movement_reason,
  p_notes text default null, p_lot_id uuid default null, p_occurred_at timestamptz default null,
  p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_mov public.stock_movements;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason not in ('sale', 'internal_use', 'loss', 'expired', 'damage', 'return_out', 'inventory_adjustment') then
    raise exception 'Motivo de saída inválido.' using errcode = '22023';
  end if;
  if p_occurred_at is not null and p_occurred_at > now() + interval '5 minutes' then
    raise exception 'A data da saída não pode estar no futuro.' using errcode = '22023';
  end if;
  if p_lot_id is not null and not exists (select 1 from public.stock_lots where id = p_lot_id and product_id = p_product and store_id = p_store) then
    raise exception 'Lote inválido para este produto.' using errcode = '22023';
  end if;
  v_mov := public._apply_movement(p_store, p_product, 'out', p_reason, p_quantity, gen_random_uuid(),
    p_occurred_at => p_occurred_at, p_notes => p_notes, p_lot_id => p_lot_id);
  return public._idem_end(p_store, p_request_id, 'register_exit',
    jsonb_build_object('movement_id', v_mov.id, 'balance_after', v_mov.balance_after));
end $$;

-- ---------- Estorno de movimentação avulsa ----------
create or replace function public.reverse_movement(
  p_store uuid, p_movement uuid, p_reason text, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_orig public.stock_movements; v_mov public.stock_movements;
begin
  perform public._require_role(p_store, true);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason is null or length(trim(p_reason)) < 3 then
    raise exception 'Informe o motivo do estorno.' using errcode = '22023';
  end if;
  select * into v_orig from public.stock_movements where id = p_movement and store_id = p_store for update;
  if v_orig.id is null then raise exception 'Movimentação não encontrada.' using errcode = 'P0002'; end if;
  if v_orig.reversed_by_movement_id is not null then
    raise exception 'Esta movimentação já foi estornada.' using errcode = 'P0001';
  end if;
  if v_orig.reverses_movement_id is not null then
    raise exception 'Não é possível estornar um estorno. Registre uma nova movimentação.' using errcode = 'P0001';
  end if;
  if v_orig.sale_id is not null then
    raise exception 'Esta saída pertence a uma venda. Cancele a venda para estorná-la.' using errcode = 'P0001';
  end if;
  if v_orig.purchase_id is not null then
    raise exception 'Esta entrada pertence a uma compra. Cancele a compra para estorná-la.' using errcode = 'P0001';
  end if;
  v_mov := public._apply_movement(p_store, v_orig.product_id,
    case when v_orig.direction = 'in' then 'out'::public.movement_direction else 'in'::public.movement_direction end,
    'reversal', v_orig.quantity, gen_random_uuid(),
    p_unit_cost => v_orig.unit_cost, p_notes => 'Estorno: ' || trim(p_reason),
    p_document_ref => v_orig.document_ref, p_reverses => v_orig.id);
  perform public._audit(p_store, 'movement_reversed', 'stock_movements', v_orig.id,
    jsonb_build_object('reversal_id', v_mov.id, 'reason', p_reason));
  return public._idem_end(p_store, p_request_id, 'reverse_movement',
    jsonb_build_object('movement_id', v_mov.id, 'balance_after', v_mov.balance_after));
end $$;

-- ---------- Compras ----------
create or replace function public.save_purchase(
  p_store uuid, p_purchase uuid, p_data jsonb, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_id uuid := p_purchase; v_status public.purchase_status;
  v_item jsonb; v_subtotal numeric := 0; v_discount numeric; v_freight numeric; v_total numeric;
  v_line numeric; v_prod public.products; v_i int := 0; v_supplier uuid;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;

  v_supplier := nullif(p_data->>'supplier_id', '')::uuid;
  if v_supplier is not null and not exists (select 1 from public.suppliers where id = v_supplier and store_id = p_store) then
    raise exception 'Fornecedor inválido.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_data->'items') <> 'array' or jsonb_array_length(p_data->'items') = 0 then
    raise exception 'Adicione pelo menos um item à compra.' using errcode = '22023';
  end if;
  v_discount := coalesce(nullif(p_data->>'discount', '')::numeric, 0);
  v_freight := coalesce(nullif(p_data->>'freight', '')::numeric, 0);
  if v_discount < 0 or v_freight < 0 then raise exception 'Desconto e frete não podem ser negativos.' using errcode = '22023'; end if;

  if v_id is null then
    insert into public.purchases(store_id, number, supplier_id, purchase_date, document_number, notes, created_by)
    values (p_store, public._next_number(p_store, 'purchase'), v_supplier,
            coalesce(nullif(p_data->>'purchase_date', '')::date, public._store_today(p_store)),
            nullif(trim(coalesce(p_data->>'document_number', '')), ''), nullif(trim(coalesce(p_data->>'notes', '')), ''), auth.uid())
    returning id into v_id;
  else
    select status into v_status from public.purchases where id = v_id and store_id = p_store for update;
    if v_status is null then raise exception 'Compra não encontrada.' using errcode = 'P0002'; end if;
    if v_status <> 'draft' then raise exception 'Apenas compras em rascunho podem ser editadas.' using errcode = 'P0001'; end if;
    update public.purchases set supplier_id = v_supplier,
      purchase_date = coalesce(nullif(p_data->>'purchase_date', '')::date, purchase_date),
      document_number = nullif(trim(coalesce(p_data->>'document_number', '')), ''),
      notes = nullif(trim(coalesce(p_data->>'notes', '')), '')
     where id = v_id;
    delete from public.purchase_items where purchase_id = v_id;
  end if;

  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and store_id = p_store;
    if v_prod.id is null then raise exception 'Item % da compra: produto inválido.', v_i using errcode = '22023'; end if;
    if v_prod.stock_mode <> 'stock' then
      raise exception '"%" é baixado por ficha técnica e não pode ser comprado diretamente.', v_prod.name using errcode = '22023';
    end if;
    if coalesce((v_item->>'quantity')::numeric, 0) <= 0 then
      raise exception 'Quantidade inválida para "%".', v_prod.name using errcode = '22023';
    end if;
    if coalesce((v_item->>'unit_cost')::numeric, -1) < 0 then
      raise exception 'Custo unitário inválido para "%".', v_prod.name using errcode = '22023';
    end if;
    v_line := round((v_item->>'quantity')::numeric * (v_item->>'unit_cost')::numeric
                    - coalesce(nullif(v_item->>'discount', '')::numeric, 0), 2);
    if v_line < 0 then raise exception 'O desconto de "%" é maior que o valor do item.', v_prod.name using errcode = '22023'; end if;
    insert into public.purchase_items(purchase_id, store_id, product_id, quantity, unit_cost, discount, total,
                                      lot_code, expiry_date, sort_order)
    values (v_id, p_store, v_prod.id, (v_item->>'quantity')::numeric, (v_item->>'unit_cost')::numeric,
            coalesce(nullif(v_item->>'discount', '')::numeric, 0), v_line,
            nullif(trim(coalesce(v_item->>'lot_code', '')), ''), nullif(v_item->>'expiry_date', '')::date, v_i);
    v_subtotal := v_subtotal + v_line;
  end loop;

  if v_discount > v_subtotal then raise exception 'O desconto da compra é maior que o subtotal.' using errcode = '22023'; end if;
  v_total := v_subtotal - v_discount + v_freight;
  update public.purchases set subtotal = v_subtotal, discount = v_discount, freight = v_freight, total = v_total where id = v_id;
  return public._idem_end(p_store, p_request_id, 'save_purchase', jsonb_build_object('purchase_id', v_id, 'total', v_total));
end $$;

create or replace function public.receive_purchase(
  p_store uuid, p_purchase uuid, p_received_date date default null, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_p public.purchases; v_item record; v_op uuid := gen_random_uuid();
  v_landed numeric; v_extra numeric; v_count int := 0; v_date date; v_qty_sum numeric;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;

  select * into v_p from public.purchases where id = p_purchase and store_id = p_store for update;
  if v_p.id is null then raise exception 'Compra não encontrada.' using errcode = 'P0002'; end if;
  if v_p.status = 'received' then raise exception 'Esta compra já foi recebida.' using errcode = 'P0001', hint = 'already_received'; end if;
  if v_p.status <> 'draft' then raise exception 'Esta compra está cancelada.' using errcode = 'P0001'; end if;
  v_date := coalesce(p_received_date, public._store_today(p_store));
  if v_date < v_p.purchase_date then raise exception 'A data de recebimento não pode ser anterior à data da compra.' using errcode = '22023'; end if;
  if v_date > public._store_today(p_store) then raise exception 'A data de recebimento não pode estar no futuro.' using errcode = '22023'; end if;

  perform public._lock_balances(p_store, array(select product_id from public.purchase_items where purchase_id = v_p.id));
  v_extra := v_p.freight - v_p.discount;  -- rateado proporcionalmente ao valor de cada item
  select sum(quantity) into v_qty_sum from public.purchase_items where purchase_id = v_p.id;

  for v_item in
    select pi.*, p.name, p.track_expiry, p.active from public.purchase_items pi join public.products p on p.id = pi.product_id
     where pi.purchase_id = v_p.id order by pi.sort_order
  loop
    if v_item.track_expiry and v_item.expiry_date is null then
      raise exception 'Informe a validade de "%" antes de receber a compra.', v_item.name using errcode = '22023';
    end if;
    v_landed := round((v_item.total + case when v_p.subtotal > 0 then v_extra * v_item.total / v_p.subtotal
                                            else v_extra * v_item.quantity / v_qty_sum end) / v_item.quantity, 4);
    v_landed := greatest(v_landed, 0);
    update public.purchase_items set landed_unit_cost = v_landed where id = v_item.id;
    perform public._apply_movement(p_store, v_item.product_id, 'in', 'purchase', v_item.quantity, v_op,
      p_unit_cost => v_landed,
      p_occurred_at => case when v_date = public._store_today(p_store) then now()
                            else (v_date::timestamp + time '12:00') at time zone (select timezone from public.stores where id = p_store) end,
      p_supplier => v_p.supplier_id, p_document_ref => coalesce(v_p.document_number, 'Compra #' || v_p.number),
      p_lot_code => v_item.lot_code, p_expiry => v_item.expiry_date, p_purchase_id => v_p.id);
    -- custo de referência do cadastro passa a ser o último custo de compra
    update public.products set cost_price = v_landed where id = v_item.product_id and cost_price is distinct from v_landed;
    v_count := v_count + 1;
  end loop;
  if v_count = 0 then raise exception 'A compra não possui itens.' using errcode = '22023'; end if;

  update public.purchases set status = 'received', received_date = v_date, received_by = auth.uid(), received_at = now()
   where id = v_p.id;
  perform public._audit(p_store, 'purchase_received', 'purchases', v_p.id, jsonb_build_object('number', v_p.number, 'total', v_p.total));
  return public._idem_end(p_store, p_request_id, 'receive_purchase', jsonb_build_object('purchase_id', v_p.id, 'items', v_count));
end $$;

create or replace function public.cancel_purchase(
  p_store uuid, p_purchase uuid, p_reason text, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_p public.purchases; v_m public.stock_movements; v_op uuid := gen_random_uuid(); v_role public.member_role;
begin
  v_role := public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe o motivo do cancelamento.' using errcode = '22023'; end if;
  select * into v_p from public.purchases where id = p_purchase and store_id = p_store for update;
  if v_p.id is null then raise exception 'Compra não encontrada.' using errcode = 'P0002'; end if;
  if v_p.status = 'cancelled' then raise exception 'Esta compra já está cancelada.' using errcode = 'P0001'; end if;
  if v_p.status = 'received' then
    if v_role <> 'admin' then raise exception 'Apenas administradores podem cancelar compras já recebidas.' using errcode = '42501'; end if;
    perform public._lock_balances(p_store, array(select product_id from public.stock_movements where purchase_id = v_p.id));
    for v_m in select * from public.stock_movements
                where purchase_id = v_p.id and reverses_movement_id is null and reversed_by_movement_id is null
                order by product_id loop
      perform public._apply_movement(p_store, v_m.product_id, 'out', 'purchase_cancel', v_m.quantity, v_op,
        p_unit_cost => v_m.unit_cost, p_notes => 'Cancelamento da compra #' || v_p.number || ': ' || trim(p_reason),
        p_purchase_id => v_p.id, p_reverses => v_m.id, p_document_ref => v_m.document_ref);
    end loop;
  end if;
  update public.purchases set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now(), cancel_reason = trim(p_reason)
   where id = v_p.id;
  perform public._audit(p_store, 'purchase_cancelled', 'purchases', v_p.id,
    jsonb_build_object('number', v_p.number, 'previous_status', v_p.status, 'reason', p_reason));
  return public._idem_end(p_store, p_request_id, 'cancel_purchase', jsonb_build_object('purchase_id', v_p.id));
end $$;

-- ---------- Vendas ----------
create or replace function public.create_sale(
  p_store uuid, p_data jsonb, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_sale_id uuid; v_number bigint; v_item jsonb; v_prod public.products; v_i int := 0;
  v_line numeric; v_subtotal numeric := 0; v_discount numeric; v_total numeric; v_price numeric;
  v_needed uuid[] := '{}'; v_op uuid := gen_random_uuid(); v_si_id uuid; v_mov public.stock_movements;
  v_cost_total numeric; v_known boolean; v_sale_cost numeric := 0; v_sale_known boolean := true;
  v_recipe public.recipes; v_ri record; v_ing_qty numeric; v_sold_at timestamptz;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;

  if jsonb_typeof(p_data->'items') <> 'array' or jsonb_array_length(p_data->'items') = 0 then
    raise exception 'Adicione pelo menos um item à venda.' using errcode = '22023';
  end if;
  v_discount := coalesce(nullif(p_data->>'discount', '')::numeric, 0);
  if v_discount < 0 then raise exception 'O desconto não pode ser negativo.' using errcode = '22023'; end if;
  v_sold_at := coalesce(nullif(p_data->>'sold_at', '')::timestamptz, now());
  if v_sold_at > now() + interval '5 minutes' then raise exception 'A data da venda não pode estar no futuro.' using errcode = '22023'; end if;

  -- 1) valida itens e coleta todos os produtos que terão estoque baixado
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and store_id = p_store;
    if v_prod.id is null then raise exception 'Item % da venda: produto inválido.', v_i using errcode = '22023'; end if;
    if not v_prod.active then raise exception '"%" está inativo.', v_prod.name using errcode = '22023'; end if;
    if coalesce((v_item->>'quantity')::numeric, 0) <= 0 then
      raise exception 'Quantidade inválida para "%".', v_prod.name using errcode = '22023';
    end if;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      if v_recipe.id is null or not exists (select 1 from public.recipe_items where recipe_id = v_recipe.id) then
        raise exception '"%" baixa estoque por ficha técnica, mas a ficha não está cadastrada.', v_prod.name using errcode = '22023';
      end if;
      v_needed := v_needed || array(select ingredient_id from public.recipe_items where recipe_id = v_recipe.id);
    else
      v_needed := v_needed || v_prod.id;
    end if;
  end loop;

  perform public._lock_balances(p_store, v_needed);

  v_number := public._next_number(p_store, 'sale');
  insert into public.sales(store_id, number, sold_at, subtotal, discount, total, payment_method, channel, external_ref, notes, created_by)
  values (p_store, v_number, v_sold_at, 0, 0, 0,
          nullif(p_data->>'payment_method', '')::public.payment_method,
          coalesce(nullif(p_data->>'channel', ''), 'balcao'), nullif(p_data->>'external_ref', ''),
          nullif(trim(coalesce(p_data->>'notes', '')), ''), auth.uid())
  returning id into v_sale_id;

  -- 2) itens + movimentações
  v_i := 0;
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid;
    v_price := coalesce(nullif(v_item->>'unit_price', '')::numeric, v_prod.sale_price);
    if v_price is null or v_price < 0 then
      raise exception 'Informe o preço de venda de "%".', v_prod.name using errcode = '22023';
    end if;
    v_line := round((v_item->>'quantity')::numeric * v_price - coalesce(nullif(v_item->>'discount', '')::numeric, 0), 2);
    if v_line < 0 then raise exception 'O desconto de "%" é maior que o valor do item.', v_prod.name using errcode = '22023'; end if;

    insert into public.sale_items(sale_id, store_id, product_id, quantity, unit_price, discount, total, sort_order)
    values (v_sale_id, p_store, v_prod.id, (v_item->>'quantity')::numeric, v_price,
            coalesce(nullif(v_item->>'discount', '')::numeric, 0), v_line, v_i)
    returning id into v_si_id;

    v_cost_total := 0; v_known := true;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      for v_ri in select * from public.recipe_items where recipe_id = v_recipe.id order by sort_order, id loop
        v_ing_qty := round((v_item->>'quantity')::numeric * v_ri.quantity * (1 + v_ri.loss_pct / 100) / v_recipe.yield_qty, 3);
        continue when v_ing_qty <= 0;
        v_mov := public._apply_movement(p_store, v_ri.ingredient_id, 'out', 'sale', v_ing_qty, v_op,
          p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
        v_cost_total := v_cost_total + v_mov.total_cost;
        v_known := v_known and v_mov.unit_cost > 0;
      end loop;
    else
      v_mov := public._apply_movement(p_store, v_prod.id, 'out', 'sale', (v_item->>'quantity')::numeric, v_op,
        p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
      v_cost_total := v_mov.total_cost;
      v_known := v_mov.unit_cost > 0;
    end if;
    update public.sale_items set cost_total = v_cost_total, cost_known = v_known where id = v_si_id;
    v_subtotal := v_subtotal + v_line;
    v_sale_cost := v_sale_cost + v_cost_total;
    v_sale_known := v_sale_known and v_known;
  end loop;

  if v_discount > v_subtotal then raise exception 'O desconto é maior que o subtotal da venda.' using errcode = '22023'; end if;
  v_total := v_subtotal - v_discount;
  update public.sales set subtotal = v_subtotal, discount = v_discount, total = v_total,
         cost_total = v_sale_cost, cost_complete = v_sale_known where id = v_sale_id;

  return public._idem_end(p_store, p_request_id, 'create_sale',
    jsonb_build_object('sale_id', v_sale_id, 'number', v_number, 'total', v_total));
end $$;

create or replace function public.cancel_sale(
  p_store uuid, p_sale uuid, p_reason text, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_s public.sales; v_m public.stock_movements; v_op uuid := gen_random_uuid();
begin
  perform public._require_role(p_store, true);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe o motivo do cancelamento.' using errcode = '22023'; end if;
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status = 'cancelled' then raise exception 'Esta venda já está cancelada.' using errcode = 'P0001'; end if;
  perform public._lock_balances(p_store, array(select product_id from public.stock_movements where sale_id = v_s.id));
  for v_m in select * from public.stock_movements
              where sale_id = v_s.id and reverses_movement_id is null and reversed_by_movement_id is null
              order by product_id loop
    perform public._apply_movement(p_store, v_m.product_id, 'in', 'sale_cancel', v_m.quantity, v_op,
      p_unit_cost => v_m.unit_cost, p_notes => 'Cancelamento da venda #' || v_s.number || ': ' || trim(p_reason),
      p_sale_id => v_s.id, p_sale_item_id => v_m.sale_item_id, p_reverses => v_m.id, p_document_ref => v_m.document_ref);
  end loop;
  update public.sales set status = 'cancelled', cancelled_by = auth.uid(), cancelled_at = now(), cancel_reason = trim(p_reason)
   where id = v_s.id;
  perform public._audit(p_store, 'sale_cancelled', 'sales', v_s.id, jsonb_build_object('number', v_s.number, 'total', v_s.total, 'reason', p_reason));
  return public._idem_end(p_store, p_request_id, 'cancel_sale', jsonb_build_object('sale_id', v_s.id));
end $$;

-- ---------- Inventário ----------
create or replace function public.save_inventory_count(
  p_store uuid, p_count uuid, p_notes text, p_items jsonb, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_id uuid := p_count; v_status public.inventory_status; v_item jsonb; v_prod public.products;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if jsonb_typeof(p_items) <> 'array' then raise exception 'Itens inválidos.' using errcode = '22023'; end if;
  if v_id is null then
    insert into public.inventory_counts(store_id, number, notes, created_by)
    values (p_store, public._next_number(p_store, 'inventory'), nullif(trim(coalesce(p_notes, '')), ''), auth.uid())
    returning id into v_id;
  else
    select status into v_status from public.inventory_counts where id = v_id and store_id = p_store for update;
    if v_status is null then raise exception 'Inventário não encontrado.' using errcode = 'P0002'; end if;
    if v_status <> 'open' then raise exception 'Este inventário já foi finalizado.' using errcode = 'P0001'; end if;
    update public.inventory_counts set notes = nullif(trim(coalesce(p_notes, '')), '') where id = v_id;
    delete from public.inventory_count_items where inventory_count_id = v_id;
  end if;
  for v_item in select * from jsonb_array_elements(p_items) loop
    continue when nullif(v_item->>'counted_qty', '') is null;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and store_id = p_store;
    if v_prod.id is null or v_prod.stock_mode <> 'stock' then raise exception 'Produto inválido no inventário.' using errcode = '22023'; end if;
    if (v_item->>'counted_qty')::numeric < 0 then
      raise exception 'A quantidade contada de "%" não pode ser negativa.', v_prod.name using errcode = '22023';
    end if;
    insert into public.inventory_count_items(inventory_count_id, store_id, product_id, counted_qty, reason)
    values (v_id, p_store, v_prod.id, (v_item->>'counted_qty')::numeric, nullif(trim(coalesce(v_item->>'reason', '')), ''));
  end loop;
  return public._idem_end(p_store, p_request_id, 'save_inventory_count', jsonb_build_object('inventory_count_id', v_id));
end $$;

create or replace function public.confirm_inventory_count(
  p_store uuid, p_count uuid, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_c public.inventory_counts; v_it record; v_theo numeric; v_diff numeric;
  v_mov public.stock_movements; v_op uuid := gen_random_uuid(); v_adj int := 0;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  select * into v_c from public.inventory_counts where id = p_count and store_id = p_store for update;
  if v_c.id is null then raise exception 'Inventário não encontrado.' using errcode = 'P0002'; end if;
  if v_c.status <> 'open' then raise exception 'Este inventário já foi finalizado.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.inventory_count_items where inventory_count_id = v_c.id) then
    raise exception 'Informe a contagem de pelo menos um item.' using errcode = '22023';
  end if;
  perform public._lock_balances(p_store, array(select product_id from public.inventory_count_items where inventory_count_id = v_c.id));
  for v_it in select i.*, p.name from public.inventory_count_items i join public.products p on p.id = i.product_id
               where i.inventory_count_id = v_c.id order by i.product_id loop
    select quantity into v_theo from public.stock_balances where product_id = v_it.product_id;
    v_diff := v_it.counted_qty - v_theo;
    v_mov := null;
    if v_diff <> 0 then
      v_mov := public._apply_movement(p_store, v_it.product_id,
        case when v_diff > 0 then 'in'::public.movement_direction else 'out'::public.movement_direction end,
        'inventory_adjustment', abs(v_diff), v_op,
        p_notes => coalesce('Inventário #' || v_c.number || ': ' || v_it.reason, 'Inventário #' || v_c.number),
        p_document_ref => 'Inventário #' || v_c.number, p_inventory_id => v_c.id);
      v_adj := v_adj + 1;
    end if;
    update public.inventory_count_items set theoretical_qty = v_theo, difference = v_diff, movement_id = v_mov.id where id = v_it.id;
  end loop;
  update public.inventory_counts set status = 'confirmed', confirmed_by = auth.uid(), confirmed_at = now() where id = v_c.id;
  perform public._audit(p_store, 'inventory_confirmed', 'inventory_counts', v_c.id, jsonb_build_object('number', v_c.number, 'adjustments', v_adj));
  return public._idem_end(p_store, p_request_id, 'confirm_inventory_count',
    jsonb_build_object('inventory_count_id', v_c.id, 'adjustments', v_adj));
end $$;

create or replace function public.cancel_inventory_count(p_store uuid, p_count uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store);
  update public.inventory_counts set status = 'cancelled' where id = p_count and store_id = p_store and status = 'open';
  if not found then raise exception 'Inventário não encontrado ou já finalizado.' using errcode = 'P0001'; end if;
end $$;

-- ---------- Integridade / reconstrução ----------
create or replace function public.check_stock_integrity(p_store uuid)
returns table(product_id uuid, product_name text, cached numeric, computed numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store);
  return query
  select p.id, p.name, coalesce(b.quantity, 0)::numeric,
         coalesce((select sum(case when m.direction = 'in' then m.quantity else -m.quantity end)
                     from public.stock_movements m where m.product_id = p.id), 0)::numeric
    from public.products p left join public.stock_balances b on b.product_id = p.id
   where p.store_id = p_store
     and coalesce(b.quantity, 0) <> coalesce((select sum(case when m.direction = 'in' then m.quantity else -m.quantity end)
                                                 from public.stock_movements m where m.product_id = p.id), 0);
end $$;

-- Reprocessa as movimentações (ordem de registro) e recalcula saldo, custo médio e lotes.
create or replace function public._rebuild_product(p_product uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_m record; v_q numeric := 0; v_avg numeric := 0; v_store uuid;
begin
  select store_id into v_store from public.products where id = p_product;
  for v_m in select * from public.stock_movements where product_id = p_product order by created_at, id loop
    if v_m.direction = 'in' then
      v_avg := case when v_q <= 0 then v_m.unit_cost else round((v_q * v_avg + v_m.quantity * v_m.unit_cost) / (v_q + v_m.quantity), 4) end;
      v_q := v_q + v_m.quantity;
    else
      if v_m.reverses_movement_id is not null and v_q - v_m.quantity > 0 then
        v_avg := greatest(round((v_q * v_avg - v_m.quantity * v_m.unit_cost) / (v_q - v_m.quantity), 4), 0);
      end if;
      v_q := v_q - v_m.quantity;
    end if;
  end loop;
  insert into public.stock_balances(product_id, store_id, quantity, avg_cost, updated_at)
  values (p_product, v_store, v_q, greatest(v_avg, 0), now())
  on conflict (product_id) do update set quantity = excluded.quantity, avg_cost = excluded.avg_cost, updated_at = now();

  update public.stock_lots l set remaining_qty = greatest(least(l.received_qty,
      l.received_qty
      - coalesce((select sum(a.quantity) from public.stock_movement_lots a join public.stock_movements m on m.id = a.movement_id
                   where a.lot_id = l.id and m.direction = 'out'), 0)
      + coalesce((select sum(a.quantity) from public.stock_movement_lots a join public.stock_movements m on m.id = a.movement_id
                   where a.lot_id = l.id and m.direction = 'in'), 0)), 0)
   where l.product_id = p_product;
end $$;

create or replace function public.rebuild_stock_balances(p_store uuid) returns int
language plpgsql security definer set search_path = public as $$
declare v_p uuid; v_n int := 0;
begin
  perform public._require_role(p_store, true);
  perform 1 from public.stock_balances where store_id = p_store order by product_id for update;
  for v_p in select id from public.products where store_id = p_store and stock_mode = 'stock' order by id loop
    perform public._rebuild_product(v_p);
    v_n := v_n + 1;
  end loop;
  perform public._audit(p_store, 'stock_rebuilt', 'stock_balances', null, jsonb_build_object('products', v_n));
  return v_n;
end $$;

-- ---------- Loja: criação, padrões, membros ----------
create or replace function public._seed_store_defaults(p_store uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into public.units(store_id, code, name, allows_decimal) values
    (p_store, 'un', 'Unidade', false), (p_store, 'kg', 'Quilograma', true), (p_store, 'g', 'Grama', true),
    (p_store, 'L', 'Litro', true), (p_store, 'mL', 'Mililitro', true), (p_store, 'pct', 'Pacote', false),
    (p_store, 'cx', 'Caixa', false)
  on conflict do nothing;
  insert into public.categories(store_id, name, color, sort_order) values
    (p_store, 'Açaí', '#6A0E7B', 1), (p_store, 'Polpas e frutas', '#E2557A', 2),
    (p_store, 'Cremes e complementos', '#F6C94C', 3), (p_store, 'Ingredientes', '#6A9E38', 4),
    (p_store, 'Embalagens', '#16C5BD', 5), (p_store, 'Produtos para revenda', '#3B82F6', 6),
    (p_store, 'Materiais de limpeza', '#64748B', 7), (p_store, 'Outros', '#A3A3A3', 8)
  on conflict do nothing;
end $$;

-- Cria a loja. Regra: o primeiro usuário do sistema cria a primeira loja;
-- depois disso, só administradores existentes podem criar novas unidades.
create or replace function public.create_store(p_name text, p_phone text default null, p_address text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000'; end if;
  perform pg_advisory_xact_lock(hashtext('create_store'));
  if exists (select 1 from public.stores)
     and not exists (select 1 from public.store_members where user_id = auth.uid() and role = 'admin' and active) then
    raise exception 'Somente administradores podem criar novas lojas. Peça um convite ao administrador.' using errcode = '42501';
  end if;
  insert into public.profiles(id, email) select id, email from auth.users where id = auth.uid() on conflict do nothing;
  insert into public.stores(name, phone, address) values (trim(p_name), p_phone, p_address) returning id into v_id;
  insert into public.store_members(store_id, user_id, role) values (v_id, auth.uid(), 'admin');
  perform public._seed_store_defaults(v_id);
  perform public._audit(v_id, 'store_created', 'stores', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

create or replace function public.can_bootstrap_store() returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (select 1 from public.stores)
$$;

create or replace function public.invite_member(p_store uuid, p_email text, p_role public.member_role)
returns text language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_email text := lower(trim(p_email));
begin
  perform public._require_role(p_store, true);
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido.' using errcode = '22023'; end if;
  select id into v_user from public.profiles where lower(email) = v_email;
  if v_user is not null then
    insert into public.store_members(store_id, user_id, role) values (p_store, v_user, p_role)
    on conflict (store_id, user_id) do update set role = excluded.role, active = true;
    return 'added';
  end if;
  insert into public.store_invites(store_id, email, role, invited_by) values (p_store, v_email, p_role, auth.uid())
  on conflict (store_id, lower(email)) where accepted_at is null do update set role = excluded.role;
  perform public._audit(p_store, 'member_invited', 'store_invites', null, jsonb_build_object('email', v_email, 'role', p_role));
  return 'invited';
end $$;

-- ---------- Dados de demonstração ----------
-- Cria apenas CADASTROS de exemplo (sem estoque, preço ou custo), marcados como DEMO.
create or replace function public.seed_demo_data(p_store uuid) returns int
language plpgsql security definer set search_path = public as $$
declare v_un uuid; v_kg uuid; v_l uuid; v_n int;
begin
  perform public._require_role(p_store, true);
  if exists (select 1 from public.products where store_id = p_store and is_demo) then
    raise exception 'Os itens de demonstração já foram criados.' using errcode = 'P0001';
  end if;
  perform set_config('app.seeding_demo', 'on', true);
  select id into v_un from public.units where store_id = p_store and code = 'un';
  select id into v_kg from public.units where store_id = p_store and code = 'kg';
  select id into v_l from public.units where store_id = p_store and code = 'L';
  insert into public.products(store_id, sku, name, description, category_id, item_type, unit_id, track_lots, track_expiry, is_demo)
  select p_store, x.sku, x.name, 'Item de demonstração — será apagado em "Limpar dados de demonstração".',
         (select id from public.categories where store_id = p_store and name = x.cat), x.typ::public.item_type,
         case x.u when 'kg' then v_kg when 'L' then v_l else v_un end, x.lots, x.lots, true
    from (values
      ('DEMO-001', '[DEMO] Polpa de açaí', 'Açaí', 'ingredient', 'kg', true),
      ('DEMO-002', '[DEMO] Leite condensado', 'Cremes e complementos', 'ingredient', 'kg', true),
      ('DEMO-003', '[DEMO] Granola', 'Cremes e complementos', 'ingredient', 'kg', false),
      ('DEMO-004', '[DEMO] Copo 500 mL', 'Embalagens', 'packaging', 'un', false),
      ('DEMO-005', '[DEMO] Água mineral 500 mL', 'Produtos para revenda', 'resale', 'un', true)
    ) as x(sku, name, cat, typ, u, lots);
  get diagnostics v_n = row_count;
  perform set_config('app.seeding_demo', 'off', true);
  return v_n;
end $$;

-- Apaga itens DEMO e TUDO que os referencia (movimentos, lotes, vendas/compras/inventários
-- que contenham itens demo). Exige confirmação textual e é auditado.
create or replace function public.clear_demo_data(p_store uuid, p_confirmation text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_demo uuid[]; v_sales uuid[]; v_purch uuid[]; v_inv uuid[]; v_movs uuid[]; v_lots uuid[]; v_affected uuid[]; v_p uuid;
begin
  perform public._require_role(p_store, true);
  if p_confirmation is distinct from 'LIMPAR' then
    raise exception 'Digite LIMPAR para confirmar.' using errcode = '22023';
  end if;
  v_demo := array(select id from public.products where store_id = p_store and is_demo);
  if cardinality(v_demo) = 0 then return jsonb_build_object('products', 0); end if;
  perform set_config('app.allow_demo_cleanup', 'on', true);
  perform 1 from public.stock_balances where store_id = p_store order by product_id for update;

  v_sales := array(select distinct sale_id from public.sale_items where product_id = any(v_demo)
                   union select distinct sale_id from public.stock_movements where product_id = any(v_demo) and sale_id is not null);
  v_purch := array(select distinct purchase_id from public.purchase_items where product_id = any(v_demo));
  v_inv := array(select distinct inventory_count_id from public.inventory_count_items where product_id = any(v_demo));
  v_movs := array(select id from public.stock_movements where store_id = p_store and (
              product_id = any(v_demo) or sale_id = any(v_sales) or purchase_id = any(v_purch) or inventory_count_id = any(v_inv)));
  -- inclui estornos de movimentos removidos
  v_movs := v_movs || array(select id from public.stock_movements where reverses_movement_id = any(v_movs));
  v_lots := array(select id from public.stock_lots where product_id = any(v_demo)
                  union select lot_id from public.stock_movements where id = any(v_movs) and direction = 'in' and lot_id is not null
                         and reverses_movement_id is null);
  v_affected := array(select distinct product_id from public.stock_movements where id = any(v_movs) and not (product_id = any(v_demo)));

  update public.inventory_count_items set movement_id = null where movement_id = any(v_movs);
  delete from public.stock_movement_lots where movement_id = any(v_movs) or lot_id = any(v_lots);
  update public.stock_movements set lot_id = null where lot_id = any(v_lots);
  delete from public.stock_movements where id = any(v_movs);
  delete from public.stock_lots where id = any(v_lots);
  delete from public.sales where id = any(v_sales);
  delete from public.purchases where id = any(v_purch);
  delete from public.inventory_counts where id = any(v_inv);
  delete from public.recipe_items where ingredient_id = any(v_demo);
  delete from public.recipes where product_id = any(v_demo);
  delete from public.products where id = any(v_demo);
  foreach v_p in array v_affected loop perform public._rebuild_product(v_p); end loop;
  perform set_config('app.allow_demo_cleanup', 'off', true);
  perform public._audit(p_store, 'demo_data_cleared', 'products', null,
    jsonb_build_object('products', cardinality(v_demo), 'sales', cardinality(v_sales), 'purchases', cardinality(v_purch)));
  return jsonb_build_object('products', cardinality(v_demo), 'sales', cardinality(v_sales), 'purchases', cardinality(v_purch));
end $$;

-- ---------- Ficha técnica (salva tudo de uma vez) ----------
create or replace function public.save_recipe(
  p_store uuid, p_product uuid, p_yield numeric, p_notes text, p_items jsonb
) returns uuid language plpgsql security definer set search_path = public as $$
declare v_recipe uuid; v_item jsonb; v_i int := 0;
begin
  perform public._require_role(p_store, true);
  if not exists (select 1 from public.products where id = p_product and store_id = p_store and stock_mode = 'recipe') then
    raise exception 'Este produto não está configurado para baixa por ficha técnica.' using errcode = '22023';
  end if;
  if coalesce(p_yield, 0) <= 0 then raise exception 'O rendimento deve ser maior que zero.' using errcode = '22023'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Adicione pelo menos um ingrediente.' using errcode = '22023';
  end if;
  insert into public.recipes(store_id, product_id, yield_qty, notes) values (p_store, p_product, p_yield, nullif(trim(coalesce(p_notes, '')), ''))
  on conflict (product_id) do update set yield_qty = excluded.yield_qty, notes = excluded.notes, active = true
  returning id into v_recipe;
  delete from public.recipe_items where recipe_id = v_recipe;
  for v_item in select * from jsonb_array_elements(p_items) loop
    v_i := v_i + 1;
    if coalesce((v_item->>'quantity')::numeric, 0) <= 0 then
      raise exception 'Informe a quantidade do ingrediente %.', v_i using errcode = '22023';
    end if;
    insert into public.recipe_items(recipe_id, store_id, ingredient_id, quantity, loss_pct, sort_order)
    values (v_recipe, p_store, (v_item->>'ingredient_id')::uuid, (v_item->>'quantity')::numeric,
            coalesce(nullif(v_item->>'loss_pct', '')::numeric, 0), v_i);
  end loop;
  return v_recipe;
exception when unique_violation then
  raise exception 'O mesmo ingrediente aparece mais de uma vez na ficha.' using errcode = '22023';
end $$;

-- ---------- Permissões de execução ----------
revoke all on all functions in schema public from public, anon;
grant execute on function
  public.register_entry(uuid, uuid, numeric, numeric, uuid, timestamptz, text, text, date, text, public.movement_reason, uuid),
  public.register_exit(uuid, uuid, numeric, public.movement_reason, text, uuid, timestamptz, uuid),
  public.reverse_movement(uuid, uuid, text, uuid),
  public.save_purchase(uuid, uuid, jsonb, uuid),
  public.receive_purchase(uuid, uuid, date, uuid),
  public.cancel_purchase(uuid, uuid, text, uuid),
  public.create_sale(uuid, jsonb, uuid),
  public.cancel_sale(uuid, uuid, text, uuid),
  public.save_inventory_count(uuid, uuid, text, jsonb, uuid),
  public.confirm_inventory_count(uuid, uuid, uuid),
  public.cancel_inventory_count(uuid, uuid),
  public.check_stock_integrity(uuid),
  public.rebuild_stock_balances(uuid),
  public.create_store(text, text, text),
  public.can_bootstrap_store(),
  public.invite_member(uuid, text, public.member_role),
  public.save_recipe(uuid, uuid, numeric, text, jsonb),
  public.seed_demo_data(uuid),
  public.clear_demo_data(uuid, text),
  public.is_store_member(uuid), public.is_store_admin(uuid), public.current_role_in_store(uuid)
to authenticated;
-- funções internas (prefixo _) NÃO são expostas ao cliente.

-- ===================== supabase/migrations/20261013000004_reports.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 004: views, dashboard e relatórios
-- Definições financeiras (usadas em todo o sistema):
--   Receita bruta  = Σ total das vendas confirmadas (após descontos).
--   CMV            = Σ custo das saídas por venda (custo médio no momento).
--   Margem bruta   = Receita bruta − CMV. Só é exibida quando TODOS os itens
--                    vendidos no período têm custo conhecido (> 0).
--   Lucro líquido  = NÃO calculado: exigiria despesas, impostos e taxas.
-- =====================================================================

-- Posição de estoque (security_invoker => respeita RLS do usuário)
create or replace view public.v_stock_position with (security_invoker = true) as
select
  p.id, p.store_id, p.sku, p.barcode, p.name, p.description, p.item_type, p.stock_mode,
  p.category_id, c.name as category_name, c.color as category_color,
  p.unit_id, u.code as unit_code, u.allows_decimal,
  p.min_stock, p.max_stock, p.cost_price, p.sale_price, p.default_supplier_id,
  s.name as supplier_name, p.track_lots, p.track_expiry, p.active, p.is_demo,
  p.created_at, p.updated_at,
  coalesce(b.quantity, 0) as quantity,
  case when coalesce(b.avg_cost, 0) > 0 then b.avg_cost else p.cost_price end as unit_cost,
  round(greatest(coalesce(b.quantity, 0), 0) * case when coalesce(b.avg_cost, 0) > 0 then b.avg_cost else p.cost_price end, 2) as stock_value,
  b.last_movement_at,
  case
    when p.stock_mode = 'recipe' then 'recipe'
    when coalesce(b.quantity, 0) <= 0 then 'out'
    when p.min_stock > 0 and b.quantity < p.min_stock then 'low'
    when p.max_stock is not null and b.quantity > p.max_stock then 'over'
    else 'ok'
  end as stock_status,
  (select min(l.expiry_date) from public.stock_lots l where l.product_id = p.id and l.remaining_qty > 0) as next_expiry
from public.products p
join public.units u on u.id = p.unit_id
left join public.categories c on c.id = p.category_id
left join public.suppliers s on s.id = p.default_supplier_id
left join public.stock_balances b on b.product_id = p.id;

create or replace view public.v_lots with (security_invoker = true) as
select l.*, p.name as product_name, p.sku, u.code as unit_code, sp.name as supplier_name,
       (l.expiry_date - (now() at time zone st.timezone)::date) as days_to_expiry
  from public.stock_lots l
  join public.products p on p.id = l.product_id
  join public.units u on u.id = p.unit_id
  join public.stores st on st.id = l.store_id
  left join public.suppliers sp on sp.id = l.supplier_id;

create or replace view public.v_movements with (security_invoker = true) as
select m.*, p.name as product_name, p.sku, u.code as unit_code, p.category_id,
       pr.full_name as created_by_name, sp.name as supplier_name, l.lot_code, l.expiry_date as lot_expiry
  from public.stock_movements m
  join public.products p on p.id = m.product_id
  join public.units u on u.id = p.unit_id
  left join public.profiles pr on pr.id = m.created_by
  left join public.suppliers sp on sp.id = m.supplier_id
  left join public.stock_lots l on l.id = m.lot_id;

grant select on public.v_stock_position, public.v_lots, public.v_movements to authenticated;

-- ---------- Dashboard ----------
create or replace function public.get_dashboard(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_today date; v_from timestamptz; v_to timestamptz; v_max_days int; v_res jsonb;
  v_base numeric;
begin
  perform public._require_role(p_store);
  if p_from is null or p_to is null or p_from > p_to then raise exception 'Período inválido.' using errcode = '22023'; end if;
  if p_to - p_from > 731 then raise exception 'O período máximo é de 2 anos.' using errcode = '22023'; end if;
  select timezone, (select max(d) from unnest(expiry_alert_days) d) into v_tz, v_max_days from public.stores where id = p_store;
  v_today := (now() at time zone v_tz)::date;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;

  select coalesce(sum(case when direction = 'in' then total_cost else -total_cost end), 0) into v_base
    from public.stock_movements where store_id = p_store and created_at < v_from;

  with pos as (
    select * from public.v_stock_position where store_id = p_store and active and stock_mode = 'stock'
  ), sales_p as (
    select * from public.sales where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ), days as (
    select d::date as day from generate_series(p_from, p_to, interval '1 day') d
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'active_skus', (select count(*) from public.products where store_id = p_store and active),
      'stock_skus', (select count(*) from pos),
      'qty_by_unit', coalesce((select jsonb_agg(jsonb_build_object('unit', unit_code, 'quantity', q, 'skus', n) order by unit_code)
                                 from (select unit_code, sum(greatest(quantity, 0)) q, count(*) n from pos group by unit_code) x), '[]'::jsonb),
      'stock_value', coalesce((select sum(stock_value) from pos), 0),
      'below_min', (select count(*) from pos where stock_status = 'low'),
      'out_of_stock', (select count(*) from pos where stock_status = 'out'),
      'expiring_lots', (select count(*) from public.stock_lots l join public.products p on p.id = l.product_id
                          where l.store_id = p_store and p.active and l.remaining_qty > 0
                            and l.expiry_date between v_today and v_today + v_max_days),
      'expired_lots', (select count(*) from public.stock_lots l join public.products p on p.id = l.product_id
                         where l.store_id = p_store and p.active and l.remaining_qty > 0 and l.expiry_date < v_today),
      'purchases_count', (select count(*) from public.purchases where store_id = p_store and status = 'received'
                            and received_date between p_from and p_to),
      'purchases_total', (select coalesce(sum(total), 0) from public.purchases where store_id = p_store and status = 'received'
                            and received_date between p_from and p_to),
      'sales_count', (select count(*) from sales_p),
      'revenue', (select coalesce(sum(total), 0) from sales_p),
      'cogs', (select coalesce(sum(cost_total), 0) from sales_p),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sales_p),
      'sales_missing_cost', (select count(*) from sales_p where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sales_p)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', z.day, 'in_value', z.in_value, 'out_value', z.out_value, 'in_count', z.in_count, 'out_count', z.out_count,
        'revenue', z.revenue, 'sales', z.sales, 'stock_value', round(v_base + z.cum, 2)) order by z.day)
      from (
        select d.day,
               coalesce(mv.in_value, 0) in_value, coalesce(mv.out_value, 0) out_value,
               coalesce(mv.in_count, 0) in_count, coalesce(mv.out_count, 0) out_count,
               coalesce(sl.revenue, 0) revenue, coalesce(sl.cnt, 0) sales,
               sum(coalesce(mv.net_value, 0)) over (order by d.day) cum
          from days d
          left join (select (created_at at time zone v_tz)::date as day,
                            sum(total_cost) filter (where direction = 'in') as in_value,
                            sum(total_cost) filter (where direction = 'out') as out_value,
                            count(*) filter (where direction = 'in') as in_count,
                            count(*) filter (where direction = 'out') as out_count,
                            sum(case when direction = 'in' then total_cost else -total_cost end) as net_value
                       from public.stock_movements where store_id = p_store and created_at >= v_from and created_at < v_to
                      group by 1) mv on mv.day = d.day
          left join (select (sold_at at time zone v_tz)::date as day, sum(total) revenue, count(*) cnt from sales_p group by 1) sl on sl.day = d.day
      ) z), '[]'::jsonb),
    'top_products', coalesce((select jsonb_agg(x order by x->>'revenue' desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'unit', u.code,
                                  'quantity', sum(si.quantity), 'revenue', sum(si.total)) x
          from public.sale_items si join sales_p s on s.id = si.sale_id
          join public.products p on p.id = si.product_id join public.units u on u.id = p.unit_id
         group by p.id, p.name, u.code order by sum(si.total) desc limit 8) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(jsonb_build_object('category', coalesce(category_name, 'Sem categoria'),
                                  'color', category_color, 'value', v, 'skus', n) order by v desc)
        from (select category_name, category_color, sum(stock_value) v, count(*) n from pos group by 1, 2) c), '[]'::jsonb),
    'critical', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'unit', unit_code,
                                  'quantity', quantity, 'min_stock', min_stock, 'status', stock_status) order by stock_status, name)
        from (select * from pos where stock_status in ('low', 'out') order by stock_status, quantity limit 10) c), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(jsonb_build_object('lot_id', l.id, 'product_id', l.product_id, 'name', p.name,
                                  'lot_code', l.lot_code, 'remaining', l.remaining_qty, 'unit', u.code,
                                  'expiry_date', l.expiry_date, 'days', l.expiry_date - v_today) order by l.expiry_date)
        from (select * from public.stock_lots where store_id = p_store and remaining_qty > 0
                and expiry_date <= v_today + v_max_days order by expiry_date limit 10) l
        join public.products p on p.id = l.product_id and p.active join public.units u on u.id = p.unit_id), '[]'::jsonb),
    'recent', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'product', m.product_name, 'direction', m.direction,
                                  'reason', m.reason, 'quantity', m.quantity, 'unit', m.unit_code,
                                  'occurred_at', m.occurred_at, 'user', m.created_by_name) order by m.created_at desc)
        from (select * from public.v_movements where store_id = p_store order by created_at desc limit 8) m), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

-- ---------- Relatórios ----------
create or replace function public.report_sales_by_day(p_store uuid, p_from date, p_to date)
returns table(day date, sales bigint, revenue numeric, discounts numeric, cogs numeric, cost_complete boolean)
language plpgsql stable security definer set search_path = public as $$
declare v_tz text;
begin
  perform public._require_role(p_store);
  select timezone into v_tz from public.stores where id = p_store;
  return query
  select (s.sold_at at time zone v_tz)::date, count(*), sum(s.total), sum(s.discount), sum(s.cost_total), bool_and(s.cost_complete)
    from public.sales s
   where s.store_id = p_store and s.status = 'confirmed'
     and s.sold_at >= (p_from::timestamp at time zone v_tz) and s.sold_at < ((p_to + 1)::timestamp at time zone v_tz)
   group by 1 order by 1;
end $$;

create or replace function public.report_product_sales(p_store uuid, p_from date, p_to date, p_category uuid default null)
returns table(product_id uuid, name text, sku text, category text, unit text, quantity numeric, revenue numeric,
              cogs numeric, cost_complete boolean, gross_margin numeric, margin_pct numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_tz text;
begin
  perform public._require_role(p_store);
  select timezone into v_tz from public.stores where id = p_store;
  return query
  select p.id, p.name, p.sku, c.name, u.code, sum(si.quantity), sum(si.total), sum(si.cost_total), bool_and(si.cost_known),
         case when bool_and(si.cost_known) then sum(si.total) - sum(si.cost_total) end,
         case when bool_and(si.cost_known) and sum(si.total) > 0 then round((sum(si.total) - sum(si.cost_total)) / sum(si.total) * 100, 1) end
    from public.sale_items si
    join public.sales s on s.id = si.sale_id
    join public.products p on p.id = si.product_id
    join public.units u on u.id = p.unit_id
    left join public.categories c on c.id = p.category_id
   where s.store_id = p_store and s.status = 'confirmed'
     and s.sold_at >= (p_from::timestamp at time zone v_tz) and s.sold_at < ((p_to + 1)::timestamp at time zone v_tz)
     and (p_category is null or p.category_id = p_category)
   group by p.id, p.name, p.sku, c.name, u.code
   order by sum(si.total) desc;
end $$;

create or replace function public.report_purchases_by_supplier(p_store uuid, p_from date, p_to date)
returns table(supplier_id uuid, supplier text, purchases bigint, subtotal numeric, discounts numeric, freight numeric, total numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store);
  return query
  select pu.supplier_id, coalesce(s.name, 'Sem fornecedor'), count(*), sum(pu.subtotal), sum(pu.discount), sum(pu.freight), sum(pu.total)
    from public.purchases pu left join public.suppliers s on s.id = pu.supplier_id
   where pu.store_id = p_store and pu.status = 'received' and pu.received_date between p_from and p_to
   group by 1, 2 order by sum(pu.total) desc;
end $$;

grant execute on function public.get_dashboard(uuid, date, date), public.report_sales_by_day(uuid, date, date),
  public.report_product_sales(uuid, date, date, uuid), public.report_purchases_by_supplier(uuid, date, date) to authenticated;

-- Garantia final: o papel anônimo não acessa nada (o Supabase concede privilégios padrão a anon).
revoke all on all tables in schema public from anon;
revoke all on all functions in schema public from anon, public;
grant execute on function public.get_dashboard(uuid, date, date), public.report_sales_by_day(uuid, date, date),
  public.report_product_sales(uuid, date, date, uuid), public.report_purchases_by_supplier(uuid, date, date) to authenticated;
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on functions from anon, public;

-- ===================== supabase/migrations/20261013000005_storage.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 005: armazenamento do logo da loja
-- Bucket público para leitura (o logo aparece na tela de login);
-- upload/remoção apenas por administradores, na pasta {store_id}/.
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('store-assets', 'store-assets', true, 2097152, array['image/png', 'image/jpeg', 'image/webp', 'image/svg+xml'])
on conflict (id) do nothing;

create policy store_assets_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'store-assets' and public.is_store_admin(((storage.foldername(name))[1])::uuid));
create policy store_assets_admin_update on storage.objects for update to authenticated
  using (bucket_id = 'store-assets' and public.is_store_admin(((storage.foldername(name))[1])::uuid));
create policy store_assets_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'store-assets' and public.is_store_admin(((storage.foldername(name))[1])::uuid));


-- ===================== supabase/migrations/20261013000006_payout_rules.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 006: regras de repasse dos canais de aplicativo
-- stores.payout_rules guarda, por canal (ifood, 99food, keeta…), quando a plataforma paga a loja:
--   {"keeta": {"cycle":"weekly","weekday":3}}   -- semana seg–dom, paga na quarta seguinte
--   {"ifood": {"cycle":"delay","days":30}}      -- N dias após a venda
--   {"99food": {"cycle":"monthly","day":10}}    -- dia X do mês seguinte
-- Canal sem regra salva usa o padrão do app (semanal, quarta-feira).
-- =====================================================================
alter table public.stores
  add column payout_rules jsonb not null default '{}'::jsonb,
  add constraint payout_rules_is_object check (jsonb_typeof(payout_rules) = 'object');

grant update (payout_rules) on public.stores to authenticated;


-- ===================== supabase/migrations/20261013000007_payment_app_invoiced.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 007: formas de pagamento "Apps" e "Faturado"
-- 'app'      = cliente pagou pelo aplicativo (iFood, 99Food, Keeta…)
-- 'invoiced' = venda faturada (paga depois, por boleto/transferência)
-- =====================================================================
alter type public.payment_method add value if not exists 'app';
alter type public.payment_method add value if not exists 'invoiced';


-- ===================== supabase/migrations/20261013000008_customers.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 008: clientes (revenda para buffets, PF e PJ)
--   * customers: cadastro com código aleatório de 4 dígitos, único por loja.
--   * sales.customer_id: o pedido do cliente é uma venda (baixa estoque, custo,
--     cancelamento por estorno e relatórios continuam iguais). Canal "revenda"
--     exige cliente.
--   * v_customer_summary: pedidos, total comprado, ticket médio e último pedido.
-- Qualquer membro cadastra/edita clientes (o operador lança pedidos);
-- só administrador exclui, e cliente com pedidos não pode ser excluído (inative).
-- =====================================================================

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  code char(4) not null check (code ~ '^[0-9]{4}$'),
  person_type text not null default 'pj' check (person_type in ('pf', 'pj')),
  name text not null check (length(trim(name)) between 2 and 160),
  trade_name text,
  document text,                       -- somente dígitos (CPF 11 / CNPJ 14)
  contact_name text,
  phone_landline text,                 -- telefone fixo
  phone_mobile text,                   -- celular / WhatsApp
  website text,                        -- site (PJ)
  email text check (email is null or email = '' or email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  address text,
  notes text,
  active boolean not null default true,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customers_document_valid check (
    document is null
    or (person_type = 'pf' and document ~ '^[0-9]{11}$')
    or (person_type = 'pj' and document ~ '^[0-9]{14}$')),
  unique (id, store_id)
);
create unique index customers_store_code_uq on public.customers(store_id, code);
create unique index customers_store_document_uq on public.customers(store_id, document) where document is not null;
create index customers_store_active_idx on public.customers(store_id, active);
create index customers_name_trgm on public.customers using gin (name gin_trgm_ops);
create trigger customers_updated before update on public.customers
  for each row execute function public.tg_set_updated_at();

-- Código aleatório de 4 dígitos (1000–9999), gerado no banco; o app não escolhe nem altera.
create or replace function public.tg_customers_before() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_code text; v_try int := 0;
begin
  if tg_op = 'INSERT' then
    perform pg_advisory_xact_lock(hashtextextended('customer_code:' || new.store_id::text, 0));
    loop
      v_code := (1000 + floor(random() * 9000))::int::text;
      exit when not exists (select 1 from public.customers where store_id = new.store_id and code = v_code);
      v_try := v_try + 1;
      if v_try > 300 then raise exception 'Todos os códigos de cliente (1000–9999) desta loja já foram usados.'; end if;
    end loop;
    new.code := v_code;
    new.created_by := auth.uid();
  else
    if new.store_id <> old.store_id then raise exception 'Não é permitido mudar a loja do cliente.'; end if;
    new.code := old.code;
  end if;
  return new;
end $$;
create trigger customers_before before insert or update on public.customers
  for each row execute function public.tg_customers_before();

create or replace function public.tg_customers_no_delete_with_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.sales where customer_id = old.id) then
    raise exception 'Este cliente possui pedidos e não pode ser excluído. Inative-o.' using errcode = 'P0001';
  end if;
  return old;
end $$;
create trigger customers_no_delete before delete on public.customers
  for each row execute function public.tg_customers_no_delete_with_history();

create trigger audit_customers after insert or update or delete on public.customers
  for each row execute function public.tg_audit_row();

-- Pedido ↔ cliente (mesma loja garantida pela FK composta)
alter table public.sales add column customer_id uuid;
alter table public.sales add constraint sales_customer_fk
  foreign key (customer_id, store_id) references public.customers(id, store_id);
create index sales_customer_idx on public.sales(customer_id, sold_at desc) where customer_id is not null;

-- ---------- RLS e permissões ----------
alter table public.customers enable row level security;
create policy customers_select on public.customers for select to authenticated using (public.is_store_member(store_id));
create policy customers_insert on public.customers for insert to authenticated with check (public.is_store_member(store_id));
create policy customers_update on public.customers for update to authenticated
  using (public.is_store_member(store_id)) with check (public.is_store_member(store_id));
create policy customers_delete on public.customers for delete to authenticated using (public.is_store_admin(store_id));

grant select, delete on public.customers to authenticated;
grant insert (store_id, person_type, name, trade_name, document, contact_name, phone_landline, phone_mobile, website, email, address, notes, active)
  on public.customers to authenticated;
grant update (person_type, name, trade_name, document, contact_name, phone_landline, phone_mobile, website, email, address, notes, active)
  on public.customers to authenticated;
grant execute on function public.tg_customers_before(), public.tg_customers_no_delete_with_history() to authenticated;

-- ---------- Resumo por cliente ----------
create or replace view public.v_customer_summary with (security_invoker = true) as
select c.*,
  coalesce(s.orders_count, 0) as orders_count,
  coalesce(s.total_spent, 0) as total_spent,
  case when coalesce(s.orders_count, 0) > 0 then round(s.total_spent / s.orders_count, 2) else 0 end as avg_ticket,
  s.last_order_at
from public.customers c
left join (
  select customer_id, count(*) as orders_count, sum(total) as total_spent, max(sold_at) as last_order_at
    from public.sales where status = 'confirmed' and customer_id is not null group by customer_id
) s on s.customer_id = c.id;
grant select on public.v_customer_summary to authenticated;

-- ---------- create_sale com cliente ----------
create or replace function public.create_sale(
  p_store uuid, p_data jsonb, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_sale_id uuid; v_number bigint; v_item jsonb; v_prod public.products; v_i int := 0;
  v_line numeric; v_subtotal numeric := 0; v_discount numeric; v_total numeric; v_price numeric;
  v_needed uuid[] := '{}'; v_op uuid := gen_random_uuid(); v_si_id uuid; v_mov public.stock_movements;
  v_cost_total numeric; v_known boolean; v_sale_cost numeric := 0; v_sale_known boolean := true;
  v_recipe public.recipes; v_ri record; v_ing_qty numeric; v_sold_at timestamptz;
  v_channel text; v_customer public.customers; v_customer_id uuid;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;

  if jsonb_typeof(p_data->'items') <> 'array' or jsonb_array_length(p_data->'items') = 0 then
    raise exception 'Adicione pelo menos um item à venda.' using errcode = '22023';
  end if;
  v_discount := coalesce(nullif(p_data->>'discount', '')::numeric, 0);
  if v_discount < 0 then raise exception 'O desconto não pode ser negativo.' using errcode = '22023'; end if;
  v_sold_at := coalesce(nullif(p_data->>'sold_at', '')::timestamptz, now());
  if v_sold_at > now() + interval '5 minutes' then raise exception 'A data da venda não pode estar no futuro.' using errcode = '22023'; end if;

  -- cliente (obrigatório na revenda; opcional nos demais canais)
  v_channel := coalesce(nullif(p_data->>'channel', ''), 'balcao');
  v_customer_id := nullif(p_data->>'customer_id', '')::uuid;
  if v_customer_id is not null then
    select * into v_customer from public.customers where id = v_customer_id and store_id = p_store;
    if v_customer.id is null then raise exception 'Cliente inválido para esta loja.' using errcode = '22023'; end if;
    if not v_customer.active then raise exception 'O cliente "%" está inativo.', v_customer.name using errcode = '22023'; end if;
  elsif v_channel = 'revenda' then
    raise exception 'Selecione o cliente para vendas de revenda.' using errcode = '22023';
  end if;

  -- 1) valida itens e coleta todos os produtos que terão estoque baixado
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and store_id = p_store;
    if v_prod.id is null then raise exception 'Item % da venda: produto inválido.', v_i using errcode = '22023'; end if;
    if not v_prod.active then raise exception '"%" está inativo.', v_prod.name using errcode = '22023'; end if;
    if coalesce((v_item->>'quantity')::numeric, 0) <= 0 then
      raise exception 'Quantidade inválida para "%".', v_prod.name using errcode = '22023';
    end if;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      if v_recipe.id is null or not exists (select 1 from public.recipe_items where recipe_id = v_recipe.id) then
        raise exception '"%" baixa estoque por ficha técnica, mas a ficha não está cadastrada.', v_prod.name using errcode = '22023';
      end if;
      v_needed := v_needed || array(select ingredient_id from public.recipe_items where recipe_id = v_recipe.id);
    else
      v_needed := v_needed || v_prod.id;
    end if;
  end loop;

  perform public._lock_balances(p_store, v_needed);

  v_number := public._next_number(p_store, 'sale');
  insert into public.sales(store_id, number, sold_at, subtotal, discount, total, payment_method, channel, external_ref, notes, created_by, customer_id)
  values (p_store, v_number, v_sold_at, 0, 0, 0,
          nullif(p_data->>'payment_method', '')::public.payment_method,
          v_channel, nullif(p_data->>'external_ref', ''),
          nullif(trim(coalesce(p_data->>'notes', '')), ''), auth.uid(), v_customer_id)
  returning id into v_sale_id;

  -- 2) itens + movimentações
  v_i := 0;
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid;
    v_price := coalesce(nullif(v_item->>'unit_price', '')::numeric, v_prod.sale_price);
    if v_price is null or v_price < 0 then
      raise exception 'Informe o preço de venda de "%".', v_prod.name using errcode = '22023';
    end if;
    v_line := round((v_item->>'quantity')::numeric * v_price - coalesce(nullif(v_item->>'discount', '')::numeric, 0), 2);
    if v_line < 0 then raise exception 'O desconto de "%" é maior que o valor do item.', v_prod.name using errcode = '22023'; end if;

    insert into public.sale_items(sale_id, store_id, product_id, quantity, unit_price, discount, total, sort_order)
    values (v_sale_id, p_store, v_prod.id, (v_item->>'quantity')::numeric, v_price,
            coalesce(nullif(v_item->>'discount', '')::numeric, 0), v_line, v_i)
    returning id into v_si_id;

    v_cost_total := 0; v_known := true;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      for v_ri in select * from public.recipe_items where recipe_id = v_recipe.id order by sort_order, id loop
        v_ing_qty := round((v_item->>'quantity')::numeric * v_ri.quantity * (1 + v_ri.loss_pct / 100) / v_recipe.yield_qty, 3);
        continue when v_ing_qty <= 0;
        v_mov := public._apply_movement(p_store, v_ri.ingredient_id, 'out', 'sale', v_ing_qty, v_op,
          p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
        v_cost_total := v_cost_total + v_mov.total_cost;
        v_known := v_known and v_mov.unit_cost > 0;
      end loop;
    else
      v_mov := public._apply_movement(p_store, v_prod.id, 'out', 'sale', (v_item->>'quantity')::numeric, v_op,
        p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
      v_cost_total := v_mov.total_cost;
      v_known := v_mov.unit_cost > 0;
    end if;
    update public.sale_items set cost_total = v_cost_total, cost_known = v_known where id = v_si_id;
    v_subtotal := v_subtotal + v_line;
    v_sale_cost := v_sale_cost + v_cost_total;
    v_sale_known := v_sale_known and v_known;
  end loop;

  if v_discount > v_subtotal then raise exception 'O desconto é maior que o subtotal da venda.' using errcode = '22023'; end if;
  v_total := v_subtotal - v_discount;
  update public.sales set subtotal = v_subtotal, discount = v_discount, total = v_total,
         cost_total = v_sale_cost, cost_complete = v_sale_known where id = v_sale_id;

  return public._idem_end(p_store, p_request_id, 'create_sale',
    jsonb_build_object('sale_id', v_sale_id, 'number', v_number, 'total', v_total));
end $$;

revoke all on function public.create_sale(uuid, jsonb, uuid) from public, anon;
grant execute on function public.create_sale(uuid, jsonb, uuid) to authenticated;


-- ===================== supabase/migrations/20261013000009_customer_payment.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 009: forma de pagamento padrão do cliente
--   payment_method: como o cliente costuma pagar (pré-preenche o pedido).
--   payment_terms:  condições livres (ex.: "boleto 30 dias", "Pix na entrega").
-- =====================================================================
alter table public.customers
  add column payment_method public.payment_method,
  add column payment_terms text check (payment_terms is null or length(payment_terms) <= 200);

grant insert (payment_method, payment_terms) on public.customers to authenticated;
grant update (payment_method, payment_terms) on public.customers to authenticated;


-- ===================== supabase/migrations/20261013000010_customer_due_dates.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 010: dia de pagamento, vencimento e recebimento
--   customers.payment_day : dia do mês em que o cliente costuma pagar (1–31).
--   sales.due_date        : vencimento do pedido (dia específico combinado).
--   sales.paid_at         : quando o pagamento foi recebido (null = em aberto).
--   v_receivables         : pedidos de cliente confirmados, com vencimento e ainda
--                           não recebidos — base dos alertas (vencidos / hoje / próximos).
--   mark_sale_paid        : marca/desmarca o recebimento.
-- Também recria v_customer_summary: a view da migration 008 foi criada antes das
-- colunas de pagamento (009) e não as trazia.
-- =====================================================================
alter table public.customers
  add column payment_day smallint check (payment_day is null or payment_day between 1 and 31);
grant insert (payment_day) on public.customers to authenticated;
grant update (payment_day) on public.customers to authenticated;

alter table public.sales
  add column due_date date,
  add column paid_at timestamptz,
  add column paid_by uuid references public.profiles(id),
  add constraint sales_due_needs_customer check (due_date is null or customer_id is not null),
  add constraint sales_paid_needs_due check (paid_at is null or due_date is not null);
create index sales_receivable_idx on public.sales(store_id, due_date)
  where status = 'confirmed' and paid_at is null and due_date is not null;

create or replace view public.v_receivables with (security_invoker = true) as
select s.id as sale_id, s.store_id, s.number, s.sold_at, s.total, s.due_date,
       s.customer_id, c.code as customer_code, c.name as customer_name, c.trade_name as customer_trade_name
  from public.sales s join public.customers c on c.id = s.customer_id
 where s.status = 'confirmed' and s.paid_at is null and s.due_date is not null;
grant select on public.v_receivables to authenticated;

drop view public.v_customer_summary;
create view public.v_customer_summary with (security_invoker = true) as
select c.*,
  coalesce(s.orders_count, 0) as orders_count,
  coalesce(s.total_spent, 0) as total_spent,
  case when coalesce(s.orders_count, 0) > 0 then round(s.total_spent / s.orders_count, 2) else 0 end as avg_ticket,
  s.last_order_at,
  coalesce(s.open_amount, 0) as open_amount,
  coalesce(s.overdue_amount, 0) as overdue_amount,
  s.next_due_date
from public.customers c
left join (
  select customer_id, count(*) as orders_count, sum(total) as total_spent, max(sold_at) as last_order_at,
         sum(total) filter (where due_date is not null and paid_at is null) as open_amount,
         sum(total) filter (where due_date is not null and paid_at is null
                             and due_date < (now() at time zone 'America/Sao_Paulo')::date) as overdue_amount,
         min(due_date) filter (where due_date is not null and paid_at is null) as next_due_date
    from public.sales where status = 'confirmed' and customer_id is not null group by customer_id
) s on s.customer_id = c.id;
grant select on public.v_customer_summary to authenticated;

create or replace function public.mark_sale_paid(p_store uuid, p_sale uuid, p_paid boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_s public.sales;
begin
  perform public._require_role(p_store);
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'Venda cancelada não pode ser marcada como recebida.' using errcode = 'P0001'; end if;
  if v_s.due_date is null then raise exception 'Esta venda não tem vencimento a receber.' using errcode = 'P0001'; end if;
  update public.sales set paid_at = case when p_paid then now() else null end,
                          paid_by = case when p_paid then auth.uid() else null end where id = v_s.id;
  perform public._audit(p_store, case when p_paid then 'sale_paid' else 'sale_unpaid' end, 'sales', v_s.id,
    jsonb_build_object('number', v_s.number, 'total', v_s.total, 'due_date', v_s.due_date));
  return jsonb_build_object('sale_id', v_s.id, 'paid', p_paid);
end $$;
revoke all on function public.mark_sale_paid(uuid, uuid, boolean) from public, anon;
grant execute on function public.mark_sale_paid(uuid, uuid, boolean) to authenticated;

-- ---------- create_sale com vencimento ----------
create or replace function public.create_sale(
  p_store uuid, p_data jsonb, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_sale_id uuid; v_number bigint; v_item jsonb; v_prod public.products; v_i int := 0;
  v_line numeric; v_subtotal numeric := 0; v_discount numeric; v_total numeric; v_price numeric;
  v_needed uuid[] := '{}'; v_op uuid := gen_random_uuid(); v_si_id uuid; v_mov public.stock_movements;
  v_cost_total numeric; v_known boolean; v_sale_cost numeric := 0; v_sale_known boolean := true;
  v_recipe public.recipes; v_ri record; v_ing_qty numeric; v_sold_at timestamptz;
  v_channel text; v_customer public.customers; v_customer_id uuid; v_due date;
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;

  if jsonb_typeof(p_data->'items') <> 'array' or jsonb_array_length(p_data->'items') = 0 then
    raise exception 'Adicione pelo menos um item à venda.' using errcode = '22023';
  end if;
  v_discount := coalesce(nullif(p_data->>'discount', '')::numeric, 0);
  if v_discount < 0 then raise exception 'O desconto não pode ser negativo.' using errcode = '22023'; end if;
  v_sold_at := coalesce(nullif(p_data->>'sold_at', '')::timestamptz, now());
  if v_sold_at > now() + interval '5 minutes' then raise exception 'A data da venda não pode estar no futuro.' using errcode = '22023'; end if;

  -- cliente (obrigatório na revenda; opcional nos demais canais)
  v_channel := coalesce(nullif(p_data->>'channel', ''), 'balcao');
  v_customer_id := nullif(p_data->>'customer_id', '')::uuid;
  if v_customer_id is not null then
    select * into v_customer from public.customers where id = v_customer_id and store_id = p_store;
    if v_customer.id is null then raise exception 'Cliente inválido para esta loja.' using errcode = '22023'; end if;
    if not v_customer.active then raise exception 'O cliente "%" está inativo.', v_customer.name using errcode = '22023'; end if;
  elsif v_channel = 'revenda' then
    raise exception 'Selecione o cliente para vendas de revenda.' using errcode = '22023';
  end if;

  -- vencimento (dia combinado de pagamento): só para pedidos de cliente
  v_due := nullif(p_data->>'due_date', '')::date;
  if v_due is not null and v_customer_id is null then
    raise exception 'O vencimento só pode ser informado em pedidos de cliente.' using errcode = '22023';
  end if;
  if v_due is not null and v_due < (v_sold_at at time zone 'America/Sao_Paulo')::date then
    raise exception 'O vencimento não pode ser anterior à data da venda.' using errcode = '22023';
  end if;

  -- 1) valida itens e coleta todos os produtos que terão estoque baixado
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid and store_id = p_store;
    if v_prod.id is null then raise exception 'Item % da venda: produto inválido.', v_i using errcode = '22023'; end if;
    if not v_prod.active then raise exception '"%" está inativo.', v_prod.name using errcode = '22023'; end if;
    if coalesce((v_item->>'quantity')::numeric, 0) <= 0 then
      raise exception 'Quantidade inválida para "%".', v_prod.name using errcode = '22023';
    end if;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      if v_recipe.id is null or not exists (select 1 from public.recipe_items where recipe_id = v_recipe.id) then
        raise exception '"%" baixa estoque por ficha técnica, mas a ficha não está cadastrada.', v_prod.name using errcode = '22023';
      end if;
      v_needed := v_needed || array(select ingredient_id from public.recipe_items where recipe_id = v_recipe.id);
    else
      v_needed := v_needed || v_prod.id;
    end if;
  end loop;

  perform public._lock_balances(p_store, v_needed);

  v_number := public._next_number(p_store, 'sale');
  insert into public.sales(store_id, number, sold_at, subtotal, discount, total, payment_method, channel, external_ref, notes, created_by, customer_id, due_date)
  values (p_store, v_number, v_sold_at, 0, 0, 0,
          nullif(p_data->>'payment_method', '')::public.payment_method,
          v_channel, nullif(p_data->>'external_ref', ''),
          nullif(trim(coalesce(p_data->>'notes', '')), ''), auth.uid(), v_customer_id, v_due)
  returning id into v_sale_id;

  -- 2) itens + movimentações
  v_i := 0;
  for v_item in select * from jsonb_array_elements(p_data->'items') loop
    v_i := v_i + 1;
    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid;
    v_price := coalesce(nullif(v_item->>'unit_price', '')::numeric, v_prod.sale_price);
    if v_price is null or v_price < 0 then
      raise exception 'Informe o preço de venda de "%".', v_prod.name using errcode = '22023';
    end if;
    v_line := round((v_item->>'quantity')::numeric * v_price - coalesce(nullif(v_item->>'discount', '')::numeric, 0), 2);
    if v_line < 0 then raise exception 'O desconto de "%" é maior que o valor do item.', v_prod.name using errcode = '22023'; end if;

    insert into public.sale_items(sale_id, store_id, product_id, quantity, unit_price, discount, total, sort_order)
    values (v_sale_id, p_store, v_prod.id, (v_item->>'quantity')::numeric, v_price,
            coalesce(nullif(v_item->>'discount', '')::numeric, 0), v_line, v_i)
    returning id into v_si_id;

    v_cost_total := 0; v_known := true;
    if v_prod.stock_mode = 'recipe' then
      select * into v_recipe from public.recipes where product_id = v_prod.id and active;
      for v_ri in select * from public.recipe_items where recipe_id = v_recipe.id order by sort_order, id loop
        v_ing_qty := round((v_item->>'quantity')::numeric * v_ri.quantity * (1 + v_ri.loss_pct / 100) / v_recipe.yield_qty, 3);
        continue when v_ing_qty <= 0;
        v_mov := public._apply_movement(p_store, v_ri.ingredient_id, 'out', 'sale', v_ing_qty, v_op,
          p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
        v_cost_total := v_cost_total + v_mov.total_cost;
        v_known := v_known and v_mov.unit_cost > 0;
      end loop;
    else
      v_mov := public._apply_movement(p_store, v_prod.id, 'out', 'sale', (v_item->>'quantity')::numeric, v_op,
        p_occurred_at => v_sold_at, p_document_ref => 'Venda #' || v_number, p_sale_id => v_sale_id, p_sale_item_id => v_si_id);
      v_cost_total := v_mov.total_cost;
      v_known := v_mov.unit_cost > 0;
    end if;
    update public.sale_items set cost_total = v_cost_total, cost_known = v_known where id = v_si_id;
    v_subtotal := v_subtotal + v_line;
    v_sale_cost := v_sale_cost + v_cost_total;
    v_sale_known := v_sale_known and v_known;
  end loop;

  if v_discount > v_subtotal then raise exception 'O desconto é maior que o subtotal da venda.' using errcode = '22023'; end if;
  v_total := v_subtotal - v_discount;
  update public.sales set subtotal = v_subtotal, discount = v_discount, total = v_total,
         cost_total = v_sale_cost, cost_complete = v_sale_known where id = v_sale_id;

  return public._idem_end(p_store, p_request_id, 'create_sale',
    jsonb_build_object('sale_id', v_sale_id, 'number', v_number, 'total', v_total));
end $$;

revoke all on function public.create_sale(uuid, jsonb, uuid) from public, anon;
grant execute on function public.create_sale(uuid, jsonb, uuid) to authenticated;

-- ===================== supabase/migrations/20261013000011_financial.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 011: módulo financeiro
--   get_financials(loja, de, até): visão financeira completa do período (somente administradores)
--     kpis        receita, descontos, CMV, lucro bruto, margem, perdas, resultado, compras, a receber…
--     daily       receita / custo / lucro / compras por dia
--     by_product  receita, custo, lucro e margem por produto vendido
--     by_category / by_channel / by_payment   mesmas métricas agrupadas
--     losses      perdas e consumo interno por motivo (a custo)
--     pricing     margem de catálogo: preço de venda × custo atual (ficha técnica ou custo médio)
--   Regras: vendas canceladas não entram; custo desconhecido (cost_known = false) é sinalizado
--   e a margem do item fica nula; movimentações estornadas não contam como perda.
-- =====================================================================
create or replace function public.get_financials(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_from timestamptz; v_to timestamptz; v_today date; v_res jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Período inválido.' using errcode = '22023';
  end if;
  if p_to - p_from > 731 then
    raise exception 'O período máximo é de 2 anos.' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  with sp as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ),
  si as (
    select i.*, s.channel, s.payment_method
      from public.sale_items i join sp s on s.id = i.sale_id
  ),
  loss as (
    select m.reason, sum(case when m.direction = 'out' then m.total_cost else -m.total_cost end) as value, count(*) as n
      from public.stock_movements m
     where m.store_id = p_store and m.occurred_at >= v_from and m.occurred_at < v_to
       and m.reason in ('loss', 'expired', 'damage', 'internal_use', 'inventory_adjustment')
       and m.reversed_by_movement_id is null and m.reverses_movement_id is null
     group by m.reason
  ),
  pur as (
    select * from public.purchases
     where store_id = p_store and status = 'received' and received_date between p_from and p_to
  ),
  days as (select generate_series(p_from, p_to, interval '1 day')::date as day),
  recv as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and due_date is not null and paid_at is null
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'sales_count', (select count(*) from sp),
      'gross_revenue', (select coalesce(sum(subtotal), 0) from sp),
      'discounts', (select coalesce(sum(discount), 0) from sp),
      'revenue', (select coalesce(sum(total), 0) from sp),
      'cogs', (select coalesce(sum(cost_total), 0) from sp),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sp),
      'sales_missing_cost', (select count(*) from sp where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sp),
      'items_sold', (select coalesce(sum(quantity), 0) from si),
      'losses', (select coalesce(sum(value) filter (where reason in ('loss', 'expired', 'damage', 'inventory_adjustment')), 0) from loss),
      'internal_use', (select coalesce(sum(value) filter (where reason = 'internal_use'), 0) from loss),
      'purchases_count', (select count(*) from pur),
      'purchases_total', (select coalesce(sum(total), 0) from pur),
      'purchases_freight', (select coalesce(sum(freight), 0) from pur),
      'purchases_discounts', (select coalesce(sum(discount), 0) from pur),
      'received_in_period', (select coalesce(sum(total), 0) from sp where due_date is null)
                            + (select coalesce(sum(total), 0) from public.sales
                                where store_id = p_store and status = 'confirmed' and due_date is not null
                                  and paid_at >= v_from and paid_at < v_to),
      'receivable_open', (select coalesce(sum(total), 0) from recv),
      'receivable_overdue', (select coalesce(sum(total), 0) from recv where due_date < v_today),
      'receivable_due_7d', (select coalesce(sum(total), 0) from recv where due_date between v_today and v_today + 7),
      'receivable_count', (select count(*) from recv),
      'stock_value', (select coalesce(sum(b.quantity * b.avg_cost), 0) from public.stock_balances b
                        join public.products p on p.id = b.product_id
                       where b.store_id = p_store and p.active and b.quantity > 0)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', d.day, 'sales', coalesce(sl.cnt, 0), 'revenue', coalesce(sl.revenue, 0), 'cogs', coalesce(sl.cogs, 0),
        'purchases', coalesce(pu.total, 0)) order by d.day)
      from days d
      left join (select (sold_at at time zone v_tz)::date as day, count(*) cnt, sum(total) revenue, sum(cost_total) cogs
                   from sp group by 1) sl on sl.day = d.day
      left join (select received_date as day, sum(total) total from pur group by 1) pu on pu.day = d.day), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'category', coalesce(c.name, 'Sem categoria'),
                 'unit', u.code, 'quantity', sum(i.quantity), 'revenue', sum(i.total), 'cogs', sum(i.cost_total),
                 'cost_complete', bool_and(i.cost_known), 'sales', count(distinct i.sale_id)) x
          from si i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
         group by p.id, p.name, p.sku, c.name, u.code) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('name', coalesce(c.name, 'Sem categoria'), 'quantity', sum(i.quantity), 'revenue', sum(i.total),
                 'cogs', sum(i.cost_total), 'cost_complete', bool_and(i.cost_known)) x
          from si i join public.products p on p.id = i.product_id left join public.categories c on c.id = p.category_id
         group by c.name) t), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', channel, 'sales', count(*), 'revenue', sum(total), 'cogs', sum(cost_total),
                 'cost_complete', bool_and(cost_complete)) x from sp group by channel) t), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', coalesce(payment_method::text, 'other'), 'sales', count(*), 'revenue', sum(total),
                 'cogs', sum(cost_total), 'cost_complete', bool_and(cost_complete)) x
          from sp group by payment_method) t), '[]'::jsonb),
    'losses', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'value', value, 'count', n) order by value desc) from loss), '[]'::jsonb),
    'pricing', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'unit', u.code,
                 'category', coalesce(c.name, 'Sem categoria'), 'sale_price', p.sale_price, 'recipe', p.stock_mode = 'recipe',
                 'cost', case when p.stock_mode = 'recipe' then rc.cost
                              else coalesce(nullif(b.avg_cost, 0), nullif(p.cost_price, 0)) end) x
          from public.products p
          join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
          left join public.stock_balances b on b.product_id = p.id
          left join lateral (
            select round(sum(ri.quantity * (1 + ri.loss_pct / 100) / r.yield_qty * coalesce(nullif(ib.avg_cost, 0), nullif(ing.cost_price, 0), 0)), 4) as cost
              from public.recipes r join public.recipe_items ri on ri.recipe_id = r.id
              join public.products ing on ing.id = ri.ingredient_id
              left join public.stock_balances ib on ib.product_id = ing.id
             where r.product_id = p.id) rc on p.stock_mode = 'recipe'
         where p.store_id = p_store and p.active and p.sale_price is not null and p.sale_price > 0
           and p.item_type in ('finished', 'resale')) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke all on function public.get_financials(uuid, date, date) from public, anon;
grant execute on function public.get_financials(uuid, date, date) to authenticated;

-- ===================== supabase/migrations/20261013000012_expenses_fees.sql =====================
-- =====================================================================
-- Açaí Everest — Migration 012: despesas operacionais e taxas por canal
--   expenses            despesas da loja (aluguel, salários, energia, impostos…), avulsas ou mensais
--                       recorrentes (a partir de expense_date, até ends_on). Somente administradores.
--   stores.channel_fees taxa (%) cobrada sobre a receita de cada canal: {"ifood": 12.5, "keeta": 11}
--   get_financials      passa a trazer taxas dos canais e despesas do período (lucro líquido)
--   As taxas usam o percentual ATUAL da loja sobre as vendas do período (não guardam histórico).
-- =====================================================================
create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  description text not null check (length(trim(description)) between 2 and 160),
  category text not null check (category in ('rent','payroll','utilities','internet','taxes','marketing','maintenance','equipment','fees','other')),
  amount numeric(14,2) not null check (amount > 0),
  expense_date date not null,
  recurrence text not null default 'none' check (recurrence in ('none','monthly')),
  ends_on date,
  notes text check (notes is null or length(notes) <= 500),
  created_by uuid references public.profiles(id) default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expense_ends_after_start check (ends_on is null or ends_on >= expense_date),
  constraint expense_ends_only_recurring check (ends_on is null or recurrence = 'monthly')
);
create index expenses_store_date_idx on public.expenses(store_id, expense_date desc);
create trigger expenses_updated before update on public.expenses
  for each row execute function public.tg_set_updated_at();
create trigger audit_expenses after insert or update or delete on public.expenses
  for each row execute function public.tg_audit_row();

alter table public.expenses enable row level security;
create policy expenses_select on public.expenses for select to authenticated using (public.is_store_admin(store_id));
create policy expenses_insert on public.expenses for insert to authenticated with check (public.is_store_admin(store_id));
create policy expenses_update on public.expenses for update to authenticated using (public.is_store_admin(store_id)) with check (public.is_store_admin(store_id));
create policy expenses_delete on public.expenses for delete to authenticated using (public.is_store_admin(store_id));
grant select, insert, delete on public.expenses to authenticated;
grant update (description, category, amount, expense_date, recurrence, ends_on, notes) on public.expenses to authenticated;

alter table public.stores
  add column channel_fees jsonb not null default '{}'::jsonb,
  add constraint channel_fees_is_object check (jsonb_typeof(channel_fees) = 'object');
grant update (channel_fees) on public.stores to authenticated;

create or replace function public.get_financials(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_from timestamptz; v_to timestamptz; v_today date; v_res jsonb; v_fees jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Período inválido.' using errcode = '22023';
  end if;
  if p_to - p_from > 731 then
    raise exception 'O período máximo é de 2 anos.' using errcode = '22023';
  end if;
  select timezone, channel_fees into v_tz, v_fees from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  with sp as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ),
  si as (
    select i.*, s.channel, s.payment_method
      from public.sale_items i join sp s on s.id = i.sale_id
  ),
  loss as (
    select m.reason, sum(case when m.direction = 'out' then m.total_cost else -m.total_cost end) as value, count(*) as n
      from public.stock_movements m
     where m.store_id = p_store and m.occurred_at >= v_from and m.occurred_at < v_to
       and m.reason in ('loss', 'expired', 'damage', 'internal_use', 'inventory_adjustment')
       and m.reversed_by_movement_id is null and m.reverses_movement_id is null
     group by m.reason
  ),
  pur as (
    select * from public.purchases
     where store_id = p_store and status = 'received' and received_date between p_from and p_to
  ),
  days as (select generate_series(p_from, p_to, interval '1 day')::date as day),
  fee as (
    select channel, sum(total) as revenue,
           coalesce(nullif(v_fees->>channel, '')::numeric, 0) as pct,
           round(sum(total) * coalesce(nullif(v_fees->>channel, '')::numeric, 0) / 100, 2) as amount
      from sp group by channel
  ),
  exp as (
    select e.category, e.recurrence, e.amount, (e.expense_date + n * interval '1 month')::date as occ
      from public.expenses e
     cross join lateral generate_series(0, case when e.recurrence = 'monthly' then greatest((p_to - e.expense_date) / 28 + 1, 0) else 0 end) n
     where e.store_id = p_store
       and (e.expense_date + n * interval '1 month')::date between greatest(p_from, e.expense_date) and p_to
       and (e.ends_on is null or (e.expense_date + n * interval '1 month')::date <= e.ends_on)
  ),
  recv as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and due_date is not null and paid_at is null
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'sales_count', (select count(*) from sp),
      'gross_revenue', (select coalesce(sum(subtotal), 0) from sp),
      'discounts', (select coalesce(sum(discount), 0) from sp),
      'revenue', (select coalesce(sum(total), 0) from sp),
      'cogs', (select coalesce(sum(cost_total), 0) from sp),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sp),
      'sales_missing_cost', (select count(*) from sp where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sp),
      'items_sold', (select coalesce(sum(quantity), 0) from si),
      'losses', (select coalesce(sum(value) filter (where reason in ('loss', 'expired', 'damage', 'inventory_adjustment')), 0) from loss),
      'internal_use', (select coalesce(sum(value) filter (where reason = 'internal_use'), 0) from loss),
      'channel_fees', (select coalesce(sum(amount), 0) from fee),
      'expenses_total', (select coalesce(sum(amount), 0) from exp),
      'expenses_recurring', (select coalesce(sum(amount) filter (where recurrence = 'monthly'), 0) from exp),
      'expenses_oneoff', (select coalesce(sum(amount) filter (where recurrence = 'none'), 0) from exp),
      'purchases_count', (select count(*) from pur),
      'purchases_total', (select coalesce(sum(total), 0) from pur),
      'purchases_freight', (select coalesce(sum(freight), 0) from pur),
      'purchases_discounts', (select coalesce(sum(discount), 0) from pur),
      'received_in_period', (select coalesce(sum(total), 0) from sp where due_date is null)
                            + (select coalesce(sum(total), 0) from public.sales
                                where store_id = p_store and status = 'confirmed' and due_date is not null
                                  and paid_at >= v_from and paid_at < v_to),
      'receivable_open', (select coalesce(sum(total), 0) from recv),
      'receivable_overdue', (select coalesce(sum(total), 0) from recv where due_date < v_today),
      'receivable_due_7d', (select coalesce(sum(total), 0) from recv where due_date between v_today and v_today + 7),
      'receivable_count', (select count(*) from recv),
      'stock_value', (select coalesce(sum(b.quantity * b.avg_cost), 0) from public.stock_balances b
                        join public.products p on p.id = b.product_id
                       where b.store_id = p_store and p.active and b.quantity > 0)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', d.day, 'sales', coalesce(sl.cnt, 0), 'revenue', coalesce(sl.revenue, 0), 'cogs', coalesce(sl.cogs, 0),
        'purchases', coalesce(pu.total, 0)) order by d.day)
      from days d
      left join (select (sold_at at time zone v_tz)::date as day, count(*) cnt, sum(total) revenue, sum(cost_total) cogs
                   from sp group by 1) sl on sl.day = d.day
      left join (select received_date as day, sum(total) total from pur group by 1) pu on pu.day = d.day), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'category', coalesce(c.name, 'Sem categoria'),
                 'unit', u.code, 'quantity', sum(i.quantity), 'revenue', sum(i.total), 'cogs', sum(i.cost_total),
                 'cost_complete', bool_and(i.cost_known), 'sales', count(distinct i.sale_id)) x
          from si i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
         group by p.id, p.name, p.sku, c.name, u.code) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('name', coalesce(c.name, 'Sem categoria'), 'quantity', sum(i.quantity), 'revenue', sum(i.total),
                 'cogs', sum(i.cost_total), 'cost_complete', bool_and(i.cost_known)) x
          from si i join public.products p on p.id = i.product_id left join public.categories c on c.id = p.category_id
         group by c.name) t), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', s.channel, 'sales', count(*), 'revenue', sum(s.total), 'cogs', sum(s.cost_total),
                 'cost_complete', bool_and(s.cost_complete), 'fee_pct', max(f.pct), 'fees', max(f.amount))
          x from sp s join fee f on f.channel = s.channel group by s.channel) t), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', coalesce(payment_method::text, 'other'), 'sales', count(*), 'revenue', sum(total),
                 'cogs', sum(cost_total), 'cost_complete', bool_and(cost_complete)) x
          from sp group by payment_method) t), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'value', v, 'count', n) order by v desc)
        from (select category, sum(amount) v, count(*) n from exp group by category) c), '[]'::jsonb),
    'losses', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'value', value, 'count', n) order by value desc) from loss), '[]'::jsonb),
    'pricing', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'unit', u.code,
                 'category', coalesce(c.name, 'Sem categoria'), 'sale_price', p.sale_price, 'recipe', p.stock_mode = 'recipe',
                 'cost', case when p.stock_mode = 'recipe' then rc.cost
                              else coalesce(nullif(b.avg_cost, 0), nullif(p.cost_price, 0)) end) x
          from public.products p
          join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
          left join public.stock_balances b on b.product_id = p.id
          left join lateral (
            select round(sum(ri.quantity * (1 + ri.loss_pct / 100) / r.yield_qty * coalesce(nullif(ib.avg_cost, 0), nullif(ing.cost_price, 0), 0)), 4) as cost
              from public.recipes r join public.recipe_items ri on ri.recipe_id = r.id
              join public.products ing on ing.id = ri.ingredient_id
              left join public.stock_balances ib on ib.product_id = ing.id
             where r.product_id = p.id) rc on p.stock_mode = 'recipe'
         where p.store_id = p_store and p.active and p.sale_price is not null and p.sale_price > 0
           and p.item_type in ('finished', 'resale')) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;


revoke all on function public.get_financials(uuid, date, date) from public, anon;
grant execute on function public.get_financials(uuid, date, date) to authenticated;

-- 20261013000013_supplier_state_registration
alter table public.suppliers add column if not exists state_registration text;

-- ===== Migration 014: forma de pagamento "Transferência" =====
alter type public.payment_method add value if not exists 'transfer';

-- ===== Migration 017: leads B2B da landing page =====
-- =====================================================================
-- Migration 017: captação de leads B2B (landing page pública)
-- Rollback: supabase/rollback/20261013000017_rollback.sql
--
-- ADITIVA: só cria a tabela b2b_leads e a função submit_b2b_lead.
--   * A landing page usa SOMENTE a chave anon e SOMENTE a função submit_b2b_lead
--     (security definer). A tabela não tem nenhuma política: anon/authenticated
--     não leem nem escrevem nela direto. Leitura: service_role / painel do Supabase.
--   * Toda validação é refeita aqui (o navegador não é confiável).
--   * Anti-abuso: honeypot, deduplicação (mesmo WhatsApp/e-mail em 24 h) e teto global por minuto.
-- =====================================================================

create table public.b2b_leads (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  status text not null default 'new' check (status in ('new', 'contacted', 'qualified', 'won', 'lost')),
  contact_name text not null check (length(trim(contact_name)) between 3 and 120),
  whatsapp text not null check (whatsapp ~ '^[0-9]{10,11}$'),            -- só dígitos, com DDD
  email text not null check (length(email) <= 160 and email ~* '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$'),
  business_name text not null check (length(trim(business_name)) between 2 and 120),
  cnpj text check (cnpj is null or cnpj ~ '^[0-9]{14}$'),
  segment text not null check (segment in ('acaiteria', 'sorveteria', 'restaurante', 'lanchonete', 'mercado', 'outro')),
  city text not null check (length(trim(city)) between 2 and 80),
  state char(2) not null check (state in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA',
                                          'PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO')),
  has_business text not null check (has_business in ('operating', 'planning')),
  monthly_volume text not null check (monthly_volume in ('up_to_50', '50_to_100', '100_to_300', '300_to_500', 'over_500', 'unknown')),
  message text check (message is null or length(message) <= 1000),
  consent_at timestamptz not null,
  consent_version text not null,
  source text check (source is null or length(source) <= 200),            -- utm_source/referrer
  campaign text check (campaign is null or length(campaign) <= 200)
);
create index b2b_leads_created_idx on public.b2b_leads(created_at desc);
create index b2b_leads_status_idx on public.b2b_leads(status, created_at desc);
create index b2b_leads_whatsapp_idx on public.b2b_leads(whatsapp, created_at desc);
create index b2b_leads_email_idx on public.b2b_leads(lower(email), created_at desc);

alter table public.b2b_leads enable row level security;
revoke all on public.b2b_leads from anon, authenticated;
-- (sem políticas de propósito: nenhum papel do app acessa a tabela diretamente)

-- Valida os dígitos verificadores do CNPJ.
create or replace function public._cnpj_valid(p text) returns boolean
language plpgsql immutable as $$
declare
  w1 int[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  w2 int[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  s int; d1 int; d2 int; i int;
begin
  if p is null or p !~ '^[0-9]{14}$' or p ~ '^(.)\1{13}$' then return false; end if;
  s := 0; for i in 1..12 loop s := s + substr(p, i, 1)::int * w1[i]; end loop;
  d1 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
  s := 0; for i in 1..13 loop s := s + substr(p, i, 1)::int * w2[i]; end loop;
  d2 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
  return substr(p, 13, 1)::int = d1 and substr(p, 14, 1)::int = d2;
end $$;

-- Recebe o formulário da landing page. Retorna {"ok":true} (inclusive para duplicados e honeypot,
-- para não revelar a regra a robôs). Erros de validação levantam exceção com mensagem em pt-BR (errcode 22023).
create or replace function public.submit_b2b_lead(
  p_name text, p_whatsapp text, p_email text,
  p_business text, p_cnpj text, p_segment text,
  p_city text, p_state text,
  p_has_business text, p_volume text,
  p_message text, p_consent boolean, p_consent_version text,
  p_source text default null, p_campaign text default null,
  p_honeypot text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'), '');
  v_email text := lower(trim(coalesce(p_email, '')));
begin
  -- robô preencheu o campo invisível: finge sucesso e não grava
  if coalesce(p_honeypot, '') <> '' then return jsonb_build_object('ok', true); end if;

  if coalesce(p_consent, false) is not true then
    raise exception 'É necessário aceitar o tratamento dos dados para solicitar contato.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Informe o nome completo.' using errcode = '22023'; end if;
  -- celular BR: DDD + 9 dígitos; fixo: DDD + 8 (começa em 2–5); aceita prefixo 55
  if length(v_wa) in (12, 13) and left(v_wa, 2) = '55' then v_wa := substr(v_wa, 3); end if;
  if v_wa !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then
    raise exception 'Informe um WhatsApp válido com DDD.' using errcode = '22023';
  end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' or length(v_email) > 160 then
    raise exception 'Informe um e-mail válido.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_business, ''))) < 2 then raise exception 'Informe o nome do estabelecimento.' using errcode = '22023'; end if;
  if v_cnpj is not null and not public._cnpj_valid(v_cnpj) then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  if length(trim(coalesce(p_city, ''))) < 2 then raise exception 'Informe a cidade.' using errcode = '22023'; end if;

  -- teto global (proteção contra enxurrada): 40 cadastros/minuto
  if (select count(*) from public.b2b_leads where created_at > now() - interval '1 minute') >= 40 then
    raise exception 'Muitas solicitações no momento. Tente novamente em alguns minutos.' using errcode = '54000';
  end if;
  -- mesmo contato nas últimas 24 h: já recebemos, não duplica
  if exists (select 1 from public.b2b_leads
              where created_at > now() - interval '24 hours' and (whatsapp = v_wa or lower(email) = v_email)) then
    return jsonb_build_object('ok', true);
  end if;

  begin
    insert into public.b2b_leads(contact_name, whatsapp, email, business_name, cnpj, segment, city, state,
                                 has_business, monthly_volume, message, consent_at, consent_version, source, campaign)
    values (trim(p_name), v_wa, v_email, trim(p_business), v_cnpj, p_segment, trim(p_city), upper(p_state),
            p_has_business, p_volume, nullif(trim(coalesce(p_message, '')), ''), now(),
            coalesce(nullif(p_consent_version, ''), 'v1'), left(p_source, 200), left(p_campaign, 200));
  exception when check_violation or not_null_violation then
    raise exception 'Revise os dados informados e tente novamente.' using errcode = '22023';
  end;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.submit_b2b_lead(text,text,text,text,text,text,text,text,text,text,text,boolean,text,text,text,text) from public;
revoke all on function public._cnpj_valid(text) from public;
grant execute on function public.submit_b2b_lead(text,text,text,text,text,text,text,text,text,text,text,boolean,text,text,text,text) to anon, authenticated;

-- ===== Migration 018: gestão de leads no sistema =====
-- =====================================================================
-- Migration 018: gestão dos leads B2B dentro do sistema (menu "Leads")
-- Rollback: supabase/rollback/20261013000018_rollback.sql
--
-- Os leads não pertencem a nenhuma loja (vêm da landing page pública). Decisão: qualquer ADMINISTRADOR
-- de qualquer loja pode ver e atualizar os leads. Operadores não têm acesso.
-- Se o sistema passar a atender várias empresas, os leads precisarão de um dono (organization_id).
-- A tabela continua sem acesso direto: tudo passa pelas funções abaixo (security definer).
-- =====================================================================

alter table public.b2b_leads
  add column internal_note text check (internal_note is null or length(internal_note) <= 2000),
  add column status_changed_at timestamptz,
  add column handled_by uuid references public.profiles(id) on delete set null;

create or replace function public.is_any_store_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members where user_id = auth.uid() and active and role = 'admin')
$$;

create or replace function public._require_lead_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000'; end if;
  if not public.is_any_store_admin() then
    raise exception 'Apenas administradores podem ver os leads.' using errcode = '42501';
  end if;
end $$;

-- Lista os leads, do mais recente para o mais antigo (teto de 2000 linhas).
create or replace function public.list_b2b_leads() returns setof public.b2b_leads
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_lead_admin();
  return query select * from public.b2b_leads order by created_at desc limit 2000;
end $$;

-- Atualiza o andamento comercial do lead. A observação interna é sempre substituída pelo valor enviado.
create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_old text;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select status into v_old from public.b2b_leads where id = p_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  update public.b2b_leads
     set status = p_status,
         internal_note = nullif(trim(coalesce(p_note, '')), ''),
         status_changed_at = case when status is distinct from p_status then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_id;
end $$;

revoke all on function public.is_any_store_admin(), public._require_lead_admin(),
  public.list_b2b_leads(), public.update_b2b_lead(uuid, text, text) from public;
grant execute on function public.is_any_store_admin(), public.list_b2b_leads(),
  public.update_b2b_lead(uuid, text, text) to authenticated;

-- =====================================================================
-- Migration 019: converter lead B2B em cliente
-- Rollback: supabase/rollback/20261013000019_rollback.sql
--
-- Clientes são por loja e leads não têm loja: quem converte escolhe a loja, e precisa ser
-- ADMINISTRADOR dela. Tudo numa transação: cria (ou reaproveita, pelo CPF/CNPJ) o cliente,
-- vincula ao lead e marca o lead como "Virou cliente".
-- =====================================================================

alter table public.b2b_leads
  add column customer_id uuid references public.customers(id) on delete set null;

-- p_customer: {person_type, name, trade_name, document, contact_name, phone_mobile, email, address}
-- p_note: observação interna do lead; null mantém a atual.
create or replace function public.convert_b2b_lead(p_lead_id uuid, p_store_id uuid, p_customer jsonb, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_lead public.b2b_leads;
  v_cust public.customers;
  v_doc text := nullif(regexp_replace(coalesce(p_customer->>'document', ''), '\D', '', 'g'), '');
  v_created boolean := false;
begin
  perform public._require_lead_admin();
  perform public._require_role(p_store_id, true);
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;

  select * into v_lead from public.b2b_leads where id = p_lead_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  if v_lead.customer_id is not null then
    raise exception 'Este lead já foi convertido em cliente.' using errcode = 'P0001';
  end if;

  if v_doc is not null then
    select * into v_cust from public.customers where store_id = p_store_id and document = v_doc;
  end if;

  if v_cust.id is null then
    begin
      insert into public.customers(store_id, person_type, name, trade_name, document, contact_name, phone_mobile, email, address)
      values (p_store_id,
              coalesce(p_customer->>'person_type', 'pj'),
              trim(coalesce(p_customer->>'name', '')),
              nullif(trim(p_customer->>'trade_name'), ''),
              v_doc,
              nullif(trim(p_customer->>'contact_name'), ''),
              nullif(trim(p_customer->>'phone_mobile'), ''),
              nullif(trim(p_customer->>'email'), ''),
              nullif(trim(p_customer->>'address'), ''))
      returning * into v_cust;
      v_created := true;
    exception when check_violation then
      raise exception 'Revise o nome, o CPF/CNPJ e o e-mail do cliente.' using errcode = '22023';
    end;
  end if;

  update public.b2b_leads
     set customer_id = v_cust.id,
         status = 'won',
         internal_note = case when p_note is null then internal_note else nullif(trim(p_note), '') end,
         status_changed_at = case when status is distinct from 'won' then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_lead_id;

  return jsonb_build_object('id', v_cust.id, 'code', v_cust.code, 'name', v_cust.name, 'created', v_created);
end $$;

revoke all on function public.convert_b2b_lead(uuid, uuid, jsonb, text) from public;
grant execute on function public.convert_b2b_lead(uuid, uuid, jsonb, text) to authenticated;

-- ===== Migration 020: role_representative =====
-- =====================================================================
-- Migration 020: perfil "representative" (representante comercial)
-- Rollback: supabase/rollback/20261013000020_rollback.sql
--
-- Arquivo separado porque um valor novo de enum não pode ser usado na mesma transação em que é
-- criado. A 021 (isolamento) precisa ser aplicada logo em seguida, antes de existir representante.
-- =====================================================================
alter type public.member_role add value if not exists 'representative';

-- ===== Migration 021: representative_isolation =====
-- =====================================================================
-- Migration 021: o representante não enxerga nem opera nada da loja
-- Rollback: supabase/rollback/20261013000021_rollback.sql
--
-- Até aqui "membro ativo" significava equipe interna. Todas as políticas RLS usam is_store_member()
-- e todas as funções de operação usam _require_role(); fechando as duas, o representante fica sem
-- acesso às tabelas, views e funções existentes. O que ele puder ver virá de funções próprias.
--
-- As comparações usam role::text para o setup_completo.sql rodar numa única transação.
-- =====================================================================

-- Equipe interna: administrador ou operador.
create or replace function public.is_store_member(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and active
                    and role::text in ('admin', 'operator'))
$$;

create or replace function public._require_role(p_store uuid, p_admin_only boolean default false)
returns public.member_role language plpgsql stable security definer set search_path = public as $$
declare v_role public.member_role;
begin
  if auth.uid() is null then
    raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000';
  end if;
  v_role := public.current_role_in_store(p_store);
  if v_role is null or v_role::text not in ('admin', 'operator') then
    raise exception 'Você não tem acesso a esta loja.' using errcode = '42501';
  end if;
  if p_admin_only and v_role <> 'admin' then
    raise exception 'Apenas administradores podem realizar esta operação.' using errcode = '42501';
  end if;
  return v_role;
end $$;

-- O convite não pode trocar, sem querer, o perfil de quem já tem acesso para/de representante.
create or replace function public.invite_member(p_store uuid, p_email text, p_role public.member_role)
returns text language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_email text := lower(trim(p_email)); v_current text;
begin
  perform public._require_role(p_store, true);
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido.' using errcode = '22023'; end if;
  select id into v_user from public.profiles where lower(email) = v_email;
  if v_user is not null then
    select role::text into v_current from public.store_members
     where store_id = p_store and user_id = v_user and active;
    if v_current is distinct from p_role::text and 'representative' in (v_current, p_role::text) and v_current is not null then
      raise exception 'Esta pessoa já tem acesso com outro perfil. Para trocar, use a lista de usuários.' using errcode = 'P0001';
    end if;
    insert into public.store_members(store_id, user_id, role) values (p_store, v_user, p_role)
    on conflict (store_id, user_id) do update set role = excluded.role, active = true;
    return 'added';
  end if;
  insert into public.store_invites(store_id, email, role, invited_by) values (p_store, v_email, p_role, auth.uid())
  on conflict (store_id, lower(email)) where accepted_at is null do update set role = excluded.role;
  perform public._audit(p_store, 'member_invited', 'store_invites', null, jsonb_build_object('email', v_email, 'role', p_role));
  return 'invited';
end $$;

-- ===== Migration 022: representatives =====
-- =====================================================================
-- Migration 022: cadastro de representantes
-- Rollback: supabase/rollback/20261013000022_rollback.sql
--
-- O acesso continua em store_members (perfil e ativo/inativo). Aqui ficam os dados comerciais e a
-- chave usada por leads, clientes e pedidos. A linha é criada automaticamente quando alguém passa a
-- ter o perfil representative (convite, cadastro ou troca de perfil). user_id é nulo enquanto o
-- representante ainda não tem conta.
-- =====================================================================
create table public.representatives (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete set null,
  name text not null check (length(trim(name)) between 1 and 160),
  email text not null,
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, store_id),          -- alvo das FKs compostas (garante a mesma loja)
  unique (store_id, user_id)
);
create unique index representatives_store_email_uq on public.representatives(store_id, lower(email));
create trigger representatives_updated before update on public.representatives
  for each row execute function public.tg_set_updated_at();
create trigger audit_representatives after insert or update or delete on public.representatives
  for each row execute function public.tg_audit_row();

alter table public.representatives enable row level security;
create policy representatives_select on public.representatives for select to authenticated
  using (user_id = auth.uid() or public.is_store_admin(store_id));
revoke all on public.representatives from anon, authenticated;
grant select on public.representatives to authenticated;   -- escrita só por funções

create or replace function public.tg_store_members_representative() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_email text; v_name text;
begin
  if new.role::text <> 'representative' then return new; end if;
  select coalesce(email, ''), coalesce(nullif(trim(full_name), ''), split_part(coalesce(email, ''), '@', 1))
    into v_email, v_name from public.profiles where id = new.user_id;
  update public.representatives set user_id = new.user_id
   where store_id = new.store_id and user_id is null and lower(email) = lower(v_email);
  insert into public.representatives(store_id, user_id, name, email)
  values (new.store_id, new.user_id, left(coalesce(nullif(v_name, ''), 'Representante'), 160), v_email)
  on conflict do nothing;
  return new;
end $$;
revoke all on function public.tg_store_members_representative() from public, anon, authenticated;
create trigger store_members_representative after insert or update of role on public.store_members
  for each row execute function public.tg_store_members_representative();

-- O representante não lê a tabela stores (tem taxas e regras financeiras): só o necessário para a tela.
create or replace function public.my_rep_memberships()
returns table (store_id uuid, name text, logo_path text, timezone text, representative_id uuid)
language sql stable security definer set search_path = public as $$
  select s.id, s.name, s.logo_path, s.timezone, r.id
    from public.store_members m
    join public.stores s on s.id = m.store_id
    join public.representatives r on r.store_id = m.store_id and r.user_id = m.user_id
   where m.user_id = auth.uid() and m.active and m.role::text = 'representative'
$$;
revoke all on function public.my_rep_memberships() from public, anon;
grant execute on function public.my_rep_memberships() to authenticated;

-- ===== Migration 023: leads_owner =====
-- =====================================================================
-- Migration 023: leads passam a ter loja e (opcionalmente) representante
-- Rollback: supabase/rollback/20261013000023_rollback.sql
--
-- Substitui a decisão da 018 ("admin de qualquer loja vê todos"). Os leads da landing page vão para
-- a loja marcada em stores.receives_site_leads (a primeira criada). submit_b2b_lead não muda.
-- =====================================================================
alter table public.stores add column receives_site_leads boolean not null default false;
create unique index stores_one_receives_site_leads on public.stores ((true)) where receives_site_leads;
update public.stores set receives_site_leads = true
 where id = (select id from public.stores order by created_at, id limit 1);

create or replace function public.tg_stores_first_receives_leads() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.stores where receives_site_leads) then new.receives_site_leads := true; end if;
  return new;
end $$;
create trigger stores_first_receives_leads before insert on public.stores
  for each row execute function public.tg_stores_first_receives_leads();

alter table public.b2b_leads
  add column store_id uuid references public.stores(id) on delete set null,
  add column representative_id uuid,
  add column assigned_at timestamptz,
  add column assigned_by uuid references public.profiles(id) on delete set null,
  add column origin text not null default 'landing' check (origin in ('landing', 'admin', 'representative')),
  add constraint b2b_leads_representative_fk foreign key (representative_id, store_id)
    references public.representatives(id, store_id) on delete set null (representative_id);
create index b2b_leads_store_idx on public.b2b_leads(store_id, created_at desc);
create index b2b_leads_representative_idx on public.b2b_leads(representative_id) where representative_id is not null;

update public.b2b_leads set store_id = (select id from public.stores where receives_site_leads);

create or replace function public.tg_b2b_leads_owner() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and new.store_id is null then
    select id into new.store_id from public.stores where receives_site_leads;
  end if;
  -- sem loja não há representante (a FK composta não confere linhas com store_id nulo)
  if new.store_id is null then new.representative_id := null; end if;
  return new;
end $$;
create trigger b2b_leads_owner before insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_owner();
revoke all on function public.tg_stores_first_receives_leads(), public.tg_b2b_leads_owner() from public, anon, authenticated;

-- Lead visível ao administrador da loja dele (ou a qualquer admin se ainda não houver loja).
create or replace function public._can_admin_lead(p_store uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_store is null then public.is_any_store_admin() else public.is_store_admin(p_store) end
$$;
revoke all on function public._can_admin_lead(uuid) from public, anon, authenticated;

create or replace function public.list_b2b_leads() returns setof public.b2b_leads
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_lead_admin();
  return query select * from public.b2b_leads l where public._can_admin_lead(l.store_id)
                order by l.created_at desc limit 2000;
end $$;

create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select store_id into v_store from public.b2b_leads where id = p_id for update;
  if not found or not public._can_admin_lead(v_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  update public.b2b_leads
     set status = p_status,
         internal_note = nullif(trim(coalesce(p_note, '')), ''),
         status_changed_at = case when status is distinct from p_status then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_id;
end $$;

create or replace function public.convert_b2b_lead(p_lead_id uuid, p_store_id uuid, p_customer jsonb, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_lead public.b2b_leads;
  v_cust public.customers;
  v_doc text := nullif(regexp_replace(coalesce(p_customer->>'document', ''), '\D', '', 'g'), '');
  v_created boolean := false;
begin
  perform public._require_lead_admin();
  perform public._require_role(p_store_id, true);
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;

  select * into v_lead from public.b2b_leads where id = p_lead_id for update;
  if not found or not public._can_admin_lead(v_lead.store_id) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  if v_lead.store_id is not null and v_lead.store_id <> p_store_id then
    raise exception 'Este lead pertence a outra loja.' using errcode = '42501';
  end if;
  if v_lead.customer_id is not null then
    raise exception 'Este lead já foi convertido em cliente.' using errcode = 'P0001';
  end if;

  if v_doc is not null then
    select * into v_cust from public.customers where store_id = p_store_id and document = v_doc;
  end if;

  if v_cust.id is null then
    begin
      insert into public.customers(store_id, person_type, name, trade_name, document, contact_name, phone_mobile, email, address)
      values (p_store_id,
              coalesce(p_customer->>'person_type', 'pj'),
              trim(coalesce(p_customer->>'name', '')),
              nullif(trim(p_customer->>'trade_name'), ''),
              v_doc,
              nullif(trim(p_customer->>'contact_name'), ''),
              nullif(trim(p_customer->>'phone_mobile'), ''),
              nullif(trim(p_customer->>'email'), ''),
              nullif(trim(p_customer->>'address'), ''))
      returning * into v_cust;
      v_created := true;
    exception when check_violation then
      raise exception 'Revise o nome, o CPF/CNPJ e o e-mail do cliente.' using errcode = '22023';
    end;
  end if;

  update public.b2b_leads
     set customer_id = v_cust.id,
         store_id = p_store_id,
         status = 'won',
         internal_note = case when p_note is null then internal_note else nullif(trim(p_note), '') end,
         status_changed_at = case when status is distinct from 'won' then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_lead_id;

  return jsonb_build_object('id', v_cust.id, 'code', v_cust.code, 'name', v_cust.name, 'created', v_created);
end $$;

-- ===== Migration 024: leads_workflow =====
-- =====================================================================
-- Migration 024: trabalho comercial dos leads e cadastro de representantes
-- Rollback: supabase/rollback/20261013000024_rollback.sql
--   * status 'waiting' (Aguardando retorno);
--   * lead cadastrado à mão (admin ou representante), sem os campos exigidos só da landing page;
--   * atribuição, histórico (commercial_activities) e funções admin_* / rep_*.
-- A observação interna (internal_note) continua só do admin; o representante vê o histórico.
-- =====================================================================

alter table public.b2b_leads drop constraint b2b_leads_status_check;
alter table public.b2b_leads
  add constraint b2b_leads_status_check check (status in ('new', 'contacted', 'qualified', 'waiting', 'won', 'lost')),
  alter column email drop not null, alter column segment drop not null, alter column city drop not null,
  alter column state drop not null, alter column has_business drop not null, alter column monthly_volume drop not null,
  alter column consent_at drop not null, alter column consent_version drop not null,
  add constraint b2b_leads_landing_complete check (origin <> 'landing' or (
    email is not null and segment is not null and city is not null and state is not null and has_business is not null
    and monthly_volume is not null and consent_at is not null and consent_version is not null)),
  add column created_by uuid references public.profiles(id) on delete set null;

-- ---------- histórico ----------
create table public.commercial_activities (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  user_id uuid references public.profiles(id) on delete set null,
  kind text not null check (kind in ('created', 'status', 'assignment', 'conversion', 'note', 'transfer')),
  details jsonb not null default '{}'::jsonb,
  note text check (note is null or length(note) <= 2000),
  created_at timestamptz not null default now()
);
create index commercial_activities_lead_idx on public.commercial_activities(lead_id, id desc);
create index commercial_activities_customer_idx on public.commercial_activities(customer_id, id desc);
alter table public.commercial_activities enable row level security;
revoke all on public.commercial_activities from anon, authenticated;   -- só via funções

create or replace function public.tg_b2b_leads_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.store_id is null then return new; end if;
  if tg_op = 'INSERT' then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'created', jsonb_build_object('origin', new.origin,
      'representative', (select name from public.representatives where id = new.representative_id)));
    return new;
  end if;
  if new.status is distinct from old.status then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'status', jsonb_build_object('from', old.status, 'to', new.status));
  end if;
  if new.representative_id is distinct from old.representative_id then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'assignment', jsonb_build_object(
      'from', (select name from public.representatives where id = old.representative_id),
      'to', (select name from public.representatives where id = new.representative_id)));
  end if;
  if new.customer_id is distinct from old.customer_id and new.customer_id is not null then
    insert into public.commercial_activities(store_id, lead_id, customer_id, user_id, kind)
    values (new.store_id, new.id, new.customer_id, auth.uid(), 'conversion');
  end if;
  return new;
end $$;
revoke all on function public.tg_b2b_leads_history() from public, anon, authenticated;
create trigger b2b_leads_history after insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_history();

-- ---------- auxiliares (não expostas) ----------
-- Representante ativo do usuário nesta loja; erro para qualquer outra pessoa.
create or replace function public._rep_id(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v_id uuid;
begin
  select r.id into v_id from public.representatives r
    join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id
   where r.store_id = p_store and r.user_id = auth.uid() and m.active and m.role::text = 'representative';
  if v_id is null then raise exception 'Você não tem acesso a esta área.' using errcode = '42501'; end if;
  return v_id;
end $$;

-- Pode receber leads e clientes: da loja e ativo (ou convidado, aguardando cadastro).
create or replace function public._rep_assignable(p_store uuid, p_rep uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.representatives r where r.id = p_rep and r.store_id = p_store and (
    exists (select 1 from public.store_members m where m.store_id = r.store_id and m.user_id = r.user_id
             and m.active and m.role::text = 'representative')
    or (r.user_id is null and exists (select 1 from public.store_invites i where i.store_id = r.store_id
             and lower(i.email) = lower(r.email) and i.accepted_at is null and i.role::text = 'representative'))))
$$;

-- Cria (p_id nulo) ou edita os dados cadastrais de um lead.
create or replace function public._save_lead(p_store uuid, p_id uuid, p_data jsonb, p_rep uuid, p_origin text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_wa text := regexp_replace(coalesce(p_data->>'whatsapp', ''), '\D', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_data->>'cnpj', ''), '\D', '', 'g'), '');
  v_email text := nullif(lower(trim(coalesce(p_data->>'email', ''))), '');
  v_name text := trim(coalesce(p_data->>'contact_name', ''));
  v_business text := trim(coalesce(p_data->>'business_name', ''));
  v_segment text := nullif(p_data->>'segment', '');
  v_city text := nullif(trim(coalesce(p_data->>'city', '')), '');
  v_state text := nullif(upper(trim(coalesce(p_data->>'state', ''))), '');
  v_message text := nullif(trim(coalesce(p_data->>'message', '')), '');
  v_id uuid := p_id;
begin
  if length(v_name) < 3 then raise exception 'Informe o nome do contato.' using errcode = '22023'; end if;
  if length(v_business) < 2 then raise exception 'Informe o nome do estabelecimento.' using errcode = '22023'; end if;
  if length(v_wa) in (12, 13) and left(v_wa, 2) = '55' then v_wa := substr(v_wa, 3); end if;
  if v_wa !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then raise exception 'Informe um WhatsApp válido com DDD.' using errcode = '22023'; end if;
  if v_cnpj is not null and not public._cnpj_valid(v_cnpj) then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  begin
    if v_id is null then
      perform pg_advisory_xact_lock(hashtextextended('lead:' || p_store::text, 0));
      if exists (select 1 from public.b2b_leads where store_id = p_store and status not in ('won', 'lost')
                   and (whatsapp = v_wa or (v_cnpj is not null and cnpj = v_cnpj))) then
        raise exception 'Já existe um lead em atendimento com este WhatsApp ou CNPJ.' using errcode = 'P0001';
      end if;
      insert into public.b2b_leads(store_id, origin, contact_name, business_name, whatsapp, email, cnpj, segment, city, state,
                                   message, representative_id, assigned_at, assigned_by, created_by)
      values (p_store, p_origin, v_name, v_business, v_wa, v_email, v_cnpj, v_segment, v_city, v_state, v_message, p_rep,
              case when p_rep is not null then now() end, case when p_rep is not null then auth.uid() end, auth.uid())
      returning id into v_id;
    else
      update public.b2b_leads set contact_name = v_name, business_name = v_business, whatsapp = v_wa, email = v_email,
             cnpj = v_cnpj, segment = v_segment, city = v_city, state = v_state, message = v_message, handled_by = auth.uid()
       where id = v_id;
    end if;
  exception when check_violation then
    raise exception 'Revise os dados do lead. Leads vindos do site precisam de e-mail, segmento, cidade e UF.' using errcode = '22023';
  end;
  return v_id;
end $$;

create or replace function public._lead_history(p_lead uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'details', a.details, 'note', a.note,
           'created_at', a.created_at, 'user_name', p.full_name) order by a.id desc), '[]'::jsonb)
    from public.commercial_activities a left join public.profiles p on p.id = a.user_id
   where a.lead_id = p_lead
$$;

create or replace function public._add_lead_note(p_store uuid, p_lead uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if length(trim(coalesce(p_note, ''))) not between 1 and 2000 then
    raise exception 'Escreva uma observação com até 2000 caracteres.' using errcode = '22023';
  end if;
  insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
  values (p_store, p_lead, auth.uid(), 'note', trim(p_note));
end $$;

create or replace function public._require_store_lead(p_store uuid, p_lead uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from public.b2b_leads where id = p_lead and store_id = p_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
end $$;

create or replace function public._require_rep_lead(p_store uuid, p_lead uuid, p_rep uuid) returns public.b2b_leads
language plpgsql security definer set search_path = public as $$
declare v public.b2b_leads;
begin
  select * into v from public.b2b_leads where id = p_lead and store_id = p_store and representative_id = p_rep for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  return v;
end $$;

revoke all on function public._rep_id(uuid), public._rep_assignable(uuid, uuid), public._save_lead(uuid, uuid, jsonb, uuid, text),
  public._lead_history(uuid), public._add_lead_note(uuid, uuid, text), public._require_store_lead(uuid, uuid),
  public._require_rep_lead(uuid, uuid, uuid) from public, anon, authenticated;

-- ---------- administrador: leads ----------
create or replace function public.admin_create_lead(p_store uuid, p_data jsonb, p_representative uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
    raise exception 'Representante inválido ou inativo.' using errcode = '22023';
  end if;
  return public._save_lead(p_store, null, p_data, p_representative, 'admin');
end $$;

-- p_representative nulo remove a atribuição.
create or replace function public.admin_assign_leads(p_store uuid, p_leads uuid[], p_representative uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
    raise exception 'Representante inválido ou inativo.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_leads) x where not exists (select 1 from public.b2b_leads where id = x and store_id = p_store)) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  update public.b2b_leads
     set representative_id = p_representative,
         assigned_at = case when p_representative is not null then now() end,
         assigned_by = case when p_representative is not null then auth.uid() end
   where id = any(p_leads) and representative_id is distinct from p_representative;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_lead_history(p_store uuid, p_lead uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  perform public._require_store_lead(p_store, p_lead);
  return public._lead_history(p_lead);
end $$;

create or replace function public.admin_add_lead_note(p_store uuid, p_lead uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  perform public._require_store_lead(p_store, p_lead);
  perform public._add_lead_note(p_store, p_lead, p_note);
end $$;

-- ---------- administrador: representantes ----------
create or replace function public.admin_save_representative(p_store uuid, p_id uuid, p_name text, p_email text, p_phone text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_name text := trim(coalesce(p_name, ''));
  v_phone text := nullif(trim(coalesce(p_phone, '')), '');
  v public.representatives;
  v_id uuid := p_id;
begin
  perform public._require_role(p_store, true);
  if length(v_name) not between 2 and 160 then raise exception 'Informe o nome do representante.' using errcode = '22023'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido.' using errcode = '22023'; end if;
  if exists (select 1 from public.representatives where store_id = p_store and lower(email) = v_email and id is distinct from p_id) then
    raise exception 'Já existe um representante com este e-mail.' using errcode = 'P0001';
  end if;
  if v_id is null then
    insert into public.representatives(store_id, name, email, phone) values (p_store, v_name, v_email, v_phone) returning id into v_id;
    perform public.invite_member(p_store, v_email, 'representative');
    return v_id;
  end if;
  select * into v from public.representatives where id = v_id and store_id = p_store for update;
  if not found then raise exception 'Representante não encontrado.' using errcode = 'P0002'; end if;
  if lower(v.email) <> v_email and v.user_id is not null then
    raise exception 'O e-mail não pode mudar depois que a pessoa criou a conta.' using errcode = 'P0001';
  end if;
  update public.representatives set name = v_name, phone = v_phone, email = v_email where id = v_id;
  if lower(v.email) <> v_email then
    delete from public.store_invites where store_id = p_store and lower(email) = lower(v.email) and accepted_at is null;
    perform public.invite_member(p_store, v_email, 'representative');
  end if;
  return v_id;
end $$;

create or replace function public.admin_set_representative_active(p_store uuid, p_id uuid, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v public.representatives;
begin
  perform public._require_role(p_store, true);
  select * into v from public.representatives where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Representante não encontrado.' using errcode = 'P0002'; end if;
  if v.user_id is not null then
    update public.store_members set active = p_active
     where store_id = p_store and user_id = v.user_id and role::text = 'representative';
    if not found then raise exception 'Esta pessoa hoje tem outro perfil. Ajuste na lista de usuários.' using errcode = 'P0001'; end if;
  elsif p_active then
    perform public.invite_member(p_store, v.email, 'representative');
  else
    delete from public.store_invites where store_id = p_store and lower(email) = lower(v.email)
      and accepted_at is null and role::text = 'representative';
  end if;
end $$;

create or replace function public.admin_list_representatives(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return (select coalesce(jsonb_agg(x order by x->>'name'), '[]'::jsonb) from (
    select jsonb_build_object('id', r.id, 'user_id', r.user_id, 'name', r.name, 'email', r.email, 'phone', r.phone,
      'created_at', r.created_at,
      'status', case when public._rep_assignable(r.store_id, r.id) then case when r.user_id is null then 'pending' else 'active' end else 'inactive' end,
      'leads_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id),
      'open_leads_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id and l.status not in ('won', 'lost')),
      'converted_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id and l.customer_id is not null)) x
      from public.representatives r where r.store_id = p_store) t);
end $$;

-- ---------- representante ----------
create or replace function public.rep_list_leads(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return (select coalesce(jsonb_agg(to_jsonb(l) - 'internal_note' - 'handled_by' - 'assigned_by' - 'created_by'
                   - 'consent_at' - 'consent_version' order by l.created_at desc), '[]'::jsonb)
            from public.b2b_leads l where l.store_id = p_store and l.representative_id = v_rep);
end $$;

create or replace function public.rep_create_lead(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return public._save_lead(p_store, null, p_data, v_rep, 'representative');
end $$;

create or replace function public.rep_update_lead(p_store uuid, p_lead uuid, p_data jsonb, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); v public.b2b_leads;
begin
  v := public._require_rep_lead(p_store, p_lead, v_rep);
  if p_status is distinct from v.status then
    if v.customer_id is not null then raise exception 'Este lead já virou cliente.' using errcode = 'P0001'; end if;
    if p_status is null or p_status not in ('new', 'contacted', 'qualified', 'waiting', 'lost') then
      raise exception 'Para marcar como convertido, cadastre o lead como cliente.' using errcode = '22023';
    end if;
  end if;
  perform public._save_lead(p_store, p_lead, p_data, v_rep, v.origin);
  update public.b2b_leads set status = p_status, status_changed_at = now() where id = p_lead and status is distinct from p_status;
end $$;

create or replace function public.rep_lead_history(p_store uuid, p_lead uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  perform public._require_rep_lead(p_store, p_lead, v_rep);
  return public._lead_history(p_lead);
end $$;

create or replace function public.rep_add_lead_note(p_store uuid, p_lead uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  perform public._require_rep_lead(p_store, p_lead, v_rep);
  perform public._add_lead_note(p_store, p_lead, p_note);
end $$;

revoke all on function public.admin_create_lead(uuid, jsonb, uuid), public.admin_assign_leads(uuid, uuid[], uuid),
  public.admin_lead_history(uuid, uuid), public.admin_add_lead_note(uuid, uuid, text),
  public.admin_save_representative(uuid, uuid, text, text, text), public.admin_set_representative_active(uuid, uuid, boolean),
  public.admin_list_representatives(uuid), public.rep_list_leads(uuid), public.rep_create_lead(uuid, jsonb),
  public.rep_update_lead(uuid, uuid, jsonb, text), public.rep_lead_history(uuid, uuid), public.rep_add_lead_note(uuid, uuid, text) from public, anon;
grant execute on function public.admin_create_lead(uuid, jsonb, uuid), public.admin_assign_leads(uuid, uuid[], uuid),
  public.admin_lead_history(uuid, uuid), public.admin_add_lead_note(uuid, uuid, text),
  public.admin_save_representative(uuid, uuid, text, text, text), public.admin_set_representative_active(uuid, uuid, boolean),
  public.admin_list_representatives(uuid), public.rep_list_leads(uuid), public.rep_create_lead(uuid, jsonb),
  public.rep_update_lead(uuid, uuid, jsonb, text), public.rep_lead_history(uuid, uuid), public.rep_add_lead_note(uuid, uuid, text) to authenticated;

-- ---------- funções anteriores ajustadas ----------
create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'waiting', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select store_id into v_store from public.b2b_leads where id = p_id for update;
  if not found or not public._can_admin_lead(v_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  update public.b2b_leads
     set status = p_status,
         internal_note = nullif(trim(coalesce(p_note, '')), ''),
         status_changed_at = case when status is distinct from p_status then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_id;
end $$;

-- A deduplicação e o teto por minuto valem só para envios do site (lead lançado à mão não os afeta).
create or replace function public.submit_b2b_lead(
  p_name text, p_whatsapp text, p_email text,
  p_business text, p_cnpj text, p_segment text,
  p_city text, p_state text,
  p_has_business text, p_volume text,
  p_message text, p_consent boolean, p_consent_version text,
  p_source text default null, p_campaign text default null,
  p_honeypot text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'), '');
  v_email text := lower(trim(coalesce(p_email, '')));
begin
  -- robô preencheu o campo invisível: finge sucesso e não grava
  if coalesce(p_honeypot, '') <> '' then return jsonb_build_object('ok', true); end if;

  if coalesce(p_consent, false) is not true then
    raise exception 'É necessário aceitar o tratamento dos dados para solicitar contato.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Informe o nome completo.' using errcode = '22023'; end if;
  -- celular BR: DDD + 9 dígitos; fixo: DDD + 8 (começa em 2–5); aceita prefixo 55
  if length(v_wa) in (12, 13) and left(v_wa, 2) = '55' then v_wa := substr(v_wa, 3); end if;
  if v_wa !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then
    raise exception 'Informe um WhatsApp válido com DDD.' using errcode = '22023';
  end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' or length(v_email) > 160 then
    raise exception 'Informe um e-mail válido.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_business, ''))) < 2 then raise exception 'Informe o nome do estabelecimento.' using errcode = '22023'; end if;
  if v_cnpj is not null and not public._cnpj_valid(v_cnpj) then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  if length(trim(coalesce(p_city, ''))) < 2 then raise exception 'Informe a cidade.' using errcode = '22023'; end if;

  -- teto global (proteção contra enxurrada): 40 cadastros/minuto
  if (select count(*) from public.b2b_leads where origin = 'landing' and created_at > now() - interval '1 minute') >= 40 then
    raise exception 'Muitas solicitações no momento. Tente novamente em alguns minutos.' using errcode = '54000';
  end if;
  -- mesmo contato nas últimas 24 h: já recebemos, não duplica
  if exists (select 1 from public.b2b_leads
              where origin = 'landing' and created_at > now() - interval '24 hours' and (whatsapp = v_wa or lower(email) = v_email)) then
    return jsonb_build_object('ok', true);
  end if;

  begin
    insert into public.b2b_leads(contact_name, whatsapp, email, business_name, cnpj, segment, city, state,
                                 has_business, monthly_volume, message, consent_at, consent_version, source, campaign)
    values (trim(p_name), v_wa, v_email, trim(p_business), v_cnpj, p_segment, trim(p_city), upper(p_state),
            p_has_business, p_volume, nullif(trim(coalesce(p_message, '')), ''), now(),
            coalesce(nullif(p_consent_version, ''), 'v1'), left(p_source, 200), left(p_campaign, 200));
  exception when check_violation or not_null_violation then
    raise exception 'Revise os dados informados e tente novamente.' using errcode = '22023';
  end;
  return jsonb_build_object('ok', true);
end $$;

-- ===== Migration 025: customer_owner =====
-- =====================================================================
-- Migration 025: carteira de clientes do representante
-- Rollback: supabase/rollback/20261013000025_rollback.sql
--   * customers: representante responsável, lead de origem, cidade e UF;
--   * sales.representative_id é gravado pelo banco a partir do cliente (inclusive venda direta);
--   * conversão preserva o representante do lead; transferência só por admin;
--   * o representante vê os próprios clientes e o histórico de pedidos, sem custos nem situação de pagamento.
-- =====================================================================
alter table public.customers
  add column representative_id uuid,
  add column lead_id uuid references public.b2b_leads(id) on delete set null,
  add column city text check (city is null or length(city) <= 80),
  add column state char(2) check (state is null or state ~ '^[A-Z]{2}$'),
  add constraint customers_representative_fk foreign key (representative_id, store_id)
    references public.representatives(id, store_id) on delete set null (representative_id);
create index customers_representative_idx on public.customers(representative_id) where representative_id is not null;
-- representative_id e lead_id ficam fora dos grants: o cliente (navegador) não os altera.
grant insert (city, state) on public.customers to authenticated;
grant update (city, state) on public.customers to authenticated;

alter table public.sales
  add column representative_id uuid,
  add constraint sales_representative_fk foreign key (representative_id, store_id)
    references public.representatives(id, store_id) on delete set null (representative_id);
create index sales_representative_idx on public.sales(representative_id, sold_at desc) where representative_id is not null;

create or replace function public.tg_sales_representative() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.representative_id := (select representative_id from public.customers where id = new.customer_id and store_id = new.store_id);
  return new;
end $$;
revoke all on function public.tg_sales_representative() from public, anon, authenticated;
create trigger sales_representative before insert on public.sales
  for each row execute function public.tg_sales_representative();

create or replace function public.tg_customers_transfer_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.representative_id is distinct from old.representative_id then
    insert into public.commercial_activities(store_id, customer_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'transfer', jsonb_build_object(
      'from', (select name from public.representatives where id = old.representative_id),
      'to', (select name from public.representatives where id = new.representative_id)));
  end if;
  return new;
end $$;
revoke all on function public.tg_customers_transfer_history() from public, anon, authenticated;
create trigger customers_transfer_history after update on public.customers
  for each row execute function public.tg_customers_transfer_history();

-- c.* é expandido na criação: a view precisa ser recriada para trazer as colunas novas.
drop view public.v_customer_summary;
create view public.v_customer_summary with (security_invoker = true) as
select c.*,
  coalesce(s.orders_count, 0) as orders_count,
  coalesce(s.total_spent, 0) as total_spent,
  case when coalesce(s.orders_count, 0) > 0 then round(s.total_spent / s.orders_count, 2) else 0 end as avg_ticket,
  s.last_order_at,
  coalesce(s.open_amount, 0) as open_amount,
  coalesce(s.overdue_amount, 0) as overdue_amount,
  s.next_due_date
from public.customers c
left join (
  select customer_id, count(*) as orders_count, sum(total) as total_spent, max(sold_at) as last_order_at,
         sum(total) filter (where due_date is not null and paid_at is null) as open_amount,
         sum(total) filter (where due_date is not null and paid_at is null
                             and due_date < (now() at time zone 'America/Sao_Paulo')::date) as overdue_amount,
         min(due_date) filter (where due_date is not null and paid_at is null) as next_due_date
    from public.sales where status = 'confirmed' and customer_id is not null group by customer_id
) s on s.customer_id = c.id;
grant select on public.v_customer_summary to authenticated;

-- ---------- conversão (núcleo comum) ----------
alter table public.b2b_leads
  add column converted_at timestamptz,
  add column converted_by uuid references public.profiles(id) on delete set null;

-- p_rep nulo = conversão feita pelo admin; preenchido = feita pelo próprio representante.
create or replace function public._convert_lead(p_lead public.b2b_leads, p_store uuid, p_customer jsonb, p_note text, p_rep uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_cust public.customers;
  v_doc text := nullif(regexp_replace(coalesce(p_customer->>'document', ''), '\D', '', 'g'), '');
  v_rep uuid := p_lead.representative_id;
  v_created boolean := false;
begin
  if p_lead.customer_id is not null then
    raise exception 'Este lead já foi convertido em cliente.' using errcode = 'P0001';
  end if;
  if p_rep is not null and v_doc is null then
    raise exception 'Informe o CPF ou CNPJ do cliente.' using errcode = '22023';
  end if;
  if v_doc is not null then
    select * into v_cust from public.customers where store_id = p_store and document = v_doc for update;
  end if;

  if v_cust.id is null then
    begin
      insert into public.customers(store_id, person_type, name, trade_name, document, contact_name, phone_mobile, email, address,
                                   city, state, representative_id, lead_id)
      values (p_store,
              coalesce(p_customer->>'person_type', case when length(v_doc) = 11 then 'pf' else 'pj' end),
              trim(coalesce(p_customer->>'name', '')),
              nullif(trim(p_customer->>'trade_name'), ''),
              v_doc,
              nullif(trim(p_customer->>'contact_name'), ''),
              nullif(trim(p_customer->>'phone_mobile'), ''),
              nullif(trim(p_customer->>'email'), ''),
              nullif(trim(p_customer->>'address'), ''),
              coalesce(nullif(trim(p_customer->>'city'), ''), p_lead.city),
              coalesce(nullif(upper(trim(p_customer->>'state')), ''), p_lead.state),
              v_rep, p_lead.id)
      returning * into v_cust;
      v_created := true;
    exception
      when check_violation then raise exception 'Revise o nome, o CPF/CNPJ, o e-mail e a UF do cliente.' using errcode = '22023';
      when unique_violation then raise exception 'Já existe um cliente com este documento. Tente novamente.' using errcode = 'P0001';
    end;
  elsif p_rep is not null and v_cust.representative_id is distinct from p_rep then
    -- não mostra nem vincula dados de cliente que não é da carteira dele
    raise exception 'Já existe um cliente com este documento. Fale com o administrador.' using errcode = 'P0001';
  elsif v_cust.representative_id is null and v_rep is not null then
    update public.customers set representative_id = v_rep where id = v_cust.id;
  end if;

  update public.b2b_leads
     set customer_id = v_cust.id, store_id = p_store, status = 'won',
         internal_note = case when p_note is null then internal_note else nullif(trim(p_note), '') end,
         status_changed_at = case when status is distinct from 'won' then now() else status_changed_at end,
         converted_at = now(), converted_by = auth.uid(), handled_by = auth.uid()
   where id = p_lead.id;

  return jsonb_build_object('id', v_cust.id, 'code', v_cust.code, 'name', v_cust.name, 'created', v_created);
end $$;
revoke all on function public._convert_lead(public.b2b_leads, uuid, jsonb, text, uuid) from public, anon, authenticated;

create or replace function public.convert_b2b_lead(p_lead_id uuid, p_store_id uuid, p_customer jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_lead public.b2b_leads;
begin
  perform public._require_lead_admin();
  perform public._require_role(p_store_id, true);
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select * into v_lead from public.b2b_leads where id = p_lead_id for update;
  if not found or not public._can_admin_lead(v_lead.store_id) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  if v_lead.store_id is not null and v_lead.store_id <> p_store_id then
    raise exception 'Este lead pertence a outra loja.' using errcode = '42501';
  end if;
  return public._convert_lead(v_lead, p_store_id, p_customer, p_note, null);
end $$;

create or replace function public.rep_convert_lead(p_store uuid, p_lead uuid, p_customer jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return public._convert_lead(public._require_rep_lead(p_store, p_lead, v_rep), p_store, p_customer, null, v_rep);
end $$;

-- ---------- carteira ----------
create or replace function public.admin_transfer_customers(p_store uuid, p_customers uuid[], p_representative uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
    raise exception 'Representante inválido ou inativo.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_customers) x where not exists (select 1 from public.customers where id = x and store_id = p_store)) then
    raise exception 'Cliente não encontrado.' using errcode = 'P0002';
  end if;
  update public.customers set representative_id = p_representative
   where id = any(p_customers) and representative_id is distinct from p_representative;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.rep_list_customers(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'code', c.code, 'person_type', c.person_type, 'name', c.name, 'trade_name', c.trade_name, 'document', c.document,
      'contact_name', c.contact_name, 'phone_mobile', c.phone_mobile, 'phone_landline', c.phone_landline, 'email', c.email,
      'website', c.website, 'address', c.address, 'city', c.city, 'state', c.state, 'active', c.active, 'created_at', c.created_at,
      'origin', (select origin from public.b2b_leads l where l.id = c.lead_id),
      'orders_count', s.n, 'last_order_at', s.last_at) order by coalesce(c.trade_name, c.name)), '[]'::jsonb)
    from public.customers c
    left join lateral (select count(*) as n, max(sold_at) as last_at from public.sales
                        where customer_id = c.id and status = 'confirmed') s on true
   where c.store_id = p_store and c.representative_id = v_rep);
end $$;

create or replace function public.rep_customer_orders(p_store uuid, p_customer uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  if not exists (select 1 from public.customers where id = p_customer and store_id = p_store and representative_id = v_rep) then
    raise exception 'Cliente não encontrado.' using errcode = 'P0002';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'number', number, 'sold_at', sold_at, 'total', total, 'status', status)
                   order by sold_at desc), '[]'::jsonb)
            from (select * from public.sales where store_id = p_store and customer_id = p_customer order by sold_at desc limit 100) t);
end $$;

-- Só dados de contato: nome, documento, pagamento e observações internas ficam com a loja.
create or replace function public.rep_update_customer(p_store uuid, p_customer uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  begin
    update public.customers set
        trade_name = nullif(trim(coalesce(p_data->>'trade_name', '')), ''),
        contact_name = nullif(trim(coalesce(p_data->>'contact_name', '')), ''),
        phone_mobile = nullif(trim(coalesce(p_data->>'phone_mobile', '')), ''),
        phone_landline = nullif(trim(coalesce(p_data->>'phone_landline', '')), ''),
        email = nullif(trim(coalesce(p_data->>'email', '')), ''),
        website = nullif(trim(coalesce(p_data->>'website', '')), ''),
        address = nullif(trim(coalesce(p_data->>'address', '')), ''),
        city = nullif(trim(coalesce(p_data->>'city', '')), ''),
        state = nullif(upper(trim(coalesce(p_data->>'state', ''))), '')
     where id = p_customer and store_id = p_store and representative_id = v_rep;
  exception when check_violation or string_data_right_truncation then
    raise exception 'Revise o e-mail, a cidade e a UF.' using errcode = '22023';
  end;
  if not found then raise exception 'Cliente não encontrado.' using errcode = 'P0002'; end if;
end $$;

revoke all on function public.rep_convert_lead(uuid, uuid, jsonb), public.admin_transfer_customers(uuid, uuid[], uuid),
  public.rep_list_customers(uuid), public.rep_customer_orders(uuid, uuid), public.rep_update_customer(uuid, uuid, jsonb) from public, anon;
grant execute on function public.rep_convert_lead(uuid, uuid, jsonb), public.admin_transfer_customers(uuid, uuid[], uuid),
  public.rep_list_customers(uuid), public.rep_customer_orders(uuid, uuid), public.rep_update_customer(uuid, uuid, jsonb) to authenticated;

-- ===== Migration 026: orders =====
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

-- ===== Migration 027: order_workflow =====
-- =====================================================================
-- Migration 027: criação, aprovação e conversão de pedidos
-- Rollback: supabase/rollback/20261013000027_rollback.sql
--
-- rep_*   representante, só os próprios pedidos; preço sempre vem do cadastro.
-- admin_* aprovação, ajustes e cancelamento.
-- staff_* admin ou operador (operador só vê pedidos já aprovados).
-- A conversão usa a create_sale existente. A idempotência vem da trava na linha do pedido e de
-- converted_sale_id, e NÃO de operation_requests (um id escolhido pelo navegador não pode interferir nela).
-- =====================================================================

-- ---------- auxiliares (não expostas) ----------
create or replace function public._order_log(p_order public.orders, p_action text, p_previous text, p_notes text default null, p_details jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.order_approvals(order_id, store_id, user_id, action, previous_status, new_status, notes, details)
  values (p_order.id, p_order.store_id, auth.uid(), p_action, p_previous, p_order.status, nullif(trim(coalesce(p_notes, '')), ''), p_details)
$$;

-- Regrava os itens e devolve o subtotal. p_free_price: o admin pode informar o preço; o representante nunca.
create or replace function public._order_write_items(p_store uuid, p_order uuid, p_items jsonb, p_free_price boolean)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_item jsonb; v_prod record; v_qty numeric; v_price numeric; v_line numeric; v_subtotal numeric := 0; v_i int := 0;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'Adicione de 1 a 100 itens ao pedido.' using errcode = '22023';
  end if;
  delete from public.order_items where order_id = p_order;
  for v_item in select * from jsonb_array_elements(p_items) loop
    v_i := v_i + 1;
    select p.*, u.allows_decimal, u.code as unit_code into v_prod
      from public.products p join public.units u on u.id = p.unit_id
     where p.id = (v_item->>'product_id')::uuid and p.store_id = p_store
       and p.active and not p.is_demo and p.item_type in ('finished', 'resale');
    if not found then raise exception 'Item %: produto indisponível para pedidos.', v_i using errcode = '22023'; end if;
    v_qty := round(coalesce((v_item->>'quantity')::numeric, 0), 3);
    if v_qty <= 0 or v_qty > 1000000 then raise exception 'Quantidade inválida para "%".', v_prod.name using errcode = '22023'; end if;
    if not v_prod.allows_decimal and v_qty <> trunc(v_qty) then
      raise exception 'A unidade "%" não aceita quantidades fracionadas.', v_prod.unit_code using errcode = '22023';
    end if;
    v_price := case when p_free_price then round(coalesce((v_item->>'unit_price')::numeric, v_prod.sale_price), 2) else v_prod.sale_price end;
    if v_price is null or v_price < 0 or (not p_free_price and v_price = 0) then
      raise exception '"%" não tem preço de venda cadastrado.', v_prod.name using errcode = '22023';
    end if;
    v_line := round(v_qty * v_price, 2);
    insert into public.order_items(order_id, store_id, product_id, quantity, unit_price, subtotal, sort_order)
    values (p_order, p_store, v_prod.id, v_qty, v_price, v_line, v_i);
    v_subtotal := v_subtotal + v_line;
  end loop;
  return v_subtotal;
end $$;

create or replace function public._order_items_json(p_order uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('product_id', i.product_id, 'name', p.name, 'unit', u.code, 'allows_decimal', u.allows_decimal,
           'quantity', i.quantity, 'unit_price', i.unit_price, 'discount', i.discount, 'subtotal', i.subtotal) order by i.sort_order), '[]'::jsonb)
    from public.order_items i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
   where i.order_id = p_order
$$;

create or replace function public._order_header(o public.orders) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(o) || jsonb_build_object(
    'customer_name', coalesce(c.trade_name, c.name), 'customer_code', c.code,
    'representative_name', r.name,
    'sale_number', (select number from public.sales where id = o.converted_sale_id))
  from public.customers c, public.representatives r where c.id = o.customer_id and r.id = o.representative_id
$$;

create or replace function public._order_detail(o public.orders) returns jsonb
language sql stable security definer set search_path = public as $$
  select public._order_header(o) || jsonb_build_object(
    'items', public._order_items_json(o.id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'action', a.action, 'previous_status', a.previous_status,
                  'new_status', a.new_status, 'notes', a.notes, 'created_at', a.created_at, 'user_name', p.full_name) order by a.id desc), '[]'::jsonb)
                 from public.order_approvals a left join public.profiles p on p.id = a.user_id where a.order_id = o.id))
$$;

create or replace function public._order_lock(p_store uuid, p_order uuid) returns public.orders
language plpgsql security definer set search_path = public as $$
declare o public.orders;
begin
  select * into o from public.orders where id = p_order and store_id = p_store for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0002'; end if;
  return o;
end $$;

-- ---------- representante ----------
create or replace function public.rep_list_products(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._rep_id(p_store);
  return jsonb_build_object(
    'max_discount_pct', (select max_order_discount_pct from public.stores where id = p_store),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'sku', p.sku, 'name', p.name, 'unit', u.code,
                    'allows_decimal', u.allows_decimal, 'sale_price', p.sale_price) order by p.name), '[]'::jsonb)
                   from public.products p join public.units u on u.id = p.unit_id
                  where p.store_id = p_store and p.active and not p.is_demo and p.item_type in ('finished', 'resale') and p.sale_price > 0));
end $$;

-- p_order nulo cria. p_data: {customer_id, items:[{product_id, quantity}], discount, notes, delivery_address, commercial_terms}
create or replace function public.rep_save_order(p_store uuid, p_order uuid, p_data jsonb, p_submit boolean, p_request_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_rep uuid := public._rep_id(p_store);
  v_key uuid; v_prev jsonb; o public.orders; v_previous text; v_customer uuid := (p_data->>'customer_id')::uuid;
  v_subtotal numeric; v_discount numeric; v_pct numeric;
begin
  -- chave própria por usuário: não colide com a de outras operações da loja
  v_key := case when p_request_id is not null then md5('rep_order:' || auth.uid()::text || ':' || p_request_id::text)::uuid end;
  v_prev := public._idem_begin(p_store, v_key);
  if v_prev is not null then return v_prev; end if;

  if not exists (select 1 from public.customers where id = v_customer and store_id = p_store and representative_id = v_rep and active) then
    raise exception 'Escolha um cliente ativo da sua carteira.' using errcode = '22023';
  end if;
  if p_order is null then
    insert into public.orders(store_id, number, customer_id, representative_id, created_by)
    values (p_store, public._next_number(p_store, 'order'), v_customer, v_rep, auth.uid()) returning * into o;
  else
    o := public._order_lock(p_store, p_order);
    if o.representative_id <> v_rep then raise exception 'Pedido não encontrado.' using errcode = 'P0002'; end if;
    if o.status not in ('DRAFT', 'NEEDS_REVISION') then
      raise exception 'Este pedido não pode mais ser alterado.' using errcode = 'P0001';
    end if;
  end if;
  v_previous := case when p_order is null then null else o.status end;

  v_subtotal := public._order_write_items(p_store, o.id, p_data->'items', false);
  v_discount := round(coalesce(nullif(p_data->>'discount', '')::numeric, 0), 2);
  select max_order_discount_pct into v_pct from public.stores where id = p_store;
  if v_discount < 0 or v_discount > round(v_subtotal * v_pct / 100, 2) then
    raise exception 'Desconto acima do permitido (máximo de %).', rtrim(rtrim(v_pct::text, '0'), '.') || '%' using errcode = '22023';
  end if;

  begin
    update public.orders set customer_id = v_customer, subtotal = v_subtotal, discount = v_discount, total = v_subtotal - v_discount,
           notes = nullif(trim(coalesce(p_data->>'notes', '')), ''),
           delivery_address = nullif(trim(coalesce(p_data->>'delivery_address', '')), ''),
           commercial_terms = nullif(trim(coalesce(p_data->>'commercial_terms', '')), ''),
           status = case when p_submit then 'PENDING_APPROVAL' else status end,
           submitted_at = case when p_submit then now() else submitted_at end
     where id = o.id returning * into o;
  exception when check_violation then
    raise exception 'Observações, endereço ou condição comercial longos demais.' using errcode = '22023';
  end;

  perform public._order_log(o, case when p_order is null then 'created' else 'edited' end, v_previous);
  if p_submit then perform public._order_log(o, 'submitted', coalesce(v_previous, 'DRAFT')); end if;
  return public._idem_end(p_store, v_key, 'rep_save_order',
    jsonb_build_object('id', o.id, 'number', o.number, 'status', o.status, 'total', o.total));
end $$;

create or replace function public.rep_cancel_order(p_store uuid, p_order uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); o public.orders; v_previous text;
begin
  o := public._order_lock(p_store, p_order);
  if o.representative_id <> v_rep then raise exception 'Pedido não encontrado.' using errcode = 'P0002'; end if;
  if o.status not in ('DRAFT', 'PENDING_APPROVAL', 'NEEDS_REVISION') then
    raise exception 'Este pedido não pode mais ser cancelado por você.' using errcode = 'P0001';
  end if;
  v_previous := o.status;
  update public.orders set status = 'CANCELLED' where id = o.id returning * into o;
  perform public._order_log(o, 'cancelled', v_previous, p_reason);
end $$;

create or replace function public.rep_list_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return (select coalesce(jsonb_agg(public._order_header(o) order by o.number desc), '[]'::jsonb)
            from public.orders o where o.store_id = p_store and o.representative_id = v_rep);
end $$;

create or replace function public.rep_get_order(p_store uuid, p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); o public.orders;
begin
  select * into o from public.orders where id = p_order and store_id = p_store and representative_id = v_rep;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0002'; end if;
  return public._order_detail(o);
end $$;

-- ---------- equipe ----------
create or replace function public.staff_list_orders(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_role public.member_role := public._require_role(p_store);
begin
  return (select coalesce(jsonb_agg(public._order_header(o) order by o.number desc), '[]'::jsonb)
            from (select * from public.orders where store_id = p_store and status <> 'DRAFT'
                    and (v_role = 'admin' or approved_at is not null) order by number desc limit 1000) o);
end $$;

create or replace function public.staff_get_order(p_store uuid, p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_role public.member_role := public._require_role(p_store); o public.orders;
begin
  select * into o from public.orders where id = p_order and store_id = p_store and status <> 'DRAFT'
     and (v_role = 'admin' or approved_at is not null);
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0002'; end if;
  return public._order_detail(o);
end $$;

-- Conferência antes da aprovação: preços que mudaram, itens indisponíveis e falta de estoque.
create or replace function public.admin_check_order(p_store uuid, p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_res jsonb;
begin
  perform public._require_role(p_store, true);
  if not exists (select 1 from public.orders where id = p_order and store_id = p_store) then
    raise exception 'Pedido não encontrado.' using errcode = 'P0002';
  end if;
  with items as (
    select i.*, p.name, p.active, p.sale_price, p.stock_mode from public.order_items i
      join public.products p on p.id = i.product_id where i.order_id = p_order
  ), recipe as (
    select i.name, r.id as recipe_id, r.yield_qty, i.quantity from items i
      left join public.recipes r on r.product_id = i.product_id and r.active where i.stock_mode = 'recipe'
  ), needed as (
    select product_id, quantity as qty from items where stock_mode <> 'recipe'
    union all
    select ri.ingredient_id, round(rc.quantity * ri.quantity * (1 + ri.loss_pct / 100) / rc.yield_qty, 3)
      from recipe rc join public.recipe_items ri on ri.recipe_id = rc.recipe_id
  )
  select jsonb_build_object(
    'negative_allowed', (select allow_negative_stock from public.stores where id = p_store),
    'problems', coalesce((select jsonb_agg(msg) from (
        select '"' || name || '" está inativo.' as msg from items where not active
        union all
        select '"' || name || '" não tem ficha técnica.' from recipe where recipe_id is null) x), '[]'::jsonb),
    'price_changes', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'order_price', unit_price, 'current_price', sale_price))
        from items where unit_price is distinct from sale_price), '[]'::jsonb),
    'shortages', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'unit', u.code, 'required', n.qty, 'available', coalesce(b.quantity, 0)) order by p.name)
        from (select product_id, sum(qty) as qty from needed group by product_id) n
        join public.products p on p.id = n.product_id join public.units u on u.id = p.unit_id
        left join public.stock_balances b on b.product_id = n.product_id
       where n.qty > coalesce(b.quantity, 0)), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

-- p_action: approve | revise | reject. p_keep_prices: aprova mesmo com preço diferente do cadastro atual.
create or replace function public.admin_review_order(p_store uuid, p_order uuid, p_action text, p_notes text default null, p_keep_prices boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare o public.orders; v_previous text; v_check jsonb;
begin
  perform public._require_role(p_store, true);
  o := public._order_lock(p_store, p_order);
  v_previous := o.status;
  if p_action is null or p_action not in ('approve', 'revise', 'reject') then raise exception 'Ação inválida.' using errcode = '22023'; end if;
  if not (o.status = 'PENDING_APPROVAL' or (o.status = 'APPROVED' and p_action = 'revise')) then
    raise exception 'Este pedido não está aguardando essa decisão. Atualize a tela.' using errcode = 'P0001';
  end if;
  if length(coalesce(p_notes, '')) > 1000 then raise exception 'A observação deve ter no máximo 1000 caracteres.' using errcode = '22023'; end if;
  if p_action <> 'approve' and length(trim(coalesce(p_notes, ''))) < 3 then
    raise exception 'Explique o motivo para o representante.' using errcode = '22023';
  end if;

  if p_action = 'approve' then
    v_check := public.admin_check_order(p_store, p_order);
    if jsonb_array_length(v_check->'problems') > 0 then
      raise exception '%', v_check->'problems'->>0 using errcode = 'P0001';
    end if;
    if jsonb_array_length(v_check->'price_changes') > 0 and not coalesce(p_keep_prices, false) then
      raise exception 'O preço de cadastro mudou ou foi ajustado. Confirme que quer manter os preços do pedido.' using errcode = 'P0001';
    end if;
    if jsonb_array_length(v_check->'shortages') > 0 and not (v_check->>'negative_allowed')::boolean then
      raise exception 'Estoque insuficiente para "%".', v_check->'shortages'->0->>'name' using errcode = 'P0001';
    end if;
    if not exists (select 1 from public.customers where id = o.customer_id and active) then
      raise exception 'O cliente está inativo.' using errcode = 'P0001';
    end if;
  end if;

  update public.orders set
      status = case p_action when 'approve' then 'APPROVED' when 'reject' then 'REJECTED' else 'NEEDS_REVISION' end,
      approved_at = case when p_action = 'approve' then now() end,
      approved_by = case when p_action = 'approve' then auth.uid() end
   where id = o.id returning * into o;
  perform public._order_log(o, case p_action when 'approve' then 'approved' when 'reject' then 'rejected' else 'revision_requested' end,
    v_previous, p_notes, coalesce(v_check, '{}'::jsonb));
end $$;

create or replace function public.admin_update_order(p_store uuid, p_order uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare o public.orders; v_before jsonb; v_subtotal numeric; v_discount numeric;
begin
  perform public._require_role(p_store, true);
  o := public._order_lock(p_store, p_order);
  if o.status <> 'PENDING_APPROVAL' then raise exception 'Só é possível editar pedidos aguardando aprovação.' using errcode = 'P0001'; end if;
  v_before := jsonb_build_object('total', o.total, 'discount', o.discount, 'items', public._order_items_json(o.id));
  v_subtotal := public._order_write_items(p_store, o.id, p_data->'items', true);
  v_discount := round(coalesce(nullif(p_data->>'discount', '')::numeric, 0), 2);
  if v_discount < 0 or v_discount > v_subtotal then raise exception 'Desconto inválido.' using errcode = '22023'; end if;
  begin
    update public.orders set subtotal = v_subtotal, discount = v_discount, total = v_subtotal - v_discount,
           notes = nullif(trim(coalesce(p_data->>'notes', '')), ''),
           delivery_address = nullif(trim(coalesce(p_data->>'delivery_address', '')), ''),
           commercial_terms = nullif(trim(coalesce(p_data->>'commercial_terms', '')), '')
     where id = o.id returning * into o;
  exception when check_violation then
    raise exception 'Observações, endereço ou condição comercial longos demais.' using errcode = '22023';
  end;
  perform public._order_log(o, 'edited', o.status, null, jsonb_build_object('before', v_before,
    'after', jsonb_build_object('total', o.total, 'discount', o.discount, 'items', public._order_items_json(o.id))));
end $$;

create or replace function public.admin_cancel_order(p_store uuid, p_order uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare o public.orders; v_previous text;
begin
  perform public._require_role(p_store, true);
  o := public._order_lock(p_store, p_order);
  if o.status not in ('PENDING_APPROVAL', 'NEEDS_REVISION', 'APPROVED') then
    raise exception 'Este pedido não pode ser cancelado aqui. Se já virou venda, cancele a venda.' using errcode = 'P0001';
  end if;
  if length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then raise exception 'Informe o motivo do cancelamento.' using errcode = '22023'; end if;
  v_previous := o.status;
  update public.orders set status = 'CANCELLED' where id = o.id returning * into o;
  perform public._order_log(o, 'cancelled', v_previous, p_reason);
end $$;

create or replace function public.staff_convert_order(p_store uuid, p_order uuid, p_payment_method text default null, p_due_date date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o public.orders; v_sale jsonb; v_sale_id uuid;
begin
  perform public._require_role(p_store);
  o := public._order_lock(p_store, p_order);
  -- repetição (clique duplo, rede): devolve a mesma venda
  if o.converted_sale_id is not null then
    return jsonb_build_object('sale_id', o.converted_sale_id, 'number', (select number from public.sales where id = o.converted_sale_id), 'total', o.total);
  end if;
  if o.status <> 'APPROVED' then raise exception 'Só pedidos aprovados podem virar venda.' using errcode = 'P0001'; end if;

  -- create_sale revalida produtos, cliente e estoque; qualquer erro desfaz tudo
  v_sale := public.create_sale(p_store, jsonb_build_object(
    'customer_id', o.customer_id, 'channel', 'revenda', 'payment_method', p_payment_method, 'due_date', p_due_date,
    'discount', o.discount, 'notes', 'Pedido #' || o.number || coalesce(' — ' || o.notes, ''),
    'items', (select jsonb_agg(jsonb_build_object('product_id', product_id, 'quantity', quantity, 'unit_price', unit_price, 'discount', discount)
                     order by sort_order) from public.order_items where order_id = o.id)), null);
  v_sale_id := (v_sale->>'sale_id')::uuid;
  if (v_sale->>'total')::numeric <> o.total then
    raise exception 'O total da venda difere do total aprovado.' using errcode = 'P0001';
  end if;
  update public.sales set representative_id = o.representative_id where id = v_sale_id;
  update public.orders set status = 'PROCESSING', converted_sale_id = v_sale_id where id = o.id returning * into o;
  perform public._order_log(o, 'converted', 'APPROVED', null, v_sale);
  return v_sale;
end $$;

create or replace function public.staff_advance_order(p_store uuid, p_order uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare o public.orders; v_previous text;
begin
  perform public._require_role(p_store);
  o := public._order_lock(p_store, p_order);
  if not ((p_status = 'SHIPPED' and o.status = 'PROCESSING') or (p_status = 'DELIVERED' and o.status in ('PROCESSING', 'SHIPPED'))) then
    raise exception 'Mudança de situação inválida. Atualize a tela.' using errcode = 'P0001';
  end if;
  v_previous := o.status;
  update public.orders set status = p_status where id = o.id returning * into o;
  perform public._order_log(o, lower(p_status), v_previous);
end $$;

-- Cancelar a venda gerada cancela o pedido.
create or replace function public.tg_sales_cancel_order() returns trigger
language plpgsql security definer set search_path = public as $$
declare o public.orders; v_previous text;
begin
  if new.status = 'cancelled' and old.status <> 'cancelled' then
    select * into o from public.orders where converted_sale_id = new.id for update;
    if found and o.status <> 'CANCELLED' then
      v_previous := o.status;
      update public.orders set status = 'CANCELLED' where id = o.id returning * into o;
      perform public._order_log(o, 'cancelled', v_previous, 'Venda #' || new.number || ' cancelada: ' || coalesce(new.cancel_reason, ''));
    end if;
  end if;
  return new;
end $$;
create trigger sales_cancel_order after update of status on public.sales
  for each row execute function public.tg_sales_cancel_order();

revoke all on function public._order_log(public.orders, text, text, text, jsonb), public._order_write_items(uuid, uuid, jsonb, boolean),
  public._order_items_json(uuid), public._order_header(public.orders), public._order_detail(public.orders), public._order_lock(uuid, uuid),
  public.tg_sales_cancel_order() from public, anon, authenticated;

revoke all on function public.rep_list_products(uuid),
  public.rep_save_order(uuid, uuid, jsonb, boolean, uuid),
  public.rep_cancel_order(uuid, uuid, text),
  public.rep_list_orders(uuid),
  public.rep_get_order(uuid, uuid),
  public.staff_list_orders(uuid),
  public.staff_get_order(uuid, uuid),
  public.admin_check_order(uuid, uuid),
  public.admin_review_order(uuid, uuid, text, text, boolean),
  public.admin_update_order(uuid, uuid, jsonb),
  public.admin_cancel_order(uuid, uuid, text),
  public.staff_convert_order(uuid, uuid, text, date),
  public.staff_advance_order(uuid, uuid, text) from public, anon;
grant execute on function public.rep_list_products(uuid),
  public.rep_save_order(uuid, uuid, jsonb, boolean, uuid),
  public.rep_cancel_order(uuid, uuid, text),
  public.rep_list_orders(uuid),
  public.rep_get_order(uuid, uuid),
  public.staff_list_orders(uuid),
  public.staff_get_order(uuid, uuid),
  public.admin_check_order(uuid, uuid),
  public.admin_review_order(uuid, uuid, text, text, boolean),
  public.admin_update_order(uuid, uuid, jsonb),
  public.admin_cancel_order(uuid, uuid, text),
  public.staff_convert_order(uuid, uuid, text, date),
  public.staff_advance_order(uuid, uuid, text) to authenticated;

-- =====================================================================
-- Migration 028: indicadores comerciais
-- Rollback: supabase/rollback/20261013000028_rollback.sql
--
-- Pedidos (solicitações) e vendas efetivadas são sempre somados separadamente:
--   orders_*  vem de public.orders (enviados; fora rascunho, e o valor exclui rejeitados e cancelados);
--   sales_*   vem de public.sales confirmadas, com representante (inclui venda direta ao cliente da carteira).
-- Datas no fuso de São Paulo.
-- =====================================================================
create or replace function public._commercial_metrics(
  p_store uuid, p_rep uuid, p_from date, p_to date,
  p_lead_status text, p_origin text, p_order_status text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_unit text; v_res jsonb; v_tz constant text := 'America/Sao_Paulo';
begin
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 1100 then
    raise exception 'Período inválido (máximo de 3 anos).' using errcode = '22023';
  end if;
  v_unit := case when p_to - p_from <= 45 then 'day' else 'month' end;

  with leads as (
    select l.representative_id as rep, l.status, l.customer_id,
           (coalesce(l.assigned_at, l.created_at) at time zone v_tz)::date as entered,
           case when l.customer_id is not null then (coalesce(l.converted_at, l.status_changed_at, l.created_at) at time zone v_tz)::date end as converted
      from public.b2b_leads l
     where l.store_id = p_store and (p_rep is null or l.representative_id = p_rep)
       and (p_lead_status is null or l.status = p_lead_status) and (p_origin is null or l.origin = p_origin)
  ), ords as (
    select o.representative_id as rep, o.status, o.total, o.approved_at, (o.submitted_at at time zone v_tz)::date as sent
      from public.orders o
     where o.store_id = p_store and o.status <> 'DRAFT' and (p_rep is null or o.representative_id = p_rep)
       and (p_order_status is null or o.status = p_order_status)
  ), sent as (
    select * from ords where sent between p_from and p_to
  ), sold as (
    select s.representative_id as rep, s.total, (s.sold_at at time zone v_tz)::date as day
      from public.sales s
     where s.store_id = p_store and s.status = 'confirmed' and s.representative_id is not null
       and (p_rep is null or s.representative_id = p_rep)
       and (s.sold_at at time zone v_tz)::date between p_from and p_to
  ), buckets as (
    select d::date as bucket
      from generate_series(date_trunc(v_unit, p_from::timestamp), p_to::timestamp, ('1 ' || v_unit)::interval) d
  ), custs as (
    select representative_id as rep from public.customers
     where store_id = p_store and active and representative_id is not null and (p_rep is null or representative_id = p_rep)
  )
  select jsonb_build_object(
    'unit', v_unit,
    -- situação atual (não depende do período)
    'now', jsonb_build_object(
      'leads_assigned', (select count(*) from leads where rep is not null),
      'leads_unassigned', (select count(*) from leads where rep is null and status not in ('won', 'lost')),
      'leads_negotiating', (select count(*) from leads where rep is not null and status = 'qualified'),
      'leads_converted', (select count(*) from leads where rep is not null and customer_id is not null),
      'active_customers', (select count(*) from custs),
      'pending_orders', (select count(*) from ords where status = 'PENDING_APPROVAL'),
      'approved_orders', (select count(*) from ords where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED'))),
    'period', jsonb_build_object(
      'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to),
      'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to),
      -- dos leads que entraram no período, quantos já viraram cliente
      'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(customer_id) / count(*), 1) end
                            from leads where rep is not null and entered between p_from and p_to),
      'orders_sent', (select count(*) from sent),
      'orders_pending', (select count(*) from sent where status = 'PENDING_APPROVAL'),
      'orders_approved', (select count(*) from sent where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
      'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED')),
      'sales_count', (select count(*) from sold),
      'sales_value', (select coalesce(sum(total), 0) from sold)),
    'series', (select coalesce(jsonb_agg(jsonb_build_object('bucket', b.bucket,
        'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to and date_trunc(v_unit, entered::timestamp)::date = b.bucket),
        'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to and date_trunc(v_unit, converted::timestamp)::date = b.bucket),
        'orders', (select count(*) from sent where date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED') and date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'sales_value', (select coalesce(sum(total), 0) from sold where date_trunc(v_unit, day::timestamp)::date = b.bucket)
      ) order by b.bucket), '[]'::jsonb) from buckets b),
    'by_rep', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name,
        'active', public._rep_assignable(r.store_id, r.id) and r.user_id is not null,
        'leads', (select count(*) from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'converted', (select count(*) from leads l where l.rep = r.id and l.converted between p_from and p_to),
        'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(l.customer_id) / count(*), 1) end
                              from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'customers', (select count(*) from custs c where c.rep = r.id),
        'orders_pending', (select count(*) from ords o where o.rep = r.id and o.status = 'PENDING_APPROVAL'),
        'orders_approved', (select count(*) from sent o where o.rep = r.id and o.status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
        'orders_value', (select coalesce(sum(o.total), 0) from sent o where o.rep = r.id and o.status not in ('REJECTED', 'CANCELLED')),
        'sales_count', (select count(*) from sold s where s.rep = r.id),
        'sales_value', (select coalesce(sum(s.total), 0) from sold s where s.rep = r.id)
      ) order by r.name), '[]'::jsonb)
      from public.representatives r where r.store_id = p_store and (p_rep is null or r.id = p_rep))
  ) into v_res;
  return v_res;
end $$;
revoke all on function public._commercial_metrics(uuid, uuid, date, date, text, text, text) from public, anon, authenticated;

create or replace function public.admin_commercial_dashboard(
  p_store uuid, p_from date, p_to date, p_representative uuid default null,
  p_lead_status text default null, p_origin text default null, p_order_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  perform public._require_role(p_store, true);
  v := public._commercial_metrics(p_store, p_representative, p_from, p_to, p_lead_status, p_origin, p_order_status);
  return v || jsonb_build_object('active_representatives',
    (select count(*) from jsonb_array_elements(v->'by_rep') x where (x->>'active')::boolean));
end $$;

-- O representante só recebe os próprios números: o id vem do login, nunca do navegador.
create or replace function public.rep_dashboard(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return public._commercial_metrics(p_store, v_rep, p_from, p_to, null, null, null) - 'by_rep';
end $$;

revoke all on function public.admin_commercial_dashboard(uuid, date, date, uuid, text, text, text),
  public.rep_dashboard(uuid, date, date) from public, anon;
grant execute on function public.admin_commercial_dashboard(uuid, date, date, uuid, text, text, text),
  public.rep_dashboard(uuid, date, date) to authenticated;

-- =====================================================================
-- Migration 029: notificações internas
-- Rollback: supabase/rollback/20261013000029_rollback.sql
-- Cada pessoa lê só as próprias, enquanto for membro ativo da loja, e só pode marcar como lidas.
-- São criadas pelo banco (gatilhos); quem fez a ação não é avisado dela.
-- =====================================================================
create table public.notifications (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null,
  title text not null,
  body text,
  link text,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index notifications_user_idx on public.notifications(user_id, store_id, id desc);
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (read_at) on public.notifications to authenticated;

create policy notifications_read on public.notifications for select to authenticated
  using (user_id = auth.uid() and exists (select 1 from public.store_members m
          where m.store_id = notifications.store_id and m.user_id = auth.uid() and m.active));
create policy notifications_mark on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Avisa uma pessoa, se for membro ativo da loja e não for quem fez a ação.
create or replace function public._notify(p_store uuid, p_user uuid, p_kind text, p_title text, p_body text, p_link text)
returns void language sql security definer set search_path = public as $$
  insert into public.notifications(store_id, user_id, kind, title, body, link)
  select p_store, p_user, p_kind, p_title, left(p_body, 400), p_link
   where p_user is distinct from auth.uid()
     and exists (select 1 from public.store_members m where m.store_id = p_store and m.user_id = p_user and m.active)
$$;

create or replace function public.tg_order_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v record;
begin
  select o.number, o.store_id, r.user_id as rep_user, r.name as rep_name, coalesce(c.trade_name, c.name) as customer into v
    from public.orders o join public.representatives r on r.id = o.representative_id
    join public.customers c on c.id = o.customer_id where o.id = new.order_id;

  if new.action = 'submitted' then
    perform public._notify(v.store_id, m.user_id, 'order_submitted', 'Pedido #' || v.number || ' para aprovar',
              v.rep_name || ' · ' || v.customer, '/pedidos?pedido=' || new.order_id)
       from public.store_members m where m.store_id = v.store_id and m.active and m.role::text = 'admin';
  elsif new.action in ('approved', 'rejected', 'revision_requested', 'converted', 'shipped', 'delivered', 'cancelled') then
    perform public._notify(v.store_id, v.rep_user, 'order_' || new.action,
      'Pedido #' || v.number || ' ' || case new.action
        when 'approved' then 'aprovado' when 'rejected' then 'rejeitado' when 'revision_requested' then 'precisa de ajustes'
        when 'converted' then 'em processamento' when 'shipped' then 'enviado' when 'delivered' then 'entregue' else 'cancelado' end,
      v.customer || coalesce(' — ' || new.notes, ''), '/pedidos?pedido=' || new.order_id);
  end if;
  return new;
end $$;
create trigger order_approvals_notify after insert on public.order_approvals
  for each row execute function public.tg_order_notify();

create or replace function public.tg_lead_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_old uuid;
begin
  if tg_op = 'UPDATE' then
    if new.representative_id is not distinct from old.representative_id then return new; end if;
    v_old := old.representative_id;
  end if;
  if new.store_id is null then return new; end if;
  if v_old is not null then
    perform public._notify(new.store_id, (select user_id from public.representatives where id = v_old),
      'lead_transferred', 'Lead transferido', new.business_name || ' saiu da sua lista', '/leads');
  end if;
  if new.representative_id is not null then
    perform public._notify(new.store_id, (select user_id from public.representatives where id = new.representative_id),
      'lead_assigned', 'Novo lead para você', new.business_name || ' · ' || new.contact_name, '/leads');
  end if;
  return new;
end $$;
create trigger b2b_leads_notify after insert or update of representative_id on public.b2b_leads
  for each row execute function public.tg_lead_notify();

revoke all on function public._notify(uuid, uuid, text, text, text, text), public.tg_order_notify(), public.tg_lead_notify()
  from public, anon, authenticated;

-- ===================== supabase/migrations/20261013000030_sale_receipts.sql =====================
-- Comissões, etapa 1: recebimentos.
--   sale_receipts           : fonte única do dinheiro recebido. Estorno é uma linha
--                             negativa que aponta para a original; nada é apagado.
--   sales.received_amount   : soma dos recebimentos, mantida por gatilho.
--   sales.paid_at           : continua valendo para vendas com vencimento, agora
--                             preenchido quando os recebimentos cobrem o total.
--   Venda sem vencimento é recebida na hora (recebimento automático).

alter table public.sales add constraint sales_id_store_uq unique (id, store_id);
alter table public.sales add column received_amount numeric(14,2) not null default 0;

create table public.sale_receipts (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  sale_id uuid not null,
  amount numeric(14,2) not null check (amount <> 0),
  received_at timestamptz not null default now(),
  payment_method public.payment_method,
  notes text,
  reverses_receipt_id uuid unique references public.sale_receipts(id) on delete cascade,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  foreign key (sale_id, store_id) references public.sales(id, store_id) on delete cascade,
  constraint sale_receipts_sign check ((reverses_receipt_id is null) = (amount > 0))
);
create index sale_receipts_sale_idx on public.sale_receipts(sale_id);
create index sale_receipts_store_date_idx on public.sale_receipts(store_id, received_at);

alter table public.sale_receipts enable row level security;
create policy sale_receipts_select on public.sale_receipts for select to authenticated using (public.is_store_member(store_id));
revoke all on public.sale_receipts from anon, authenticated;
grant select on public.sale_receipts to authenticated;

-- ---------- vendas já existentes (antes dos gatilhos) ----------
insert into public.sale_receipts(store_id, sale_id, amount, received_at, payment_method, notes, created_by)
select store_id, id, total, coalesce(paid_at, sold_at), payment_method, 'Registro anterior ao controle de recebimentos',
       case when due_date is null then created_by else paid_by end
  from public.sales
 where status = 'confirmed' and total > 0 and (due_date is null or paid_at is not null);
alter table public.sales disable trigger sales_updated;
update public.sales s set received_amount = r.total
  from (select sale_id, sum(amount) total from public.sale_receipts group by sale_id) r where r.sale_id = s.id;
alter table public.sales enable trigger sales_updated;

-- ---------- gatilhos ----------
create or replace function public.tg_sale_receipts_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_s public.sales; v_sum numeric;
begin
  select * into v_s from public.sales where id = new.sale_id for update;
  select coalesce(sum(amount), 0) into v_sum from public.sale_receipts where sale_id = new.sale_id;
  if v_s.status = 'confirmed' and (v_sum < 0 or v_sum > v_s.total) then
    raise exception 'O recebimento passa do saldo da venda.' using errcode = '22023';
  end if;
  update public.sales set received_amount = v_sum,
         paid_at = case when v_s.status <> 'confirmed' or v_s.due_date is null then v_s.paid_at
                        when v_sum >= v_s.total then coalesce(v_s.paid_at, new.received_at) end,
         paid_by = case when v_s.status <> 'confirmed' or v_s.due_date is null then v_s.paid_by
                        when v_sum >= v_s.total then coalesce(v_s.paid_by, new.created_by) end
   where id = v_s.id;
  return new;
end $$;
create trigger sale_receipts_apply after insert on public.sale_receipts
  for each row execute function public.tg_sale_receipts_apply();

-- Adiado até o fim da transação: create_sale grava o total depois de inserir a venda.
create or replace function public.tg_sales_auto_receipt() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_s public.sales;
begin
  select * into v_s from public.sales where id = new.id;
  if v_s.status = 'confirmed' and v_s.due_date is null and v_s.total > 0
     and not exists (select 1 from public.sale_receipts where sale_id = v_s.id) then
    insert into public.sale_receipts(store_id, sale_id, amount, received_at, payment_method, created_by)
    values (v_s.store_id, v_s.id, v_s.total, v_s.sold_at, v_s.payment_method, v_s.created_by);
  end if;
  return null;
end $$;
create constraint trigger sales_auto_receipt after insert on public.sales
  deferrable initially deferred for each row execute function public.tg_sales_auto_receipt();

create or replace function public._reverse_receipt(r public.sale_receipts, p_reason text) returns void
language sql security definer set search_path = public as $$
  insert into public.sale_receipts(store_id, sale_id, amount, payment_method, notes, reverses_receipt_id, created_by)
  values (r.store_id, r.sale_id, -r.amount, r.payment_method, p_reason, r.id, auth.uid()) $$;

create or replace function public._open_receipts(p_sale uuid) returns setof public.sale_receipts
language sql stable security definer set search_path = public as $$
  select r.* from public.sale_receipts r
   where r.sale_id = p_sale and r.reverses_receipt_id is null
     and not exists (select 1 from public.sale_receipts x where x.reverses_receipt_id = r.id)
   order by r.created_at, r.id $$;

create or replace function public.tg_sales_cancel_receipts() returns trigger
language plpgsql security definer set search_path = public as $$
declare r public.sale_receipts;
begin
  if new.status = 'cancelled' and old.status <> 'cancelled' then
    for r in select * from public._open_receipts(new.id) loop
      perform public._reverse_receipt(r, 'Venda cancelada: ' || coalesce(new.cancel_reason, ''));
    end loop;
  end if;
  return null;
end $$;
create trigger sales_cancel_receipts after update of status on public.sales
  for each row execute function public.tg_sales_cancel_receipts();

-- ---------- operações ----------
create or replace function public.register_sale_receipt(
  p_store uuid, p_sale uuid, p_amount numeric, p_received_date date default null,
  p_payment_method text default null, p_notes text default null, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_s public.sales; v_id uuid; v_tz text; v_today date; v_at timestamptz := now(); v_amount numeric(14,2);
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'Venda cancelada não pode ser marcada como recebida.' using errcode = 'P0001'; end if;
  v_amount := round(p_amount, 2);
  if v_amount is null or v_amount <= 0 then raise exception 'Informe um valor maior que zero.' using errcode = '22023'; end if;
  if v_amount > v_s.total - v_s.received_amount then
    raise exception 'O recebimento passa do saldo da venda.' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  v_today := (now() at time zone v_tz)::date;
  if p_received_date is not null and p_received_date <> v_today then
    if p_received_date > v_today then raise exception 'A data do recebimento não pode estar no futuro.' using errcode = '22023'; end if;
    if p_received_date < (v_s.sold_at at time zone v_tz)::date then
      raise exception 'A data do recebimento não pode ser anterior à venda.' using errcode = '22023';
    end if;
    v_at := (p_received_date + time '12:00') at time zone v_tz;
  end if;
  insert into public.sale_receipts(store_id, sale_id, amount, received_at, payment_method, notes, created_by)
  values (p_store, v_s.id, v_amount, v_at, coalesce(nullif(p_payment_method, '')::public.payment_method, v_s.payment_method),
          nullif(trim(coalesce(p_notes, '')), ''), auth.uid())
  returning id into v_id;
  perform public._audit(p_store, 'sale_receipt', 'sales', v_s.id,
    jsonb_build_object('number', v_s.number, 'receipt_id', v_id, 'amount', v_amount));
  return public._idem_end(p_store, p_request_id, 'register_sale_receipt', jsonb_build_object('receipt_id', v_id));
end $$;

create or replace function public.reverse_sale_receipt(
  p_store uuid, p_receipt uuid, p_reason text, p_due_date date default null
) returns void language plpgsql security definer set search_path = public as $$
declare r public.sale_receipts; v_s public.sales; v_tz text;
begin
  perform public._require_role(p_store, true);
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe o motivo do estorno.' using errcode = '22023'; end if;
  select * into r from public.sale_receipts where id = p_receipt and store_id = p_store;
  if r.id is null then raise exception 'Recebimento não encontrado.' using errcode = 'P0002'; end if;
  select * into v_s from public.sales where id = r.sale_id for update;
  if v_s.status <> 'confirmed' then raise exception 'A venda está cancelada.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public._open_receipts(v_s.id) o where o.id = r.id) then
    raise exception 'Este recebimento não pode ser estornado.' using errcode = 'P0001';
  end if;
  -- sem vencimento a venda contava como recebida: ao estornar, passa a ter data de cobrança
  if v_s.due_date is null then
    if v_s.customer_id is null then
      raise exception 'Venda sem cliente não fica em aberto. Cancele a venda.' using errcode = 'P0001';
    end if;
    select timezone into v_tz from public.stores where id = p_store;
    if p_due_date is null or p_due_date < (v_s.sold_at at time zone v_tz)::date then
      raise exception 'Informe o novo vencimento (a partir da data da venda).' using errcode = '22023';
    end if;
    update public.sales set due_date = p_due_date where id = v_s.id;
  end if;
  perform public._reverse_receipt(r, trim(p_reason));
  perform public._audit(p_store, 'sale_receipt_reversed', 'sales', v_s.id,
    jsonb_build_object('number', v_s.number, 'receipt_id', r.id, 'amount', r.amount, 'reason', p_reason));
end $$;

-- Mantida por compatibilidade: recebe o saldo inteiro, ou estorna tudo (só admin).
create or replace function public.mark_sale_paid(p_store uuid, p_sale uuid, p_paid boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_s public.sales; r public.sale_receipts;
begin
  perform public._require_role(p_store, not p_paid);
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'Venda cancelada não pode ser marcada como recebida.' using errcode = 'P0001'; end if;
  if v_s.due_date is null then raise exception 'Esta venda não tem vencimento a receber.' using errcode = 'P0001'; end if;
  if p_paid then
    if v_s.received_amount < v_s.total then
      perform public.register_sale_receipt(p_store, v_s.id, v_s.total - v_s.received_amount);
    end if;
  else
    for r in select * from public._open_receipts(v_s.id) loop
      perform public.reverse_sale_receipt(p_store, r.id, 'Recebimento desfeito');
    end loop;
  end if;
  return jsonb_build_object('sale_id', v_s.id, 'paid', p_paid);
end $$;

revoke all on function public.tg_sale_receipts_apply(), public.tg_sales_auto_receipt(), public.tg_sales_cancel_receipts(),
  public._reverse_receipt(public.sale_receipts, text), public._open_receipts(uuid) from public, anon, authenticated;
revoke all on function public.register_sale_receipt(uuid, uuid, numeric, date, text, text, uuid),
  public.reverse_sale_receipt(uuid, uuid, text, date) from public, anon;
grant execute on function public.register_sale_receipt(uuid, uuid, numeric, date, text, text, uuid),
  public.reverse_sale_receipt(uuid, uuid, text, date) to authenticated;

-- ---------- leituras: passam a usar o saldo ----------
create or replace view public.v_receivables with (security_invoker = true) as
select s.id as sale_id, s.store_id, s.number, s.sold_at, s.total, s.due_date,
       s.customer_id, c.code as customer_code, c.name as customer_name, c.trade_name as customer_trade_name,
  s.received_amount, (s.total - s.received_amount)::numeric(14,2) as open_amount
  from public.sales s join public.customers c on c.id = s.customer_id
 where s.status = 'confirmed' and s.paid_at is null and s.due_date is not null;

create or replace view public.v_customer_summary with (security_invoker = true) as
select c.*,
  coalesce(s.orders_count, 0) as orders_count,
  coalesce(s.total_spent, 0) as total_spent,
  case when coalesce(s.orders_count, 0) > 0 then round(s.total_spent / s.orders_count, 2) else 0 end as avg_ticket,
  s.last_order_at,
  coalesce(s.open_amount, 0) as open_amount,
  coalesce(s.overdue_amount, 0) as overdue_amount,
  s.next_due_date
from public.customers c
left join (
  select customer_id, count(*) as orders_count, sum(total) as total_spent, max(sold_at) as last_order_at,
         sum(total - received_amount) filter (where due_date is not null and paid_at is null) as open_amount,
         sum(total - received_amount) filter (where due_date is not null and paid_at is null
                             and due_date < (now() at time zone 'America/Sao_Paulo')::date) as overdue_amount,
         min(due_date) filter (where due_date is not null and paid_at is null) as next_due_date
    from public.sales where status = 'confirmed' and customer_id is not null group by customer_id
) s on s.customer_id = c.id;
grant select on public.v_customer_summary to authenticated;

create or replace function public.get_financials(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_from timestamptz; v_to timestamptz; v_today date; v_res jsonb; v_fees jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Período inválido.' using errcode = '22023';
  end if;
  if p_to - p_from > 731 then
    raise exception 'O período máximo é de 2 anos.' using errcode = '22023';
  end if;
  select timezone, channel_fees into v_tz, v_fees from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  with sp as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ),
  si as (
    select i.*, s.channel, s.payment_method
      from public.sale_items i join sp s on s.id = i.sale_id
  ),
  loss as (
    select m.reason, sum(case when m.direction = 'out' then m.total_cost else -m.total_cost end) as value, count(*) as n
      from public.stock_movements m
     where m.store_id = p_store and m.occurred_at >= v_from and m.occurred_at < v_to
       and m.reason in ('loss', 'expired', 'damage', 'internal_use', 'inventory_adjustment')
       and m.reversed_by_movement_id is null and m.reverses_movement_id is null
     group by m.reason
  ),
  pur as (
    select * from public.purchases
     where store_id = p_store and status = 'received' and received_date between p_from and p_to
  ),
  days as (select generate_series(p_from, p_to, interval '1 day')::date as day),
  fee as (
    select channel, sum(total) as revenue,
           coalesce(nullif(v_fees->>channel, '')::numeric, 0) as pct,
           round(sum(total) * coalesce(nullif(v_fees->>channel, '')::numeric, 0) / 100, 2) as amount
      from sp group by channel
  ),
  exp as (
    select e.category, e.recurrence, e.amount, (e.expense_date + n * interval '1 month')::date as occ
      from public.expenses e
     cross join lateral generate_series(0, case when e.recurrence = 'monthly' then greatest((p_to - e.expense_date) / 28 + 1, 0) else 0 end) n
     where e.store_id = p_store
       and (e.expense_date + n * interval '1 month')::date between greatest(p_from, e.expense_date) and p_to
       and (e.ends_on is null or (e.expense_date + n * interval '1 month')::date <= e.ends_on)
  ),
  recv as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and due_date is not null and paid_at is null
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'sales_count', (select count(*) from sp),
      'gross_revenue', (select coalesce(sum(subtotal), 0) from sp),
      'discounts', (select coalesce(sum(discount), 0) from sp),
      'revenue', (select coalesce(sum(total), 0) from sp),
      'cogs', (select coalesce(sum(cost_total), 0) from sp),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sp),
      'sales_missing_cost', (select count(*) from sp where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sp),
      'items_sold', (select coalesce(sum(quantity), 0) from si),
      'losses', (select coalesce(sum(value) filter (where reason in ('loss', 'expired', 'damage', 'inventory_adjustment')), 0) from loss),
      'internal_use', (select coalesce(sum(value) filter (where reason = 'internal_use'), 0) from loss),
      'channel_fees', (select coalesce(sum(amount), 0) from fee),
      'expenses_total', (select coalesce(sum(amount), 0) from exp),
      'expenses_recurring', (select coalesce(sum(amount) filter (where recurrence = 'monthly'), 0) from exp),
      'expenses_oneoff', (select coalesce(sum(amount) filter (where recurrence = 'none'), 0) from exp),
      'purchases_count', (select count(*) from pur),
      'purchases_total', (select coalesce(sum(total), 0) from pur),
      'purchases_freight', (select coalesce(sum(freight), 0) from pur),
      'purchases_discounts', (select coalesce(sum(discount), 0) from pur),
      'received_in_period', (select coalesce(sum(r.amount), 0) from public.sale_receipts r
                               join public.sales s on s.id = r.sale_id and s.status = 'confirmed'
                              where r.store_id = p_store and r.received_at >= v_from and r.received_at < v_to),
      'receivable_open', (select coalesce(sum(total - received_amount), 0) from recv),
      'receivable_overdue', (select coalesce(sum(total - received_amount), 0) from recv where due_date < v_today),
      'receivable_due_7d', (select coalesce(sum(total - received_amount), 0) from recv where due_date between v_today and v_today + 7),
      'receivable_count', (select count(*) from recv),
      'stock_value', (select coalesce(sum(b.quantity * b.avg_cost), 0) from public.stock_balances b
                        join public.products p on p.id = b.product_id
                       where b.store_id = p_store and p.active and b.quantity > 0)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', d.day, 'sales', coalesce(sl.cnt, 0), 'revenue', coalesce(sl.revenue, 0), 'cogs', coalesce(sl.cogs, 0),
        'purchases', coalesce(pu.total, 0)) order by d.day)
      from days d
      left join (select (sold_at at time zone v_tz)::date as day, count(*) cnt, sum(total) revenue, sum(cost_total) cogs
                   from sp group by 1) sl on sl.day = d.day
      left join (select received_date as day, sum(total) total from pur group by 1) pu on pu.day = d.day), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'category', coalesce(c.name, 'Sem categoria'),
                 'unit', u.code, 'quantity', sum(i.quantity), 'revenue', sum(i.total), 'cogs', sum(i.cost_total),
                 'cost_complete', bool_and(i.cost_known), 'sales', count(distinct i.sale_id)) x
          from si i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
         group by p.id, p.name, p.sku, c.name, u.code) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('name', coalesce(c.name, 'Sem categoria'), 'quantity', sum(i.quantity), 'revenue', sum(i.total),
                 'cogs', sum(i.cost_total), 'cost_complete', bool_and(i.cost_known)) x
          from si i join public.products p on p.id = i.product_id left join public.categories c on c.id = p.category_id
         group by c.name) t), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', s.channel, 'sales', count(*), 'revenue', sum(s.total), 'cogs', sum(s.cost_total),
                 'cost_complete', bool_and(s.cost_complete), 'fee_pct', max(f.pct), 'fees', max(f.amount))
          x from sp s join fee f on f.channel = s.channel group by s.channel) t), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', coalesce(payment_method::text, 'other'), 'sales', count(*), 'revenue', sum(total),
                 'cogs', sum(cost_total), 'cost_complete', bool_and(cost_complete)) x
          from sp group by payment_method) t), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'value', v, 'count', n) order by v desc)
        from (select category, sum(amount) v, count(*) n from exp group by category) c), '[]'::jsonb),
    'losses', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'value', value, 'count', n) order by value desc) from loss), '[]'::jsonb),
    'pricing', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'unit', u.code,
                 'category', coalesce(c.name, 'Sem categoria'), 'sale_price', p.sale_price, 'recipe', p.stock_mode = 'recipe',
                 'cost', case when p.stock_mode = 'recipe' then rc.cost
                              else coalesce(nullif(b.avg_cost, 0), nullif(p.cost_price, 0)) end) x
          from public.products p
          join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
          left join public.stock_balances b on b.product_id = p.id
          left join lateral (
            select round(sum(ri.quantity * (1 + ri.loss_pct / 100) / r.yield_qty * coalesce(nullif(ib.avg_cost, 0), nullif(ing.cost_price, 0), 0)), 4) as cost
              from public.recipes r join public.recipe_items ri on ri.recipe_id = r.id
              join public.products ing on ing.id = ri.ingredient_id
              left join public.stock_balances ib on ib.product_id = ing.id
             where r.product_id = p.id) rc on p.stock_mode = 'recipe'
         where p.store_id = p_store and p.active and p.sale_price is not null and p.sale_price > 0
           and p.item_type in ('finished', 'resale')) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

-- ===================== supabase/migrations/20261013000031_commission_engine.sql =====================
-- =====================================================================
-- Comissões, etapa 2: políticas, classificação da venda, geração e reversão.
-- Rollback: supabase/rollback/20261013000031_rollback.sql
--
--   commission_policies     : política versionada (só cresce). representative_id
--                             preenchido = exceção daquele representante.
--   sale_commission_terms   : fixados quando a venda é criada (representante, tipo,
--                             percentual). Venda sem linha aqui não gera comissão,
--                             o que inclui todas as anteriores a esta migration.
--   commissions             : uma linha por recebimento e uma negativa por estorno.
--   commission_events       : histórico.
--
-- Base: (total − custo) × percentual, proporcional ao que foi recebido. A conta é
-- acumulada (devido até aqui − já gerado), então as parcelas somam o total exato.
-- =====================================================================

alter table public.sale_receipts add constraint sale_receipts_id_store_uq unique (id, store_id);

create table public.commission_policies (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  representative_id uuid,
  name text not null default 'Política padrão' check (length(trim(name)) between 1 and 80),
  first_purchase_rate numeric(5,2) not null default 15 check (first_purchase_rate between 0 and 100),
  recurring_rate numeric(5,2) not null default 8 check (recurring_rate between 0 and 100),
  reactivation_rate numeric(5,2) not null default 12 check (reactivation_rate between 0 and 100),
  inactive_days int not null default 90 check (inactive_days between 1 and 3650),
  commission_basis text not null default 'GROSS_PROFIT_RECEIVED' check (commission_basis = 'GROSS_PROFIT_RECEIVED'),
  enabled boolean not null default true,
  -- numa exceção: voltar a seguir a política da loja
  inherit boolean not null default false,
  effective_from timestamptz not null default now(),
  created_at timestamptz not null default clock_timestamp(),
  created_by uuid references public.profiles(id),
  unique (id, store_id),
  foreign key (representative_id, store_id) references public.representatives(id, store_id) on delete cascade,
  constraint commission_policies_inherit_rep check (not inherit or representative_id is not null)
);
create index commission_policies_lookup_idx on public.commission_policies(store_id, representative_id, effective_from desc);

create table public.sale_commission_terms (
  sale_id uuid primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  representative_id uuid not null,
  customer_id uuid not null references public.customers(id),
  policy_id uuid not null,
  commission_type text not null check (commission_type in ('FIRST_PURCHASE', 'RECURRING', 'REACTIVATION')),
  commission_rate numeric(5,2) not null,
  -- custo informado pelo admin quando a venda ficou com custo incompleto
  cost_override numeric(14,2) check (cost_override >= 0),
  cost_override_reason text,
  cost_override_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  foreign key (sale_id, store_id) references public.sales(id, store_id) on delete cascade,
  foreign key (representative_id, store_id) references public.representatives(id, store_id),
  foreign key (policy_id, store_id) references public.commission_policies(id, store_id)
);

create table public.commissions (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  representative_id uuid not null,
  customer_id uuid not null references public.customers(id),
  sale_id uuid not null,
  receipt_id uuid not null unique,
  policy_id uuid not null,
  reverses_commission_id uuid unique references public.commissions(id) on delete cascade,
  commission_type text not null check (commission_type in ('FIRST_PURCHASE', 'RECURRING', 'REACTIVATION')),
  commission_basis text not null default 'GROSS_PROFIT_RECEIVED',
  commission_rate numeric(5,2) not null,
  received_amount numeric(14,2) not null,
  gross_profit_amount numeric(14,2) not null,
  commission_amount numeric(14,2) not null,
  paid_amount numeric(14,2) not null default 0,
  status text not null default 'PENDING' check (status in ('PENDING', 'APPROVED', 'PAID', 'CANCELLED', 'REVERSED')),
  created_at timestamptz not null default now(),
  approved_at timestamptz,
  paid_at timestamptz,
  cancelled_at timestamptz,
  reversed_at timestamptz,
  created_by uuid references public.profiles(id),
  unique (id, store_id),
  foreign key (sale_id, store_id) references public.sales(id, store_id) on delete cascade,
  foreign key (receipt_id, store_id) references public.sale_receipts(id, store_id) on delete cascade,
  foreign key (representative_id, store_id) references public.representatives(id, store_id),
  foreign key (policy_id, store_id) references public.commission_policies(id, store_id)
);
create index commissions_store_idx on public.commissions(store_id, created_at desc);
create index commissions_rep_idx on public.commissions(representative_id, status);
create index commissions_sale_idx on public.commissions(sale_id);

create table public.commission_events (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  commission_id uuid not null,
  event_type text not null check (event_type in ('generated', 'approved', 'cancelled', 'paid', 'reversed', 'adjusted', 'debit')),
  previous_status text,
  new_status text,
  amount numeric(14,2),
  description text,
  performed_by uuid references public.profiles(id),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default clock_timestamp(),
  foreign key (commission_id, store_id) references public.commissions(id, store_id) on delete cascade
);
create index commission_events_commission_idx on public.commission_events(commission_id, created_at);

-- Só o administrador lê; ninguém escreve direto. O representante verá por funções rep_*.
do $$
declare t text;
begin
  foreach t in array array['commission_policies', 'sale_commission_terms', 'commissions', 'commission_events'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_store_admin(store_id))', t || '_select', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;

-- ---------- política padrão ----------
insert into public.commission_policies(store_id) select id from public.stores;

create or replace function public.tg_stores_commission_policy() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.commission_policies(store_id) values (new.id);
  return null;
end $$;
create trigger stores_commission_policy after insert on public.stores
  for each row execute function public.tg_stores_commission_policy();

-- Política em vigor na data: a exceção do representante, se houver; senão a da loja.
create or replace function public._commission_policy(p_store uuid, p_rep uuid, p_at timestamptz)
returns public.commission_policies language plpgsql stable security definer set search_path = public as $$
declare p public.commission_policies;
begin
  select * into p from public.commission_policies
   where store_id = p_store and representative_id = p_rep and effective_from <= p_at
   order by effective_from desc, created_at desc limit 1;
  if p.id is not null and not p.inherit then return p; end if;
  select * into p from public.commission_policies
   where store_id = p_store and representative_id is null and effective_from <= p_at
   order by effective_from desc, created_at desc limit 1;
  if p.id is null then  -- venda retroativa, anterior à primeira política
    select * into p from public.commission_policies
     where store_id = p_store and representative_id is null order by effective_from, created_at limit 1;
  end if;
  return p;
end $$;

-- ---------- termos da venda ----------
-- Adiado: na conversão de pedido o representante é ajustado depois do insert.
create or replace function public.tg_sales_commission_terms() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_s public.sales; p public.commission_policies; v_last timestamptz; v_tz text; v_type text;
begin
  select * into v_s from public.sales where id = new.id;
  if v_s.status <> 'confirmed' or v_s.customer_id is null or v_s.representative_id is null then return null; end if;
  p := public._commission_policy(v_s.store_id, v_s.representative_id, v_s.sold_at);
  if p.id is null or not p.enabled then return null; end if;

  -- duas primeiras vendas simultâneas do mesmo cliente: a segunda espera a primeira
  perform 1 from public.customers where id = v_s.customer_id for no key update;
  select timezone into v_tz from public.stores where id = v_s.store_id;
  -- compara por dia: o horário é o do início da transação, não o da gravação
  select max(sold_at) into v_last from public.sales
   where customer_id = v_s.customer_id and status = 'confirmed' and id <> v_s.id
     and (sold_at at time zone v_tz)::date <= (v_s.sold_at at time zone v_tz)::date;
  v_type := case
    when v_last is null then 'FIRST_PURCHASE'
    when (v_s.sold_at at time zone v_tz)::date - (v_last at time zone v_tz)::date >= p.inactive_days then 'REACTIVATION'
    else 'RECURRING' end;

  insert into public.sale_commission_terms(sale_id, store_id, representative_id, customer_id, policy_id, commission_type, commission_rate)
  values (v_s.id, v_s.store_id, v_s.representative_id, v_s.customer_id, p.id, v_type,
          case v_type when 'FIRST_PURCHASE' then p.first_purchase_rate when 'RECURRING' then p.recurring_rate else p.reactivation_rate end);
  return null;
end $$;
-- gatilhos adiados disparam em ordem de nome: este precisa vir antes de sales_auto_receipt
create constraint trigger sales_a_commission_terms after insert on public.sales
  deferrable initially deferred for each row execute function public.tg_sales_commission_terms();

-- ---------- geração e reversão ----------
create or replace function public._commission_event(c public.commissions, p_type text, p_previous text, p_description text default null)
returns void language sql security definer set search_path = public as $$
  insert into public.commission_events(store_id, commission_id, event_type, previous_status, new_status, amount, description, performed_by)
  values (c.store_id, c.id, p_type, p_previous, c.status, c.commission_amount, p_description, auth.uid()) $$;

-- Idempotente: um recebimento gera no máximo uma comissão.
create or replace function public._commission_generate(p_receipt uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  r public.sale_receipts; v_s public.sales; t public.sale_commission_terms; c public.commissions;
  v_cost numeric; v_profit numeric; v_cum numeric; v_done_profit numeric; v_done numeric; v_target_profit numeric;
begin
  select * into r from public.sale_receipts where id = p_receipt;
  if r.id is null or r.reverses_receipt_id is not null then return; end if;
  select * into v_s from public.sales where id = r.sale_id for update;
  select * into t from public.sale_commission_terms where sale_id = r.sale_id;
  if t.sale_id is null or v_s.status <> 'confirmed' or v_s.total <= 0 then return; end if;
  -- sem custo confiável não há lucro bruto: fica pendente para o admin
  if not v_s.cost_complete and t.cost_override is null then return; end if;
  if exists (select 1 from public.commissions where receipt_id = r.id)
     or exists (select 1 from public.sale_receipts where reverses_receipt_id = r.id) then return; end if;

  v_cost := coalesce(t.cost_override, v_s.cost_total);
  v_profit := greatest(v_s.total - v_cost, 0);
  select coalesce(sum(received_amount), 0), coalesce(sum(gross_profit_amount), 0), coalesce(sum(commission_amount), 0)
    into v_cum, v_done_profit, v_done from public.commissions where sale_id = v_s.id;
  v_cum := v_cum + r.amount;
  v_target_profit := round(v_profit * v_cum / v_s.total, 2);

  insert into public.commissions(store_id, representative_id, customer_id, sale_id, receipt_id, policy_id, commission_type,
    commission_rate, received_amount, gross_profit_amount, commission_amount, created_by)
  values (t.store_id, t.representative_id, t.customer_id, t.sale_id, r.id, t.policy_id, t.commission_type,
    t.commission_rate, r.amount, v_target_profit - v_done_profit,
    round(v_profit * t.commission_rate / 100 * v_cum / v_s.total, 2) - v_done, r.created_by)
  returning * into c;
  perform public._commission_event(c, 'generated', null);
end $$;

-- Estorno do recebimento: linha negativa idêntica. Se nada foi pago, o par se anula;
-- se já houve pagamento, o negativo fica aprovado, para descontar do próximo.
create or replace function public._commission_reverse(p_receipt uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r public.sale_receipts; o public.commissions; n public.commissions; v_previous text; v_debit boolean;
begin
  select * into r from public.sale_receipts where id = p_receipt;
  if r.reverses_receipt_id is null then return; end if;
  select * into o from public.commissions where receipt_id = r.reverses_receipt_id for update;
  if o.id is null or exists (select 1 from public.commissions where reverses_commission_id = o.id) then return; end if;
  v_debit := o.paid_amount > 0;

  insert into public.commissions(store_id, representative_id, customer_id, sale_id, receipt_id, policy_id, reverses_commission_id,
    commission_type, commission_rate, received_amount, gross_profit_amount, commission_amount, status, approved_at, reversed_at, created_by)
  values (o.store_id, o.representative_id, o.customer_id, o.sale_id, r.id, o.policy_id, o.id,
    o.commission_type, o.commission_rate, -o.received_amount, -o.gross_profit_amount, -o.commission_amount,
    case when v_debit then 'APPROVED' else 'REVERSED' end,
    case when v_debit then now() end, case when v_debit then null else now() end, r.created_by)
  returning * into n;
  perform public._commission_event(n, case when v_debit then 'debit' else 'reversed' end, null, r.notes);

  if not v_debit then
    v_previous := o.status;
    update public.commissions set status = 'REVERSED', reversed_at = now() where id = o.id returning * into o;
    perform public._commission_event(o, 'reversed', v_previous, r.notes);
  end if;
end $$;

create or replace function public.tg_sale_receipts_commission() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.reverses_receipt_id is null then perform public._commission_generate(new.id);
  else perform public._commission_reverse(new.id);
  end if;
  return null;
end $$;
create trigger sale_receipts_commission after insert on public.sale_receipts
  for each row execute function public.tg_sale_receipts_commission();

-- ---------- administração ----------
create or replace function public.admin_save_commission_policy(p_store uuid, p_data jsonb, p_representative uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_inherit boolean; v_from timestamptz; p public.commission_policies;
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not exists (select 1 from public.representatives where id = p_representative and store_id = p_store) then
    raise exception 'Representante não encontrado.' using errcode = 'P0002';
  end if;
  v_inherit := coalesce((p_data->>'inherit')::boolean, false) and p_representative is not null;
  v_from := coalesce(nullif(p_data->>'effective_from', '')::timestamptz, now());
  if v_from < now() - interval '1 minute' then
    raise exception 'A vigência não pode começar no passado.' using errcode = '22023';
  end if;
  -- o que não vier mantém o valor em vigor
  p := public._commission_policy(p_store, p_representative, v_from);
  begin
    insert into public.commission_policies(store_id, representative_id, name, first_purchase_rate, recurring_rate,
      reactivation_rate, inactive_days, enabled, inherit, effective_from, created_by)
    values (p_store, p_representative,
      coalesce(nullif(trim(p_data->>'name'), ''), case when p_representative is null then 'Política padrão' else 'Exceção do representante' end),
      coalesce((p_data->>'first_purchase_rate')::numeric, p.first_purchase_rate),
      coalesce((p_data->>'recurring_rate')::numeric, p.recurring_rate),
      coalesce((p_data->>'reactivation_rate')::numeric, p.reactivation_rate),
      coalesce((p_data->>'inactive_days')::int, p.inactive_days),
      coalesce((p_data->>'enabled')::boolean, p.enabled),
      v_inherit, v_from, auth.uid())
    returning id into v_id;
  exception when check_violation or numeric_value_out_of_range then
    raise exception 'Confira os valores: percentuais de 0 a 100 e inatividade de 1 a 3650 dias.' using errcode = '22023';
  end;
  perform public._audit(p_store, 'commission_policy_saved', 'commission_policies', v_id,
    p_data || jsonb_build_object('representative_id', p_representative));
  return v_id;
end $$;

-- Recebimentos que deveriam ter comissão e não têm (venda com custo incompleto).
create or replace function public.admin_list_commission_pending(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return coalesce((select jsonb_agg(x order by x->>'sold_at') from (
    select jsonb_build_object('sale_id', s.id, 'number', s.number, 'sold_at', s.sold_at, 'total', s.total,
             'known_cost', s.cost_total, 'customer_name', c.name, 'representative_name', p.name, 'pending_amount', sum(r.amount)) x
      from public.sale_commission_terms t
      join public.sales s on s.id = t.sale_id and s.status = 'confirmed'
      join public.customers c on c.id = t.customer_id
      join public.representatives p on p.id = t.representative_id
      cross join lateral public._open_receipts(s.id) r
     where t.store_id = p_store and not exists (select 1 from public.commissions m where m.receipt_id = r.id)
     group by s.id, c.name, p.name) q), '[]'::jsonb);
end $$;

-- Informa o custo de uma venda com custo incompleto (se preciso) e gera o que faltava.
create or replace function public.admin_reprocess_commission(p_store uuid, p_sale uuid, p_cost numeric default null, p_reason text default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_s public.sales; t public.sale_commission_terms; r public.sale_receipts; v_before int; v_after int;
begin
  perform public._require_role(p_store, true);
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  select * into t from public.sale_commission_terms where sale_id = p_sale and store_id = p_store;
  if v_s.id is null or t.sale_id is null then raise exception 'Venda sem comissão a calcular.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'A venda está cancelada.' using errcode = 'P0001'; end if;
  if p_cost is not null then
    if v_s.cost_complete then raise exception 'O custo desta venda já está completo.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.commissions where sale_id = v_s.id) then
      raise exception 'Já há comissão calculada com o custo informado antes.' using errcode = 'P0001';
    end if;
    if p_cost < v_s.cost_total then raise exception 'O custo não pode ser menor que o já apurado.' using errcode = '22023'; end if;
    if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe a justificativa.' using errcode = '22023'; end if;
    update public.sale_commission_terms set cost_override = round(p_cost, 2), cost_override_reason = trim(p_reason), cost_override_by = auth.uid()
     where sale_id = v_s.id;
    perform public._audit(p_store, 'commission_cost_informed', 'sales', v_s.id,
      jsonb_build_object('number', v_s.number, 'cost', p_cost, 'reason', p_reason));
  end if;
  select count(*) into v_before from public.commissions where sale_id = v_s.id;
  for r in select * from public._open_receipts(v_s.id) loop perform public._commission_generate(r.id); end loop;
  select count(*) into v_after from public.commissions where sale_id = v_s.id;
  return v_after - v_before;
end $$;

revoke all on function public.tg_stores_commission_policy(), public._commission_policy(uuid, uuid, timestamptz),
  public.tg_sales_commission_terms(), public._commission_event(public.commissions, text, text, text),
  public._commission_generate(uuid), public._commission_reverse(uuid), public.tg_sale_receipts_commission()
  from public, anon, authenticated;
revoke all on function public.admin_save_commission_policy(uuid, jsonb, uuid), public.admin_list_commission_pending(uuid),
  public.admin_reprocess_commission(uuid, uuid, numeric, text) from public, anon;
grant execute on function public.admin_save_commission_policy(uuid, jsonb, uuid), public.admin_list_commission_pending(uuid),
  public.admin_reprocess_commission(uuid, uuid, numeric, text) to authenticated;

-- ===================== supabase/migrations/20261013000032_sale_returns.sql =====================
-- =====================================================================
-- Comissões, etapa 3: devolução parcial.
-- Rollback: supabase/rollback/20261013000032_rollback.sql
--
--   sale_returns / sale_return_items : o que voltou. A venda original não muda;
--   sales.returned_amount            : valor devolvido, abate o que o cliente deve;
--   sales.returned_cost              : custo que voltou ao estoque.
-- O que já foi recebido além do novo total vira reembolso (recebimento negativo).
-- A comissão da venda é recalculada e a diferença entra como linha de ajuste.
-- =====================================================================
alter table public.sales add column returned_amount numeric(14,2) not null default 0,
                         add column returned_cost numeric(14,2) not null default 0;

create table public.sale_returns (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  sale_id uuid not null,
  returned_at timestamptz not null default now(),
  reason text not null,
  restocked boolean not null,
  total_amount numeric(14,2) not null check (total_amount >= 0),
  cost_amount numeric(14,2) not null check (cost_amount >= 0),
  restocked_cost numeric(14,2) not null default 0,
  refund_amount numeric(14,2) not null default 0,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  unique (id, store_id),
  foreign key (sale_id, store_id) references public.sales(id, store_id) on delete cascade
);
create index sale_returns_sale_idx on public.sale_returns(sale_id);
create index sale_returns_store_date_idx on public.sale_returns(store_id, returned_at);

create table public.sale_return_items (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  return_id uuid not null,
  sale_item_id uuid not null references public.sale_items(id) on delete cascade,
  quantity numeric(14,3) not null check (quantity > 0),
  amount numeric(14,2) not null check (amount >= 0),
  cost numeric(14,2) not null check (cost >= 0),
  restocked boolean not null,
  foreign key (return_id, store_id) references public.sale_returns(id, store_id) on delete cascade
);
create index sale_return_items_item_idx on public.sale_return_items(sale_item_id);

do $$
declare t text;
begin
  foreach t in array array['sale_returns', 'sale_return_items'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_store_member(store_id))', t || '_select', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;

-- recebimento negativo: estorno de uma parcela OU reembolso de uma devolução
alter table public.sale_receipts add column return_id uuid,
  add constraint sale_receipts_return_fk foreign key (return_id, store_id) references public.sale_returns(id, store_id) on delete cascade,
  drop constraint sale_receipts_sign,
  add constraint sale_receipts_sign check (
    (amount > 0 and reverses_receipt_id is null and return_id is null)
    or (amount < 0 and (reverses_receipt_id is null) <> (return_id is null)));

-- linha de ajuste de comissão: não vem de um recebimento
alter table public.commissions alter column receipt_id drop not null,
  add column return_id uuid,
  add constraint commissions_return_fk foreign key (return_id, store_id) references public.sale_returns(id, store_id) on delete cascade;

-- Com devolução registrada, cancelar a venda devolveria o estoque duas vezes.
create or replace function public.tg_sales_block_cancel_returned() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.status = 'cancelled' and old.status <> 'cancelled' and old.returned_amount + old.returned_cost > 0
     or new.status = 'cancelled' and old.status <> 'cancelled' and exists (select 1 from public.sale_returns where sale_id = old.id) then
    raise exception 'Esta venda tem devolução. Devolva os itens restantes em vez de cancelar.' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger sales_block_cancel_returned before update of status on public.sales
  for each row execute function public.tg_sales_block_cancel_returned();

create or replace function public._returned_cost(s public.sales, p_override numeric) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_override is null then coalesce((select sum(cost_amount) from public.sale_returns where sale_id = s.id), 0)
              when s.total > 0 then round(p_override * s.returned_amount / s.total, 2) else 0 end $$;

-- Leva a comissão da venda ao valor devido hoje, numa linha de diferença.
create or replace function public._commission_rebalance(p_sale uuid, p_return uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_s public.sales; t public.sale_commission_terms; c public.commissions;
  v_total numeric; v_profit numeric; v_share numeric; v_received numeric; v_done_profit numeric; v_done numeric;
  v_profit_diff numeric; v_diff numeric; v_settled boolean;
begin
  select * into v_s from public.sales where id = p_sale for update;
  select * into t from public.sale_commission_terms where sale_id = p_sale;
  if t.sale_id is null or not exists (select 1 from public.commissions where sale_id = p_sale) then return; end if;

  v_total := v_s.total - v_s.returned_amount;
  v_profit := greatest(v_total - (coalesce(t.cost_override, v_s.cost_total) - public._returned_cost(v_s, t.cost_override)), 0);
  v_share := case when v_total > 0 then v_s.received_amount / v_total else 0 end;
  select coalesce(sum(received_amount), 0), coalesce(sum(gross_profit_amount), 0), coalesce(sum(commission_amount), 0),
         coalesce(bool_or(paid_amount > 0 or status in ('APPROVED', 'PAID')), false)
    into v_received, v_done_profit, v_done, v_settled from public.commissions where sale_id = p_sale;
  v_profit_diff := round(v_profit * v_share, 2) - v_done_profit;
  v_diff := round(v_profit * t.commission_rate / 100 * v_share, 2) - v_done;
  if v_diff = 0 and v_profit_diff = 0 and v_s.received_amount = v_received then return; end if;

  insert into public.commissions(store_id, representative_id, customer_id, sale_id, policy_id, return_id, commission_type,
    commission_rate, received_amount, gross_profit_amount, commission_amount, status, approved_at, created_by)
  values (t.store_id, t.representative_id, t.customer_id, t.sale_id, t.policy_id, p_return, t.commission_type,
    t.commission_rate, v_s.received_amount - v_received, v_profit_diff, v_diff,
    case when v_settled then 'APPROVED' else 'PENDING' end, case when v_settled then now() end, auth.uid())
  returning * into c;
  perform public._commission_event(c, 'adjusted', null, p_note);
end $$;

create or replace function public.admin_register_return(
  p_store uuid, p_sale uuid, p_items jsonb, p_reason text, p_restock boolean default true, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_s public.sales; v_item jsonb; i public.sale_items; v_prod public.products;
  v_return uuid := gen_random_uuid(); v_op uuid := gen_random_uuid(); v_qty numeric; v_done_qty numeric; v_done_amount numeric; v_done_cost numeric;
  v_amount numeric; v_cost numeric; v_total numeric := 0; v_cost_total numeric := 0; v_restocked numeric := 0; v_back boolean;
  v_refund numeric; v_all boolean; v_expiry date; v_lot text;
begin
  perform public._require_role(p_store, true);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe o motivo da devolução.' using errcode = '22023'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Informe o que foi devolvido.' using errcode = '22023';
  end if;
  if (select count(distinct x->>'sale_item_id') from jsonb_array_elements(p_items) x) <> jsonb_array_length(p_items) then
    raise exception 'Item repetido na devolução.' using errcode = '22023';
  end if;
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'A venda está cancelada.' using errcode = 'P0001'; end if;

  insert into public.sale_returns(id, store_id, sale_id, reason, restocked, total_amount, cost_amount, created_by)
  values (v_return, p_store, v_s.id, trim(p_reason), p_restock, 0, 0, auth.uid());
  perform public._lock_balances(p_store, array(select product_id from public.stock_movements where sale_id = v_s.id));

  for v_item in select * from jsonb_array_elements(p_items) loop
    select * into i from public.sale_items where id = (v_item->>'sale_item_id')::uuid and sale_id = v_s.id;
    if i.id is null then raise exception 'Item não pertence a esta venda.' using errcode = '22023'; end if;
    select * into v_prod from public.products where id = i.product_id;
    v_qty := (v_item->>'quantity')::numeric;
    select coalesce(sum(quantity), 0), coalesce(sum(amount), 0), coalesce(sum(cost), 0)
      into v_done_qty, v_done_amount, v_done_cost from public.sale_return_items where sale_item_id = i.id;
    if v_qty is null or v_qty <= 0 or v_qty > i.quantity - v_done_qty then
      raise exception 'Quantidade inválida para "%": restam %.', v_prod.name, public._fmt_qty(i.quantity - v_done_qty) using errcode = '22023';
    end if;
    -- o desconto da venda é rateado entre os itens
    v_amount := case when v_s.subtotal > 0 then round(i.total * v_qty / i.quantity * v_s.total / v_s.subtotal, 2) else 0 end;
    v_cost := case when v_qty = i.quantity - v_done_qty then i.cost_total - v_done_cost else round(i.cost_total * v_qty / i.quantity, 2) end;
    -- produto de ficha técnica já foi preparado: não volta aos insumos
    v_back := p_restock and v_prod.stock_mode <> 'recipe';
    insert into public.sale_return_items(store_id, return_id, sale_item_id, quantity, amount, cost, restocked)
    values (p_store, v_return, i.id, v_qty, v_amount, v_cost, v_back);
    if v_back then
      select l.expiry_date, l.lot_code into v_expiry, v_lot
        from public.stock_movements m join public.stock_movement_lots a on a.movement_id = m.id join public.stock_lots l on l.id = a.lot_id
       where m.sale_item_id = i.id and m.direction = 'out' order by l.expiry_date nulls last limit 1;
      perform public._apply_movement(p_store, i.product_id, 'in', 'return_in', v_qty, v_op,
        p_unit_cost => round(i.cost_total / i.quantity, 4), p_sale_id => v_s.id, p_sale_item_id => i.id,
        p_expiry => v_expiry, p_lot_code => v_lot, p_document_ref => 'Venda #' || v_s.number, p_notes => 'Devolução: ' || trim(p_reason));
      v_restocked := v_restocked + v_cost;
    end if;
    v_total := v_total + v_amount;
    v_cost_total := v_cost_total + v_cost;
  end loop;

  -- devolvendo o que faltava, o valor fecha exatamente com o total da venda
  v_all := not exists (select 1 from public.sale_items si where si.sale_id = v_s.id
     and si.quantity > coalesce((select sum(quantity) from public.sale_return_items where sale_item_id = si.id), 0));
  if v_all then v_total := v_s.total - v_s.returned_amount; end if;
  v_total := least(v_total, v_s.total - v_s.returned_amount);
  v_refund := greatest(v_s.received_amount - (v_s.total - v_s.returned_amount - v_total), 0);

  update public.sale_returns set total_amount = v_total, cost_amount = v_cost_total, restocked_cost = v_restocked, refund_amount = v_refund
   where id = v_return;
  update public.sales set returned_amount = returned_amount + v_total, returned_cost = returned_cost + v_restocked where id = v_s.id
    returning * into v_s;
  if v_refund > 0 then
    insert into public.sale_receipts(store_id, sale_id, amount, payment_method, notes, return_id, created_by)
    values (p_store, v_s.id, -v_refund, v_s.payment_method, 'Devolução: ' || trim(p_reason), v_return, auth.uid());
  elsif v_s.due_date is not null and v_s.received_amount >= v_s.total - v_s.returned_amount then
    update public.sales set paid_at = coalesce(paid_at, now()), paid_by = coalesce(paid_by, auth.uid()) where id = v_s.id;
  end if;
  perform public._commission_rebalance(v_s.id, v_return, 'Devolução: ' || trim(p_reason));
  perform public._audit(p_store, 'sale_return', 'sales', v_s.id,
    jsonb_build_object('number', v_s.number, 'amount', v_total, 'refund', v_refund, 'reason', p_reason));
  return public._idem_end(p_store, p_request_id, 'register_return',
    jsonb_build_object('return_id', v_return, 'amount', v_total, 'refund', v_refund));
end $$;

revoke all on function public.tg_sales_block_cancel_returned(), public._returned_cost(public.sales, numeric),
  public._commission_rebalance(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.admin_register_return(uuid, uuid, jsonb, text, boolean, uuid) from public, anon;
grant execute on function public.admin_register_return(uuid, uuid, jsonb, text, boolean, uuid) to authenticated;

-- ---------- o que muda nas funções e leituras anteriores ----------
create or replace function public.tg_sale_receipts_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_s public.sales; v_sum numeric;
begin
  select * into v_s from public.sales where id = new.sale_id for update;
  select coalesce(sum(amount), 0) into v_sum from public.sale_receipts where sale_id = new.sale_id;
  if v_s.status = 'confirmed' and (v_sum < 0 or v_sum > v_s.total - v_s.returned_amount) then
    raise exception 'O recebimento passa do saldo da venda.' using errcode = '22023';
  end if;
  update public.sales set received_amount = v_sum,
         paid_at = case when v_s.status <> 'confirmed' or v_s.due_date is null then v_s.paid_at
                        when v_sum >= v_s.total - v_s.returned_amount then coalesce(v_s.paid_at, new.received_at) end,
         paid_by = case when v_s.status <> 'confirmed' or v_s.due_date is null then v_s.paid_by
                        when v_sum >= v_s.total - v_s.returned_amount then coalesce(v_s.paid_by, new.created_by) end
   where id = v_s.id;
  return new;
end $$;

create or replace function public._open_receipts(p_sale uuid) returns setof public.sale_receipts
language sql stable security definer set search_path = public as $$
  select r.* from public.sale_receipts r
   where r.sale_id = p_sale and r.reverses_receipt_id is null and r.amount > 0
     and not exists (select 1 from public.sale_receipts x where x.reverses_receipt_id = r.id)
   order by r.created_at, r.id $$;

create or replace function public.register_sale_receipt(
  p_store uuid, p_sale uuid, p_amount numeric, p_received_date date default null,
  p_payment_method text default null, p_notes text default null, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_prev jsonb; v_s public.sales; v_id uuid; v_tz text; v_today date; v_at timestamptz := now(); v_amount numeric(14,2);
begin
  perform public._require_role(p_store);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'Venda cancelada não pode ser marcada como recebida.' using errcode = 'P0001'; end if;
  v_amount := round(p_amount, 2);
  if v_amount is null or v_amount <= 0 then raise exception 'Informe um valor maior que zero.' using errcode = '22023'; end if;
  if v_amount > v_s.total - v_s.returned_amount - v_s.received_amount then
    raise exception 'O recebimento passa do saldo da venda.' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  v_today := (now() at time zone v_tz)::date;
  if p_received_date is not null and p_received_date <> v_today then
    if p_received_date > v_today then raise exception 'A data do recebimento não pode estar no futuro.' using errcode = '22023'; end if;
    if p_received_date < (v_s.sold_at at time zone v_tz)::date then
      raise exception 'A data do recebimento não pode ser anterior à venda.' using errcode = '22023';
    end if;
    v_at := (p_received_date + time '12:00') at time zone v_tz;
  end if;
  insert into public.sale_receipts(store_id, sale_id, amount, received_at, payment_method, notes, created_by)
  values (p_store, v_s.id, v_amount, v_at, coalesce(nullif(p_payment_method, '')::public.payment_method, v_s.payment_method),
          nullif(trim(coalesce(p_notes, '')), ''), auth.uid())
  returning id into v_id;
  perform public._audit(p_store, 'sale_receipt', 'sales', v_s.id,
    jsonb_build_object('number', v_s.number, 'receipt_id', v_id, 'amount', v_amount));
  return public._idem_end(p_store, p_request_id, 'register_sale_receipt', jsonb_build_object('receipt_id', v_id));
end $$;

create or replace function public.mark_sale_paid(p_store uuid, p_sale uuid, p_paid boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_s public.sales; r public.sale_receipts;
begin
  perform public._require_role(p_store, not p_paid);
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  if v_s.id is null then raise exception 'Venda não encontrada.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'Venda cancelada não pode ser marcada como recebida.' using errcode = 'P0001'; end if;
  if v_s.due_date is null then raise exception 'Esta venda não tem vencimento a receber.' using errcode = 'P0001'; end if;
  if p_paid then
    if v_s.received_amount < v_s.total - v_s.returned_amount then
      perform public.register_sale_receipt(p_store, v_s.id, v_s.total - v_s.returned_amount - v_s.received_amount);
    end if;
  else
    for r in select * from public._open_receipts(v_s.id) loop
      perform public.reverse_sale_receipt(p_store, r.id, 'Recebimento desfeito');
    end loop;
  end if;
  return jsonb_build_object('sale_id', v_s.id, 'paid', p_paid);
end $$;

create or replace function public.get_financials(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_from timestamptz; v_to timestamptz; v_today date; v_res jsonb; v_fees jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Período inválido.' using errcode = '22023';
  end if;
  if p_to - p_from > 731 then
    raise exception 'O período máximo é de 2 anos.' using errcode = '22023';
  end if;
  select timezone, channel_fees into v_tz, v_fees from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  with sp as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ),
  si as (
    select i.*, s.channel, s.payment_method
      from public.sale_items i join sp s on s.id = i.sale_id
  ),
  loss as (
    select m.reason, sum(case when m.direction = 'out' then m.total_cost else -m.total_cost end) as value, count(*) as n
      from public.stock_movements m
     where m.store_id = p_store and m.occurred_at >= v_from and m.occurred_at < v_to
       and m.reason in ('loss', 'expired', 'damage', 'internal_use', 'inventory_adjustment')
       and m.reversed_by_movement_id is null and m.reverses_movement_id is null
     group by m.reason
  ),
  pur as (
    select * from public.purchases
     where store_id = p_store and status = 'received' and received_date between p_from and p_to
  ),
  days as (select generate_series(p_from, p_to, interval '1 day')::date as day),
  fee as (
    select channel, sum(total) as revenue,
           coalesce(nullif(v_fees->>channel, '')::numeric, 0) as pct,
           round(sum(total) * coalesce(nullif(v_fees->>channel, '')::numeric, 0) / 100, 2) as amount
      from sp group by channel
  ),
  exp as (
    select e.category, e.recurrence, e.amount, (e.expense_date + n * interval '1 month')::date as occ
      from public.expenses e
     cross join lateral generate_series(0, case when e.recurrence = 'monthly' then greatest((p_to - e.expense_date) / 28 + 1, 0) else 0 end) n
     where e.store_id = p_store
       and (e.expense_date + n * interval '1 month')::date between greatest(p_from, e.expense_date) and p_to
       and (e.ends_on is null or (e.expense_date + n * interval '1 month')::date <= e.ends_on)
  ),
  recv as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and due_date is not null and paid_at is null
  )
  , ret as (
    select coalesce(sum(r.total_amount), 0) as amount, coalesce(sum(r.restocked_cost), 0) as cost
      from public.sale_returns r join public.sales s on s.id = r.sale_id and s.status = 'confirmed'
     where r.store_id = p_store and r.returned_at >= v_from and r.returned_at < v_to
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'sales_count', (select count(*) from sp),
      'gross_revenue', (select coalesce(sum(subtotal), 0) from sp),
      'discounts', (select coalesce(sum(discount), 0) from sp),
      'revenue', (select coalesce(sum(total), 0) from sp) - (select amount from ret),
      'returns', (select amount from ret),
      'cogs', (select coalesce(sum(cost_total), 0) from sp) - (select cost from ret),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sp),
      'sales_missing_cost', (select count(*) from sp where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sp),
      'items_sold', (select coalesce(sum(quantity), 0) from si),
      'losses', (select coalesce(sum(value) filter (where reason in ('loss', 'expired', 'damage', 'inventory_adjustment')), 0) from loss),
      'internal_use', (select coalesce(sum(value) filter (where reason = 'internal_use'), 0) from loss),
      'channel_fees', (select coalesce(sum(amount), 0) from fee),
      'expenses_total', (select coalesce(sum(amount), 0) from exp),
      'expenses_recurring', (select coalesce(sum(amount) filter (where recurrence = 'monthly'), 0) from exp),
      'expenses_oneoff', (select coalesce(sum(amount) filter (where recurrence = 'none'), 0) from exp),
      'purchases_count', (select count(*) from pur),
      'purchases_total', (select coalesce(sum(total), 0) from pur),
      'purchases_freight', (select coalesce(sum(freight), 0) from pur),
      'purchases_discounts', (select coalesce(sum(discount), 0) from pur),
      'received_in_period', (select coalesce(sum(r.amount), 0) from public.sale_receipts r
                               join public.sales s on s.id = r.sale_id and s.status = 'confirmed'
                              where r.store_id = p_store and r.received_at >= v_from and r.received_at < v_to),
      'receivable_open', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv),
      'receivable_overdue', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv where due_date < v_today),
      'receivable_due_7d', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv where due_date between v_today and v_today + 7),
      'receivable_count', (select count(*) from recv),
      'stock_value', (select coalesce(sum(b.quantity * b.avg_cost), 0) from public.stock_balances b
                        join public.products p on p.id = b.product_id
                       where b.store_id = p_store and p.active and b.quantity > 0)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', d.day, 'sales', coalesce(sl.cnt, 0), 'revenue', coalesce(sl.revenue, 0), 'cogs', coalesce(sl.cogs, 0),
        'purchases', coalesce(pu.total, 0)) order by d.day)
      from days d
      left join (select (sold_at at time zone v_tz)::date as day, count(*) cnt, sum(total) revenue, sum(cost_total) cogs
                   from sp group by 1) sl on sl.day = d.day
      left join (select received_date as day, sum(total) total from pur group by 1) pu on pu.day = d.day), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'category', coalesce(c.name, 'Sem categoria'),
                 'unit', u.code, 'quantity', sum(i.quantity), 'revenue', sum(i.total), 'cogs', sum(i.cost_total),
                 'cost_complete', bool_and(i.cost_known), 'sales', count(distinct i.sale_id)) x
          from si i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
         group by p.id, p.name, p.sku, c.name, u.code) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('name', coalesce(c.name, 'Sem categoria'), 'quantity', sum(i.quantity), 'revenue', sum(i.total),
                 'cogs', sum(i.cost_total), 'cost_complete', bool_and(i.cost_known)) x
          from si i join public.products p on p.id = i.product_id left join public.categories c on c.id = p.category_id
         group by c.name) t), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', s.channel, 'sales', count(*), 'revenue', sum(s.total), 'cogs', sum(s.cost_total),
                 'cost_complete', bool_and(s.cost_complete), 'fee_pct', max(f.pct), 'fees', max(f.amount))
          x from sp s join fee f on f.channel = s.channel group by s.channel) t), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', coalesce(payment_method::text, 'other'), 'sales', count(*), 'revenue', sum(total),
                 'cogs', sum(cost_total), 'cost_complete', bool_and(cost_complete)) x
          from sp group by payment_method) t), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'value', v, 'count', n) order by v desc)
        from (select category, sum(amount) v, count(*) n from exp group by category) c), '[]'::jsonb),
    'losses', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'value', value, 'count', n) order by value desc) from loss), '[]'::jsonb),
    'pricing', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'unit', u.code,
                 'category', coalesce(c.name, 'Sem categoria'), 'sale_price', p.sale_price, 'recipe', p.stock_mode = 'recipe',
                 'cost', case when p.stock_mode = 'recipe' then rc.cost
                              else coalesce(nullif(b.avg_cost, 0), nullif(p.cost_price, 0)) end) x
          from public.products p
          join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
          left join public.stock_balances b on b.product_id = p.id
          left join lateral (
            select round(sum(ri.quantity * (1 + ri.loss_pct / 100) / r.yield_qty * coalesce(nullif(ib.avg_cost, 0), nullif(ing.cost_price, 0), 0)), 4) as cost
              from public.recipes r join public.recipe_items ri on ri.recipe_id = r.id
              join public.products ing on ing.id = ri.ingredient_id
              left join public.stock_balances ib on ib.product_id = ing.id
             where r.product_id = p.id) rc on p.stock_mode = 'recipe'
         where p.store_id = p_store and p.active and p.sale_price is not null and p.sale_price > 0
           and p.item_type in ('finished', 'resale')) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

create or replace function public.tg_sale_receipts_commission() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.return_id is not null then return null; end if;  -- reembolso: a devolução ajusta a comissão
  if new.reverses_receipt_id is null then perform public._commission_generate(new.id);
  else
    perform public._commission_reverse(new.id);
    -- com devolução, o estorno exato da parcela pode deixar diferença
    if exists (select 1 from public.sale_returns where sale_id = new.sale_id) then
      perform public._commission_rebalance(new.sale_id, null, new.notes);
    end if;
  end if;
  return null;
end $$;

create or replace function public._commission_generate(p_receipt uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  r public.sale_receipts; v_s public.sales; t public.sale_commission_terms; c public.commissions;
  v_cost numeric; v_profit numeric; v_cum numeric; v_done_profit numeric; v_done numeric; v_target_profit numeric; v_total numeric;
begin
  select * into r from public.sale_receipts where id = p_receipt;
  if r.id is null or r.reverses_receipt_id is not null then return; end if;
  select * into v_s from public.sales where id = r.sale_id for update;
  select * into t from public.sale_commission_terms where sale_id = r.sale_id;
  if t.sale_id is null or v_s.status <> 'confirmed' or v_s.total - v_s.returned_amount <= 0 then return; end if;
  -- sem custo confiável não há lucro bruto: fica pendente para o admin
  if not v_s.cost_complete and t.cost_override is null then return; end if;
  if exists (select 1 from public.commissions where receipt_id = r.id)
     or exists (select 1 from public.sale_receipts where reverses_receipt_id = r.id) then return; end if;

  v_cost := coalesce(t.cost_override, v_s.cost_total);
  v_total := v_s.total - v_s.returned_amount;
  v_profit := greatest(v_total - (v_cost - public._returned_cost(v_s, t.cost_override)), 0);
  select coalesce(sum(received_amount), 0), coalesce(sum(gross_profit_amount), 0), coalesce(sum(commission_amount), 0)
    into v_cum, v_done_profit, v_done from public.commissions where sale_id = v_s.id;
  v_cum := v_cum + r.amount;
  v_target_profit := round(v_profit * v_cum / v_total, 2);

  insert into public.commissions(store_id, representative_id, customer_id, sale_id, receipt_id, policy_id, commission_type,
    commission_rate, received_amount, gross_profit_amount, commission_amount, created_by)
  values (t.store_id, t.representative_id, t.customer_id, t.sale_id, r.id, t.policy_id, t.commission_type,
    t.commission_rate, r.amount, v_target_profit - v_done_profit,
    round(v_profit * t.commission_rate / 100 * v_cum / v_total, 2) - v_done, r.created_by)
  returning * into c;
  perform public._commission_event(c, 'generated', null);
end $$;

create or replace function public.admin_reprocess_commission(p_store uuid, p_sale uuid, p_cost numeric default null, p_reason text default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_s public.sales; t public.sale_commission_terms; r public.sale_receipts; v_before int; v_after int;
begin
  perform public._require_role(p_store, true);
  select * into v_s from public.sales where id = p_sale and store_id = p_store for update;
  select * into t from public.sale_commission_terms where sale_id = p_sale and store_id = p_store;
  if v_s.id is null or t.sale_id is null then raise exception 'Venda sem comissão a calcular.' using errcode = 'P0002'; end if;
  if v_s.status <> 'confirmed' then raise exception 'A venda está cancelada.' using errcode = 'P0001'; end if;
  if p_cost is not null then
    if v_s.cost_complete then raise exception 'O custo desta venda já está completo.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.commissions where sale_id = v_s.id) then
      raise exception 'Já há comissão calculada com o custo informado antes.' using errcode = 'P0001';
    end if;
    if p_cost < v_s.cost_total then raise exception 'O custo não pode ser menor que o já apurado.' using errcode = '22023'; end if;
    if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe a justificativa.' using errcode = '22023'; end if;
    update public.sale_commission_terms set cost_override = round(p_cost, 2), cost_override_reason = trim(p_reason), cost_override_by = auth.uid()
     where sale_id = v_s.id;
    perform public._audit(p_store, 'commission_cost_informed', 'sales', v_s.id,
      jsonb_build_object('number', v_s.number, 'cost', p_cost, 'reason', p_reason));
  end if;
  select count(*) into v_before from public.commissions where sale_id = v_s.id;
  for r in select * from public._open_receipts(v_s.id) loop perform public._commission_generate(r.id); end loop;
  if exists (select 1 from public.sale_returns where sale_id = v_s.id) then
    perform public._commission_rebalance(v_s.id, null, 'Reprocessamento');
  end if;
  select count(*) into v_after from public.commissions where sale_id = v_s.id;
  return v_after - v_before;
end $$;

create or replace view public.v_receivables with (security_invoker = true) as
select s.id as sale_id, s.store_id, s.number, s.sold_at, s.total, s.due_date,
       s.customer_id, c.code as customer_code, c.name as customer_name, c.trade_name as customer_trade_name,
  s.received_amount, (s.total - s.returned_amount - s.received_amount)::numeric(14,2) as open_amount
  from public.sales s join public.customers c on c.id = s.customer_id
 where s.status = 'confirmed' and s.paid_at is null and s.due_date is not null;

create or replace view public.v_customer_summary with (security_invoker = true) as
select c.*,
  coalesce(s.orders_count, 0) as orders_count,
  coalesce(s.total_spent, 0) as total_spent,
  case when coalesce(s.orders_count, 0) > 0 then round(s.total_spent / s.orders_count, 2) else 0 end as avg_ticket,
  s.last_order_at,
  coalesce(s.open_amount, 0) as open_amount,
  coalesce(s.overdue_amount, 0) as overdue_amount,
  s.next_due_date
from public.customers c
left join (
  select customer_id, count(*) as orders_count, sum(total - returned_amount) as total_spent, max(sold_at) as last_order_at,
         sum(total - returned_amount - received_amount) filter (where due_date is not null and paid_at is null) as open_amount,
         sum(total - returned_amount - received_amount) filter (where due_date is not null and paid_at is null
                             and due_date < (now() at time zone 'America/Sao_Paulo')::date) as overdue_amount,
         min(due_date) filter (where due_date is not null and paid_at is null) as next_due_date
    from public.sales where status = 'confirmed' and customer_id is not null group by customer_id
) s on s.customer_id = c.id;

-- ===================== supabase/migrations/20261013000033_commission_admin.sql =====================
-- =====================================================================
-- Comissões, etapa 4: aprovação, cancelamento, pagamentos e consultas do admin.
-- Rollback: supabase/rollback/20261013000033_rollback.sql
--
-- Saldo a pagar = soma de (comissão − pago) das linhas aprovadas, inclusive as
-- negativas (débitos de estorno ou devolução), que são descontadas primeiro.
-- =====================================================================

-- cancelar é por venda: o que vier depois (parcelas, ajustes) nasce cancelado
alter table public.sale_commission_terms
  add column cancelled_at timestamptz,
  add column cancelled_reason text,
  add column cancelled_by uuid references public.profiles(id);

create or replace function public.tg_commissions_cancelled_sale() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.sale_commission_terms where sale_id = new.sale_id and cancelled_at is not null) then
    new.status := 'CANCELLED';
    new.cancelled_at := now();
    new.approved_at := null;
  end if;
  return new;
end $$;
create trigger commissions_cancelled_sale before insert on public.commissions
  for each row execute function public.tg_commissions_cancelled_sale();

create table public.commission_payments (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  representative_id uuid not null,
  amount numeric(14,2) not null check (amount > 0),
  payment_method public.payment_method not null default 'pix',
  payment_date date not null,
  reference text,
  notes text,
  status text not null default 'CONFIRMED' check (status in ('CONFIRMED', 'CANCELLED')),
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  cancelled_by uuid references public.profiles(id),
  cancelled_at timestamptz,
  cancel_reason text,
  unique (id, store_id),
  foreign key (representative_id, store_id) references public.representatives(id, store_id)
);
create index commission_payments_store_idx on public.commission_payments(store_id, payment_date desc);

create table public.commission_payment_items (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  commission_payment_id uuid not null,
  commission_id uuid not null,
  allocated_amount numeric(14,2) not null,
  created_at timestamptz not null default now(),
  foreign key (commission_payment_id, store_id) references public.commission_payments(id, store_id) on delete cascade,
  foreign key (commission_id, store_id) references public.commissions(id, store_id) on delete cascade
);
create index commission_payment_items_payment_idx on public.commission_payment_items(commission_payment_id);
create index commission_payment_items_commission_idx on public.commission_payment_items(commission_id);

do $$
declare t text;
begin
  foreach t in array array['commission_payments', 'commission_payment_items'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_store_admin(store_id))', t || '_select', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;

-- ---------- aprovação e cancelamento ----------
-- Vale para todas as linhas pendentes das vendas escolhidas, para um ajuste negativo não ficar de fora.
create or replace function public.admin_approve_commissions(p_store uuid, p_ids uuid[])
returns int language plpgsql security definer set search_path = public as $$
declare c public.commissions; v_count int := 0;
begin
  perform public._require_role(p_store, true);
  for c in
    update public.commissions set status = 'APPROVED', approved_at = now()
     where store_id = p_store and status = 'PENDING'
       and sale_id in (select sale_id from public.commissions where store_id = p_store and id = any(p_ids))
    returning *
  loop
    perform public._commission_event(c, 'approved', 'PENDING');
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

create or replace function public.admin_cancel_commission(p_store uuid, p_commission uuid, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare v_sale uuid; c public.commissions; v_count int := 0; v_previous text;
begin
  perform public._require_role(p_store, true);
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe a justificativa.' using errcode = '22023'; end if;
  select sale_id into v_sale from public.commissions where id = p_commission and store_id = p_store;
  if v_sale is null then raise exception 'Comissão não encontrada.' using errcode = 'P0002'; end if;
  perform 1 from public.sales where id = v_sale for update;
  if exists (select 1 from public.commissions where sale_id = v_sale and paid_amount <> 0) then
    raise exception 'Esta venda já tem comissão paga. Cancele o pagamento antes.' using errcode = 'P0001';
  end if;
  update public.sale_commission_terms set cancelled_at = now(), cancelled_reason = trim(p_reason), cancelled_by = auth.uid()
   where sale_id = v_sale and cancelled_at is null;
  if not found then raise exception 'A comissão desta venda já está cancelada.' using errcode = 'P0001'; end if;
  for c in select * from public.commissions where sale_id = v_sale and status in ('PENDING', 'APPROVED') for update loop
    v_previous := c.status;
    update public.commissions set status = 'CANCELLED', cancelled_at = now() where id = c.id returning * into c;
    perform public._commission_event(c, 'cancelled', v_previous, trim(p_reason));
    v_count := v_count + 1;
  end loop;
  perform public._audit(p_store, 'commission_cancelled', 'sales', v_sale, jsonb_build_object('reason', p_reason));
  return v_count;
end $$;

-- ---------- pagamentos ----------
create or replace function public.admin_create_commission_payment(
  p_store uuid, p_representative uuid, p_amount numeric, p_method text default 'pix', p_date date default null,
  p_reference text default null, p_notes text default null, p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_prev jsonb; v_payment uuid; v_amount numeric(14,2); v_balance numeric; v_left numeric; v_alloc numeric;
  v_today date; c public.commissions; v_previous text;
begin
  perform public._require_role(p_store, true);
  v_prev := public._idem_begin(p_store, p_request_id);
  if v_prev is not null then return v_prev; end if;
  -- um pagamento por vez para cada representante
  perform 1 from public.representatives where id = p_representative and store_id = p_store for update;
  if not found then raise exception 'Representante não encontrado.' using errcode = 'P0002'; end if;
  v_amount := round(p_amount, 2);
  if v_amount is null or v_amount <= 0 then raise exception 'Informe um valor maior que zero.' using errcode = '22023'; end if;
  select (now() at time zone timezone)::date into v_today from public.stores where id = p_store;
  if coalesce(p_date, v_today) > v_today then raise exception 'A data do pagamento não pode estar no futuro.' using errcode = '22023'; end if;

  perform 1 from public.commissions where store_id = p_store and representative_id = p_representative and status = 'APPROVED' for update;
  select coalesce(sum(commission_amount - paid_amount), 0) into v_balance
    from public.commissions where store_id = p_store and representative_id = p_representative and status = 'APPROVED';
  if v_amount > v_balance then
    raise exception 'O valor passa do saldo aprovado (R$ %).', to_char(greatest(v_balance, 0), 'FM999999990.00') using errcode = '22023';
  end if;

  insert into public.commission_payments(store_id, representative_id, amount, payment_method, payment_date, reference, notes, created_by)
  values (p_store, p_representative, v_amount, coalesce(nullif(p_method, '')::public.payment_method, 'pix'), coalesce(p_date, v_today),
          nullif(trim(coalesce(p_reference, '')), ''), nullif(trim(coalesce(p_notes, '')), ''), auth.uid())
  returning id into v_payment;

  -- débitos primeiro (aumentam o que cabe nas demais), depois as mais antigas
  v_left := v_amount;
  for c in select * from public.commissions
            where store_id = p_store and representative_id = p_representative and status = 'APPROVED'
            order by (commission_amount - paid_amount >= 0), created_at, id loop
    v_alloc := c.commission_amount - c.paid_amount;
    if v_alloc > 0 then v_alloc := least(v_alloc, v_left); end if;
    continue when v_alloc = 0 and c.commission_amount <> c.paid_amount;
    v_left := v_left - v_alloc;
    if v_alloc <> 0 then
      insert into public.commission_payment_items(store_id, commission_payment_id, commission_id, allocated_amount)
      values (p_store, v_payment, c.id, v_alloc);
    end if;
    v_previous := c.status;
    update public.commissions
       set paid_amount = paid_amount + v_alloc,
           status = case when paid_amount + v_alloc = commission_amount then 'PAID' else 'APPROVED' end,
           paid_at = case when paid_amount + v_alloc = commission_amount then now() end
     where id = c.id returning * into c;
    if v_alloc <> 0 then
      insert into public.commission_events(store_id, commission_id, event_type, previous_status, new_status, amount, performed_by, metadata)
      values (p_store, c.id, 'paid', v_previous, c.status, v_alloc, auth.uid(), jsonb_build_object('payment_id', v_payment));
    end if;
  end loop;

  perform public._audit(p_store, 'commission_payment', 'commission_payments', v_payment,
    jsonb_build_object('representative_id', p_representative, 'amount', v_amount));
  return public._idem_end(p_store, p_request_id, 'commission_payment', jsonb_build_object('payment_id', v_payment));
end $$;

create or replace function public.admin_cancel_commission_payment(p_store uuid, p_payment uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare p public.commission_payments; i public.commission_payment_items; c public.commissions; v_previous text;
begin
  perform public._require_role(p_store, true);
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Informe o motivo.' using errcode = '22023'; end if;
  select * into p from public.commission_payments where id = p_payment and store_id = p_store for update;
  if p.id is null then raise exception 'Pagamento não encontrado.' using errcode = 'P0002'; end if;
  if p.status = 'CANCELLED' then raise exception 'Este pagamento já está cancelado.' using errcode = 'P0001'; end if;
  perform 1 from public.representatives where id = p.representative_id for update;
  for i in select * from public.commission_payment_items where commission_payment_id = p.id loop
    select * into c from public.commissions where id = i.commission_id for update;
    v_previous := c.status;
    update public.commissions set paid_amount = paid_amount - i.allocated_amount, status = 'APPROVED', paid_at = null
     where id = c.id returning * into c;
    insert into public.commission_events(store_id, commission_id, event_type, previous_status, new_status, amount, description, performed_by, metadata)
    values (p_store, c.id, 'adjusted', v_previous, c.status, -i.allocated_amount, 'Pagamento cancelado: ' || trim(p_reason), auth.uid(),
            jsonb_build_object('payment_id', p.id));
  end loop;
  update public.commission_payments set status = 'CANCELLED', cancelled_by = auth.uid(), cancelled_at = now(), cancel_reason = trim(p_reason)
   where id = p.id;
  perform public._audit(p_store, 'commission_payment_cancelled', 'commission_payments', p.id, jsonb_build_object('reason', p_reason));
end $$;

-- ---------- consultas ----------
create or replace function public.admin_list_commissions(p_store uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_tz text; v_from date; v_to date;
begin
  perform public._require_role(p_store, true);
  select timezone into v_tz from public.stores where id = p_store;
  v_from := nullif(p_filters->>'from', '')::date;
  v_to := nullif(p_filters->>'to', '')::date;
  return coalesce((select jsonb_agg(x order by x->>'created_at' desc) from (
    select jsonb_build_object('id', c.id, 'created_at', c.created_at, 'representative_id', c.representative_id,
             'representative_name', r.name, 'customer_id', c.customer_id, 'customer_name', cu.name, 'sale_id', c.sale_id,
             'sale_number', s.number, 'payment_method', rc.payment_method, 'type', c.commission_type,
             'received_amount', c.received_amount, 'gross_profit_amount', c.gross_profit_amount, 'rate', c.commission_rate,
             'amount', c.commission_amount, 'paid_amount', c.paid_amount, 'status', c.status,
             'kind', case when c.reverses_commission_id is not null then 'reversal' when c.receipt_id is null then 'adjustment' else 'receipt' end) x
      from public.commissions c
      join public.representatives r on r.id = c.representative_id
      join public.customers cu on cu.id = c.customer_id
      join public.sales s on s.id = c.sale_id
      left join public.sale_receipts rc on rc.id = c.receipt_id
     where c.store_id = p_store
       and (nullif(p_filters->>'representative', '') is null or c.representative_id = (p_filters->>'representative')::uuid)
       and (nullif(p_filters->>'customer', '') is null or cu.name ilike '%' || (p_filters->>'customer') || '%')
       and (nullif(p_filters->>'type', '') is null or c.commission_type = p_filters->>'type')
       and (nullif(p_filters->>'status', '') is null or c.status = p_filters->>'status')
       and (nullif(p_filters->>'sale', '') is null or s.number::text = p_filters->>'sale')
       and (nullif(p_filters->>'payment_method', '') is null or rc.payment_method::text = p_filters->>'payment_method')
       and (v_from is null or (c.created_at at time zone v_tz)::date >= v_from)
       and (v_to is null or (c.created_at at time zone v_tz)::date <= v_to)
     order by c.created_at desc limit 1000) q), '[]'::jsonb);
end $$;

create or replace function public.admin_get_commission(p_store uuid, p_commission uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.commissions; v_s public.sales; t public.sale_commission_terms;
begin
  perform public._require_role(p_store, true);
  select * into c from public.commissions where id = p_commission and store_id = p_store;
  if c.id is null then raise exception 'Comissão não encontrada.' using errcode = 'P0002'; end if;
  select * into v_s from public.sales where id = c.sale_id;
  select * into t from public.sale_commission_terms where sale_id = c.sale_id;
  return jsonb_build_object(
    'commission', to_jsonb(c),
    'representative_name', (select name from public.representatives where id = c.representative_id),
    'customer_name', (select name from public.customers where id = c.customer_id),
    'sale', jsonb_build_object('id', v_s.id, 'number', v_s.number, 'sold_at', v_s.sold_at, 'status', v_s.status, 'total', v_s.total,
      'returned_amount', v_s.returned_amount, 'received_amount', v_s.received_amount,
      'cost', coalesce(t.cost_override, v_s.cost_total) - public._returned_cost(v_s, t.cost_override),
      'cost_informed', t.cost_override is not null, 'cost_reason', t.cost_override_reason),
    'policy', (select jsonb_build_object('name', p.name, 'effective_from', p.effective_from, 'inactive_days', p.inactive_days,
                 'exception', p.representative_id is not null) from public.commission_policies p where p.id = c.policy_id),
    'cancelled_reason', t.cancelled_reason,
    'lines', (select jsonb_agg(jsonb_build_object('id', m.id, 'created_at', m.created_at, 'received_amount', m.received_amount,
                 'gross_profit_amount', m.gross_profit_amount, 'amount', m.commission_amount, 'paid_amount', m.paid_amount, 'status', m.status,
                 'kind', case when m.reverses_commission_id is not null then 'reversal' when m.receipt_id is null then 'adjustment' else 'receipt' end)
                 order by m.created_at, m.id) from public.commissions m where m.sale_id = c.sale_id),
    'events', coalesce((select jsonb_agg(jsonb_build_object('created_at', e.created_at, 'type', e.event_type, 'amount', e.amount,
                 'description', e.description, 'user', u.full_name) order by e.created_at, e.id)
                 from public.commission_events e join public.commissions m on m.id = e.commission_id
                 left join public.profiles u on u.id = e.performed_by where m.sale_id = c.sale_id), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('payment_date', p.payment_date, 'amount', i.allocated_amount, 'status', p.status,
                 'reference', p.reference) order by p.created_at)
                 from public.commission_payment_items i join public.commission_payments p on p.id = i.commission_payment_id
                 join public.commissions m on m.id = i.commission_id where m.sale_id = c.sale_id), '[]'::jsonb));
end $$;

create or replace function public.admin_list_commission_payments(p_store uuid, p_representative uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return coalesce((select jsonb_agg(x order by x->>'created_at' desc) from (
    select jsonb_build_object('id', p.id, 'representative_name', r.name, 'amount', p.amount, 'payment_method', p.payment_method,
             'payment_date', p.payment_date, 'reference', p.reference, 'notes', p.notes, 'status', p.status,
             'cancel_reason', p.cancel_reason, 'created_at', p.created_at, 'user', u.full_name) x
      from public.commission_payments p join public.representatives r on r.id = p.representative_id
      left join public.profiles u on u.id = p.created_by
     where p.store_id = p_store and (p_representative is null or p.representative_id = p_representative)
     order by p.created_at desc limit 300) q), '[]'::jsonb);
end $$;

-- Totais do período (pela data de geração; pagos pela data do pagamento) e saldos de hoje.
create or replace function public.admin_get_commission_dashboard(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_tz text; v_res jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    raise exception 'Período inválido (máximo de 2 anos).' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  with per as (
    select c.*, (c.created_at at time zone v_tz)::date as day from public.commissions c
     where c.store_id = p_store and (c.created_at at time zone v_tz)::date between p_from and p_to
  ),
  live as (select * from per where status not in ('CANCELLED', 'REVERSED')),
  paid as (
    select * from public.commission_payments where store_id = p_store and status = 'CONFIRMED' and payment_date between p_from and p_to
  ),
  bal as (
    select representative_id,
           sum(commission_amount - paid_amount) filter (where status = 'PENDING') as pending,
           sum(commission_amount - paid_amount) filter (where status = 'APPROVED') as approved
      from public.commissions where store_id = p_store group by representative_id
  )
  select jsonb_build_object(
    'generated', (select coalesce(sum(commission_amount), 0) from live),
    'gross_profit', (select coalesce(sum(gross_profit_amount), 0) from live),
    'sales_count', (select count(distinct sale_id) from live),
    'reversed', (select coalesce(sum(commission_amount), 0) from per where status = 'REVERSED' and commission_amount > 0),
    'cancelled', (select coalesce(sum(commission_amount), 0) from per where status = 'CANCELLED'),
    'paid', (select coalesce(sum(amount), 0) from paid),
    'pending', (select coalesce(sum(pending), 0) from bal),
    'approved', (select coalesce(sum(approved), 0) from bal),
    'by_representative', coalesce((select jsonb_agg(x order by (x->>'generated')::numeric desc, x->>'name') from (
        select jsonb_build_object('id', r.id, 'name', r.name,
          'gross_profit', coalesce((select sum(gross_profit_amount) from live where representative_id = r.id), 0),
          'generated', coalesce((select sum(commission_amount) from live where representative_id = r.id), 0),
          'paid', coalesce((select sum(amount) from paid where representative_id = r.id), 0),
          'pending', coalesce(b.pending, 0), 'approved', coalesce(b.approved, 0)) x
          from public.representatives r left join bal b on b.representative_id = r.id where r.store_id = p_store) q), '[]'::jsonb),
    'by_customer', coalesce((select jsonb_agg(x order by (x->>'gross_profit')::numeric desc) from (
        select jsonb_build_object('id', cu.id, 'name', cu.name, 'representative', max(r.name),
          'gross_profit', sum(l.gross_profit_amount), 'commission', sum(l.commission_amount)) x
          from live l join public.customers cu on cu.id = l.customer_id join public.representatives r on r.id = l.representative_id
         group by cu.id, cu.name order by sum(l.gross_profit_amount) desc limit 20) q), '[]'::jsonb),
    'monthly', coalesce((select jsonb_agg(jsonb_build_object('month', month, 'commission', amount, 'gross_profit', profit) order by month)
        from (select to_char(day, 'YYYY-MM') as month, sum(commission_amount) as amount, sum(gross_profit_amount) as profit from live group by 1) m), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke all on function public.tg_commissions_cancelled_sale() from public, anon, authenticated;
revoke all on function public.admin_approve_commissions(uuid, uuid[]), public.admin_cancel_commission(uuid, uuid, text),
  public.admin_create_commission_payment(uuid, uuid, numeric, text, date, text, text, uuid),
  public.admin_cancel_commission_payment(uuid, uuid, text), public.admin_list_commissions(uuid, jsonb),
  public.admin_get_commission(uuid, uuid), public.admin_list_commission_payments(uuid, uuid),
  public.admin_get_commission_dashboard(uuid, date, date) from public, anon;
grant execute on function public.admin_approve_commissions(uuid, uuid[]), public.admin_cancel_commission(uuid, uuid, text),
  public.admin_create_commission_payment(uuid, uuid, numeric, text, date, text, text, uuid),
  public.admin_cancel_commission_payment(uuid, uuid, text), public.admin_list_commissions(uuid, jsonb),
  public.admin_get_commission(uuid, uuid), public.admin_list_commission_payments(uuid, uuid),
  public.admin_get_commission_dashboard(uuid, date, date) to authenticated;

-- ===================== supabase/migrations/20261013000034_commission_rep.sql =====================
-- =====================================================================
-- Comissões, etapa 5: o representante consulta as próprias comissões.
-- Rollback: supabase/rollback/20261013000034_rollback.sql
--
-- Quem é o representante vem de auth.uid() (_rep_id), nunca do navegador.
-- As tabelas continuam fechadas para ele; estas funções devolvem só o que é dele.
-- =====================================================================
create or replace function public.rep_get_commission_summary(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid; v_tz text; v_res jsonb;
begin
  v_rep := public._rep_id(p_store);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    raise exception 'Período inválido (máximo de 2 anos).' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  with mine as (
    select c.*, (c.created_at at time zone v_tz)::date as day from public.commissions c
     where c.store_id = p_store and c.representative_id = v_rep
  ),
  live as (select * from mine where status not in ('CANCELLED', 'REVERSED')),
  per as (select * from live where day between p_from and p_to),
  pays as (select * from public.commission_payments where store_id = p_store and representative_id = v_rep and status = 'CONFIRMED'),
  sold as (
    select s.id, s.customer_id, s.total - s.returned_amount as net, t.commission_type
      from public.sales s left join public.sale_commission_terms t on t.sale_id = s.id
     where s.store_id = p_store and s.representative_id = v_rep and s.status = 'confirmed'
       and (s.sold_at at time zone v_tz)::date between p_from and p_to
  )
  select jsonb_build_object(
    'generated', (select coalesce(sum(commission_amount), 0) from per),
    'gross_profit', (select coalesce(sum(gross_profit_amount), 0) from per),
    'received', (select coalesce(sum(amount), 0) from pays where payment_date between p_from and p_to),
    'received_total', (select coalesce(sum(amount), 0) from pays),
    'pending', (select coalesce(sum(commission_amount - paid_amount), 0) from live where status = 'PENDING'),
    'approved', (select coalesce(sum(commission_amount - paid_amount), 0) from live where status = 'APPROVED'),
    'sales_count', (select count(*) from sold),
    'sales_value', (select coalesce(sum(net), 0) from sold),
    'customers_new', (select count(distinct customer_id) from sold where commission_type = 'FIRST_PURCHASE'),
    'customers_reactivated', (select count(distinct customer_id) from sold where commission_type = 'REACTIVATION'),
    'customers_recurring', (select count(distinct customer_id) from sold where commission_type = 'RECURRING'),
    -- últimos 12 meses, independente do filtro
    'monthly', (select jsonb_agg(jsonb_build_object('month', to_char(m, 'YYYY-MM'),
        'generated', coalesce((select sum(commission_amount) from live where date_trunc('month', day) = m), 0),
        'received', coalesce((select sum(amount) from pays where date_trunc('month', payment_date) = m), 0)) order by m)
      from generate_series(date_trunc('month', (now() at time zone v_tz)::date) - interval '11 months',
                           date_trunc('month', (now() at time zone v_tz)::date), interval '1 month') m)
  ) into v_res;
  return v_res;
end $$;

create or replace function public.rep_list_commissions(p_store uuid, p_from date default null, p_to date default null, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid; v_tz text;
begin
  v_rep := public._rep_id(p_store);
  select timezone into v_tz from public.stores where id = p_store;
  return coalesce((select jsonb_agg(x order by x->>'created_at' desc) from (
    select jsonb_build_object('id', c.id, 'created_at', c.created_at, 'customer_name', cu.name, 'sale_number', s.number,
             'type', c.commission_type, 'received_amount', c.received_amount, 'gross_profit_amount', c.gross_profit_amount,
             'rate', c.commission_rate, 'amount', c.commission_amount, 'status', c.status,
             'kind', case when c.reverses_commission_id is not null then 'reversal' when c.receipt_id is null then 'adjustment' else 'receipt' end) x
      from public.commissions c
      join public.customers cu on cu.id = c.customer_id
      join public.sales s on s.id = c.sale_id
     where c.store_id = p_store and c.representative_id = v_rep
       and (p_status is null or c.status = p_status)
       and (p_from is null or (c.created_at at time zone v_tz)::date >= p_from)
       and (p_to is null or (c.created_at at time zone v_tz)::date <= p_to)
     order by c.created_at desc limit 500) q), '[]'::jsonb);
end $$;

-- Sem as observações do pagamento, que são anotação interna.
create or replace function public.rep_list_commission_payments(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid;
begin
  v_rep := public._rep_id(p_store);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'amount', amount, 'payment_date', payment_date,
             'payment_method', payment_method, 'reference', reference) order by payment_date desc, created_at desc)
      from public.commission_payments where store_id = p_store and representative_id = v_rep and status = 'CONFIRMED'), '[]'::jsonb);
end $$;

revoke all on function public.rep_get_commission_summary(uuid, date, date), public.rep_list_commissions(uuid, date, date, text),
  public.rep_list_commission_payments(uuid) from public, anon;
grant execute on function public.rep_get_commission_summary(uuid, date, date), public.rep_list_commissions(uuid, date, date, text),
  public.rep_list_commission_payments(uuid) to authenticated;

-- ===== Migration 035: remove_channel_fees =====
-- =====================================================================
-- Açaí Everest — Migration 035: remove as taxas por canal de venda
--   get_financials volta a não descontar taxas; stores.channel_fees é apagada
--   (os percentuais cadastrados se perdem).
-- =====================================================================
create or replace function public.get_financials(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tz text; v_from timestamptz; v_to timestamptz; v_today date; v_res jsonb;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Período inválido.' using errcode = '22023';
  end if;
  if p_to - p_from > 731 then
    raise exception 'O período máximo é de 2 anos.' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  with sp as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and sold_at >= v_from and sold_at < v_to
  ),
  si as (
    select i.*, s.channel, s.payment_method
      from public.sale_items i join sp s on s.id = i.sale_id
  ),
  loss as (
    select m.reason, sum(case when m.direction = 'out' then m.total_cost else -m.total_cost end) as value, count(*) as n
      from public.stock_movements m
     where m.store_id = p_store and m.occurred_at >= v_from and m.occurred_at < v_to
       and m.reason in ('loss', 'expired', 'damage', 'internal_use', 'inventory_adjustment')
       and m.reversed_by_movement_id is null and m.reverses_movement_id is null
     group by m.reason
  ),
  pur as (
    select * from public.purchases
     where store_id = p_store and status = 'received' and received_date between p_from and p_to
  ),
  days as (select generate_series(p_from, p_to, interval '1 day')::date as day),
  exp as (
    select e.category, e.recurrence, e.amount, (e.expense_date + n * interval '1 month')::date as occ
      from public.expenses e
     cross join lateral generate_series(0, case when e.recurrence = 'monthly' then greatest((p_to - e.expense_date) / 28 + 1, 0) else 0 end) n
     where e.store_id = p_store
       and (e.expense_date + n * interval '1 month')::date between greatest(p_from, e.expense_date) and p_to
       and (e.ends_on is null or (e.expense_date + n * interval '1 month')::date <= e.ends_on)
  ),
  recv as (
    select * from public.sales
     where store_id = p_store and status = 'confirmed' and due_date is not null and paid_at is null
  )
  , ret as (
    select coalesce(sum(r.total_amount), 0) as amount, coalesce(sum(r.restocked_cost), 0) as cost
      from public.sale_returns r join public.sales s on s.id = r.sale_id and s.status = 'confirmed'
     where r.store_id = p_store and r.returned_at >= v_from and r.returned_at < v_to
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today),
    'kpis', jsonb_build_object(
      'sales_count', (select count(*) from sp),
      'gross_revenue', (select coalesce(sum(subtotal), 0) from sp),
      'discounts', (select coalesce(sum(discount), 0) from sp),
      'revenue', (select coalesce(sum(total), 0) from sp) - (select amount from ret),
      'returns', (select amount from ret),
      'cogs', (select coalesce(sum(cost_total), 0) from sp) - (select cost from ret),
      'cost_complete', (select coalesce(bool_and(cost_complete), true) from sp),
      'sales_missing_cost', (select count(*) from sp where not cost_complete),
      'avg_ticket', (select case when count(*) > 0 then round(sum(total) / count(*), 2) else 0 end from sp),
      'items_sold', (select coalesce(sum(quantity), 0) from si),
      'losses', (select coalesce(sum(value) filter (where reason in ('loss', 'expired', 'damage', 'inventory_adjustment')), 0) from loss),
      'internal_use', (select coalesce(sum(value) filter (where reason = 'internal_use'), 0) from loss),
      'expenses_total', (select coalesce(sum(amount), 0) from exp),
      'expenses_recurring', (select coalesce(sum(amount) filter (where recurrence = 'monthly'), 0) from exp),
      'expenses_oneoff', (select coalesce(sum(amount) filter (where recurrence = 'none'), 0) from exp),
      'purchases_count', (select count(*) from pur),
      'purchases_total', (select coalesce(sum(total), 0) from pur),
      'purchases_freight', (select coalesce(sum(freight), 0) from pur),
      'purchases_discounts', (select coalesce(sum(discount), 0) from pur),
      'received_in_period', (select coalesce(sum(r.amount), 0) from public.sale_receipts r
                               join public.sales s on s.id = r.sale_id and s.status = 'confirmed'
                              where r.store_id = p_store and r.received_at >= v_from and r.received_at < v_to),
      'receivable_open', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv),
      'receivable_overdue', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv where due_date < v_today),
      'receivable_due_7d', (select coalesce(sum(total - returned_amount - received_amount), 0) from recv where due_date between v_today and v_today + 7),
      'receivable_count', (select count(*) from recv),
      'stock_value', (select coalesce(sum(b.quantity * b.avg_cost), 0) from public.stock_balances b
                        join public.products p on p.id = b.product_id
                       where b.store_id = p_store and p.active and b.quantity > 0)
    ),
    'daily', coalesce((select jsonb_agg(jsonb_build_object(
        'day', d.day, 'sales', coalesce(sl.cnt, 0), 'revenue', coalesce(sl.revenue, 0), 'cogs', coalesce(sl.cogs, 0),
        'purchases', coalesce(pu.total, 0)) order by d.day)
      from days d
      left join (select (sold_at at time zone v_tz)::date as day, count(*) cnt, sum(total) revenue, sum(cost_total) cogs
                   from sp group by 1) sl on sl.day = d.day
      left join (select received_date as day, sum(total) total from pur group by 1) pu on pu.day = d.day), '[]'::jsonb),
    'by_product', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'category', coalesce(c.name, 'Sem categoria'),
                 'unit', u.code, 'quantity', sum(i.quantity), 'revenue', sum(i.total), 'cogs', sum(i.cost_total),
                 'cost_complete', bool_and(i.cost_known), 'sales', count(distinct i.sale_id)) x
          from si i join public.products p on p.id = i.product_id join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
         group by p.id, p.name, p.sku, c.name, u.code) t), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('name', coalesce(c.name, 'Sem categoria'), 'quantity', sum(i.quantity), 'revenue', sum(i.total),
                 'cogs', sum(i.cost_total), 'cost_complete', bool_and(i.cost_known)) x
          from si i join public.products p on p.id = i.product_id left join public.categories c on c.id = p.category_id
         group by c.name) t), '[]'::jsonb),
    'by_channel', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', s.channel, 'sales', count(*), 'revenue', sum(s.total), 'cogs', sum(s.cost_total),
                 'cost_complete', bool_and(s.cost_complete)) x
          from sp s group by s.channel) t), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(x order by (x->>'revenue')::numeric desc) from (
        select jsonb_build_object('key', coalesce(payment_method::text, 'other'), 'sales', count(*), 'revenue', sum(total),
                 'cogs', sum(cost_total), 'cost_complete', bool_and(cost_complete)) x
          from sp group by payment_method) t), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'value', v, 'count', n) order by v desc)
        from (select category, sum(amount) v, count(*) n from exp group by category) c), '[]'::jsonb),
    'losses', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'value', value, 'count', n) order by value desc) from loss), '[]'::jsonb),
    'pricing', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('product_id', p.id, 'name', p.name, 'sku', p.sku, 'unit', u.code,
                 'category', coalesce(c.name, 'Sem categoria'), 'sale_price', p.sale_price, 'recipe', p.stock_mode = 'recipe',
                 'cost', case when p.stock_mode = 'recipe' then rc.cost
                              else coalesce(nullif(b.avg_cost, 0), nullif(p.cost_price, 0)) end) x
          from public.products p
          join public.units u on u.id = p.unit_id
          left join public.categories c on c.id = p.category_id
          left join public.stock_balances b on b.product_id = p.id
          left join lateral (
            select round(sum(ri.quantity * (1 + ri.loss_pct / 100) / r.yield_qty * coalesce(nullif(ib.avg_cost, 0), nullif(ing.cost_price, 0), 0)), 4) as cost
              from public.recipes r join public.recipe_items ri on ri.recipe_id = r.id
              join public.products ing on ing.id = ri.ingredient_id
              left join public.stock_balances ib on ib.product_id = ing.id
             where r.product_id = p.id) rc on p.stock_mode = 'recipe'
         where p.store_id = p_store and p.active and p.sale_price is not null and p.sale_price > 0
           and p.item_type in ('finished', 'resale')) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

alter table public.stores drop column channel_fees;

-- ===================== supabase/migrations/20261013000036_whatsapp.sql =====================
-- =====================================================================
-- Migration 036: pré-qualificação de leads pelo WhatsApp
-- Rollback: supabase/rollback/20261013000036_rollback.sql
--
-- O questionário roda no banco: cada mensagem recebida é processada numa única transação
-- (deduplica, trava a conversa, avança a etapa, atualiza o lead e enfileira as respostas).
-- As Edge Functions só conferem a assinatura da Meta, chamam wa_ingest e enviam a fila.
-- O simulador do CRM usa exatamente o mesmo caminho, marcado como teste.
-- =====================================================================

-- ---------- lead existente ganha os dados da qualificação ----------
alter table public.b2b_leads drop constraint b2b_leads_origin_check;
alter table public.b2b_leads add constraint b2b_leads_origin_check
  check (origin in ('landing', 'admin', 'representative', 'whatsapp'));
alter table public.b2b_leads drop constraint b2b_leads_segment_check;
alter table public.b2b_leads add constraint b2b_leads_segment_check
  check (segment in ('acaiteria', 'sorveteria', 'restaurante', 'lanchonete', 'mercado', 'cafeteria', 'distribuidor', 'outro'));
alter table public.b2b_leads
  add column qualification_status text check (qualification_status in ('in_progress', 'qualified', 'needs_human', 'incomplete')),
  add column interested_products text[],
  add column monthly_purchase_range text check (monthly_purchase_range in ('up_to_500', '500_1500', '1500_3000', '3000_5000', 'over_5000', 'unknown')),
  add column purchase_frequency text check (purchase_frequency in ('weekly', 'biweekly', 'monthly', 'occasional', 'starting', 'unknown')),
  add column phone_e164 text,
  add column whatsapp_contact_id text,
  add column out_of_coverage boolean not null default false,
  add column is_test boolean not null default false;

-- ---------- configuração e situação da integração (sem segredos) ----------
create table public.whatsapp_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  enabled boolean not null default false,        -- só responde mensagens reais quando ligado
  company_name text not null default 'SAVIA' check (length(trim(company_name)) between 2 and 60),
  privacy_policy_url text check (privacy_policy_url is null or (privacy_policy_url ~ '^https://' and length(privacy_policy_url) <= 300)),
  privacy_notice_version text not null default 'v1' check (length(privacy_notice_version) between 1 and 20),
  coverage_areas text[] not null default '{}',   -- 'SP' ou 'Santo André/SP'
  session_timeout_hours int not null default 24 check (session_timeout_hours between 1 and 168),
  last_check_at timestamptz,
  last_check_ok boolean,
  last_check_detail text,
  last_webhook_at timestamptz,
  last_success_at timestamptz,
  last_error_at timestamptz,
  last_error text,
  updated_at timestamptz not null default now()
);

create table public.whatsapp_conversations (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  is_test boolean not null default false,
  -- chave do contato: o telefone (só dígitos) ou, quando a Meta não o envia, o BSUID ("BR.123...")
  wa_id text not null check (wa_id ~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$'),
  bsuid text,
  phone text check (phone ~ '^[0-9]{8,15}$'),
  profile_name text,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  step text not null default 'consent' check (step in
    ('consent', 'phone', 'segment', 'city', 'products', 'volume', 'frequency', 'name', 'business', 'done', 'declined')),
  mode text not null default 'bot' check (mode in ('bot', 'human')),
  qualification_status text not null default 'in_progress'
    check (qualification_status in ('in_progress', 'qualified', 'needs_human', 'incomplete')),
  answers jsonb not null default '{}'::jsonb,
  invalid_count int not null default 0,
  opted_out_at timestamptz,
  handoff_reason text,
  assigned_to uuid references public.profiles(id) on delete set null,
  source text not null default 'organic' check (source in ('organic', 'meta_ads', 'referral', 'manual')),
  opt_in_at timestamptz,                          -- autorização para a empresa iniciar contato
  opt_in_by uuid references public.profiles(id) on delete set null,
  referral jsonb,                                 -- exatamente o que a Meta enviou
  first_event_id text,
  first_message_at timestamptz not null default now(),
  last_inbound_at timestamptz,
  consent_at timestamptz,
  privacy_notice_version text,
  finished_at timestamptz,
  after_done_notice boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, wa_id, is_test)
);
create unique index whatsapp_conversations_bsuid_idx on public.whatsapp_conversations(store_id, bsuid, is_test) where bsuid is not null;
create index whatsapp_conversations_phone_idx on public.whatsapp_conversations(store_id, phone);
create index whatsapp_conversations_list_idx on public.whatsapp_conversations(store_id, updated_at desc);
create index whatsapp_conversations_lead_idx on public.whatsapp_conversations(lead_id) where lead_id is not null;

create table public.whatsapp_messages (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  conversation_id uuid not null references public.whatsapp_conversations(id) on delete cascade,
  direction text not null check (direction in ('in', 'out')),
  wa_message_id text unique,
  body text not null default '',
  payload jsonb,                                  -- botões/lista das perguntas enviadas
  author_id uuid references public.profiles(id) on delete set null,   -- resposta humana
  representative_id uuid references public.representatives(id) on delete set null,  -- vendedor responsável
  template jsonb,                                 -- modelo aprovado enviado
  request_id uuid unique,                         -- clique repetido não envia duas vezes
  status text not null check (status in ('received', 'queued', 'sending', 'sent', 'delivered', 'read', 'failed', 'test')),
  attempts int not null default 0,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index whatsapp_messages_conv_idx on public.whatsapp_messages(conversation_id, id);
create index whatsapp_messages_queue_idx on public.whatsapp_messages(conversation_id) where status = 'queued';

-- Cópia dos modelos APROVADOS na Meta; só o servidor grava.
create table public.whatsapp_templates (
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null,
  language text not null,
  category text,
  body text not null,
  header text,
  footer text,
  variables jsonb not null default '[]'::jsonb,   -- [{"component":"body","key":"1"}]
  supported boolean not null default true,
  synced_at timestamptz not null default now(),
  primary key (store_id, name, language)
);

-- Vendedor responsável pela conversa: o do lead ou, se não houver, o do cliente.
create or replace function public._wa_rep(p_lead uuid, p_customer uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce((select representative_id from public.b2b_leads where id = p_lead),
                  (select representative_id from public.customers where id = p_customer))
$$;

create or replace function public.tg_wa_message_rep() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select public._wa_rep(lead_id, customer_id) into new.representative_id
    from public.whatsapp_conversations where id = new.conversation_id;
  return new;
end $$;
create trigger whatsapp_messages_rep before insert on public.whatsapp_messages
  for each row execute function public.tg_wa_message_rep();

-- Mensagens anteriores ao vínculo do contato passam a ter o responsável.
create or replace function public.tg_wa_conversation_linked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.whatsapp_messages set representative_id = public._wa_rep(new.lead_id, new.customer_id)
   where conversation_id = new.id and representative_id is null;
  return new;
end $$;
create trigger whatsapp_conversations_linked after update of lead_id, customer_id on public.whatsapp_conversations
  for each row execute function public.tg_wa_conversation_linked();

alter table public.whatsapp_templates enable row level security;
revoke all on public.whatsapp_templates from anon, authenticated;
alter table public.whatsapp_settings enable row level security;
alter table public.whatsapp_conversations enable row level security;
alter table public.whatsapp_messages enable row level security;
-- sem políticas de propósito: tudo passa pelas funções abaixo
revoke all on public.whatsapp_settings, public.whatsapp_conversations, public.whatsapp_messages from anon, authenticated;

-- Lead de teste não entra na carteira nem vira cliente.
create or replace function public.tg_b2b_leads_test_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.is_test and (new.representative_id is not null or new.customer_id is not null) then
    raise exception 'Lead de teste do simulador não pode ser atribuído nem convertido.' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger b2b_leads_test_guard before insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_test_guard();

-- ---------- texto ----------
create or replace function public._wa_norm(p text) returns text language sql immutable as $$
  select trim(regexp_replace(regexp_replace(
    translate(lower(coalesce(p, '')), 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucaaaaaeeeeiiiiooooouuuuc'),
    '[^a-z0-9$/,. -]', ' ', 'g'), '\s+', ' ', 'g'), ' .,')
$$;

-- Número brasileiro no formato do CRM (DDD + número). O wa_id antigo de celular vem sem o 9.
create or replace function public._wa_national(p_wa_id text) returns text language plpgsql immutable as $$
declare v text := regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g');
begin
  if length(v) in (12, 13) and left(v, 2) = '55' then v := substr(v, 3); end if;
  if length(v) = 10 and substr(v, 3, 1) in ('6', '7', '8', '9') then v := left(v, 2) || '9' || substr(v, 3); end if;
  if v !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then return null; end if;
  return v;
end $$;

create or replace function public._wa_same_phone(a text, b text) returns boolean
language sql immutable set search_path = public as $$
  select a = b or (left(a, 2) = '55' and left(b, 2) = '55' and public._wa_national(a) = public._wa_national(b))
$$;

-- ---------- roteiro ----------
create or replace function public._wa_opts(variadic p text[]) returns jsonb language sql immutable as $$
  select jsonb_agg(jsonb_build_object('id', p[i], 'title', p[i + 1]) order by i)
    from generate_series(1, array_length(p, 1), 2) i
$$;

-- Limites do WhatsApp: até 3 botões (título ≤ 20) ou lista de até 10 linhas (título ≤ 24).
create or replace function public._wa_question(p_step text, p_company text, p_policy text)
returns jsonb language sql immutable as $$
  select case p_step
    when 'consent' then jsonb_build_object(
      'body', 'Olá! Você está falando com a ' || p_company || '. Somos uma distribuidora de alimentos congelados para empresas. '
        || 'Para indicar as melhores opções, posso fazer algumas perguntas rápidas?' || E'\n\n'
        || 'Usaremos suas respostas e seu telefone só para o atendimento comercial.'
        || coalesce(' Política de privacidade: ' || p_policy, '') || E'\n'
        || 'A qualquer momento, responda "atendente" para falar com alguém ou "parar" para não receber mensagens.',
      'options', public._wa_opts('consent:yes', 'Sim, pode', 'consent:human', 'Falar com alguém'))
    when 'phone' then jsonb_build_object('body', 'Qual é o seu telefone com DDD, para a equipe comercial falar com você?')
    when 'segment' then jsonb_build_object('body', 'Qual é o tipo do seu estabelecimento?', 'button', 'Ver opções',
      'options', public._wa_opts('seg:restaurante', 'Restaurante', 'seg:acaiteria', 'Açaiteria', 'seg:lanchonete', 'Lanchonete',
        'seg:cafeteria', 'Cafeteria', 'seg:mercado', 'Mercado/mercearia', 'seg:distribuidor', 'Distribuidor/revendedor', 'seg:outro', 'Outro'))
    when 'city' then jsonb_build_object('body', 'Em qual cidade e estado você está? Ex.: Santo André/SP')
    when 'products' then jsonb_build_object('body', 'Quais produtos interessam? Responda com os números, separados por vírgula (ex.: 1,3):' || E'\n'
        || '1. Açaí e sorvetes' || E'\n' || '2. Batatas congeladas' || E'\n' || '3. Coxinhas e salgados' || E'\n'
        || '4. Polpas de frutas' || E'\n' || '5. Outros congelados' || E'\n' || '6. Ainda estou conhecendo o catálogo')
    when 'volume' then jsonb_build_object('body', 'Quanto você costuma comprar por mês, aproximadamente?', 'button', 'Ver faixas',
      'options', public._wa_opts('vol:up_to_500', 'Até R$ 500', 'vol:500_1500', 'R$ 500–1.500', 'vol:1500_3000', 'R$ 1.500–3.000',
        'vol:3000_5000', 'R$ 3.000–5.000', 'vol:over_5000', 'Acima de R$ 5.000', 'vol:unknown', 'Ainda não sei'))
    when 'frequency' then jsonb_build_object('body', 'Com que frequência você compra?', 'button', 'Ver opções',
      'options', public._wa_opts('freq:weekly', 'Toda semana', 'freq:biweekly', 'A cada 15 dias', 'freq:monthly', 'Uma vez por mês',
        'freq:occasional', 'Compra eventual', 'freq:starting', 'Começando o negócio'))
    when 'name' then jsonb_build_object('body', 'Qual é o seu nome?')
    when 'business' then jsonb_build_object('body', 'E qual é o nome do estabelecimento?')
  end
$$;

-- Interpreta a resposta da etapa. Nulo = não entendida.
create or replace function public._wa_parse(p_step text, p_text text, p_reply text)
returns jsonb language plpgsql immutable set search_path = public as $$
declare
  t text := public._wa_norm(p_text);
  raw text := trim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g'));
  r text := coalesce(p_reply, '');
  n int := case when t ~ '^[1-9]$' then t::int end;
  v text; m text[]; uf text; city text; amount numeric; items text[] := '{}'; tok text;
  ufs constant text[] := array['AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA',
                               'PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'];
begin
  if p_step = 'consent' then
    if r = 'consent:yes' or n = 1 or t ~ '^(sim|s|ss|ok|okay|pode|claro|vamos|bora|beleza|blz|isso|com certeza|quero|aceito|positivo)( .*)?$' then return '{"value":true}'; end if;
    if r = 'consent:no' or t ~ '^(nao|n|agora nao|nao quero|nao obrigad[oa])$' then return '{"value":false}'; end if;
    return null;
  end if;

  if t ~ '^(nao sei|nao sei dizer|pular|nao quero informar|prefiro nao informar|nao tenho certeza)$' then return '{"value":"unknown","skipped":true}'; end if;

  if p_step = 'phone' then
    v := public._wa_national(p_text);
  elsif p_step = 'segment' then
    v := case when r like 'seg:%' then substr(r, 5)
      when n between 1 and 7 then (array['restaurante','acaiteria','lanchonete','cafeteria','mercado','distribuidor','outro'])[n]
      when t ~ 'acai' then 'acaiteria' when t ~ 'sorvet' then 'sorveteria' when t ~ 'restaurante|pizzaria|marmit' then 'restaurante'
      when t ~ 'lanch|hamburg' then 'lanchonete' when t ~ 'cafe|padaria' then 'cafeteria'
      when t ~ 'mercad|mercearia' then 'mercado' when t ~ 'distribu|revend|atacad' then 'distribuidor' when t ~ '^outros?$' then 'outro' end;
    if v not in ('restaurante','acaiteria','sorveteria','lanchonete','cafeteria','mercado','distribuidor','outro') then return null; end if;
  elsif p_step = 'city' then
    if length(raw) not between 2 and 90 or t !~ '[a-z]{2}' or t ~ '^(sim|nao|oi|ola|ok|bom dia|boa tarde|boa noite)$' then return null; end if;
    m := regexp_match(raw, '^(.*?)\s*(?:[/,\-–(]|\s)\s*([A-Za-z]{2})\)?\.?$');
    if m is not null and upper(m[2]) = any(ufs) and length(trim(m[1])) >= 2 then city := trim(m[1]); uf := upper(m[2]); else city := raw; end if;
    city := left(initcap(lower(city)), 80);
    city := replace(replace(replace(replace(replace(city, ' De ', ' de '), ' Da ', ' da '), ' Do ', ' do '), ' Das ', ' das '), ' Dos ', ' dos ');
    return jsonb_build_object('value', city, 'state', uf);
  elsif p_step = 'products' then
    for tok in select x from regexp_split_to_table(t, '\s*(,|/| e |\.)\s*|\s+(?=[1-6]\M)') x where x <> '' loop
      v := case when tok = '1' or tok ~ 'acai|sorvet' then 'acai_sorvetes' when tok = '2' or tok ~ 'batata' then 'batatas'
        when tok = '3' or tok ~ 'coxinha|salgad' then 'salgados' when tok = '4' or tok ~ 'polpa|fruta' then 'polpas'
        when tok = '5' or tok ~ '^outros?( congelados)?$' then 'outros' when tok = '6' or tok ~ 'conhec|catalogo' then 'catalogo' end;
      if v is not null and not v = any(items) then items := items || v; end if;
      if tok ~ '^(todos|tudo)$' then items := array['acai_sorvetes','batatas','salgados','polpas','outros']; end if;
    end loop;
    if cardinality(items) = 0 then return null; end if;
    return jsonb_build_object('value', to_jsonb(items));
  elsif p_step = 'volume' then
    v := case when r like 'vol:%' then substr(r, 5)
      when n between 1 and 6 then (array['up_to_500','500_1500','1500_3000','3000_5000','over_5000','unknown'])[n] end;
    if v is null then
      m := regexp_match(replace(t, '.', ''), '([0-9]+(?:,[0-9]+)?)\s*(mil|k)?');
      if t ~ '^acima' and t ~ '5' then v := 'over_5000';
      elsif m is not null and length(m[1]) <= 9 then
        amount := replace(m[1], ',', '.')::numeric * case when m[2] is not null then 1000 else 1 end;
        -- faixas ("500 a 1500"): vale o maior valor citado
        select greatest(amount, coalesce(max(replace(x[1], ',', '.')::numeric * case when x[2] is not null then 1000 else 1 end), 0)) into amount
          from regexp_matches(replace(t, '.', ''), '([0-9]{1,9}(?:,[0-9]+)?)\s*(mil|k)?', 'g') x;
        if amount >= 50 then
          v := case when amount <= 500 then 'up_to_500' when amount <= 1500 then '500_1500' when amount <= 3000 then '1500_3000'
                    when amount <= 5000 then '3000_5000' else 'over_5000' end;
        end if;
      end if;
    end if;
    if v not in ('up_to_500','500_1500','1500_3000','3000_5000','over_5000','unknown') then return null; end if;
  elsif p_step = 'frequency' then
    v := case when r like 'freq:%' then substr(r, 6)
      when n between 1 and 5 then (array['weekly','biweekly','monthly','occasional','starting'])[n]
      when t ~ 'quinz|15' then 'biweekly' when t ~ 'seman|diari|todo dia' then 'weekly' when t ~ '\mmes\M|mensal' then 'monthly'
      when t ~ 'eventual|as vezes|de vez em quando|raramente' then 'occasional' when t ~ 'comec|abrir|abrindo' then 'starting' end;
    if v not in ('weekly','biweekly','monthly','occasional','starting') then return null; end if;
  elsif p_step in ('name', 'business') then
    if length(raw) not between 2 and 120 or raw !~ '[[:alpha:]]' or t ~ '^(sim|nao|oi|ola|ok|bom dia|boa tarde|boa noite)$' then return null; end if;
    return jsonb_build_object('value', raw);
  end if;
  if v is null then return null; end if;
  return jsonb_build_object('value', v);
end $$;

-- ---------- internas ----------
create or replace function public._wa_settings(p_store uuid) returns public.whatsapp_settings
language plpgsql security definer set search_path = public as $$
declare v public.whatsapp_settings;
begin
  insert into public.whatsapp_settings(store_id) values (p_store) on conflict (store_id) do nothing;
  select * into v from public.whatsapp_settings where store_id = p_store;
  return v;
end $$;

create or replace function public._wa_queue(c public.whatsapp_conversations, p_body text, p_payload jsonb default null, p_author uuid default null)
returns void language sql security definer set search_path = public as $$
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, payload, author_id, status)
  values (c.store_id, c.id, 'out', p_body, p_payload, p_author, case when c.is_test then 'test' else 'queued' end)
$$;

create or replace function public._wa_ask(c public.whatsapp_conversations, p_prefix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(c.store_id); q jsonb; v_body text;
begin
  q := public._wa_question(c.step, s.company_name, s.privacy_policy_url);
  if q is null then return; end if;
  v_body := concat_ws(E'\n\n', p_prefix, q->>'body');
  perform public._wa_queue(c, v_body, case when q ? 'options' then q - 'body' end);
end $$;

create or replace function public._wa_notify_admins(c public.whatsapp_conversations, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if c.is_test then return; end if;
  perform public._notify(c.store_id, m.user_id, 'whatsapp', p_title, p_body, '/whatsapp?conversa=' || c.id)
     from public.store_members m where m.store_id = c.store_id and m.active and m.role::text = 'admin';
end $$;

create or replace function public._wa_covered(p_areas text[], p_city text, p_state text) returns boolean
language sql immutable set search_path = public as $$
  select cardinality(p_areas) = 0 or p_city is null or exists (
    select 1 from unnest(p_areas) a
     where case when position('/' in a) > 0
       then public._wa_norm(split_part(a, '/', 1)) = public._wa_norm(p_city)
            and (p_state is null or upper(trim(split_part(a, '/', 2))) = p_state)
       else (p_state is not null and upper(trim(a)) = p_state) or public._wa_norm(a) = public._wa_norm(p_city) end)
$$;

-- Cria ou completa o lead da conversa. Nunca sobrescreve informação já preenchida no CRM.
create or replace function public._wa_sync_lead(p_conv uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings; v_wa text; v_id uuid; v_new boolean := false; v_e164 text;
  v_name text; v_business text; v_city text; v_state text; v_segment text; v_products text[];
  v_no_name constant text := 'Contato do WhatsApp'; v_no_business constant text := 'Não informado';
begin
  select * into c from public.whatsapp_conversations where id = p_conv;
  s := public._wa_settings(c.store_id);
  -- o telefone vem da conversa; digitado só quando a Meta não o envia
  v_wa := public._wa_national(coalesce(c.phone, c.answers->'phone'->>'value'));
  v_e164 := '+' || coalesce(c.phone, '55' || v_wa);
  if v_wa is null then return; end if;   -- sem telefone brasileiro: fica só na conversa

  v_id := c.lead_id;
  if v_id is null and c.customer_id is null then
    perform pg_advisory_xact_lock(hashtextextended('lead:' || c.store_id::text, 0));
    select id into v_id from public.b2b_leads
     where store_id = c.store_id and is_test = c.is_test and public._wa_national(whatsapp) = v_wa
     order by (status not in ('won', 'lost')) desc, created_at desc limit 1;
    if v_id is null then
      -- já é cliente da loja: não vira lead de novo
      if not c.is_test then
        select id into c.customer_id from public.customers
         where store_id = c.store_id and (public._wa_national(phone_mobile) = v_wa or public._wa_national(phone_landline) = v_wa)
         order by active desc, created_at limit 1;
        if c.customer_id is not null then
          update public.whatsapp_conversations set customer_id = c.customer_id where id = c.id;
          perform public._wa_notify_admins(c, 'Cliente falou no WhatsApp', coalesce(c.profile_name, v_wa));
          return;
        end if;
      end if;
      insert into public.b2b_leads(store_id, origin, contact_name, business_name, whatsapp, source, campaign,
                                   qualification_status, phone_e164, whatsapp_contact_id, is_test)
      values (c.store_id, 'whatsapp', v_no_name, v_no_business, v_wa, c.source,
              nullif(left(concat_ws(' · ', c.referral->>'headline', c.referral->>'source_id'), 200), ''),
              c.qualification_status, v_e164, coalesce(c.bsuid, c.wa_id), c.is_test)
      returning id into v_id;
      v_new := true;
    end if;
    update public.whatsapp_conversations set lead_id = v_id where id = c.id;
    if not v_new then
      insert into public.commercial_activities(store_id, lead_id, kind, note)
      values (c.store_id, v_id, 'note', 'Contato pelo WhatsApp (' ||
        case c.source when 'meta_ads' then 'anúncio da Meta' when 'referral' then 'indicação de publicação' else 'orgânico' end || ').');
    end if;
  end if;
  if v_id is null then return; end if;

  v_name := c.answers->'name'->>'value';
  if length(v_name) < 3 then v_name := v_name || ' (WhatsApp)'; end if;
  if v_name = 'unknown' or c.answers->'name' ? 'skipped' then v_name := null; end if;
  v_business := case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end;
  v_city := case when c.answers->'city' ? 'skipped' then null else c.answers->'city'->>'value' end;
  v_state := c.answers->'city'->>'state';
  v_segment := case when c.answers->'segment' ? 'skipped' then null else c.answers->'segment'->>'value' end;
  if c.answers->'products' is not null and not c.answers->'products' ? 'skipped' then
    v_products := array(select jsonb_array_elements_text(c.answers->'products'->'value'));
  end if;

  update public.b2b_leads set
    contact_name = case when contact_name = v_no_name then coalesce(v_name, contact_name) else contact_name end,
    business_name = case when business_name = v_no_business then coalesce(v_business, business_name) else business_name end,
    segment = coalesce(segment, v_segment),
    city = coalesce(city, v_city),
    state = coalesce(state, v_state),
    interested_products = coalesce(v_products, interested_products),
    monthly_purchase_range = coalesce(c.answers->'volume'->>'value', monthly_purchase_range),
    purchase_frequency = coalesce(c.answers->'frequency'->>'value', purchase_frequency),
    has_business = coalesce(has_business, case when c.answers->'frequency'->>'value' = 'starting' then 'planning' end),
    qualification_status = c.qualification_status,
    phone_e164 = coalesce(phone_e164, v_e164),
    whatsapp_contact_id = coalesce(whatsapp_contact_id, c.bsuid, c.wa_id),
    out_of_coverage = not public._wa_covered(s.coverage_areas, coalesce(city, v_city), coalesce(state, v_state)),
    consent_at = coalesce(consent_at, c.consent_at),
    consent_version = coalesce(consent_version, c.privacy_notice_version)
  where id = v_id;
end $$;

create or replace function public._wa_handoff(p_conv uuid, p_reason text, p_message text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  update public.whatsapp_conversations
     set mode = 'human', qualification_status = 'needs_human', handoff_reason = p_reason, invalid_count = 0, opted_out_at = null
   where id = p_conv returning * into c;
  perform public._wa_queue(c, p_message);
  perform public._wa_sync_lead(p_conv);
  perform public._wa_notify_admins(c, 'WhatsApp: atendimento humano', coalesce(c.answers->'name'->>'value', c.profile_name, c.wa_id) || ' · ' || p_reason);
end $$;

-- Processa uma mensagem recebida. Repetições (mesmo id) não têm efeito.
create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_steps constant text[] := array['consent','phone','segment','city','products','volume','frequency','name','business','done'];
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait constant text := 'Certo! Vou chamar alguém da nossa equipe para continuar o atendimento por aqui.';
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'name', 'business')
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Pronto, não enviaremos mais mensagens. Se quiser voltar, responda "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta! Se precisar, responda "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo. Vou chamar alguém da nossa equipe para falar com você.');
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já recebemos suas informações. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = 'consent', answers = '{}', invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Que bom te ver de novo! Vamos continuar de onde paramos.');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        perform public._wa_ask(c, case when p_type in ('text', 'interactive', 'button') then 'Não entendi. Pode responder de novo?'
                                       else 'Por aqui só consigo ler texto.' end);
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set step = case when phone is null then 'phone' else 'segment' end, invalid_count = 0, consent_at = now(),
               privacy_notice_version = s.privacy_notice_version, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas! Se mudar de ideia, responda "começar". Para falar com alguém, responda "atendente".');
      end if;
    else
      v_next := v_steps[array_position(v_steps, c.step) + 1];
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = v_next, invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Obrigado! Recebemos suas informações. Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.');
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

-- Conversas paradas no meio do questionário passam a "incompleto".
create or replace function public._wa_sweep(p_store uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(p_store);
begin
  with stale as (
    update public.whatsapp_conversations set qualification_status = 'incomplete'
     where store_id = p_store and mode = 'bot' and qualification_status = 'in_progress' and step not in ('done', 'declined')
       and last_inbound_at < now() - make_interval(hours => s.session_timeout_hours)
    returning lead_id)
  update public.b2b_leads set qualification_status = 'incomplete'
   where id in (select lead_id from stale) and qualification_status = 'in_progress';
end $$;

-- ---------- Edge Functions (service_role) ----------
create or replace function public._wa_store(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  -- sem WHATSAPP_STORE_ID, vale a loja que já recebe os leads do site
  select id into v from public.stores where case when p_store is null then receives_site_leads else id = p_store end;
  if v is null then raise exception 'Loja da integração não encontrada.' using errcode = 'P0002'; end if;
  return v;
end $$;

create or replace function public.wa_ingest(
  p_store uuid, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text default null, p_profile text default null, p_referral jsonb default null, p_sent_at timestamptz default null,
  p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store);
begin
  perform public._wa_settings(v_store);
  update public.whatsapp_settings set last_webhook_at = now() where store_id = v_store;
  return public._wa_process(v_store, false, p_wa_id, p_message_id, p_type, p_text, p_reply_id, p_profile, p_referral, p_sent_at, p_user_id);
end $$;

-- Pega a fila de uma conversa (uma vez só), respeitando opt-out e a janela de 24h da Meta.
create or replace function public.wa_claim_outbox(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v jsonb;
begin
  select * into c from public.whatsapp_conversations where id = p_conversation for update;
  if not found or c.is_test then return '[]'::jsonb; end if;
  update public.whatsapp_messages set status = 'failed', error = 'Fora da janela de 24 horas.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is null
     and (c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours');
  update public.whatsapp_messages set status = 'failed', error = 'O contato pediu para não receber mensagens.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is not null and c.opted_out_at is not null;
  with claimed as (
    update public.whatsapp_messages set status = 'sending', attempts = attempts + 1, updated_at = now()
     where conversation_id = c.id and status = 'queued'
    returning id, body, payload, template)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'to', c.phone, 'recipient', c.bsuid, 'body', body, 'payload', payload, 'template', template) order by id), '[]'::jsonb)
    into v from claimed;
  return v;
end $$;

create or replace function public.wa_mark_sent(p_message bigint, p_ok boolean, p_wa_message_id text default null,
  p_error text default null, p_retry boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  update public.whatsapp_messages
     set status = case when p_ok then 'sent' when p_retry and attempts < 3 then 'queued' else 'failed' end,
         wa_message_id = coalesce(p_wa_message_id, wa_message_id), error = left(p_error, 300), updated_at = now()
   where id = p_message and status = 'sending' returning store_id into v_store;
  if v_store is null then return; end if;
  if p_ok then
    update public.whatsapp_settings set last_success_at = clock_timestamp() where store_id = v_store;
  else
    update public.whatsapp_settings set last_error_at = clock_timestamp(), last_error = left(p_error, 300) where store_id = v_store;
  end if;
end $$;

-- Avisos de entrega da Meta.
create or replace function public.wa_mark_status(p_wa_message_id text, p_status text, p_error text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  if p_status not in ('sent', 'delivered', 'read', 'failed') then return; end if;
  update public.whatsapp_messages set status = p_status, error = left(p_error, 300), updated_at = now()
   where wa_message_id = p_wa_message_id and direction = 'out'
     and array_position(array['sending','sent','delivered','read','failed'], p_status)
         > array_position(array['sending','sent','delivered','read','failed'], status)
  returning store_id into v_store;
  if v_store is not null and p_status = 'failed' then
    update public.whatsapp_settings set last_error_at = clock_timestamp(), last_error = left(p_error, 300) where store_id = v_store;
  end if;
end $$;

create or replace function public.wa_record_check(p_store uuid, p_ok boolean, p_detail text)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store);
begin
  perform public._wa_settings(v_store);
  update public.whatsapp_settings set last_check_at = clock_timestamp(), last_check_ok = p_ok, last_check_detail = left(p_detail, 500),
         last_success_at = case when p_ok then clock_timestamp() else last_success_at end,
         last_error_at = case when p_ok then last_error_at else clock_timestamp() end,
         last_error = case when p_ok then last_error else left(p_detail, 300) end
   where store_id = v_store;
end $$;

-- ---------- administrador ----------
create or replace function public.wa_store(p_store uuid default null) returns uuid
language sql stable security definer set search_path = public as $$ select public._wa_store(p_store) $$;

create or replace function public._wa_require_conv(p_store uuid, p_id uuid) returns public.whatsapp_conversations
language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  perform public._require_role(p_store, true);
  select * into c from public.whatsapp_conversations where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Conversa não encontrada.' using errcode = 'P0002'; end if;
  return c;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text;
begin
  perform public._require_role(p_store, true);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', to_jsonb(s),
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;

create or replace function public.admin_wa_conversation(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  return jsonb_build_object('conversation', to_jsonb(c),
    'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false),
    'assigned_name', (select full_name from public.profiles where id = c.assigned_to),
    'representative_name', (select name from public.representatives where id = public._wa_rep(c.lead_id, c.customer_id)),
    'messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'store_id' - 'conversation_id' order by m.id), '[]'::jsonb)
                   from (select m.*, p.full_name as author_name from public.whatsapp_messages m
                          left join public.profiles p on p.id = m.author_id
                         where m.conversation_id = c.id order by m.id desc limit 300) m));
end $$;

create or replace function public.admin_wa_save_settings(p_store uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_enabled boolean; v_url text := nullif(trim(coalesce(p_data->>'privacy_policy_url', '')), '');
begin
  perform public._require_role(p_store, true);
  perform public._wa_settings(p_store);
  v_enabled := coalesce((p_data->>'enabled')::boolean, false);
  if v_enabled and v_url is null then
    raise exception 'Informe o link da política de privacidade antes de ligar as respostas automáticas.' using errcode = '22023';
  end if;
  begin
    update public.whatsapp_settings set enabled = v_enabled,
      company_name = trim(coalesce(p_data->>'company_name', company_name)),
      privacy_policy_url = v_url,
      privacy_notice_version = trim(coalesce(nullif(p_data->>'privacy_notice_version', ''), privacy_notice_version)),
      coverage_areas = array(select trim(x) from jsonb_array_elements_text(coalesce(p_data->'coverage_areas', '[]'::jsonb)) x
                              where length(trim(x)) between 2 and 90 limit 100),
      session_timeout_hours = coalesce((p_data->>'session_timeout_hours')::int, session_timeout_hours),
      updated_at = now()
     where store_id = p_store;
  exception when check_violation then
    raise exception 'Revise a configuração: o link deve começar com https:// e o prazo ficar entre 1 e 168 horas.' using errcode = '22023';
  end;
  perform public._audit(p_store, 'whatsapp_settings', 'whatsapp_settings', p_store, jsonb_build_object('enabled', v_enabled));
end $$;

create or replace function public.admin_wa_take(p_store uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  update public.whatsapp_conversations set mode = 'human', assigned_to = auth.uid(), updated_at = now(),
         handoff_reason = coalesce(handoff_reason, 'assumido pela equipe') where id = c.id;
  if c.lead_id is not null then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
    values (p_store, c.lead_id, auth.uid(), 'note', 'Assumiu o atendimento no WhatsApp.');
  end if;
end $$;

-- Volta ao bot: retoma a pergunta pendente, se a janela de 24h permitir.
create or replace function public.admin_wa_release(p_store uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  if c.mode <> 'human' then return; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  update public.whatsapp_conversations set mode = 'bot', assigned_to = null, handoff_reason = null, invalid_count = 0, updated_at = now(),
         qualification_status = case
           when step = 'done' then case when finished_at is not null and exists (
             select 1 where not coalesce(answers->'business' ? 'skipped', true) and not coalesce(answers->'city' ? 'skipped', true)
               and not coalesce(answers->'products' ? 'skipped', true)
               and (coalesce(answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(answers->'frequency'->>'value', 'unknown') <> 'unknown'))
             then 'qualified' else 'incomplete' end
           when step = 'declined' then 'incomplete' else 'in_progress' end
   where id = c.id returning * into c;
  if c.lead_id is not null then
    update public.b2b_leads set qualification_status = c.qualification_status where id = c.lead_id;
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
    values (p_store, c.lead_id, auth.uid(), 'note', 'Devolveu o atendimento ao bot.');
  end if;
  if c.step not in ('done', 'declined') and c.last_inbound_at > now() - interval '24 hours' then
    perform public._wa_ask(c, 'Vamos continuar?');
  end if;
end $$;

create or replace function public.admin_wa_send(p_store uuid, p_id uuid, p_text text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  if length(trim(coalesce(p_text, ''))) not between 1 and 1000 then
    raise exception 'Escreva uma mensagem com até 1000 caracteres.' using errcode = '22023';
  end if;
  if c.mode <> 'human' then raise exception 'Assuma o atendimento antes de responder.' using errcode = 'P0001'; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours' then
    raise exception 'Passaram 24 horas desde a última mensagem do contato. A Meta só permite responder com um modelo aprovado.' using errcode = 'P0001';
  end if;
  perform public._wa_queue(c, trim(p_text), null, auth.uid());
  update public.whatsapp_conversations set updated_at = now() where id = c.id;
end $$;

-- Simulador: mesmo motor, marcado como teste; nada é enviado.
create or replace function public.admin_wa_simulate(p_store uuid, p_phone text, p_text text,
  p_reply_id text default null, p_from_ad boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone);
begin
  perform public._require_role(p_store, true);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  return public._wa_process(p_store, true, '55' || v_wa, 'test-' || gen_random_uuid(),
    case when p_reply_id is null then 'text' else 'interactive' end, p_text, p_reply_id, 'Teste',
    case when p_from_ad then jsonb_build_object('source_type', 'ad', 'source_id', 'anuncio-teste', 'headline', 'Anúncio de teste') end, now());
end $$;

create or replace function public.admin_wa_clear_tests(p_store uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform public._require_role(p_store, true);
  delete from public.commercial_activities where lead_id in (select id from public.b2b_leads where store_id = p_store and is_test);
  delete from public.whatsapp_conversations where store_id = p_store and is_test;
  delete from public.b2b_leads where store_id = p_store and is_test;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------- conversas iniciadas pela equipe ----------
create or replace function public.wa_save_templates(p_store uuid, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store); v_n int;
begin
  delete from public.whatsapp_templates where store_id = v_store;
  insert into public.whatsapp_templates(store_id, name, language, category, body, header, footer, variables, supported)
  select v_store, x->>'name', x->>'language', x->>'category', x->>'body', x->>'header', x->>'footer',
         coalesce(x->'variables', '[]'::jsonb), coalesce((x->>'supported')::boolean, false)
    from jsonb_array_elements(p_items) x
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_wa_templates(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'store_id' order by t.name, t.language), '[]'::jsonb)
            from public.whatsapp_templates t where t.store_id = p_store);
end $$;

-- O que já existe para este telefone: lead, cliente e conversa.
create or replace function public.admin_wa_lookup(p_store uuid, p_phone text, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone); l public.b2b_leads; cu public.customers; c public.whatsapp_conversations;
begin
  perform public._require_role(p_store, true);
  if v_wa is null then return jsonb_build_object('valid', false); end if;
  if p_lead is not null then select * into l from public.b2b_leads where id = p_lead and store_id = p_store and not is_test;
  else select * into l from public.b2b_leads where store_id = p_store and not is_test and public._wa_national(whatsapp) = v_wa
        order by (status not in ('won', 'lost')) desc, created_at desc limit 1; end if;
  if p_customer is not null then select * into cu from public.customers where id = p_customer and store_id = p_store;
  else select * into cu from public.customers where store_id = p_store
         and (id = l.customer_id or public._wa_national(phone_mobile) = v_wa or public._wa_national(phone_landline) = v_wa)
        order by (id is not distinct from l.customer_id) desc, active desc, created_at limit 1; end if;
  select * into c from public.whatsapp_conversations
   where store_id = p_store and not is_test and public._wa_same_phone(phone, '55' || v_wa) order by updated_at desc limit 1;
  return jsonb_build_object('valid', true,
    'lead', case when l.id is not null then jsonb_build_object('id', l.id, 'contact_name', l.contact_name, 'business_name', l.business_name) end,
    'customer', case when cu.id is not null then jsonb_build_object('id', cu.id, 'code', cu.code, 'name', cu.name, 'contact_name', cu.contact_name) end,
    'conversation', case when c.id is not null then jsonb_build_object('id', c.id, 'opted_out', c.opted_out_at is not null,
      'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false)) end,
    'representative_name', (select name from public.representatives where id = public._wa_rep(coalesce(c.lead_id, l.id), coalesce(c.customer_id, cu.id))));
end $$;

/* Abre (ou reaproveita) a conversa e, se pedido, enfileira um modelo aprovado.
   p_data: phone, name, company, representative_id, lead_id, customer_id,
           template {name, language, values: {"body": [...], "header": [...]}}, opt_in, request_id */
create or replace function public.admin_wa_start(p_store uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_wa text := public._wa_national(p_data->>'phone');
  v_look jsonb; c public.whatsapp_conversations; t public.whatsapp_templates;
  v_lead uuid; v_customer uuid; v_rep uuid := nullif(p_data->>'representative_id', '')::uuid;
  v_req uuid := nullif(p_data->>'request_id', '')::uuid;
  v_name text := trim(coalesce(p_data->>'name', ''));
  v_tpl jsonb := nullif(p_data->'template', 'null'::jsonb);
  v_var jsonb; v_value text; v_params jsonb; v_components jsonb := '[]'::jsonb;
  v_body text; v_header text; v_i int; v_created boolean := false; v_comp text;
begin
  perform public._require_role(p_store, true);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || v_wa || ':false', 0));
  if v_req is not null and exists (select 1 from public.whatsapp_messages where request_id = v_req and store_id = p_store) then
    return jsonb_build_object('conversation_id', (select conversation_id from public.whatsapp_messages where request_id = v_req), 'duplicate', true);
  end if;

  v_look := public.admin_wa_lookup(p_store, v_wa, nullif(p_data->>'lead_id', '')::uuid, nullif(p_data->>'customer_id', '')::uuid);
  v_lead := (v_look->'lead'->>'id')::uuid;
  v_customer := (v_look->'customer'->>'id')::uuid;
  if v_lead is null and v_customer is null then
    if v_rep is not null and not public._rep_assignable(p_store, v_rep) then
      raise exception 'Representante inválido ou inativo.' using errcode = '22023';
    end if;
    v_lead := public._save_lead(p_store, null, jsonb_build_object('contact_name', v_name, 'whatsapp', v_wa,
      'business_name', coalesce(nullif(trim(p_data->>'company'), ''), 'Não informado')), v_rep, 'admin');
    update public.b2b_leads set source = 'manual', phone_e164 = '+55' || v_wa where id = v_lead;
    v_created := true;
  end if;

  select * into c from public.whatsapp_conversations where id = (v_look->'conversation'->>'id')::uuid for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, profile_name, lead_id, customer_id, source,
                                              mode, qualification_status, assigned_to)
    values (p_store, '55' || v_wa, '55' || v_wa, nullif(left(v_name, 120), ''), v_lead, v_customer, 'manual',
            'human', 'needs_human', auth.uid())
    returning * into c;
  else
    update public.whatsapp_conversations set lead_id = coalesce(lead_id, v_lead), customer_id = coalesce(customer_id, v_customer),
           updated_at = now() where id = c.id returning * into c;
  end if;

  if v_tpl is not null then
    if c.opted_out_at is not null then
      raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001';
    end if;
    if not coalesce((p_data->>'opt_in')::boolean, false) then
      raise exception 'Confirme que o contato autorizou receber mensagens pelo WhatsApp.' using errcode = '22023';
    end if;
    select * into t from public.whatsapp_templates
     where store_id = p_store and name = v_tpl->>'name' and language = v_tpl->>'language' and supported;
    if not found then raise exception 'Modelo não aprovado ou não disponível. Atualize a lista.' using errcode = 'P0001'; end if;

    v_body := t.body; v_header := t.header;
    foreach v_comp in array array['header', 'body'] loop
      v_params := '[]'::jsonb; v_i := 0;
      for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = v_comp loop
        v_value := trim(coalesce(v_tpl->'values'->v_comp->>v_i, ''));
        if length(v_value) not between 1 and 500 or v_value ~ '[\n\r\t]' then
          raise exception 'Preencha todos os campos do modelo, em uma linha e com até 500 caracteres.' using errcode = '22023';
        end if;
        v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
          || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
        if v_comp = 'body' then v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
        else v_header := replace(v_header, '{{' || (v_var->>'key') || '}}', v_value); end if;
        v_i := v_i + 1;
      end loop;
      if v_i > 0 then v_components := v_components || jsonb_build_array(jsonb_build_object('type', v_comp, 'parameters', v_params)); end if;
    end loop;

    insert into public.whatsapp_messages(store_id, conversation_id, direction, body, author_id, status, request_id, template)
    values (p_store, c.id, 'out', concat_ws(E'\n\n', v_header, v_body, t.footer), auth.uid(), 'queued', v_req,
            jsonb_build_object('name', t.name, 'language', t.language, 'components', v_components));
    -- quem inicia o contato cuida dele: o bot não responde no lugar
    update public.whatsapp_conversations set mode = 'human', assigned_to = auth.uid(), opt_in_at = now(), opt_in_by = auth.uid(),
           handoff_reason = coalesce(handoff_reason, 'contato iniciado pela equipe') where id = c.id;
    if c.lead_id is not null then
      insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
      values (p_store, c.lead_id, auth.uid(), 'note', 'Iniciou contato pelo WhatsApp (modelo ' || t.name || ').');
    end if;
  end if;
  return jsonb_build_object('conversation_id', c.id, 'created_contact', v_created);
end $$;

-- ---------- permissões ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_wa\_%' or p.proname like 'wa\_%' or p.proname like 'admin\_wa\_%' or p.proname in ('tg_b2b_leads_test_guard', 'tg_wa_message_rep', 'tg_wa_conversation_linked'))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'admin\_wa\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname like 'wa\_%' then execute format('grant execute on function %s to service_role', f.sig); end if;
  end loop;
end $$;

-- Indicadores comerciais ignoram os leads do simulador.
create or replace function public._commercial_metrics(
  p_store uuid, p_rep uuid, p_from date, p_to date,
  p_lead_status text, p_origin text, p_order_status text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_unit text; v_res jsonb; v_tz constant text := 'America/Sao_Paulo';
begin
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 1100 then
    raise exception 'Período inválido (máximo de 3 anos).' using errcode = '22023';
  end if;
  v_unit := case when p_to - p_from <= 45 then 'day' else 'month' end;

  with leads as (
    select l.representative_id as rep, l.status, l.customer_id,
           (coalesce(l.assigned_at, l.created_at) at time zone v_tz)::date as entered,
           case when l.customer_id is not null then (coalesce(l.converted_at, l.status_changed_at, l.created_at) at time zone v_tz)::date end as converted
      from public.b2b_leads l
     where l.store_id = p_store and not l.is_test and (p_rep is null or l.representative_id = p_rep)
       and (p_lead_status is null or l.status = p_lead_status) and (p_origin is null or l.origin = p_origin)
  ), ords as (
    select o.representative_id as rep, o.status, o.total, o.approved_at, (o.submitted_at at time zone v_tz)::date as sent
      from public.orders o
     where o.store_id = p_store and o.status <> 'DRAFT' and (p_rep is null or o.representative_id = p_rep)
       and (p_order_status is null or o.status = p_order_status)
  ), sent as (
    select * from ords where sent between p_from and p_to
  ), sold as (
    select s.representative_id as rep, s.total, (s.sold_at at time zone v_tz)::date as day
      from public.sales s
     where s.store_id = p_store and s.status = 'confirmed' and s.representative_id is not null
       and (p_rep is null or s.representative_id = p_rep)
       and (s.sold_at at time zone v_tz)::date between p_from and p_to
  ), buckets as (
    select d::date as bucket
      from generate_series(date_trunc(v_unit, p_from::timestamp), p_to::timestamp, ('1 ' || v_unit)::interval) d
  ), custs as (
    select representative_id as rep from public.customers
     where store_id = p_store and active and representative_id is not null and (p_rep is null or representative_id = p_rep)
  )
  select jsonb_build_object(
    'unit', v_unit,
    -- situação atual (não depende do período)
    'now', jsonb_build_object(
      'leads_assigned', (select count(*) from leads where rep is not null),
      'leads_unassigned', (select count(*) from leads where rep is null and status not in ('won', 'lost')),
      'leads_negotiating', (select count(*) from leads where rep is not null and status = 'qualified'),
      'leads_converted', (select count(*) from leads where rep is not null and customer_id is not null),
      'active_customers', (select count(*) from custs),
      'pending_orders', (select count(*) from ords where status = 'PENDING_APPROVAL'),
      'approved_orders', (select count(*) from ords where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED'))),
    'period', jsonb_build_object(
      'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to),
      'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to),
      -- dos leads que entraram no período, quantos já viraram cliente
      'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(customer_id) / count(*), 1) end
                            from leads where rep is not null and entered between p_from and p_to),
      'orders_sent', (select count(*) from sent),
      'orders_pending', (select count(*) from sent where status = 'PENDING_APPROVAL'),
      'orders_approved', (select count(*) from sent where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
      'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED')),
      'sales_count', (select count(*) from sold),
      'sales_value', (select coalesce(sum(total), 0) from sold)),
    'series', (select coalesce(jsonb_agg(jsonb_build_object('bucket', b.bucket,
        'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to and date_trunc(v_unit, entered::timestamp)::date = b.bucket),
        'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to and date_trunc(v_unit, converted::timestamp)::date = b.bucket),
        'orders', (select count(*) from sent where date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED') and date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'sales_value', (select coalesce(sum(total), 0) from sold where date_trunc(v_unit, day::timestamp)::date = b.bucket)
      ) order by b.bucket), '[]'::jsonb) from buckets b),
    'by_rep', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name,
        'active', public._rep_assignable(r.store_id, r.id) and r.user_id is not null,
        'leads', (select count(*) from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'converted', (select count(*) from leads l where l.rep = r.id and l.converted between p_from and p_to),
        'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(l.customer_id) / count(*), 1) end
                              from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'customers', (select count(*) from custs c where c.rep = r.id),
        'orders_pending', (select count(*) from ords o where o.rep = r.id and o.status = 'PENDING_APPROVAL'),
        'orders_approved', (select count(*) from sent o where o.rep = r.id and o.status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
        'orders_value', (select coalesce(sum(o.total), 0) from sent o where o.rep = r.id and o.status not in ('REJECTED', 'CANCELLED')),
        'sales_count', (select count(*) from sold s where s.rep = r.id),
        'sales_value', (select coalesce(sum(s.total), 0) from sold s where s.rep = r.id)
      ) order by r.name), '[]'::jsonb)
      from public.representatives r where r.store_id = p_store and (p_rep is null or r.id = p_rep))
  ) into v_res;
  return v_res;
end $$;

-- =====================================================================
-- Açaí Everest — Migration 037: anexos no WhatsApp (PDF, imagem, áudio)
-- Arquivos num bucket privado, na pasta {store_id}/{conversation_id}/.
-- Só administradores da loja leem e enviam; a Edge Function usa service_role.
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('whatsapp-media', 'whatsapp-media', false, 16777216, null)
on conflict (id) do nothing;

create policy whatsapp_media_admin_read on storage.objects for select to authenticated
  using (bucket_id = 'whatsapp-media' and public.is_store_admin(((storage.foldername(name))[1])::uuid));
create policy whatsapp_media_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'whatsapp-media' and public.is_store_admin(((storage.foldername(name))[1])::uuid));

-- {kind, path, mime, filename, size, voice, caption, meta_id}
alter table public.whatsapp_messages add column media jsonb;

create or replace function public.admin_wa_send_media(p_store uuid, p_id uuid, p_path text, p_mime text, p_name text,
  p_size int, p_voice boolean default false, p_caption text default null, p_request_id uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v_kind text; v_caption text := nullif(trim(coalesce(p_caption, '')), '');
  v_name text := left(coalesce(nullif(trim(p_name), ''), 'arquivo'), 200);
begin
  c := public._wa_require_conv(p_store, p_id);
  if p_request_id is not null and exists (select 1 from public.whatsapp_messages where request_id = p_request_id) then return; end if;
  if c.mode <> 'human' then raise exception 'Assuma o atendimento antes de responder.' using errcode = 'P0001'; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours' then
    raise exception 'Passaram 24 horas desde a última mensagem do contato. A Meta só permite responder com um modelo aprovado.' using errcode = 'P0001';
  end if;
  v_kind := case
    when p_mime in ('image/jpeg', 'image/png') then 'image'
    when p_mime in ('audio/ogg', 'audio/mpeg', 'audio/mp4', 'audio/aac', 'audio/amr') then 'audio'
    when p_mime in ('application/pdf', 'text/plain', 'application/msword', 'application/vnd.ms-excel', 'application/vnd.ms-powerpoint',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'application/vnd.openxmlformats-officedocument.presentationml.presentation') then 'document' end;
  if v_kind is null then raise exception 'Este tipo de arquivo não é aceito pelo WhatsApp.' using errcode = '22023'; end if;
  if coalesce(p_size, 0) <= 0 or p_size > (case when v_kind = 'image' then 5242880 else 16777216 end) then
    raise exception 'Arquivo grande demais: o limite é 5 MB para imagens e 16 MB para os demais.' using errcode = '22023';
  end if;
  if length(coalesce(v_caption, '')) > 1000 then raise exception 'A legenda passa de 1000 caracteres.' using errcode = '22023'; end if;
  -- o caminho precisa ser desta conversa e o arquivo precisa existir
  if p_path is null or p_path not like p_store::text || '/' || c.id::text || '/%' or p_path like '%..%'
     or not exists (select 1 from storage.objects where bucket_id = 'whatsapp-media' and name = p_path) then
    raise exception 'Arquivo não encontrado. Anexe novamente.' using errcode = '22023';
  end if;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, media, author_id, request_id, status)
  values (c.store_id, c.id, 'out',
    coalesce(v_caption, case v_kind when 'image' then '[Imagem]' when 'audio' then case when p_voice then '[Mensagem de voz]' else '[Áudio]' end else '[Documento] ' || v_name end),
    jsonb_strip_nulls(jsonb_build_object('kind', v_kind, 'path', p_path, 'mime', p_mime, 'filename', v_name, 'size', p_size,
      'voice', v_kind = 'audio' and p_mime = 'audio/ogg' and coalesce(p_voice, false), 'caption', case when v_kind <> 'audio' then v_caption end)),
    auth.uid(), p_request_id, case when c.is_test then 'test' else 'queued' end);
  update public.whatsapp_conversations set updated_at = now() where id = c.id;
end $$;

-- Anexo recebido: guarda o que a Meta informou e, depois do download, o caminho do arquivo.
create or replace function public.wa_set_media(p_wa_message_id text, p_media jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  update public.whatsapp_messages
     set media = case when media ? 'path' then media else coalesce(media, '{}'::jsonb) || p_media end, updated_at = now()
   where wa_message_id = p_wa_message_id and direction = 'in'
  returning jsonb_build_object('store_id', store_id, 'conversation_id', conversation_id, 'media', media) into v;
  return v;
end $$;

revoke all on function public.admin_wa_send_media(uuid, uuid, text, text, text, int, boolean, text, uuid) from public, anon;
grant execute on function public.admin_wa_send_media(uuid, uuid, text, text, text, int, boolean, text, uuid) to authenticated;
revoke all on function public.wa_set_media(text, jsonb) from public, anon, authenticated;
grant execute on function public.wa_set_media(text, jsonb) to service_role;

create or replace function public.wa_claim_outbox(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v jsonb;
begin
  select * into c from public.whatsapp_conversations where id = p_conversation for update;
  if not found or c.is_test then return '[]'::jsonb; end if;
  update public.whatsapp_messages set status = 'failed', error = 'Fora da janela de 24 horas.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is null
     and (c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours');
  update public.whatsapp_messages set status = 'failed', error = 'O contato pediu para não receber mensagens.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is not null and c.opted_out_at is not null;
  with claimed as (
    update public.whatsapp_messages set status = 'sending', attempts = attempts + 1, updated_at = now()
     where conversation_id = c.id and status = 'queued'
    returning id, body, payload, template, media)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'to', c.phone, 'recipient', c.bsuid, 'body', body, 'payload', payload, 'template', template, 'media', media) order by id), '[]'::jsonb)
    into v from claimed;
  return v;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text;
begin
  perform public._require_role(p_store, true);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', to_jsonb(s),
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'last_direction', (select direction from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;

-- =====================================================================
-- Açaí Everest — Migration 038: follow-up automático pelo WhatsApp
-- Reaproveita conversas, mensagens, modelos e envio da 036/037.
-- Nada é enviado enquanto follow_up_settings.sending_enabled estiver desligado.
-- =====================================================================
create table public.follow_up_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  sending_enabled boolean not null default false,
  send_days int[] not null default '{1,2,3,4,5}',        -- 1 = segunda … 7 = domingo
  start_time time not null default '09:00',
  end_time time not null default '18:00',
  min_hours_between int not null default 20 check (min_hours_between between 1 and 720),
  max_per_contact_30d int not null default 4 check (max_per_contact_30d between 1 and 30),
  attribution_days int not null default 7 check (attribution_days between 1 and 60),
  reps_can_manage boolean not null default true,
  updated_at timestamptz not null default now()
);

create table public.follow_up_automations (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 80),
  status text not null default 'draft' check (status in ('draft', 'active', 'paused', 'archived')),
  trigger_kind text not null check (trigger_kind in ('lead_no_reply', 'quote_sent', 'interest_no_purchase', 'repurchase')),
  filters jsonb not null default '{}'::jsonb,            -- segment, city, product, stage, representative_id
  fallbacks jsonb not null default '{}'::jsonb,          -- valor usado quando a variável está vazia
  require_approval boolean not null default true,
  pause_on_manual boolean not null default true,
  activated_at timestamptz,                              -- só entram eventos a partir daqui
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index follow_up_automations_store_idx on public.follow_up_automations(store_id, status);

create table public.follow_up_steps (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  automation_id uuid not null references public.follow_up_automations(id) on delete cascade,
  position int not null check (position between 1 and 10),
  delay_hours int not null check (delay_hours between 0 and 8760),  -- desde o gatilho ou a etapa anterior
  at_time time,
  message text check (message is null or length(message) <= 1000),  -- texto livre, só dentro da janela de 24h
  template_name text,
  template_language text,
  variables jsonb not null default '{}'::jsonb,          -- {"header": ["empresa"], "body": ["nome", "nome_vendedor"]}
  unique (automation_id, position)
);

create table public.follow_up_executions (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  automation_id uuid not null references public.follow_up_automations(id) on delete cascade,
  conversation_id uuid references public.whatsapp_conversations(id) on delete cascade,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  representative_id uuid references public.representatives(id) on delete set null,
  phone text,                                            -- dígitos com 55
  contact_label text not null,
  anchor_key text not null,                              -- o mesmo evento não entra duas vezes
  anchor_at timestamptz not null,
  status text not null default 'scheduled'
    check (status in ('scheduled', 'awaiting_approval', 'paused', 'completed', 'cancelled', 'blocked', 'error')),
  next_position int,
  next_run_at timestamptz,
  stop_reason text,
  result text check (result is null or length(result) <= 1000),
  is_test boolean not null default false,
  replied_at timestamptz,
  converted_at timestamptz,
  converted_value numeric(14,2),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (automation_id, anchor_key)
);
create index follow_up_executions_due_idx on public.follow_up_executions(store_id, next_run_at) where status = 'scheduled';
create index follow_up_executions_conv_idx on public.follow_up_executions(conversation_id);
create index follow_up_executions_customer_idx on public.follow_up_executions(customer_id) where customer_id is not null;
create index follow_up_executions_lead_idx on public.follow_up_executions(lead_id) where lead_id is not null;

create table public.follow_up_jobs (
  id uuid primary key default gen_random_uuid(),          -- também é o request_id da mensagem (nunca envia duas vezes)
  store_id uuid not null references public.stores(id) on delete cascade,
  execution_id uuid not null references public.follow_up_executions(id) on delete cascade,
  position int not null,
  scheduled_at timestamptz not null,
  status text not null default 'pending' check (status in ('pending', 'awaiting_approval', 'queued', 'cancelled')),
  approved_at timestamptz,
  approved_by uuid references public.profiles(id) on delete set null,
  message_id bigint references public.whatsapp_messages(id) on delete set null,
  error text,
  created_at timestamptz not null default now(),
  unique (execution_id, position)
);
create index follow_up_jobs_message_idx on public.follow_up_jobs(message_id) where message_id is not null;

create table public.follow_up_events (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  execution_id uuid not null references public.follow_up_executions(id) on delete cascade,
  kind text not null,
  user_id uuid references public.profiles(id) on delete set null,
  detail text,
  created_at timestamptz not null default now()
);
create index follow_up_events_exec_idx on public.follow_up_events(execution_id, id);

-- sem políticas de propósito: tudo passa pelas funções abaixo
do $$
declare t text;
begin
  foreach t in array array['follow_up_settings', 'follow_up_automations', 'follow_up_steps', 'follow_up_executions', 'follow_up_jobs', 'follow_up_events'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ---------- apoio ----------
create or replace function public._fu_settings(p_store uuid) returns public.follow_up_settings
language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings;
begin
  insert into public.follow_up_settings(store_id) values (p_store) on conflict do nothing;
  select * into s from public.follow_up_settings where store_id = p_store;
  return s;
end $$;

create or replace function public._fu_event(e public.follow_up_executions, p_kind text, p_detail text default null)
returns void language sql security definer set search_path = public as $$
  insert into public.follow_up_events(store_id, execution_id, kind, user_id, detail)
  values (e.store_id, e.id, p_kind, auth.uid(), left(p_detail, 300))
$$;

-- Próximo instante dentro dos dias e horários permitidos, no fuso da loja.
create or replace function public._fu_next_slot(p_store uuid, p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare s public.follow_up_settings; tz text; l timestamp; i int;
begin
  select * into s from public.follow_up_settings where store_id = p_store;
  select timezone into tz from public.stores where id = p_store;
  l := p_at at time zone coalesce(tz, 'America/Sao_Paulo');
  for i in 0..14 loop
    if extract(isodow from l)::int = any(s.send_days) then
      if l::time < s.start_time then return (l::date + s.start_time) at time zone coalesce(tz, 'America/Sao_Paulo'); end if;
      if l::time <= s.end_time then return l at time zone coalesce(tz, 'America/Sao_Paulo'); end if;
    end if;
    l := (l::date + 1) + s.start_time;
  end loop;
  return p_at;
end $$;

create or replace function public._fu_step_time(p_store uuid, p_from timestamptz, p_delay int, p_time time) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare v timestamptz := p_from + make_interval(hours => p_delay); tz text;
begin
  select coalesce(timezone, 'America/Sao_Paulo') into tz from public.stores where id = p_store;
  if p_time is not null then
    v := ((v at time zone tz)::date + p_time) at time zone tz;
    if v < p_from then v := v + interval '1 day'; end if;
  end if;
  return public._fu_next_slot(p_store, v);
end $$;

-- Cria a próxima etapa da execução; sem etapa, encerra.
create or replace function public._fu_schedule(p_exec uuid, p_position int, p_from timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions; s public.follow_up_steps; v_at timestamptz;
begin
  select * into e from public.follow_up_executions where id = p_exec;
  select * into s from public.follow_up_steps where automation_id = e.automation_id and position = p_position;
  if not found then
    update public.follow_up_executions set status = 'completed', next_position = null, next_run_at = null,
           stop_reason = coalesce(stop_reason, 'cadência concluída'), updated_at = now() where id = p_exec;
    perform public._fu_event(e, 'completed', 'Cadência concluída');
    return;
  end if;
  v_at := public._fu_step_time(e.store_id, p_from, s.delay_hours, s.at_time);
  insert into public.follow_up_jobs(store_id, execution_id, position, scheduled_at) values (e.store_id, p_exec, p_position, v_at)
  on conflict (execution_id, position) do update set status = 'pending', scheduled_at = excluded.scheduled_at, error = null
    where follow_up_jobs.message_id is null;
  update public.follow_up_executions set status = 'scheduled', next_position = p_position, next_run_at = v_at, stop_reason = null, updated_at = now()
   where id = p_exec;
end $$;

-- Interrompe (pausa, cancela, bloqueia ou conclui) e desarma o que ainda não saiu.
create or replace function public._fu_stop(p_exec uuid, p_status text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  update public.follow_up_executions set status = p_status, stop_reason = p_reason, next_run_at = null, updated_at = now()
   where id = p_exec returning * into e;
  update public.follow_up_jobs set status = 'cancelled' where execution_id = p_exec and status in ('pending', 'awaiting_approval');
  -- mensagem montada mas ainda não entregue ao envio também é desarmada
  update public.whatsapp_messages m set status = 'failed', error = 'Follow-up interrompido antes do envio.', updated_at = now()
    from public.follow_up_jobs j where j.execution_id = p_exec and j.message_id = m.id and m.status = 'queued';
  perform public._fu_event(e, p_status, p_reason);
end $$;

-- Avisa o responsável (representante) e os administradores.
create or replace function public._fu_notify(e public.follow_up_executions, p_title text, p_body text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if e.is_test then return; end if;
  perform public._notify(e.store_id, x.user_id, 'follow_up', p_title, p_body, x.link) from (
    select m.user_id, '/follow-up'::text as link from public.store_members m where m.store_id = e.store_id and m.active and m.role::text = 'admin'
    union select r.user_id, '/follow-up' from public.representatives r where r.id = e.representative_id and r.user_id is not null) x;
end $$;

-- ---------- quem entra ----------
create or replace function public._fu_matches(a public.follow_up_automations, p_lead uuid, p_customer uuid, p_rep uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare l public.b2b_leads; f jsonb := a.filters;
begin
  if nullif(f->>'representative_id', '') is not null and p_rep is distinct from (f->>'representative_id')::uuid then return false; end if;
  if coalesce(f->>'segment', '') = '' and coalesce(f->>'city', '') = '' and coalesce(f->>'product', '') = '' and coalesce(f->>'stage', '') = '' then return true; end if;
  select * into l from public.b2b_leads where id = p_lead
      or (p_lead is null and customer_id = p_customer) order by created_at desc limit 1;
  if not found then return false; end if;
  return (coalesce(f->>'segment', '') = '' or l.segment = f->>'segment')
     and (coalesce(f->>'city', '') = '' or lower(trim(l.city)) = lower(trim(f->>'city')))
     and (coalesce(f->>'product', '') = '' or coalesce(l.interested_products, '{}') @> array[f->>'product'])
     and (coalesce(f->>'stage', '') = '' or l.status = f->>'stage');
end $$;

-- Contatos que atendem ao gatilho, para eventos a partir de p_since. "Orçamento enviado" entra só por ação manual.
create or replace function public._fu_candidates(a public.follow_up_automations, p_since timestamptz)
returns table (anchor_key text, anchor_at timestamptz, conversation_id uuid, lead_id uuid, customer_id uuid, phone text, rep uuid, label text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if a.trigger_kind = 'lead_no_reply' then
    return query
      select 'noreply:' || c.id, x.first_at, c.id, c.lead_id, c.customer_id, c.phone, public._wa_rep(c.lead_id, c.customer_id),
             coalesce((select business_name from public.b2b_leads where id = c.lead_id), c.profile_name, c.phone)
        from public.whatsapp_conversations c
        cross join lateral (select min(m.created_at) as first_at from public.whatsapp_messages m
           where m.conversation_id = c.id and m.direction = 'out' and m.template is not null and m.author_id is not null and m.status <> 'failed'
             and m.created_at > coalesce(c.last_inbound_at, '-infinity')) x
       where c.store_id = a.store_id and not c.is_test and c.opted_out_at is null and x.first_at >= p_since;
  elsif a.trigger_kind = 'interest_no_purchase' then
    return query
      select 'interest:' || l.id, i.at, (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.lead_id = l.id limit 1),
             l.id, l.customer_id, '55' || public._wa_national(l.whatsapp), l.representative_id, l.business_name
        from public.b2b_leads l
        cross join lateral (select coalesce(
           (select max(h.created_at) from public.commercial_activities h where h.lead_id = l.id and h.kind = 'status' and h.details->>'to' = 'qualified'),
           case when l.qualification_status = 'qualified' or l.status = 'qualified' then l.created_at end) as at) i
       where l.store_id = a.store_id and not l.is_test and l.status not in ('won', 'lost') and i.at >= p_since
         and not exists (select 1 from public.sales s where s.customer_id = l.customer_id and s.status = 'confirmed');
  elsif a.trigger_kind = 'repurchase' then
    return query
      with days as (
        select s.customer_id as cid, s.sold_at::date as d from public.sales s
         where s.store_id = a.store_id and s.status = 'confirmed' and s.customer_id is not null group by 1, 2),
      gaps as (select cid, d, d - lag(d) over (partition by cid order by d) as gap from days),
      cycle as (
        select cid, max(d) as last_day, percentile_cont(0.5) within group (order by gap)::int as every
          from gaps group by cid having count(*) >= 3)          -- sem histórico suficiente não se presume ciclo
      select 'repurchase:' || cu.id || ':' || k.last_day, (k.last_day + k.every)::timestamptz,
             (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.customer_id = cu.id limit 1),
             null::uuid, cu.id, '55' || public._wa_national(coalesce(cu.phone_mobile, cu.phone_landline)), cu.representative_id, coalesce(cu.trade_name, cu.name)
        from cycle k join public.customers cu on cu.id = k.cid
       where cu.active and (k.last_day + k.every)::timestamptz <= now() and (k.last_day + k.every) >= p_since::date;
  end if;
end $$;

create or replace function public._fu_enroll(a public.follow_up_automations, p_key text, p_anchor timestamptz, p_conv uuid, p_lead uuid,
  p_customer uuid, p_phone text, p_rep uuid, p_label text, p_test boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  insert into public.follow_up_executions(store_id, automation_id, conversation_id, lead_id, customer_id, representative_id, phone, contact_label, anchor_key, anchor_at, is_test)
  values (a.store_id, a.id, p_conv, p_lead, p_customer, p_rep, p_phone, left(coalesce(nullif(trim(p_label), ''), 'Contato'), 160), p_key, p_anchor, p_test)
  on conflict (automation_id, anchor_key) do nothing returning * into e;
  if e.id is null then return null; end if;
  perform public._fu_event(e, 'enrolled', a.name);
  perform public._fu_schedule(e.id, 1, p_anchor);
  return e.id;
end $$;

-- ---------- variáveis ----------
create or replace function public._fu_values(e public.follow_up_executions) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare l public.b2b_leads; cu public.customers; c public.whatsapp_conversations; v_name text; v_products text;
begin
  select * into l from public.b2b_leads where id = e.lead_id;
  select * into cu from public.customers where id = e.customer_id;
  select * into c from public.whatsapp_conversations where id = e.conversation_id;
  v_name := coalesce(nullif(trim(l.contact_name), ''), nullif(trim(cu.contact_name), ''), nullif(trim(c.profile_name), ''));
  select string_agg(case x when 'acai_sorvetes' then 'açaí e sorvetes' when 'batatas' then 'batatas congeladas' when 'salgados' then 'coxinhas e salgados'
           when 'polpas' then 'polpas de frutas' when 'outros' then 'outros congelados' end, ', ')
    into v_products from unnest(coalesce(l.interested_products, '{}')) x;
  return jsonb_strip_nulls(jsonb_build_object(
    'nome', split_part(v_name, ' ', 1),
    'empresa', nullif(coalesce(nullif(l.business_name, 'Não informado'), cu.trade_name, cu.name), ''),
    'nome_vendedor', (select name from public.representatives where id = e.representative_id),
    'produto_interesse', v_products));
end $$;

-- Troca {{variável}}; devolve null se alguma ficar vazia e sem substituto.
create or replace function public._fu_fill(p_text text, p_values jsonb, p_fallbacks jsonb) returns text
language plpgsql immutable as $$
declare v_out text := p_text; k text; v text;
begin
  for k in select distinct m[1] from regexp_matches(p_text, '\{\{\s*([a-z_]+)\s*\}\}', 'g') m loop
    v := coalesce(nullif(p_values->>k, ''), nullif(p_fallbacks->>k, ''));
    if v is null then return null; end if;
    v_out := regexp_replace(v_out, '\{\{\s*' || k || '\s*\}\}', replace(v, '\', '\\'), 'g');
  end loop;
  return v_out;
end $$;

-- Monta a mensagem de uma etapa: texto livre dentro da janela de 24h, modelo aprovado fora dela.
-- Usada no envio e na prévia, para quem aprova ver exatamente o que vai sair.
create or replace function public._fu_render(e public.follow_up_executions, st public.follow_up_steps, p_fallbacks jsonb, p_last_inbound timestamptz)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  t public.whatsapp_templates; v_values jsonb := public._fu_values(e); v_window boolean := coalesce(p_last_inbound > now() - interval '24 hours', false);
  v_text text; v_components jsonb := '[]'; v_params jsonb; v_comp text; v_var jsonb; v_i int; v_value text; v_body text; v_header text;
begin
  if v_window and nullif(trim(st.message), '') is not null then
    v_text := public._fu_fill(st.message, v_values, p_fallbacks);
    if v_text is null then return jsonb_build_object('blocked', 'variável obrigatória vazia'); end if;
    return jsonb_build_object('text', v_text);
  end if;
  select * into t from public.whatsapp_templates where store_id = e.store_id and name = st.template_name and language = st.template_language and supported;
  if not found then
    return jsonb_build_object('blocked', case when v_window then 'etapa sem texto nem modelo aprovado' else 'janela de 24h fechada e sem modelo aprovado' end);
  end if;
  v_body := t.body; v_header := t.header;
  foreach v_comp in array array['header', 'body'] loop
    v_params := '[]'; v_i := 0;
    for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = v_comp loop
      v_value := public._fu_fill('{{' || coalesce(st.variables->v_comp->>v_i, 'indefinida') || '}}', v_values, p_fallbacks);
      if v_value is null then return jsonb_build_object('blocked', 'variável obrigatória vazia'); end if;
      v_value := regexp_replace(v_value, '[\n\r\t]+', ' ', 'g');
      v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
        || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
      if v_comp = 'body' then v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
      else v_header := replace(v_header, '{{' || (v_var->>'key') || '}}', v_value); end if;
      v_i := v_i + 1;
    end loop;
    if v_i > 0 then v_components := v_components || jsonb_build_array(jsonb_build_object('type', v_comp, 'parameters', v_params)); end if;
  end loop;
  return jsonb_build_object('text', concat_ws(E'\n\n', v_header, v_body, t.footer),
    'template', jsonb_build_object('name', t.name, 'language', t.language, 'components', v_components));
end $$;

-- ---------- envio de uma etapa (revalida tudo antes) ----------
create or replace function public._fu_process(p_job uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  j public.follow_up_jobs; e public.follow_up_executions; a public.follow_up_automations; s public.follow_up_settings;
  st public.follow_up_steps; c public.whatsapp_conversations; l public.b2b_leads;
  v_msg_data jsonb; v_msg bigint; v_last timestamptz; v_count int; v_consent boolean;
begin
  select * into j from public.follow_up_jobs where id = p_job and status = 'pending' for update skip locked;
  if not found then return null; end if;
  select * into e from public.follow_up_executions where id = j.execution_id for update;
  if e.status <> 'scheduled' then return null; end if;
  select * into a from public.follow_up_automations where id = e.automation_id;
  if a.status <> 'active' and not e.is_test then return null; end if;
  s := public._fu_settings(e.store_id);
  if not e.is_test and not s.sending_enabled then return null; end if;

  if e.conversation_id is null and e.phone is not null then
    select * into c from public.whatsapp_conversations where store_id = e.store_id and is_test = e.is_test and public._wa_same_phone(phone, e.phone)
     order by updated_at desc limit 1;
  else
    select * into c from public.whatsapp_conversations where id = e.conversation_id;
  end if;
  select * into l from public.b2b_leads where id = e.lead_id;

  if c.opted_out_at is not null then perform public._fu_stop(e.id, 'cancelled', 'pediu para parar'); return null; end if;
  if l.status in ('won', 'lost') and a.trigger_kind <> 'repurchase' then perform public._fu_stop(e.id, 'cancelled', 'lead encerrado'); return null; end if;
  if exists (select 1 from public.sales x where x.status = 'confirmed' and x.customer_id = coalesce(e.customer_id, l.customer_id) and x.created_at > e.created_at)
     or exists (select 1 from public.orders o where o.customer_id = coalesce(e.customer_id, l.customer_id)
                 and o.status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED') and o.approved_at > e.created_at) then
    perform public._fu_stop(e.id, 'completed', 'compra registrada'); return null;
  end if;
  if c.last_inbound_at > e.created_at then perform public._fu_stop(e.id, 'paused', 'contato respondeu'); return null; end if;

  select * into st from public.follow_up_steps where automation_id = e.automation_id and position = j.position;
  if not found then perform public._fu_schedule(e.id, j.position + 1000, now()); return null; end if;

  if e.phone is null or public._wa_national(e.phone) is null then perform public._fu_stop(e.id, 'blocked', 'sem telefone válido'); return null; end if;

  if not e.is_test then
    -- fora da faixa permitida: só reagenda
    if public._fu_next_slot(e.store_id, now()) > now() + interval '1 minute' then
      update public.follow_up_jobs set scheduled_at = public._fu_next_slot(e.store_id, now()) where id = j.id;
      update public.follow_up_executions set next_run_at = public._fu_next_slot(e.store_id, now()) where id = e.id;
      return null;
    end if;
    select max(m.created_at), count(*) filter (where m.created_at > now() - interval '30 days') into v_last, v_count
      from public.follow_up_jobs x join public.follow_up_executions xe on xe.id = x.execution_id
      join public.whatsapp_messages m on m.id = x.message_id
     where xe.store_id = e.store_id and not xe.is_test and public._wa_same_phone(xe.phone, e.phone) and m.status <> 'failed';
    if v_count >= s.max_per_contact_30d then perform public._fu_stop(e.id, 'blocked', 'limite de mensagens por contato'); return null; end if;
    if v_last > now() - make_interval(hours => s.min_hours_between) then
      update public.follow_up_jobs set scheduled_at = public._fu_next_slot(e.store_id, v_last + make_interval(hours => s.min_hours_between)) where id = j.id;
      update public.follow_up_executions set next_run_at = public._fu_next_slot(e.store_id, v_last + make_interval(hours => s.min_hours_between)) where id = e.id;
      return null;
    end if;
    -- autorização: conversou antes, autorizou um envio da equipe ou preencheu o formulário
    v_consent := c.consent_at is not null or c.opt_in_at is not null or c.last_inbound_at is not null
      or (l.id is not null and l.origin in ('landing', 'whatsapp'));
    if not coalesce(v_consent, false) then perform public._fu_stop(e.id, 'blocked', 'sem autorização de contato registrada'); return null; end if;
  end if;

  if a.require_approval and j.approved_at is null then
    update public.follow_up_jobs set status = 'awaiting_approval' where id = j.id;
    update public.follow_up_executions set status = 'awaiting_approval', next_run_at = null, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'awaiting_approval', 'Etapa ' || j.position);
    perform public._fu_notify(e, 'Follow-up aguardando aprovação', e.contact_label);
    return null;
  end if;

  v_msg_data := public._fu_render(e, st, a.fallbacks, c.last_inbound_at);
  if v_msg_data ? 'blocked' then perform public._fu_stop(e.id, 'blocked', v_msg_data->>'blocked'); return null; end if;

  if c.id is null then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, is_test, lead_id, customer_id, source, mode, qualification_status)
    values (e.store_id, e.phone, e.phone, e.is_test, e.lead_id, e.customer_id, 'manual', 'human', 'needs_human')
    on conflict (store_id, wa_id, is_test) do update set updated_at = now()
    returning * into c;
  end if;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, template, request_id, status)
  values (e.store_id, c.id, 'out', v_msg_data->>'text', v_msg_data->'template', j.id, case when e.is_test then 'test' else 'queued' end)
  returning id into v_msg;
  update public.follow_up_jobs set status = 'queued', message_id = v_msg where id = j.id;
  -- a resposta vem para a equipe: o bot não responde no lugar
  update public.whatsapp_conversations set mode = 'human', handoff_reason = coalesce(handoff_reason, 'follow-up automático'), updated_at = now() where id = c.id;
  update public.follow_up_executions set conversation_id = c.id where id = e.id;
  perform public._fu_event(e, 'message', 'Etapa ' || j.position);
  perform public._fu_schedule(e.id, j.position + 1, now());
  return c.id;
end $$;

-- ---------- agendador ----------
-- Chamado a cada minuto pela função followup-worker. Devolve as conversas com mensagem a enviar.
create or replace function public.fu_tick()
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; x record; j record;
begin
  if not pg_try_advisory_xact_lock(hashtext('fu_tick')) then return '[]'::jsonb; end if;
  for a in select au.* from public.follow_up_automations au join public.follow_up_settings s on s.store_id = au.store_id
            where au.status = 'active' and s.sending_enabled loop
    for x in select * from public._fu_candidates(a, a.activated_at) k loop
      if public._fu_matches(a, x.lead_id, x.customer_id, x.rep) then
        perform public._fu_enroll(a, x.anchor_key, x.anchor_at, x.conversation_id, x.lead_id, x.customer_id, x.phone, x.rep, x.label);
      end if;
    end loop;
  end loop;
  for j in select jj.id from public.follow_up_jobs jj join public.follow_up_executions e on e.id = jj.execution_id
            where jj.status = 'pending' and e.status = 'scheduled' and not e.is_test and jj.scheduled_at <= now()
            order by jj.scheduled_at limit 100 loop
    perform public._fu_process(j.id);
  end loop;
  return (select coalesce(jsonb_agg(distinct m.conversation_id), '[]'::jsonb)
            from public.follow_up_jobs jj join public.whatsapp_messages m on m.id = jj.message_id where m.status = 'queued');
end $$;

-- ---------- eventos ----------
create or replace function public.tg_fu_message() returns trigger
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  if tg_op = 'UPDATE' then
    -- recusa definitiva: a cadência para (falha passageira volta para a fila e não passa por aqui)
    if new.status = 'failed' and old.status <> 'failed' then
      for e in select x.* from public.follow_up_executions x join public.follow_up_jobs j on j.execution_id = x.id
                where j.message_id = new.id and x.status in ('scheduled', 'awaiting_approval', 'completed') loop
        perform public._fu_stop(e.id, 'error', coalesce(new.error, 'falha no envio'));
        perform public._fu_notify(e, 'Follow-up com falha', e.contact_label);
      end loop;
    end if;
  elsif new.direction = 'in' then
    for e in select * from public.follow_up_executions where conversation_id = new.conversation_id loop
      if e.replied_at is null and exists (select 1 from public.follow_up_jobs j join public.whatsapp_messages m on m.id = j.message_id
           where j.execution_id = e.id and m.created_at > now() - make_interval(days => (public._fu_settings(e.store_id)).attribution_days)) then
        update public.follow_up_executions set replied_at = now() where id = e.id;
        perform public._fu_event(e, 'replied');
      end if;
      if e.status in ('scheduled', 'awaiting_approval') then
        perform public._fu_stop(e.id, 'paused', 'contato respondeu');
        perform public._fu_notify(e, 'Contato respondeu ao follow-up', e.contact_label);
      end if;
    end loop;
  elsif new.author_id is not null then
    for e in select x.* from public.follow_up_executions x join public.follow_up_automations a on a.id = x.automation_id
              where x.conversation_id = new.conversation_id and x.status in ('scheduled', 'awaiting_approval') and a.pause_on_manual loop
      perform public._fu_stop(e.id, 'paused', 'mensagem manual da equipe');
    end loop;
  end if;
  return new;
end $$;
create trigger whatsapp_messages_follow_up after insert or update of status on public.whatsapp_messages
  for each row execute function public.tg_fu_message();

create or replace function public.tg_fu_optout() returns trigger
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if new.opted_out_at is not null and old.opted_out_at is null then
    for e in select id from public.follow_up_executions
              where store_id = new.store_id and status <> 'completed' and status <> 'cancelled'
                and (conversation_id = new.id or (is_test = new.is_test and public._wa_same_phone(phone, new.phone))) loop
      perform public._fu_stop(e.id, 'cancelled', 'pediu para parar');
    end loop;
  end if;
  return new;
end $$;
create trigger whatsapp_conversations_follow_up after update of opted_out_at on public.whatsapp_conversations
  for each row execute function public.tg_fu_optout();

-- Compra: encerra a cadência e, se houve mensagem recente, conta como conversão.
create or replace function public._fu_purchase(p_store uuid, p_customer uuid, p_value numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions; s public.follow_up_settings;
begin
  if p_customer is null then return; end if;
  for e in select * from public.follow_up_executions
            where store_id = p_store and not is_test
              and (customer_id = p_customer or lead_id in (select id from public.b2b_leads where customer_id = p_customer)) loop
    s := public._fu_settings(p_store);
    if e.converted_at is null and exists (select 1 from public.follow_up_jobs j join public.whatsapp_messages m on m.id = j.message_id
         where j.execution_id = e.id and m.status in ('sent', 'delivered', 'read') and m.created_at > now() - make_interval(days => s.attribution_days))
       -- um pedido conta uma vez só: vai para a cadência mais recente
       and not exists (select 1 from public.follow_up_executions o where o.store_id = p_store and o.converted_at = now()
                        and public._wa_same_phone(o.phone, e.phone)) then
      update public.follow_up_executions set converted_at = now(), converted_value = p_value where id = e.id;
      perform public._fu_event(e, 'converted');
    end if;
    if e.status in ('scheduled', 'awaiting_approval', 'paused', 'blocked', 'error') then perform public._fu_stop(e.id, 'completed', 'compra registrada'); end if;
  end loop;
end $$;

create or replace function public.tg_fu_order() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'APPROVED' and old.status is distinct from 'APPROVED' then perform public._fu_purchase(new.store_id, new.customer_id, new.total); end if;
  return new;
end $$;
create trigger orders_follow_up after update of status on public.orders for each row execute function public.tg_fu_order();

create or replace function public.tg_fu_sale() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- venda que veio de um pedido aprovado já foi contada no pedido
  if new.status = 'confirmed' then perform public._fu_purchase(new.store_id, new.customer_id, new.total); end if;
  return new;
end $$;
create trigger sales_follow_up after insert on public.sales for each row execute function public.tg_fu_sale();

create or replace function public.tg_fu_lead() returns trigger
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if new.status in ('won', 'lost') and old.status is distinct from new.status then
    for e in select x.id from public.follow_up_executions x join public.follow_up_automations a on a.id = x.automation_id
              where x.lead_id = new.id and a.trigger_kind <> 'repurchase' and x.status in ('scheduled', 'awaiting_approval', 'paused') loop
      perform public._fu_stop(e.id, 'cancelled', 'lead encerrado');
    end loop;
  end if;
  return new;
end $$;
create trigger b2b_leads_follow_up after update of status on public.b2b_leads for each row execute function public.tg_fu_lead();

-- ---------- telas do administrador ----------
create or replace function public._fu_exec_json(p_store uuid, p_rep uuid, p_lead uuid, p_customer uuid, p_tests boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j order by x.updated_at desc), '[]'::jsonb) from (
    select e.updated_at, to_jsonb(e) - 'store_id' - 'anchor_key' || jsonb_build_object(
      'automation_name', a.name, 'trigger_kind', a.trigger_kind,
      'representative_name', (select name from public.representatives where id = e.representative_id),
      -- prévia da próxima mensagem, para aprovar sabendo o que vai sair
      'preview', (select coalesce(r.v->>'text', 'Não será enviada: ' || (r.v->>'blocked'))
                    from public.follow_up_steps st cross join lateral (select public._fu_render(e, st, a.fallbacks,
                      (select last_inbound_at from public.whatsapp_conversations where id = e.conversation_id)) as v) r
                   where st.automation_id = a.id and st.position = e.next_position),
      'history', (select coalesce(jsonb_agg(jsonb_build_object('position', j.position, 'scheduled_at', j.scheduled_at, 'job', j.status,
                     'status', m.status, 'body', m.body, 'error', m.error, 'sent_at', m.created_at) order by j.position), '[]'::jsonb)
                    from public.follow_up_jobs j left join public.whatsapp_messages m on m.id = j.message_id where j.execution_id = e.id)) as j
      from public.follow_up_executions e join public.follow_up_automations a on a.id = e.automation_id
     where e.store_id = p_store and (p_rep is null or (e.representative_id = p_rep and not e.is_test))
       and (p_lead is null or e.lead_id = p_lead) and (p_customer is null or e.customer_id = p_customer)
       and (p_tests or not e.is_test)
     order by e.updated_at desc limit 300) x
$$;

create or replace function public.admin_fu_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings;
begin
  perform public._require_role(p_store, true);
  s := public._fu_settings(p_store);
  return jsonb_build_object('settings', to_jsonb(s) - 'store_id',
    'automations', (select coalesce(jsonb_agg(to_jsonb(a) - 'store_id' || jsonb_build_object(
        'steps', (select coalesce(jsonb_agg(to_jsonb(st) - 'store_id' - 'automation_id' - 'id' order by st.position), '[]'::jsonb)
                    from public.follow_up_steps st where st.automation_id = a.id)) order by a.status = 'archived', a.created_at), '[]'::jsonb)
      from public.follow_up_automations a where a.store_id = p_store),
    'executions', public._fu_exec_json(p_store, null, null, null, true));
end $$;

create or replace function public.admin_fu_contact(p_store uuid, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if p_lead is null and p_customer is null then return '[]'::jsonb; end if;
  return public._fu_exec_json(p_store, null, p_lead, p_customer, false);
end $$;

create or replace function public.admin_fu_save_settings(p_store uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings; v_days int[];
begin
  perform public._require_role(p_store, true);
  s := public._fu_settings(p_store);
  select array_agg(distinct x::int order by x::int) into v_days from jsonb_array_elements_text(coalesce(p_data->'send_days', to_jsonb(s.send_days))) x;
  if v_days is null or not v_days <@ array[1,2,3,4,5,6,7] then raise exception 'Escolha ao menos um dia de envio.' using errcode = '22023'; end if;
  if coalesce((p_data->>'start_time')::time, s.start_time) >= coalesce((p_data->>'end_time')::time, s.end_time) then
    raise exception 'O horário final precisa ser depois do inicial.' using errcode = '22023';
  end if;
  -- ao ligar os envios, o que aconteceu com eles desligados não é disparado de uma vez
  if not s.sending_enabled and (p_data->>'sending_enabled')::boolean then
    update public.follow_up_automations set activated_at = now() where store_id = p_store and status = 'active';
  end if;
  update public.follow_up_settings set
    sending_enabled = coalesce((p_data->>'sending_enabled')::boolean, sending_enabled), send_days = v_days,
    start_time = coalesce((p_data->>'start_time')::time, start_time), end_time = coalesce((p_data->>'end_time')::time, end_time),
    min_hours_between = coalesce((p_data->>'min_hours_between')::int, min_hours_between),
    max_per_contact_30d = coalesce((p_data->>'max_per_contact_30d')::int, max_per_contact_30d),
    attribution_days = coalesce((p_data->>'attribution_days')::int, attribution_days),
    reps_can_manage = coalesce((p_data->>'reps_can_manage')::boolean, reps_can_manage), updated_at = now()
   where store_id = p_store returning * into s;
  perform public._audit(p_store, 'follow_up_settings', 'follow_up_settings', p_store, to_jsonb(s) - 'store_id');
end $$;

create or replace function public._fu_validate(a public.follow_up_automations) returns void
language plpgsql stable security definer set search_path = public as $$
declare st public.follow_up_steps; t public.whatsapp_templates; v_comp text; v_need int; v_have int;
begin
  if not exists (select 1 from public.follow_up_steps where automation_id = a.id) then
    raise exception 'Adicione ao menos uma etapa.' using errcode = '22023';
  end if;
  for st in select * from public.follow_up_steps where automation_id = a.id order by position loop
    if nullif(trim(st.message), '') is null and st.template_name is null then
      raise exception 'A etapa % precisa de um modelo aprovado ou de um texto.', st.position using errcode = '22023';
    end if;
    if st.template_name is null then continue; end if;
    select * into t from public.whatsapp_templates where store_id = a.store_id and name = st.template_name and language = st.template_language and supported;
    if not found then raise exception 'O modelo da etapa % não está aprovado.', st.position using errcode = '22023'; end if;
    foreach v_comp in array array['header', 'body'] loop
      select count(*) into v_need from jsonb_array_elements(t.variables) x where x->>'component' = v_comp;
      select count(*) into v_have from jsonb_array_elements_text(coalesce(st.variables->v_comp, '[]')) x
       where x in ('nome', 'empresa', 'nome_vendedor', 'produto_interesse');
      if v_have < v_need then raise exception 'Preencha as variáveis do modelo da etapa %.', st.position using errcode = '22023'; end if;
    end loop;
  end loop;
end $$;

create or replace function public.admin_fu_save(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; v_id uuid := nullif(p_data->>'id', '')::uuid; st jsonb; i int := 0;
begin
  perform public._require_role(p_store, true);
  if length(trim(coalesce(p_data->>'name', ''))) < 2 then raise exception 'Dê um nome à automação.' using errcode = '22023'; end if;
  if jsonb_array_length(coalesce(p_data->'steps', '[]')) > 10 then raise exception 'Use no máximo 10 etapas.' using errcode = '22023'; end if;
  if v_id is null then
    insert into public.follow_up_automations(store_id, name, trigger_kind, created_by)
    values (p_store, trim(p_data->>'name'), p_data->>'trigger_kind', auth.uid()) returning * into a;
  else
    select * into a from public.follow_up_automations where id = v_id and store_id = p_store and status <> 'archived' for update;
    if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
    if a.trigger_kind <> p_data->>'trigger_kind' and exists (select 1 from public.follow_up_executions where automation_id = a.id) then
      raise exception 'O gatilho não muda depois da primeira execução. Duplique a automação.' using errcode = 'P0001';
    end if;
  end if;
  update public.follow_up_automations set name = trim(p_data->>'name'), trigger_kind = p_data->>'trigger_kind',
    filters = jsonb_strip_nulls(coalesce(p_data->'filters', '{}')), fallbacks = jsonb_strip_nulls(coalesce(p_data->'fallbacks', '{}')),
    require_approval = coalesce((p_data->>'require_approval')::boolean, true),
    pause_on_manual = coalesce((p_data->>'pause_on_manual')::boolean, true), updated_at = now()
   where id = a.id returning * into a;
  delete from public.follow_up_steps where automation_id = a.id;
  for st in select x from jsonb_array_elements(coalesce(p_data->'steps', '[]')) x loop
    i := i + 1;
    insert into public.follow_up_steps(store_id, automation_id, position, delay_hours, at_time, message, template_name, template_language, variables)
    values (p_store, a.id, i, coalesce((st->>'delay_hours')::int, 24), nullif(st->>'at_time', '')::time, nullif(trim(st->>'message'), ''),
            nullif(st->>'template_name', ''), nullif(st->>'template_language', ''), coalesce(st->'variables', '{}'));
  end loop;
  if a.status = 'active' then perform public._fu_validate(a); end if;
  perform public._audit(p_store, 'follow_up_saved', 'follow_up_automation', a.id, jsonb_build_object('name', a.name, 'steps', i));
  return a.id;
end $$;

create or replace function public.admin_fu_set_status(p_store uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; e record;
begin
  perform public._require_role(p_store, true);
  select * into a from public.follow_up_automations where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  if p_status not in ('active', 'paused', 'archived') then raise exception 'Situação inválida.' using errcode = '22023'; end if;
  if a.status = 'archived' then raise exception 'Automação arquivada não volta. Duplique-a.' using errcode = 'P0001'; end if;
  if p_status = 'active' then perform public._fu_validate(a); end if;
  update public.follow_up_automations set status = p_status, updated_at = now(),
         activated_at = case when p_status = 'active' and a.status <> 'active' then now() else activated_at end where id = a.id;
  if p_status = 'archived' then
    for e in select id from public.follow_up_executions where automation_id = a.id and status in ('scheduled', 'awaiting_approval', 'paused', 'blocked', 'error') loop
      perform public._fu_stop(e.id, 'cancelled', 'automação arquivada');
    end loop;
  end if;
  perform public._audit(p_store, 'follow_up_' || p_status, 'follow_up_automation', a.id, jsonb_build_object('name', a.name));
end $$;

-- Cadências sugeridas, como rascunho (nada dispara até ativar).
create or replace function public.admin_fu_seed(p_store uuid)
returns int language plpgsql security definer set search_path = public as $$
declare d record; v_id uuid; h int; i int; n int := 0;
begin
  perform public._require_role(p_store, true);
  for d in select * from (values
    ('Lead sem resposta', 'lead_no_reply', array[24, 72],
     'Olá, {{nome}}! Tudo bem? Conseguiu ver a minha mensagem? Fico à disposição para apresentar o nosso catálogo.'),
    ('Orçamento sem retorno', 'quote_sent', array[24, 48, 48],
     'Olá, {{nome}}! Tudo bem? Conseguiu analisar o orçamento que enviamos? Se tiver dúvidas sobre produtos, quantidades ou entrega, estou à disposição.'),
    ('Interessado sem compra', 'interest_no_purchase', array[48, 72],
     'Oi, {{nome}}! Passando para saber se ainda tem interesse em abastecer seu estabelecimento. Podemos conversar sobre as quantidades e condições mais adequadas para seu negócio.'),
    ('Recompra', 'repurchase', array[0],
     'Olá, {{nome}}! Tudo bem? Está precisando repor seu estoque? Se quiser, podemos organizar seu próximo pedido.')
  ) as x(name, kind, delays, message) loop
    if exists (select 1 from public.follow_up_automations where store_id = p_store and trigger_kind = d.kind and status <> 'archived') then continue; end if;
    insert into public.follow_up_automations(store_id, name, trigger_kind, fallbacks, created_by)
    values (p_store, d.name, d.kind, '{"nome":"tudo bem","nome_vendedor":"a equipe SAVIA"}', auth.uid()) returning id into v_id;
    i := 0;
    foreach h in array d.delays loop
      i := i + 1;
      insert into public.follow_up_steps(store_id, automation_id, position, delay_hours, message) values (p_store, v_id, i, h, d.message);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Quem atenderia ao gatilho agora (últimos 30 dias). Não grava nem envia nada.
create or replace function public.admin_fu_simulate(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations;
begin
  perform public._require_role(p_store, true);
  select * into a from public.follow_up_automations where id = p_id and store_id = p_store;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('label', k.label, 'phone', k.phone, 'anchor_at', k.anchor_at,
            'first_send', public._fu_step_time(p_store, k.anchor_at, s.delay_hours, s.at_time))), '[]'::jsonb)
            from (select * from public._fu_candidates(a, now() - interval '30 days') c where public._fu_matches(a, c.lead_id, c.customer_id, c.rep) limit 100) k
            left join public.follow_up_steps s on s.automation_id = a.id and s.position = 1);
end $$;

-- Entrada manual (orçamento enviado, interesse…) ou conversa de teste do simulador.
create or replace function public.admin_fu_enroll(p_store uuid, p_automation uuid, p_lead uuid default null, p_customer uuid default null,
  p_conversation uuid default null, p_opt_in boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; l public.b2b_leads; cu public.customers; c public.whatsapp_conversations;
  v_phone text; v_label text; v_id uuid; v_test boolean := false;
begin
  perform public._require_role(p_store, true);
  perform public._fu_settings(p_store);
  select * into a from public.follow_up_automations where id = p_automation and store_id = p_store;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  if p_conversation is not null then
    select * into c from public.whatsapp_conversations where id = p_conversation and store_id = p_store;
    if not found then raise exception 'Conversa não encontrada.' using errcode = 'P0002'; end if;
    v_test := c.is_test; p_lead := c.lead_id; p_customer := c.customer_id;
  end if;
  if p_lead is not null then
    select * into l from public.b2b_leads where id = p_lead and store_id = p_store;
    if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  end if;
  if p_customer is not null then
    select * into cu from public.customers where id = p_customer and store_id = p_store;
    if not found then raise exception 'Cliente não encontrado.' using errcode = 'P0002'; end if;
  end if;
  if a.status <> 'active' and not v_test then raise exception 'Ative a automação antes de incluir contatos.' using errcode = 'P0001'; end if;
  perform public._fu_validate(a);
  v_phone := coalesce(c.phone, '55' || public._wa_national(coalesce(l.whatsapp, cu.phone_mobile, cu.phone_landline)));
  if v_phone is null then raise exception 'Contato sem telefone válido.' using errcode = '22023'; end if;
  if c.id is null then
    select * into c from public.whatsapp_conversations where store_id = p_store and not is_test and public._wa_same_phone(phone, v_phone) order by updated_at desc limit 1;
  end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.follow_up_executions where automation_id = a.id and public._wa_same_phone(phone, v_phone)
              and is_test = v_test and status in ('scheduled', 'awaiting_approval', 'paused')) then
    raise exception 'Este contato já está nesta automação.' using errcode = 'P0001';
  end if;
  v_label := coalesce(l.business_name, cu.trade_name, cu.name, c.profile_name, v_phone);
  if p_opt_in and not v_test then
    if c.id is null then
      insert into public.whatsapp_conversations(store_id, wa_id, phone, lead_id, customer_id, source, mode, qualification_status)
      values (p_store, v_phone, v_phone, p_lead, p_customer, 'manual', 'human', 'needs_human') returning * into c;
    end if;
    update public.whatsapp_conversations set opt_in_at = now(), opt_in_by = auth.uid() where id = c.id;
  end if;
  v_id := public._fu_enroll(a, 'manual:' || gen_random_uuid(), now(), c.id, p_lead, p_customer, v_phone,
            public._wa_rep(p_lead, p_customer), v_label, v_test);
  perform public._audit(p_store, 'follow_up_enroll', 'follow_up_execution', v_id, jsonb_build_object('automation', a.name));
  return v_id;
end $$;

-- Ações sobre uma execução; usada por administrador e representante.
create or replace function public._fu_action(e public.follow_up_executions, p_action text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare j public.follow_up_jobs; v_note text := left(nullif(trim(coalesce(p_note, '')), ''), 300);
begin
  if p_action = 'pause' then
    if e.status not in ('scheduled', 'awaiting_approval') then raise exception 'Só dá para pausar uma cadência em andamento.' using errcode = 'P0001'; end if;
    perform public._fu_stop(e.id, 'paused', coalesce(v_note, 'pausada pela equipe'));
  elsif p_action = 'cancel' then
    if e.status in ('completed', 'cancelled') then raise exception 'Esta cadência já terminou.' using errcode = 'P0001'; end if;
    perform public._fu_stop(e.id, 'cancelled', coalesce(v_note, 'cancelada pela equipe'));
  elsif p_action = 'resume' then
    if e.status not in ('paused', 'blocked', 'error') then raise exception 'Esta cadência não está parada.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.whatsapp_conversations c where c.store_id = e.store_id and c.is_test = e.is_test
                and public._wa_same_phone(c.phone, e.phone) and c.opted_out_at is not null) then
      raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001';
    end if;
    -- retoma na primeira etapa que ainda não saiu; respostas anteriores deixam de contar
    update public.follow_up_executions set created_at = now() where id = e.id;
    perform public._fu_event(e, 'resumed', v_note);
    perform public._fu_schedule(e.id, coalesce((select max(position) from public.follow_up_jobs where execution_id = e.id and message_id is not null), 0) + 1, now());
  elsif p_action = 'approve' then
    select * into j from public.follow_up_jobs where execution_id = e.id and status = 'awaiting_approval' for update;
    if not found then raise exception 'Nada aguardando aprovação.' using errcode = 'P0001'; end if;
    update public.follow_up_jobs set status = 'pending', approved_at = now(), approved_by = auth.uid(), scheduled_at = now() where id = j.id;
    update public.follow_up_executions set status = 'scheduled', next_run_at = now(), updated_at = now() where id = e.id;
    perform public._fu_event(e, 'approved', 'Etapa ' || j.position);
  elsif p_action = 'result' then
    if v_note is null then raise exception 'Escreva o resultado.' using errcode = '22023'; end if;
    update public.follow_up_executions set result = v_note, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'result', v_note);
  elsif p_action = 'run_now' then
    if not e.is_test then raise exception 'Só conversas de teste podem ser adiantadas.' using errcode = 'P0001'; end if;
    perform public._fu_process(x.id) from public.follow_up_jobs x where x.execution_id = e.id and x.status = 'pending';
  else
    raise exception 'Ação desconhecida.' using errcode = '22023';
  end if;
end $$;

create or replace function public.admin_fu_action(p_store uuid, p_id uuid, p_action text, p_note text default null, p_representative uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  perform public._require_role(p_store, true);
  select * into e from public.follow_up_executions where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Execução não encontrada.' using errcode = 'P0002'; end if;
  if p_action = 'assign' then
    if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
      raise exception 'Representante inválido ou inativo.' using errcode = '22023';
    end if;
    update public.follow_up_executions set representative_id = p_representative, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'assigned');
  else
    perform public._fu_action(e, p_action, p_note);
  end if;
  perform public._audit(p_store, 'follow_up_' || p_action, 'follow_up_execution', e.id, '{}');
end $$;

create or replace function public.admin_fu_metrics(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  perform public._require_role(p_store, true);
  with ex as (select * from public.follow_up_executions where store_id = p_store and not is_test),
  msg as (select e.id as exec, m.status, m.error from ex e join public.follow_up_jobs j on j.execution_id = e.id
            join public.whatsapp_messages m on m.id = j.message_id where m.created_at::date between p_from and p_to)
  select jsonb_build_object(
    'executions', (select count(*) from ex),
    'scheduled', (select count(*) from public.follow_up_jobs j join ex e on e.id = j.execution_id where j.status in ('pending', 'awaiting_approval')),
    'sent', (select count(*) from msg where status in ('sent', 'delivered', 'read')),
    'delivered', (select count(*) from msg where status in ('delivered', 'read')),
    'delivered_contacts', (select count(distinct exec) from msg where status in ('delivered', 'read')),
    'replies', (select count(*) from ex where replied_at::date between p_from and p_to),
    'conversions', (select count(*) from ex where converted_at::date between p_from and p_to),
    'conversion_value', (select coalesce(sum(converted_value), 0) from ex where converted_at::date between p_from and p_to),
    'optouts', (select count(*) from ex where stop_reason = 'pediu para parar' and updated_at::date between p_from and p_to),
    'failures', (select coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'count', n) order by n desc), '[]'::jsonb) from (
        select stop_reason as reason, count(*) as n from ex where status in ('error', 'blocked') and updated_at::date between p_from and p_to group by 1) f))
    into v;
  return v;
end $$;

-- ---------- representante: só os próprios contatos ----------
create or replace function public.rep_fu_list(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return jsonb_build_object('can_manage', (public._fu_settings(p_store)).reps_can_manage,
    'executions', public._fu_exec_json(p_store, v_rep, null, null, false));
end $$;

create or replace function public.rep_fu_action(p_store uuid, p_id uuid, p_action text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); e public.follow_up_executions;
begin
  select * into e from public.follow_up_executions where id = p_id and store_id = p_store and representative_id = v_rep and not is_test for update;
  if not found then raise exception 'Follow-up não encontrado.' using errcode = 'P0002'; end if;
  if p_action not in ('pause', 'cancel', 'approve', 'result') then raise exception 'Ação não permitida.' using errcode = '42501'; end if;
  if p_action <> 'result' and not (public._fu_settings(p_store)).reps_can_manage then
    raise exception 'A administração não liberou essa ação para representantes.' using errcode = '42501';
  end if;
  perform public._fu_action(e, p_action, p_note);
end $$;

-- ---------- permissões ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_fu\_%' or p.proname like 'tg\_fu\_%' or p.proname like '%fu\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'admin\_fu\_%' or f.proname like 'rep\_fu\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname = 'fu_tick' then execute format('grant execute on function %s to service_role', f.sig); end if;
  end loop;
end $$;

-- WhatsApp: o bot chama a pessoa pelo primeiro nome depois que ela responde.

-- Primeiro nome de quem respondeu, para o bot chamar a pessoa. Nulo = melhor não usar.
create or replace function public._wa_first_name(p_answers jsonb) returns text language plpgsql immutable as $$
declare v text := trim(p_answers->'name'->>'value');
begin
  if v is null or p_answers->'name' ? 'skipped' then return null; end if;
  -- "oi, meu nome é Flávia" -> "Flávia"
  v := regexp_replace(v, '^(oi|olá|ola)[,.!]?\s+', '', 'i');
  v := regexp_replace(v, '^((o )?meu nome é|(o )?meu nome e|me chamo|(eu )?sou( a| o)?|aqui é( a| o)?|aqui e( a| o)?|pode me chamar de|é|dona|seu|sra?\.?)\s+', '', 'i');
  v := regexp_replace(split_part(v, ' ', 1), '[^[:alpha:]''-]', '', 'g');
  if length(v) not between 2 and 30 then return null; end if;
  return initcap(lower(v));
end $$;
revoke all on function public._wa_first_name(jsonb) from public, anon, authenticated;

create or replace function public._wa_ask(c public.whatsapp_conversations, p_prefix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(c.store_id); q jsonb; v_body text; v_name text := public._wa_first_name(c.answers);
begin
  q := public._wa_question(c.step, s.company_name, s.privacy_policy_url);
  if q is null then return; end if;
  v_body := q->>'body';
  if c.step = 'business' and v_name is not null then v_body := 'E ' || v_name || ', me conta: qual é o nome do seu estabelecimento?'; end if;
  v_body := concat_ws(E'\n\n', p_prefix, v_body);
  perform public._wa_queue(c, v_body, case when q ? 'options' then q - 'body' end);
end $$;

create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_steps constant text[] := array['consent','phone','segment','city','products','volume','frequency','name','business','done'];
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait constant text := 'Certo! Vou chamar alguém da nossa equipe para continuar o atendimento por aqui.';
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'name', 'business')
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Pronto, não enviaremos mais mensagens. Se quiser voltar, responda "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta! Se precisar, responda "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo. Vou chamar alguém da nossa equipe para falar com você.');
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já recebemos suas informações. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = 'consent', answers = '{}', invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Que bom te ver de novo! Vamos continuar de onde paramos.');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        perform public._wa_ask(c, case when p_type in ('text', 'interactive', 'button') then 'Não entendi. Pode responder de novo?'
                                       else 'Por aqui só consigo ler texto.' end);
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set step = case when phone is null then 'phone' else 'segment' end, invalid_count = 0, consent_at = now(),
               privacy_notice_version = s.privacy_notice_version, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas! Se mudar de ideia, responda "começar". Para falar com alguém, responda "atendente".');
      end if;
    else
      v_next := v_steps[array_position(v_steps, c.step) + 1];
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = v_next, invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Obrigado' || coalesce(', ' || public._wa_first_name(c.answers), '') || '! Recebemos suas informações. Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.');
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

-- WhatsApp: a assistente passa a se chamar Lila, pergunta o nome antes de tudo e conversa de forma mais pessoal.

-- Próxima pergunta ainda sem resposta (serve também para conversas começadas na ordem antiga).
create or replace function public._wa_next_step(p_answers jsonb, p_consented boolean, p_phone text) returns text language sql immutable as $$
  select case
    when not p_answers ? 'name' then case when p_consented or p_answers = '{}'::jsonb then 'name' else 'consent' end
    when not p_consented then 'consent'
    when p_phone is null and not p_answers ? 'phone' then 'phone'
    else coalesce((select s from unnest(array['segment','city','products','volume','frequency','business']) with ordinality u(s, o)
                    where not p_answers ? s order by o limit 1), 'done')
  end
$$;

drop function public._wa_question(text, text, text);
create or replace function public._wa_question(p_step text, p_company text, p_policy text, p_name text default null, p_consented boolean default false)
returns jsonb language sql immutable as $$
  select case p_step
    when 'name' then jsonb_build_object('body', case when p_consented then 'Antes de continuar, como você se chama?'
      else 'Oi! Eu sou a Lila, assistente virtual da ' || p_company || ' 😊' || E'\n\n' || 'Para começar, como você se chama?' end)
    when 'consent' then jsonb_build_object(
      'body', 'Prazer' || coalesce(', ' || p_name, '') || '! A ' || p_company || ' distribui alimentos congelados para empresas. '
        || 'Posso te fazer algumas perguntas rápidas para indicar as melhores opções?' || E'\n\n'
        || 'Uso suas respostas e seu telefone só para o atendimento comercial.'
        || coalesce(' Política de privacidade: ' || p_policy, '') || E'\n'
        || 'Se quiser falar com alguém da equipe, é só escrever "atendente". Para não receber mais mensagens, escreva "parar".',
      'options', public._wa_opts('consent:yes', 'Sim, pode', 'consent:human', 'Falar com alguém'))
    when 'phone' then jsonb_build_object('body', 'Qual é o seu telefone com DDD' || coalesce(', ' || p_name, '') || '? Assim a equipe consegue falar com você.')
    when 'segment' then jsonb_build_object('body', 'Que bom' || coalesce(', ' || p_name, '') || '! Qual é o tipo do seu estabelecimento?', 'button', 'Ver opções',
      'options', public._wa_opts('seg:restaurante', 'Restaurante', 'seg:acaiteria', 'Açaiteria', 'seg:lanchonete', 'Lanchonete',
        'seg:cafeteria', 'Cafeteria', 'seg:mercado', 'Mercado/mercearia', 'seg:distribuidor', 'Distribuidor/revendedor', 'seg:outro', 'Outro'))
    when 'city' then jsonb_build_object('body', 'E em qual cidade e estado vocês ficam? Ex.: Santo André/SP')
    when 'products' then jsonb_build_object('body', coalesce(p_name || ', quais', 'Quais') || ' produtos te interessam? Responda com os números, separados por vírgula (ex.: 1,3):' || E'\n'
        || '1. Açaí e sorvetes' || E'\n' || '2. Batatas congeladas' || E'\n' || '3. Coxinhas e salgados' || E'\n'
        || '4. Polpas de frutas' || E'\n' || '5. Outros congelados' || E'\n' || '6. Ainda estou conhecendo o catálogo')
    when 'volume' then jsonb_build_object('body', 'Quanto você costuma comprar por mês, mais ou menos?', 'button', 'Ver faixas',
      'options', public._wa_opts('vol:up_to_500', 'Até R$ 500', 'vol:500_1500', 'R$ 500–1.500', 'vol:1500_3000', 'R$ 1.500–3.000',
        'vol:3000_5000', 'R$ 3.000–5.000', 'vol:over_5000', 'Acima de R$ 5.000', 'vol:unknown', 'Ainda não sei'))
    when 'frequency' then jsonb_build_object('body', 'E de quanto em quanto tempo você compra?', 'button', 'Ver opções',
      'options', public._wa_opts('freq:weekly', 'Toda semana', 'freq:biweekly', 'A cada 15 dias', 'freq:monthly', 'Uma vez por mês',
        'freq:occasional', 'Compra eventual', 'freq:starting', 'Começando o negócio'))
    when 'business' then jsonb_build_object('body', 'Para fechar' || coalesce(', ' || p_name, '') || ': qual é o nome do seu estabelecimento?')
  end
$$;

create or replace function public._wa_ask(c public.whatsapp_conversations, p_prefix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(c.store_id); q jsonb; v_body text; v_name text := public._wa_first_name(c.answers);
begin
  q := public._wa_question(c.step, s.company_name, s.privacy_policy_url, v_name, c.consent_at is not null);
  if q is null then return; end if;
  v_body := q->>'body';
  v_body := concat_ws(E'\n\n', p_prefix, v_body);
  perform public._wa_queue(c, v_body, case when q ? 'options' then q - 'body' end);
end $$;

create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_name text;   -- primeiro nome, já precedido de vírgula
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait text;
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_wait := 'Claro' || v_name || '! Vou chamar alguém da equipe para continuar com você por aqui.';
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'business') and (c.step <> 'name' or v_new)
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Tudo bem' || v_name || ', não vou mais te enviar mensagens. Se quiser voltar, é só responder "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta' || v_name || '! Se precisar, é só escrever "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo' || v_name || '. Vou chamar alguém da nossa equipe para falar com você.');
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já anotei suas informações' || v_name || '. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = case when answers ? 'name' then 'consent' else 'name' end,
           answers = case when answers ? 'name' then jsonb_build_object('name', answers->'name') else '{}'::jsonb end, invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Oi de novo' || v_name || '! Vamos continuar de onde paramos?');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        if p_type not in ('text', 'interactive', 'button') then perform public._wa_ask(c, 'Desculpa' || v_name || ', por aqui só consigo ler texto.');
        elsif c.step = 'name' then perform public._wa_queue(c, 'Desculpa, não peguei seu nome. Como posso te chamar?');
        else perform public._wa_ask(c, 'Desculpa' || v_name || ', não entendi. Pode responder de novo?'); end if;
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set consent_at = now(), privacy_notice_version = s.privacy_notice_version,
               step = public._wa_next_step(answers, true, phone), invalid_count = 0, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas' || v_name || '! Se mudar de ideia, responda "começar". Para falar com alguém, escreva "atendente".');
      end if;
    else
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = public._wa_next_step(answers || jsonb_build_object(c.step, v_parsed), consent_at is not null, phone),
             invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      v_next := c.step;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Prontinho' || coalesce(', ' || public._wa_first_name(c.answers), '') || '! Obrigada pelas respostas 💜 Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.');
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        -- antes do aceite não se cria lead
        if c.consent_at is not null or c.lead_id is not null then perform public._wa_sync_lead(c.id); end if;
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

alter table public.whatsapp_conversations alter column step set default 'name';
-- quem ainda não recebeu nada do bot começa pelo nome
update public.whatsapp_conversations c set step = 'name'
 where step = 'consent' and answers = '{}'::jsonb
   and not exists (select 1 from public.whatsapp_messages m where m.conversation_id = c.id and m.direction = 'out' and m.author_id is null and m.template is null);

revoke all on function public._wa_next_step(jsonb, boolean, text), public._wa_question(text, text, text, text, boolean) from public, anon, authenticated;

-- Administrador edita os dados básicos do lead (o representante já editava os dele).
create or replace function public.admin_update_lead(p_store uuid, p_lead uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if not exists (select 1 from public.b2b_leads where id = p_lead and store_id = p_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0001';
  end if;
  perform public._save_lead(p_store, p_lead, p_data, null, null);   -- responsável e origem não mudam na edição
end $$;
revoke all on function public.admin_update_lead(uuid, uuid, jsonb) from public, anon;
grant execute on function public.admin_update_lead(uuid, uuid, jsonb) to authenticated;

-- =====================================================================
-- Lead do site recebe o primeiro contato da Lila na hora.
-- Ligado à parte (whatsapp_settings.lp_enabled) e só com o modelo aprovado.
-- =====================================================================
alter table public.whatsapp_settings
  add column lp_enabled boolean not null default false,
  add column lp_template text not null default 'lead_site_boas_vindas',
  add column catalog_path text,
  add column catalog_name text,
  add column catalog_size int;
alter table public.whatsapp_conversations add column lp_sent_at timestamptz;
alter table public.whatsapp_conversations drop constraint whatsapp_conversations_step_check;
alter table public.whatsapp_conversations add constraint whatsapp_conversations_step_check check (step in
  ('consent', 'phone', 'segment', 'city', 'products', 'volume', 'frequency', 'name', 'business', 'done', 'declined', 'lp'));
alter table public.whatsapp_conversations drop constraint whatsapp_conversations_source_check;
alter table public.whatsapp_conversations add constraint whatsapp_conversations_source_check
  check (source in ('organic', 'meta_ads', 'referral', 'manual', 'site'));

-- Entrega imediata: em produção é substituída por supabase/lp_kick.sql (chama a função de envio).
create or replace function public._wa_kick() returns void language sql as $$ select $$;

create or replace function public._wa_lp_start(p_lead uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  l public.b2b_leads; s public.whatsapp_settings; t public.whatsapp_templates; c public.whatsapp_conversations;
  v_phone text; v_first text; v_params jsonb := '[]'; v_var jsonb; v_body text; v_value text; v_values text[]; i int := 0;
begin
  select * into l from public.b2b_leads where id = p_lead;
  if not found or l.origin <> 'landing' or l.is_test or l.consent_at is null then return; end if;
  s := public._wa_settings(l.store_id);
  if not s.enabled or not s.lp_enabled then return; end if;
  select * into t from public.whatsapp_templates where store_id = l.store_id and name = s.lp_template and language = 'pt_BR' and supported;
  if not found then
    perform public._wa_notify_admins(jsonb_populate_record(null::public.whatsapp_conversations, jsonb_build_object('store_id', l.store_id)),
      'Lead do site sem mensagem automática', l.business_name || ' · modelo ainda não aprovado');
    return;
  end if;
  v_phone := '55' || l.whatsapp;
  select * into c from public.whatsapp_conversations where store_id = l.store_id and not is_test and public._wa_same_phone(phone, v_phone)
   order by updated_at desc limit 1 for update;
  -- quem pediu para parar, ou já está conversando, não recebe mensagem automática
  if c.opted_out_at is not null or c.mode = 'human' or c.last_inbound_at > now() - interval '24 hours'
     or c.lp_sent_at > now() - interval '24 hours' then return; end if;

  v_first := coalesce(public._wa_first_name(jsonb_build_object('name', jsonb_build_object('value', l.contact_name))), 'tudo bem');
  v_values := array[v_first, regexp_replace(trim(l.business_name), '\s+', ' ', 'g')];
  v_body := t.body;
  for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = 'body' loop
    i := i + 1;
    v_value := v_values[i];
    if v_value is null then return; end if;
    v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
      || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
    v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
  end loop;

  if c.id is null then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, source) values (l.store_id, v_phone, v_phone, 'site')
    returning * into c;
  end if;
  update public.whatsapp_conversations set step = 'lp', mode = 'bot', lead_id = l.id, lp_sent_at = now(), invalid_count = 0,
         qualification_status = 'qualified', opt_in_at = coalesce(opt_in_at, l.consent_at), consent_at = coalesce(consent_at, l.consent_at),
         privacy_notice_version = coalesce(privacy_notice_version, l.consent_version),
         answers = jsonb_build_object('name', jsonb_build_object('value', l.contact_name), 'business', jsonb_build_object('value', l.business_name)),
         updated_at = now()
   where id = c.id;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, template, status)
  values (l.store_id, c.id, 'out', concat_ws(E'\n\n', v_body, t.footer),
    jsonb_build_object('name', t.name, 'language', t.language, 'components',
      case when i > 0 then jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', v_params)) else '[]'::jsonb end), 'queued');
  perform public._wa_kick();
end $$;

-- O cadastro do site nunca falha por causa da mensagem.
create or replace function public.tg_wa_lp() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.origin = 'landing' then
    begin
      perform public._wa_lp_start(new.id);
    exception when others then
      raise warning 'mensagem do lead do site não enfileirada: %', sqlerrm;
    end;
  end if;
  return new;
end $$;
create trigger b2b_leads_wa_lp after insert on public.b2b_leads for each row execute function public.tg_wa_lp();

-- Primeira resposta do lead do site: guarda o interesse, manda o catálogo e passa para a equipe.
create or replace function public._wa_lp_reply(p_conv uuid, p_text text) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; l public.b2b_leads; s public.whatsapp_settings; t text := public._wa_norm(p_text);
  v_items jsonb; v_name text; v_msg text; v_choice text;
begin
  select * into c from public.whatsapp_conversations where id = p_conv;
  s := public._wa_settings(c.store_id);
  select * into l from public.b2b_leads where id = c.lead_id;
  v_items := case t when 'acai e sorvetes' then '["acai_sorvetes"]' when 'batatas e salgados' then '["batatas","salgados"]'
    when 'polpas de frutas' then '["polpas"]' when 'quero ver tudo' then '["acai_sorvetes","batatas","salgados","polpas","outros"]' end;
  v_items := coalesce(v_items, public._wa_parse('products', p_text, null)->'value');
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_choice := case when v_items is not null then 'Ótima escolha' else 'Obrigada' end || v_name || '! ';
  if s.catalog_path is null then
    v_msg := v_choice || 'Um consultor vai te chamar por aqui para enviar o catálogo e combinar os detalhes.';
  else
    v_msg := v_choice || 'Segue o nosso catálogo'
      || case when v_items is not null and v_items <> '["acai_sorvetes"]'::jsonb then ' de açaí e cupuaçu. Um consultor vai te chamar por aqui para falar dos outros produtos, quantidades e entrega.'
              else '. Um consultor vai te chamar por aqui para combinar quantidades e entrega.' end;
  end if;
  update public.whatsapp_conversations set step = 'done', mode = 'human', handoff_reason = 'lead do site', finished_at = now(), after_done_notice = true,
         answers = case when v_items is null then answers else answers || jsonb_build_object('products', jsonb_build_object('value', v_items)) end
   where id = c.id returning * into c;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, media, status)
  values (c.store_id, c.id, 'out', v_msg,
    case when s.catalog_path is not null then jsonb_build_object('kind', 'document', 'path', s.catalog_path, 'mime', 'application/pdf',
      'filename', coalesce(s.catalog_name, 'Catálogo.pdf'), 'size', s.catalog_size, 'voice', false, 'caption', v_msg) end,
    case when c.is_test then 'test' else 'queued' end);
  perform public._wa_sync_lead(c.id);
  -- resumo para quem vai atender
  perform public._wa_notify_admins(c, 'Lead do site respondeu no WhatsApp', concat_ws(' · ', l.business_name,
    nullif(concat_ws('/', l.city, l.state), ''), 'interesse: ' || left(p_text, 80)));
end $$;

create or replace function public.admin_wa_save_lp(p_store uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_on boolean := coalesce((p_data->>'enabled')::boolean, false); v_path text := nullif(p_data->>'catalog_path', '');
begin
  perform public._require_role(p_store, true);
  s := public._wa_settings(p_store);
  if v_path is not null and v_path is distinct from s.catalog_path then
    if v_path not like p_store::text || '/catalogo/%' or v_path like '%..%'
       or not exists (select 1 from storage.objects where bucket_id = 'whatsapp-media' and name = v_path) then
      raise exception 'Arquivo não encontrado. Envie o catálogo novamente.' using errcode = '22023';
    end if;
    if coalesce((p_data->>'catalog_size')::int, 0) not between 1 and 16777216 then
      raise exception 'O catálogo deve ter até 16 MB.' using errcode = '22023';
    end if;
    update public.whatsapp_settings set catalog_path = v_path, catalog_name = left(p_data->>'catalog_name', 200),
           catalog_size = (p_data->>'catalog_size')::int where store_id = p_store;
  end if;
  if v_on and not s.lp_enabled then
    if not s.enabled then raise exception 'Ligue primeiro "Responder mensagens reais".' using errcode = 'P0001'; end if;
    if not exists (select 1 from public.whatsapp_templates where store_id = p_store and name = s.lp_template and language = 'pt_BR' and supported) then
      raise exception 'O modelo % ainda não está aprovado pela Meta.', s.lp_template using errcode = 'P0001';
    end if;
  end if;
  update public.whatsapp_settings set lp_enabled = v_on, updated_at = now() where store_id = p_store;
  perform public._audit(p_store, 'whatsapp_lp', 'whatsapp_settings', p_store, jsonb_build_object('enabled', v_on));
end $$;


create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_name text;   -- primeiro nome, já precedido de vírgula
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait text;
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_wait := 'Claro' || v_name || '! Vou chamar alguém da equipe para continuar com você por aqui.';
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'business') and (c.step <> 'name' or v_new)
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Tudo bem' || v_name || ', não vou mais te enviar mensagens. Se quiser voltar, é só responder "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta' || v_name || '! Se precisar, é só escrever "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo' || v_name || '. Vou chamar alguém da nossa equipe para falar com você.');
  -- veio do site: já está qualificado, a resposta só escolhe o produto e chama o vendedor
  elsif c.step = 'lp' then
    perform public._wa_lp_reply(c.id, v_text);
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já anotei suas informações' || v_name || '. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = case when answers ? 'name' then 'consent' else 'name' end,
           answers = case when answers ? 'name' then jsonb_build_object('name', answers->'name') else '{}'::jsonb end, invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Oi de novo' || v_name || '! Vamos continuar de onde paramos?');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        if p_type not in ('text', 'interactive', 'button') then perform public._wa_ask(c, 'Desculpa' || v_name || ', por aqui só consigo ler texto.');
        elsif c.step = 'name' then perform public._wa_queue(c, 'Desculpa, não peguei seu nome. Como posso te chamar?');
        else perform public._wa_ask(c, 'Desculpa' || v_name || ', não entendi. Pode responder de novo?'); end if;
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set consent_at = now(), privacy_notice_version = s.privacy_notice_version,
               step = public._wa_next_step(answers, true, phone), invalid_count = 0, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas' || v_name || '! Se mudar de ideia, responda "começar". Para falar com alguém, escreva "atendente".');
      end if;
    else
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = public._wa_next_step(answers || jsonb_build_object(c.step, v_parsed), consent_at is not null, phone),
             invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      v_next := c.step;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Prontinho' || coalesce(', ' || public._wa_first_name(c.answers), '') || '! Obrigada pelas respostas 💜 Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.');
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        -- antes do aceite não se cria lead
        if c.consent_at is not null or c.lead_id is not null then perform public._wa_sync_lead(c.id); end if;
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

create or replace function public._fu_candidates(a public.follow_up_automations, p_since timestamptz)
returns table (anchor_key text, anchor_at timestamptz, conversation_id uuid, lead_id uuid, customer_id uuid, phone text, rep uuid, label text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if a.trigger_kind = 'lead_no_reply' then
    return query
      select 'noreply:' || c.id, x.first_at, c.id, c.lead_id, c.customer_id, c.phone, public._wa_rep(c.lead_id, c.customer_id),
             coalesce((select business_name from public.b2b_leads where id = c.lead_id), c.profile_name, c.phone)
        from public.whatsapp_conversations c
        cross join lateral (select min(m.created_at) as first_at from public.whatsapp_messages m
           where m.conversation_id = c.id and m.direction = 'out' and m.template is not null and (m.author_id is not null or c.lp_sent_at is not null) and m.status <> 'failed'
             and m.created_at > coalesce(c.last_inbound_at, '-infinity')) x
       where c.store_id = a.store_id and not c.is_test and c.opted_out_at is null and x.first_at >= p_since;
  elsif a.trigger_kind = 'interest_no_purchase' then
    return query
      select 'interest:' || l.id, i.at, (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.lead_id = l.id limit 1),
             l.id, l.customer_id, '55' || public._wa_national(l.whatsapp), l.representative_id, l.business_name
        from public.b2b_leads l
        cross join lateral (select coalesce(
           (select max(h.created_at) from public.commercial_activities h where h.lead_id = l.id and h.kind = 'status' and h.details->>'to' = 'qualified'),
           case when l.qualification_status = 'qualified' or l.status = 'qualified' then l.created_at end) as at) i
       where l.store_id = a.store_id and not l.is_test and l.status not in ('won', 'lost') and i.at >= p_since
         and not exists (select 1 from public.sales s where s.customer_id = l.customer_id and s.status = 'confirmed');
  elsif a.trigger_kind = 'repurchase' then
    return query
      with days as (
        select s.customer_id as cid, s.sold_at::date as d from public.sales s
         where s.store_id = a.store_id and s.status = 'confirmed' and s.customer_id is not null group by 1, 2),
      gaps as (select cid, d, d - lag(d) over (partition by cid order by d) as gap from days),
      cycle as (
        select cid, max(d) as last_day, percentile_cont(0.5) within group (order by gap)::int as every
          from gaps group by cid having count(*) >= 3)          -- sem histórico suficiente não se presume ciclo
      select 'repurchase:' || cu.id || ':' || k.last_day, (k.last_day + k.every)::timestamptz,
             (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.customer_id = cu.id limit 1),
             null::uuid, cu.id, '55' || public._wa_national(coalesce(cu.phone_mobile, cu.phone_landline)), cu.representative_id, coalesce(cu.trade_name, cu.name)
        from cycle k join public.customers cu on cu.id = k.cid
       where cu.active and (k.last_day + k.every)::timestamptz <= now() and (k.last_day + k.every) >= p_since::date;
  end if;
end $$;

create or replace function public.fu_tick()
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; x record; j record;
begin
  if not pg_try_advisory_xact_lock(hashtext('fu_tick')) then return '[]'::jsonb; end if;
  for a in select au.* from public.follow_up_automations au join public.follow_up_settings s on s.store_id = au.store_id
            where au.status = 'active' and s.sending_enabled loop
    for x in select * from public._fu_candidates(a, a.activated_at) k loop
      if public._fu_matches(a, x.lead_id, x.customer_id, x.rep) then
        perform public._fu_enroll(a, x.anchor_key, x.anchor_at, x.conversation_id, x.lead_id, x.customer_id, x.phone, x.rep, x.label);
      end if;
    end loop;
  end loop;
  for j in select jj.id from public.follow_up_jobs jj join public.follow_up_executions e on e.id = jj.execution_id
            where jj.status = 'pending' and e.status = 'scheduled' and not e.is_test and jj.scheduled_at <= now()
            order by jj.scheduled_at limit 100 loop
    perform public._fu_process(j.id);
  end loop;
  return (select coalesce(jsonb_agg(q.conversation_id), '[]'::jsonb) from (
            select m.conversation_id from public.follow_up_jobs jj join public.whatsapp_messages m on m.id = jj.message_id where m.status = 'queued'
            union
            -- primeira mensagem (e resposta) dos leads do site que ainda não saiu
            select m.conversation_id from public.whatsapp_messages m join public.whatsapp_conversations c on c.id = m.conversation_id
             where m.status = 'queued' and c.lp_sent_at is not null) q);
end $$;

revoke all on function public._wa_kick(), public._wa_lp_start(uuid), public._wa_lp_reply(uuid, text), public.tg_wa_lp() from public, anon, authenticated;
revoke all on function public.admin_wa_save_lp(uuid, jsonb) from public, anon;
grant execute on function public.admin_wa_save_lp(uuid, jsonb) to authenticated;

-- WhatsApp: a Lila se despede antes de passar para a equipe.

-- Última frase antes de passar para a equipe. Quem já é cliente não recebe.
create or replace function public._wa_closing(p_conv uuid) returns text language sql stable security definer set search_path = public as $$
  select case when customer_id is null then E'\n\nE não vejo a hora de você virar nosso cliente! 💜' else '' end
    from public.whatsapp_conversations where id = p_conv
$$;
revoke all on function public._wa_closing(uuid) from public, anon, authenticated;

create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_name text;   -- primeiro nome, já precedido de vírgula
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait text;
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_wait := 'Claro' || v_name || '! Vou chamar alguém da equipe para continuar com você por aqui.' || public._wa_closing(c.id);
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'business') and (c.step <> 'name' or v_new)
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Tudo bem' || v_name || ', não vou mais te enviar mensagens. Se quiser voltar, é só responder "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta' || v_name || '! Se precisar, é só escrever "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo' || v_name || '. Vou chamar alguém da nossa equipe para falar com você.');
  -- veio do site: já está qualificado, a resposta só escolhe o produto e chama o vendedor
  elsif c.step = 'lp' then
    perform public._wa_lp_reply(c.id, v_text);
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já anotei suas informações' || v_name || '. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = case when answers ? 'name' then 'consent' else 'name' end,
           answers = case when answers ? 'name' then jsonb_build_object('name', answers->'name') else '{}'::jsonb end, invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Oi de novo' || v_name || '! Vamos continuar de onde paramos?');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        if p_type not in ('text', 'interactive', 'button') then perform public._wa_ask(c, 'Desculpa' || v_name || ', por aqui só consigo ler texto.');
        elsif c.step = 'name' then perform public._wa_queue(c, 'Desculpa, não peguei seu nome. Como posso te chamar?');
        else perform public._wa_ask(c, 'Desculpa' || v_name || ', não entendi. Pode responder de novo?'); end if;
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set consent_at = now(), privacy_notice_version = s.privacy_notice_version,
               step = public._wa_next_step(answers, true, phone), invalid_count = 0, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas' || v_name || '! Se mudar de ideia, responda "começar". Para falar com alguém, escreva "atendente".');
      end if;
    else
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = public._wa_next_step(answers || jsonb_build_object(c.step, v_parsed), consent_at is not null, phone),
             invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      v_next := c.step;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Prontinho' || coalesce(', ' || public._wa_first_name(c.answers), '') || '! Obrigada pelas respostas 💜 Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.' || public._wa_closing(c.id));
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        -- antes do aceite não se cria lead
        if c.consent_at is not null or c.lead_id is not null then perform public._wa_sync_lead(c.id); end if;
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

create or replace function public._wa_lp_reply(p_conv uuid, p_text text) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; l public.b2b_leads; s public.whatsapp_settings; t text := public._wa_norm(p_text);
  v_items jsonb; v_name text; v_msg text; v_choice text;
begin
  select * into c from public.whatsapp_conversations where id = p_conv;
  s := public._wa_settings(c.store_id);
  select * into l from public.b2b_leads where id = c.lead_id;
  v_items := case t when 'acai e sorvetes' then '["acai_sorvetes"]' when 'batatas e salgados' then '["batatas","salgados"]'
    when 'polpas de frutas' then '["polpas"]' when 'quero ver tudo' then '["acai_sorvetes","batatas","salgados","polpas","outros"]' end;
  v_items := coalesce(v_items, public._wa_parse('products', p_text, null)->'value');
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_choice := case when v_items is not null then 'Ótima escolha' else 'Obrigada' end || v_name || '! ';
  if s.catalog_path is null then
    v_msg := v_choice || 'Um consultor vai te chamar por aqui para enviar o catálogo e combinar os detalhes.';
  else
    v_msg := v_choice || 'Segue o nosso catálogo'
      || case when v_items is not null and v_items <> '["acai_sorvetes"]'::jsonb then ' de açaí e cupuaçu. Um consultor vai te chamar por aqui para falar dos outros produtos, quantidades e entrega.'
              else '. Um consultor vai te chamar por aqui para combinar quantidades e entrega.' end;
  end if;
  v_msg := v_msg || public._wa_closing(c.id);
  update public.whatsapp_conversations set step = 'done', mode = 'human', handoff_reason = 'lead do site', finished_at = now(), after_done_notice = true,
         answers = case when v_items is null then answers else answers || jsonb_build_object('products', jsonb_build_object('value', v_items)) end
   where id = c.id returning * into c;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, media, status)
  values (c.store_id, c.id, 'out', v_msg,
    case when s.catalog_path is not null then jsonb_build_object('kind', 'document', 'path', s.catalog_path, 'mime', 'application/pdf',
      'filename', coalesce(s.catalog_name, 'Catálogo.pdf'), 'size', s.catalog_size, 'voice', false, 'caption', v_msg) end,
    case when c.is_test then 'test' else 'queued' end);
  perform public._wa_sync_lead(c.id);
  -- resumo para quem vai atender
  perform public._wa_notify_admins(c, 'Lead do site respondeu no WhatsApp', concat_ws(' · ', l.business_name,
    nullif(concat_ws('/', l.city, l.state), ''), 'interesse: ' || left(p_text, 80)));
end $$;

-- =====================================================================
-- Representante atende pelo WhatsApp do CRM, só a própria carteira.
-- As funções admin_wa_* de conversa passam a aceitar o dono do contato;
-- conexão, catálogo, automação, simulador e sincronização continuam só do administrador.
-- =====================================================================
create or replace function public._wa_rep(p_lead uuid, p_customer uuid) returns uuid
language sql stable security definer set search_path = public as $$
  -- quem é cliente segue o dono da carteira (mesmo que o lead antigo aponte para outra pessoa)
  select case when cu.id is not null then cu.representative_id
              else (select representative_id from public.b2b_leads where id = p_lead) end
    from (select coalesce(p_customer, (select customer_id from public.b2b_leads where id = p_lead)) as cid) x
    left join public.customers cu on cu.id = x.cid
$$;

-- Quem está olhando: nulo = administrador (vê tudo); id = representante (só a própria carteira). Outros: erro.
create or replace function public._wa_scope(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
begin
  if public.is_store_admin(p_store) then return null; end if;
  if exists (select 1 from public.store_members where store_id = p_store and user_id = auth.uid() and active and role::text = 'representative') then
    return public._rep_id(p_store);
  end if;
  perform public._require_role(p_store, true);
  return null;
end $$;

create or replace function public._wa_require_conv(p_store uuid, p_id uuid) returns public.whatsapp_conversations
language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v_rep uuid := public._wa_scope(p_store);
begin
  select * into c from public.whatsapp_conversations where id = p_id and store_id = p_store for update;
  if not found or (v_rep is not null and (c.is_test or public._wa_rep(c.lead_id, c.customer_id) is distinct from v_rep)) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  return c;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text; v_rep uuid;
begin
  v_rep := public._wa_scope(p_store);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', case when v_rep is null then to_jsonb(s) else jsonb_build_object('enabled', s.enabled) end,
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'last_direction', (select direction from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store
         and (v_rep is null or (not c.is_test and public._wa_rep(c.lead_id, c.customer_id) = v_rep))
       order by c.updated_at desc limit 500) q));
end $$;

create or replace function public.admin_wa_lookup(p_store uuid, p_phone text, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone); l public.b2b_leads; cu public.customers; c public.whatsapp_conversations; v_rep uuid;
begin
  v_rep := public._wa_scope(p_store);
  if v_wa is null then return jsonb_build_object('valid', false); end if;
  if p_lead is not null then select * into l from public.b2b_leads where id = p_lead and store_id = p_store and not is_test;
  else select * into l from public.b2b_leads where store_id = p_store and not is_test and public._wa_national(whatsapp) = v_wa
        order by (status not in ('won', 'lost')) desc, created_at desc limit 1; end if;
  if p_customer is not null then select * into cu from public.customers where id = p_customer and store_id = p_store;
  else select * into cu from public.customers where store_id = p_store
         and (id = l.customer_id or public._wa_national(phone_mobile) = v_wa or public._wa_national(phone_landline) = v_wa)
        order by (id is not distinct from l.customer_id) desc, active desc, created_at limit 1; end if;
  select * into c from public.whatsapp_conversations
   where store_id = p_store and not is_test and public._wa_same_phone(phone, '55' || v_wa) order by updated_at desc limit 1;
  -- representante: só o próprio contato, com o telefone dele, e nunca a conversa de outra pessoa
  if v_rep is not null and (
       (l.id is null and cu.id is null)
    or public._wa_rep(l.id, cu.id) is distinct from v_rep
    or not (v_wa = coalesce(public._wa_national(l.whatsapp), '') or v_wa = coalesce(public._wa_national(cu.phone_mobile), '')
            or v_wa = coalesce(public._wa_national(cu.phone_landline), ''))
    or (c.id is not null and (c.lead_id is not null or c.customer_id is not null) and public._wa_rep(c.lead_id, c.customer_id) is distinct from v_rep)
  ) then
    return jsonb_build_object('valid', true, 'denied', true);
  end if;
  return jsonb_build_object('valid', true,
    'lead', case when l.id is not null then jsonb_build_object('id', l.id, 'contact_name', l.contact_name, 'business_name', l.business_name) end,
    'customer', case when cu.id is not null then jsonb_build_object('id', cu.id, 'code', cu.code, 'name', cu.name, 'contact_name', cu.contact_name) end,
    'conversation', case when c.id is not null then jsonb_build_object('id', c.id, 'opted_out', c.opted_out_at is not null,
      'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false)) end,
    'representative_name', (select name from public.representatives where id = public._wa_rep(coalesce(c.lead_id, l.id), coalesce(c.customer_id, cu.id))));
end $$;

create or replace function public.admin_wa_start(p_store uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_wa text := public._wa_national(p_data->>'phone');
  v_look jsonb; c public.whatsapp_conversations; t public.whatsapp_templates;
  v_lead uuid; v_customer uuid; v_rep uuid := nullif(p_data->>'representative_id', '')::uuid;
  v_req uuid := nullif(p_data->>'request_id', '')::uuid;
  v_name text := trim(coalesce(p_data->>'name', ''));
  v_tpl jsonb := nullif(p_data->'template', 'null'::jsonb);
  v_var jsonb; v_value text; v_params jsonb; v_components jsonb := '[]'::jsonb;
  v_body text; v_header text; v_i int; v_created boolean := false; v_comp text; v_scope uuid;
begin
  v_scope := public._wa_scope(p_store);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || v_wa || ':false', 0));
  if v_req is not null and exists (select 1 from public.whatsapp_messages where request_id = v_req and store_id = p_store) then
    return jsonb_build_object('conversation_id', (select conversation_id from public.whatsapp_messages where request_id = v_req), 'duplicate', true);
  end if;

  v_look := public.admin_wa_lookup(p_store, v_wa, nullif(p_data->>'lead_id', '')::uuid, nullif(p_data->>'customer_id', '')::uuid);
  if v_scope is not null and coalesce((v_look->>'denied')::boolean, false) then
    raise exception 'Só dá para conversar com contatos da sua carteira.' using errcode = '42501';
  end if;
  v_lead := (v_look->'lead'->>'id')::uuid;
  v_customer := (v_look->'customer'->>'id')::uuid;
  if v_lead is null and v_customer is null then
    if v_rep is not null and not public._rep_assignable(p_store, v_rep) then
      raise exception 'Representante inválido ou inativo.' using errcode = '22023';
    end if;
    v_lead := public._save_lead(p_store, null, jsonb_build_object('contact_name', v_name, 'whatsapp', v_wa,
      'business_name', coalesce(nullif(trim(p_data->>'company'), ''), 'Não informado')), v_rep, 'admin');
    update public.b2b_leads set source = 'manual', phone_e164 = '+55' || v_wa where id = v_lead;
    v_created := true;
  end if;

  select * into c from public.whatsapp_conversations where id = (v_look->'conversation'->>'id')::uuid for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, profile_name, lead_id, customer_id, source,
                                              mode, qualification_status, assigned_to)
    values (p_store, '55' || v_wa, '55' || v_wa, nullif(left(v_name, 120), ''), v_lead, v_customer, 'manual',
            'human', 'needs_human', auth.uid())
    returning * into c;
  else
    update public.whatsapp_conversations set lead_id = coalesce(lead_id, v_lead), customer_id = coalesce(customer_id, v_customer),
           updated_at = now() where id = c.id returning * into c;
  end if;

  if v_tpl is not null then
    if c.opted_out_at is not null then
      raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001';
    end if;
    if not coalesce((p_data->>'opt_in')::boolean, false) then
      raise exception 'Confirme que o contato autorizou receber mensagens pelo WhatsApp.' using errcode = '22023';
    end if;
    select * into t from public.whatsapp_templates
     where store_id = p_store and name = v_tpl->>'name' and language = v_tpl->>'language' and supported;
    if not found then raise exception 'Modelo não aprovado ou não disponível. Atualize a lista.' using errcode = 'P0001'; end if;

    v_body := t.body; v_header := t.header;
    foreach v_comp in array array['header', 'body'] loop
      v_params := '[]'::jsonb; v_i := 0;
      for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = v_comp loop
        v_value := trim(coalesce(v_tpl->'values'->v_comp->>v_i, ''));
        if length(v_value) not between 1 and 500 or v_value ~ '[\n\r\t]' then
          raise exception 'Preencha todos os campos do modelo, em uma linha e com até 500 caracteres.' using errcode = '22023';
        end if;
        v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
          || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
        if v_comp = 'body' then v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
        else v_header := replace(v_header, '{{' || (v_var->>'key') || '}}', v_value); end if;
        v_i := v_i + 1;
      end loop;
      if v_i > 0 then v_components := v_components || jsonb_build_array(jsonb_build_object('type', v_comp, 'parameters', v_params)); end if;
    end loop;

    insert into public.whatsapp_messages(store_id, conversation_id, direction, body, author_id, status, request_id, template)
    values (p_store, c.id, 'out', concat_ws(E'\n\n', v_header, v_body, t.footer), auth.uid(), 'queued', v_req,
            jsonb_build_object('name', t.name, 'language', t.language, 'components', v_components));
    -- quem inicia o contato cuida dele: o bot não responde no lugar
    update public.whatsapp_conversations set mode = 'human', assigned_to = auth.uid(), opt_in_at = now(), opt_in_by = auth.uid(),
           handoff_reason = coalesce(handoff_reason, 'contato iniciado pela equipe') where id = c.id;
    if c.lead_id is not null then
      insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
      values (p_store, c.lead_id, auth.uid(), 'note', 'Iniciou contato pelo WhatsApp (modelo ' || t.name || ').');
    end if;
  end if;
  return jsonb_build_object('conversation_id', c.id, 'created_contact', v_created);
end $$;

create or replace function public._wa_notify_admins(c public.whatsapp_conversations, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if c.is_test then return; end if;
  -- administradores e o representante dono do contato
  perform public._notify(c.store_id, x.user_id, 'whatsapp', p_title, p_body, '/whatsapp?conversa=' || c.id)
     from (select m.user_id from public.store_members m where m.store_id = c.store_id and m.active and m.role::text = 'admin'
           union
           select r.user_id from public.representatives r join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id and m.active
            where r.id = public._wa_rep(c.lead_id, c.customer_id)) x;
end $$;

-- Modelos aprovados, para quem inicia conversa (administrador ou representante).
create or replace function public.wa_templates(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._wa_scope(p_store);
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'store_id' order by t.name, t.language), '[]'::jsonb)
            from public.whatsapp_templates t where t.store_id = p_store);
end $$;

-- Anexos do representante: os das conversas dele e, só para ler, o catálogo da loja.
create or replace function public._wa_rep_object(p_name text, p_write boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare parts text[] := storage.foldername(p_name); v_rep uuid;
begin
  select r.id into v_rep from public.representatives r
    join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id
   where r.store_id::text = parts[1] and r.user_id = auth.uid() and m.active and m.role::text = 'representative';
  if v_rep is null then return false; end if;
  if parts[2] = 'catalogo' then return not p_write; end if;
  return exists (select 1 from public.whatsapp_conversations c where c.id::text = parts[2] and c.store_id::text = parts[1]
                  and not c.is_test and public._wa_rep(c.lead_id, c.customer_id) = v_rep);
end $$;
create policy whatsapp_media_rep_read on storage.objects for select to authenticated
  using (bucket_id = 'whatsapp-media' and public._wa_rep_object(name, false));
create policy whatsapp_media_rep_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'whatsapp-media' and public._wa_rep_object(name, true));

revoke all on function public._wa_scope(uuid) from public, anon, authenticated;
revoke all on function public.wa_templates(uuid), public._wa_rep_object(text, boolean) from public, anon;
grant execute on function public.wa_templates(uuid), public._wa_rep_object(text, boolean) to authenticated;
-- =====================================================================
-- Migration 045: o administrador emite pedido sem aprovação
-- Rollback: supabase/rollback/20261013000045_rollback.sql
--
-- O pedido nasce aprovado. Fica com o representante do cliente; cliente sem representante gera
-- pedido sem representante (sem comissão). Converter em venda continua sendo o passo que baixa estoque.
-- =====================================================================
alter table public.orders alter column representative_id drop not null;

-- sem representante não há quem ajuste nem reenvie: o pedido não pode voltar para essas situações
create or replace function public.tg_orders_needs_rep() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.representative_id is null and new.status in ('PENDING_APPROVAL', 'NEEDS_REVISION', 'REJECTED') then
    raise exception 'Este pedido não tem representante. Cancele e emita um novo.' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function public.tg_orders_needs_rep() from public, anon, authenticated;
create trigger orders_needs_rep before update on public.orders for each row execute function public.tg_orders_needs_rep();

create or replace function public._order_header(o public.orders) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(o) || jsonb_build_object(
    'customer_name', coalesce(c.trade_name, c.name), 'customer_code', c.code,
    'representative_name', (select name from public.representatives where id = o.representative_id),
    'sale_number', (select number from public.sales where id = o.converted_sale_id))
  from public.customers c where c.id = o.customer_id
$$;

create or replace function public.tg_order_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v record;
begin
  select o.number, o.store_id, r.user_id as rep_user, r.name as rep_name, coalesce(c.trade_name, c.name) as customer into v
    from public.orders o join public.customers c on c.id = o.customer_id
    left join public.representatives r on r.id = o.representative_id where o.id = new.order_id;

  if new.action = 'submitted' then
    perform public._notify(v.store_id, m.user_id, 'order_submitted', 'Pedido #' || v.number || ' para aprovar',
              v.rep_name || ' · ' || v.customer, '/pedidos?pedido=' || new.order_id)
       from public.store_members m where m.store_id = v.store_id and m.active and m.role::text = 'admin';
  elsif new.action in ('approved', 'rejected', 'revision_requested', 'converted', 'shipped', 'delivered', 'cancelled') then
    perform public._notify(v.store_id, v.rep_user, 'order_' || new.action,
      'Pedido #' || v.number || ' ' || case new.action
        when 'approved' then 'aprovado' when 'rejected' then 'rejeitado' when 'revision_requested' then 'precisa de ajustes'
        when 'converted' then 'em processamento' when 'shipped' then 'enviado' when 'delivered' then 'entregue' else 'cancelado' end,
      v.customer || coalesce(' — ' || new.notes, ''), '/pedidos?pedido=' || new.order_id);
  end if;
  return new;
end $$;

-- p_data: {customer_id, items:[{product_id, quantity, unit_price}], discount, notes, delivery_address, commercial_terms}
create or replace function public.admin_create_order(p_store uuid, p_data jsonb, p_request_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_key uuid; v_prev jsonb; o public.orders; c public.customers; v_subtotal numeric; v_discount numeric;
begin
  perform public._require_role(p_store, true);
  v_key := case when p_request_id is not null then md5('admin_order:' || auth.uid()::text || ':' || p_request_id::text)::uuid end;
  v_prev := public._idem_begin(p_store, v_key);
  if v_prev is not null then return v_prev; end if;

  select * into c from public.customers where id = (p_data->>'customer_id')::uuid and store_id = p_store and active;
  if not found then raise exception 'Escolha um cliente ativo.' using errcode = '22023'; end if;

  -- nasce rascunho e é aprovado em seguida: os avisos e o follow-up reagem à aprovação
  insert into public.orders(store_id, number, customer_id, representative_id, created_by)
  values (p_store, public._next_number(p_store, 'order'), c.id, c.representative_id, auth.uid()) returning * into o;
  v_subtotal := public._order_write_items(p_store, o.id, p_data->'items', true);
  v_discount := round(coalesce(nullif(p_data->>'discount', '')::numeric, 0), 2);
  if v_discount < 0 or v_discount > v_subtotal then raise exception 'Desconto inválido.' using errcode = '22023'; end if;

  begin
    update public.orders set subtotal = v_subtotal, discount = v_discount, total = v_subtotal - v_discount,
           notes = nullif(trim(coalesce(p_data->>'notes', '')), ''),
           delivery_address = nullif(trim(coalesce(p_data->>'delivery_address', '')), ''),
           commercial_terms = nullif(trim(coalesce(p_data->>'commercial_terms', '')), ''),
           status = 'APPROVED', approved_at = now(), approved_by = auth.uid()
     where id = o.id returning * into o;
  exception when check_violation then
    raise exception 'Observações, endereço ou condição comercial longos demais.' using errcode = '22023';
  end;

  perform public._order_log(o, 'created', null);
  perform public._order_log(o, 'approved', 'DRAFT');
  return public._idem_end(p_store, v_key, 'admin_create_order',
    jsonb_build_object('id', o.id, 'number', o.number, 'status', o.status, 'total', o.total));
end $$;
revoke all on function public.admin_create_order(uuid, jsonb, uuid) from public, anon;
grant execute on function public.admin_create_order(uuid, jsonb, uuid) to authenticated;

-- a conversa informa o cliente para o botão "Fazer novo pedido" (lead já convertido conta)
create or replace function public.admin_wa_conversation(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  return jsonb_build_object('conversation', to_jsonb(c),
    'order_customer_id', coalesce(c.customer_id, (select customer_id from public.b2b_leads where id = c.lead_id)),
    'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false),
    'assigned_name', (select full_name from public.profiles where id = c.assigned_to),
    'representative_name', (select name from public.representatives where id = public._wa_rep(c.lead_id, c.customer_id)),
    'messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'store_id' - 'conversation_id' order by m.id), '[]'::jsonb)
                   from (select m.*, p.full_name as author_name from public.whatsapp_messages m
                          left join public.profiles p on p.id = m.author_id
                         where m.conversation_id = c.id order by m.id desc limit 300) m));
end $$;

-- ===================== supabase/migrations/20261013000047_inteligencia_comercial.sql =====================
-- =====================================================================
-- Migration 047: Inteligência Comercial (fila de oportunidades para vendedores)
-- Rollback: supabase/rollback/20261013000047_rollback.sql
-- Documentação: docs/INTELIGENCIA_COMERCIAL.md
--
--   * sales_quotes        : registro simples de orçamento enviado (não existia no sistema);
--   * intel_settings      : limites das regras, por loja. A atualização automática nasce DESLIGADA;
--   * sales_opportunities : os alertas, com no máximo um aberto por condição (dedup_key);
--   * sales_opportunity_events : quem viu, tratou, dispensou etc.
--
-- Compra confirmada = venda 'confirmed' com cliente, pelo valor líquido de devoluções. Pedido não é compra.
-- As tabelas não têm grants: tudo passa pelas funções. intel_* = equipe, admin_intel_* = administrador,
-- rep_intel_* = representante (só a própria carteira).
-- =====================================================================

create table public.sales_quotes (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  number bigint not null,
  customer_id uuid not null,
  amount numeric(14,2) not null check (amount > 0),
  sent_on date not null,
  valid_until date check (valid_until is null or valid_until >= sent_on),
  status text not null default 'open' check (status in ('open', 'answered', 'accepted', 'refused', 'expired', 'cancelled')),
  notes text check (notes is null or length(notes) <= 1000),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  closed_at timestamptz,
  unique (id, store_id),
  unique (store_id, number),
  foreign key (customer_id, store_id) references public.customers(id, store_id) on delete cascade
);
create index sales_quotes_store_status_idx on public.sales_quotes(store_id, status, sent_on);
create index sales_quotes_customer_idx on public.sales_quotes(customer_id);
create trigger sales_quotes_updated before update on public.sales_quotes for each row execute function public.tg_set_updated_at();
create trigger audit_sales_quotes after insert or update or delete on public.sales_quotes for each row execute function public.tg_audit_row();

create table public.intel_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  enabled boolean not null default false,
  inactivity_days int not null default 30 check (inactivity_days between 1 and 730),
  repurchase_min_intervals int not null default 3 check (repurchase_min_intervals between 2 and 24),
  repurchase_window_days int not null default 3 check (repurchase_window_days between 0 and 60),
  period_days int not null default 30 check (period_days between 7 and 365),
  drop_pct numeric(5,2) not null default 25 check (drop_pct between 1 and 100),
  high_drop_pct numeric(5,2) not null default 50 check (high_drop_pct between 1 and 100),
  rise_pct numeric(5,2) not null default 25 check (rise_pct between 1 and 1000),
  min_period_orders int not null default 2 check (min_period_orders between 1 and 100),
  quote_wait_days int not null default 2 check (quote_wait_days between 0 and 60),       -- dias úteis (seg–sex)
  quote_high_amount numeric(14,2) not null default 1000 check (quote_high_amount >= 0),
  sla_days int not null default 2 check (sla_days between 1 and 60),                     -- prazo para a 1ª ação
  attribution_days int not null default 14 check (attribution_days between 1 and 180),   -- venda "associada"
  last_refresh_at timestamptz,
  updated_at timestamptz not null default now()
);
create trigger intel_settings_updated before update on public.intel_settings for each row execute function public.tg_set_updated_at();

create table public.sales_opportunities (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  customer_id uuid not null,
  quote_id uuid references public.sales_quotes(id) on delete cascade,
  kind text not null check (kind in ('inactive', 'repurchase', 'drop', 'rise', 'quote')),
  dedup_key text not null,  -- a condição: 'tipo:cliente' ou 'quote:orçamento'
  cycle_key text not null,  -- a ocorrência: muda quando há compra nova; impede recriar o que já foi tratado
  priority text not null check (priority in ('high', 'medium', 'opportunity')),
  days int not null default 0,
  reason text not null,
  evidence jsonb not null default '{}'::jsonb,
  status text not null default 'new' check (status in ('new', 'viewed', 'in_progress', 'treated', 'dismissed', 'resolved')),
  dismiss_reason text,
  next_action_on date,
  next_action_note text check (next_action_note is null or length(next_action_note) <= 500),
  first_action_at timestamptz,
  closed_at timestamptz,
  closed_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, store_id),
  foreign key (customer_id, store_id) references public.customers(id, store_id) on delete cascade,
  constraint sales_opportunities_dismiss_reason check (status <> 'dismissed' or length(trim(coalesce(dismiss_reason, ''))) >= 3)
);
create unique index sales_opportunities_open_uq on public.sales_opportunities(store_id, dedup_key)
  where status in ('new', 'viewed', 'in_progress');
create index sales_opportunities_list_idx on public.sales_opportunities(store_id, status, priority, kind, created_at);
create index sales_opportunities_customer_idx on public.sales_opportunities(customer_id, created_at desc);
create index sales_opportunities_key_idx on public.sales_opportunities(store_id, dedup_key, closed_at);

create table public.sales_opportunity_events (
  id bigint generated always as identity primary key,
  opportunity_id uuid not null,
  store_id uuid not null,
  user_id uuid references public.profiles(id) on delete set null,
  action text not null check (action in ('created', 'updated', 'viewed', 'started', 'contact', 'task', 'task_done', 'treated', 'dismissed', 'resolved')),
  note text check (note is null or length(note) <= 2000),
  created_at timestamptz not null default now(),
  foreign key (opportunity_id, store_id) references public.sales_opportunities(id, store_id) on delete cascade
);
create index sales_opportunity_events_idx on public.sales_opportunity_events(opportunity_id, id desc);

alter table public.sales_quotes enable row level security;
alter table public.intel_settings enable row level security;
alter table public.sales_opportunities enable row level security;
alter table public.sales_opportunity_events enable row level security;
revoke all on public.sales_quotes, public.intel_settings, public.sales_opportunities, public.sales_opportunity_events from anon, authenticated;

-- ---------- auxiliares (não expostas) ----------
create or replace function public._intel_settings(p_store uuid) returns public.intel_settings
language plpgsql stable security definer set search_path = public as $$
declare s public.intel_settings;
begin
  select * into s from public.intel_settings where store_id = p_store;
  if not found then
    s := row(p_store, false, 30, 3, 3, 30, 25, 50, 25, 2, 2, 1000, 2, 14, null, now())::public.intel_settings;
  end if;
  return s;
end $$;

create or replace function public._intel_today(p_store uuid) returns date
language sql stable security definer set search_path = public as $$
  select (now() at time zone coalesce((select timezone from public.stores where id = p_store), 'America/Sao_Paulo'))::date
$$;

create or replace function public._intel_brl(p numeric) returns text language sql immutable as $$
  select 'R$ ' || translate(to_char(coalesce(p, 0), 'FM999,999,999,990.00'), ',.', '.,')
$$;

-- Dias úteis (segunda a sexta) depois de p_from até p_to. Feriados não são considerados.
create or replace function public._intel_business_days(p_from date, p_to date) returns int language sql immutable as $$
  select count(*)::int from generate_series(p_from + 1, p_to, interval '1 day') d where extract(isodow from d) < 6
$$;

-- As regras. Só leitura: a prévia (modo simulado) e a geração usam exatamente o mesmo cálculo.
create or replace function public._intel_candidates(p_store uuid, p_customer uuid default null)
returns table (customer_id uuid, quote_id uuid, kind text, dedup_key text, cycle_key text, priority text, days int, reason text, evidence jsonb)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  cfg public.intel_settings := public._intel_settings(p_store);
  v_tz text := coalesce((select timezone from public.stores where id = p_store), 'America/Sao_Paulo');
  v_today date := public._intel_today(p_store);
  v_cur date;   -- o período atual é (v_cur, hoje]
  v_prev date;  -- o anterior é (v_prev, v_cur]
begin
  v_cur := v_today - cfg.period_days;
  v_prev := v_today - 2 * cfg.period_days;
  return query
  with sale as (
    select v.id, v.customer_id, (v.sold_at at time zone v_tz)::date as day, v.total - v.returned_amount as value
      from public.sales v
      join public.customers c on c.id = v.customer_id and c.store_id = v.store_id and c.active
     where v.store_id = p_store and v.status = 'confirmed' and (p_customer is null or v.customer_id = p_customer)
       and not (v.returned_amount > 0 and v.total - v.returned_amount <= 0)  -- devolvida por inteiro não é compra
       and (v.sold_at at time zone v_tz)::date <= v_today
  ),
  gap as (
    select d.customer_id, d.day, d.day - lag(d.day) over (partition by d.customer_id order by d.day) as diff
      from (select distinct x.customer_id, x.day from sale x) d   -- duas vendas no mesmo dia são uma compra
  ),
  stat as (
    select g.customer_id, max(g.day) as last_day, count(g.diff)::int as intervals,
           round((percentile_cont(0.5) within group (order by g.diff))::numeric)::int as median
      from gap g group by g.customer_id
  ),
  rep as (
    select s.*, s.last_day + s.median as expected from stat s where s.intervals >= cfg.repurchase_min_intervals
  ),
  per as (
    select x.customer_id,
           coalesce(sum(x.value) filter (where x.day > v_cur), 0) as cur_value,
           coalesce(sum(x.value) filter (where x.day <= v_cur), 0) as prev_value,
           count(*) filter (where x.day > v_cur)::int as cur_n,
           count(*) filter (where x.day <= v_cur)::int as prev_n
      from sale x where x.day > v_prev group by x.customer_id
  ),
  -- quantidades por unidade (kg, un, L não se somam entre si), já sem o que foi devolvido
  unit_qty as (
    select x.customer_id, u.code as unit,
           coalesce(sum(i.quantity - coalesce(r.qty, 0)) filter (where x.day > v_cur), 0) as cur_qty,
           coalesce(sum(i.quantity - coalesce(r.qty, 0)) filter (where x.day <= v_cur), 0) as prev_qty
      from sale x
      join public.sale_items i on i.sale_id = x.id
      join public.products p on p.id = i.product_id
      join public.units u on u.id = p.unit_id
      left join lateral (select sum(ri.quantity) as qty from public.sale_return_items ri where ri.sale_item_id = i.id) r on true
     where x.day > v_prev
     group by x.customer_id, u.code
  ),
  qty as (
    select q.customer_id, jsonb_agg(jsonb_build_object('unit', q.unit, 'current', q.cur_qty, 'previous', q.prev_qty) order by q.unit) as list,
           count(*) as n, max(q.cur_qty) as cur_qty, max(q.prev_qty) as prev_qty
      from unit_qty q group by q.customer_id
  ),
  var as (
    select p.*, q.list,
           case when p.prev_value > 0 then round((p.cur_value - p.prev_value) * 100 / p.prev_value, 1) end as value_pct,
           case when p.prev_n > 0 then round((p.cur_n - p.prev_n) * 100.0 / p.prev_n, 1) end as orders_pct,
           -- a quantidade só decide quando o cliente comprou uma única unidade de medida
           case when q.n = 1 and q.prev_qty > 0 then round((q.cur_qty - q.prev_qty) * 100 / q.prev_qty, 1) end as qty_pct
      from per p left join qty q on q.customer_id = p.customer_id
  ),
  judged as (
    select v.*,
           (v.prev_n >= cfg.min_period_orders and v.cur_n >= 1
             and - least(v.value_pct, v.orders_pct, v.qty_pct) > cfg.drop_pct) is true as is_drop,
           (v.cur_n >= cfg.min_period_orders and v.prev_n >= 1
             and greatest(v.value_pct, v.qty_pct) > cfg.rise_pct) is true as is_rise
      from var v
  ),
  quote as (
    select q.*, public._intel_business_days(q.sent_on, v_today) as waiting
      from public.sales_quotes q
      join public.customers c on c.id = q.customer_id and c.store_id = q.store_id and c.active
     where q.store_id = p_store and q.status = 'open' and (p_customer is null or q.customer_id = p_customer)
       and (q.valid_until is null or q.valid_until >= v_today)
  )
  select s.customer_id, null::uuid, 'inactive', 'inactive:' || s.customer_id, s.last_day::text, 'medium', v_today - s.last_day,
         format('Sem comprar há %s dias. Última compra em %s.', v_today - s.last_day, to_char(s.last_day, 'DD/MM/YYYY')),
         jsonb_build_object('last_purchase_on', s.last_day, 'days_since', v_today - s.last_day, 'limit_days', cfg.inactivity_days)
    from stat s where v_today - s.last_day >= cfg.inactivity_days
  union all
  select r.customer_id, null, 'repurchase', 'repurchase:' || r.customer_id, r.last_day::text,
         case when v_today > r.expected + cfg.repurchase_window_days then 'high' else 'medium' end, v_today - r.last_day,
         format('%s: última compra há %s dias; intervalo habitual de %s dias (previsão %s).',
                case when v_today > r.expected + cfg.repurchase_window_days then 'Recompra atrasada' else 'Próximo da recompra' end,
                v_today - r.last_day, r.median, to_char(r.expected, 'DD/MM/YYYY')),
         jsonb_build_object('last_purchase_on', r.last_day, 'days_since', v_today - r.last_day, 'median_days', r.median,
                            'intervals', r.intervals, 'expected_on', r.expected, 'window_days', cfg.repurchase_window_days)
    from rep r where v_today >= r.expected - cfg.repurchase_window_days
  union all
  select j.customer_id, null, k.kind, k.kind || ':' || j.customer_id, k.kind,
         case when k.kind = 'rise' then 'opportunity'
              when - least(j.value_pct, j.orders_pct, j.qty_pct) >= cfg.high_drop_pct then 'high' else 'medium' end,
         coalesce(v_today - s.last_day, 0),
         format('%s nos últimos %s dias: %s em %s compra(s), contra %s em %s no período anterior.',
                case when k.kind = 'drop' then 'Queda' else 'Aumento' end, cfg.period_days,
                public._intel_brl(j.cur_value), j.cur_n, public._intel_brl(j.prev_value), j.prev_n)
           || case when k.kind = 'rise' then ' Vale avaliar ampliar o mix ou planejar a reposição.' else '' end,
         jsonb_build_object('period_days', cfg.period_days,
           'current', jsonb_build_object('from', v_cur + 1, 'to', v_today, 'value', j.cur_value, 'orders', j.cur_n),
           'previous', jsonb_build_object('from', v_prev + 1, 'to', v_cur, 'value', j.prev_value, 'orders', j.prev_n),
           'value_pct', j.value_pct, 'orders_pct', j.orders_pct, 'quantity_pct', j.qty_pct, 'quantities', coalesce(j.list, '[]'::jsonb))
    from judged j
    join stat s on s.customer_id = j.customer_id
    cross join lateral (select case when j.is_drop then 'drop' when j.is_rise then 'rise' end as kind) k
   where k.kind is not null
  union all
  select q.customer_id, q.id, 'quote', 'quote:' || q.id, q.id::text,
         case when q.amount >= cfg.quote_high_amount then 'high' else 'medium' end, v_today - q.sent_on,
         format('Orçamento #%s de %s sem resposta há %s dia(s) útil(eis); enviado em %s.',
                q.number, public._intel_brl(q.amount), q.waiting, to_char(q.sent_on, 'DD/MM/YYYY')),
         jsonb_build_object('number', q.number, 'amount', q.amount, 'sent_on', q.sent_on, 'valid_until', q.valid_until,
                            'status', q.status, 'business_days', q.waiting, 'limit_days', cfg.quote_wait_days)
    from quote q where q.waiting >= cfg.quote_wait_days;
end $$;

create or replace function public._intel_log(p_id uuid, p_store uuid, p_action text, p_note text default null)
returns void language sql security definer set search_path = public as $$
  insert into public.sales_opportunity_events(opportunity_id, store_id, user_id, action, note)
  values (p_id, p_store, auth.uid(), p_action, left(nullif(trim(coalesce(p_note, '')), ''), 2000))
$$;

-- Gera, atualiza e resolve. Idempotente: pode rodar quantas vezes for. p_customer limita a um cliente.
create or replace function public._intel_refresh(p_store uuid, p_customer uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  cfg public.intel_settings := public._intel_settings(p_store);
  v_today date := public._intel_today(p_store);
  c record; o public.sales_opportunities; v_keys text[] := '{}';
begin
  perform pg_advisory_xact_lock(hashtextextended('intel:' || p_store::text, 0));
  perform set_config('app.intel_refreshing', 'on', true);

  update public.sales_quotes set status = 'expired', closed_at = now()
   where store_id = p_store and status = 'open' and valid_until < v_today and (p_customer is null or customer_id = p_customer);

  for c in select * from public._intel_candidates(p_store, p_customer) loop
    v_keys := v_keys || c.dedup_key;
    select * into o from public.sales_opportunities
     where store_id = p_store and dedup_key = c.dedup_key and status in ('new', 'viewed', 'in_progress') for update;
    if found then
      if (o.priority, o.cycle_key, o.days, o.reason, o.evidence) is distinct from (c.priority, c.cycle_key, c.days, c.reason, c.evidence) then
        update public.sales_opportunities set priority = c.priority, cycle_key = c.cycle_key, days = c.days, reason = c.reason,
               evidence = c.evidence, updated_at = now() where id = o.id;
        -- o texto muda todo dia; o histórico só registra o que muda a decisão
        if o.priority <> c.priority or o.cycle_key <> c.cycle_key then perform public._intel_log(o.id, p_store, 'updated', c.reason); end if;
      end if;
    elsif not exists (
      select 1 from public.sales_opportunities x
       where x.store_id = p_store and x.dedup_key = c.dedup_key and x.status in ('treated', 'dismissed')
         -- queda e aumento não têm "ocorrência": ficam em silêncio por um período após o tratamento
         and case when c.kind in ('drop', 'rise') then x.closed_at > now() - make_interval(days => cfg.period_days)
                  else x.cycle_key = c.cycle_key end)
    then
      insert into public.sales_opportunities(store_id, customer_id, quote_id, kind, dedup_key, cycle_key, priority, days, reason, evidence)
      values (p_store, c.customer_id, c.quote_id, c.kind, c.dedup_key, c.cycle_key, c.priority, c.days, c.reason, c.evidence)
      returning * into o;
      perform public._intel_log(o.id, p_store, 'created', c.reason);
    end if;
  end loop;

  for o in
    update public.sales_opportunities set status = 'resolved', closed_at = now(), updated_at = now()
     where store_id = p_store and status in ('new', 'viewed', 'in_progress') and (p_customer is null or customer_id = p_customer)
       and dedup_key <> all (v_keys)
    returning *
  loop
    perform public._intel_log(o.id, p_store, 'resolved', 'A condição deixou de existir.');
  end loop;

  if p_customer is null then
    insert into public.intel_settings(store_id, last_refresh_at) values (p_store, now())
    on conflict (store_id) do update set last_refresh_at = now();
  end if;
  perform set_config('app.intel_refreshing', 'off', true);
end $$;

-- Recalcula um cliente depois de um evento. Nunca derruba a operação que o disparou.
create or replace function public._intel_on_event(p_store uuid, p_customer uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_customer is null or current_setting('app.intel_refreshing', true) = 'on' then return; end if;
  if (public._intel_settings(p_store)).enabled
     or exists (select 1 from public.sales_opportunities where customer_id = p_customer and status in ('new', 'viewed', 'in_progress'))
  then
    perform public._intel_refresh(p_store, p_customer);
  end if;
exception when others then
  raise warning 'inteligência comercial: não foi possível recalcular o cliente % (%)', p_customer, sqlerrm;
end $$;

create or replace function public.tg_intel_event() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'customers' then perform public._intel_on_event(new.store_id, new.id);
  else perform public._intel_on_event(new.store_id, new.customer_id);
  end if;
  return null;
end $$;

-- adiado para o fim da transação: a venda já está com total, itens e devoluções gravados
create constraint trigger sales_intel after insert or update of status, total, returned_amount on public.sales
  deferrable initially deferred for each row execute function public.tg_intel_event();
create trigger sales_quotes_intel after insert or update on public.sales_quotes
  for each row execute function public.tg_intel_event();
create trigger customers_intel after update of active on public.customers
  for each row when (old.active is distinct from new.active) execute function public.tg_intel_event();

-- Rotina agendada (supabase/sales_intelligence_cron.sql). Só lojas que ligaram a atualização automática.
create or replace function public.intel_tick() returns void
language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  for v_store in select store_id from public.intel_settings where enabled loop
    begin
      perform public._intel_refresh(v_store);
    exception when others then
      raise warning 'inteligência comercial: loja % falhou (%)', v_store, sqlerrm;
    end;
  end loop;
end $$;

-- ---------- leitura (p_rep nulo = equipe) ----------
create or replace function public._intel_row(o public.sales_opportunities) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', o.id, 'kind', o.kind, 'priority', o.priority, 'status', o.status, 'reason', o.reason, 'evidence', o.evidence,
    'quote_id', o.quote_id, 'dismiss_reason', o.dismiss_reason, 'next_action_on', o.next_action_on, 'next_action_note', o.next_action_note,
    'created_at', o.created_at, 'updated_at', o.updated_at, 'closed_at', o.closed_at,
    'customer_id', c.id, 'customer_code', c.code, 'customer_name', coalesce(c.trade_name, c.name),
    'contact_name', c.contact_name, 'phone', coalesce(c.phone_mobile, c.phone_landline),
    'representative_id', c.representative_id, 'representative_name', (select name from public.representatives where id = c.representative_id),
    'opted_out', exists (select 1 from public.whatsapp_conversations w where w.customer_id = c.id and w.opted_out_at is not null),
    'last_purchase_at', (select max(sold_at) from public.sales v where v.customer_id = c.id and v.status = 'confirmed'),
    'last_contact_at', (select max(a.created_at) from public.commercial_activities a where a.customer_id = c.id and a.kind = 'note'))
  from public.customers c where c.id = o.customer_id
$$;

create or replace function public._intel_list(p_store uuid, p_rep uuid, p_filters jsonb, p_page int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_today date := public._intel_today(p_store);
  cfg public.intel_settings := public._intel_settings(p_store);
  v_status text := coalesce(nullif(f->>'status', ''), 'open');
  v_search text := lower(nullif(trim(f->>'search'), ''));
  v_rep text := nullif(f->>'representative', '');
  v_days int := nullif(f->>'days', '')::int;
  v_page int := greatest(coalesce(p_page, 1), 1);
  v_size constant int := 20;
  v_total int; v_rows jsonb;
begin
  with found as (
    select o.id, row_number() over (order by
             case o.priority when 'high' then 1 when 'medium' then 2 else 3 end,
             (o.next_action_on <= v_today) is not true,  -- tarefas vencidas ou de hoje primeiro
             o.days desc, o.created_at, o.id) as n
      from public.sales_opportunities o join public.customers c on c.id = o.customer_id
     where o.store_id = p_store and (p_rep is null or c.representative_id = p_rep)
       and case when v_status = 'open' then o.status in ('new', 'viewed', 'in_progress') else o.status = v_status end
       and (nullif(f->>'kind', '') is null or o.kind = f->>'kind')
       and (nullif(f->>'priority', '') is null or o.priority = f->>'priority')
       and (v_rep is null or case when v_rep = 'none' then c.representative_id is null else c.representative_id::text = v_rep end)
       and (v_days is null or o.created_at >= now() - make_interval(days => v_days))
       and (v_search is null or strpos(lower(concat_ws(' ', c.code, c.name, c.trade_name, c.contact_name)), v_search) > 0)
  )
  select (select count(*) from found),
         (select coalesce(jsonb_agg(public._intel_row(o) order by p.n), '[]'::jsonb)
            from (select * from found where n > (v_page - 1) * v_size order by n limit v_size) p
            join public.sales_opportunities o on o.id = p.id)
    into v_total, v_rows;

  return jsonb_build_object(
    'rows', v_rows, 'total', v_total, 'page_size', v_size, 'today', v_today,
    'enabled', cfg.enabled, 'last_refresh_at', cfg.last_refresh_at,
    'has_history', exists (select 1 from public.sales v join public.customers c on c.id = v.customer_id
                            where v.store_id = p_store and v.status = 'confirmed' and (p_rep is null or c.representative_id = p_rep)),
    'summary', (select coalesce(jsonb_agg(jsonb_build_object('priority', priority, 'kind', kind, 'count', n)), '[]'::jsonb)
                  from (select o.priority, o.kind, count(*) as n
                          from public.sales_opportunities o join public.customers c on c.id = o.customer_id
                         where o.store_id = p_store and (p_rep is null or c.representative_id = p_rep)
                           and o.status in ('new', 'viewed', 'in_progress')
                         group by 1, 2) s));
end $$;

-- Trava o alerta e confere o escopo: fora da carteira do representante é como se não existisse.
create or replace function public._intel_lock(p_store uuid, p_rep uuid, p_id uuid) returns public.sales_opportunities
language plpgsql security definer set search_path = public as $$
declare o public.sales_opportunities;
begin
  select x.* into o from public.sales_opportunities x join public.customers c on c.id = x.customer_id
   where x.id = p_id and x.store_id = p_store and (p_rep is null or c.representative_id = p_rep) for update of x;
  if not found then raise exception 'Oportunidade não encontrada.' using errcode = 'P0002'; end if;
  return o;
end $$;

create or replace function public._intel_require_customer(p_store uuid, p_rep uuid, p_customer uuid) returns public.customers
language plpgsql stable security definer set search_path = public as $$
declare c public.customers;
begin
  select * into c from public.customers where id = p_customer and store_id = p_store and (p_rep is null or representative_id = p_rep);
  if not found then raise exception 'Cliente não encontrado.' using errcode = 'P0002'; end if;
  return c;
end $$;

create or replace function public._intel_quote_json(q public.sales_quotes) returns jsonb
language sql stable security definer set search_path = public as $$
  select (to_jsonb(q) - 'store_id') || jsonb_build_object('customer_name', coalesce(c.trade_name, c.name), 'customer_code', c.code,
           'created_by_name', (select full_name from public.profiles where id = q.created_by))
    from public.customers c where c.id = q.customer_id
$$;

-- histórico comercial do cliente: orçamentos, alertas e contatos registrados
create or replace function public._intel_customer(p_store uuid, p_rep uuid, p_customer uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._intel_require_customer(p_store, p_rep, p_customer);
  return jsonb_build_object(
    'quotes', (select coalesce(jsonb_agg(public._intel_quote_json(q) order by q.number desc), '[]'::jsonb)
                 from (select * from public.sales_quotes where customer_id = p_customer order by number desc limit 20) q),
    'opportunities', (select coalesce(jsonb_agg(public._intel_row(o) order by o.created_at desc), '[]'::jsonb)
                        from (select * from public.sales_opportunities where customer_id = p_customer order by created_at desc limit 20) o),
    'contacts', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'note', a.note, 'created_at', a.created_at, 'user_name', p.full_name)
                                   order by a.id desc), '[]'::jsonb)
                   from (select * from public.commercial_activities where customer_id = p_customer and kind = 'note' order by id desc limit 20) a
                   left join public.profiles p on p.id = a.user_id));
end $$;

-- abrir a oportunidade marca como vista e registra quem viu
create or replace function public._intel_get(p_store uuid, p_rep uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o public.sales_opportunities := public._intel_lock(p_store, p_rep, p_id);
begin
  if o.status = 'new' then update public.sales_opportunities set status = 'viewed' where id = o.id returning * into o; end if;
  if not exists (select 1 from public.sales_opportunity_events where opportunity_id = o.id and action = 'viewed' and user_id = auth.uid()) then
    perform public._intel_log(o.id, p_store, 'viewed');
  end if;
  return public._intel_row(o) || public._intel_customer(p_store, p_rep, o.customer_id) || jsonb_build_object(
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'action', e.action, 'note', e.note, 'created_at', e.created_at,
                          'user_name', p.full_name) order by e.id desc), '[]'::jsonb)
                 from public.sales_opportunity_events e left join public.profiles p on p.id = e.user_id where e.opportunity_id = o.id),
    'sales', (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'number', v.number, 'sold_at', v.sold_at,
                          'total', v.total - v.returned_amount, 'status', v.status) order by v.sold_at desc), '[]'::jsonb)
                from (select * from public.sales where store_id = p_store and customer_id = o.customer_id order by sold_at desc limit 10) v));
end $$;

-- p_action: start | contact | task | task_done | treat | dismiss. p_data: {note, due_on}
create or replace function public._intel_act(p_store uuid, p_rep uuid, p_id uuid, p_action text, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  o public.sales_opportunities := public._intel_lock(p_store, p_rep, p_id);
  v_note text := nullif(trim(coalesce(p_data->>'note', '')), '');
  v_due date := nullif(p_data->>'due_on', '')::date;
begin
  if p_action is null or p_action not in ('start', 'contact', 'task', 'task_done', 'treat', 'dismiss') then
    raise exception 'Ação inválida.' using errcode = '22023';
  end if;
  if o.status not in ('new', 'viewed', 'in_progress') then
    raise exception 'Esta oportunidade já foi encerrada. Atualize a tela.' using errcode = 'P0001';
  end if;
  if length(coalesce(v_note, '')) > 500 then raise exception 'A observação deve ter no máximo 500 caracteres.' using errcode = '22023'; end if;
  if p_action = 'contact' and coalesce(length(v_note), 0) < 3 then raise exception 'Descreva o contato feito.' using errcode = '22023'; end if;
  if p_action = 'dismiss' and coalesce(length(v_note), 0) < 3 then raise exception 'Informe o motivo para dispensar.' using errcode = '22023'; end if;
  if p_action = 'task' and (v_due is null or v_due < public._intel_today(p_store) or v_note is null) then
    raise exception 'Informe o que fazer e uma data a partir de hoje.' using errcode = '22023';
  end if;

  if p_action = 'contact' then
    insert into public.commercial_activities(store_id, customer_id, user_id, kind, note)
    values (p_store, o.customer_id, auth.uid(), 'note', v_note);
  end if;
  update public.sales_opportunities set
      status = case p_action when 'treat' then 'treated' when 'dismiss' then 'dismissed' else 'in_progress' end,
      first_action_at = coalesce(first_action_at, now()),
      next_action_on = case p_action when 'task' then v_due when 'task_done' then null else next_action_on end,
      next_action_note = case p_action when 'task' then v_note when 'task_done' then null else next_action_note end,
      dismiss_reason = case when p_action = 'dismiss' then v_note else dismiss_reason end,
      closed_at = case when p_action in ('treat', 'dismiss') then now() end,
      closed_by = case when p_action in ('treat', 'dismiss') then auth.uid() end,
      updated_at = now()
   where id = o.id;
  perform public._intel_log(o.id, p_store,
    case p_action when 'start' then 'started' when 'treat' then 'treated' when 'dismiss' then 'dismissed' else p_action end,
    case when p_action = 'task' then v_note || ' (para ' || to_char(v_due, 'DD/MM/YYYY') || ')' else v_note end);
end $$;

-- ---------- orçamentos ----------
create or replace function public._intel_quotes(p_store uuid, p_rep uuid, p_status text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(public._intel_quote_json(q) order by q.number desc), '[]'::jsonb)
    from (select x.* from public.sales_quotes x join public.customers c on c.id = x.customer_id
           where x.store_id = p_store and (p_rep is null or c.representative_id = p_rep)
             and (nullif(p_status, '') is null or x.status = p_status)
           order by x.number desc limit 500) q
$$;

-- p_data: {id?, customer_id, amount, sent_on, valid_until?, notes?}
create or replace function public._intel_save_quote(p_store uuid, p_rep uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p_data->>'id', '')::uuid;
  v_today date := public._intel_today(p_store);
  v_amount numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_sent date := coalesce(nullif(p_data->>'sent_on', '')::date, v_today);
  v_valid date := nullif(p_data->>'valid_until', '')::date;
  v_notes text := nullif(trim(coalesce(p_data->>'notes', '')), '');
  c public.customers; q public.sales_quotes;
begin
  c := public._intel_require_customer(p_store, p_rep, nullif(p_data->>'customer_id', '')::uuid);
  if v_amount is null or v_amount <= 0 then raise exception 'Informe o valor do orçamento.' using errcode = '22023'; end if;
  if v_sent > v_today then raise exception 'A data de envio não pode estar no futuro.' using errcode = '22023'; end if;
  if v_valid is not null and v_valid < v_sent then raise exception 'A validade não pode ser anterior ao envio.' using errcode = '22023'; end if;
  if length(coalesce(v_notes, '')) > 1000 then raise exception 'A observação deve ter no máximo 1000 caracteres.' using errcode = '22023'; end if;
  if v_id is null then
    if not c.active then raise exception 'O cliente está inativo.' using errcode = 'P0001'; end if;
    insert into public.sales_quotes(store_id, number, customer_id, amount, sent_on, valid_until, notes, created_by)
    values (p_store, public._next_number(p_store, 'quote'), c.id, v_amount, v_sent, v_valid, v_notes, auth.uid()) returning id into v_id;
  else
    select * into q from public.sales_quotes where id = v_id and store_id = p_store and customer_id = c.id for update;
    if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0002'; end if;
    if q.status <> 'open' then raise exception 'Só orçamentos em aberto podem ser editados.' using errcode = 'P0001'; end if;
    update public.sales_quotes set amount = v_amount, sent_on = v_sent, valid_until = v_valid, notes = v_notes where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function public._intel_quote_status(p_store uuid, p_rep uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare q public.sales_quotes;
begin
  select x.* into q from public.sales_quotes x join public.customers c on c.id = x.customer_id
   where x.id = p_id and x.store_id = p_store and (p_rep is null or c.representative_id = p_rep) for update of x;
  if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0002'; end if;
  if p_status is null or p_status not in ('answered', 'accepted', 'refused', 'expired', 'cancelled') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if q.status not in ('open', 'answered') then raise exception 'Este orçamento já foi encerrado.' using errcode = 'P0001'; end if;
  update public.sales_quotes set status = p_status, closed_at = now() where id = q.id;
end $$;

-- ---------- equipe (administrador e operador) ----------
create or replace function public.intel_list(p_store uuid, p_filters jsonb default '{}'::jsonb, p_page int default 1)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin perform public._require_role(p_store); return public._intel_list(p_store, null, p_filters, p_page); end $$;

create or replace function public.intel_get(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin perform public._require_role(p_store); return public._intel_get(p_store, null, p_id); end $$;

create or replace function public.intel_act(p_store uuid, p_id uuid, p_action text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin perform public._require_role(p_store); perform public._intel_act(p_store, null, p_id, p_action, p_data); end $$;

create or replace function public.intel_customer(p_store uuid, p_customer uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin perform public._require_role(p_store); return public._intel_customer(p_store, null, p_customer); end $$;

create or replace function public.intel_quotes(p_store uuid, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin perform public._require_role(p_store); return public._intel_quotes(p_store, null, p_status); end $$;

create or replace function public.intel_save_quote(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
begin perform public._require_role(p_store); return public._intel_save_quote(p_store, null, p_data); end $$;

create or replace function public.intel_quote_status(p_store uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
begin perform public._require_role(p_store); perform public._intel_quote_status(p_store, null, p_id, p_status); end $$;

-- ---------- representante (só a própria carteira) ----------
create or replace function public.rep_intel_list(p_store uuid, p_filters jsonb default '{}'::jsonb, p_page int default 1)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin return public._intel_list(p_store, v_rep, p_filters - 'representative', p_page); end $$;

create or replace function public.rep_intel_get(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin return public._intel_get(p_store, v_rep, p_id); end $$;

create or replace function public.rep_intel_act(p_store uuid, p_id uuid, p_action text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin perform public._intel_act(p_store, v_rep, p_id, p_action, p_data); end $$;

create or replace function public.rep_intel_customer(p_store uuid, p_customer uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin return public._intel_customer(p_store, v_rep, p_customer); end $$;

create or replace function public.rep_intel_quotes(p_store uuid, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin return public._intel_quotes(p_store, v_rep, p_status); end $$;

create or replace function public.rep_intel_save_quote(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin return public._intel_save_quote(p_store, v_rep, p_data); end $$;

create or replace function public.rep_intel_quote_status(p_store uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin perform public._intel_quote_status(p_store, v_rep, p_id, p_status); end $$;

-- ---------- administrador ----------
create or replace function public.admin_intel_settings(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return to_jsonb(public._intel_settings(p_store)) - 'store_id';
end $$;

create or replace function public.admin_intel_save_settings(p_store uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare s public.intel_settings;
begin
  perform public._require_role(p_store, true);
  -- campos ausentes mantêm o valor atual; loja e datas de controle não vêm do navegador
  s := jsonb_populate_record(public._intel_settings(p_store), coalesce(p_data, '{}'::jsonb) - 'store_id' - 'last_refresh_at' - 'updated_at');
  begin
    insert into public.intel_settings select s.*
    on conflict (store_id) do update set (enabled, inactivity_days, repurchase_min_intervals, repurchase_window_days, period_days, drop_pct,
        high_drop_pct, rise_pct, min_period_orders, quote_wait_days, quote_high_amount, sla_days, attribution_days)
      = (s.enabled, s.inactivity_days, s.repurchase_min_intervals, s.repurchase_window_days, s.period_days, s.drop_pct,
        s.high_drop_pct, s.rise_pct, s.min_period_orders, s.quote_wait_days, s.quote_high_amount, s.sla_days, s.attribution_days);
  exception when check_violation or not_null_violation then
    raise exception 'Algum limite está fora do permitido. Revise os valores.' using errcode = '22023';
  end;
  perform public._audit(p_store, 'intel_settings', 'intel_settings', p_store, to_jsonb(s) - 'store_id');
end $$;

create or replace function public.admin_intel_refresh(p_store uuid)
returns void language plpgsql security definer set search_path = public as $$
begin perform public._require_role(p_store, true); perform public._intel_refresh(p_store); end $$;

-- modo simulado: o que as regras apontariam hoje, sem gravar nada
create or replace function public.admin_intel_preview(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return (
    select jsonb_build_object('total', count(*), 'rows', coalesce(jsonb_agg(jsonb_build_object(
             'kind', x.kind, 'priority', x.priority, 'customer_name', coalesce(c.trade_name, c.name), 'reason', x.reason)
             order by case x.priority when 'high' then 1 when 'medium' then 2 else 3 end, x.days desc) filter (where x.n <= 100), '[]'::jsonb))
      from (select y.*, row_number() over (order by case y.priority when 'high' then 1 when 'medium' then 2 else 3 end, y.days desc) as n
              from public._intel_candidates(p_store) y) x
      join public.customers c on c.id = x.customer_id);
end $$;

-- Métricas dos alertas gerados no período. "Venda associada" não significa venda causada pelo alerta.
create or replace function public.admin_intel_metrics(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  cfg public.intel_settings;
  v_tz text; v_from timestamptz; v_to timestamptz;
begin
  perform public._require_role(p_store, true);
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Período inválido.' using errcode = '22023'; end if;
  cfg := public._intel_settings(p_store);
  select timezone into v_tz from public.stores where id = p_store;
  v_from := p_from::timestamp at time zone v_tz;
  v_to := (p_to + 1)::timestamp at time zone v_tz;
  return (
    with o as (select * from public.sales_opportunities where store_id = p_store and created_at >= v_from and created_at < v_to)
    select jsonb_build_object(
      'generated', (select count(*) from o),
      'by_kind', (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'count', n) order by n desc), '[]'::jsonb)
                    from (select kind, count(*) as n from o group by kind) k),
      'treated', (select count(*) from o where status = 'treated'),
      'treated_on_time', (select count(*) from o where status = 'treated' and first_action_at <= created_at + make_interval(days => cfg.sla_days)),
      'avg_hours_to_action', (select round((avg(extract(epoch from first_action_at - created_at)) / 3600)::numeric, 1) from o where first_action_at is not null),
      'with_sale', (select count(*) from o where exists (select 1 from public.sales v where v.store_id = p_store and v.customer_id = o.customer_id
                      and v.status = 'confirmed' and v.sold_at > o.created_at and v.sold_at <= o.created_at + make_interval(days => cfg.attribution_days))),
      -- cada venda conta uma vez, mesmo que o cliente tenha tido vários alertas tratados
      'treated_revenue', (select sum(v.total - v.returned_amount) from public.sales v where v.store_id = p_store and v.status = 'confirmed'
                      and exists (select 1 from o where o.status = 'treated' and o.customer_id = v.customer_id
                                    and v.sold_at > o.closed_at and v.sold_at <= o.closed_at + make_interval(days => cfg.attribution_days))),
      'dismissed', (select coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'count', n) order by n desc), '[]'::jsonb)
                      from (select dismiss_reason as reason, count(*) as n from o where status = 'dismissed' group by 1) d),
      'open_by_seller', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'count', n) order by n desc), '[]'::jsonb)
                           from (select r.name, count(*) as n from public.sales_opportunities x join public.customers c on c.id = x.customer_id
                                   left join public.representatives r on r.id = c.representative_id
                                  where x.store_id = p_store and x.status in ('new', 'viewed', 'in_progress') group by r.name) s),
      'sla_days', cfg.sla_days, 'attribution_days', cfg.attribution_days));
end $$;

-- ---------- permissões ----------
revoke all on function public._intel_settings(uuid), public._intel_today(uuid), public._intel_brl(numeric),
  public._intel_business_days(date, date), public._intel_candidates(uuid, uuid), public._intel_log(uuid, uuid, text, text),
  public._intel_refresh(uuid, uuid), public._intel_on_event(uuid, uuid), public.tg_intel_event(), public.intel_tick(),
  public._intel_row(public.sales_opportunities), public._intel_list(uuid, uuid, jsonb, int), public._intel_lock(uuid, uuid, uuid),
  public._intel_require_customer(uuid, uuid, uuid), public._intel_quote_json(public.sales_quotes), public._intel_customer(uuid, uuid, uuid),
  public._intel_get(uuid, uuid, uuid), public._intel_act(uuid, uuid, uuid, text, jsonb), public._intel_quotes(uuid, uuid, text),
  public._intel_save_quote(uuid, uuid, jsonb), public._intel_quote_status(uuid, uuid, uuid, text)
  from public, anon, authenticated;

do $$
declare f regprocedure;
begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'public'::regnamespace
            and proname ~ '^(rep_|admin_)?intel_' and proname <> 'intel_tick' loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
