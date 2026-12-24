-- Devolução parcial (migration 032). Roda depois de 15.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.item(p_sale text) returns uuid language sql security definer as $$
  select id from public.sale_items where sale_id = tst.get(p_sale)::uuid order by sort_order limit 1 $$;
grant execute on function tst.item(text) to authenticated;
create or replace function tst.ret(p_sale text, p_qty numeric, p_restock boolean default true, p_req uuid default null) returns jsonb language sql as $$
  select public.admin_register_return(tst.get('loja')::uuid, tst.get(p_sale)::uuid,
    jsonb_build_array(jsonb_build_object('sale_item_id', tst.item(p_sale), 'quantity', p_qty)), 'produto avariado', p_restock, p_req) $$;
grant execute on function tst.ret(text, numeric, boolean, uuid) to authenticated;
-- devolvido | recebido líquido | comissão líquida
create or replace function tst.rs(p_sale text) returns text language sql security definer as $$
  select returned_amount || '|' || received_amount || '|' ||
    (select coalesce(sum(commission_amount), 0)::numeric(14,2) from public.commissions where sale_id = s.id)
    from public.sales s where id = tst.get(p_sale)::uuid $$;
grant execute on function tst.rs(text) to authenticated;
create or replace function tst.stock() returns numeric language sql security definer as $$
  select quantity from public.stock_balances where product_id = tst.get('prod_c')::uuid $$;
grant execute on function tst.stock() to authenticated;

select tst.login('mae@acai.test');
set role authenticated;
do $$
declare v_id uuid;
begin
  insert into public.customers(store_id, name, city, state, address)
  values (tst.get('loja')::uuid, 'Cliente devolução', 'Santos', 'SP', 'Rua B, 2') returning id into v_id;
  perform tst.put('cd', v_id::text);
  perform public.admin_transfer_customers(tst.get('loja')::uuid, array[v_id], tst.get('rep1')::uuid);
end $$;
select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"first_purchase_rate": 15, "recurring_rate": 8}');

-- venda quitada: devolução reembolsa e reduz a comissão
select tst.put('d1', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cd', 100, null))->>'sale_id');
select tst.ok(tst.rs('d1') = '0.00|1500.00|78.75', 'antes da devolução');
select tst.put('est', tst.stock()::text);
select tst.put('kpi', (public.get_financials(tst.get('loja')::uuid, current_date - 1, current_date)->'kpis')::text);
select tst.put('rq', gen_random_uuid()::text);
select tst.ret('d1', 20, true, tst.get('rq')::uuid);
select tst.ret('d1', 20, true, tst.get('rq')::uuid);
select tst.ok(tst.rs('d1') = '300.00|1200.00|63.00', 'devolve 20%: reembolsa 300 e comissão cai para 63,00; reenvio não duplica');
select tst.ok(tst.stock() = tst.get('est')::numeric + 20, 'mercadoria volta ao estoque');
select tst.ok((select (k->>'revenue')::numeric = (tst.get('kpi')::jsonb->>'revenue')::numeric - 300
                  and (k->>'cogs')::numeric = (tst.get('kpi')::jsonb->>'cogs')::numeric - 195 and (k->>'returns')::numeric >= 300
                 from (select public.get_financials(tst.get('loja')::uuid, current_date - 1, current_date)->'kpis' k) x), 'financeiro desconta receita e custo');
select tst.throws($$select public.cancel_sale(tst.get('loja')::uuid, tst.get('d1')::uuid, 'teste')$$, 'tem devolução', 'venda com devolução não é cancelada');
select tst.ok(tst.stock() = tst.get('est')::numeric + 20, 'cancelamento barrado não mexe no estoque');
select tst.throws($$select tst.ret('d1', 81)$$, 'restam 80', 'não devolve mais que o vendido');
select tst.throws($$select public.admin_register_return(tst.get('loja')::uuid, tst.get('d1')::uuid, '[]', 'motivo')$$, 'O que|o que', 'sem itens');
select tst.ret('d1', 80);
select tst.ok(tst.rs('d1') = '1500.00|0.00|0.00', 'devolução total zera recebido e comissão');

-- a prazo, sem nada recebido: só abate o saldo
select tst.put('d2', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cd', 100))->>'sale_id');
select tst.ret('d2', 50, false);
select tst.ok(tst.rs('d2') = '750.00|0.00|0.00', 'sem recebimento não há reembolso');
select tst.ok((select open_amount = 750 from public.v_receivables where sale_id = tst.get('d2')::uuid), 'a receber cai para o novo saldo');
select tst.throws($$select tst.receive('d2', 750.01)$$, 'passa do saldo', 'não recebe o que foi devolvido');
select tst.receive('d2', 750);
select tst.ok(tst.rs('d2') = '750.00|750.00|21.00', 'comissão sobre o que sobrou (8% de 262,50)');
reset role;
select tst.ok((select paid_at is not null from public.sales where id = tst.get('d2')::uuid), 'quitada pelo novo total');
set role authenticated;

-- parcialmente recebida e comissão já paga: vira débito
select tst.put('d3', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cd', 100))->>'sale_id');
select tst.receive('d3', 750);
reset role;
update public.commissions set status = 'PAID', paid_amount = commission_amount where sale_id = tst.get('d3')::uuid;
set role authenticated;
select tst.ret('d3', 60);
select tst.ok(tst.rs('d3') = '900.00|600.00|16.80', 'reembolsa o excesso (150) e ajusta para 16,80');
select tst.ok((select count(*) = 1 and sum(commission_amount) = -4.20 from public.commissions
                where sale_id = tst.get('d3')::uuid and receipt_id is null and status = 'APPROVED'), 'comissão paga: diferença fica a compensar');
select tst.ok((select paid_amount = 21 from public.commissions where sale_id = tst.get('d3')::uuid and status = 'PAID'), 'o que foi pago continua registrado');

-- estorno de parcela numa venda com devolução
select tst.put('d4', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cd', 100))->>'sale_id');
select tst.receive('d4', 300);
select tst.ret('d4', 50);
select tst.ok(tst.rs('d4') = '750.00|300.00|8.40', 'proporção se mantém');
select public.reverse_sale_receipt(tst.get('loja')::uuid, (select id from public.sale_receipts where sale_id = tst.get('d4')::uuid and amount = 300), 'engano');
select tst.ok(tst.rs('d4') = '750.00|0.00|0.00', 'estorno zera a comissão');
-- o reembolso não é estornável
select tst.throws($$select public.reverse_sale_receipt(tst.get('loja')::uuid, (select id from public.sale_receipts where sale_id = tst.get('d3')::uuid and return_id is not null), 'x y z')$$, 'não pode ser estornado', 'reembolso não é estornado');

-- arredondamento: devoluções em partes fecham o total
select tst.put('d5', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cd', 3, null, null, 10))->>'sale_id');
select tst.ret('d5', 1); select tst.ret('d5', 1); select tst.ret('d5', 1);
select tst.ok(tst.rs('d5') = '35.00|0.00|0.00', 'três partes somam o total da venda com desconto');
reset role;

-- ---------- permissões ----------
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select tst.ret('d2', 1)$$, 'Apenas administradores', 'operador não registra devolução');
select tst.ok((select count(*) > 0 from public.sale_returns), 'operador consulta devoluções');
reset role;
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.sale_returns) and (select count(*) = 0 from public.sale_return_items), 'representante não lê devoluções');
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.sale_returns where store_id = tst.get('loja')::uuid), 'outra loja não lê');
select tst.throws($$select tst.ret('d2', 1)$$, 'não tem acesso', 'outra loja não devolve');
reset role;
