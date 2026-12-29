-- Volta a ser só do administrador.
drop policy if exists whatsapp_media_rep_read on storage.objects;
drop policy if exists whatsapp_media_rep_insert on storage.objects;
create or replace function public._wa_rep(p_lead uuid, p_customer uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce((select representative_id from public.b2b_leads where id = p_lead),
                  (select representative_id from public.customers where id = p_customer))
$$;

create or replace function public._wa_require_conv(p_store uuid, p_id uuid) returns public.whatsapp_conversations
language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  perform public._require_role(p_store, true);
  select * into c from public.whatsapp_conversations where id = p_id and store_id = p_store for update;
  if not found then raise exception 'Conversa não encontrada.' using errcode = 'P0002'; end if;
  return c;
end $$;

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

create or replace function public._wa_notify_admins(c public.whatsapp_conversations, p_title text, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if c.is_test then return; end if;
  perform public._notify(c.store_id, m.user_id, 'whatsapp', p_title, p_body, '/whatsapp?conversa=' || c.id)
     from public.store_members m where m.store_id = c.store_id and m.active and m.role::text = 'admin';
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
          'last_direction', (select direction from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;

drop function if exists public.wa_templates(uuid), public._wa_rep_object(text, boolean), public._wa_scope(uuid);
