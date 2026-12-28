-- =====================================================================
-- Migration 036: pré-qualificação de leads pelo WhatsApp
-- Rollback: supabase/rollback/20261013000036_rollback.sql
--
-- O questionário roda no banco: cada mensagem recebida é processada numa única transação
-- (deduplica, trava a conversa, avança a etapa, atualiza o lead e enfileira as respostas).
-- As Edge Functions só conferem a assinatura da Meta, chamam wa_ingest e enviam a fila.
-- O simulador do CRM usa exatamente o mesmo caminho, marcado como teste.
-- =====================================================================

-- ---------- lead existente ganha os dados da qualificação ----------
alter table public.b2b_leads drop constraint b2b_leads_origin_check;
alter table public.b2b_leads add constraint b2b_leads_origin_check
  check (origin in ('landing', 'admin', 'representative', 'whatsapp'));
alter table public.b2b_leads drop constraint b2b_leads_segment_check;
alter table public.b2b_leads add constraint b2b_leads_segment_check
  check (segment in ('acaiteria', 'sorveteria', 'restaurante', 'lanchonete', 'mercado', 'cafeteria', 'distribuidor', 'outro'));
alter table public.b2b_leads
  add column qualification_status text check (qualification_status in ('in_progress', 'qualified', 'needs_human', 'incomplete')),
  add column interested_products text[],
  add column monthly_purchase_range text check (monthly_purchase_range in ('up_to_500', '500_1500', '1500_3000', '3000_5000', 'over_5000', 'unknown')),
  add column purchase_frequency text check (purchase_frequency in ('weekly', 'biweekly', 'monthly', 'occasional', 'starting', 'unknown')),
  add column phone_e164 text,
  add column whatsapp_contact_id text,
  add column out_of_coverage boolean not null default false,
  add column is_test boolean not null default false;

-- ---------- configuração e situação da integração (sem segredos) ----------
create table public.whatsapp_settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  enabled boolean not null default false,        -- só responde mensagens reais quando ligado
  company_name text not null default 'SAVIA' check (length(trim(company_name)) between 2 and 60),
  privacy_policy_url text check (privacy_policy_url is null or (privacy_policy_url ~ '^https://' and length(privacy_policy_url) <= 300)),
  privacy_notice_version text not null default 'v1' check (length(privacy_notice_version) between 1 and 20),
  coverage_areas text[] not null default '{}',   -- 'SP' ou 'Santo André/SP'
  session_timeout_hours int not null default 24 check (session_timeout_hours between 1 and 168),
  last_check_at timestamptz,
  last_check_ok boolean,
  last_check_detail text,
  last_webhook_at timestamptz,
  last_success_at timestamptz,
  last_error_at timestamptz,
  last_error text,
  updated_at timestamptz not null default now()
);

create table public.whatsapp_conversations (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  is_test boolean not null default false,
  -- chave do contato: o telefone (só dígitos) ou, quando a Meta não o envia, o BSUID ("BR.123...")
  wa_id text not null check (wa_id ~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$'),
  bsuid text,
  phone text check (phone ~ '^[0-9]{8,15}$'),
  profile_name text,
  lead_id uuid references public.b2b_leads(id) on delete set null,
  customer_id uuid references public.customers(id) on delete set null,
  step text not null default 'consent' check (step in
    ('consent', 'phone', 'segment', 'city', 'products', 'volume', 'frequency', 'name', 'business', 'done', 'declined')),
  mode text not null default 'bot' check (mode in ('bot', 'human')),
  qualification_status text not null default 'in_progress'
    check (qualification_status in ('in_progress', 'qualified', 'needs_human', 'incomplete')),
  answers jsonb not null default '{}'::jsonb,
  invalid_count int not null default 0,
  opted_out_at timestamptz,
  handoff_reason text,
  assigned_to uuid references public.profiles(id) on delete set null,
  source text not null default 'organic' check (source in ('organic', 'meta_ads', 'referral', 'manual')),
  opt_in_at timestamptz,                          -- autorização para a empresa iniciar contato
  opt_in_by uuid references public.profiles(id) on delete set null,
  referral jsonb,                                 -- exatamente o que a Meta enviou
  first_event_id text,
  first_message_at timestamptz not null default now(),
  last_inbound_at timestamptz,
  consent_at timestamptz,
  privacy_notice_version text,
  finished_at timestamptz,
  after_done_notice boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (store_id, wa_id, is_test)
);
create unique index whatsapp_conversations_bsuid_idx on public.whatsapp_conversations(store_id, bsuid, is_test) where bsuid is not null;
create index whatsapp_conversations_phone_idx on public.whatsapp_conversations(store_id, phone);
create index whatsapp_conversations_list_idx on public.whatsapp_conversations(store_id, updated_at desc);
create index whatsapp_conversations_lead_idx on public.whatsapp_conversations(lead_id) where lead_id is not null;

create table public.whatsapp_messages (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  conversation_id uuid not null references public.whatsapp_conversations(id) on delete cascade,
  direction text not null check (direction in ('in', 'out')),
  wa_message_id text unique,
  body text not null default '',
  payload jsonb,                                  -- botões/lista das perguntas enviadas
  author_id uuid references public.profiles(id) on delete set null,   -- resposta humana
  representative_id uuid references public.representatives(id) on delete set null,  -- vendedor responsável
  template jsonb,                                 -- modelo aprovado enviado
  request_id uuid unique,                         -- clique repetido não envia duas vezes
  status text not null check (status in ('received', 'queued', 'sending', 'sent', 'delivered', 'read', 'failed', 'test')),
  attempts int not null default 0,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index whatsapp_messages_conv_idx on public.whatsapp_messages(conversation_id, id);
create index whatsapp_messages_queue_idx on public.whatsapp_messages(conversation_id) where status = 'queued';

-- Cópia dos modelos APROVADOS na Meta; só o servidor grava.
create table public.whatsapp_templates (
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null,
  language text not null,
  category text,
  body text not null,
  header text,
  footer text,
  variables jsonb not null default '[]'::jsonb,   -- [{"component":"body","key":"1"}]
  supported boolean not null default true,
  synced_at timestamptz not null default now(),
  primary key (store_id, name, language)
);

-- Vendedor responsável pela conversa: o do lead ou, se não houver, o do cliente.
create or replace function public._wa_rep(p_lead uuid, p_customer uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce((select representative_id from public.b2b_leads where id = p_lead),
                  (select representative_id from public.customers where id = p_customer))
$$;

create or replace function public.tg_wa_message_rep() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select public._wa_rep(lead_id, customer_id) into new.representative_id
    from public.whatsapp_conversations where id = new.conversation_id;
  return new;
end $$;
create trigger whatsapp_messages_rep before insert on public.whatsapp_messages
  for each row execute function public.tg_wa_message_rep();

-- Mensagens anteriores ao vínculo do contato passam a ter o responsável.
create or replace function public.tg_wa_conversation_linked() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.whatsapp_messages set representative_id = public._wa_rep(new.lead_id, new.customer_id)
   where conversation_id = new.id and representative_id is null;
  return new;
end $$;
create trigger whatsapp_conversations_linked after update of lead_id, customer_id on public.whatsapp_conversations
  for each row execute function public.tg_wa_conversation_linked();

alter table public.whatsapp_templates enable row level security;
revoke all on public.whatsapp_templates from anon, authenticated;
alter table public.whatsapp_settings enable row level security;
alter table public.whatsapp_conversations enable row level security;
alter table public.whatsapp_messages enable row level security;
-- sem políticas de propósito: tudo passa pelas funções abaixo
revoke all on public.whatsapp_settings, public.whatsapp_conversations, public.whatsapp_messages from anon, authenticated;

-- Lead de teste não entra na carteira nem vira cliente.
create or replace function public.tg_b2b_leads_test_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.is_test and (new.representative_id is not null or new.customer_id is not null) then
    raise exception 'Lead de teste do simulador não pode ser atribuído nem convertido.' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger b2b_leads_test_guard before insert or update on public.b2b_leads
  for each row execute function public.tg_b2b_leads_test_guard();

-- ---------- texto ----------
create or replace function public._wa_norm(p text) returns text language sql immutable as $$
  select trim(regexp_replace(regexp_replace(
    translate(lower(coalesce(p, '')), 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucaaaaaeeeeiiiiooooouuuuc'),
    '[^a-z0-9$/,. -]', ' ', 'g'), '\s+', ' ', 'g'), ' .,')
$$;

-- Número brasileiro no formato do CRM (DDD + número). O wa_id antigo de celular vem sem o 9.
create or replace function public._wa_national(p_wa_id text) returns text language plpgsql immutable as $$
declare v text := regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g');
begin
  if length(v) in (12, 13) and left(v, 2) = '55' then v := substr(v, 3); end if;
  if length(v) = 10 and substr(v, 3, 1) in ('6', '7', '8', '9') then v := left(v, 2) || '9' || substr(v, 3); end if;
  if v !~ '^[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$' then return null; end if;
  return v;
end $$;

create or replace function public._wa_same_phone(a text, b text) returns boolean
language sql immutable set search_path = public as $$
  select a = b or (left(a, 2) = '55' and left(b, 2) = '55' and public._wa_national(a) = public._wa_national(b))
$$;

-- ---------- roteiro ----------
create or replace function public._wa_opts(variadic p text[]) returns jsonb language sql immutable as $$
  select jsonb_agg(jsonb_build_object('id', p[i], 'title', p[i + 1]) order by i)
    from generate_series(1, array_length(p, 1), 2) i
$$;

-- Limites do WhatsApp: até 3 botões (título ≤ 20) ou lista de até 10 linhas (título ≤ 24).
create or replace function public._wa_question(p_step text, p_company text, p_policy text)
returns jsonb language sql immutable as $$
  select case p_step
    when 'consent' then jsonb_build_object(
      'body', 'Olá! Você está falando com a ' || p_company || '. Somos uma distribuidora de alimentos congelados para empresas. '
        || 'Para indicar as melhores opções, posso fazer algumas perguntas rápidas?' || E'\n\n'
        || 'Usaremos suas respostas e seu telefone só para o atendimento comercial.'
        || coalesce(' Política de privacidade: ' || p_policy, '') || E'\n'
        || 'A qualquer momento, responda "atendente" para falar com alguém ou "parar" para não receber mensagens.',
      'options', public._wa_opts('consent:yes', 'Sim, pode', 'consent:human', 'Falar com alguém'))
    when 'phone' then jsonb_build_object('body', 'Qual é o seu telefone com DDD, para a equipe comercial falar com você?')
    when 'segment' then jsonb_build_object('body', 'Qual é o tipo do seu estabelecimento?', 'button', 'Ver opções',
      'options', public._wa_opts('seg:restaurante', 'Restaurante', 'seg:acaiteria', 'Açaiteria', 'seg:lanchonete', 'Lanchonete',
        'seg:cafeteria', 'Cafeteria', 'seg:mercado', 'Mercado/mercearia', 'seg:distribuidor', 'Distribuidor/revendedor', 'seg:outro', 'Outro'))
    when 'city' then jsonb_build_object('body', 'Em qual cidade e estado você está? Ex.: Santo André/SP')
    when 'products' then jsonb_build_object('body', 'Quais produtos interessam? Responda com os números, separados por vírgula (ex.: 1,3):' || E'\n'
        || '1. Açaí e sorvetes' || E'\n' || '2. Batatas congeladas' || E'\n' || '3. Coxinhas e salgados' || E'\n'
        || '4. Polpas de frutas' || E'\n' || '5. Outros congelados' || E'\n' || '6. Ainda estou conhecendo o catálogo')
    when 'volume' then jsonb_build_object('body', 'Quanto você costuma comprar por mês, aproximadamente?', 'button', 'Ver faixas',
      'options', public._wa_opts('vol:up_to_500', 'Até R$ 500', 'vol:500_1500', 'R$ 500–1.500', 'vol:1500_3000', 'R$ 1.500–3.000',
        'vol:3000_5000', 'R$ 3.000–5.000', 'vol:over_5000', 'Acima de R$ 5.000', 'vol:unknown', 'Ainda não sei'))
    when 'frequency' then jsonb_build_object('body', 'Com que frequência você compra?', 'button', 'Ver opções',
      'options', public._wa_opts('freq:weekly', 'Toda semana', 'freq:biweekly', 'A cada 15 dias', 'freq:monthly', 'Uma vez por mês',
        'freq:occasional', 'Compra eventual', 'freq:starting', 'Começando o negócio'))
    when 'name' then jsonb_build_object('body', 'Qual é o seu nome?')
    when 'business' then jsonb_build_object('body', 'E qual é o nome do estabelecimento?')
  end
$$;

-- Interpreta a resposta da etapa. Nulo = não entendida.
create or replace function public._wa_parse(p_step text, p_text text, p_reply text)
returns jsonb language plpgsql immutable set search_path = public as $$
declare
  t text := public._wa_norm(p_text);
  raw text := trim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g'));
  r text := coalesce(p_reply, '');
  n int := case when t ~ '^[1-9]$' then t::int end;
  v text; m text[]; uf text; city text; amount numeric; items text[] := '{}'; tok text;
  ufs constant text[] := array['AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA',
                               'PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'];
begin
  if p_step = 'consent' then
    if r = 'consent:yes' or n = 1 or t ~ '^(sim|s|ss|ok|okay|pode|claro|vamos|bora|beleza|blz|isso|com certeza|quero|aceito|positivo)( .*)?$' then return '{"value":true}'; end if;
    if r = 'consent:no' or t ~ '^(nao|n|agora nao|nao quero|nao obrigad[oa])$' then return '{"value":false}'; end if;
    return null;
  end if;

  if t ~ '^(nao sei|nao sei dizer|pular|nao quero informar|prefiro nao informar|nao tenho certeza)$' then return '{"value":"unknown","skipped":true}'; end if;

  if p_step = 'phone' then
    v := public._wa_national(p_text);
  elsif p_step = 'segment' then
    v := case when r like 'seg:%' then substr(r, 5)
      when n between 1 and 7 then (array['restaurante','acaiteria','lanchonete','cafeteria','mercado','distribuidor','outro'])[n]
      when t ~ 'acai' then 'acaiteria' when t ~ 'sorvet' then 'sorveteria' when t ~ 'restaurante|pizzaria|marmit' then 'restaurante'
      when t ~ 'lanch|hamburg' then 'lanchonete' when t ~ 'cafe|padaria' then 'cafeteria'
      when t ~ 'mercad|mercearia' then 'mercado' when t ~ 'distribu|revend|atacad' then 'distribuidor' when t ~ '^outros?$' then 'outro' end;
    if v not in ('restaurante','acaiteria','sorveteria','lanchonete','cafeteria','mercado','distribuidor','outro') then return null; end if;
  elsif p_step = 'city' then
    if length(raw) not between 2 and 90 or t !~ '[a-z]{2}' or t ~ '^(sim|nao|oi|ola|ok|bom dia|boa tarde|boa noite)$' then return null; end if;
    m := regexp_match(raw, '^(.*?)\s*(?:[/,\-–(]|\s)\s*([A-Za-z]{2})\)?\.?$');
    if m is not null and upper(m[2]) = any(ufs) and length(trim(m[1])) >= 2 then city := trim(m[1]); uf := upper(m[2]); else city := raw; end if;
    city := left(initcap(lower(city)), 80);
    city := replace(replace(replace(replace(replace(city, ' De ', ' de '), ' Da ', ' da '), ' Do ', ' do '), ' Das ', ' das '), ' Dos ', ' dos ');
    return jsonb_build_object('value', city, 'state', uf);
  elsif p_step = 'products' then
    for tok in select x from regexp_split_to_table(t, '\s*(,|/| e |\.)\s*|\s+(?=[1-6]\M)') x where x <> '' loop
      v := case when tok = '1' or tok ~ 'acai|sorvet' then 'acai_sorvetes' when tok = '2' or tok ~ 'batata' then 'batatas'
        when tok = '3' or tok ~ 'coxinha|salgad' then 'salgados' when tok = '4' or tok ~ 'polpa|fruta' then 'polpas'
        when tok = '5' or tok ~ '^outros?( congelados)?$' then 'outros' when tok = '6' or tok ~ 'conhec|catalogo' then 'catalogo' end;
      if v is not null and not v = any(items) then items := items || v; end if;
      if tok ~ '^(todos|tudo)$' then items := array['acai_sorvetes','batatas','salgados','polpas','outros']; end if;
    end loop;
    if cardinality(items) = 0 then return null; end if;
    return jsonb_build_object('value', to_jsonb(items));
  elsif p_step = 'volume' then
    v := case when r like 'vol:%' then substr(r, 5)
      when n between 1 and 6 then (array['up_to_500','500_1500','1500_3000','3000_5000','over_5000','unknown'])[n] end;
    if v is null then
      m := regexp_match(replace(t, '.', ''), '([0-9]+(?:,[0-9]+)?)\s*(mil|k)?');
      if t ~ '^acima' and t ~ '5' then v := 'over_5000';
      elsif m is not null and length(m[1]) <= 9 then
        amount := replace(m[1], ',', '.')::numeric * case when m[2] is not null then 1000 else 1 end;
        -- faixas ("500 a 1500"): vale o maior valor citado
        select greatest(amount, coalesce(max(replace(x[1], ',', '.')::numeric * case when x[2] is not null then 1000 else 1 end), 0)) into amount
          from regexp_matches(replace(t, '.', ''), '([0-9]{1,9}(?:,[0-9]+)?)\s*(mil|k)?', 'g') x;
        if amount >= 50 then
          v := case when amount <= 500 then 'up_to_500' when amount <= 1500 then '500_1500' when amount <= 3000 then '1500_3000'
                    when amount <= 5000 then '3000_5000' else 'over_5000' end;
        end if;
      end if;
    end if;
    if v not in ('up_to_500','500_1500','1500_3000','3000_5000','over_5000','unknown') then return null; end if;
  elsif p_step = 'frequency' then
    v := case when r like 'freq:%' then substr(r, 6)
      when n between 1 and 5 then (array['weekly','biweekly','monthly','occasional','starting'])[n]
      when t ~ 'quinz|15' then 'biweekly' when t ~ 'seman|diari|todo dia' then 'weekly' when t ~ '\mmes\M|mensal' then 'monthly'
      when t ~ 'eventual|as vezes|de vez em quando|raramente' then 'occasional' when t ~ 'comec|abrir|abrindo' then 'starting' end;
    if v not in ('weekly','biweekly','monthly','occasional','starting') then return null; end if;
  elsif p_step in ('name', 'business') then
    if length(raw) not between 2 and 120 or raw !~ '[[:alpha:]]' or t ~ '^(sim|nao|oi|ola|ok|bom dia|boa tarde|boa noite)$' then return null; end if;
    return jsonb_build_object('value', raw);
  end if;
  if v is null then return null; end if;
  return jsonb_build_object('value', v);
end $$;

-- ---------- internas ----------
create or replace function public._wa_settings(p_store uuid) returns public.whatsapp_settings
language plpgsql security definer set search_path = public as $$
declare v public.whatsapp_settings;
begin
  insert into public.whatsapp_settings(store_id) values (p_store) on conflict (store_id) do nothing;
  select * into v from public.whatsapp_settings where store_id = p_store;
  return v;
end $$;

create or replace function public._wa_queue(c public.whatsapp_conversations, p_body text, p_payload jsonb default null, p_author uuid default null)
returns void language sql security definer set search_path = public as $$
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, payload, author_id, status)
  values (c.store_id, c.id, 'out', p_body, p_payload, p_author, case when c.is_test then 'test' else 'queued' end)
$$;

create or replace function public._wa_ask(c public.whatsapp_conversations, p_prefix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(c.store_id); q jsonb; v_body text;
begin
  q := public._wa_question(c.step, s.company_name, s.privacy_policy_url);
  if q is null then return; end if;
  v_body := concat_ws(E'\n\n', p_prefix, q->>'body');
  perform public._wa_queue(c, v_body, case when q ? 'options' then q - 'body' end);
end $$;

create or replace function public._wa_notify_admins(c public.whatsapp_conversations, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if c.is_test then return; end if;
  perform public._notify(c.store_id, m.user_id, 'whatsapp', p_title, p_body, '/whatsapp?conversa=' || c.id)
     from public.store_members m where m.store_id = c.store_id and m.active and m.role::text = 'admin';
end $$;

create or replace function public._wa_covered(p_areas text[], p_city text, p_state text) returns boolean
language sql immutable set search_path = public as $$
  select cardinality(p_areas) = 0 or p_city is null or exists (
    select 1 from unnest(p_areas) a
     where case when position('/' in a) > 0
       then public._wa_norm(split_part(a, '/', 1)) = public._wa_norm(p_city)
            and (p_state is null or upper(trim(split_part(a, '/', 2))) = p_state)
       else (p_state is not null and upper(trim(a)) = p_state) or public._wa_norm(a) = public._wa_norm(p_city) end)
$$;

-- Cria ou completa o lead da conversa. Nunca sobrescreve informação já preenchida no CRM.
create or replace function public._wa_sync_lead(p_conv uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings; v_wa text; v_id uuid; v_new boolean := false; v_e164 text;
  v_name text; v_business text; v_city text; v_state text; v_segment text; v_products text[];
  v_no_name constant text := 'Contato do WhatsApp'; v_no_business constant text := 'Não informado';
begin
  select * into c from public.whatsapp_conversations where id = p_conv;
  s := public._wa_settings(c.store_id);
  -- o telefone vem da conversa; digitado só quando a Meta não o envia
  v_wa := public._wa_national(coalesce(c.phone, c.answers->'phone'->>'value'));
  v_e164 := '+' || coalesce(c.phone, '55' || v_wa);
  if v_wa is null then return; end if;   -- sem telefone brasileiro: fica só na conversa

  v_id := c.lead_id;
  if v_id is null and c.customer_id is null then
    perform pg_advisory_xact_lock(hashtextextended('lead:' || c.store_id::text, 0));
    select id into v_id from public.b2b_leads
     where store_id = c.store_id and is_test = c.is_test and public._wa_national(whatsapp) = v_wa
     order by (status not in ('won', 'lost')) desc, created_at desc limit 1;
    if v_id is null then
      -- já é cliente da loja: não vira lead de novo
      if not c.is_test then
        select id into c.customer_id from public.customers
         where store_id = c.store_id and (public._wa_national(phone_mobile) = v_wa or public._wa_national(phone_landline) = v_wa)
         order by active desc, created_at limit 1;
        if c.customer_id is not null then
          update public.whatsapp_conversations set customer_id = c.customer_id where id = c.id;
          perform public._wa_notify_admins(c, 'Cliente falou no WhatsApp', coalesce(c.profile_name, v_wa));
          return;
        end if;
      end if;
      insert into public.b2b_leads(store_id, origin, contact_name, business_name, whatsapp, source, campaign,
                                   qualification_status, phone_e164, whatsapp_contact_id, is_test)
      values (c.store_id, 'whatsapp', v_no_name, v_no_business, v_wa, c.source,
              nullif(left(concat_ws(' · ', c.referral->>'headline', c.referral->>'source_id'), 200), ''),
              c.qualification_status, v_e164, coalesce(c.bsuid, c.wa_id), c.is_test)
      returning id into v_id;
      v_new := true;
    end if;
    update public.whatsapp_conversations set lead_id = v_id where id = c.id;
    if not v_new then
      insert into public.commercial_activities(store_id, lead_id, kind, note)
      values (c.store_id, v_id, 'note', 'Contato pelo WhatsApp (' ||
        case c.source when 'meta_ads' then 'anúncio da Meta' when 'referral' then 'indicação de publicação' else 'orgânico' end || ').');
    end if;
  end if;
  if v_id is null then return; end if;

  v_name := c.answers->'name'->>'value';
  if length(v_name) < 3 then v_name := v_name || ' (WhatsApp)'; end if;
  if v_name = 'unknown' or c.answers->'name' ? 'skipped' then v_name := null; end if;
  v_business := case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end;
  v_city := case when c.answers->'city' ? 'skipped' then null else c.answers->'city'->>'value' end;
  v_state := c.answers->'city'->>'state';
  v_segment := case when c.answers->'segment' ? 'skipped' then null else c.answers->'segment'->>'value' end;
  if c.answers->'products' is not null and not c.answers->'products' ? 'skipped' then
    v_products := array(select jsonb_array_elements_text(c.answers->'products'->'value'));
  end if;

  update public.b2b_leads set
    contact_name = case when contact_name = v_no_name then coalesce(v_name, contact_name) else contact_name end,
    business_name = case when business_name = v_no_business then coalesce(v_business, business_name) else business_name end,
    segment = coalesce(segment, v_segment),
    city = coalesce(city, v_city),
    state = coalesce(state, v_state),
    interested_products = coalesce(v_products, interested_products),
    monthly_purchase_range = coalesce(c.answers->'volume'->>'value', monthly_purchase_range),
    purchase_frequency = coalesce(c.answers->'frequency'->>'value', purchase_frequency),
    has_business = coalesce(has_business, case when c.answers->'frequency'->>'value' = 'starting' then 'planning' end),
    qualification_status = c.qualification_status,
    phone_e164 = coalesce(phone_e164, v_e164),
    whatsapp_contact_id = coalesce(whatsapp_contact_id, c.bsuid, c.wa_id),
    out_of_coverage = not public._wa_covered(s.coverage_areas, coalesce(city, v_city), coalesce(state, v_state)),
    consent_at = coalesce(consent_at, c.consent_at),
    consent_version = coalesce(consent_version, c.privacy_notice_version)
  where id = v_id;
end $$;

create or replace function public._wa_handoff(p_conv uuid, p_reason text, p_message text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  update public.whatsapp_conversations
     set mode = 'human', qualification_status = 'needs_human', handoff_reason = p_reason, invalid_count = 0, opted_out_at = null
   where id = p_conv returning * into c;
  perform public._wa_queue(c, p_message);
  perform public._wa_sync_lead(p_conv);
  perform public._wa_notify_admins(c, 'WhatsApp: atendimento humano', coalesce(c.answers->'name'->>'value', c.profile_name, c.wa_id) || ' · ' || p_reason);
end $$;

-- Processa uma mensagem recebida. Repetições (mesmo id) não têm efeito.
create or replace function public._wa_process(
  p_store uuid, p_test boolean, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text, p_profile text, p_referral jsonb, p_sent_at timestamptz, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; s public.whatsapp_settings := public._wa_settings(p_store);
  v_phone text := nullif(regexp_replace(coalesce(p_wa_id, ''), '\D', '', 'g'), '');
  v_bsuid text := nullif(trim(coalesce(p_user_id, '')), '');
  v_wa text;
  v_text text := left(coalesce(p_text, ''), 1000);
  t text; v_new boolean := false; v_prev timestamptz; v_parsed jsonb; v_next text; v_qualified boolean;
  v_steps constant text[] := array['consent','phone','segment','city','products','volume','frequency','name','business','done'];
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait constant text := 'Certo! Vou chamar alguém da nossa equipe para continuar o atendimento por aqui.';
begin
  if v_phone !~ '^[0-9]{8,15}$' then v_phone := null; end if;
  v_wa := coalesce(v_phone, v_bsuid);
  if v_wa is null or v_wa !~ '^([0-9]{8,15}|[A-Z]{2}\.[A-Za-z0-9.]{1,150})$' or coalesce(p_message_id, '') = '' or length(p_message_id) > 200 then
    raise exception 'Mensagem inválida.' using errcode = '22023';
  end if;
  -- serializa por contato: duas entregas simultâneas não criam duas conversas nem pulam etapas
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || coalesce(case when left(v_phone, 2) = '55' then public._wa_national(v_phone) end, v_wa) || ':' || p_test::text, 0));
  if exists (select 1 from public.whatsapp_messages where wa_message_id = p_message_id) then
    return jsonb_build_object('duplicate', true, 'conversation_id',
      (select conversation_id from public.whatsapp_messages where wa_message_id = p_message_id));
  end if;

  select * into c from public.whatsapp_conversations
   where store_id = p_store and is_test = p_test and (bsuid = v_bsuid or wa_id = v_wa or public._wa_same_phone(phone, v_phone))
   order by (bsuid is not distinct from v_bsuid) desc limit 1 for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, is_test, wa_id, bsuid, phone, profile_name, source, referral, first_event_id)
    values (p_store, p_test, v_wa, v_bsuid, v_phone, left(p_profile, 120),
            case when p_referral is null then 'organic' when p_referral->>'source_type' = 'ad' then 'meta_ads' else 'referral' end,
            p_referral, p_message_id)
    returning * into c;
    v_new := true;
  end if;
  v_prev := c.last_inbound_at;

  insert into public.whatsapp_messages(store_id, conversation_id, direction, wa_message_id, body, payload, status)
  values (p_store, c.id, 'in', p_message_id, case when p_type in ('text', 'interactive', 'button') then v_text else '[' || left(coalesce(p_type, 'anexo'), 30) || ']' end,
          case when p_referral is not null then jsonb_build_object('referral', p_referral) end, 'received');
  update public.whatsapp_conversations set last_inbound_at = greatest(last_inbound_at, coalesce(p_sent_at, now())), updated_at = now(),
         profile_name = coalesce(left(p_profile, 120), profile_name), bsuid = coalesce(bsuid, v_bsuid), phone = coalesce(v_phone, phone) where id = c.id returning * into c;

  -- desligado, mensagem antiga (fora da janela de 24h) ou enxurrada: só registra
  if (not p_test and not s.enabled) or coalesce(p_sent_at, now()) < now() - interval '24 hours'
     or (select count(*) from public.whatsapp_messages where conversation_id = c.id and direction = 'in' and created_at > clock_timestamp() - interval '1 minute') > 20 then
    return jsonb_build_object('duplicate', false, 'conversation_id', c.id, 'ignored', true);
  end if;

  t := public._wa_norm(v_text);
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'name', 'business')
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Pronto, não enviaremos mais mensagens. Se quiser voltar, responda "começar".');
      if c.lead_id is not null then
        perform public._wa_sync_lead(c.id);
        insert into public.commercial_activities(store_id, lead_id, kind, note)
        values (c.store_id, c.lead_id, 'note', 'Pediu para parar de receber mensagens no WhatsApp.');
      end if;
    end if;
  elsif v_human then
    if c.mode <> 'human' then perform public._wa_handoff(c.id, 'pediu atendimento', v_wait); end if;
  elsif c.opted_out_at is not null then
    if t ~ '^(comecar|voltar)$' then
      update public.whatsapp_conversations set opted_out_at = null, step = case when step = 'declined' then 'consent' else step end,
             qualification_status = case when step = 'done' then qualification_status else 'in_progress' end where id = c.id returning * into c;
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta! Se precisar, responda "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo. Vou chamar alguém da nossa equipe para falar com você.');
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já recebemos suas informações. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = 'consent', answers = '{}', invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Que bom te ver de novo! Vamos continuar de onde paramos.');
    perform public._wa_sync_lead(c.id);
  else
    if p_type in ('text', 'interactive', 'button') then
      -- um botão de uma pergunta anterior não responde a atual
      if coalesce(p_reply_id, '') = '' or split_part(p_reply_id, ':', 1) =
         (case c.step when 'consent' then 'consent' when 'segment' then 'seg' when 'volume' then 'vol' when 'frequency' then 'freq' end)
         or p_reply_id = 'help:continue' then
        v_parsed := public._wa_parse(c.step, v_text, p_reply_id);
      end if;
    end if;

    if p_reply_id = 'help:continue' then
      update public.whatsapp_conversations set invalid_count = 0 where id = c.id returning * into c;
      perform public._wa_ask(c);
    elsif v_parsed is null then
      update public.whatsapp_conversations set invalid_count = invalid_count + 1 where id = c.id returning * into c;
      if c.invalid_count = 1 then
        perform public._wa_ask(c, case when p_type in ('text', 'interactive', 'button') then 'Não entendi. Pode responder de novo?'
                                       else 'Por aqui só consigo ler texto.' end);
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set step = case when phone is null then 'phone' else 'segment' end, invalid_count = 0, consent_at = now(),
               privacy_notice_version = s.privacy_notice_version, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas! Se mudar de ideia, responda "começar". Para falar com alguém, responda "atendente".');
      end if;
    else
      v_next := v_steps[array_position(v_steps, c.step) + 1];
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = v_next, invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Obrigado! Recebemos suas informações. Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.');
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

-- Conversas paradas no meio do questionário passam a "incompleto".
create or replace function public._wa_sweep(p_store uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(p_store);
begin
  with stale as (
    update public.whatsapp_conversations set qualification_status = 'incomplete'
     where store_id = p_store and mode = 'bot' and qualification_status = 'in_progress' and step not in ('done', 'declined')
       and last_inbound_at < now() - make_interval(hours => s.session_timeout_hours)
    returning lead_id)
  update public.b2b_leads set qualification_status = 'incomplete'
   where id in (select lead_id from stale) and qualification_status = 'in_progress';
end $$;

-- ---------- Edge Functions (service_role) ----------
create or replace function public._wa_store(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  -- sem WHATSAPP_STORE_ID, vale a loja que já recebe os leads do site
  select id into v from public.stores where case when p_store is null then receives_site_leads else id = p_store end;
  if v is null then raise exception 'Loja da integração não encontrada.' using errcode = 'P0002'; end if;
  return v;
end $$;

create or replace function public.wa_ingest(
  p_store uuid, p_wa_id text, p_message_id text, p_type text, p_text text,
  p_reply_id text default null, p_profile text default null, p_referral jsonb default null, p_sent_at timestamptz default null,
  p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store);
begin
  perform public._wa_settings(v_store);
  update public.whatsapp_settings set last_webhook_at = now() where store_id = v_store;
  return public._wa_process(v_store, false, p_wa_id, p_message_id, p_type, p_text, p_reply_id, p_profile, p_referral, p_sent_at, p_user_id);
end $$;

-- Pega a fila de uma conversa (uma vez só), respeitando opt-out e a janela de 24h da Meta.
create or replace function public.wa_claim_outbox(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v jsonb;
begin
  select * into c from public.whatsapp_conversations where id = p_conversation for update;
  if not found or c.is_test then return '[]'::jsonb; end if;
  update public.whatsapp_messages set status = 'failed', error = 'Fora da janela de 24 horas.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is null
     and (c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours');
  update public.whatsapp_messages set status = 'failed', error = 'O contato pediu para não receber mensagens.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is not null and c.opted_out_at is not null;
  with claimed as (
    update public.whatsapp_messages set status = 'sending', attempts = attempts + 1, updated_at = now()
     where conversation_id = c.id and status = 'queued'
    returning id, body, payload, template)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'to', c.phone, 'recipient', c.bsuid, 'body', body, 'payload', payload, 'template', template) order by id), '[]'::jsonb)
    into v from claimed;
  return v;
end $$;

create or replace function public.wa_mark_sent(p_message bigint, p_ok boolean, p_wa_message_id text default null,
  p_error text default null, p_retry boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  update public.whatsapp_messages
     set status = case when p_ok then 'sent' when p_retry and attempts < 3 then 'queued' else 'failed' end,
         wa_message_id = coalesce(p_wa_message_id, wa_message_id), error = left(p_error, 300), updated_at = now()
   where id = p_message and status = 'sending' returning store_id into v_store;
  if v_store is null then return; end if;
  if p_ok then
    update public.whatsapp_settings set last_success_at = clock_timestamp() where store_id = v_store;
  else
    update public.whatsapp_settings set last_error_at = clock_timestamp(), last_error = left(p_error, 300) where store_id = v_store;
  end if;
end $$;

-- Avisos de entrega da Meta.
create or replace function public.wa_mark_status(p_wa_message_id text, p_status text, p_error text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid;
begin
  if p_status not in ('sent', 'delivered', 'read', 'failed') then return; end if;
  update public.whatsapp_messages set status = p_status, error = left(p_error, 300), updated_at = now()
   where wa_message_id = p_wa_message_id and direction = 'out'
     and array_position(array['sending','sent','delivered','read','failed'], p_status)
         > array_position(array['sending','sent','delivered','read','failed'], status)
  returning store_id into v_store;
  if v_store is not null and p_status = 'failed' then
    update public.whatsapp_settings set last_error_at = clock_timestamp(), last_error = left(p_error, 300) where store_id = v_store;
  end if;
end $$;

create or replace function public.wa_record_check(p_store uuid, p_ok boolean, p_detail text)
returns void language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store);
begin
  perform public._wa_settings(v_store);
  update public.whatsapp_settings set last_check_at = clock_timestamp(), last_check_ok = p_ok, last_check_detail = left(p_detail, 500),
         last_success_at = case when p_ok then clock_timestamp() else last_success_at end,
         last_error_at = case when p_ok then last_error_at else clock_timestamp() end,
         last_error = case when p_ok then last_error else left(p_detail, 300) end
   where store_id = v_store;
end $$;

-- ---------- administrador ----------
create or replace function public.wa_store(p_store uuid default null) returns uuid
language sql stable security definer set search_path = public as $$ select public._wa_store(p_store) $$;

create or replace function public._wa_require_conv(p_store uuid, p_id uuid) returns public.whatsapp_conversations
language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  perform public._require_role(p_store, true);
  select * into c from public.whatsapp_conversations where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Conversa não encontrada.' using errcode = 'P0002'; end if;
  return c;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text;
begin
  perform public._require_role(p_store, true);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', to_jsonb(s),
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;

create or replace function public.admin_wa_conversation(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  return jsonb_build_object('conversation', to_jsonb(c),
    'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false),
    'assigned_name', (select full_name from public.profiles where id = c.assigned_to),
    'representative_name', (select name from public.representatives where id = public._wa_rep(c.lead_id, c.customer_id)),
    'messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'store_id' - 'conversation_id' order by m.id), '[]'::jsonb)
                   from (select m.*, p.full_name as author_name from public.whatsapp_messages m
                          left join public.profiles p on p.id = m.author_id
                         where m.conversation_id = c.id order by m.id desc limit 300) m));
end $$;

create or replace function public.admin_wa_save_settings(p_store uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_enabled boolean; v_url text := nullif(trim(coalesce(p_data->>'privacy_policy_url', '')), '');
begin
  perform public._require_role(p_store, true);
  perform public._wa_settings(p_store);
  v_enabled := coalesce((p_data->>'enabled')::boolean, false);
  if v_enabled and v_url is null then
    raise exception 'Informe o link da política de privacidade antes de ligar as respostas automáticas.' using errcode = '22023';
  end if;
  begin
    update public.whatsapp_settings set enabled = v_enabled,
      company_name = trim(coalesce(p_data->>'company_name', company_name)),
      privacy_policy_url = v_url,
      privacy_notice_version = trim(coalesce(nullif(p_data->>'privacy_notice_version', ''), privacy_notice_version)),
      coverage_areas = array(select trim(x) from jsonb_array_elements_text(coalesce(p_data->'coverage_areas', '[]'::jsonb)) x
                              where length(trim(x)) between 2 and 90 limit 100),
      session_timeout_hours = coalesce((p_data->>'session_timeout_hours')::int, session_timeout_hours),
      updated_at = now()
     where store_id = p_store;
  exception when check_violation then
    raise exception 'Revise a configuração: o link deve começar com https:// e o prazo ficar entre 1 e 168 horas.' using errcode = '22023';
  end;
  perform public._audit(p_store, 'whatsapp_settings', 'whatsapp_settings', p_store, jsonb_build_object('enabled', v_enabled));
end $$;

create or replace function public.admin_wa_take(p_store uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  update public.whatsapp_conversations set mode = 'human', assigned_to = auth.uid(), updated_at = now(),
         handoff_reason = coalesce(handoff_reason, 'assumido pela equipe') where id = c.id;
  if c.lead_id is not null then
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
    values (p_store, c.lead_id, auth.uid(), 'note', 'Assumiu o atendimento no WhatsApp.');
  end if;
end $$;

-- Volta ao bot: retoma a pergunta pendente, se a janela de 24h permitir.
create or replace function public.admin_wa_release(p_store uuid, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  if c.mode <> 'human' then return; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  update public.whatsapp_conversations set mode = 'bot', assigned_to = null, handoff_reason = null, invalid_count = 0, updated_at = now(),
         qualification_status = case
           when step = 'done' then case when finished_at is not null and exists (
             select 1 where not coalesce(answers->'business' ? 'skipped', true) and not coalesce(answers->'city' ? 'skipped', true)
               and not coalesce(answers->'products' ? 'skipped', true)
               and (coalesce(answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(answers->'frequency'->>'value', 'unknown') <> 'unknown'))
             then 'qualified' else 'incomplete' end
           when step = 'declined' then 'incomplete' else 'in_progress' end
   where id = c.id returning * into c;
  if c.lead_id is not null then
    update public.b2b_leads set qualification_status = c.qualification_status where id = c.lead_id;
    insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
    values (p_store, c.lead_id, auth.uid(), 'note', 'Devolveu o atendimento ao bot.');
  end if;
  if c.step not in ('done', 'declined') and c.last_inbound_at > now() - interval '24 hours' then
    perform public._wa_ask(c, 'Vamos continuar?');
  end if;
end $$;

create or replace function public.admin_wa_send(p_store uuid, p_id uuid, p_text text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  if length(trim(coalesce(p_text, ''))) not between 1 and 1000 then
    raise exception 'Escreva uma mensagem com até 1000 caracteres.' using errcode = '22023';
  end if;
  if c.mode <> 'human' then raise exception 'Assuma o atendimento antes de responder.' using errcode = 'P0001'; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours' then
    raise exception 'Passaram 24 horas desde a última mensagem do contato. A Meta só permite responder com um modelo aprovado.' using errcode = 'P0001';
  end if;
  perform public._wa_queue(c, trim(p_text), null, auth.uid());
  update public.whatsapp_conversations set updated_at = now() where id = c.id;
end $$;

-- Simulador: mesmo motor, marcado como teste; nada é enviado.
create or replace function public.admin_wa_simulate(p_store uuid, p_phone text, p_text text,
  p_reply_id text default null, p_from_ad boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone);
begin
  perform public._require_role(p_store, true);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  return public._wa_process(p_store, true, '55' || v_wa, 'test-' || gen_random_uuid(),
    case when p_reply_id is null then 'text' else 'interactive' end, p_text, p_reply_id, 'Teste',
    case when p_from_ad then jsonb_build_object('source_type', 'ad', 'source_id', 'anuncio-teste', 'headline', 'Anúncio de teste') end, now());
end $$;

create or replace function public.admin_wa_clear_tests(p_store uuid)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform public._require_role(p_store, true);
  delete from public.commercial_activities where lead_id in (select id from public.b2b_leads where store_id = p_store and is_test);
  delete from public.whatsapp_conversations where store_id = p_store and is_test;
  delete from public.b2b_leads where store_id = p_store and is_test;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------- conversas iniciadas pela equipe ----------
create or replace function public.wa_save_templates(p_store uuid, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare v_store uuid := public._wa_store(p_store); v_n int;
begin
  delete from public.whatsapp_templates where store_id = v_store;
  insert into public.whatsapp_templates(store_id, name, language, category, body, header, footer, variables, supported)
  select v_store, x->>'name', x->>'language', x->>'category', x->>'body', x->>'header', x->>'footer',
         coalesce(x->'variables', '[]'::jsonb), coalesce((x->>'supported')::boolean, false)
    from jsonb_array_elements(p_items) x
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_wa_templates(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'store_id' order by t.name, t.language), '[]'::jsonb)
            from public.whatsapp_templates t where t.store_id = p_store);
end $$;

-- O que já existe para este telefone: lead, cliente e conversa.
create or replace function public.admin_wa_lookup(p_store uuid, p_phone text, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone); l public.b2b_leads; cu public.customers; c public.whatsapp_conversations;
begin
  perform public._require_role(p_store, true);
  if v_wa is null then return jsonb_build_object('valid', false); end if;
  if p_lead is not null then select * into l from public.b2b_leads where id = p_lead and store_id = p_store and not is_test;
  else select * into l from public.b2b_leads where store_id = p_store and not is_test and public._wa_national(whatsapp) = v_wa
        order by (status not in ('won', 'lost')) desc, created_at desc limit 1; end if;
  if p_customer is not null then select * into cu from public.customers where id = p_customer and store_id = p_store;
  else select * into cu from public.customers where store_id = p_store
         and (id = l.customer_id or public._wa_national(phone_mobile) = v_wa or public._wa_national(phone_landline) = v_wa)
        order by (id is not distinct from l.customer_id) desc, active desc, created_at limit 1; end if;
  select * into c from public.whatsapp_conversations
   where store_id = p_store and not is_test and public._wa_same_phone(phone, '55' || v_wa) order by updated_at desc limit 1;
  return jsonb_build_object('valid', true,
    'lead', case when l.id is not null then jsonb_build_object('id', l.id, 'contact_name', l.contact_name, 'business_name', l.business_name) end,
    'customer', case when cu.id is not null then jsonb_build_object('id', cu.id, 'code', cu.code, 'name', cu.name, 'contact_name', cu.contact_name) end,
    'conversation', case when c.id is not null then jsonb_build_object('id', c.id, 'opted_out', c.opted_out_at is not null,
      'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false)) end,
    'representative_name', (select name from public.representatives where id = public._wa_rep(coalesce(c.lead_id, l.id), coalesce(c.customer_id, cu.id))));
end $$;

/* Abre (ou reaproveita) a conversa e, se pedido, enfileira um modelo aprovado.
   p_data: phone, name, company, representative_id, lead_id, customer_id,
           template {name, language, values: {"body": [...], "header": [...]}}, opt_in, request_id */
create or replace function public.admin_wa_start(p_store uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_wa text := public._wa_national(p_data->>'phone');
  v_look jsonb; c public.whatsapp_conversations; t public.whatsapp_templates;
  v_lead uuid; v_customer uuid; v_rep uuid := nullif(p_data->>'representative_id', '')::uuid;
  v_req uuid := nullif(p_data->>'request_id', '')::uuid;
  v_name text := trim(coalesce(p_data->>'name', ''));
  v_tpl jsonb := nullif(p_data->'template', 'null'::jsonb);
  v_var jsonb; v_value text; v_params jsonb; v_components jsonb := '[]'::jsonb;
  v_body text; v_header text; v_i int; v_created boolean := false; v_comp text;
begin
  perform public._require_role(p_store, true);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || v_wa || ':false', 0));
  if v_req is not null and exists (select 1 from public.whatsapp_messages where request_id = v_req and store_id = p_store) then
    return jsonb_build_object('conversation_id', (select conversation_id from public.whatsapp_messages where request_id = v_req), 'duplicate', true);
  end if;

  v_look := public.admin_wa_lookup(p_store, v_wa, nullif(p_data->>'lead_id', '')::uuid, nullif(p_data->>'customer_id', '')::uuid);
  v_lead := (v_look->'lead'->>'id')::uuid;
  v_customer := (v_look->'customer'->>'id')::uuid;
  if v_lead is null and v_customer is null then
    if v_rep is not null and not public._rep_assignable(p_store, v_rep) then
      raise exception 'Representante inválido ou inativo.' using errcode = '22023';
    end if;
    v_lead := public._save_lead(p_store, null, jsonb_build_object('contact_name', v_name, 'whatsapp', v_wa,
      'business_name', coalesce(nullif(trim(p_data->>'company'), ''), 'Não informado')), v_rep, 'admin');
    update public.b2b_leads set source = 'manual', phone_e164 = '+55' || v_wa where id = v_lead;
    v_created := true;
  end if;

  select * into c from public.whatsapp_conversations where id = (v_look->'conversation'->>'id')::uuid for update;
  if not found then
    insert into public.whatsapp_conversations(store_id, wa_id, phone, profile_name, lead_id, customer_id, source,
                                              mode, qualification_status, assigned_to)
    values (p_store, '55' || v_wa, '55' || v_wa, nullif(left(v_name, 120), ''), v_lead, v_customer, 'manual',
            'human', 'needs_human', auth.uid())
    returning * into c;
  else
    update public.whatsapp_conversations set lead_id = coalesce(lead_id, v_lead), customer_id = coalesce(customer_id, v_customer),
           updated_at = now() where id = c.id returning * into c;
  end if;

  if v_tpl is not null then
    if c.opted_out_at is not null then
      raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001';
    end if;
    if not coalesce((p_data->>'opt_in')::boolean, false) then
      raise exception 'Confirme que o contato autorizou receber mensagens pelo WhatsApp.' using errcode = '22023';
    end if;
    select * into t from public.whatsapp_templates
     where store_id = p_store and name = v_tpl->>'name' and language = v_tpl->>'language' and supported;
    if not found then raise exception 'Modelo não aprovado ou não disponível. Atualize a lista.' using errcode = 'P0001'; end if;

    v_body := t.body; v_header := t.header;
    foreach v_comp in array array['header', 'body'] loop
      v_params := '[]'::jsonb; v_i := 0;
      for v_var in select x from jsonb_array_elements(t.variables) x where x->>'component' = v_comp loop
        v_value := trim(coalesce(v_tpl->'values'->v_comp->>v_i, ''));
        if length(v_value) not between 1 and 500 or v_value ~ '[\n\r\t]' then
          raise exception 'Preencha todos os campos do modelo, em uma linha e com até 500 caracteres.' using errcode = '22023';
        end if;
        v_params := v_params || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_value)
          || case when v_var->>'key' ~ '^[0-9]+$' then '{}'::jsonb else jsonb_build_object('parameter_name', v_var->>'key') end);
        if v_comp = 'body' then v_body := replace(v_body, '{{' || (v_var->>'key') || '}}', v_value);
        else v_header := replace(v_header, '{{' || (v_var->>'key') || '}}', v_value); end if;
        v_i := v_i + 1;
      end loop;
      if v_i > 0 then v_components := v_components || jsonb_build_array(jsonb_build_object('type', v_comp, 'parameters', v_params)); end if;
    end loop;

    insert into public.whatsapp_messages(store_id, conversation_id, direction, body, author_id, status, request_id, template)
    values (p_store, c.id, 'out', concat_ws(E'\n\n', v_header, v_body, t.footer), auth.uid(), 'queued', v_req,
            jsonb_build_object('name', t.name, 'language', t.language, 'components', v_components));
    -- quem inicia o contato cuida dele: o bot não responde no lugar
    update public.whatsapp_conversations set mode = 'human', assigned_to = auth.uid(), opt_in_at = now(), opt_in_by = auth.uid(),
           handoff_reason = coalesce(handoff_reason, 'contato iniciado pela equipe') where id = c.id;
    if c.lead_id is not null then
      insert into public.commercial_activities(store_id, lead_id, user_id, kind, note)
      values (p_store, c.lead_id, auth.uid(), 'note', 'Iniciou contato pelo WhatsApp (modelo ' || t.name || ').');
    end if;
  end if;
  return jsonb_build_object('conversation_id', c.id, 'created_contact', v_created);
end $$;

-- ---------- permissões ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
            where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_wa\_%' or p.proname like 'wa\_%' or p.proname like 'admin\_wa\_%' or p.proname in ('tg_b2b_leads_test_guard', 'tg_wa_message_rep', 'tg_wa_conversation_linked'))
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'admin\_wa\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname like 'wa\_%' then execute format('grant execute on function %s to service_role', f.sig); end if;
  end loop;
end $$;

-- Indicadores comerciais ignoram os leads do simulador.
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
     where l.store_id = p_store and not l.is_test and (p_rep is null or l.representative_id = p_rep)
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
