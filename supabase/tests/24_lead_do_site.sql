-- Lead do site (migration 042). Roda depois de 23 (usa tst.wa, tst.conv e a loja).
\set ON_ERROR_STOP 1
set client_min_messages = warning;
create or replace function tst.lp(p_phone text, p_name text, p_business text) returns void language sql as $$
  select public.submit_b2b_lead(p_name, p_phone, p_phone || '@x.test', p_business, null, 'sorveteria', 'Santos', 'SP', 'operating', 'unknown', null, true, 'v2') $$;
grant execute on function tst.lp(text, text, text) to anon;
select set_config('request.jwt.claims', '{}', false);
delete from public.whatsapp_templates where name = 'lead_site_boas_vindas';
update public.whatsapp_settings set enabled = true where store_id = tst.get('loja')::uuid;

set role anon; select tst.lp('11970008001', 'Sara Souza', 'Gelados da Sara'); reset role;
select tst.ok((tst.conv('5511970008001')).id is null, 'desligado: cadastro não gera mensagem');

select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.admin_wa_save_lp(tst.get('loja')::uuid, '{"enabled":true}')$$, 'ainda não está aprovado', 'só liga com o modelo aprovado');
reset role;
select set_config('request.jwt.claims', '{}', false);
insert into public.whatsapp_templates(store_id, name, language, category, body, footer, variables, supported)
values (tst.get('loja')::uuid, 'lead_site_boas_vindas', 'pt_BR', 'MARKETING', 'Olá, {{1}}! Recebemos o cadastro da {{2}}.', 'Toque em Parar mensagens para sair.',
        '[{"component":"body","key":"1"},{"component":"body","key":"2"}]', true);
insert into storage.objects(bucket_id, name) values ('whatsapp-media', tst.get('loja') || '/catalogo/c.pdf');
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.admin_wa_save_lp(tst.get('loja')::uuid, '{"catalog_path":"outra/catalogo/c.pdf","catalog_size":10}')$$, 'Arquivo não encontrado', 'catálogo só da própria loja');
select public.admin_wa_save_lp(tst.get('loja')::uuid, jsonb_build_object('enabled', true,
  'catalog_path', tst.get('loja') || '/catalogo/c.pdf', 'catalog_name', 'Catalogo.pdf', 'catalog_size', 1000));
reset role;
select set_config('request.jwt.claims', '{}', false);

set role anon; select tst.lp('11970008002', 'Tina Alves', 'Açaí da Tina'); reset role;
select tst.ok((tst.conv('5511970008002')).step = 'lp' and (tst.conv('5511970008002')).source = 'site', 'cadastro abre a conversa');
select tst.ok(tst.last_out('5511970008002') = E'Olá, Tina! Recebemos o cadastro da Açaí da Tina.\n\nToque em Parar mensagens para sair.', 'modelo com nome e estabelecimento');
select tst.ok(public.fu_tick() ? (tst.conv('5511970008002')).id::text, 'o agendador entrega o que ficou na fila');
select tst.ok(jsonb_array_length(public.wa_claim_outbox((tst.conv('5511970008002')).id)) = 1, 'sai como modelo, sem janela aberta');
select tst.wa('5511970008002', 'Batatas e salgados', 'Batatas e salgados');
select tst.ok((tst.conv('5511970008002')).mode = 'human' and (tst.conv('5511970008002')).step = 'done', 'resposta passa para a equipe');
select tst.ok((select interested_products = array['batatas','salgados'] from tst.lead_of('5511970008002')), 'interesse vai para o lead');
select tst.ok(tst.last_out('5511970008002') like 'Ótima escolha, Tina! Segue o nosso catálogo de açaí e cupuaçu.%outros produtos%', 'avisa o que o catálogo cobre');
select tst.ok(tst.last_out('5511970008002') like '%virar nosso cliente! 💜', 'despedida para o lead do site');
select tst.ok((select media->>'filename' = 'Catalogo.pdf' and media->>'kind' = 'document' from public.whatsapp_messages
  where conversation_id = (tst.conv('5511970008002')).id order by id desc limit 1), 'catálogo anexado');
select tst.ok(exists (select 1 from public.notifications where title = 'Lead do site respondeu no WhatsApp' and body like 'Açaí da Tina%'), 'vendedor recebe o resumo');

set role anon; select tst.lp('11970008003', 'Ugo Reis', 'Bar do Ugo'); reset role;
select tst.wa('5511970008003', 'quanto custa?');
select tst.ok(tst.last_out('5511970008003') like 'Obrigada, Ugo! Segue o nosso catálogo. Um consultor%' and (tst.conv('5511970008003')).mode = 'human', 'pergunta livre também recebe catálogo');
set role anon; select tst.lp('11970008004', 'Val Nunes', 'Cantina Val'); reset role;
select tst.wa('5511970008004', 'Parar mensagens', 'Parar mensagens');
select tst.ok((tst.conv('5511970008004')).opted_out_at is not null, 'parar cancela');
select tst.wa('5511970008005', 'oi');
set role anon; select tst.lp('11970008005', 'Wil Dias', 'Mercado Wil'); reset role;
select tst.ok((tst.conv('5511970008005')).step <> 'lp', 'quem já está conversando não recebe o modelo');
update public.whatsapp_settings set lp_enabled = false;
select 'lead do site: ok';
