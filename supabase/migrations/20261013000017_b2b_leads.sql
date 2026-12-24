-- =====================================================================
-- Migration 017: captação de leads B2B (landing page pública)
-- Rollback: supabase/rollback/20261013000017_rollback.sql
--
-- ADITIVA: só cria a tabela b2b_leads e a função submit_b2b_lead.
--   * A landing page usa SOMENTE a chave anon e SOMENTE a função submit_b2b_lead
--     (security definer). A tabela não tem nenhuma política: anon/authenticated
--     não leem nem escrevem nela direto. Leitura: service_role / painel do Supabase.
--   * Toda validação é refeita aqui (o navegador não é confiável).
--   * Anti-abuso: honeypot, deduplicação (mesmo WhatsApp/e-mail em 24 h) e teto global por minuto.
-- =====================================================================

create table public.b2b_leads (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  status text not null default 'new' check (status in ('new', 'contacted', 'qualified', 'won', 'lost')),
  contact_name text not null check (length(trim(contact_name)) between 3 and 120),
  whatsapp text not null check (whatsapp ~ '^[0-9]{10,11}$'),            -- só dígitos, com DDD
  email text not null check (length(email) <= 160 and email ~* '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$'),
  business_name text not null check (length(trim(business_name)) between 2 and 120),
  cnpj text check (cnpj is null or cnpj ~ '^[0-9]{14}$'),
  segment text not null check (segment in ('acaiteria', 'sorveteria', 'restaurante', 'lanchonete', 'mercado', 'outro')),
  city text not null check (length(trim(city)) between 2 and 80),
  state char(2) not null check (state in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA',
                                          'PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO')),
  has_business text not null check (has_business in ('operating', 'planning')),
  monthly_volume text not null check (monthly_volume in ('up_to_50', '50_to_100', '100_to_300', '300_to_500', 'over_500', 'unknown')),
  message text check (message is null or length(message) <= 1000),
  consent_at timestamptz not null,
  consent_version text not null,
  source text check (source is null or length(source) <= 200),            -- utm_source/referrer
  campaign text check (campaign is null or length(campaign) <= 200)
);
create index b2b_leads_created_idx on public.b2b_leads(created_at desc);
create index b2b_leads_status_idx on public.b2b_leads(status, created_at desc);
create index b2b_leads_whatsapp_idx on public.b2b_leads(whatsapp, created_at desc);
create index b2b_leads_email_idx on public.b2b_leads(lower(email), created_at desc);

alter table public.b2b_leads enable row level security;
revoke all on public.b2b_leads from anon, authenticated;
-- (sem políticas de propósito: nenhum papel do app acessa a tabela diretamente)

-- Valida os dígitos verificadores do CNPJ.
create or replace function public._cnpj_valid(p text) returns boolean
language plpgsql immutable as $$
declare
  w1 int[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  w2 int[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  s int; d1 int; d2 int; i int;
begin
  if p is null or p !~ '^[0-9]{14}$' or p ~ '^(.)\1{13}$' then return false; end if;
  s := 0; for i in 1..12 loop s := s + substr(p, i, 1)::int * w1[i]; end loop;
  d1 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
  s := 0; for i in 1..13 loop s := s + substr(p, i, 1)::int * w2[i]; end loop;
  d2 := case when s % 11 < 2 then 0 else 11 - s % 11 end;
  return substr(p, 13, 1)::int = d1 and substr(p, 14, 1)::int = d2;
end $$;

-- Recebe o formulário da landing page. Retorna {"ok":true} (inclusive para duplicados e honeypot,
-- para não revelar a regra a robôs). Erros de validação levantam exceção com mensagem em pt-BR (errcode 22023).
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

revoke all on function public.submit_b2b_lead(text,text,text,text,text,text,text,text,text,text,text,boolean,text,text,text,text) from public;
revoke all on function public._cnpj_valid(text) from public;
grant execute on function public.submit_b2b_lead(text,text,text,text,text,text,text,text,text,text,text,boolean,text,text,text,text) to anon, authenticated;
