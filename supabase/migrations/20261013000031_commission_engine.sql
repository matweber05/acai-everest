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
