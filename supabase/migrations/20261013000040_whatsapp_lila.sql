-- WhatsApp: a assistente passa a se chamar Lila, pergunta o nome antes de tudo e conversa de forma mais pessoal.

-- Próxima pergunta ainda sem resposta (serve também para conversas começadas na ordem antiga).
create or replace function public._wa_next_step(p_answers jsonb, p_consented boolean, p_phone text) returns text language sql immutable as $$
  select case
    when not p_answers ? 'name' then case when p_consented or p_answers = '{}'::jsonb then 'name' else 'consent' end
    when not p_consented then 'consent'
    when p_phone is null and not p_answers ? 'phone' then 'phone'
    else coalesce((select s from unnest(array['segment','city','products','volume','frequency','business']) with ordinality u(s, o)
                    where not p_answers ? s order by o limit 1), 'done')
  end
$$;

drop function public._wa_question(text, text, text);
create or replace function public._wa_question(p_step text, p_company text, p_policy text, p_name text default null, p_consented boolean default false)
returns jsonb language sql immutable as $$
  select case p_step
    when 'name' then jsonb_build_object('body', case when p_consented then 'Antes de continuar, como você se chama?'
      else 'Oi! Eu sou a Lila, assistente virtual da ' || p_company || ' 😊' || E'\n\n' || 'Para começar, como você se chama?' end)
    when 'consent' then jsonb_build_object(
      'body', 'Prazer' || coalesce(', ' || p_name, '') || '! A ' || p_company || ' distribui alimentos congelados para empresas. '
        || 'Posso te fazer algumas perguntas rápidas para indicar as melhores opções?' || E'\n\n'
        || 'Uso suas respostas e seu telefone só para o atendimento comercial.'
        || coalesce(' Política de privacidade: ' || p_policy, '') || E'\n'
        || 'Se quiser falar com alguém da equipe, é só escrever "atendente". Para não receber mais mensagens, escreva "parar".',
      'options', public._wa_opts('consent:yes', 'Sim, pode', 'consent:human', 'Falar com alguém'))
    when 'phone' then jsonb_build_object('body', 'Qual é o seu telefone com DDD' || coalesce(', ' || p_name, '') || '? Assim a equipe consegue falar com você.')
    when 'segment' then jsonb_build_object('body', 'Que bom' || coalesce(', ' || p_name, '') || '! Qual é o tipo do seu estabelecimento?', 'button', 'Ver opções',
      'options', public._wa_opts('seg:restaurante', 'Restaurante', 'seg:acaiteria', 'Açaiteria', 'seg:lanchonete', 'Lanchonete',
        'seg:cafeteria', 'Cafeteria', 'seg:mercado', 'Mercado/mercearia', 'seg:distribuidor', 'Distribuidor/revendedor', 'seg:outro', 'Outro'))
    when 'city' then jsonb_build_object('body', 'E em qual cidade e estado vocês ficam? Ex.: Santo André/SP')
    when 'products' then jsonb_build_object('body', coalesce(p_name || ', quais', 'Quais') || ' produtos te interessam? Responda com os números, separados por vírgula (ex.: 1,3):' || E'\n'
        || '1. Açaí e sorvetes' || E'\n' || '2. Batatas congeladas' || E'\n' || '3. Coxinhas e salgados' || E'\n'
        || '4. Polpas de frutas' || E'\n' || '5. Outros congelados' || E'\n' || '6. Ainda estou conhecendo o catálogo')
    when 'volume' then jsonb_build_object('body', 'Quanto você costuma comprar por mês, mais ou menos?', 'button', 'Ver faixas',
      'options', public._wa_opts('vol:up_to_500', 'Até R$ 500', 'vol:500_1500', 'R$ 500–1.500', 'vol:1500_3000', 'R$ 1.500–3.000',
        'vol:3000_5000', 'R$ 3.000–5.000', 'vol:over_5000', 'Acima de R$ 5.000', 'vol:unknown', 'Ainda não sei'))
    when 'frequency' then jsonb_build_object('body', 'E de quanto em quanto tempo você compra?', 'button', 'Ver opções',
      'options', public._wa_opts('freq:weekly', 'Toda semana', 'freq:biweekly', 'A cada 15 dias', 'freq:monthly', 'Uma vez por mês',
        'freq:occasional', 'Compra eventual', 'freq:starting', 'Começando o negócio'))
    when 'business' then jsonb_build_object('body', 'Para fechar' || coalesce(', ' || p_name, '') || ': qual é o nome do seu estabelecimento?')
  end
$$;

create or replace function public._wa_ask(c public.whatsapp_conversations, p_prefix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings := public._wa_settings(c.store_id); q jsonb; v_body text; v_name text := public._wa_first_name(c.answers);
begin
  q := public._wa_question(c.step, s.company_name, s.privacy_policy_url, v_name, c.consent_at is not null);
  if q is null then return; end if;
  v_body := q->>'body';
  v_body := concat_ws(E'\n\n', p_prefix, v_body);
  perform public._wa_queue(c, v_body, case when q ? 'options' then q - 'body' end);
end $$;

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
  v_wait := 'Claro' || v_name || '! Vou chamar alguém da equipe para continuar com você por aqui.';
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
          || ' vai analisar seu perfil e entrar em contato.');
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

alter table public.whatsapp_conversations alter column step set default 'name';
-- quem ainda não recebeu nada do bot começa pelo nome
update public.whatsapp_conversations c set step = 'name'
 where step = 'consent' and answers = '{}'::jsonb
   and not exists (select 1 from public.whatsapp_messages m where m.conversation_id = c.id and m.direction = 'out' and m.author_id is null and m.template is null);

revoke all on function public._wa_next_step(jsonb, boolean, text), public._wa_question(text, text, text, text, boolean) from public, anon, authenticated;
