-- =====================================================================
-- Migration 023: leads passam a ter loja e (opcionalmente) representante
-- Rollback: supabase/rollback/20261013000023_rollback.sql
--
-- Substitui a decisão da 018 ("admin de qualquer loja vê todos"). Os leads da landing page vão para
-- a loja marcada em stores.receives_site_leads (a primeira criada). submit_b2b_lead não muda.
-- =====================================================================
alter table public.stores add column receives_site_leads boolean not null default false;
create unique index stores_one_receives_site_leads on public.stores ((true)) where receives_site_leads;
update public.stores set receives_site_leads = true
 where id = (select id from public.stores order by created_at, id limit 1);

create or replace function public.tg_stores_first_receives_leads() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.stores where receives_site_leads) then new.receives_site_leads := true; end if;
  return new;
end $$;
create trigger stores_first_receives_leads before insert on public.stores
  for each row execute function public.tg_stores_first_receives_leads();

alter table public.b2b_leads
  add column store_id uuid references public.stores(id) on delete set null,
  add column representative_id uuid,
  add column assigned_at timestamptz,
  add column assigned_by uuid references public.profiles(id) on delete set null,
  add column origin text not null default 'landing' check (origin in ('landing', 'admin', 'representative')),
  add constraint b2b_leads_representative_fk foreign key (representative_id, store_id)
    references public.representatives(id, store_id) on delete set null (representative_id);
create index b2b_leads_store_idx on public.b2b_leads(store_id, created_at desc);
create index b2b_leads_representative_idx on public.b2b_leads(representative_id) where representative_id is not null;

update public.b2b_leads set store_id = (select id from public.stores where receives_site_leads);

create or replace function public.tg_b2b_leads_owner() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and new.store_id is null then
    select id into new.store_id from public.stores where receives_site_leads;
  end if;
  -- sem loja não há representante (a FK composta não confere linhas com store_id nulo)
  if new.store_id is null then new.representative_id := null; end if;
  return new;
end $$;
create trigger b2b_leads_owner before insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_owner();
revoke all on function public.tg_stores_first_receives_leads(), public.tg_b2b_leads_owner() from public, anon, authenticated;

-- Lead visível ao administrador da loja dele (ou a qualquer admin se ainda não houver loja).
create or replace function public._can_admin_lead(p_store uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_store is null then public.is_any_store_admin() else public.is_store_admin(p_store) end
$$;
revoke all on function public._can_admin_lead(uuid) from public, anon, authenticated;

create or replace function public.list_b2b_leads() returns setof public.b2b_leads
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_lead_admin();
  return query select * from public.b2b_leads l where public._can_admin_lead(l.store_id)
                order by l.created_at desc limit 2000;
end $$;

create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select store_id into v_store from public.b2b_leads where id = p_id for update;
  if not found or not public._can_admin_lead(v_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  update public.b2b_leads
     set status = p_status,
         internal_note = nullif(trim(coalesce(p_note, '')), ''),
         status_changed_at = case when status is distinct from p_status then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_id;
end $$;

create or replace function public.convert_b2b_lead(p_lead_id uuid, p_store_id uuid, p_customer jsonb, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_lead public.b2b_leads;
  v_cust public.customers;
  v_doc text := nullif(regexp_replace(coalesce(p_customer->>'document', ''), '\D', '', 'g'), '');
  v_created boolean := false;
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
  if v_lead.customer_id is not null then
    raise exception 'Este lead já foi convertido em cliente.' using errcode = 'P0001';
  end if;

  if v_doc is not null then
    select * into v_cust from public.customers where store_id = p_store_id and document = v_doc;
  end if;

  if v_cust.id is null then
    begin
      insert into public.customers(store_id, person_type, name, trade_name, document, contact_name, phone_mobile, email, address)
      values (p_store_id,
              coalesce(p_customer->>'person_type', 'pj'),
              trim(coalesce(p_customer->>'name', '')),
              nullif(trim(p_customer->>'trade_name'), ''),
              v_doc,
              nullif(trim(p_customer->>'contact_name'), ''),
              nullif(trim(p_customer->>'phone_mobile'), ''),
              nullif(trim(p_customer->>'email'), ''),
              nullif(trim(p_customer->>'address'), ''))
      returning * into v_cust;
      v_created := true;
    exception when check_violation then
      raise exception 'Revise o nome, o CPF/CNPJ e o e-mail do cliente.' using errcode = '22023';
    end;
  end if;

  update public.b2b_leads
     set customer_id = v_cust.id,
         store_id = p_store_id,
         status = 'won',
         internal_note = case when p_note is null then internal_note else nullif(trim(p_note), '') end,
         status_changed_at = case when status is distinct from 'won' then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_lead_id;

  return jsonb_build_object('id', v_cust.id, 'code', v_cust.code, 'name', v_cust.name, 'created', v_created);
end $$;
