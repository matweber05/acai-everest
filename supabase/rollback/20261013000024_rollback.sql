-- Apaga o histórico comercial e os leads cadastrados à mão; exporte antes, se precisar.
drop function if exists public.admin_create_lead(uuid, jsonb, uuid), public.admin_assign_leads(uuid, uuid[], uuid),
  public.admin_lead_history(uuid, uuid), public.admin_add_lead_note(uuid, uuid, text),
  public.admin_save_representative(uuid, uuid, text, text, text), public.admin_set_representative_active(uuid, uuid, boolean),
  public.admin_list_representatives(uuid), public.rep_list_leads(uuid), public.rep_create_lead(uuid, jsonb),
  public.rep_update_lead(uuid, uuid, jsonb, text), public.rep_lead_history(uuid, uuid), public.rep_add_lead_note(uuid, uuid, text),
  public._rep_id(uuid), public._rep_assignable(uuid, uuid), public._save_lead(uuid, uuid, jsonb, uuid, text),
  public._lead_history(uuid), public._add_lead_note(uuid, uuid, text), public._require_store_lead(uuid, uuid),
  public._require_rep_lead(uuid, uuid, uuid);
drop trigger if exists b2b_leads_history on public.b2b_leads;
drop function if exists public.tg_b2b_leads_history();
drop table if exists public.commercial_activities;
delete from public.b2b_leads where origin <> 'landing';
update public.b2b_leads set status = 'qualified' where status = 'waiting';
alter table public.b2b_leads drop constraint b2b_leads_landing_complete, drop constraint b2b_leads_status_check, drop column created_by;
alter table public.b2b_leads
  add constraint b2b_leads_status_check check (status in ('new', 'contacted', 'qualified', 'won', 'lost')),
  alter column email set not null, alter column segment set not null, alter column city set not null,
  alter column state set not null, alter column has_business set not null, alter column monthly_volume set not null,
  alter column consent_at set not null, alter column consent_version set not null;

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
  if (select count(*) from public.b2b_leads where created_at > now() - interval '1 minute') >= 40 then
    raise exception 'Muitas solicitações no momento. Tente novamente em alguns minutos.' using errcode = '54000';
  end if;
  -- mesmo contato nas últimas 24 h: já recebemos, não duplica
  if exists (select 1 from public.b2b_leads
              where created_at > now() - interval '24 hours' and (whatsapp = v_wa or lower(email) = v_email)) then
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
