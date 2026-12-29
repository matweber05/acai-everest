-- Edição do lead pelo administrador (migration 041). Roda depois de 22 (usa o schema tst).
\set ON_ERROR_STOP 1
set client_min_messages = warning;
select tst.login('mae@acai.test');
set role authenticated;
select tst.put('ed', public.admin_create_lead(tst.get('loja')::uuid, '{"contact_name":"Edna Luz","business_name":"Sorvetes Edna","whatsapp":"11970009001"}')::text);
select public.admin_update_lead(tst.get('loja')::uuid, tst.get('ed')::uuid,
  '{"contact_name":"Edna Lima","business_name":"Gelados Edna","whatsapp":"(11) 97000-9002","email":"edna@x.test","segment":"sorveteria","city":"Santos","state":"sp"}');
select tst.ok((select contact_name = 'Edna Lima' and business_name = 'Gelados Edna' and whatsapp = '11970009002' and city = 'Santos'
  and state = 'SP' and origin = 'admin' and status = 'new' from public.list_b2b_leads() where id = tst.get('ed')::uuid), 'admin edita os dados do lead');
select tst.throws($$select public.admin_update_lead(tst.get('loja')::uuid, tst.get('ed')::uuid, '{"contact_name":"Edna Lima","business_name":"Gelados","whatsapp":"123"}')$$, 'WhatsApp válido', 'valida o telefone');
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select public.admin_update_lead('00000000-0000-0000-0000-0000000000b2', tst.get('ed')::uuid, '{}')$$, 'não encontrado', 'outra loja não edita');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.admin_update_lead(tst.get('loja')::uuid, tst.get('ed')::uuid, '{}')$$, 'administradores', 'operador não edita');
reset role;
select 'edição de lead: ok';
