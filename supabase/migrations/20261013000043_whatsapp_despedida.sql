-- WhatsApp: a Lila se despede antes de passar para a equipe.

-- Última frase antes de passar para a equipe. Quem já é cliente não recebe.
create or replace function public._wa_closing(p_conv uuid) returns text language sql stable security definer set search_path = public as $$
  select case when customer_id is null then E'\n\nE não vejo a hora de você virar nosso cliente! 💜' else '' end
    from public.whatsapp_conversations where id = p_conv
$$;
revoke all on function public._wa_closing(uuid) from public, anon, authenticated;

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
  v_name text;   -- primeiro nome, já precedido de vírgula
  v_human boolean; v_stop boolean; v_angry boolean;
  v_wait text;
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
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_wait := 'Claro' || v_name || '! Vou chamar alguém da equipe para continuar com você por aqui.' || public._wa_closing(c.id);
  v_stop := t ~ '^(parar|pare|quero parar|parar mensagens|nao quero mais mensagens|nao quero receber mensagens)$';
  v_human := coalesce(p_reply_id, '') in ('consent:human', 'help:human')
    or t ~ '^((eu )?(quero|preciso|prefiro|posso|gostaria de|queria) )?((falar|conversar) (com )?)?((um|uma|o|a) )?(atendente|humano|alguem|uma pessoa|pessoa)( humano)?( por favor| pfv| pf)?$';
  v_angry := c.step not in ('phone', 'city', 'business') and (c.step <> 'name' or v_new)
    and t ~ '\m(merda|porra|caralho|pqp|lixo|ridiculo|absurdo|pessimo|palhacada|que saco|nao aguento|idiota)\M';

  if v_stop then
    if c.opted_out_at is null then
      update public.whatsapp_conversations set opted_out_at = now(), mode = 'bot',
             qualification_status = case when qualification_status = 'qualified' then 'qualified' else 'incomplete' end
       where id = c.id returning * into c;
      perform public._wa_queue(c, 'Tudo bem' || v_name || ', não vou mais te enviar mensagens. Se quiser voltar, é só responder "começar".');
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
      if c.step = 'done' then perform public._wa_queue(c, 'Que bom ter você de volta' || v_name || '! Se precisar, é só escrever "atendente".');
      else perform public._wa_ask(c); end if;
    end if;
  elsif c.mode = 'human' then
    if v_prev is null or v_prev < now() - interval '30 minutes' then
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif v_angry then
    perform public._wa_handoff(c.id, 'cliente insatisfeito', 'Sinto muito pelo incômodo' || v_name || '. Vou chamar alguém da nossa equipe para falar com você.');
  -- veio do site: já está qualificado, a resposta só escolhe o produto e chama o vendedor
  elsif c.step = 'lp' then
    perform public._wa_lp_reply(c.id, v_text);
  -- contato novo, ou que escreveu enquanto o bot estava desligado: começa pela saudação
  elsif v_new or not exists (select 1 from public.whatsapp_messages
                              where conversation_id = c.id and direction = 'out' and author_id is null and template is null) then
    perform public._wa_ask(c);
  elsif c.step = 'done' then
    if not c.after_done_notice then
      update public.whatsapp_conversations set after_done_notice = true where id = c.id returning * into c;
      perform public._wa_queue(c, 'Já anotei suas informações' || v_name || '. Se quiser falar com alguém agora, responda "atendente".');
      perform public._wa_notify_admins(c, 'WhatsApp: nova mensagem', coalesce(c.profile_name, c.wa_id));
    end if;
  elsif c.step = 'declined' then
    if t ~ '^(comecar|voltar)$' or (public._wa_parse('consent', v_text, p_reply_id)->>'value') = 'true' then
      update public.whatsapp_conversations set step = 'consent', qualification_status = 'in_progress' where id = c.id returning * into c;
      perform public._wa_ask(c);
    end if;
  elsif v_prev < now() - interval '7 days' then
    update public.whatsapp_conversations set step = case when answers ? 'name' then 'consent' else 'name' end,
           answers = case when answers ? 'name' then jsonb_build_object('name', answers->'name') else '{}'::jsonb end, invalid_count = 0, qualification_status = 'in_progress'
     where id = c.id returning * into c;
    perform public._wa_ask(c);
  elsif v_prev < now() - make_interval(hours => s.session_timeout_hours) and coalesce(p_reply_id, '') = '' then
    update public.whatsapp_conversations set qualification_status = 'in_progress', invalid_count = 0 where id = c.id returning * into c;
    perform public._wa_ask(c, 'Oi de novo' || v_name || '! Vamos continuar de onde paramos?');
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
        if p_type not in ('text', 'interactive', 'button') then perform public._wa_ask(c, 'Desculpa' || v_name || ', por aqui só consigo ler texto.');
        elsif c.step = 'name' then perform public._wa_queue(c, 'Desculpa, não peguei seu nome. Como posso te chamar?');
        else perform public._wa_ask(c, 'Desculpa' || v_name || ', não entendi. Pode responder de novo?'); end if;
      elsif c.invalid_count = 2 then
        perform public._wa_queue(c, 'Se preferir, posso chamar alguém da equipe.',
          jsonb_build_object('options', public._wa_opts('help:human', 'Falar com alguém', 'help:continue', 'Continuar')));
      else
        perform public._wa_handoff(c.id, 'resposta fora do fluxo', v_wait);
      end if;
    elsif c.step = 'consent' then
      if (v_parsed->>'value')::boolean then
        update public.whatsapp_conversations set consent_at = now(), privacy_notice_version = s.privacy_notice_version,
               step = public._wa_next_step(answers, true, phone), invalid_count = 0, qualification_status = 'in_progress' where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_ask(c);
      else
        update public.whatsapp_conversations set step = 'declined', qualification_status = 'incomplete' where id = c.id returning * into c;
        perform public._wa_queue(c, 'Sem problemas' || v_name || '! Se mudar de ideia, responda "começar". Para falar com alguém, escreva "atendente".');
      end if;
    else
      update public.whatsapp_conversations
         set answers = answers || jsonb_build_object(c.step, v_parsed || jsonb_build_object('raw', v_text, 'at', now())),
             step = public._wa_next_step(answers || jsonb_build_object(c.step, v_parsed), consent_at is not null, phone),
             invalid_count = 0, qualification_status = 'in_progress'
       where id = c.id returning * into c;
      v_next := c.step;
      if v_next = 'done' then
        -- qualificado: estabelecimento, cidade, produtos e faixa ou frequência de compra
        v_qualified := not coalesce(c.answers->'business' ? 'skipped', true) and not coalesce(c.answers->'city' ? 'skipped', true)
          and not coalesce(c.answers->'products' ? 'skipped', true)
          and (coalesce(c.answers->'volume'->>'value', 'unknown') <> 'unknown' or coalesce(c.answers->'frequency'->>'value', 'unknown') <> 'unknown');
        update public.whatsapp_conversations set finished_at = now(),
               qualification_status = case when v_qualified then 'qualified' else 'incomplete' end where id = c.id returning * into c;
        perform public._wa_sync_lead(c.id);
        perform public._wa_queue(c, 'Prontinho' || coalesce(', ' || public._wa_first_name(c.answers), '') || '! Obrigada pelas respostas 💜 Nossa equipe comercial da ' || s.company_name
          || ' vai analisar seu perfil e entrar em contato.' || public._wa_closing(c.id));
        perform public._wa_notify_admins(c, case when v_qualified then 'Novo lead qualificado no WhatsApp' else 'Novo lead no WhatsApp' end,
          coalesce(c.answers->'business'->>'value', c.profile_name, c.wa_id));
      else
        -- antes do aceite não se cria lead
        if c.consent_at is not null or c.lead_id is not null then perform public._wa_sync_lead(c.id); end if;
        perform public._wa_ask(c);
      end if;
    end if;
  end if;
  return jsonb_build_object('duplicate', false, 'conversation_id', c.id);
end $$;

create or replace function public._wa_lp_reply(p_conv uuid, p_text text) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.whatsapp_conversations; l public.b2b_leads; s public.whatsapp_settings; t text := public._wa_norm(p_text);
  v_items jsonb; v_name text; v_msg text; v_choice text;
begin
  select * into c from public.whatsapp_conversations where id = p_conv;
  s := public._wa_settings(c.store_id);
  select * into l from public.b2b_leads where id = c.lead_id;
  v_items := case t when 'acai e sorvetes' then '["acai_sorvetes"]' when 'batatas e salgados' then '["batatas","salgados"]'
    when 'polpas de frutas' then '["polpas"]' when 'quero ver tudo' then '["acai_sorvetes","batatas","salgados","polpas","outros"]' end;
  v_items := coalesce(v_items, public._wa_parse('products', p_text, null)->'value');
  v_name := coalesce(', ' || public._wa_first_name(c.answers), '');
  v_choice := case when v_items is not null then 'Ótima escolha' else 'Obrigada' end || v_name || '! ';
  if s.catalog_path is null then
    v_msg := v_choice || 'Um consultor vai te chamar por aqui para enviar o catálogo e combinar os detalhes.';
  else
    v_msg := v_choice || 'Segue o nosso catálogo'
      || case when v_items is not null and v_items <> '["acai_sorvetes"]'::jsonb then ' de açaí e cupuaçu. Um consultor vai te chamar por aqui para falar dos outros produtos, quantidades e entrega.'
              else '. Um consultor vai te chamar por aqui para combinar quantidades e entrega.' end;
  end if;
  v_msg := v_msg || public._wa_closing(c.id);
  update public.whatsapp_conversations set step = 'done', mode = 'human', handoff_reason = 'lead do site', finished_at = now(), after_done_notice = true,
         answers = case when v_items is null then answers else answers || jsonb_build_object('products', jsonb_build_object('value', v_items)) end
   where id = c.id returning * into c;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, media, status)
  values (c.store_id, c.id, 'out', v_msg,
    case when s.catalog_path is not null then jsonb_build_object('kind', 'document', 'path', s.catalog_path, 'mime', 'application/pdf',
      'filename', coalesce(s.catalog_name, 'Catálogo.pdf'), 'size', s.catalog_size, 'voice', false, 'caption', v_msg) end,
    case when c.is_test then 'test' else 'queued' end);
  perform public._wa_sync_lead(c.id);
  -- resumo para quem vai atender
  perform public._wa_notify_admins(c, 'Lead do site respondeu no WhatsApp', concat_ws(' · ', l.business_name,
    nullif(concat_ws('/', l.city, l.state), ''), 'interesse: ' || left(p_text, 80)));
end $$;
