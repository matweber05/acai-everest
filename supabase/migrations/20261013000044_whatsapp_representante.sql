-- =====================================================================
-- Representante atende pelo WhatsApp do CRM, só a própria carteira.
-- As funções admin_wa_* de conversa passam a aceitar o dono do contato;
-- conexão, catálogo, automação, simulador e sincronização continuam só do administrador.
-- =====================================================================
create or replace function public._wa_rep(p_lead uuid, p_customer uuid) returns uuid
language sql stable security definer set search_path = public as $$
  -- quem é cliente segue o dono da carteira (mesmo que o lead antigo aponte para outra pessoa)
  select case when cu.id is not null then cu.representative_id
              else (select representative_id from public.b2b_leads where id = p_lead) end
    from (select coalesce(p_customer, (select customer_id from public.b2b_leads where id = p_lead)) as cid) x
    left join public.customers cu on cu.id = x.cid
$$;

-- Quem está olhando: nulo = administrador (vê tudo); id = representante (só a própria carteira). Outros: erro.
create or replace function public._wa_scope(p_store uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
begin
  if public.is_store_admin(p_store) then return null; end if;
  if exists (select 1 from public.store_members where store_id = p_store and user_id = auth.uid() and active and role::text = 'representative') then
    return public._rep_id(p_store);
  end if;
  perform public._require_role(p_store, true);
  return null;
end $$;

create or replace function public._wa_require_conv(p_store uuid, p_id uuid) returns public.whatsapp_conversations
language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v_rep uuid := public._wa_scope(p_store);
begin
  select * into c from public.whatsapp_conversations where id = p_id and store_id = p_store for update;
  if not found or (v_rep is not null and (c.is_test or public._wa_rep(c.lead_id, c.customer_id) is distinct from v_rep)) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  return c;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text; v_rep uuid;
begin
  v_rep := public._wa_scope(p_store);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', case when v_rep is null then to_jsonb(s) else jsonb_build_object('enabled', s.enabled) end,
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'last_direction', (select direction from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store
         and (v_rep is null or (not c.is_test and public._wa_rep(c.lead_id, c.customer_id) = v_rep))
       order by c.updated_at desc limit 500) q));
end $$;

create or replace function public.admin_wa_lookup(p_store uuid, p_phone text, p_lead uuid default null, p_customer uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_wa text := public._wa_national(p_phone); l public.b2b_leads; cu public.customers; c public.whatsapp_conversations; v_rep uuid;
begin
  v_rep := public._wa_scope(p_store);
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
  -- representante: só o próprio contato, com o telefone dele, e nunca a conversa de outra pessoa
  if v_rep is not null and (
       (l.id is null and cu.id is null)
    or public._wa_rep(l.id, cu.id) is distinct from v_rep
    or not (v_wa = coalesce(public._wa_national(l.whatsapp), '') or v_wa = coalesce(public._wa_national(cu.phone_mobile), '')
            or v_wa = coalesce(public._wa_national(cu.phone_landline), ''))
    or (c.id is not null and (c.lead_id is not null or c.customer_id is not null) and public._wa_rep(c.lead_id, c.customer_id) is distinct from v_rep)
  ) then
    return jsonb_build_object('valid', true, 'denied', true);
  end if;
  return jsonb_build_object('valid', true,
    'lead', case when l.id is not null then jsonb_build_object('id', l.id, 'contact_name', l.contact_name, 'business_name', l.business_name) end,
    'customer', case when cu.id is not null then jsonb_build_object('id', cu.id, 'code', cu.code, 'name', cu.name, 'contact_name', cu.contact_name) end,
    'conversation', case when c.id is not null then jsonb_build_object('id', c.id, 'opted_out', c.opted_out_at is not null,
      'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false)) end,
    'representative_name', (select name from public.representatives where id = public._wa_rep(coalesce(c.lead_id, l.id), coalesce(c.customer_id, cu.id))));
end $$;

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
  v_body text; v_header text; v_i int; v_created boolean := false; v_comp text; v_scope uuid;
begin
  v_scope := public._wa_scope(p_store);
  if v_wa is null then raise exception 'Informe um telefone válido com DDD.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('wa:' || p_store::text || ':' || v_wa || ':false', 0));
  if v_req is not null and exists (select 1 from public.whatsapp_messages where request_id = v_req and store_id = p_store) then
    return jsonb_build_object('conversation_id', (select conversation_id from public.whatsapp_messages where request_id = v_req), 'duplicate', true);
  end if;

  v_look := public.admin_wa_lookup(p_store, v_wa, nullif(p_data->>'lead_id', '')::uuid, nullif(p_data->>'customer_id', '')::uuid);
  if v_scope is not null and coalesce((v_look->>'denied')::boolean, false) then
    raise exception 'Só dá para conversar com contatos da sua carteira.' using errcode = '42501';
  end if;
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

create or replace function public._wa_notify_admins(c public.whatsapp_conversations, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if c.is_test then return; end if;
  -- administradores e o representante dono do contato
  perform public._notify(c.store_id, x.user_id, 'whatsapp', p_title, p_body, '/whatsapp?conversa=' || c.id)
     from (select m.user_id from public.store_members m where m.store_id = c.store_id and m.active and m.role::text = 'admin'
           union
           select r.user_id from public.representatives r join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id and m.active
            where r.id = public._wa_rep(c.lead_id, c.customer_id)) x;
end $$;

-- Modelos aprovados, para quem inicia conversa (administrador ou representante).
create or replace function public.wa_templates(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._wa_scope(p_store);
  return (select coalesce(jsonb_agg(to_jsonb(t) - 'store_id' order by t.name, t.language), '[]'::jsonb)
            from public.whatsapp_templates t where t.store_id = p_store);
end $$;

-- Anexos do representante: os das conversas dele e, só para ler, o catálogo da loja.
create or replace function public._wa_rep_object(p_name text, p_write boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare parts text[] := storage.foldername(p_name); v_rep uuid;
begin
  select r.id into v_rep from public.representatives r
    join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id
   where r.store_id::text = parts[1] and r.user_id = auth.uid() and m.active and m.role::text = 'representative';
  if v_rep is null then return false; end if;
  if parts[2] = 'catalogo' then return not p_write; end if;
  return exists (select 1 from public.whatsapp_conversations c where c.id::text = parts[2] and c.store_id::text = parts[1]
                  and not c.is_test and public._wa_rep(c.lead_id, c.customer_id) = v_rep);
end $$;
create policy whatsapp_media_rep_read on storage.objects for select to authenticated
  using (bucket_id = 'whatsapp-media' and public._wa_rep_object(name, false));
create policy whatsapp_media_rep_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'whatsapp-media' and public._wa_rep_object(name, true));

revoke all on function public._wa_scope(uuid) from public, anon, authenticated;
revoke all on function public.wa_templates(uuid), public._wa_rep_object(text, boolean) from public, anon;
grant execute on function public.wa_templates(uuid), public._wa_rep_object(text, boolean) to authenticated;
