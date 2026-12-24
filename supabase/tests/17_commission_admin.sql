-- Aprovação, pagamentos e consultas (migration 033). Roda depois de 16.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.bal() returns text language sql security definer as $$
  select coalesce(sum(commission_amount - paid_amount) filter (where status = 'PENDING'), 0)::numeric(14,2) || '|' ||
         coalesce(sum(commission_amount - paid_amount) filter (where status = 'APPROVED'), 0)::numeric(14,2) || '|' ||
         coalesce(sum(paid_amount), 0)::numeric(14,2)
    from public.commissions where representative_id = tst.get('rp')::uuid $$;
create or replace function tst.ids(p_sale text) returns uuid[] language sql security definer as $$
  select array_agg(id) from public.commissions where sale_id = tst.get(p_sale)::uuid $$;
create or replace function tst.pay(p_amount numeric, p_req uuid default null) returns jsonb language sql as $$
  select public.admin_create_commission_payment(tst.get('loja')::uuid, tst.get('rp')::uuid, p_amount, 'pix', null, 'ref', null, p_req) $$;
grant execute on function tst.bal(), tst.ids(text), tst.pay(numeric, uuid) to authenticated;

-- representante novo, sem saldo de outros testes
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_save_representative(tst.get('loja')::uuid, null, 'Paga Teste', 'paga@acai.test', '11999990009');
select tst.put('rp', (select id::text from public.representatives where email = 'paga@acai.test'));
do $$
declare v_id uuid;
begin
  insert into public.customers(store_id, name, city, state, address)
  values (tst.get('loja')::uuid, 'Cliente pagamento', 'Santos', 'SP', 'Rua C, 3') returning id into v_id;
  perform tst.put('cp', v_id::text);
  perform public.admin_transfer_customers(tst.get('loja')::uuid, array[v_id], tst.get('rp')::uuid);
end $$;
select tst.put('p1', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cp', 100, null))->>'sale_id');  -- 78,75
select tst.put('p2', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cp', 100, null))->>'sale_id');  -- 42,00 (recompra 8%)
select tst.ok(tst.bal() = '120.75|0.00|0.00', 'nasce pendente');
select tst.throws($$select tst.pay(1)$$, 'saldo aprovado', 'pendente não se paga');
select tst.ok(public.admin_approve_commissions(tst.get('loja')::uuid, tst.ids('p1') || tst.ids('p2')) = 2, 'aprova as duas');
select tst.ok(public.admin_approve_commissions(tst.get('loja')::uuid, tst.ids('p1')) = 0, 'aprovar de novo não faz nada');
select tst.throws($$select tst.pay(120.76)$$, 'saldo aprovado', 'não paga acima do saldo');
select tst.put('rq', gen_random_uuid()::text);
select tst.put('pg1', tst.pay(100, tst.get('rq')::uuid)->>'payment_id');
select tst.pay(100, tst.get('rq')::uuid);
select tst.ok(tst.bal() = '0.00|20.75|100.00', 'pagamento parcial quita a mais antiga e parte da outra; reenvio não duplica');
select tst.ok((select count(*) = 2 and sum(allocated_amount) = 100 from public.commission_payment_items where commission_payment_id = tst.get('pg1')::uuid), 'alocação em duas comissões');
select tst.put('pg2', tst.pay(20.75)->>'payment_id');
select tst.ok(tst.bal() = '0.00|0.00|120.75' and (select count(*) = 2 from public.commissions where representative_id = tst.get('rp')::uuid and status = 'PAID'), 'comissão paga em duas parcelas');
select tst.throws($$select public.admin_cancel_commission(tst.get('loja')::uuid, (tst.ids('p1'))[1], 'engano')$$, 'já tem comissão paga', 'não cancela comissão paga');
select public.admin_cancel_commission_payment(tst.get('loja')::uuid, tst.get('pg2')::uuid, 'pix não saiu');
select tst.ok(tst.bal() = '0.00|20.75|100.00', 'cancelar pagamento devolve o saldo');
select tst.throws($$select public.admin_cancel_commission_payment(tst.get('loja')::uuid, tst.get('pg2')::uuid, 'de novo')$$, 'já está cancelado', 'não cancela duas vezes');

-- débito de devolução é descontado no próximo pagamento
select public.admin_register_return(tst.get('loja')::uuid, tst.get('p1')::uuid,
  jsonb_build_array(jsonb_build_object('sale_item_id', tst.item('p1'), 'quantity', 20)), 'avaria');  -- -15,75
select tst.ok(tst.bal() = '0.00|5.00|100.00', 'saldo desconta o débito');
select tst.throws($$select tst.pay(5.01)$$, 'saldo aprovado', 'limite já líquido do débito');
select tst.pay(5);
select tst.ok(tst.bal() = '0.00|0.00|105.00', 'débito compensado');

-- cancelar: vale para a venda toda, inclusive parcelas futuras
select tst.put('p3', public.create_sale(tst.get('loja')::uuid, tst.com_sale('cp', 100))->>'sale_id');
select tst.receive('p3', 750);
select tst.throws($$select public.admin_cancel_commission(tst.get('loja')::uuid, (tst.ids('p3'))[1], '')$$, 'justificativa', 'exige justificativa');
select public.admin_cancel_commission(tst.get('loja')::uuid, (tst.ids('p3'))[1], 'venda interna');
select tst.receive('p3', 750);
select public.admin_register_return(tst.get('loja')::uuid, tst.get('p3')::uuid,
  jsonb_build_array(jsonb_build_object('sale_item_id', tst.item('p3'), 'quantity', 10)), 'avaria');
select tst.ok((select bool_and(status = 'CANCELLED') from public.commissions where sale_id = tst.get('p3')::uuid), 'tudo da venda cancelada nasce cancelado');
select tst.ok(tst.bal() = '0.00|0.00|105.00', 'cancelada não entra no saldo');
select tst.throws($$select public.admin_cancel_commission(tst.get('loja')::uuid, (tst.ids('p3'))[1], 'de novo')$$, 'já está cancelada', 'não cancela duas vezes');

-- consultas
select tst.ok((select jsonb_array_length(public.admin_list_commissions(tst.get('loja')::uuid, jsonb_build_object('representative', tst.get('rp'), 'status', 'PAID'))) >= 2), 'lista filtrada');
select tst.ok((select x->'sale'->>'total' = '1500.00' and jsonb_array_length(x->'events') >= 3 and jsonb_array_length(x->'payments') >= 1 and x->'policy'->>'inactive_days' = '90'
                 from public.admin_get_commission(tst.get('loja')::uuid, (tst.ids('p1'))[1]) x), 'detalhe com memória, eventos e pagamentos');
select tst.ok(jsonb_array_length(public.admin_list_commission_payments(tst.get('loja')::uuid, tst.get('rp')::uuid)) = 3, 'histórico de pagamentos');
select tst.ok((select (d->>'paid')::numeric = 105 and (x->>'generated')::numeric = 105 and (x->>'approved')::numeric = 0
                 from public.admin_get_commission_dashboard(tst.get('loja')::uuid, current_date - 1, current_date + 1) d,
                      jsonb_array_elements(d->'by_representative') x where x->>'name' = 'Paga Teste'), 'painel por representante');
select tst.throws($$delete from public.commission_payments$$, 'permission denied', 'pagamento não se apaga');
reset role;

select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select tst.pay(1)$$, 'Apenas administradores', 'operador não paga');
select tst.throws($$select public.admin_get_commission_dashboard(tst.get('loja')::uuid, current_date, current_date)$$, 'Apenas administradores', 'operador não vê painel');
select tst.ok((select count(*) = 0 from public.commission_payments), 'operador não lê pagamentos');
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select public.admin_approve_commissions(tst.get('loja')::uuid, '{}')$$, 'não tem acesso', 'outra loja não aprova');
select tst.throws($$select public.admin_get_commission('00000000-0000-0000-0000-0000000000b2', (tst.ids('p1'))[1])$$, 'não encontrada', 'nem abre comissão alheia pela própria loja');
reset role;
