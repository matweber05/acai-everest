-- Pedido emitido pelo administrador, sem aprovação (migration 045). Roda depois de 25.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.login('mae@acai.test');
set role authenticated;
select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], tst.get('rep1')::uuid);
reset role;
select tst.put('antes', tst.snapshot());

select tst.login('mae@acai.test');
set role authenticated;
select tst.put('adm_req', gen_random_uuid()::text);
select tst.put('ao1', (public.admin_create_order(tst.get('loja')::uuid, tst.order_data(2), tst.get('adm_req')::uuid))->>'id');
select tst.ok((public.admin_create_order(tst.get('loja')::uuid, tst.order_data(2), tst.get('adm_req')::uuid))->>'id' = tst.get('ao1'), 'reenvio não duplica o pedido do admin');
select tst.ok((select x->>'status' = 'APPROVED' and x->>'representative_id' = tst.get('rep1') and x->>'total' = '0.02'
                 from public.staff_get_order(tst.get('loja')::uuid, tst.get('ao1')::uuid) x), 'nasce aprovado, com o representante do cliente e o preço informado');
select tst.ok(tst.snapshot() = tst.get('antes'), 'emitir não movimenta estoque');
select tst.throws($$select public.admin_create_order(tst.get('loja')::uuid, tst.order_data(1, 999))$$, 'Desconto inválido', 'desconto maior que o total');
reset role;

-- representante vê o pedido da sua carteira; operador e representante não emitem
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((public.rep_get_order(tst.get('loja')::uuid, tst.get('ao1')::uuid))->>'status' = 'APPROVED', 'representante vê o pedido emitido para o cliente dele');
select tst.throws($$select public.admin_create_order(tst.get('loja')::uuid, tst.order_data(1))$$, 'não tem acesso', 'representante não emite direto');
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.admin_create_order(tst.get('loja')::uuid, tst.order_data(1))$$, 'Apenas administradores', 'operador não emite');
reset role;

-- cliente sem representante
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], null);
select tst.put('ao2', (public.admin_create_order(tst.get('loja')::uuid, tst.order_data(1)))->>'id');
select tst.ok((select x->>'representative_id' is null and x->>'customer_name' is not null from public.staff_get_order(tst.get('loja')::uuid, tst.get('ao2')::uuid) x), 'pedido sem representante abre normalmente');
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('ao2')::uuid, 'revise', 'ajustar')$$, 'não tem representante', 'sem representante não volta para ajustes');
select public.staff_convert_order(tst.get('loja')::uuid, tst.get('ao2')::uuid);
select tst.ok((public.staff_get_order(tst.get('loja')::uuid, tst.get('ao2')::uuid))->>'status' = 'PROCESSING', 'converte em venda');
select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], tst.get('rep1')::uuid);
reset role;
select 'pedido do admin: ok';
