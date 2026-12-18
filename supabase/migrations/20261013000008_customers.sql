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
