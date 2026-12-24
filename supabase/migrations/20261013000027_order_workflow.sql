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
