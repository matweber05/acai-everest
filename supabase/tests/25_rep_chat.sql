-- Representante no chat (migration 044). Roda depois de 24.
\set ON_ERROR_STOP 1
set client_min_messages = warning;
select set_config('request.jwt.claims', '{}', false);
update public.whatsapp_settings set enabled = true where store_id = tst.get('loja')::uuid;
select tst.put('rep_id', (select r.id::text from public.representatives r join auth.users u on u.id = r.user_id
   join public.store_members m on m.store_id = r.store_id and m.user_id = r.user_id and m.active and m.role::text = 'representative'
  where u.email = 'rep@acai.test' and r.store_id = tst.get('loja')::uuid));
select tst.wa('5511970009101', 'oi'), tst.wa('5511970009101', 'Rita'), tst.wa('5511970009101', 'sim');
select tst.wa('5511970009102', 'oi'), tst.wa('5511970009102', 'Saulo'), tst.wa('5511970009102', 'sim');
select tst.put('meu', (tst.conv('5511970009101')).id::text), tst.put('alheio', (tst.conv('5511970009102')).id::text);
update public.b2b_leads set representative_id = tst.get('rep_id')::uuid where id = (tst.conv('5511970009101')).lead_id;
select tst.put('meu_lead', (tst.conv('5511970009101')).lead_id::text), tst.put('outro_lead', (tst.conv('5511970009102')).lead_id::text);
insert into public.whatsapp_templates(store_id, name, language, body, variables, supported)
values (tst.get('loja')::uuid, 'ola_rep', 'pt_BR', 'Olá!', '[]', true) on conflict do nothing;
create or replace function tst.ov() returns jsonb language sql as $$ select public.admin_wa_overview(tst.get('loja')::uuid) $$;
grant execute on function tst.ov() to authenticated;

select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select jsonb_array_length(tst.ov()->'conversations') = 1 and tst.ov()->'conversations'->0->>'id' = tst.get('meu')), 'lista só a própria carteira');
select tst.ok((select not (tst.ov()->'settings') ? 'catalog_path'), 'não recebe a configuração');
select tst.ok(public.admin_wa_conversation(tst.get('loja')::uuid, tst.get('meu')::uuid)->'conversation'->>'id' = tst.get('meu'), 'abre a própria conversa');
select tst.throws($$select public.admin_wa_conversation(tst.get('loja')::uuid, tst.get('alheio')::uuid)$$, 'não encontrada', 'não abre a de outros');
select tst.throws($$select public.admin_wa_take(tst.get('loja')::uuid, tst.get('alheio')::uuid)$$, 'não encontrada', 'nem assume');
select public.admin_wa_take(tst.get('loja')::uuid, tst.get('meu')::uuid);
select public.admin_wa_send(tst.get('loja')::uuid, tst.get('meu')::uuid, 'Oi Rita, sou seu consultor');
insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('loja') || '/' || tst.get('meu') || '/a.pdf');
select public.admin_wa_send_media(tst.get('loja')::uuid, tst.get('meu')::uuid, tst.get('loja') || '/' || tst.get('meu') || '/a.pdf', 'application/pdf', 'a.pdf', 100);
select tst.ok(true, 'responde com texto e PDF');
select tst.throws($$insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('loja') || '/' || tst.get('alheio') || '/b.pdf')$$, 'row-level security', 'não sobe arquivo na conversa alheia');
select tst.throws($$insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('loja') || '/catalogo/x.pdf')$$, 'row-level security', 'não troca o catálogo');
reset role;
select tst.ok(public._wa_rep_object(tst.get('loja') || '/' || tst.get('meu') || '/a.pdf', false)
  and not public._wa_rep_object(tst.get('loja') || '/' || tst.get('alheio') || '/a.pdf', false), 'lê só os anexos da carteira');
set role authenticated;
select tst.ok(jsonb_array_length(public.wa_templates(tst.get('loja')::uuid)) > 0, 'vê os modelos');
select tst.ok((public.admin_wa_lookup(tst.get('loja')::uuid, '11970009102', tst.get('outro_lead')::uuid)->>'denied')::boolean, 'consulta de contato alheio não revela nada');
select tst.ok((public.admin_wa_lookup(tst.get('loja')::uuid, '11970009102', tst.get('meu_lead')::uuid)->>'denied')::boolean, 'não usa o próprio lead com o telefone de outro');
select tst.throws($$select public.admin_wa_start(tst.get('loja')::uuid, '{"phone":"11970009102","opt_in":true}')$$, 'carteira', 'não inicia com contato alheio');
select tst.throws($$select public.admin_wa_start(tst.get('loja')::uuid, '{"phone":"11970009199","name":"Novo Contato"}')$$, 'carteira', 'não cria contato novo');
select tst.ok(public.admin_wa_start(tst.get('loja')::uuid, jsonb_build_object('phone', '11970009101', 'lead_id', tst.get('meu_lead'),
  'template', '{"name":"ola_rep","language":"pt_BR"}'::jsonb, 'opt_in', true))->>'conversation_id' = tst.get('meu'), 'chama o próprio contato com modelo');
select tst.throws($$select public.admin_wa_save_settings(tst.get('loja')::uuid, '{}')$$, 'não tem acesso', 'não mexe na configuração');
select tst.throws($$select public.admin_wa_save_lp(tst.get('loja')::uuid, '{}')$$, 'não tem acesso', 'nem no catálogo');
select tst.throws($$select public.admin_wa_templates(tst.get('loja')::uuid)$$, 'não tem acesso', 'nem sincroniza ou verifica a conexão');
select tst.throws($$select public.admin_wa_overview('00000000-0000-0000-0000-0000000000b2')$$, 'não tem acesso', 'nada em loja onde não é representante');
reset role;
select tst.ok((select count(*) from public.whatsapp_messages where conversation_id = tst.get('meu')::uuid and author_id is not null) = 3, 'mensagens registradas no nome dele');

select set_config('request.jwt.claims', '{}', false);
select public._wa_notify_admins(tst.conv('5511970009101'), 'aviso de teste', 'x');
select tst.ok(exists (select 1 from public.notifications n join auth.users u on u.id = n.user_id where n.title = 'aviso de teste' and u.email = 'rep@acai.test'), 'representante é avisado');

-- transferiu o contato: o anterior perde o acesso na hora
update public.b2b_leads set representative_id = null where id = tst.get('meu_lead')::uuid;
select tst.login('rep@acai.test');
set role authenticated;
select tst.throws($$select public.admin_wa_conversation(tst.get('loja')::uuid, tst.get('meu')::uuid)$$, 'não encontrada', 'perde o acesso após transferência');
select tst.ok(jsonb_array_length(tst.ov()->'conversations') = 0, 'e some da lista');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select tst.ov()$$, 'administradores', 'operador continua sem acesso');
reset role;
select 'representante no chat: ok';
