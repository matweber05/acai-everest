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
