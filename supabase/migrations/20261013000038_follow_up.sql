-- =====================================================================
-- Açaí Everest — Migration 038: follow-up automático pelo WhatsApp
-- Reaproveita conversas, mensagens, modelos e envio da 036/037.
-- Nada é enviado enquanto follow_up_settings.sending_enabled estiver desligado.
-- =====================================================================
create table public.follow_up_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  sending_enabled boolean not null default false,
  send_days int[] not null default '{1,2,3,4,5}',        -- 1 = segunda … 7 = domingo
  start_time time not null default '09:00',
  end_time time not null default '18:00',
  min_hours_between int not null default 20 check (min_hours_between between 1 and 720),
  max_per_contact_30d int not null default 4 check (max_per_contact_30d between 1 and 30),
  attribution_days int not null default 7 check (attribution_days between 1 and 60),
  reps_can_manage boolean not null default true,
  updated_at timestamptz not null default now()
);

create table public.follow_up_automations (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 80),
  status text not null default 'draft' check (status in ('draft', 'active', 'paused', 'archived')),
  trigger_kind text not null check (trigger_kind in ('lead_no_reply', 'quote_sent', 'interest_no_purchase', 'repurchase')),
  filters jsonb not null default '{}'::jsonb,            -- segment, city, product, stage, representative_id
  fallbacks jsonb not null default '{}'::jsonb,          -- valor usado quando a variável está vazia
  require_approval boolean not null default true,
  pause_on_manual boolean not null default true,
  activated_at timestamptz,                              -- só entram eventos a partir daqui
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index follow_up_automations_store_idx on public.follow_up_automations(store_id, status);

create table public.follow_up_steps (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  automation_id uuid not null references public.follow_up_automations(id) on delete cascade,
  position int not null check (position between 1 and 10),
  delay_hours int not null check (delay_hours between 0 and 8760),  -- desde o gatilho ou a etapa anterior
  at_time time,
  message text check (message is null or length(message) <= 1000),  -- texto livre, só dentro da janela de 24h
  template_name text,
  template_language text,
  variables jsonb not null default '{}'::jsonb,          -- {"header": ["empresa"], "body": ["nome", "nome_vendedor"]}
  unique (automation_id, position)
);

create table public.follow_up_executions (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  automation_id uuid not null references public.follow_up_automations(id) on delete cascade,
  conversation_id uuid references public.whatsapp_conversations(id) on delete cascade,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  representative_id uuid references public.representatives(id) on delete set null,
  phone text,                                            -- dígitos com 55
  contact_label text not null,
  anchor_key text not null,                              -- o mesmo evento não entra duas vezes
  anchor_at timestamptz not null,
  status text not null default 'scheduled'
    check (status in ('scheduled', 'awaiting_approval', 'paused', 'completed', 'cancelled', 'blocked', 'error')),
  next_position int,
  next_run_at timestamptz,
  stop_reason text,
  result text check (result is null or length(result) <= 1000),
  is_test boolean not null default false,
  replied_at timestamptz,
  converted_at timestamptz,
  converted_value numeric(14,2),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (automation_id, anchor_key)
);
create index follow_up_executions_due_idx on public.follow_up_executions(store_id, next_run_at) where status = 'scheduled';
create index follow_up_executions_conv_idx on public.follow_up_executions(conversation_id);
create index follow_up_executions_customer_idx on public.follow_up_executions(customer_id) where customer_id is not null;
create index follow_up_executions_lead_idx on public.follow_up_executions(lead_id) where lead_id is not null;

create table public.follow_up_jobs (
  id uuid primary key default gen_random_uuid(),          -- também é o request_id da mensagem (nunca envia duas vezes)
  store_id uuid not null references public.stores(id) on delete cascade,
  execution_id uuid not null references public.follow_up_executions(id) on delete cascade,
  position int not null,
  scheduled_at timestamptz not null,
  status text not null default 'pending' check (status in ('pending', 'awaiting_approval', 'queued', 'cancelled')),
  approved_at timestamptz,
  approved_by uuid references public.profiles(id) on delete set null,
  message_id bigint references public.whatsapp_messages(id) on delete set null,
  error text,
  created_at timestamptz not null default now(),
  unique (execution_id, position)
);
create index follow_up_jobs_message_idx on public.follow_up_jobs(message_id) where message_id is not null;

create table public.follow_up_events (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  execution_id uuid not null references public.follow_up_executions(id) on delete cascade,
  kind text not null,
  user_id uuid references public.profiles(id) on delete set null,
  detail text,
  created_at timestamptz not null default now()
);
create index follow_up_events_exec_idx on public.follow_up_events(execution_id, id);

-- sem políticas de propósito: tudo passa pelas funções abaixo
do $$
declare t text;
begin
  foreach t in array array['follow_up_settings', 'follow_up_automations', 'follow_up_steps', 'follow_up_executions', 'follow_up_jobs', 'follow_up_events'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ---------- apoio ----------
create or replace function public._fu_settings(p_store uuid) returns public.follow_up_settings
language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings;
begin
  insert into public.follow_up_settings(store_id) values (p_store) on conflict do nothing;
  select * into s from public.follow_up_settings where store_id = p_store;
  return s;
end $$;

create or replace function public._fu_event(e public.follow_up_executions, p_kind text, p_detail text default null)
returns void language sql security definer set search_path = public as $$
  insert into public.follow_up_events(store_id, execution_id, kind, user_id, detail)
  values (e.store_id, e.id, p_kind, auth.uid(), left(p_detail, 300))
$$;

-- Próximo instante dentro dos dias e horários permitidos, no fuso da loja.
create or replace function public._fu_next_slot(p_store uuid, p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare s public.follow_up_settings; tz text; l timestamp; i int;
begin
  select * into s from public.follow_up_settings where store_id = p_store;
  select timezone into tz from public.stores where id = p_store;
  l := p_at at time zone coalesce(tz, 'America/Sao_Paulo');
  for i in 0..14 loop
    if extract(isodow from l)::int = any(s.send_days) then
      if l::time < s.start_time then return (l::date + s.start_time) at time zone coalesce(tz, 'America/Sao_Paulo'); end if;
      if l::time <= s.end_time then return l at time zone coalesce(tz, 'America/Sao_Paulo'); end if;
    end if;
    l := (l::date + 1) + s.start_time;
  end loop;
  return p_at;
end $$;

create or replace function public._fu_step_time(p_store uuid, p_from timestamptz, p_delay int, p_time time) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare v timestamptz := p_from + make_interval(hours => p_delay); tz text;
begin
  select coalesce(timezone, 'America/Sao_Paulo') into tz from public.stores where id = p_store;
  if p_time is not null then
    v := ((v at time zone tz)::date + p_time) at time zone tz;
    if v < p_from then v := v + interval '1 day'; end if;
  end if;
  return public._fu_next_slot(p_store, v);
end $$;

-- Cria a próxima etapa da execução; sem etapa, encerra.
create or replace function public._fu_schedule(p_exec uuid, p_position int, p_from timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions; s public.follow_up_steps; v_at timestamptz;
begin
  select * into e from public.follow_up_executions where id = p_exec;
  select * into s from public.follow_up_steps where automation_id = e.automation_id and position = p_position;
  if not found then
    update public.follow_up_executions set status = 'completed', next_position = null, next_run_at = null,
           stop_reason = coalesce(stop_reason, 'cadência concluída'), updated_at = now() where id = p_exec;
    perform public._fu_event(e, 'completed', 'Cadência concluída');
    return;
  end if;
  v_at := public._fu_step_time(e.store_id, p_from, s.delay_hours, s.at_time);
  insert into public.follow_up_jobs(store_id, execution_id, position, scheduled_at) values (e.store_id, p_exec, p_position, v_at)
  on conflict (execution_id, position) do update set status = 'pending', scheduled_at = excluded.scheduled_at, error = null
    where follow_up_jobs.message_id is null;
  update public.follow_up_executions set status = 'scheduled', next_position = p_position, next_run_at = v_at, stop_reason = null, updated_at = now()
   where id = p_exec;
end $$;

-- Interrompe (pausa, cancela, bloqueia ou conclui) e desarma o que ainda não saiu.
create or replace function public._fu_stop(p_exec uuid, p_status text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  update public.follow_up_executions set status = p_status, stop_reason = p_reason, next_run_at = null, updated_at = now()
   where id = p_exec returning * into e;
  update public.follow_up_jobs set status = 'cancelled' where execution_id = p_exec and status in ('pending', 'awaiting_approval');
  -- mensagem montada mas ainda não entregue ao envio também é desarmada
  update public.whatsapp_messages m set status = 'failed', error = 'Follow-up interrompido antes do envio.', updated_at = now()
    from public.follow_up_jobs j where j.execution_id = p_exec and j.message_id = m.id and m.status = 'queued';
  perform public._fu_event(e, p_status, p_reason);
end $$;

-- Avisa o responsável (representante) e os administradores.
create or replace function public._fu_notify(e public.follow_up_executions, p_title text, p_body text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if e.is_test then return; end if;
  perform public._notify(e.store_id, x.user_id, 'follow_up', p_title, p_body, x.link) from (
    select m.user_id, '/follow-up'::text as link from public.store_members m where m.store_id = e.store_id and m.active and m.role::text = 'admin'
    union select r.user_id, '/follow-up' from public.representatives r where r.id = e.representative_id and r.user_id is not null) x;
end $$;

-- ---------- quem entra ----------
create or replace function public._fu_matches(a public.follow_up_automations, p_lead uuid, p_customer uuid, p_rep uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare l public.b2b_leads; f jsonb := a.filters;
begin
  if nullif(f->>'representative_id', '') is not null and p_rep is distinct from (f->>'representative_id')::uuid then return false; end if;
  if coalesce(f->>'segment', '') = '' and coalesce(f->>'city', '') = '' and coalesce(f->>'product', '') = '' and coalesce(f->>'stage', '') = '' then return true; end if;
  select * into l from public.b2b_leads where id = p_lead
      or (p_lead is null and customer_id = p_customer) order by created_at desc limit 1;
  if not found then return false; end if;
  return (coalesce(f->>'segment', '') = '' or l.segment = f->>'segment')
     and (coalesce(f->>'city', '') = '' or lower(trim(l.city)) = lower(trim(f->>'city')))
     and (coalesce(f->>'product', '') = '' or coalesce(l.interested_products, '{}') @> array[f->>'product'])
     and (coalesce(f->>'stage', '') = '' or l.status = f->>'stage');
end $$;

-- Contatos que atendem ao gatilho, para eventos a partir de p_since. "Orçamento enviado" entra só por ação manual.
create or replace function public._fu_candidates(a public.follow_up_automations, p_since timestamptz)
returns table (anchor_key text, anchor_at timestamptz, conversation_id uuid, lead_id uuid, customer_id uuid, phone text, rep uuid, label text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if a.trigger_kind = 'lead_no_reply' then
    return query
      select 'noreply:' || c.id, x.first_at, c.id, c.lead_id, c.customer_id, c.phone, public._wa_rep(c.lead_id, c.customer_id),
             coalesce((select business_name from public.b2b_leads where id = c.lead_id), c.profile_name, c.phone)
        from public.whatsapp_conversations c
        cross join lateral (select min(m.created_at) as first_at from public.whatsapp_messages m
           where m.conversation_id = c.id and m.direction = 'out' and m.template is not null and m.author_id is not null and m.status <> 'failed'
             and m.created_at > coalesce(c.last_inbound_at, '-infinity')) x
       where c.store_id = a.store_id and not c.is_test and c.opted_out_at is null and x.first_at >= p_since;
  elsif a.trigger_kind = 'interest_no_purchase' then
    return query
      select 'interest:' || l.id, i.at, (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.lead_id = l.id limit 1),
             l.id, l.customer_id, '55' || public._wa_national(l.whatsapp), l.representative_id, l.business_name
        from public.b2b_leads l
        cross join lateral (select coalesce(
           (select max(h.created_at) from public.commercial_activities h where h.lead_id = l.id and h.kind = 'status' and h.details->>'to' = 'qualified'),
           case when l.qualification_status = 'qualified' or l.status = 'qualified' then l.created_at end) as at) i
       where l.store_id = a.store_id and not l.is_test and l.status not in ('won', 'lost') and i.at >= p_since
         and not exists (select 1 from public.sales s where s.customer_id = l.customer_id and s.status = 'confirmed');
  elsif a.trigger_kind = 'repurchase' then
    return query
      with days as (
        select s.customer_id as cid, s.sold_at::date as d from public.sales s
         where s.store_id = a.store_id and s.status = 'confirmed' and s.customer_id is not null group by 1, 2),
      gaps as (select cid, d, d - lag(d) over (partition by cid order by d) as gap from days),
      cycle as (
        select cid, max(d) as last_day, percentile_cont(0.5) within group (order by gap)::int as every
          from gaps group by cid having count(*) >= 3)          -- sem histórico suficiente não se presume ciclo
      select 'repurchase:' || cu.id || ':' || k.last_day, (k.last_day + k.every)::timestamptz,
             (select c.id from public.whatsapp_conversations c where c.store_id = a.store_id and not c.is_test and c.customer_id = cu.id limit 1),
             null::uuid, cu.id, '55' || public._wa_national(coalesce(cu.phone_mobile, cu.phone_landline)), cu.representative_id, coalesce(cu.trade_name, cu.name)
        from cycle k join public.customers cu on cu.id = k.cid
       where cu.active and (k.last_day + k.every)::timestamptz <= now() and (k.last_day + k.every) >= p_since::date;
  end if;
end $$;

create or replace function public._fu_enroll(a public.follow_up_automations, p_key text, p_anchor timestamptz, p_conv uuid, p_lead uuid,
  p_customer uuid, p_phone text, p_rep uuid, p_label text, p_test boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  insert into public.follow_up_executions(store_id, automation_id, conversation_id, lead_id, customer_id, representative_id, phone, contact_label, anchor_key, anchor_at, is_test)
  values (a.store_id, a.id, p_conv, p_lead, p_customer, p_rep, p_phone, left(coalesce(nullif(trim(p_label), ''), 'Contato'), 160), p_key, p_anchor, p_test)
  on conflict (automation_id, anchor_key) do nothing returning * into e;
  if e.id is null then return null; end if;
  perform public._fu_event(e, 'enrolled', a.name);
  perform public._fu_schedule(e.id, 1, p_anchor);
  return e.id;
end $$;

-- ---------- variáveis ----------
create or replace function public._fu_values(e public.follow_up_executions) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare l public.b2b_leads; cu public.customers; c public.whatsapp_conversations; v_name text; v_products text;
begin
  select * into l from public.b2b_leads where id = e.lead_id;
  select * into cu from public.customers where id = e.customer_id;
  select * into c from public.whatsapp_conversations where id = e.conversation_id;
  v_name := coalesce(nullif(trim(l.contact_name), ''), nullif(trim(cu.contact_name), ''), nullif(trim(c.profile_name), ''));
  select string_agg(case x when 'acai_sorvetes' then 'açaí e sorvetes' when 'batatas' then 'batatas congeladas' when 'salgados' then 'coxinhas e salgados'
           when 'polpas' then 'polpas de frutas' when 'outros' then 'outros congelados' end, ', ')
    into v_products from unnest(coalesce(l.interested_products, '{}')) x;
  return jsonb_strip_nulls(jsonb_build_object(
    'nome', split_part(v_name, ' ', 1),
    'empresa', nullif(coalesce(nullif(l.business_name, 'Não informado'), cu.trade_name, cu.name), ''),
    'nome_vendedor', (select name from public.representatives where id = e.representative_id),
    'produto_interesse', v_products));
end $$;

-- Troca {{variável}}; devolve null se alguma ficar vazia e sem substituto.
create or replace function public._fu_fill(p_text text, p_values jsonb, p_fallbacks jsonb) returns text
language plpgsql immutable as $$
declare v_out text := p_text; k text; v text;
begin
  for k in select distinct m[1] from regexp_matches(p_text, '\{\{\s*([a-z_]+)\s*\}\}', 'g') m loop
    v := coalesce(nullif(p_values->>k, ''), nullif(p_fallbacks->>k, ''));
    if v is null then return null; end if;
    v_out := regexp_replace(v_out, '\{\{\s*' || k || '\s*\}\}', replace(v, '\', '\\'), 'g');
  end loop;
  return v_out;
end $$;

-- Monta a mensagem de uma etapa: texto livre dentro da janela de 24h, modelo aprovado fora dela.
-- Usada no envio e na prévia, para quem aprova ver exatamente o que vai sair.
create or replace function public._fu_render(e public.follow_up_executions, st public.follow_up_steps, p_fallbacks jsonb, p_last_inbound timestamptz)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  t public.whatsapp_templates; v_values jsonb := public._fu_values(e); v_window boolean := coalesce(p_last_inbound > now() - interval '24 hours', false);
  v_text text; v_components jsonb := '[]'; v_params jsonb; v_comp text; v_var jsonb; v_i int; v_value text; v_body text; v_header text;
begin
  if v_window and nullif(trim(st.message), '') is not null then
    v_text := public._fu_fill(st.message, v_values, p_fallbacks);
    if v_text is null then return jsonb_build_object('blocked', 'variável obrigatória vazia'); end if;
    return jsonb_build_object('text', v_text);
  end if;
  select * into t from public.whatsapp_templates where store_id = e.store_id and name = st.template_name and language = st.template_language and supported;
  if not found then
    return jsonb_build_object('blocked', case when v_window then 'etapa sem texto nem modelo aprovado' else 'janela de 24h fechada e sem modelo aprovado' end);
  end if;
  v_body := t.body; v_header := t.header;
  foreach v_comp in array array['header', 'body'] loop
    v_params := '[]'; v_i := 0;
    for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = v_comp loop
      v_value := public._fu_fill('{{' || coalesce(st.variables->v_comp->>v_i, 'indefinida') || '}}', v_values, p_fallbacks);
      if v_value is null then return jsonb_build_object('blocked', 'variável obrigatória vazia'); end if;
      v_value := regexp_replace(v_value, '[\n\r\t]+', ' ', 'g');
      v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
        || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
      if v_comp = 'body' then v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
      else v_header := replace(v_header, '{{' || (v_var->>'key') || '}}', v_value); end if;
      v_i := v_i + 1;
    end loop;
    if v_i > 0 then v_components := v_components || jsonb_build_array(jsonb_build_object('type', v_comp, 'parameters', v_params)); end if;
  end loop;
  return jsonb_build_object('text', concat_ws(E'\n\n', v_header, v_body, t.footer),
    'template', jsonb_build_object('name', t.name, 'language', t.language, 'components', v_components));
end $$;

-- ---------- envio de uma etapa (revalida tudo antes) ----------
create or replace function public._fu_process(p_job uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  j public.follow_up_jobs; e public.follow_up_executions; a public.follow_up_automations; s public.follow_up_settings;
  st public.follow_up_steps; c public.whatsapp_conversations; l public.b2b_leads;
  v_msg_data jsonb; v_msg bigint; v_last timestamptz; v_count int; v_consent boolean;
begin
  select * into j from public.follow_up_jobs where id = p_job and status = 'pending' for update skip locked;
  if not found then return null; end if;
  select * into e from public.follow_up_executions where id = j.execution_id for update;
  if e.status <> 'scheduled' then return null; end if;
  select * into a from public.follow_up_automations where id = e.automation_id;
  if a.status <> 'active' and not e.is_test then return null; end if;
  s := public._fu_settings(e.store_id);
  if not e.is_test and not s.sending_enabled then return null; end if;

  if e.conversation_id is null and e.phone is not null then
    select * into c from public.whatsapp_conversations where store_id = e.store_id and is_test = e.is_test and public._wa_same_phone(phone, e.phone)
     order by updated_at desc limit 1;
  else
    select * into c from public.whatsapp_conversations where id = e.conversation_id;
  end if;
  select * into l from public.b2b_leads where id = e.lead_id;

  if c.opted_out_at is not null then perform public._fu_stop(e.id, 'cancelled', 'pediu para parar'); return null; end if;
  if l.status in ('won', 'lost') and a.trigger_kind <> 'repurchase' then perform public._fu_stop(e.id, 'cancelled', 'lead encerrado'); return null; end if;
  if exists (select 1 from public.sales x where x.status = 'confirmed' and x.customer_id = coalesce(e.customer_id, l.customer_id) and x.created_at > e.created_at)
     or exists (select 1 from public.orders o where o.customer_id = coalesce(e.customer_id, l.customer_id)
                 and o.status in ('APPROVED', 'PROCESSING', 'SHIPPED', 'DELIVERED') and o.approved_at > e.created_at) then
    perform public._fu_stop(e.id, 'completed', 'compra registrada'); return null;
  end if;
  if c.last_inbound_at > e.created_at then perform public._fu_stop(e.id, 'paused', 'contato respondeu'); return null; end if;

  select * into st from public.follow_up_steps where automation_id = e.automation_id and position = j.position;
  if not found then perform public._fu_schedule(e.id, j.position + 1000, now()); return null; end if;

  if e.phone is null or public._wa_national(e.phone) is null then perform public._fu_stop(e.id, 'blocked', 'sem telefone válido'); return null; end if;

  if not e.is_test then
    -- fora da faixa permitida: só reagenda
    if public._fu_next_slot(e.store_id, now()) > now() + interval '1 minute' then
      update public.follow_up_jobs set scheduled_at = public._fu_next_slot(e.store_id, now()) where id = j.id;
      update public.follow_up_executions set next_run_at = public._fu_next_slot(e.store_id, now()) where id = e.id;
      return null;
    end if;
    select max(m.created_at), count(*) filter (where m.created_at > now() - interval '30 days') into v_last, v_count
      from public.follow_up_jobs x join public.follow_up_executions xe on xe.id = x.execution_id
      join public.whatsapp_messages m on m.id = x.message_id
     where xe.store_id = e.store_id and not xe.is_test and public._wa_same_phone(xe.phone, e.phone) and m.status <> 'failed';
    if v_count >= s.max_per_contact_30d then perform public._fu_stop(e.id, 'blocked', 'limite de mensagens por contato'); return null; end if;
    if v_last > now() - make_interval(hours => s.min_hours_between) then
      update public.follow_up_jobs set scheduled_at = public._fu_next_slot(e.store_id, v_last + make_interval(hours => s.min_hours_between)) where id = j.id;
      update public.follow_up_executions set next_run_at = public._fu_next_slot(e.store_id, v_last + make_interval(hours => s.min_hours_between)) where id = e.id;
      return null;
    end if;
    -- autorização: conversou antes, autorizou um envio da equipe ou preencheu o formulário
    v_consent := c.consent_at is not null or c.opt_in_at is not null or c.last_inbound_at is not null
      or (l.id is not null and l.origin in ('landing', 'whatsapp'));
    if not coalesce(v_consent, false) then perform public._fu_stop(e.id, 'blocked', 'sem autorização de contato registrada'); return null; end if;
  end if;

  if a.require_approval and j.approved_at is null then
    update public.follow_up_jobs set status = 'awaiting_approval' where id = j.id;
    update public.follow_up_executions set status = 'awaiting_approval', next_run_at = null, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'awaiting_approval', 'Etapa ' || j.position);
    perform public._fu_notify(e, 'Follow-up aguardando aprovação', e.contact_label);
    return null;
  end if;

  v_msg_data := public._fu_render(e, st, a.fallbacks, c.last_inbound_at);
  if v_msg_data ? 'blocked' then perform public._fu_stop(e.id, 'blocked', v_msg_data->>'blocked'); return null; end if;

  if c.id is null then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, is_test, lead_id, customer_id, source, mode, qualification_status)
    values (e.store_id, e.phone, e.phone, e.is_test, e.lead_id, e.customer_id, 'manual', 'human', 'needs_human')
    on conflict (store_id, wa_id, is_test) do update set updated_at = now()
    returning * into c;
  end if;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, template, request_id, status)
  values (e.store_id, c.id, 'out', v_msg_data->>'text', v_msg_data->'template', j.id, case when e.is_test then 'test' else 'queued' end)
  returning id into v_msg;
  update public.follow_up_jobs set status = 'queued', message_id = v_msg where id = j.id;
  -- a resposta vem para a equipe: o bot não responde no lugar
  update public.whatsapp_conversations set mode = 'human', handoff_reason = coalesce(handoff_reason, 'follow-up automático'), updated_at = now() where id = c.id;
  update public.follow_up_executions set conversation_id = c.id where id = e.id;
  perform public._fu_event(e, 'message', 'Etapa ' || j.position);
  perform public._fu_schedule(e.id, j.position + 1, now());
  return c.id;
end $$;

-- ---------- agendador ----------
-- Chamado a cada minuto pela função followup-worker. Devolve as conversas com mensagem a enviar.
create or replace function public.fu_tick()
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; x record; j record;
begin
  if not pg_try_advisory_xact_lock(hashtext('fu_tick')) then return '[]'::jsonb; end if;
  for a in select au.* from public.follow_up_automations au join public.follow_up_settings s on s.store_id = au.store_id
            where au.status = 'active' and s.sending_enabled loop
    for x in select * from public._fu_candidates(a, a.activated_at) k loop
      if public._fu_matches(a, x.lead_id, x.customer_id, x.rep) then
        perform public._fu_enroll(a, x.anchor_key, x.anchor_at, x.conversation_id, x.lead_id, x.customer_id, x.phone, x.rep, x.label);
      end if;
    end loop;
  end loop;
  for j in select jj.id from public.follow_up_jobs jj join public.follow_up_executions e on e.id = jj.execution_id
            where jj.status = 'pending' and e.status = 'scheduled' and not e.is_test and jj.scheduled_at <= now()
            order by jj.scheduled_at limit 100 loop
    perform public._fu_process(j.id);
  end loop;
  return (select coalesce(jsonb_agg(distinct m.conversation_id), '[]'::jsonb)
            from public.follow_up_jobs jj join public.whatsapp_messages m on m.id = jj.message_id where m.status = 'queued');
end $$;

-- ---------- eventos ----------
create or replace function public.tg_fu_message() returns trigger
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  if tg_op = 'UPDATE' then
    -- recusa definitiva: a cadência para (falha passageira volta para a fila e não passa por aqui)
    if new.status = 'failed' and old.status <> 'failed' then
      for e in select x.* from public.follow_up_executions x join public.follow_up_jobs j on j.execution_id = x.id
                where j.message_id = new.id and x.status in ('scheduled', 'awaiting_approval', 'completed') loop
        perform public._fu_stop(e.id, 'error', coalesce(new.error, 'falha no envio'));
        perform public._fu_notify(e, 'Follow-up com falha', e.contact_label);
      end loop;
    end if;
  elsif new.direction = 'in' then
    for e in select * from public.follow_up_executions where conversation_id = new.conversation_id loop
      if e.replied_at is null and exists (select 1 from public.follow_up_jobs j join public.whatsapp_messages m on m.id = j.message_id
           where j.execution_id = e.id and m.created_at > now() - make_interval(days => (public._fu_settings(e.store_id)).attribution_days)) then
        update public.follow_up_executions set replied_at = now() where id = e.id;
        perform public._fu_event(e, 'replied');
      end if;
      if e.status in ('scheduled', 'awaiting_approval') then
        perform public._fu_stop(e.id, 'paused', 'contato respondeu');
        perform public._fu_notify(e, 'Contato respondeu ao follow-up', e.contact_label);
      end if;
    end loop;
  elsif new.author_id is not null then
    for e in select x.* from public.follow_up_executions x join public.follow_up_automations a on a.id = x.automation_id
              where x.conversation_id = new.conversation_id and x.status in ('scheduled', 'awaiting_approval') and a.pause_on_manual loop
      perform public._fu_stop(e.id, 'paused', 'mensagem manual da equipe');
    end loop;
  end if;
  return new;
end $$;
create trigger whatsapp_messages_follow_up after insert or update of status on public.whatsapp_messages
  for each row execute function public.tg_fu_message();

create or replace function public.tg_fu_optout() returns trigger
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if new.opted_out_at is not null and old.opted_out_at is null then
    for e in select id from public.follow_up_executions
              where store_id = new.store_id and status <> 'completed' and status <> 'cancelled'
                and (conversation_id = new.id or (is_test = new.is_test and public._wa_same_phone(phone, new.phone))) loop
      perform public._fu_stop(e.id, 'cancelled', 'pediu para parar');
    end loop;
  end if;
  return new;
end $$;
create trigger whatsapp_conversations_follow_up after update of opted_out_at on public.whatsapp_conversations
  for each row execute function public.tg_fu_optout();

-- Compra: encerra a cadência e, se houve mensagem recente, conta como conversão.
create or replace function public._fu_purchase(p_store uuid, p_customer uuid, p_value numeric) returns void
language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions; s public.follow_up_settings;
begin
  if p_customer is null then return; end if;
  for e in select * from public.follow_up_executions
            where store_id = p_store and not is_test
              and (customer_id = p_customer or lead_id in (select id from public.b2b_leads where customer_id = p_customer)) loop
    s := public._fu_settings(p_store);
    if e.converted_at is null and exists (select 1 from public.follow_up_jobs j join public.whatsapp_messages m on m.id = j.message_id
         where j.execution_id = e.id and m.status in ('sent', 'delivered', 'read') and m.created_at > now() - make_interval(days => s.attribution_days))
       -- um pedido conta uma vez só: vai para a cadência mais recente
       and not exists (select 1 from public.follow_up_executions o where o.store_id = p_store and o.converted_at = now()
                        and public._wa_same_phone(o.phone, e.phone)) then
      update public.follow_up_executions set converted_at = now(), converted_value = p_value where id = e.id;
      perform public._fu_event(e, 'converted');
    end if;
    if e.status in ('scheduled', 'awaiting_approval', 'paused', 'blocked', 'error') then perform public._fu_stop(e.id, 'completed', 'compra registrada'); end if;
  end loop;
end $$;

create or replace function public.tg_fu_order() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'APPROVED' and old.status is distinct from 'APPROVED' then perform public._fu_purchase(new.store_id, new.customer_id, new.total); end if;
  return new;
end $$;
create trigger orders_follow_up after update of status on public.orders for each row execute function public.tg_fu_order();

create or replace function public.tg_fu_sale() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- venda que veio de um pedido aprovado já foi contada no pedido
  if new.status = 'confirmed' then perform public._fu_purchase(new.store_id, new.customer_id, new.total); end if;
  return new;
end $$;
create trigger sales_follow_up after insert on public.sales for each row execute function public.tg_fu_sale();

create or replace function public.tg_fu_lead() returns trigger
language plpgsql security definer set search_path = public as $$
declare e record;
begin
  if new.status in ('won', 'lost') and old.status is distinct from new.status then
    for e in select x.id from public.follow_up_executions x join public.follow_up_automations a on a.id = x.automation_id
              where x.lead_id = new.id and a.trigger_kind <> 'repurchase' and x.status in ('scheduled', 'awaiting_approval', 'paused') loop
      perform public._fu_stop(e.id, 'cancelled', 'lead encerrado');
    end loop;
  end if;
  return new;
end $$;
create trigger b2b_leads_follow_up after update of status on public.b2b_leads for each row execute function public.tg_fu_lead();

-- ---------- telas do administrador ----------
create or replace function public._fu_exec_json(p_store uuid, p_rep uuid, p_lead uuid, p_customer uuid, p_tests boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j order by x.updated_at desc), '[]'::jsonb) from (
    select e.updated_at, to_jsonb(e) - 'store_id' - 'anchor_key' || jsonb_build_object(
      'automation_name', a.name, 'trigger_kind', a.trigger_kind,
      'representative_name', (select name from public.representatives where id = e.representative_id),
      -- prévia da próxima mensagem, para aprovar sabendo o que vai sair
      'preview', (select coalesce(r.v->>'text', 'Não será enviada: ' || (r.v->>'blocked'))
                    from public.follow_up_steps st cross join lateral (select public._fu_render(e, st, a.fallbacks,
                      (select last_inbound_at from public.whatsapp_conversations where id = e.conversation_id)) as v) r
                   where st.automation_id = a.id and st.position = e.next_position),
      'history', (select coalesce(jsonb_agg(jsonb_build_object('position', j.position, 'scheduled_at', j.scheduled_at, 'job', j.status,
                     'status', m.status, 'body', m.body, 'error', m.error, 'sent_at', m.created_at) order by j.position), '[]'::jsonb)
                    from public.follow_up_jobs j left join public.whatsapp_messages m on m.id = j.message_id where j.execution_id = e.id)) as j
      from public.follow_up_executions e join public.follow_up_automations a on a.id = e.automation_id
     where e.store_id = p_store and (p_rep is null or (e.representative_id = p_rep and not e.is_test))
       and (p_lead is null or e.lead_id = p_lead) and (p_customer is null or e.customer_id = p_customer)
       and (p_tests or not e.is_test)
     order by e.updated_at desc limit 300) x
$$;

create or replace function public.admin_fu_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings;
begin
  perform public._require_role(p_store, true);
  s := public._fu_settings(p_store);
  return jsonb_build_object('settings', to_jsonb(s) - 'store_id',
    'automations', (select coalesce(jsonb_agg(to_jsonb(a) - 'store_id' || jsonb_build_object(
        'steps', (select coalesce(jsonb_agg(to_jsonb(st) - 'store_id' - 'automation_id' - 'id' order by st.position), '[]'::jsonb)
                    from public.follow_up_steps st where st.automation_id = a.id)) order by a.status = 'archived', a.created_at), '[]'::jsonb)
      from public.follow_up_automations a where a.store_id = p_store),
    'executions', public._fu_exec_json(p_store, null, null, null, true));
end $$;

create or replace function public.admin_fu_contact(p_store uuid, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if p_lead is null and p_customer is null then return '[]'::jsonb; end if;
  return public._fu_exec_json(p_store, null, p_lead, p_customer, false);
end $$;

create or replace function public.admin_fu_save_settings(p_store uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare s public.follow_up_settings; v_days int[];
begin
  perform public._require_role(p_store, true);
  s := public._fu_settings(p_store);
  select array_agg(distinct x::int order by x::int) into v_days from jsonb_array_elements_text(coalesce(p_data->'send_days', to_jsonb(s.send_days))) x;
  if v_days is null or not v_days <@ array[1,2,3,4,5,6,7] then raise exception 'Escolha ao menos um dia de envio.' using errcode = '22023'; end if;
  if coalesce((p_data->>'start_time')::time, s.start_time) >= coalesce((p_data->>'end_time')::time, s.end_time) then
    raise exception 'O horário final precisa ser depois do inicial.' using errcode = '22023';
  end if;
  -- ao ligar os envios, o que aconteceu com eles desligados não é disparado de uma vez
  if not s.sending_enabled and (p_data->>'sending_enabled')::boolean then
    update public.follow_up_automations set activated_at = now() where store_id = p_store and status = 'active';
  end if;
  update public.follow_up_settings set
    sending_enabled = coalesce((p_data->>'sending_enabled')::boolean, sending_enabled), send_days = v_days,
    start_time = coalesce((p_data->>'start_time')::time, start_time), end_time = coalesce((p_data->>'end_time')::time, end_time),
    min_hours_between = coalesce((p_data->>'min_hours_between')::int, min_hours_between),
    max_per_contact_30d = coalesce((p_data->>'max_per_contact_30d')::int, max_per_contact_30d),
    attribution_days = coalesce((p_data->>'attribution_days')::int, attribution_days),
    reps_can_manage = coalesce((p_data->>'reps_can_manage')::boolean, reps_can_manage), updated_at = now()
   where store_id = p_store returning * into s;
  perform public._audit(p_store, 'follow_up_settings', 'follow_up_settings', p_store, to_jsonb(s) - 'store_id');
end $$;

create or replace function public._fu_validate(a public.follow_up_automations) returns void
language plpgsql stable security definer set search_path = public as $$
declare st public.follow_up_steps; t public.whatsapp_templates; v_comp text; v_need int; v_have int;
begin
  if not exists (select 1 from public.follow_up_steps where automation_id = a.id) then
    raise exception 'Adicione ao menos uma etapa.' using errcode = '22023';
  end if;
  for st in select * from public.follow_up_steps where automation_id = a.id order by position loop
    if nullif(trim(st.message), '') is null and st.template_name is null then
      raise exception 'A etapa % precisa de um modelo aprovado ou de um texto.', st.position using errcode = '22023';
    end if;
    if st.template_name is null then continue; end if;
    select * into t from public.whatsapp_templates where store_id = a.store_id and name = st.template_name and language = st.template_language and supported;
    if not found then raise exception 'O modelo da etapa % não está aprovado.', st.position using errcode = '22023'; end if;
    foreach v_comp in array array['header', 'body'] loop
      select count(*) into v_need from jsonb_array_elements(t.variables) x where x->>'component' = v_comp;
      select count(*) into v_have from jsonb_array_elements_text(coalesce(st.variables->v_comp, '[]')) x
       where x in ('nome', 'empresa', 'nome_vendedor', 'produto_interesse');
      if v_have < v_need then raise exception 'Preencha as variáveis do modelo da etapa %.', st.position using errcode = '22023'; end if;
    end loop;
  end loop;
end $$;

create or replace function public.admin_fu_save(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; v_id uuid := nullif(p_data->>'id', '')::uuid; st jsonb; i int := 0;
begin
  perform public._require_role(p_store, true);
  if length(trim(coalesce(p_data->>'name', ''))) < 2 then raise exception 'Dê um nome à automação.' using errcode = '22023'; end if;
  if jsonb_array_length(coalesce(p_data->'steps', '[]')) > 10 then raise exception 'Use no máximo 10 etapas.' using errcode = '22023'; end if;
  if v_id is null then
    insert into public.follow_up_automations(store_id, name, trigger_kind, created_by)
    values (p_store, trim(p_data->>'name'), p_data->>'trigger_kind', auth.uid()) returning * into a;
  else
    select * into a from public.follow_up_automations where id = v_id and store_id = p_store and status <> 'archived' for update;
    if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
    if a.trigger_kind <> p_data->>'trigger_kind' and exists (select 1 from public.follow_up_executions where automation_id = a.id) then
      raise exception 'O gatilho não muda depois da primeira execução. Duplique a automação.' using errcode = 'P0001';
    end if;
  end if;
  update public.follow_up_automations set name = trim(p_data->>'name'), trigger_kind = p_data->>'trigger_kind',
    filters = jsonb_strip_nulls(coalesce(p_data->'filters', '{}')), fallbacks = jsonb_strip_nulls(coalesce(p_data->'fallbacks', '{}')),
    require_approval = coalesce((p_data->>'require_approval')::boolean, true),
    pause_on_manual = coalesce((p_data->>'pause_on_manual')::boolean, true), updated_at = now()
   where id = a.id returning * into a;
  delete from public.follow_up_steps where automation_id = a.id;
  for st in select x from jsonb_array_elements(coalesce(p_data->'steps', '[]')) x loop
    i := i + 1;
    insert into public.follow_up_steps(store_id, automation_id, position, delay_hours, at_time, message, template_name, template_language, variables)
    values (p_store, a.id, i, coalesce((st->>'delay_hours')::int, 24), nullif(st->>'at_time', '')::time, nullif(trim(st->>'message'), ''),
            nullif(st->>'template_name', ''), nullif(st->>'template_language', ''), coalesce(st->'variables', '{}'));
  end loop;
  if a.status = 'active' then perform public._fu_validate(a); end if;
  perform public._audit(p_store, 'follow_up_saved', 'follow_up_automation', a.id, jsonb_build_object('name', a.name, 'steps', i));
  return a.id;
end $$;

create or replace function public.admin_fu_set_status(p_store uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; e record;
begin
  perform public._require_role(p_store, true);
  select * into a from public.follow_up_automations where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  if p_status not in ('active', 'paused', 'archived') then raise exception 'Situação inválida.' using errcode = '22023'; end if;
  if a.status = 'archived' then raise exception 'Automação arquivada não volta. Duplique-a.' using errcode = 'P0001'; end if;
  if p_status = 'active' then perform public._fu_validate(a); end if;
  update public.follow_up_automations set status = p_status, updated_at = now(),
         activated_at = case when p_status = 'active' and a.status <> 'active' then now() else activated_at end where id = a.id;
  if p_status = 'archived' then
    for e in select id from public.follow_up_executions where automation_id = a.id and status in ('scheduled', 'awaiting_approval', 'paused', 'blocked', 'error') loop
      perform public._fu_stop(e.id, 'cancelled', 'automação arquivada');
    end loop;
  end if;
  perform public._audit(p_store, 'follow_up_' || p_status, 'follow_up_automation', a.id, jsonb_build_object('name', a.name));
end $$;

-- Cadências sugeridas, como rascunho (nada dispara até ativar).
create or replace function public.admin_fu_seed(p_store uuid)
returns int language plpgsql security definer set search_path = public as $$
declare d record; v_id uuid; h int; i int; n int := 0;
begin
  perform public._require_role(p_store, true);
  for d in select * from (values
    ('Lead sem resposta', 'lead_no_reply', array[24, 72],
     'Olá, {{nome}}! Tudo bem? Conseguiu ver a minha mensagem? Fico à disposição para apresentar o nosso catálogo.'),
    ('Orçamento sem retorno', 'quote_sent', array[24, 48, 48],
     'Olá, {{nome}}! Tudo bem? Conseguiu analisar o orçamento que enviamos? Se tiver dúvidas sobre produtos, quantidades ou entrega, estou à disposição.'),
    ('Interessado sem compra', 'interest_no_purchase', array[48, 72],
     'Oi, {{nome}}! Passando para saber se ainda tem interesse em abastecer seu estabelecimento. Podemos conversar sobre as quantidades e condições mais adequadas para seu negócio.'),
    ('Recompra', 'repurchase', array[0],
     'Olá, {{nome}}! Tudo bem? Está precisando repor seu estoque? Se quiser, podemos organizar seu próximo pedido.')
  ) as x(name, kind, delays, message) loop
    if exists (select 1 from public.follow_up_automations where store_id = p_store and trigger_kind = d.kind and status <> 'archived') then continue; end if;
    insert into public.follow_up_automations(store_id, name, trigger_kind, fallbacks, created_by)
    values (p_store, d.name, d.kind, '{"nome":"tudo bem","nome_vendedor":"a equipe SAVIA"}', auth.uid()) returning id into v_id;
    i := 0;
    foreach h in array d.delays loop
      i := i + 1;
      insert into public.follow_up_steps(store_id, automation_id, position, delay_hours, message) values (p_store, v_id, i, h, d.message);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Quem atenderia ao gatilho agora (últimos 30 dias). Não grava nem envia nada.
create or replace function public.admin_fu_simulate(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations;
begin
  perform public._require_role(p_store, true);
  select * into a from public.follow_up_automations where id = p_id and store_id = p_store;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('label', k.label, 'phone', k.phone, 'anchor_at', k.anchor_at,
            'first_send', public._fu_step_time(p_store, k.anchor_at, s.delay_hours, s.at_time))), '[]'::jsonb)
            from (select * from public._fu_candidates(a, now() - interval '30 days') c where public._fu_matches(a, c.lead_id, c.customer_id, c.rep) limit 100) k
            left join public.follow_up_steps s on s.automation_id = a.id and s.position = 1);
end $$;

-- Entrada manual (orçamento enviado, interesse…) ou conversa de teste do simulador.
create or replace function public.admin_fu_enroll(p_store uuid, p_automation uuid, p_lead uuid default null, p_customer uuid default null,
  p_conversation uuid default null, p_opt_in boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
declare a public.follow_up_automations; l public.b2b_leads; cu public.customers; c public.whatsapp_conversations;
  v_phone text; v_label text; v_id uuid; v_test boolean := false;
begin
  perform public._require_role(p_store, true);
  perform public._fu_settings(p_store);
  select * into a from public.follow_up_automations where id = p_automation and store_id = p_store;
  if not found then raise exception 'Automação não encontrada.' using errcode = 'P0002'; end if;
  if p_conversation is not null then
    select * into c from public.whatsapp_conversations where id = p_conversation and store_id = p_store;
    if not found then raise exception 'Conversa não encontrada.' using errcode = 'P0002'; end if;
    v_test := c.is_test; p_lead := c.lead_id; p_customer := c.customer_id;
  end if;
  if p_lead is not null then
    select * into l from public.b2b_leads where id = p_lead and store_id = p_store;
    if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  end if;
  if p_customer is not null then
    select * into cu from public.customers where id = p_customer and store_id = p_store;
    if not found then raise exception 'Cliente não encontrado.' using errcode = 'P0002'; end if;
  end if;
  if a.status <> 'active' and not v_test then raise exception 'Ative a automação antes de incluir contatos.' using errcode = 'P0001'; end if;
  perform public._fu_validate(a);
  v_phone := coalesce(c.phone, '55' || public._wa_national(coalesce(l.whatsapp, cu.phone_mobile, cu.phone_landline)));
  if v_phone is null then raise exception 'Contato sem telefone válido.' using errcode = '22023'; end if;
  if c.id is null then
    select * into c from public.whatsapp_conversations where store_id = p_store and not is_test and public._wa_same_phone(phone, v_phone) order by updated_at desc limit 1;
  end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.follow_up_executions where automation_id = a.id and public._wa_same_phone(phone, v_phone)
              and is_test = v_test and status in ('scheduled', 'awaiting_approval', 'paused')) then
    raise exception 'Este contato já está nesta automação.' using errcode = 'P0001';
  end if;
  v_label := coalesce(l.business_name, cu.trade_name, cu.name, c.profile_name, v_phone);
  if p_opt_in and not v_test then
    if c.id is null then
      insert into public.whatsapp_conversations(store_id, wa_id, phone, lead_id, customer_id, source, mode, qualification_status)
      values (p_store, v_phone, v_phone, p_lead, p_customer, 'manual', 'human', 'needs_human') returning * into c;
    end if;
    update public.whatsapp_conversations set opt_in_at = now(), opt_in_by = auth.uid() where id = c.id;
  end if;
  v_id := public._fu_enroll(a, 'manual:' || gen_random_uuid(), now(), c.id, p_lead, p_customer, v_phone,
            public._wa_rep(p_lead, p_customer), v_label, v_test);
  perform public._audit(p_store, 'follow_up_enroll', 'follow_up_execution', v_id, jsonb_build_object('automation', a.name));
  return v_id;
end $$;

-- Ações sobre uma execução; usada por administrador e representante.
create or replace function public._fu_action(e public.follow_up_executions, p_action text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare j public.follow_up_jobs; v_note text := left(nullif(trim(coalesce(p_note, '')), ''), 300);
begin
  if p_action = 'pause' then
    if e.status not in ('scheduled', 'awaiting_approval') then raise exception 'Só dá para pausar uma cadência em andamento.' using errcode = 'P0001'; end if;
    perform public._fu_stop(e.id, 'paused', coalesce(v_note, 'pausada pela equipe'));
  elsif p_action = 'cancel' then
    if e.status in ('completed', 'cancelled') then raise exception 'Esta cadência já terminou.' using errcode = 'P0001'; end if;
    perform public._fu_stop(e.id, 'cancelled', coalesce(v_note, 'cancelada pela equipe'));
  elsif p_action = 'resume' then
    if e.status not in ('paused', 'blocked', 'error') then raise exception 'Esta cadência não está parada.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.whatsapp_conversations c where c.store_id = e.store_id and c.is_test = e.is_test
                and public._wa_same_phone(c.phone, e.phone) and c.opted_out_at is not null) then
      raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001';
    end if;
    -- retoma na primeira etapa que ainda não saiu; respostas anteriores deixam de contar
    update public.follow_up_executions set created_at = now() where id = e.id;
    perform public._fu_event(e, 'resumed', v_note);
    perform public._fu_schedule(e.id, coalesce((select max(position) from public.follow_up_jobs where execution_id = e.id and message_id is not null), 0) + 1, now());
  elsif p_action = 'approve' then
    select * into j from public.follow_up_jobs where execution_id = e.id and status = 'awaiting_approval' for update;
    if not found then raise exception 'Nada aguardando aprovação.' using errcode = 'P0001'; end if;
    update public.follow_up_jobs set status = 'pending', approved_at = now(), approved_by = auth.uid(), scheduled_at = now() where id = j.id;
    update public.follow_up_executions set status = 'scheduled', next_run_at = now(), updated_at = now() where id = e.id;
    perform public._fu_event(e, 'approved', 'Etapa ' || j.position);
  elsif p_action = 'result' then
    if v_note is null then raise exception 'Escreva o resultado.' using errcode = '22023'; end if;
    update public.follow_up_executions set result = v_note, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'result', v_note);
  elsif p_action = 'run_now' then
    if not e.is_test then raise exception 'Só conversas de teste podem ser adiantadas.' using errcode = 'P0001'; end if;
    perform public._fu_process(x.id) from public.follow_up_jobs x where x.execution_id = e.id and x.status = 'pending';
  else
    raise exception 'Ação desconhecida.' using errcode = '22023';
  end if;
end $$;

create or replace function public.admin_fu_action(p_store uuid, p_id uuid, p_action text, p_note text default null, p_representative uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare e public.follow_up_executions;
begin
  perform public._require_role(p_store, true);
  select * into e from public.follow_up_executions where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Execução não encontrada.' using errcode = 'P0002'; end if;
  if p_action = 'assign' then
    if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
      raise exception 'Representante inválido ou inativo.' using errcode = '22023';
    end if;
    update public.follow_up_executions set representative_id = p_representative, updated_at = now() where id = e.id;
    perform public._fu_event(e, 'assigned');
  else
    perform public._fu_action(e, p_action, p_note);
  end if;
  perform public._audit(p_store, 'follow_up_' || p_action, 'follow_up_execution', e.id, '{}');
end $$;

create or replace function public.admin_fu_metrics(p_store uuid, p_from date, p_to date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  perform public._require_role(p_store, true);
  with ex as (select * from public.follow_up_executions where store_id = p_store and not is_test),
  msg as (select e.id as exec, m.status, m.error from ex e join public.follow_up_jobs j on j.execution_id = e.id
            join public.whatsapp_messages m on m.id = j.message_id where m.created_at::date between p_from and p_to)
  select jsonb_build_object(
    'executions', (select count(*) from ex),
    'scheduled', (select count(*) from public.follow_up_jobs j join ex e on e.id = j.execution_id where j.status in ('pending', 'awaiting_approval')),
    'sent', (select count(*) from msg where status in ('sent', 'delivered', 'read')),
    'delivered', (select count(*) from msg where status in ('delivered', 'read')),
    'delivered_contacts', (select count(distinct exec) from msg where status in ('delivered', 'read')),
    'replies', (select count(*) from ex where replied_at::date between p_from and p_to),
    'conversions', (select count(*) from ex where converted_at::date between p_from and p_to),
    'conversion_value', (select coalesce(sum(converted_value), 0) from ex where converted_at::date between p_from and p_to),
    'optouts', (select count(*) from ex where stop_reason = 'pediu para parar' and updated_at::date between p_from and p_to),
    'failures', (select coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'count', n) order by n desc), '[]'::jsonb) from (
        select stop_reason as reason, count(*) as n from ex where status in ('error', 'blocked') and updated_at::date between p_from and p_to group by 1) f))
    into v;
  return v;
end $$;

-- ---------- representante: só os próprios contatos ----------
create or replace function public.rep_fu_list(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return jsonb_build_object('can_manage', (public._fu_settings(p_store)).reps_can_manage,
    'executions', public._fu_exec_json(p_store, v_rep, null, null, false));
end $$;

create or replace function public.rep_fu_action(p_store uuid, p_id uuid, p_action text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); e public.follow_up_executions;
begin
  select * into e from public.follow_up_executions where id = p_id and store_id = p_store and representative_id = v_rep and not is_test for update;
  if not found then raise exception 'Follow-up não encontrado.' using errcode = 'P0002'; end if;
  if p_action not in ('pause', 'cancel', 'approve', 'result') then raise exception 'Ação não permitida.' using errcode = '42501'; end if;
  if p_action <> 'result' and not (public._fu_settings(p_store)).reps_can_manage then
    raise exception 'A administração não liberou essa ação para representantes.' using errcode = '42501';
  end if;
  perform public._fu_action(e, p_action, p_note);
end $$;

-- ---------- permissões ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_fu\_%' or p.proname like 'tg\_fu\_%' or p.proname like '%fu\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'admin\_fu\_%' or f.proname like 'rep\_fu\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname = 'fu_tick' then execute format('grant execute on function %s to service_role', f.sig); end if;
  end loop;
end $$;
