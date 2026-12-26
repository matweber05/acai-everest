-- =====================================================================
-- Comissões, etapa 5: o representante consulta as próprias comissões.
-- Rollback: supabase/rollback/20261013000034_rollback.sql
--
-- Quem é o representante vem de auth.uid() (_rep_id), nunca do navegador.
-- As tabelas continuam fechadas para ele; estas funções devolvem só o que é dele.
-- =====================================================================
create or replace function public.rep_get_commission_summary(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid; v_tz text; v_res jsonb;
begin
  v_rep := public._rep_id(p_store);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 731 then
    raise exception 'Período inválido (máximo de 2 anos).' using errcode = '22023';
  end if;
  select timezone into v_tz from public.stores where id = p_store;
  with mine as (
    select c.*, (c.created_at at time zone v_tz)::date as day from public.commissions c
     where c.store_id = p_store and c.representative_id = v_rep
  ),
  live as (select * from mine where status not in ('CANCELLED', 'REVERSED')),
  per as (select * from live where day between p_from and p_to),
  pays as (select * from public.commission_payments where store_id = p_store and representative_id = v_rep and status = 'CONFIRMED'),
  sold as (
    select s.id, s.customer_id, s.total - s.returned_amount as net, t.commission_type
      from public.sales s left join public.sale_commission_terms t on t.sale_id = s.id
     where s.store_id = p_store and s.representative_id = v_rep and s.status = 'confirmed'
       and (s.sold_at at time zone v_tz)::date between p_from and p_to
  )
  select jsonb_build_object(
    'generated', (select coalesce(sum(commission_amount), 0) from per),
    'gross_profit', (select coalesce(sum(gross_profit_amount), 0) from per),
    'received', (select coalesce(sum(amount), 0) from pays where payment_date between p_from and p_to),
    'received_total', (select coalesce(sum(amount), 0) from pays),
    'pending', (select coalesce(sum(commission_amount - paid_amount), 0) from live where status = 'PENDING'),
    'approved', (select coalesce(sum(commission_amount - paid_amount), 0) from live where status = 'APPROVED'),
    'sales_count', (select count(*) from sold),
    'sales_value', (select coalesce(sum(net), 0) from sold),
    'customers_new', (select count(distinct customer_id) from sold where commission_type = 'FIRST_PURCHASE'),
    'customers_reactivated', (select count(distinct customer_id) from sold where commission_type = 'REACTIVATION'),
    'customers_recurring', (select count(distinct customer_id) from sold where commission_type = 'RECURRING'),
    -- últimos 12 meses, independente do filtro
    'monthly', (select jsonb_agg(jsonb_build_object('month', to_char(m, 'YYYY-MM'),
        'generated', coalesce((select sum(commission_amount) from live where date_trunc('month', day) = m), 0),
        'received', coalesce((select sum(amount) from pays where date_trunc('month', payment_date) = m), 0)) order by m)
      from generate_series(date_trunc('month', (now() at time zone v_tz)::date) - interval '11 months',
                           date_trunc('month', (now() at time zone v_tz)::date), interval '1 month') m)
  ) into v_res;
  return v_res;
end $$;

create or replace function public.rep_list_commissions(p_store uuid, p_from date default null, p_to date default null, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid; v_tz text;
begin
  v_rep := public._rep_id(p_store);
  select timezone into v_tz from public.stores where id = p_store;
  return coalesce((select jsonb_agg(x order by x->>'created_at' desc) from (
    select jsonb_build_object('id', c.id, 'created_at', c.created_at, 'customer_name', cu.name, 'sale_number', s.number,
             'type', c.commission_type, 'received_amount', c.received_amount, 'gross_profit_amount', c.gross_profit_amount,
             'rate', c.commission_rate, 'amount', c.commission_amount, 'status', c.status,
             'kind', case when c.reverses_commission_id is not null then 'reversal' when c.receipt_id is null then 'adjustment' else 'receipt' end) x
      from public.commissions c
      join public.customers cu on cu.id = c.customer_id
      join public.sales s on s.id = c.sale_id
     where c.store_id = p_store and c.representative_id = v_rep
       and (p_status is null or c.status = p_status)
       and (p_from is null or (c.created_at at time zone v_tz)::date >= p_from)
       and (p_to is null or (c.created_at at time zone v_tz)::date <= p_to)
     order by c.created_at desc limit 500) q), '[]'::jsonb);
end $$;

-- Sem as observações do pagamento, que são anotação interna.
create or replace function public.rep_list_commission_payments(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid;
begin
  v_rep := public._rep_id(p_store);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'amount', amount, 'payment_date', payment_date,
             'payment_method', payment_method, 'reference', reference) order by payment_date desc, created_at desc)
      from public.commission_payments where store_id = p_store and representative_id = v_rep and status = 'CONFIRMED'), '[]'::jsonb);
end $$;

revoke all on function public.rep_get_commission_summary(uuid, date, date), public.rep_list_commissions(uuid, date, date, text),
  public.rep_list_commission_payments(uuid) from public, anon;
grant execute on function public.rep_get_commission_summary(uuid, date, date), public.rep_list_commissions(uuid, date, date, text),
  public.rep_list_commission_payments(uuid) to authenticated;
