-- Recebimentos (migration 030). Roda depois de 12.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.sale(p_qty numeric, p_due date default null, p_cli boolean default true) returns jsonb language sql as $$
  select jsonb_build_object('due_date', p_due, 'payment_method', 'pix',
    'customer_id', case when p_cli then tst.get('cli') end, 'channel', case when p_cli then 'revenda' else 'balcao' end,
    'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_r'), 'quantity', p_qty, 'unit_price', 20))) $$;
grant execute on function tst.sale(numeric, date, boolean) to authenticated;
create or replace function tst.state(p_sale text) returns text language sql security definer as $$
  select total::text || '/' || received_amount::text || '/' || case when paid_at is null then 'aberta' else 'paga' end ||
         '/' || (select count(*) from public.sale_receipts where sale_id = s.id)
    from public.sales s where id = tst.get(p_sale)::uuid $$;
grant execute on function tst.state(text) to authenticated;

select tst.login('mae@acai.test');
set role authenticated;
insert into public.products(store_id, sku, name, item_type, unit_id, sale_price)
values (tst.get('loja')::uuid, 'RECEB', 'Balde de teste', 'resale', tst.get('un')::uuid, 20);
select tst.put('prod_r', (select id::text from public.products where sku = 'RECEB'));
select public.register_entry(tst.get('loja')::uuid, tst.get('prod_r')::uuid, 100, 8);
select tst.put('open0', (public.get_financials(tst.get('loja')::uuid, current_date - 30, current_date)->'kpis'->>'receivable_open'));
select tst.put('in0', (public.get_financials(tst.get('loja')::uuid, current_date - 30, current_date)->'kpis'->>'received_in_period'));

-- à vista: recebida na hora
select tst.put('vista', public.create_sale(tst.get('loja')::uuid, tst.sale(5))->>'sale_id');
select tst.ok(tst.state('vista') = '100.00/100.00/aberta/1', 'venda sem vencimento gera recebimento integral');
select tst.throws($$select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('vista')::uuid, 0.01)$$, 'passa do saldo', 'à vista não recebe de novo');

-- a prazo, em duas parcelas
select tst.put('prazo', public.create_sale(tst.get('loja')::uuid, tst.sale(5, current_date + 10))->>'sale_id');
select tst.ok(tst.state('prazo') = '100.00/0.00/aberta/0', 'venda a prazo nasce sem recebimento');
select tst.put('req', gen_random_uuid()::text);
select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, 40, p_request_id => tst.get('req')::uuid);
select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, 40, p_request_id => tst.get('req')::uuid);
select tst.ok(tst.state('prazo') = '100.00/40.00/aberta/1', 'recebimento parcial; reenvio não duplica');
select tst.ok((select open_amount = 60 from public.v_receivables where sale_id = tst.get('prazo')::uuid), 'recebíveis mostram o saldo');
select tst.ok((select open_amount = 60 from public.v_customer_summary where id = tst.get('cli')::uuid), 'resumo do cliente mostra o saldo');
select tst.ok((public.get_financials(tst.get('loja')::uuid, current_date - 30, current_date)->'kpis'->>'receivable_open')::numeric = tst.get('open0')::numeric + 60, 'financeiro: a receber é o saldo');
select tst.ok((public.get_financials(tst.get('loja')::uuid, current_date - 30, current_date)->'kpis'->>'received_in_period')::numeric = tst.get('in0')::numeric + 140, 'financeiro: recebido soma as parcelas');
select tst.throws($$select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, 60.01)$$, 'passa do saldo', 'não recebe acima do saldo');
select tst.throws($$select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, -1)$$, 'maior que zero', 'valor negativo');
select tst.throws($$select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, 1, current_date + 1)$$, 'futuro', 'data futura');
select tst.throws($$insert into public.sale_receipts(store_id, sale_id, amount) values (tst.get('loja')::uuid, tst.get('prazo')::uuid, 1)$$, 'permission denied', 'sem escrita direta');
select tst.throws($$delete from public.sale_receipts$$, 'permission denied', 'sem exclusão');
reset role;

-- operador recebe, mas não estorna
select tst.login('func@acai.test');
set role authenticated;
select public.mark_sale_paid(tst.get('loja')::uuid, tst.get('prazo')::uuid, true);
select tst.ok(tst.state('prazo') = '100.00/100.00/paga/2', 'operador recebe o saldo e a venda fica paga');
select tst.put('r1', (select id::text from public.sale_receipts where sale_id = tst.get('prazo')::uuid and amount = 40));
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r1')::uuid, 'engano')$$, 'Apenas administradores', 'operador não estorna');
select tst.throws($$select public.mark_sale_paid(tst.get('loja')::uuid, tst.get('prazo')::uuid, false)$$, 'Apenas administradores', 'operador não desfaz');
reset role;

select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.sale_receipts), 'representante não lê recebimentos');
select tst.throws($$select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('prazo')::uuid, 1)$$, 'não tem acesso', 'representante não recebe');
reset role;

select tst.login('mae@acai.test');
set role authenticated;
select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r1')::uuid, 'cheque devolvido');
select tst.ok(tst.state('prazo') = '100.00/60.00/aberta/3', 'estorno cria linha negativa e reabre a venda');
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r1')::uuid, 'de novo')$$, 'não pode ser estornado', 'estorno repetido');
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, (select id from public.sale_receipts where reverses_receipt_id = tst.get('r1')::uuid), 'x y z')$$, 'não pode ser estornado', 'estorno de estorno');
select public.cancel_sale(tst.get('loja')::uuid, tst.get('prazo')::uuid, 'teste');
select tst.ok(tst.state('prazo') like '100.00/0.00/%/4', 'cancelar a venda estorna o que foi recebido');
select tst.ok((public.get_financials(tst.get('loja')::uuid, current_date - 30, current_date)->'kpis'->>'received_in_period')::numeric = tst.get('in0')::numeric + 100, 'venda cancelada não conta como recebida');

-- estornar venda à vista exige novo vencimento; sem cliente, só cancelando
select tst.put('r2', (select id::text from public.sale_receipts where sale_id = tst.get('vista')::uuid));
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r2')::uuid, 'não pagou')$$, 'novo vencimento', 'pede vencimento');
select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r2')::uuid, 'não pagou', current_date + 3);
select tst.ok(tst.state('vista') = '100.00/0.00/aberta/2', 'venda à vista estornada passa a ficar em aberto');
select tst.put('balcao', public.create_sale(tst.get('loja')::uuid, tst.sale(1, null, false))->>'sale_id');
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, (select id from public.sale_receipts where sale_id = tst.get('balcao')::uuid), 'engano')$$, 'Cancele a venda', 'balcão não fica em aberto');
reset role;
