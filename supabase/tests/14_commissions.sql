-- Motor de comissão (migration 031). Roda depois de 13.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.com_sale(p_cli text, p_qty numeric, p_due date default current_date + 30, p_at timestamptz default null, p_discount numeric default 0)
returns jsonb language sql as $$
  select jsonb_build_object('customer_id', tst.get(p_cli), 'channel', 'revenda', 'due_date', p_due, 'sold_at', p_at, 'discount', p_discount,
    'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_c'), 'quantity', p_qty, 'unit_price', 15))) $$;
grant execute on function tst.com_sale(text, numeric, date, timestamptz, numeric) to authenticated;
-- tipo | percentual | recebido | lucro | comissão líquida (soma de todas as linhas)
create or replace function tst.com(p_sale text) returns text language sql security definer as $$
  select coalesce((select commission_type || '|' || commission_rate from public.sale_commission_terms where sale_id = tst.get(p_sale)::uuid), 'sem') || '|' ||
    (select coalesce(sum(received_amount), 0)::numeric(14,2) || '|' || coalesce(sum(gross_profit_amount), 0)::numeric(14,2) || '|' ||
            coalesce(sum(commission_amount), 0)::numeric(14,2) || '|' || count(*) from public.commissions where sale_id = tst.get(p_sale)::uuid) $$;
grant execute on function tst.com(text) to authenticated;
create or replace function tst.receive(p_sale text, p_amount numeric) returns void language sql as $$
  select public.register_sale_receipt(tst.get('loja')::uuid, tst.get(p_sale)::uuid, p_amount) $$;
grant execute on function tst.receive(text, numeric) to authenticated;

select tst.login('mae@acai.test');
set role authenticated;
insert into public.products(store_id, sku, name, item_type, unit_id, sale_price)
values (tst.get('loja')::uuid, 'COMIS', 'Produto de comissão', 'resale', tst.get('un')::uuid, 15);
select tst.put('prod_c', (select id::text from public.products where sku = 'COMIS'));
select public.register_entry(tst.get('loja')::uuid, tst.get('prod_c')::uuid, 2000, 9.75);
do $$
declare n text; v_id uuid;
begin
  foreach n in array array['c1', 'c2', 'c3', 'c4', 'c5', 'c6', 'csem', 'cconc'] loop
    insert into public.customers(store_id, name, city, state, address)
    values (tst.get('loja')::uuid, 'Comissão ' || n, 'Santos', 'SP', 'Rua A, 1') returning id into v_id;
    perform tst.put(n, v_id::text);
    if n <> 'csem' then perform public.admin_transfer_customers(tst.get('loja')::uuid, array[v_id], tst.get('rep1')::uuid); end if;
  end loop;
end $$;
select tst.ok((select first_purchase_rate = 15 and recurring_rate = 8 and reactivation_rate = 12 and inactive_days = 90 and enabled
                 from public.commission_policies where store_id = tst.get('loja')::uuid and representative_id is null),
  'política padrão 15/8/12, 90 dias');

-- ---------- exemplo da SPEC ----------
select tst.put('v1', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c1', 100))->>'sale_id');
select tst.ok(tst.com('v1') = 'FIRST_PURCHASE|15.00|0.00|0.00|0.00|0', 'venda sem recebimento não gera comissão');
select tst.put('req', gen_random_uuid()::text);
select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('v1')::uuid, 750, p_request_id => tst.get('req')::uuid);
select public.register_sale_receipt(tst.get('loja')::uuid, tst.get('v1')::uuid, 750, p_request_id => tst.get('req')::uuid);
select tst.ok(tst.com('v1') = 'FIRST_PURCHASE|15.00|750.00|262.50|39.38|1', 'metade recebida: 39,38; reenvio não duplica');
select tst.receive('v1', 750);
select tst.ok(tst.com('v1') = 'FIRST_PURCHASE|15.00|1500.00|525.00|78.75|2', 'quitada: parcelas somam 78,75 exatos');

-- parcelas pequenas não perdem centavo
select tst.put('v2', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c1', 100))->>'sale_id');
do $$ begin for i in 1..7 loop perform tst.receive('v2', 200); end loop; perform tst.receive('v2', 100); end $$;
select tst.ok(tst.com('v2') = 'RECURRING|8.00|1500.00|525.00|42.00|8', 'recompra 8%, oito parcelas somam 42,00');

-- à vista e desconto
select tst.put('v3', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c2', 100, null, null, 100))->>'sale_id');
select tst.ok(tst.com('v3') = 'FIRST_PURCHASE|15.00|1400.00|425.00|63.75|1', 'à vista gera na hora; desconto reduz a base');

-- reativação
select tst.put('velha', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c3', 1, current_date, now() - interval '100 days'))->>'sale_id');
select tst.put('v4', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c3', 100, null))->>'sale_id');
select tst.ok(tst.com('v4') = 'REACTIVATION|12.00|1500.00|525.00|63.00|1', 'reativado 12%');

-- venda sem representante, balcão e produtos de custos diferentes seguem normais
select tst.put('vsem', public.create_sale(tst.get('loja')::uuid, tst.com_sale('csem', 2, null))->>'sale_id');
select tst.ok(tst.com('vsem') = 'sem|0.00|0.00|0.00|0', 'cliente sem representante não gera comissão');
select tst.ok((public.create_sale(tst.get('loja')::uuid, jsonb_build_object('channel', 'balcao',
  'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_c'), 'quantity', 1, 'unit_price', 15))))->>'sale_id') is not null,
  'venda de balcão continua funcionando');
insert into public.products(store_id, sku, name, item_type, unit_id, sale_price)
values (tst.get('loja')::uuid, 'COMIS2', 'Outro custo', 'resale', tst.get('un')::uuid, 10),
       (tst.get('loja')::uuid, 'SEMCUSTO', 'Sem custo', 'resale', tst.get('un')::uuid, 50);
select public.register_entry(tst.get('loja')::uuid, (select id from public.products where sku = 'COMIS2'), 10, 4);
select public.register_entry(tst.get('loja')::uuid, (select id from public.products where sku = 'SEMCUSTO'), 10, 0);
select tst.put('vmix', public.create_sale(tst.get('loja')::uuid, jsonb_build_object('customer_id', tst.get('c4'), 'channel', 'revenda',
  'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_c'), 'quantity', 2, 'unit_price', 15),
    jsonb_build_object('product_id', (select id from public.products where sku = 'COMIS2'), 'quantity', 5, 'unit_price', 10))))->>'sale_id');
select tst.ok(tst.com('vmix') = 'FIRST_PURCHASE|15.00|80.00|40.50|6.08|1', 'soma os custos de cada item');

-- ---------- custo incompleto ----------
select tst.put('vsc', public.create_sale(tst.get('loja')::uuid, jsonb_build_object('customer_id', tst.get('c5'), 'channel', 'revenda',
  'items', jsonb_build_array(jsonb_build_object('product_id', (select id from public.products where sku = 'SEMCUSTO'), 'quantity', 2, 'unit_price', 50))))->>'sale_id');
select tst.ok(tst.com('vsc') = 'FIRST_PURCHASE|15.00|0.00|0.00|0.00|0', 'custo desconhecido não gera comissão');
select tst.ok(jsonb_array_length(public.admin_list_commission_pending(tst.get('loja')::uuid)) = 1, 'aparece nas pendências');
select tst.throws($$select public.admin_reprocess_commission(tst.get('loja')::uuid, tst.get('vsc')::uuid, 60)$$, 'justificativa', 'custo manual exige motivo');
select tst.ok(public.admin_reprocess_commission(tst.get('loja')::uuid, tst.get('vsc')::uuid, 60, 'nota do fornecedor') = 1, 'reprocessa');
select tst.ok(tst.com('vsc') = 'FIRST_PURCHASE|15.00|100.00|40.00|6.00|1', 'usa o custo informado');
select tst.ok(public.admin_reprocess_commission(tst.get('loja')::uuid, tst.get('vsc')::uuid) = 0, 'reprocessar de novo não duplica');
select tst.ok(jsonb_array_length(public.admin_list_commission_pending(tst.get('loja')::uuid)) = 0, 'pendências zeradas');

-- ---------- estorno e cancelamento ----------
select tst.put('r1', (select id::text from public.sale_receipts where sale_id = tst.get('v1')::uuid order by created_at limit 1));
select public.reverse_sale_receipt(tst.get('loja')::uuid, tst.get('r1')::uuid, 'devolvido');
select tst.ok(tst.com('v1') = 'FIRST_PURCHASE|15.00|750.00|262.50|39.37|3', 'estorno antes de pagar: linha negativa');
select tst.ok((select count(*) = 2 and sum(commission_amount) = 0 from public.commissions where sale_id = tst.get('v1')::uuid and status = 'REVERSED'),
  'o par estornado se anula');
select tst.receive('v1', 750);
select tst.ok(tst.com('v1') = 'FIRST_PURCHASE|15.00|1500.00|525.00|78.75|4', 'receber de novo volta aos 78,75');
reset role;
-- simula o pagamento ao representante (a tela de pagamentos é a etapa 4)
update public.commissions set status = 'PAID', paid_amount = commission_amount, paid_at = now() where sale_id = tst.get('v3')::uuid;
set role authenticated;
select public.cancel_sale(tst.get('loja')::uuid, tst.get('v3')::uuid, 'devolveu tudo');
select tst.ok((select count(*) = 1 from public.commissions where sale_id = tst.get('v3')::uuid and status = 'PAID' and commission_amount = 63.75)
  and (select count(*) = 1 from public.commissions where sale_id = tst.get('v3')::uuid and status = 'APPROVED' and commission_amount = -63.75),
  'cancelada depois de paga: fica o débito a compensar, o pago não é apagado');
select public.cancel_sale(tst.get('loja')::uuid, tst.get('v4')::uuid, 'cliente desistiu');
select tst.ok((select bool_and(status = 'REVERSED') and sum(commission_amount) = 0 from public.commissions where sale_id = tst.get('v4')::uuid), 'cancelada antes de pagar: anulada');
select tst.ok((select count(*) >= 3 from public.commission_events e join public.commissions m on m.id = e.commission_id where m.sale_id = tst.get('v4')::uuid), 'histórico registrado');

-- ---------- políticas ----------
select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"recurring_rate": 10}');
select tst.put('v5', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c1', 100, null))->>'sale_id');
select tst.ok(tst.com('v5') = 'RECURRING|10.00|1500.00|525.00|52.50|1', 'percentual novo vale para venda nova');
select tst.ok(tst.com('v2') = 'RECURRING|8.00|1500.00|525.00|42.00|8', 'comissão antiga não muda');
select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"first_purchase_rate": 20}', tst.get('rep1')::uuid);
select tst.put('v6', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c6', 100, null))->>'sale_id');
select tst.ok(tst.com('v6') = 'FIRST_PURCHASE|20.00|1500.00|525.00|105.00|1', 'exceção do representante');
select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"enabled": false}', tst.get('rep1')::uuid);
select tst.put('voff', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c6', 2, null))->>'sale_id');
select tst.ok(tst.com('voff') = 'sem|0.00|0.00|0.00|0', 'comissão desligada para o representante');
select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"inherit": true}', tst.get('rep1')::uuid);
select tst.put('vinh', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c6', 2, null))->>'sale_id');
select tst.ok(tst.com('vinh') like 'RECURRING|10.00|%', 'volta a seguir a política da loja');
select tst.throws($$select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"recurring_rate": 101}')$$, 'percentuais', 'percentual inválido');
select tst.throws($$update public.commissions set commission_amount = 1$$, 'permission denied', 'nem o admin edita direto');
select tst.throws($$insert into public.commission_policies(store_id) values (tst.get('loja')::uuid)$$, 'permission denied', 'política só pela função');

-- pedido convertido depois de o cliente trocar de carteira: vale o representante do pedido
reset role;
select tst.put('rep2id', (select r.id::text from public.representatives r join auth.users u on u.id = r.user_id where u.email = 'caio@acai.test' and r.store_id = tst.get('loja')::uuid));
select tst.login('rep@acai.test');
set role authenticated;
select tst.put('pedc', (public.rep_save_order(tst.get('loja')::uuid, null, jsonb_build_object('customer_id', tst.get('c2'),
  'items', jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_c'), 'quantity', 4))), true))->>'id');
reset role;
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_review_order(tst.get('loja')::uuid, tst.get('pedc')::uuid, 'approve');
select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('c2')::uuid], tst.get('rep2id')::uuid);
select tst.put('vped', public.staff_convert_order(tst.get('loja')::uuid, tst.get('pedc')::uuid, 'pix')->>'sale_id');
select tst.ok((select representative_id = tst.get('rep1')::uuid from public.commissions where sale_id = tst.get('vped')::uuid), 'comissão fica com o representante do pedido');
select tst.ok((select count(*) = 1 from public.commissions where sale_id = tst.get('v6')::uuid and representative_id = tst.get('rep1')::uuid), 'troca de carteira não mexe em comissão gerada');

-- venda anterior ao módulo (sem termos) nunca gera
select tst.put('antiga', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c6', 1))->>'sale_id');
reset role;
delete from public.sale_commission_terms where sale_id = tst.get('antiga')::uuid;
set role authenticated;
select tst.receive('antiga', 15);
select tst.ok(tst.com('antiga') = 'sem|0.00|0.00|0.00|0', 'venda sem termos não gera comissão');
select tst.put('ped', public.create_sale(tst.get('loja')::uuid, tst.com_sale('c1', 1))->>'sale_id');
reset role;

-- ---------- segurança ----------
select tst.login('func@acai.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.commissions) and (select count(*) = 0 from public.commission_policies)
  and (select count(*) = 0 from public.sale_commission_terms), 'operador não vê comissões nem percentuais');
select tst.throws($$select public.admin_save_commission_policy(tst.get('loja')::uuid, '{}')$$, 'Apenas administradores', 'operador não altera percentual');
-- mas o recebimento dele gera a comissão
select tst.receive('ped', 15);
reset role;
select tst.ok((select count(*) = 1 from public.commissions where sale_id = tst.get('ped')::uuid), 'recebimento do operador gera comissão');
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.commissions) and (select count(*) = 0 from public.commission_policies), 'representante não lê as tabelas');
select tst.throws($$select public.admin_save_commission_policy(tst.get('loja')::uuid, '{"recurring_rate": 100}')$$, 'não tem acesso', 'representante não altera percentual');
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.ok((select count(*) = 0 from public.commissions where store_id = tst.get('loja')::uuid), 'outra loja não lê');
select tst.throws($$select public.admin_list_commission_pending(tst.get('loja')::uuid)$$, 'não tem acesso', 'outra loja não consulta');
reset role;
