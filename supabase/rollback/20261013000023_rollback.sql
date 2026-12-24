drop trigger if exists b2b_leads_owner on public.b2b_leads;
drop function if exists public.tg_b2b_leads_owner();
alter table public.b2b_leads drop constraint if exists b2b_leads_representative_fk,
  drop column if exists store_id, drop column if exists representative_id, drop column if exists assigned_at,
  drop column if exists assigned_by, drop column if exists origin;
drop trigger if exists stores_first_receives_leads on public.stores;
drop function if exists public.tg_stores_first_receives_leads();
alter table public.stores drop column if exists receives_site_leads;

create or replace function public.list_b2b_leads() returns setof public.b2b_leads
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_lead_admin();
  return query select * from public.b2b_leads order by created_at desc limit 2000;
end $$;

create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_old text;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select status into v_old from public.b2b_leads where id = p_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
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
  if not found then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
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
         status = 'won',
         internal_note = case when p_note is null then internal_note else nullif(trim(p_note), '') end,
         status_changed_at = case when status is distinct from 'won' then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_lead_id;

  return jsonb_build_object('id', v_cust.id, 'code', v_cust.code, 'name', v_cust.name, 'created', v_created);
end $$;

drop function if exists public._can_admin_lead(uuid);
