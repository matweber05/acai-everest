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
