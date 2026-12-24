-- Os vínculos de carteira, a cidade e a UF dos clientes são perdidos.
drop function if exists public.rep_convert_lead(uuid, uuid, jsonb), public.admin_transfer_customers(uuid, uuid[], uuid),
  public.rep_list_customers(uuid), public.rep_customer_orders(uuid, uuid), public.rep_update_customer(uuid, uuid, jsonb);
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
drop function if exists public._convert_lead(public.b2b_leads, uuid, jsonb, text, uuid);
alter table public.b2b_leads drop column converted_at, drop column converted_by;
drop trigger if exists customers_transfer_history on public.customers;
drop function if exists public.tg_customers_transfer_history();
drop trigger if exists sales_representative on public.sales;
drop function if exists public.tg_sales_representative();
alter table public.sales drop constraint sales_representative_fk, drop column representative_id;
drop view public.v_customer_summary;
alter table public.customers drop constraint customers_representative_fk, drop column representative_id, drop column lead_id,
  drop column city, drop column state;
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
