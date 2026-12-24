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

