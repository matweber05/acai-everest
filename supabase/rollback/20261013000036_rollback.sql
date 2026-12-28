-- Rollback da 036. Apaga conversas, mensagens e os leads criados pelo WhatsApp (exporte antes, se precisar).
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_wa\_%' or p.proname like 'wa\_%' or p.proname like 'admin\_wa\_%')
  loop execute format('drop function %s cascade', f.sig); end loop;
end $$;
drop table if exists public.whatsapp_messages, public.whatsapp_conversations, public.whatsapp_settings, public.whatsapp_templates;
drop function if exists public.tg_wa_message_rep(), public.tg_wa_conversation_linked();
drop trigger if exists b2b_leads_test_guard on public.b2b_leads;
drop function if exists public.tg_b2b_leads_test_guard();

create or replace function public._commercial_metrics(
  p_store uuid, p_rep uuid, p_from date, p_to date,
  p_lead_status text, p_origin text, p_order_status text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_unit text; v_res jsonb; v_tz constant text := 'America/Sao_Paulo';
begin
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 1100 then
    raise exception 'Período inválido (máximo de 3 anos).' using errcode = '22023';
  end if;
  v_unit := case when p_to - p_from <= 45 then 'day' else 'month' end;

  with leads as (
    select l.representative_id as rep, l.status, l.customer_id,
           (coalesce(l.assigned_at, l.created_at) at time zone v_tz)::date as entered,
           case when l.customer_id is not null then (coalesce(l.converted_at, l.status_changed_at, l.created_at) at time zone v_tz)::date end as converted
      from public.b2b_leads l
     where l.store_id = p_store and (p_rep is null or l.representative_id = p_rep)
       and (p_lead_status is null or l.status = p_lead_status) and (p_origin is null or l.origin = p_origin)
  ), ords as (
    select o.representative_id as rep, o.status, o.total, o.approved_at, (o.submitted_at at time zone v_tz)::date as sent
      from public.orders o
     where o.store_id = p_store and o.status <> 'DRAFT' and (p_rep is null or o.representative_id = p_rep)
       and (p_order_status is null or o.status = p_order_status)
  ), sent as (
    select * from ords where sent between p_from and p_to
  ), sold as (
    select s.representative_id as rep, s.total, (s.sold_at at time zone v_tz)::date as day
      from public.sales s
     where s.store_id = p_store and s.status = 'confirmed' and s.representative_id is not null
       and (p_rep is null or s.representative_id = p_rep)
       and (s.sold_at at time zone v_tz)::date between p_from and p_to
  ), buckets as (
    select d::date as bucket
      from generate_series(date_trunc(v_unit, p_from::timestamp), p_to::timestamp, ('1 ' || v_unit)::interval) d
  ), custs as (
    select representative_id as rep from public.customers
     where store_id = p_store and active and representative_id is not null and (p_rep is null or representative_id = p_rep)
  )
  select jsonb_build_object(
    'unit', v_unit,
    -- situação atual (não depende do período)
    'now', jsonb_build_object(
      'leads_assigned', (select count(*) from leads where rep is not null),
      'leads_unassigned', (select count(*) from leads where rep is null and status not in ('won', 'lost')),
      'leads_negotiating', (select count(*) from leads where rep is not null and status = 'qualified'),
      'leads_converted', (select count(*) from leads where rep is not null and customer_id is not null),
      'active_customers', (select count(*) from custs),
      'pending_orders', (select count(*) from ords where status = 'PENDING_APPROVAL'),
      'approved_orders', (select count(*) from ords where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED'))),
    'period', jsonb_build_object(
      'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to),
      'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to),
      -- dos leads que entraram no período, quantos já viraram cliente
      'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(customer_id) / count(*), 1) end
                            from leads where rep is not null and entered between p_from and p_to),
      'orders_sent', (select count(*) from sent),
      'orders_pending', (select count(*) from sent where status = 'PENDING_APPROVAL'),
      'orders_approved', (select count(*) from sent where status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
      'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED')),
      'sales_count', (select count(*) from sold),
      'sales_value', (select coalesce(sum(total), 0) from sold)),
    'series', (select coalesce(jsonb_agg(jsonb_build_object('bucket', b.bucket,
        'leads', (select count(*) from leads where rep is not null and entered between p_from and p_to and date_trunc(v_unit, entered::timestamp)::date = b.bucket),
        'converted', (select count(*) from leads where rep is not null and converted between p_from and p_to and date_trunc(v_unit, converted::timestamp)::date = b.bucket),
        'orders', (select count(*) from sent where date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'orders_value', (select coalesce(sum(total), 0) from sent where status not in ('REJECTED', 'CANCELLED') and date_trunc(v_unit, sent::timestamp)::date = b.bucket),
        'sales_value', (select coalesce(sum(total), 0) from sold where date_trunc(v_unit, day::timestamp)::date = b.bucket)
      ) order by b.bucket), '[]'::jsonb) from buckets b),
    'by_rep', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name,
        'active', public._rep_assignable(r.store_id, r.id) and r.user_id is not null,
        'leads', (select count(*) from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'converted', (select count(*) from leads l where l.rep = r.id and l.converted between p_from and p_to),
        'conversion_rate', (select case when count(*) = 0 then null else round(100.0 * count(l.customer_id) / count(*), 1) end
                              from leads l where l.rep = r.id and l.entered between p_from and p_to),
        'customers', (select count(*) from custs c where c.rep = r.id),
        'orders_pending', (select count(*) from ords o where o.rep = r.id and o.status = 'PENDING_APPROVAL'),
        'orders_approved', (select count(*) from sent o where o.rep = r.id and o.status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED')),
        'orders_value', (select coalesce(sum(o.total), 0) from sent o where o.rep = r.id and o.status not in ('REJECTED', 'CANCELLED')),
        'sales_count', (select count(*) from sold s where s.rep = r.id),
        'sales_value', (select coalesce(sum(s.total), 0) from sold s where s.rep = r.id)
      ) order by r.name), '[]'::jsonb)
      from public.representatives r where r.store_id = p_store and (p_rep is null or r.id = p_rep))
  ) into v_res;
  return v_res;
end $$;

delete from public.commercial_activities where lead_id in (select id from public.b2b_leads where origin = 'whatsapp');
delete from public.b2b_leads where origin = 'whatsapp';
update public.b2b_leads set segment = 'outro' where segment in ('cafeteria', 'distribuidor');
alter table public.b2b_leads drop constraint b2b_leads_origin_check, drop constraint b2b_leads_segment_check,
  drop column qualification_status, drop column interested_products, drop column monthly_purchase_range,
  drop column purchase_frequency, drop column phone_e164, drop column whatsapp_contact_id,
  drop column out_of_coverage, drop column is_test;
alter table public.b2b_leads
  add constraint b2b_leads_origin_check check (origin in ('landing', 'admin', 'representative')),
  add constraint b2b_leads_segment_check check (segment in ('acaiteria', 'sorveteria', 'restaurante', 'lanchonete', 'mercado', 'outro'));
