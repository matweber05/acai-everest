-- Desfaz a etapa 1 de comissões. APAGA o histórico de recebimentos parciais:
-- vendas parcialmente recebidas voltam a aparecer em aberto pelo valor total.
drop view public.v_receivables;
create view public.v_receivables with (security_invoker = true) as
select s.id as sale_id, s.store_id, s.number, s.sold_at, s.total, s.due_date,
       s.customer_id, c.code as customer_code, c.name as customer_name, c.trade_name as customer_trade_name
  from public.sales s join public.customers c on c.id = s.customer_id
 where s.status = 'confirmed' and s.paid_at is null and s.due_date is not null;
grant select on public.v_receivables to authenticated;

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
         sum(total) filter (where due_date is not null and paid_at is null) as open_amount,
         sum(total) filter (where due_date is not null and paid_at is null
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
drop trigger sales_auto_receipt on public.sales;
drop trigger sales_cancel_receipts on public.sales;
drop function public.register_sale_receipt(uuid, uuid, numeric, date, text, text, uuid);
drop function public.reverse_sale_receipt(uuid, uuid, text, date);
drop function public._reverse_receipt(public.sale_receipts, text);
drop function public._open_receipts(uuid);
drop table public.sale_receipts;
drop function public.tg_sale_receipts_apply();
drop function public.tg_sales_auto_receipt();
drop function public.tg_sales_cancel_receipts();
alter table public.sales drop column received_amount;
alter table public.sales drop constraint sales_id_store_uq;
