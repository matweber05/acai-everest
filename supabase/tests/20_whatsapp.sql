-- Pré-qualificação pelo WhatsApp (migration 036). Roda depois de 19 (usa o schema tst).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.put('loja', (select id::text from public.stores where receives_site_leads));

-- envia como a Edge Function; cada chamada tem um id novo, salvo se informado
create or replace function tst.wa(p_from text, p_text text, p_reply text default null, p_id text default null, p_referral jsonb default null)
returns jsonb language sql as $$
  select public.wa_ingest(null, p_from, coalesce(p_id, 'wamid.' || gen_random_uuid()), case when p_reply is null then 'text' else 'interactive' end,
    p_text, p_reply, 'Perfil ' || right(p_from, 4), p_referral, now()) $$;
create or replace function tst.conv(p_wa text) returns public.whatsapp_conversations language sql as $$
  select * from public.whatsapp_conversations where wa_id = p_wa and not is_test $$;
create or replace function tst.lead_of(p_wa text) returns public.b2b_leads language sql as $$
  select l.* from public.b2b_leads l join public.whatsapp_conversations c on c.lead_id = l.id where c.wa_id = p_wa and not c.is_test $$;
create or replace function tst.last_out(p_wa text) returns text language sql as $$
  select m.body from public.whatsapp_messages m join public.whatsapp_conversations c on c.id = m.conversation_id
   where c.wa_id = p_wa and m.direction = 'out' order by m.id desc limit 1 $$;
create or replace function tst.outs(p_wa text) returns bigint language sql as $$
  select count(*) from public.whatsapp_messages m join public.whatsapp_conversations c on c.id = m.conversation_id
   where c.wa_id = p_wa and m.direction = 'out' $$;

-- ---------- desligado ----------
select tst.wa('5511970000001', 'oi');
select tst.ok(tst.outs('5511970000001') = 0, 'desligado: registra e não responde');
select tst.ok((tst.lead_of('5511970000001')).id is null, 'desligado: não cria lead');

select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.admin_wa_save_settings(tst.get('loja')::uuid, '{"enabled":true}')$$, 'política de privacidade', 'não liga sem política');
select public.admin_wa_save_settings(tst.get('loja')::uuid,
  '{"enabled":true,"privacy_policy_url":"https://exemplo.test/privacidade","coverage_areas":["SP"]}');
reset role;
select set_config('request.jwt.claims', '{}', false);   -- o webhook não tem usuário logado

-- ---------- fluxo completo ----------
select tst.wa('5511970000002', 'Olá', null, 'wamid.a1',
  '{"source_type":"ad","source_id":"120210000","headline":"Congelados para o seu negócio"}');
select tst.ok(tst.last_out('5511970000002') like 'Oi! Eu sou a Lila, assistente virtual da SAVIA%como você se chama?', 'a Lila se apresenta e pergunta o nome');
select tst.wa('5511970000002', 'Ana Souza');
select tst.ok(tst.last_out('5511970000002') like 'Prazer, Ana!%https://exemplo.test/privacidade%', 'aviso e política, já pelo nome');
select tst.ok((tst.lead_of('5511970000002')).id is null, 'sem consentimento ainda não há lead');
select tst.wa('5511970000002', 'Sim, pode', 'consent:yes');
select tst.ok((tst.lead_of('5511970000002')).qualification_status = 'in_progress', 'lead em andamento após o aceite');
select tst.wa('5511970000002', 'Açaiteria', 'seg:acaiteria', 'wamid.a3');
select tst.ok((tst.wa('5511970000002', 'Açaiteria', 'seg:acaiteria', 'wamid.a3'))->>'duplicate' = 'true', 'evento repetido é reconhecido');
select tst.ok((tst.conv('5511970000002')).step = 'city', 'repetição não avança a etapa');
select tst.ok((select count(*) from public.whatsapp_messages where wa_message_id = 'wamid.a3') = 1, 'repetição não duplica mensagem');
select tst.wa('5511970000002', 'santo andré - sp');
select tst.wa('5511970000002', '1, 3 e 4');
select tst.wa('5511970000002', 'uns 2 mil');
select tst.wa('5511970000002', 'toda semana');
select tst.ok(tst.last_out('5511970000002') = 'Para fechar, Ana: qual é o nome do seu estabelecimento?', 'pergunta usa o primeiro nome');
select tst.wa('5511970000002', 'Açaí da Ana');
select tst.ok((select contact_name = 'Ana Souza' and business_name = 'Açaí da Ana' and segment = 'acaiteria' and city = 'Santo André' and state = 'SP'
  and interested_products = array['acai_sorvetes','salgados','polpas'] and monthly_purchase_range = '1500_3000' and purchase_frequency = 'weekly'
  and qualification_status = 'qualified' and status = 'new' and origin = 'whatsapp' and whatsapp = '11970000002'
  and phone_e164 = '+5511970000002' and source = 'meta_ads' and campaign like 'Congelados%120210000' and consent_at is not null
  and consent_version = 'v1' and not out_of_coverage from tst.lead_of('5511970000002')), 'lead completo, com respostas, origem e consentimento');
select tst.ok(true, 'fluxo do anúncio conferido');
select tst.wa('5511970000001', 'oi de novo');
select tst.ok(tst.last_out('5511970000001') like 'Oi! Eu sou a Lila%', 'quem escreveu com o bot desligado recebe a saudação');
select tst.ok((tst.conv('5511970000002')).referral->>'source_id' = '120210000', 'metadados do anúncio guardados');
select tst.ok(tst.last_out('5511970000002') like 'Prontinho, Ana! Obrigada pelas respostas 💜 Nossa equipe comercial da SAVIA%', 'mensagem final com o nome');
select tst.ok(tst.last_out('5511970000002') like '%não vejo a hora de você virar nosso cliente! 💜', 'despedida no fim do questionário');
select tst.ok((select count(*) from public.notifications where kind = 'whatsapp' and title like '%qualificado%') >= 1, 'admin é avisado');
select tst.wa('5511970000002', 'obrigada');
select tst.wa('5511970000002', 'ok');
select tst.ok(tst.outs('5511970000002') = 10, 'depois de concluir, avisa só uma vez');

-- ---------- orgânico, número sem o nono dígito e lead que já existe ----------
set role anon;
select public.submit_b2b_lead('Beto Rocha', '11987000003', 'beto@x.com', 'Mercado do Beto', null, 'mercado', 'Mauá', 'SP',
  'operating', 'unknown', null, true, 'v1');
reset role;
select tst.wa('551187000003', 'oi');          -- wa_id antigo, sem o 9
select tst.wa('551187000003', 'Beto');
select tst.wa('551187000003', 'sim');
select tst.ok((select count(*) from public.b2b_leads where public._wa_national(whatsapp) = '11987000003') = 1, 'não duplica lead do mesmo telefone');
select tst.wa('551187000003', 'restaurante');
select tst.ok((select segment = 'mercado' and business_name = 'Mercado do Beto' and origin = 'landing' and qualification_status = 'in_progress'
  from tst.lead_of('551187000003')), 'não sobrescreve o que o CRM já tinha');
select tst.ok((tst.conv('551187000003')).source = 'organic', 'sem referral é orgânico');

-- ---------- inválidas ----------
select tst.wa('5511970000004', 'oi');
select tst.wa('5511970000004', 'bom dia');
select tst.ok(tst.last_out('5511970000004') like 'Desculpa, não peguei seu nome%', 'cumprimento não vira nome');
select tst.wa('5511970000004', 'meu nome é carla');
select tst.ok((tst.lead_of('5511970000004')).id is null, 'informar o nome não cria lead antes do aceite');
select tst.wa('5511970000004', 'sim');
select tst.wa('5511970000004', 'xyz');
select tst.ok(tst.last_out('5511970000004') like 'Desculpa, Carla, não entendi%tipo do seu estabelecimento%', 'primeira inválida repete a pergunta');
select tst.wa('5511970000004', 'qwerty');
select tst.ok(tst.last_out('5511970000004') like 'Se preferir%', 'segunda oferece atendimento');
select tst.wa('5511970000004', 'Continuar', 'help:continue');
select tst.ok(tst.last_out('5511970000004') like '%Qual é o tipo%' and (tst.conv('5511970000004')).invalid_count = 0, 'pode continuar');
select tst.wa('5511970000004', 'a'), tst.wa('5511970000004', 'b'), tst.wa('5511970000004', 'c');
select tst.ok((tst.conv('5511970000004')).mode = 'human' and (tst.lead_of('5511970000004')).qualification_status = 'needs_human', 'terceira transfere para humano');

-- ---------- não sei, cobertura e incompleto ----------
select tst.wa('5521970000005', 'oi'), tst.wa('5521970000005', 'Jo'), tst.wa('5521970000005', 'sim');
select tst.wa('5521970000005', 'não sei');
select tst.wa('5521970000005', 'Niterói/RJ');
select tst.wa('5521970000005', 'pular'), tst.wa('5521970000005', 'não sei'), tst.wa('5521970000005', 'não sei');
select tst.wa('5521970000005', 'não sei');
select tst.ok((select qualification_status = 'incomplete' and out_of_coverage and segment is null and status = 'new'
  from tst.lead_of('5521970000005')), 'sem dados mínimos fica incompleto; fora da área é só marcado');

-- ---------- humano, parar e irritação ----------
select tst.wa('5511970000006', 'quero falar com um atendente');
select tst.ok((tst.conv('5511970000006')).mode = 'human' and (tst.conv('5511970000006')).consent_at is null, 'atendente a qualquer momento, sem presumir consentimento');
select tst.ok((tst.lead_of('5511970000006')).qualification_status = 'needs_human', 'vira lead para o comercial');
select tst.wa('5511970000006', 'alguém aí?');
select tst.ok(tst.outs('5511970000006') = 1, 'bot fica calado no atendimento humano');

select tst.wa('5511970000007', 'oi'), tst.wa('5511970000007', 'Rui'), tst.wa('5511970000007', 'sim');
select tst.wa('5511970000007', 'PARAR');
select tst.ok((tst.conv('5511970000007')).opted_out_at is not null and tst.last_out('5511970000007') like 'Tudo bem, Rui,%', 'parar confirma o opt-out');
select tst.wa('5511970000007', 'oi');
select tst.ok(tst.outs('5511970000007') = 4, 'depois de parar não envia mais nada');
select tst.wa('5511970000007', 'começar');
select tst.ok((tst.conv('5511970000007')).opted_out_at is null and (tst.conv('5511970000007')).step = 'segment', 'volta quando pede');

select tst.wa('5511970000008', 'que absurdo isso');
select tst.ok((tst.conv('5511970000008')).handoff_reason = 'cliente insatisfeito', 'irritação vai para humano');

-- ---------- contato sem telefone (nome de usuário do WhatsApp) ----------
create or replace function tst.wau(p_user text, p_phone text, p_text text) returns jsonb language sql as $$
  select public.wa_ingest(null, p_phone, 'wamid.' || gen_random_uuid(), 'text', p_text, null, 'Usuária', null, now(), p_user) $$;
select tst.wau('BR.111222333', null, 'oi'), tst.wau('BR.111222333', null, 'Bia'), tst.wau('BR.111222333', null, 'sim');
select tst.ok((tst.conv('BR.111222333')).step = 'phone' and tst.last_out('BR.111222333') like '%telefone%', 'sem telefone, o bot pergunta');
select tst.wau('BR.111222333', null, '(11) 97000-0010');
select tst.ok((select whatsapp = '11970000010' and phone_e164 = '+5511970000010' and whatsapp_contact_id = 'BR.111222333'
  from tst.lead_of('BR.111222333')), 'lead criado com o telefone informado');
select tst.wau('BR.111222333', '5511970000010', 'açaiteria');
select tst.ok((select count(*) from public.whatsapp_conversations where bsuid = 'BR.111222333' or phone = '5511970000010') = 1,
  'quando o telefone aparece, continua a mesma conversa');

-- ---------- abandono e retomada ----------
select tst.wa('5511970000009', 'oi'), tst.wa('5511970000009', 'Lu'), tst.wa('5511970000009', 'sim'), tst.wa('5511970000009', '2');
update public.whatsapp_conversations set last_inbound_at = now() - interval '30 hours' where wa_id = '5511970000009';
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_wa_overview(tst.get('loja')::uuid);
reset role;
select tst.ok((tst.lead_of('5511970000009')).qualification_status = 'incomplete', 'abandono vira incompleto');
select tst.wa('5511970000009', 'oi');
select tst.ok(tst.last_out('5511970000009') like 'Oi de novo, Lu!%cidade%' and (tst.conv('5511970000009')).step = 'city'
  and (tst.lead_of('5511970000009')).qualification_status = 'in_progress', 'retoma da mesma pergunta');

-- ---------- conversa começada na ordem antiga ----------
select tst.wa('5511970000040', 'oi');
update public.whatsapp_conversations set step = 'consent' where wa_id = '5511970000040';
select tst.wa('5511970000040', 'sim');
select tst.ok((tst.conv('5511970000040')).step = 'name' and tst.last_out('5511970000040') like 'Antes de continuar%', 'quem já aceitou ainda é perguntado pelo nome');
select tst.wa('5511970000040', 'Duda');
select tst.ok((tst.conv('5511970000040')).step = 'segment', 'e segue o questionário');

-- ---------- handoff pelo CRM ----------
select tst.put('conv9', (tst.conv('5511970000009')).id::text);
set role authenticated;
select tst.throws($$select public.admin_wa_send(tst.get('loja')::uuid, tst.get('conv9')::uuid, 'oi')$$, 'Assuma', 'precisa assumir antes de responder');
select public.admin_wa_take(tst.get('loja')::uuid, tst.get('conv9')::uuid);
select public.admin_wa_send(tst.get('loja')::uuid, tst.get('conv9')::uuid, 'Oi, aqui é a Maria');
select public.admin_wa_release(tst.get('loja')::uuid, tst.get('conv9')::uuid);
reset role;
select tst.ok((tst.conv('5511970000009')).mode = 'bot' and tst.last_out('5511970000009') like 'Vamos continuar?%', 'devolver ao bot retoma a pergunta');

-- fila de envio: entregue uma vez só, e nada fora da janela
select tst.ok(jsonb_array_length(public.wa_claim_outbox(tst.get('conv9')::uuid)) > 0, 'fila entregue');
select tst.ok(jsonb_array_length(public.wa_claim_outbox(tst.get('conv9')::uuid)) = 0, 'fila não é entregue duas vezes');
select public.wa_mark_sent((select min(id) from public.whatsapp_messages where conversation_id = tst.get('conv9')::uuid and status = 'sending'),
  false, null, 'HTTP 401: token inválido');
set role authenticated;
select tst.ok((public.admin_wa_overview(tst.get('loja')::uuid))->>'status' in ('attention', 'not_connected'), 'erro da API não aparece como conectado');
reset role;
update public.whatsapp_conversations set last_inbound_at = now() - interval '25 hours' where id = tst.get('conv9')::uuid;
set role authenticated;
select public.admin_wa_take(tst.get('loja')::uuid, tst.get('conv9')::uuid);
select tst.throws($$select public.admin_wa_send(tst.get('loja')::uuid, tst.get('conv9')::uuid, 'oi')$$, '24 horas', 'respeita a janela da Meta');
reset role;

-- situação da integração
select public.wa_record_check(null, true, 'ok');
set role authenticated;
select tst.ok((public.admin_wa_overview(tst.get('loja')::uuid))->>'status' = 'connected', 'verificação + webhook = conectado');
reset role;

-- ---------- simulador ----------
set role authenticated;
select public.admin_wa_simulate(tst.get('loja')::uuid, '11970000002', 'oi');
select public.admin_wa_simulate(tst.get('loja')::uuid, '11970000002', 'Teste');
select public.admin_wa_simulate(tst.get('loja')::uuid, '11970000002', 'sim');
reset role;
select tst.ok((select count(*) from public.b2b_leads where is_test) = 1
  and (select count(*) from public.b2b_leads where whatsapp = '11970000002') = 2, 'teste não se mistura com o lead real');
select tst.ok(not exists (select 1 from public.whatsapp_messages m join public.whatsapp_conversations c on c.id = m.conversation_id
  where c.is_test and m.status = 'queued'), 'simulador não enfileira envio');
set role authenticated;
select tst.throws($$select public.convert_b2b_lead((select id from public.list_b2b_leads() where is_test), tst.get('loja')::uuid, '{"name":"X Ltda"}')$$,
  'teste', 'lead de teste não vira cliente');
select tst.ok(public.admin_wa_clear_tests(tst.get('loja')::uuid) = 1, 'limpa os dados de teste');
reset role;

-- ---------- conversa iniciada pela equipe ----------
select set_config('request.jwt.claims', '{}', false);
select public.wa_save_templates(null, '[
 {"name":"primeiro_contato","language":"pt_BR","category":"MARKETING","body":"Olá {{1}}, aqui é da {{2}}.","footer":"Responda parar para sair","variables":[{"component":"body","key":"1"},{"component":"body","key":"2"}],"supported":true},
 {"name":"com_imagem","language":"pt_BR","body":"x","supported":false}]');
create or replace function tst.start(p jsonb) returns jsonb language sql as $$ select public.admin_wa_start(tst.get('loja')::uuid, p) $$;
create or replace function tst.tpl() returns jsonb language sql as $$ select '{"name":"primeiro_contato","language":"pt_BR","values":{"body":["Lia","SAVIA"]}}'::jsonb $$;
grant execute on function tst.start(jsonb), tst.tpl() to authenticated;
select tst.login('mae@acai.test');
set role authenticated;
select tst.put('rep_wa', public.admin_save_representative(tst.get('loja')::uuid, null, 'Vera Vendas', 'vera@acai.test')::text);
select tst.ok((public.admin_wa_lookup(tst.get('loja')::uuid, '11 97000-0020'))->'lead' = 'null'::jsonb, 'telefone novo não encontra cadastro');
select tst.throws($$select tst.start(jsonb_build_object('phone','11970000020','name','Lia Prado','template',tst.tpl()))$$, 'autorizou', 'modelo exige autorização');
select tst.put('novo', (tst.start(jsonb_build_object('phone','11 97000-0020','name','Lia Prado','company','Café da Lia',
  'representative_id',tst.get('rep_wa'),'template',tst.tpl(),'opt_in',true,'request_id','00000000-0000-0000-0000-00000000aaaa')))->>'conversation_id');
select tst.ok((tst.start(jsonb_build_object('phone','11970000020','template',tst.tpl(),'opt_in',true,'request_id','00000000-0000-0000-0000-00000000aaaa')))->>'duplicate' = 'true', 'clique repetido não envia de novo');
select tst.throws($$select tst.start(jsonb_build_object('phone','11970000020','opt_in',true,'template','{"name":"com_imagem","language":"pt_BR"}'::jsonb))$$, 'não aprovado', 'modelo não suportado é recusado');
select tst.throws($$select tst.start(jsonb_build_object('phone','11970000020','opt_in',true,'template','{"name":"inventado","language":"pt_BR"}'::jsonb))$$, 'não aprovado', 'modelo desconhecido é recusado');
select tst.throws($$select tst.start(jsonb_build_object('phone','11970000020','opt_in',true,'template','{"name":"primeiro_contato","language":"pt_BR","values":{"body":["Lia"]}}'::jsonb))$$, 'todos os campos', 'campos do modelo obrigatórios');
select tst.throws($$select public.admin_wa_send(tst.get('loja')::uuid, tst.get('novo')::uuid, 'oi')$$, '24 horas', 'sem resposta do contato, texto livre é bloqueado');
select tst.throws($$select public.wa_save_templates(null, '[]')$$, 'permission denied', 'navegador não grava modelos');
reset role;
select tst.ok((select c.mode = 'human' and c.source = 'manual' and c.opt_in_at is not null and l.business_name = 'Café da Lia' and l.origin = 'admin' and l.source = 'manual'
  from public.whatsapp_conversations c join public.b2b_leads l on l.id = c.lead_id where c.id = tst.get('novo')::uuid), 'contato novo criado e vinculado');
select tst.ok((select count(*) = 1 and bool_and(representative_id = tst.get('rep_wa')::uuid and body like 'Olá Lia, aqui é da SAVIA.%') from public.whatsapp_messages where conversation_id = tst.get('novo')::uuid), 'mensagem vinculada ao vendedor');
select tst.ok((select x->0->'template'->>'name' = 'primeiro_contato' from public.wa_claim_outbox(tst.get('novo')::uuid) x), 'modelo sai mesmo fora da janela');
select tst.wa('551170000020', 'quero saber mais');   -- wa_id sem o nono dígito
select tst.ok((select count(*) from public.whatsapp_conversations where lead_id = (select lead_id from public.whatsapp_conversations where id = tst.get('novo')::uuid)) = 1
  and (select count(*) from public.whatsapp_messages where conversation_id = tst.get('novo')::uuid and direction = 'in') = 1, 'resposta cai na mesma conversa');
select tst.ok((select phone = '551170000020' from public.whatsapp_conversations where id = tst.get('novo')::uuid), 'passa a usar o número que a Meta informa');

select tst.login('mae@acai.test');
set role authenticated;
select public.admin_wa_send(tst.get('loja')::uuid, tst.get('novo')::uuid, 'claro!');
-- lead e cliente existentes são reaproveitados
select tst.put('antes', (select count(*)::text from public.list_b2b_leads()));
select tst.start(jsonb_build_object('phone','11987000003','name','Outro Nome'));
select tst.ok((select count(*)::text from public.list_b2b_leads()) = tst.get('antes'), 'lead existente é reutilizado');
reset role;
update public.customers set phone_mobile = '(11) 97000-0021' where id = (select id from public.customers where store_id = tst.get('loja')::uuid order by created_at limit 1);
set role authenticated;
select tst.put('cli_conv', (tst.start(jsonb_build_object('phone','11970000021')))->>'conversation_id');
select tst.ok((select count(*)::text from public.list_b2b_leads()) = tst.get('antes'), 'cliente existente não vira lead');
reset role;
select tst.ok((select customer_id is not null and lead_id is null from public.whatsapp_conversations where id = tst.get('cli_conv')::uuid), 'conversa vinculada ao cliente');
-- quem pediu para parar não recebe modelo
select set_config('request.jwt.claims', '{}', false);
select tst.wa('5511970000022', 'parar');
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select tst.start(jsonb_build_object('phone','11970000022','name','Paula Reis','opt_in',true,'template',tst.tpl()))$$, 'não receber', 'quem pediu para parar não recebe modelo');
reset role;

-- ---------- anexos (037) ----------
select set_config('request.jwt.claims', '{}', false);
select tst.wa('5511970000037', 'oi');
select tst.put('mconv', (tst.conv('5511970000037')).id::text);
select tst.put('mpath', tst.get('loja') || '/' || tst.get('mconv') || '/a.pdf');
create or replace function tst.media(p_mime text, p_size int default 1000, p_path text default null, p_voice boolean default false, p_caption text default null)
returns void language sql as $$
  select public.admin_wa_send_media(tst.get('loja')::uuid, tst.get('mconv')::uuid, coalesce(p_path, tst.get('mpath')), p_mime, 'catalogo.pdf', p_size, p_voice, p_caption) $$;
select tst.login('mae@acai.test');
set role authenticated;
insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('mpath'));
select tst.throws($$select tst.media('application/pdf')$$, 'Assuma o atendimento', 'anexo exige atendimento humano');
select public.admin_wa_take(tst.get('loja')::uuid, tst.get('mconv')::uuid);
select tst.throws($$select tst.media('application/zip')$$, 'não é aceito', 'tipo não aceito');
select tst.throws($$select tst.media('image/png', 6000000)$$, 'grande demais', 'imagem acima de 5 MB');
select tst.throws($$select tst.media('application/pdf', 1000, tst.get('loja') || '/outra/a.pdf')$$, 'Arquivo não encontrado', 'caminho de outra conversa');
select tst.throws($$select tst.media('application/pdf', 1000, tst.get('mpath') || 'x')$$, 'Arquivo não encontrado', 'arquivo inexistente');
select tst.media('application/pdf', 1000, null, false, 'Segue o catálogo');
reset role;
select set_config('request.jwt.claims', '{}', false);
select tst.ok((select v->-1->'media'->>'kind' = 'document' and v->-1->'media'->>'caption' = 'Segue o catálogo'
  from (select public.wa_claim_outbox(tst.get('mconv')::uuid) v) x), 'fila leva o anexo');
select tst.wa('5511970000037', '', null, 'wamid.audio37');
select tst.ok((public.wa_set_media('wamid.audio37', '{"kind":"audio","meta_id":"M1"}')->'media'->>'meta_id') = 'M1', 'anexo recebido registrado');
select public.wa_set_media('wamid.audio37', '{"path":"p/1"}');
select tst.ok((public.wa_set_media('wamid.audio37', '{"path":"p/2"}')->'media'->>'path') = 'p/1', 'reenvio da Meta não troca o arquivo');
update public.whatsapp_conversations set last_inbound_at = now() - interval '25 hours' where id = tst.get('mconv')::uuid;
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select tst.media('application/pdf')$$, '24 horas', 'anexo bloqueado fora da janela');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('mpath') || '2')$$, 'row-level security', 'operador não sobe arquivo');
select tst.throws($$select public.wa_set_media('wamid.audio37', '{}')$$, 'permission denied', 'registro de anexo só pelo backend');
reset role;

-- ---------- isolamento ----------
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select public.admin_wa_overview(tst.get('loja')::uuid)$$, 'não tem acesso', 'outra loja não lê as conversas');
select tst.throws($$select public.admin_wa_conversation('00000000-0000-0000-0000-0000000000b2', tst.get('conv9')::uuid)$$, 'não encontrada', 'nem pelo id');
select tst.throws($$select * from public.whatsapp_messages$$, 'permission denied', 'sem leitura direta');
select tst.throws($$select public.wa_ingest(null, '5511999999999', 'x', 'text', 'oi')$$, 'permission denied', 'webhook só pelo backend');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.admin_wa_overview(tst.get('loja')::uuid)$$, 'administradores', 'operador não acessa');
reset role;
select 'whatsapp: ok';
