-- Pedidos: criação, aprovação e conversão (migrations 026–027). Roda depois de 09.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.order_data(p_qty numeric, p_discount numeric default 0, p_customer text default null) returns jsonb language sql as $$
  select jsonb_build_object('customer_id', coalesce(p_customer, tst.get('cli')), 'discount', p_discount,
    'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_o'), 'quantity', p_qty, 'unit_price', 0.01))) $$;
grant execute on function tst.order_data(numeric, numeric, text) to authenticated;
create or replace function tst.snapshot() returns text language sql security definer as $$
  select (select count(*) from public.sales) || '/' || (select count(*) from public.stock_movements) || '/' ||
         (select quantity from public.stock_balances where product_id = tst.get('prod_o')::uuid) $$;
grant execute on function tst.snapshot() to authenticated;

-- produto próprio do teste: 10 unidades a R$ 20,00
select tst.login('mae@acai.test');
set role authenticated;
insert into public.products(store_id, sku, name, item_type, unit_id, sale_price)
values (tst.get('loja')::uuid, 'PEDIDO', 'Balde de açaí', 'resale', tst.get('un')::uuid, 20);
select tst.put('prod_o', (select id::text from public.products where sku = 'PEDIDO'));
select public.register_entry(tst.get('loja')::uuid, tst.get('prod_o')::uuid, 10, 8);
-- o cliente volta para a carteira da Rita
select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], tst.get('rep1')::uuid);
select tst.put('antes', tst.snapshot());
reset role;

-- ---------- representante ----------
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((public.rep_list_products(tst.get('loja')::uuid)->'products'->0) ? 'sale_price'
  and not exists (select 1 from jsonb_array_elements(public.rep_list_products(tst.get('loja')::uuid)->'products') x where x ? 'cost_price' or x ? 'quantity'), 'catálogo sem custo nem estoque');
select tst.put('req', gen_random_uuid()::text);
select tst.put('o1', (public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(3), false, tst.get('req')::uuid))->>'id');
select tst.ok((public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(3), false, tst.get('req')::uuid))->>'id' = tst.get('o1'), 'reenvio não duplica o pedido');
select tst.ok((select x->>'total' = '60.00' and x->>'status' = 'DRAFT' and x->'items'->0->>'unit_price' = '20.00'
                 from public.rep_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid) x), 'preço vem do cadastro, não do navegador');
select tst.throws($$select public.rep_save_order(tst.get('loja')::uuid, tst.get('o1')::uuid, tst.order_data(3, 1), true)$$, 'Desconto acima', 'desconto acima do limite (0%)');
select tst.throws($$select public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(2.5), false)$$, 'fracionadas', 'valida unidade');
select public.rep_save_order(tst.get('loja')::uuid, tst.get('o1')::uuid, tst.order_data(3), true);
select tst.throws($$select public.rep_save_order(tst.get('loja')::uuid, tst.get('o1')::uuid, tst.order_data(1), true)$$, 'não pode mais', 'pendente não é editável');
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve')$$, 'não tem acesso', 'representante não aprova');
select tst.throws($$select public.staff_convert_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'não tem acesso', 'representante não converte');
select tst.throws($$select public.create_sale(tst.get('loja')::uuid, '{}')$$, 'não tem acesso', 'representante não registra venda');
select tst.ok(tst.snapshot() = tst.get('antes'), 'pedido pendente não movimenta estoque nem gera venda');
reset role;

select tst.login('caio@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.rep_list_orders(tst.get('loja')::uuid)) = 0, 'outro representante não lista o pedido');
select tst.throws($$select public.rep_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'não encontrado', 'nem abre');
select tst.throws($$select public.rep_cancel_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'não encontrado', 'nem cancela');
select tst.throws($$select public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(1), false)$$, 'sua carteira', 'não pede para cliente de outro');
reset role;

-- ---------- operador ainda não vê ----------
select tst.login('func@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.staff_list_orders(tst.get('loja')::uuid)) = 0, 'operador só vê aprovados');
select tst.throws($$select public.staff_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'não encontrado', 'operador não abre pendente');
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve')$$, 'Apenas administradores', 'operador não aprova');
select tst.throws($$select public.staff_convert_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'aprovados', 'não converte sem aprovação');
reset role;

-- ---------- análise do admin ----------
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'revise')$$, 'motivo', 'revisão exige explicação');
select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'revise', 'Pedir mais unidades');
reset role;
select tst.login('rep@acai.test');
set role authenticated;
select public.rep_save_order(tst.get('loja')::uuid, tst.get('o1')::uuid, tst.order_data(50), true);
reset role;

select tst.login('mae@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.admin_check_order(tst.get('loja')::uuid, tst.get('o1')::uuid)->'shortages') = 1, 'conferência aponta falta de estoque');
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve')$$, 'Estoque insuficiente', 'não aprova sem estoque');
select public.admin_update_order(tst.get('loja')::uuid, tst.get('o1')::uuid, tst.order_data(4));
update public.products set sale_price = 25 where id = tst.get('prod_o')::uuid;
-- a edição informou preço 0,01: o admin pode, e a aprovação exige confirmação
select public.admin_update_order(tst.get('loja')::uuid, tst.get('o1')::uuid,
  jsonb_build_object('discount', 5, 'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_o'), 'quantity', 4, 'unit_price', 20))));
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve')$$, 'preço', 'preço mudou: exige confirmação');
select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve', 'ok', true);
select tst.throws($$select public.admin_review_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'approve', null, true)$$, 'não está aguardando', 'não aprova duas vezes');
select tst.ok(tst.snapshot() = tst.get('antes'), 'aprovar não movimenta estoque nem gera venda');
reset role;

-- ---------- conversão pelo operador ----------
select tst.login('func@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.staff_list_orders(tst.get('loja')::uuid)) = 1, 'operador vê o aprovado');
-- falha de estoque na conversão não deixa nada pela metade
reset role;
select tst.login('mae@acai.test');
set role authenticated;
select public.register_exit(tst.get('loja')::uuid, tst.get('prod_o')::uuid, 8, 'loss');
select tst.put('antes2', tst.snapshot());
select tst.throws($$select public.staff_convert_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'pix')$$, 'Estoque insuficiente', 'sem estoque não converte');
select tst.ok(tst.snapshot() = tst.get('antes2') and (public.staff_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)->>'status') = 'APPROVED', 'pedido continua aprovado e nada mudou');
select public.register_entry(tst.get('loja')::uuid, tst.get('prod_o')::uuid, 8, 8);
reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.put('sale_o', (public.staff_convert_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'pix'))->>'sale_id');
select tst.ok((public.staff_convert_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'pix'))->>'sale_id' = tst.get('sale_o'), 'converter de novo devolve a mesma venda');
reset role;
select tst.ok((select total = 75 and discount = 5 and channel = 'revenda' and representative_id = tst.get('rep1')::uuid and customer_id = tst.get('cli')::uuid
                 from public.sales where id = tst.get('sale_o')::uuid), 'venda preserva valores, cliente e representante');
select tst.ok((select quantity from public.stock_balances where product_id = tst.get('prod_o')::uuid) = 6
  and (select count(*) from public.sales where notes like 'Pedido #%') = 1, 'estoque baixado uma única vez');
set role authenticated;
select tst.throws($$select public.staff_advance_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'APPROVED')$$, 'inválida', 'situação não volta');
select public.staff_advance_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'SHIPPED');
select public.staff_advance_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'DELIVERED');
select tst.throws($$select * from public.orders$$, 'permission denied', 'tabela de pedidos não é acessível direto');
reset role;

-- cancelar a venda cancela o pedido
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.admin_cancel_order(tst.get('loja')::uuid, tst.get('o1')::uuid, 'desistiu')$$, 'cancele a venda', 'pedido com venda só cancela pela venda');
select public.cancel_sale(tst.get('loja')::uuid, tst.get('sale_o')::uuid, 'cliente desistiu');
select tst.ok((public.staff_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)->>'status') = 'CANCELLED', 'venda cancelada cancela o pedido');
select tst.ok((select count(*) from jsonb_array_elements(public.staff_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)->'events')) >= 10, 'histórico completo');

-- admin de outra loja
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select public.staff_get_order(tst.get('loja')::uuid, tst.get('o1')::uuid)$$, 'não tem acesso', 'outra loja não lê');
select tst.throws($$select public.staff_get_order(tst.get('outra_loja')::uuid, tst.get('o1')::uuid)$$, 'não encontrado', 'nem trocando o id da loja');
reset role;

-- toda função rep_* recusa quem não é representante
select tst.login('mae@acai.test');
set role authenticated;
do $$
declare f record; v_args text;
begin
  for f in select p.proname, p.proargtypes::oid[] as types from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname like 'rep\_%' order by 1 loop
    select string_agg(case when i = 1 then quote_literal(tst.get('loja')) else 'null' end || '::' || format_type(ty, null), ', ' order by i)
      into v_args from unnest(f.types) with ordinality as a(ty, i);
    perform tst.throws(format('select public.%I(%s)', f.proname, v_args), 'não tem acesso', format('admin não executa %s', f.proname));
  end loop;
end $$;
reset role;

-- pedidos aprovados para o teste de concorrência
select tst.login('rep@acai.test');
set role authenticated;
select tst.put('o2', (public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(2), true))->>'id');
reset role;
select 'pedidos: ok';
