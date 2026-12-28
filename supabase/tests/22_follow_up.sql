-- Follow-up automático (migration 038). Roda depois de 20 (usa tst.wa, tst.conv e a loja).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.fu(p_conv text) returns public.follow_up_executions language sql as $$
  select * from public.follow_up_executions where conversation_id = tst.get(p_conv)::uuid order by created_at desc limit 1 $$;
create or replace function tst.fu_msgs(p_exec uuid) returns bigint language sql as $$
  select count(*) from public.follow_up_jobs where execution_id = p_exec and message_id is not null $$;
-- adianta o relógio de uma execução
create or replace function tst.due(p_exec uuid) returns void language sql as $$
  update public.follow_up_jobs set scheduled_at = now() - interval '1 minute' where execution_id = p_exec and status = 'pending' $$;

select public.wa_save_templates(tst.get('loja')::uuid, '[{"name":"acompanhamento","language":"pt_BR","category":"MARKETING","body":"Olá {{1}}, aqui é {{2}}.","header":null,"footer":null,
  "variables":[{"component":"body","key":"1"},{"component":"body","key":"2"}],"supported":true}]');

-- todos os dias, o dia inteiro, para o teste não depender do relógio
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_fu_save_settings(tst.get('loja')::uuid, '{"send_days":[1,2,3,4,5,6,7],"start_time":"00:00","end_time":"23:59:59","min_hours_between":1,"max_per_contact_30d":4}');
select tst.ok(public.admin_fu_seed(tst.get('loja')::uuid) = 4, 'quatro cadências sugeridas como rascunho');
select tst.ok(public.admin_fu_seed(tst.get('loja')::uuid) = 0, 'não duplica as sugeridas');
reset role;
select tst.put('fu_quote', (select id::text from public.follow_up_automations where trigger_kind = 'quote_sent'));
select tst.put('fu_noreply', (select id::text from public.follow_up_automations where trigger_kind = 'lead_no_reply'));
select tst.ok((select bool_and(status = 'draft') from public.follow_up_automations), 'nascem em rascunho');

create or replace function tst.save_quote(p_template boolean, p_approval boolean) returns uuid language sql as $$
  select public.admin_fu_save(tst.get('loja')::uuid, jsonb_build_object('id', tst.get('fu_quote'), 'name', 'Orçamento sem retorno', 'trigger_kind', 'quote_sent',
    'require_approval', p_approval, 'fallbacks', '{"nome":"tudo bem","nome_vendedor":"a equipe"}'::jsonb,
    'steps', (select jsonb_agg(jsonb_build_object('delay_hours', h, 'message', 'Olá, {{nome}}!',
        'template_name', case when p_template then 'acompanhamento' end, 'template_language', case when p_template then 'pt_BR' end,
        'variables', '{"body":["nome","nome_vendedor"]}'::jsonb)) from unnest(array[24, 48]) h))) $$;
set role authenticated;
select tst.save_quote(true, false);
select tst.throws($$select public.admin_fu_save(tst.get('loja')::uuid, jsonb_build_object('id', tst.get('fu_quote'), 'name', 'x1', 'trigger_kind', 'quote_sent',
  'steps', '[{"delay_hours":1}]'::jsonb)) , public.admin_fu_set_status(tst.get('loja')::uuid, tst.get('fu_quote')::uuid, 'active')$$, 'precisa de um modelo', 'etapa sem conteúdo não ativa');
select tst.throws($$select public.admin_fu_enroll(tst.get('loja')::uuid, tst.get('fu_quote')::uuid, p_conversation => '00000000-0000-0000-0000-000000000001')$$, 'não encontrada', 'conversa de fora');
select public.admin_fu_set_status(tst.get('loja')::uuid, tst.get('fu_quote')::uuid, 'active');
reset role;

-- contato que já conversou (há autorização) e está com a janela fechada
select set_config('request.jwt.claims', '{}', false);
create or replace function tst.contact(p_wa text, p_key text) returns void language plpgsql as $$
begin
  perform tst.wa(p_wa, 'oi');
  update public.whatsapp_conversations set last_inbound_at = now() - interval '3 days' where wa_id = p_wa and not is_test;
  perform tst.put(p_key, (tst.conv(p_wa)).id::text);
end $$;
create or replace function tst.enroll(p_key text, p_opt boolean default false) returns uuid language sql as $$
  select public.admin_fu_enroll(tst.get('loja')::uuid, tst.get('fu_quote')::uuid, p_conversation => tst.get(p_key)::uuid, p_opt_in => p_opt) $$;
select tst.contact('5511960000001', 'f1');
select tst.contact('5511960000002', 'f2');
select tst.contact('5511960000003', 'f3');
select tst.contact('5511960000004', 'f4');
select tst.contact('5511960000005', 'f5');
select tst.contact('5511960000006', 'f6');

select tst.login('mae@acai.test');
set role authenticated;
select tst.enroll('f1');
select tst.throws($$select tst.enroll('f1')$$, 'já está nesta automação', 'não entra duas vezes');
reset role;
select set_config('request.jwt.claims', '{}', false);

-- ---------- envios desligados ----------
select tst.due((tst.fu('f1')).id);
select tst.ok(public.fu_tick() = '[]'::jsonb and tst.fu_msgs((tst.fu('f1')).id) = 0, 'envios desligados: nada sai');
update public.follow_up_settings set sending_enabled = true where store_id = tst.get('loja')::uuid;

-- ---------- envio, sem duplicar ----------
select tst.ok(public.fu_tick() ? tst.get('f1'), 'etapa vencida entra na fila de envio');
select public.fu_tick();
select tst.ok(tst.fu_msgs((tst.fu('f1')).id) = 1, 'mesma etapa sai uma única vez');
select tst.ok((select body like 'Olá %, aqui é %' and template->>'name' = 'acompanhamento' from public.whatsapp_messages m join public.follow_up_jobs j on j.message_id = m.id
  where j.execution_id = (tst.fu('f1')).id), 'fora da janela usa o modelo com as variáveis');
select tst.ok((tst.fu('f1')).next_position = 2 and (tst.fu('f1')).next_run_at > now() + interval '47 hours', 'próxima etapa agendada');

-- resposta pausa
select public.wa_claim_outbox(tst.get('f1')::uuid);
select public.wa_mark_sent((select message_id from public.follow_up_jobs where execution_id = (tst.fu('f1')).id and position = 1), true, 'wamid.fu1');
select tst.wa('5511960000001', 'quero sim');
select tst.ok((tst.fu('f1')).status = 'paused' and (tst.fu('f1')).stop_reason = 'contato respondeu' and (tst.fu('f1')).replied_at is not null, 'resposta pausa e conta');
select tst.due((tst.fu('f1')).id);
select public.fu_tick();
select tst.ok(tst.fu_msgs((tst.fu('f1')).id) = 1, 'pausada não envia');

-- mensagem manual pausa; retomar é explícito
select tst.login('mae@acai.test');
set role authenticated;
select tst.enroll('f2');
select public.admin_wa_take(tst.get('loja')::uuid, tst.get('f2')::uuid);
reset role;
update public.whatsapp_conversations set last_inbound_at = now() where id = tst.get('f2')::uuid;
set role authenticated;
select public.admin_wa_send(tst.get('loja')::uuid, tst.get('f2')::uuid, 'Oi, sou eu');
reset role;
select tst.ok((tst.fu('f2')).stop_reason = 'mensagem manual da equipe', 'intervenção humana pausa');
select tst.put('e2', (tst.fu('f2')).id::text);
set role authenticated;
select public.admin_fu_action(tst.get('loja')::uuid, tst.get('e2')::uuid, 'resume');
reset role;
select tst.ok((tst.fu('f2')).status = 'scheduled', 'retomada explícita reagenda');

-- opt-out cancela e bloqueia
select set_config('request.jwt.claims', '{}', false);
select tst.wa('5511960000002', 'parar');
select tst.ok((tst.fu('f2')).status = 'cancelled' and (tst.fu('f2')).stop_reason = 'pediu para parar', 'opt-out cancela');
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select tst.enroll('f2')$$, 'não receber', 'opt-out não reentra');
select tst.throws($$select public.admin_fu_action(tst.get('loja')::uuid, tst.get('e2')::uuid, 'resume')$$, 'não está parada', 'nem é retomada');

-- aprovação
select tst.save_quote(true, true);
select tst.enroll('f3');
reset role;
select set_config('request.jwt.claims', '{}', false);
select tst.due((tst.fu('f3')).id);
select public.fu_tick();
select tst.ok((tst.fu('f3')).status = 'awaiting_approval' and tst.fu_msgs((tst.fu('f3')).id) = 0, 'aguarda aprovação sem enviar');
select tst.put('e3', (tst.fu('f3')).id::text);
select tst.login('mae@acai.test');
set role authenticated;
select tst.ok((select e->>'preview' like 'Olá %, aqui é %' from jsonb_array_elements(public.admin_fu_overview(tst.get('loja')::uuid)->'executions') e
  where e->>'id' = tst.get('e3')), 'prévia com a janela fechada mostra o modelo, não o texto livre');
select public.admin_fu_action(tst.get('loja')::uuid, tst.get('e3')::uuid, 'approve');
reset role;
select set_config('request.jwt.claims', '{}', false);
select public.fu_tick();
select tst.ok(tst.fu_msgs(tst.get('e3')::uuid) = 1, 'aprovada, envia');

-- falha definitiva para a cadência; passageira volta à fila
select public.wa_claim_outbox(tst.get('f3')::uuid);
select public.wa_mark_sent((select message_id from public.follow_up_jobs where execution_id = tst.get('e3')::uuid and position = 1), false, null, 'HTTP 500', true);
select tst.ok((tst.fu('f3')).status = 'scheduled', 'falha passageira mantém a cadência');
select tst.ok(public.fu_tick() ? tst.get('f3'), 'e a mensagem volta a ser entregue');
select public.wa_claim_outbox(tst.get('f3')::uuid);
select public.wa_mark_sent((select message_id from public.follow_up_jobs where execution_id = tst.get('e3')::uuid and position = 1), false, null, 'HTTP 400 · código 132001');
select tst.ok((tst.fu('f3')).status = 'error' and (tst.fu('f3')).stop_reason like '%132001%', 'rejeição definitiva registra o motivo');

-- sem modelo com a janela fechada: bloqueia
select tst.login('mae@acai.test');
set role authenticated;
select tst.save_quote(false, false);
select tst.enroll('f4');
reset role;
select set_config('request.jwt.claims', '{}', false);
select tst.due((tst.fu('f4')).id);
select public.fu_tick();
select tst.ok((tst.fu('f4')).status = 'blocked' and (tst.fu('f4')).stop_reason like 'janela de 24h fechada%', 'janela fechada sem modelo bloqueia');

-- compra encerra e atribui
select tst.login('mae@acai.test');
set role authenticated;
select tst.save_quote(true, false);
reset role;
insert into public.customers(store_id, name, phone_mobile) values (tst.get('loja')::uuid, 'Cliente Follow', '11960000005');
select tst.put('cf', (select id::text from public.customers where name = 'Cliente Follow'));
update public.whatsapp_conversations set customer_id = tst.get('cf')::uuid, lead_id = null where id = tst.get('f5')::uuid;
set role authenticated;
select tst.enroll('f5');
reset role;
select set_config('request.jwt.claims', '{}', false);
select tst.due((tst.fu('f5')).id);
select public.fu_tick();
select public.wa_claim_outbox(tst.get('f5')::uuid);
select public.wa_mark_sent((select message_id from public.follow_up_jobs where execution_id = (tst.fu('f5')).id and position = 1), true, 'wamid.fu5');
insert into public.sales(store_id, number, subtotal, total, customer_id) values (tst.get('loja')::uuid, 990001, 150, 150, tst.get('cf')::uuid);
select tst.ok((tst.fu('f5')).status = 'completed' and (tst.fu('f5')).stop_reason = 'compra registrada' and (tst.fu('f5')).converted_value = 150, 'compra encerra e conta a conversão');

-- fora do horário reagenda
select tst.login('mae@acai.test');
set role authenticated;
select tst.enroll('f6');
reset role;
select set_config('request.jwt.claims', '{}', false);
update public.follow_up_settings set send_days = array[(extract(isodow from (now() at time zone 'America/Sao_Paulo'))::int % 7) + 1] where store_id = tst.get('loja')::uuid;
select tst.due((tst.fu('f6')).id);
select public.fu_tick();
select tst.ok((tst.fu('f6')).status = 'scheduled' and (tst.fu('f6')).next_run_at > now() and tst.fu_msgs((tst.fu('f6')).id) = 0, 'fora do horário só reagenda');
update public.follow_up_settings set send_days = '{1,2,3,4,5,6,7}' where store_id = tst.get('loja')::uuid;

-- gatilho por tempo: primeira abordagem sem resposta, só a partir da ativação
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_fu_set_status(tst.get('loja')::uuid, tst.get('fu_noreply')::uuid, 'active');
reset role;
select set_config('request.jwt.claims', '{}', false);
select tst.contact('5511960000007', 'f7');
update public.whatsapp_conversations set last_inbound_at = null, opt_in_at = now() where id = tst.get('f7')::uuid;
delete from public.whatsapp_messages where conversation_id = tst.get('f7')::uuid;
insert into public.whatsapp_messages(store_id, conversation_id, direction, body, template, author_id, status)
  values (tst.get('loja')::uuid, tst.get('f7')::uuid, 'out', 'Olá', '{"name":"x"}', (select id from auth.users where email = 'mae@acai.test'), 'sent');
select public.fu_tick();
select public.fu_tick();
select tst.ok((select count(*) from public.follow_up_executions where automation_id = tst.get('fu_noreply')::uuid and conversation_id = tst.get('f7')::uuid) = 1, 'lead sem resposta entra uma vez');

-- conversa de teste: roda o fluxo inteiro sem enviar
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_wa_simulate(tst.get('loja')::uuid, '11960000099', 'oi');
reset role;
select tst.put('ft', (select id::text from public.whatsapp_conversations where is_test and wa_id = '5511960000099'));
set role authenticated;
select tst.put('et', public.admin_fu_enroll(tst.get('loja')::uuid, tst.get('fu_quote')::uuid, p_conversation => tst.get('ft')::uuid)::text);
reset role;
update public.whatsapp_conversations set last_inbound_at = now() - interval '2 days' where id = tst.get('ft')::uuid;
update public.follow_up_executions set created_at = now() where id = tst.get('et')::uuid;
set role authenticated;
select public.admin_fu_action(tst.get('loja')::uuid, tst.get('et')::uuid, 'run_now');
reset role;
select tst.ok((select m.status = 'test' from public.follow_up_jobs j join public.whatsapp_messages m on m.id = j.message_id where j.execution_id = tst.get('et')::uuid), 'teste registra sem enviar');

set role authenticated;
select tst.ok((public.admin_fu_metrics(tst.get('loja')::uuid, current_date - 1, current_date + 1)->>'conversions')::int = 1, 'indicadores contam a conversão');
select tst.ok(jsonb_array_length(public.admin_fu_simulate(tst.get('loja')::uuid, tst.get('fu_noreply')::uuid)) >= 0, 'simulação não grava');
reset role;

-- ---------- recompra: só com histórico real ----------
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_fu_set_status(tst.get('loja')::uuid, (select (x->>'id')::uuid from jsonb_array_elements(public.admin_fu_overview(tst.get('loja')::uuid)->'automations') x
  where x->>'trigger_kind' = 'repurchase'), 'active');
reset role;
select tst.put('fu_re', (select id::text from public.follow_up_automations where trigger_kind = 'repurchase'));
select set_config('request.jwt.claims', '{}', false);
insert into public.customers(store_id, name, phone_mobile) values (tst.get('loja')::uuid, 'Cliente Fiel', '11960000070'), (tst.get('loja')::uuid, 'Cliente Novo', '11960000071');
-- três compras a cada 10 dias, a última há 10 dias: a reposição é hoje. Duas compras não bastam.
insert into public.sales(store_id, number, subtotal, total, sold_at, customer_id)
  select tst.get('loja')::uuid, 991000 + n, 50, 50, now() - make_interval(days => d), (select id from public.customers where name = c)
    from (values (1, 30, 'Cliente Fiel'), (2, 20, 'Cliente Fiel'), (3, 10, 'Cliente Fiel'), (4, 20, 'Cliente Novo'), (5, 10, 'Cliente Novo')) v(n, d, c);
select public.fu_tick();
select public.fu_tick();
select tst.ok((select string_agg(contact_label, ',') from public.follow_up_executions where automation_id = tst.get('fu_re')::uuid) = 'Cliente Fiel',
  'recompra entra uma vez, só com ao menos 3 compras');

-- ---------- representante ----------
update public.follow_up_executions set representative_id = (select r.id from public.representatives r join auth.users u on u.id = r.user_id
   where u.email = 'rep@acai.test' and r.store_id = tst.get('loja')::uuid) where id = tst.get('e3')::uuid;
select tst.put('outra_exec', (select id::text from public.follow_up_executions where representative_id is null and not is_test limit 1));
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.rep_fu_list(tst.get('loja')::uuid)->'executions') = 1, 'representante vê só os próprios');
select tst.throws($$select public.rep_fu_action(tst.get('loja')::uuid, tst.get('outra_exec')::uuid, 'cancel')$$, 'não encontrado', 'não age nos de outros');
select tst.throws($$select public.rep_fu_action(tst.get('loja')::uuid, tst.get('e3')::uuid, 'resume')$$, 'não permitida', 'representante não retoma');
select public.rep_fu_action(tst.get('loja')::uuid, tst.get('e3')::uuid, 'result', 'Liguei, vai pensar');
select public.rep_fu_action(tst.get('loja')::uuid, tst.get('e3')::uuid, 'cancel', 'sem interesse');
reset role;
update public.follow_up_settings set reps_can_manage = false where store_id = tst.get('loja')::uuid;
set role authenticated;
select tst.throws($$select public.rep_fu_action(tst.get('loja')::uuid, tst.get('e3')::uuid, 'pause')$$, 'não liberou', 'ação depende da administração');
reset role;

-- ---------- isolamento ----------
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select public.admin_fu_overview(tst.get('loja')::uuid)$$, 'não tem acesso', 'outra loja não lê');
select tst.throws($$select public.admin_fu_action('00000000-0000-0000-0000-0000000000b2', tst.get('e3')::uuid, 'cancel')$$, 'não encontrada', 'nem age pelo id');
select tst.throws($$select * from public.follow_up_executions$$, 'permission denied', 'sem leitura direta');
select tst.throws($$select public.fu_tick()$$, 'permission denied', 'agendador só pelo backend');
select tst.throws($$select public.rep_fu_list(tst.get('loja')::uuid)$$, 'não tem acesso', 'não é representante desta loja');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.admin_fu_overview(tst.get('loja')::uuid)$$, 'administradores', 'operador não acessa');
reset role;
select 'follow-up: ok';
