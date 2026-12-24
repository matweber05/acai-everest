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
