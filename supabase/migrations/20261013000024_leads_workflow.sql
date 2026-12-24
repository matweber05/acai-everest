-- =====================================================================
-- Migration 024: trabalho comercial dos leads e cadastro de representantes
-- Rollback: supabase/rollback/20261013000024_rollback.sql
--   * status 'waiting' (Aguardando retorno);
--   * lead cadastrado à mão (admin ou representante), sem os campos exigidos só da landing page;
--   * atribuição, histórico (commercial_activities) e funções admin_* / rep_*.
-- A observação interna (internal_note) continua só do admin; o representante vê o histórico.
-- =====================================================================

alter table public.b2b_leads drop constraint b2b_leads_status_check;
alter table public.b2b_leads
  add constraint b2b_leads_status_check check (status in ('new', 'contacted', 'qualified', 'waiting', 'won', 'lost')),
  alter column email drop not null, alter column segment drop not null, alter column city drop not null,
  alter column state drop not null, alter column has_business drop not null, alter column monthly_volume drop not null,
  alter column consent_at drop not null, alter column consent_version drop not null,
  add constraint b2b_leads_landing_complete check (origin <> 'landing' or (
    email is not null and segment is not null and city is not null and state is not null and has_business is not null
    and monthly_volume is not null and consent_at is not null and consent_version is not null)),
  add column created_by uuid references public.profiles(id) on delete set null;

-- ---------- histórico ----------
create table public.commercial_activities (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  user_id uuid references public.profiles(id) on delete set null,
  kind text not null check (kind in ('created', 'status', 'assignment', 'conversion', 'note', 'transfer')),
  details jsonb not null default '{}'::jsonb,
  note text check (note is null or length(note) <= 2000),
  created_at timestamptz not null default now()
);
create index commercial_activities_lead_idx on public.commercial_activities(lead_id, id desc);
create index commercial_activities_customer_idx on public.commercial_activities(customer_id, id desc);
alter table public.commercial_activities enable row level security;
revoke all on public.commercial_activities from anon, authenticated;   -- só via funções

create or replace function public.tg_b2b_leads_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.store_id is null then return new; end if;
  if tg_op = 'INSERT' then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'created', jsonb_build_object('origin', new.origin,
      'representative', (select name from public.representatives where id = new.representative_id)));
    return new;
  end if;
  if new.status is distinct from old.status then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'status', jsonb_build_object('from', old.status, 'to', new.status));
  end if;
  if new.representative_id is distinct from old.representative_id then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, details)
    values (new.store_id, new.id, auth.uid(), 'assignment', jsonb_build_object(
      'from', (select name from public.representatives where id = old.representative_id),
      'to', (select name from public.representatives where id = new.representative_id)));
  end if;
  if new.customer_id is distinct from old.customer_id and new.customer_id is not null then
    insert into public.commercial_activities(store_id, lead_id, customer_id, user_id, kind)
    values (new.store_id, new.id, new.customer_id, auth.uid(), 'conversion');
  end if;
  return new;
end $$;
revoke all on function public.tg_b2b_leads_history() from public, anon, authenticated;
create trigger b2b_leads_history after insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_history();

-- ---------- auxiliares (não expostas) ----------
-- Representante ativo do usuário nesta loja; erro para qualquer outra pessoa.
create or replace function public._rep_id(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v_id uuid;
begin
  select r.id into v_id from public.representatives r
    join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id
   where r.store_id = p_store and r.user_id = auth.uid() and m.active and m.role::text = 'representative';
  if v_id is null then raise exception 'Você não tem acesso a esta área.' using errcode = '42501'; end if;
  return v_id;
end $$;

-- Pode receber leads e clientes: da loja e ativo (ou convidado, aguardando cadastro).
create or replace function public._rep_assignable(p_store uuid, p_rep uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.representatives r where r.id = p_rep and r.store_id = p_store and (
    exists (select 1 from public.store_members m where m.store_id = r.store_id and m.user_id = r.user_id
             and m.active and m.role::text = 'representative')
    or (r.user_id is null and exists (select 1 from public.store_invites i where i.store_id = r.store_id
             and lower(i.email) = lower(r.email) and i.accepted_at is null and i.role::text = 'representative'))))
$$;

-- Cria (p_id nulo) ou edita os dados cadastrais de um lead.
create or replace function public._save_lead(p_store uuid, p_id uuid, p_data jsonb, p_rep uuid, p_origin text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_wa text := regexp_replace(coalesce(p_data->>'whatsapp', ''), '\D', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_data->>'cnpj', ''), '\D', '', 'g'), '');
  v_email text := nullif(lower(trim(coalesce(p_data->>'email', ''))), '');
  v_name text := trim(coalesce(p_data->>'contact_name', ''));
  v_business text := trim(coalesce(p_data->>'business_name', ''));
  v_segment text := nullif(p_data->>'segment', '');
  v_city text := nullif(trim(coalesce(p_data->>'city', '')), '');
  v_state text := nullif(upper(trim(coalesce(p_data->>'state', ''))), '');
  v_message text := nullif(trim(coalesce(p_data->>'message', '')), '');
  v_id uuid := p_id;
begin
  if length(v_name) < 3 then raise exception 'Informe o nome do contato.' using errcode = '22023'; end if;
  if length(v_business) < 2 then raise exception 'Informe o nome do estabelecimento.' using errcode = '22023'; end if;
  if length(v_wa) in (12, 13) and left(v_wa, 2) = '55' then v_wa := substr(v_wa, 3); end if;
  if v_wa !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then raise exception 'Informe um WhatsApp válido com DDD.' using errcode = '22023'; end if;
  if v_cnpj is not null and not public._cnpj_valid(v_cnpj) then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  begin
    if v_id is null then
      perform pg_advisory_xact_lock(hashtextextended('lead:' || p_store::text, 0));
      if exists (select 1 from public.b2b_leads where store_id = p_store and status not in ('won', 'lost')
                   and (whatsapp = v_wa or (v_cnpj is not null and cnpj = v_cnpj))) then
        raise exception 'Já existe um lead em atendimento com este WhatsApp ou CNPJ.' using errcode = 'P0001';
      end if;
      insert into public.b2b_leads(store_id, origin, contact_name, business_name, whatsapp, email, cnpj, segment, city, state,
                                   message, representative_id, assigned_at, assigned_by, created_by)
      values (p_store, p_origin, v_name, v_business, v_wa, v_email, v_cnpj, v_segment, v_city, v_state, v_message, p_rep,
              case when p_rep is not null then now() end, case when p_rep is not null then auth.uid() end, auth.uid())
      returning id into v_id;
    else
      update public.b2b_leads set contact_name = v_name, business_name = v_business, whatsapp = v_wa, email = v_email,
             cnpj = v_cnpj, segment = v_segment, city = v_city, state = v_state, message = v_message, handled_by = auth.uid()
       where id = v_id;
    end if;
  exception when check_violation then
    raise exception 'Revise os dados do lead. Leads vindos do site precisam de e-mail, segmento, cidade e UF.' using errcode = '22023';
  end;
  return v_id;
end $$;

create or replace function public._lead_history(p_lead uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'details', a.details, 'note', a.note,
           'created_at', a.created_at, 'user_name', p.full_name) order by a.id desc), '[]'::jsonb)
    from public.commercial_activities a left join public.profiles p on p.id = a.user_id
   where a.lead_id = p_lead
$$;

create or replace function public._add_lead_note(p_store uuid, p_lead uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if length(trim(coalesce(p_note, ''))) not between 1 and 2000 then
    raise exception 'Escreva uma observação com até 2000 caracteres.' using errcode = '22023';
  end if;
  insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
  values (p_store, p_lead, auth.uid(), 'note', trim(p_note));
end $$;

create or replace function public._require_store_lead(p_store uuid, p_lead uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from public.b2b_leads where id = p_lead and store_id = p_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
end $$;

create or replace function public._require_rep_lead(p_store uuid, p_lead uuid, p_rep uuid) returns public.b2b_leads
language plpgsql security definer set search_path = public as $$
declare v public.b2b_leads;
begin
  select * into v from public.b2b_leads where id = p_lead and store_id = p_store and representative_id = p_rep for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  return v;
end $$;

revoke all on function public._rep_id(uuid), public._rep_assignable(uuid, uuid), public._save_lead(uuid, uuid, jsonb, uuid, text),
  public._lead_history(uuid), public._add_lead_note(uuid, uuid, text), public._require_store_lead(uuid, uuid),
  public._require_rep_lead(uuid, uuid, uuid) from public, anon, authenticated;

-- ---------- administrador: leads ----------
create or replace function public.admin_create_lead(p_store uuid, p_data jsonb, p_representative uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
    raise exception 'Representante inválido ou inativo.' using errcode = '22023';
  end if;
  return public._save_lead(p_store, null, p_data, p_representative, 'admin');
end $$;

-- p_representative nulo remove a atribuição.
create or replace function public.admin_assign_leads(p_store uuid, p_leads uuid[], p_representative uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform public._require_role(p_store, true);
  if p_representative is not null and not public._rep_assignable(p_store, p_representative) then
    raise exception 'Representante inválido ou inativo.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_leads) x where not exists (select 1 from public.b2b_leads where id = x and store_id = p_store)) then
    raise exception 'Lead não encontrado.' using errcode = 'P0002';
  end if;
  update public.b2b_leads
     set representative_id = p_representative,
         assigned_at = case when p_representative is not null then now() end,
         assigned_by = case when p_representative is not null then auth.uid() end
   where id = any(p_leads) and representative_id is distinct from p_representative;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_lead_history(p_store uuid, p_lead uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  perform public._require_store_lead(p_store, p_lead);
  return public._lead_history(p_lead);
end $$;

create or replace function public.admin_add_lead_note(p_store uuid, p_lead uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  perform public._require_store_lead(p_store, p_lead);
  perform public._add_lead_note(p_store, p_lead, p_note);
end $$;

-- ---------- administrador: representantes ----------
create or replace function public.admin_save_representative(p_store uuid, p_id uuid, p_name text, p_email text, p_phone text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_name text := trim(coalesce(p_name, ''));
  v_phone text := nullif(trim(coalesce(p_phone, '')), '');
  v public.representatives;
  v_id uuid := p_id;
begin
  perform public._require_role(p_store, true);
  if length(v_name) not between 2 and 160 then raise exception 'Informe o nome do representante.' using errcode = '22023'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido.' using errcode = '22023'; end if;
  if exists (select 1 from public.representatives where store_id = p_store and lower(email) = v_email and id is distinct from p_id) then
    raise exception 'Já existe um representante com este e-mail.' using errcode = 'P0001';
  end if;
  if v_id is null then
    insert into public.representatives(store_id, name, email, phone) values (p_store, v_name, v_email, v_phone) returning id into v_id;
    perform public.invite_member(p_store, v_email, 'representative');
    return v_id;
  end if;
  select * into v from public.representatives where id = v_id and store_id = p_store for update;
  if not found then raise exception 'Representante não encontrado.' using errcode = 'P0002'; end if;
  if lower(v.email) <> v_email and v.user_id is not null then
    raise exception 'O e-mail não pode mudar depois que a pessoa criou a conta.' using errcode = 'P0001';
  end if;
  update public.representatives set name = v_name, phone = v_phone, email = v_email where id = v_id;
  if lower(v.email) <> v_email then
    delete from public.store_invites where store_id = p_store and lower(email) = lower(v.email) and accepted_at is null;
    perform public.invite_member(p_store, v_email, 'representative');
  end if;
  return v_id;
end $$;

create or replace function public.admin_set_representative_active(p_store uuid, p_id uuid, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v public.representatives;
begin
  perform public._require_role(p_store, true);
  select * into v from public.representatives where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Representante não encontrado.' using errcode = 'P0002'; end if;
  if v.user_id is not null then
    update public.store_members set active = p_active
     where store_id = p_store and user_id = v.user_id and role::text = 'representative';
    if not found then raise exception 'Esta pessoa hoje tem outro perfil. Ajuste na lista de usuários.' using errcode = 'P0001'; end if;
  elsif p_active then
    perform public.invite_member(p_store, v.email, 'representative');
  else
    delete from public.store_invites where store_id = p_store and lower(email) = lower(v.email)
      and accepted_at is null and role::text = 'representative';
  end if;
end $$;

create or replace function public.admin_list_representatives(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return (select coalesce(jsonb_agg(x order by x->>'name'), '[]'::jsonb) from (
    select jsonb_build_object('id', r.id, 'user_id', r.user_id, 'name', r.name, 'email', r.email, 'phone', r.phone,
      'created_at', r.created_at,
      'status', case when public._rep_assignable(r.store_id, r.id) then case when r.user_id is null then 'pending' else 'active' end else 'inactive' end,
      'leads_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id),
      'open_leads_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id and l.status not in ('won', 'lost')),
      'converted_count', (select count(*) from public.b2b_leads l where l.representative_id = r.id and l.customer_id is not null)) x
      from public.representatives r where r.store_id = p_store) t);
end $$;

-- ---------- representante ----------
create or replace function public.rep_list_leads(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return (select coalesce(jsonb_agg(to_jsonb(l) - 'internal_note' - 'handled_by' - 'assigned_by' - 'created_by'
                   - 'consent_at' - 'consent_version' order by l.created_at desc), '[]'::jsonb)
            from public.b2b_leads l where l.store_id = p_store and l.representative_id = v_rep);
end $$;

create or replace function public.rep_create_lead(p_store uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  return public._save_lead(p_store, null, p_data, v_rep, 'representative');
end $$;

create or replace function public.rep_update_lead(p_store uuid, p_lead uuid, p_data jsonb, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store); v public.b2b_leads;
begin
  v := public._require_rep_lead(p_store, p_lead, v_rep);
  if p_status is distinct from v.status then
    if v.customer_id is not null then raise exception 'Este lead já virou cliente.' using errcode = 'P0001'; end if;
    if p_status is null or p_status not in ('new', 'contacted', 'qualified', 'waiting', 'lost') then
      raise exception 'Para marcar como convertido, cadastre o lead como cliente.' using errcode = '22023';
    end if;
  end if;
  perform public._save_lead(p_store, p_lead, p_data, v_rep, v.origin);
  update public.b2b_leads set status = p_status, status_changed_at = now() where id = p_lead and status is distinct from p_status;
end $$;

create or replace function public.rep_lead_history(p_store uuid, p_lead uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  perform public._require_rep_lead(p_store, p_lead, v_rep);
  return public._lead_history(p_lead);
end $$;

create or replace function public.rep_add_lead_note(p_store uuid, p_lead uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v_rep uuid := public._rep_id(p_store);
begin
  perform public._require_rep_lead(p_store, p_lead, v_rep);
  perform public._add_lead_note(p_store, p_lead, p_note);
end $$;

revoke all on function public.admin_create_lead(uuid, jsonb, uuid), public.admin_assign_leads(uuid, uuid[], uuid),
  public.admin_lead_history(uuid, uuid), public.admin_add_lead_note(uuid, uuid, text),
  public.admin_save_representative(uuid, uuid, text, text, text), public.admin_set_representative_active(uuid, uuid, boolean),
  public.admin_list_representatives(uuid), public.rep_list_leads(uuid), public.rep_create_lead(uuid, jsonb),
  public.rep_update_lead(uuid, uuid, jsonb, text), public.rep_lead_history(uuid, uuid), public.rep_add_lead_note(uuid, uuid, text) from public, anon;
grant execute on function public.admin_create_lead(uuid, jsonb, uuid), public.admin_assign_leads(uuid, uuid[], uuid),
  public.admin_lead_history(uuid, uuid), public.admin_add_lead_note(uuid, uuid, text),
  public.admin_save_representative(uuid, uuid, text, text, text), public.admin_set_representative_active(uuid, uuid, boolean),
  public.admin_list_representatives(uuid), public.rep_list_leads(uuid), public.rep_create_lead(uuid, jsonb),
  public.rep_update_lead(uuid, uuid, jsonb, text), public.rep_lead_history(uuid, uuid), public.rep_add_lead_note(uuid, uuid, text) to authenticated;

-- ---------- funções anteriores ajustadas ----------
create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'waiting', 'won', 'lost') then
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

-- A deduplicação e o teto por minuto valem só para envios do site (lead lançado à mão não os afeta).
create or replace function public.submit_b2b_lead(
  p_name text, p_whatsapp text, p_email text,
  p_business text, p_cnpj text, p_segment text,
  p_city text, p_state text,
  p_has_business text, p_volume text,
  p_message text, p_consent boolean, p_consent_version text,
  p_source text default null, p_campaign text default null,
  p_honeypot text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_wa text := regexp_replace(coalesce(p_whatsapp, ''), '\D', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'), '');
  v_email text := lower(trim(coalesce(p_email, '')));
begin
  -- robô preencheu o campo invisível: finge sucesso e não grava
  if coalesce(p_honeypot, '') <> '' then return jsonb_build_object('ok', true); end if;

  if coalesce(p_consent, false) is not true then
    raise exception 'É necessário aceitar o tratamento dos dados para solicitar contato.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_name, ''))) < 3 then raise exception 'Informe o nome completo.' using errcode = '22023'; end if;
  -- celular BR: DDD + 9 dígitos; fixo: DDD + 8 (começa em 2–5); aceita prefixo 55
  if length(v_wa) in (12, 13) and left(v_wa, 2) = '55' then v_wa := substr(v_wa, 3); end if;
  if v_wa !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then
    raise exception 'Informe um WhatsApp válido com DDD.' using errcode = '22023';
  end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' or length(v_email) > 160 then
    raise exception 'Informe um e-mail válido.' using errcode = '22023';
  end if;
  if length(trim(coalesce(p_business, ''))) < 2 then raise exception 'Informe o nome do estabelecimento.' using errcode = '22023'; end if;
  if v_cnpj is not null and not public._cnpj_valid(v_cnpj) then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  if length(trim(coalesce(p_city, ''))) < 2 then raise exception 'Informe a cidade.' using errcode = '22023'; end if;

  -- teto global (proteção contra enxurrada): 40 cadastros/minuto
  if (select count(*) from public.b2b_leads where origin = 'landing' and created_at > now() - interval '1 minute') >= 40 then
    raise exception 'Muitas solicitações no momento. Tente novamente em alguns minutos.' using errcode = '54000';
  end if;
  -- mesmo contato nas últimas 24 h: já recebemos, não duplica
  if exists (select 1 from public.b2b_leads
              where origin = 'landing' and created_at > now() - interval '24 hours' and (whatsapp = v_wa or lower(email) = v_email)) then
    return jsonb_build_object('ok', true);
  end if;

  begin
    insert into public.b2b_leads(contact_name, whatsapp, email, business_name, cnpj, segment, city, state,
                                 has_business, monthly_volume, message, consent_at, consent_version, source, campaign)
    values (trim(p_name), v_wa, v_email, trim(p_business), v_cnpj, p_segment, trim(p_city), upper(p_state),
            p_has_business, p_volume, nullif(trim(coalesce(p_message, '')), ''), now(),
            coalesce(nullif(p_consent_version, ''), 'v1'), left(p_source, 200), left(p_campaign, 200));
  exception when check_violation or not_null_violation then
    raise exception 'Revise os dados informados e tente novamente.' using errcode = '22023';
  end;
  return jsonb_build_object('ok', true);
end $$;
