-- =====================================================================
-- Açaí Everest — Migration 046: resumo diário por WhatsApp para os administradores
-- Às 9h: vendas do dia anterior e repasses dos apps a receber. Desligado até o admin ligar.
-- O envio é da Edge Function daily-report; não passa pelas conversas do CRM.
-- =====================================================================
create table public.daily_report_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  enabled boolean not null default false,
  recipients jsonb not null default '[]'::jsonb check (jsonb_typeof(recipients) = 'array'),  -- [{name, phone}]
  updated_at timestamptz not null default now()
);

-- um envio por loja, dia e telefone: o agendador pode repetir sem duplicar
create table public.daily_report_log (
  store_id uuid not null references public.stores(id) on delete cascade,
  report_date date not null,
  phone text not null,
  status text not null check (status in ('sending', 'sent', 'failed', 'retry')),
  error text,
  updated_at timestamptz not null default now(),
  primary key (store_id, report_date, phone)
);

alter table public.daily_report_settings enable row level security;
alter table public.daily_report_log enable row level security;
revoke all on public.daily_report_settings, public.daily_report_log from anon, authenticated;

create or replace function public.admin_report_settings(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return jsonb_build_object(
    'enabled', coalesce((select enabled from public.daily_report_settings where store_id = p_store), false),
    'recipients', coalesce((select recipients from public.daily_report_settings where store_id = p_store), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('date', report_date, 'phone', phone, 'status', status, 'error', error) order by report_date desc, phone)
                       from (select * from public.daily_report_log where store_id = p_store order by report_date desc, phone limit 10) l), '[]'::jsonb));
end $$;

create or replace function public.admin_save_report_settings(p_store uuid, p_enabled boolean, p_recipients jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_item jsonb; v_phone text; v_name text; v_list jsonb := '[]'::jsonb;
begin
  perform public._require_role(p_store, true);
  if jsonb_typeof(p_recipients) is distinct from 'array' or jsonb_array_length(p_recipients) > 10 then
    raise exception 'Informe no máximo 10 destinatários.' using errcode = '22023';
  end if;
  for v_item in select * from jsonb_array_elements(p_recipients) loop
    v_name := left(trim(coalesce(v_item->>'name', '')), 80);
    v_phone := regexp_replace(coalesce(v_item->>'phone', ''), '\D', '', 'g');
    if length(v_phone) in (10, 11) then v_phone := '55' || v_phone; end if;
    if v_phone !~ '^55[1-9][0-9]{9,10}$' then
      raise exception 'Telefone inválido: informe DDD e número.' using errcode = '22023';
    end if;
    if not v_list @> jsonb_build_array(jsonb_build_object('phone', v_phone)) then
      v_list := v_list || jsonb_build_array(jsonb_build_object('name', v_name, 'phone', v_phone));
    end if;
  end loop;
  if p_enabled and v_list = '[]'::jsonb then
    raise exception 'Cadastre ao menos um destinatário para ligar o resumo.' using errcode = '22023';
  end if;
  insert into public.daily_report_settings(store_id, enabled, recipients) values (p_store, p_enabled, v_list)
  on conflict (store_id) do update set enabled = excluded.enabled, recipients = excluded.recipients, updated_at = now();
end $$;

-- ---------- usadas só pela Edge Function (service_role) ----------
create or replace function public.report_pending()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('store_id', store_id, 'recipients', recipients)), '[]'::jsonb)
    from public.daily_report_settings where enabled $$;

create or replace function public.report_data(p_store uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'today', (now() at time zone s.timezone)::date,
    'rules', s.payout_rules,
    'recipients', coalesce((select recipients from public.daily_report_settings where store_id = s.id), '[]'::jsonb),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('channel', v.channel, 'day', (v.sold_at at time zone s.timezone)::date,
                          'total', v.total, 'returned_amount', v.returned_amount, 'due_date', v.due_date))
                         from public.sales v
                        where v.store_id = s.id and v.status = 'confirmed'
                          and v.sold_at >= ((now() at time zone s.timezone)::date - 121)::timestamp at time zone s.timezone), '[]'::jsonb))
    from public.stores s where s.id = p_store $$;

/** true quando este envio é desta chamada. */
create or replace function public.report_claim(p_store uuid, p_date date, p_phone text)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  insert into public.daily_report_log as l (store_id, report_date, phone, status) values (p_store, p_date, p_phone, 'sending')
  on conflict (store_id, report_date, phone) do update set status = 'sending', error = null, updated_at = now() where l.status = 'retry';
  get diagnostics v_n = row_count;
  return v_n = 1;
end $$;

create or replace function public.report_mark(p_store uuid, p_date date, p_phone text, p_status text, p_error text)
returns void language sql security definer set search_path = public as $$
  update public.daily_report_log set status = p_status, error = left(p_error, 200), updated_at = now()
   where store_id = p_store and report_date = p_date and phone = p_phone $$;

revoke all on function public.admin_report_settings(uuid), public.admin_save_report_settings(uuid, boolean, jsonb) from public, anon;
grant execute on function public.admin_report_settings(uuid), public.admin_save_report_settings(uuid, boolean, jsonb) to authenticated;
revoke all on function public.report_pending(), public.report_data(uuid), public.report_claim(uuid, date, text),
  public.report_mark(uuid, date, text, text, text) from public, anon, authenticated;
grant execute on function public.report_pending(), public.report_data(uuid), public.report_claim(uuid, date, text),
  public.report_mark(uuid, date, text, text, text) to service_role;
