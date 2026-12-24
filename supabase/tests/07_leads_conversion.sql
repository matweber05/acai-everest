-- Conversão de lead em cliente (migration 019). Roda depois de 05 e 06.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.put('l1', (select id::text from public.b2b_leads order by created_at, id limit 1));
select tst.put('l2', (select id::text from public.b2b_leads order by created_at, id offset 1 limit 1));
select tst.put('l3', (select id::text from public.b2b_leads order by created_at, id offset 2 limit 1));
select tst.put('loja', (select m.store_id::text from public.store_members m join auth.users u on u.id = m.user_id where u.email = 'mae@acai.test' and m.role = 'admin' limit 1));
select tst.put('alheia', (select m.store_id::text from public.store_members m join auth.users u on u.id = m.user_id where u.email = 'outra@loja.test' and m.role = 'admin' limit 1));

select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.convert_b2b_lead(tst.get('l1')::uuid, tst.get('alheia')::uuid, '{"name":"X Ltda"}')$$, '', 'não converte em loja alheia');
select tst.throws($$select public.convert_b2b_lead(tst.get('l1')::uuid, tst.get('loja')::uuid, '{"name":""}')$$, 'Revise', 'nome obrigatório');
select public.convert_b2b_lead(tst.get('l1')::uuid, tst.get('loja')::uuid, '{"name":"Lead Um Ltda","document":"11.222.333/0001-81"}', 'fechou');
select tst.throws($$select public.convert_b2b_lead(tst.get('l1')::uuid, tst.get('loja')::uuid, '{"name":"Lead Um Ltda"}')$$, 'já foi convertido', 'não converte duas vezes');
select public.convert_b2b_lead(tst.get('l2')::uuid, tst.get('loja')::uuid, '{"name":"Outro nome","document":"11222333000181"}');
reset role;
select tst.ok((select status = 'won' and customer_id is not null and internal_note = 'fechou' from public.b2b_leads where id = tst.get('l1')::uuid), 'lead convertido');
select tst.ok((select count(*) from public.customers where store_id = tst.get('loja')::uuid and document = '11222333000181') = 1, 'mesmo CNPJ não duplica cliente');
select tst.ok((select count(distinct customer_id) = 1 from public.b2b_leads where id in (tst.get('l1')::uuid, tst.get('l2')::uuid)), 'segundo lead vinculado ao mesmo cliente');

select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.convert_b2b_lead(tst.get('l3')::uuid, tst.get('loja')::uuid, '{"name":"Y Ltda"}')$$, 'Apenas administradores', 'operador não converte');
reset role;
select 'leads conversão: ok';
