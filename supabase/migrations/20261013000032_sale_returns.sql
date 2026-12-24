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
