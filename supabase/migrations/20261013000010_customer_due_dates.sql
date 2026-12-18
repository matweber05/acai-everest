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
