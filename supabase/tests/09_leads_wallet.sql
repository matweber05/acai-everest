-- Leads, representantes e carteira (migrations 024–025). Roda depois de 08.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.lead_data(p_wa text, p_cnpj text default null, p_name text default 'Açaí do Zé') returns jsonb language sql as $$
  select jsonb_build_object('contact_name', 'José Silva', 'business_name', p_name, 'whatsapp', p_wa, 'cnpj', p_cnpj) $$;
grant execute on function tst.lead_data(text, text, text) to authenticated;

select tst.put('rep1', (select id::text from public.representatives where email = 'rep@acai.test'));
select tst.put('rep_b', (select id::text from public.representatives where email = 'repb@x.com'));

-- ---------- cadastro de representantes ----------
select tst.login('mae@acai.test');
set role authenticated;
select tst.put('rep3', public.admin_save_representative(tst.get('loja')::uuid, null, 'Caio Costa', 'caio@acai.test', '11 90000-0000')::text);
select tst.ok((select x->>'status' from jsonb_array_elements(public.admin_list_representatives(tst.get('loja')::uuid)) x where x->>'id' = tst.get('rep3')) = 'pending', 'representante convidado fica pendente');
select tst.throws($$select public.admin_save_representative(tst.get('loja')::uuid, null, 'Outro', 'CAIO@acai.test')$$, 'Já existe', 'e-mail repetido');
select tst.throws($$select public.admin_save_representative(tst.get('loja')::uuid, null, 'Dona', 'mae@acai.test')$$, 'outro perfil', 'admin não vira representante pelo cadastro');
select tst.ok((select count(*) from public.representatives where email = 'mae@acai.test') = 0, 'cadastro recusado não deixa resto');
select public.admin_set_representative_active(tst.get('loja')::uuid, tst.get('rep3')::uuid, false);
select tst.throws($$select public.admin_assign_leads(tst.get('loja')::uuid, '{}', tst.get('rep3')::uuid)$$, 'inativo', 'não atribui a inativo');
select public.admin_set_representative_active(tst.get('loja')::uuid, tst.get('rep3')::uuid, true);
reset role;
insert into auth.users(email, raw_user_meta_data) values ('caio@acai.test', '{"full_name":"Outro Nome"}');
select tst.ok((select user_id is not null and name = 'Caio Costa' from public.representatives where id = tst.get('rep3')::uuid), 'conta criada liga ao cadastro e preserva o nome');

-- ---------- distribuição ----------
set role authenticated;
select tst.put('la', public.admin_create_lead(tst.get('loja')::uuid, tst.lead_data('11 91111-0001', '11.444.777/0001-61'), tst.get('rep1')::uuid)::text);
select tst.ok(public.admin_assign_leads(tst.get('loja')::uuid, array[tst.get('lead_novo')::uuid], tst.get('rep1')::uuid) = 1, 'admin atribui lead do site');
select tst.throws($$select public.admin_assign_leads(tst.get('loja')::uuid, array[tst.get('lead_novo')::uuid], tst.get('rep_b')::uuid)$$, 'inválido', 'não atribui a representante de outra loja');
select tst.throws($$select public.admin_create_lead(tst.get('loja')::uuid, tst.lead_data('11911110001'))$$, 'em atendimento', 'não duplica lead aberto');
select tst.throws($$select public.admin_create_lead(tst.get('loja')::uuid, tst.lead_data('123'))$$, 'WhatsApp', 'valida WhatsApp');
reset role;

-- ---------- portal do representante ----------
select tst.login('rep@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.rep_list_leads(tst.get('loja')::uuid)) = 2, 'representante vê só os seus 2 leads');
select tst.ok(not exists (select 1 from jsonb_array_elements(public.rep_list_leads(tst.get('loja')::uuid)) x where x ? 'internal_note'), 'sem observação interna do admin');
select tst.put('lr', public.rep_create_lead(tst.get('loja')::uuid, tst.lead_data('11 92222-0002'))::text);
select public.rep_update_lead(tst.get('loja')::uuid, tst.get('lr')::uuid, tst.lead_data('11 92222-0002', null, 'Açaí Novo Nome'), 'waiting');
select public.rep_add_lead_note(tst.get('loja')::uuid, tst.get('lr')::uuid, 'Liguei hoje');
select tst.ok((select count(*) from jsonb_array_elements(public.rep_lead_history(tst.get('loja')::uuid, tst.get('lr')::uuid))) = 3, 'histórico: criação, status e observação');
select tst.throws($$select public.rep_update_lead(tst.get('loja')::uuid, tst.get('lr')::uuid, tst.lead_data('11922220002'), 'won')$$, 'convertido', 'não marca convertido sem cadastrar cliente');
select tst.throws($$select public.rep_update_lead(tst.get('loja')::uuid, tst.get('lead')::uuid, tst.lead_data('11922220002'), 'lost')$$, 'não encontrado', 'não altera lead de outro');
select tst.throws($$select public.rep_lead_history(tst.get('loja')::uuid, tst.get('lead')::uuid)$$, 'não encontrado', 'não lê histórico de outro');
select tst.throws($$select public.rep_update_lead(tst.get('loja')::uuid, tst.get('lead_novo')::uuid, tst.lead_data('11955554444'), 'contacted')$$, 'vindos do site', 'lead do site mantém campos obrigatórios');
select tst.throws($$select public.rep_list_leads(tst.get('outra_loja')::uuid)$$, 'não tem acesso', 'não usa outra loja');

-- conversão
select tst.throws($$select public.rep_convert_lead(tst.get('loja')::uuid, tst.get('lr')::uuid, '{"name":"Sem Doc"}')$$, 'CPF ou CNPJ', 'representante precisa informar documento');
select tst.put('cli', (public.rep_convert_lead(tst.get('loja')::uuid, tst.get('la')::uuid, '{"name":"Zé Açaí Ltda","document":"11.444.777/0001-61","city":"Santos","state":"sp"}'))->>'id');
select tst.throws($$select public.rep_convert_lead(tst.get('loja')::uuid, tst.get('la')::uuid, '{"name":"X","document":"11444777000161"}')$$, 'já foi convertido', 'não converte duas vezes');
-- CNPJ que já é cliente sem representante (criado no teste 07)
select tst.throws($$select public.rep_convert_lead(tst.get('loja')::uuid, tst.get('lr')::uuid, '{"name":"X Ltda","document":"11222333000181"}')$$, 'Fale com o administrador', 'não assume cliente existente');
select tst.ok(jsonb_array_length(public.rep_list_customers(tst.get('loja')::uuid)) = 1, 'carteira tem só o cliente dele');
select public.rep_update_customer(tst.get('loja')::uuid, tst.get('cli')::uuid, '{"contact_name":"Zé","city":"Santos","state":"SP","name":"Ignorado","document":"0"}');
reset role;
select tst.ok((select representative_id = tst.get('rep1')::uuid and lead_id = tst.get('la')::uuid and name = 'Zé Açaí Ltda' and document = '11444777000161' and state = 'SP'
                 from public.customers where id = tst.get('cli')::uuid), 'cliente preserva representante e lead; nome e documento intactos');
select tst.ok((select status = 'won' and converted_at is not null and converted_by is not null from public.b2b_leads where id = tst.get('la')::uuid), 'conversão registra data e usuário');

-- venda direta lançada pela equipe fica marcada com o representante
select tst.login('func@acai.test');
set role authenticated;
select tst.put('prod_v', (select id::text from public.products where sku = 'ULTIMO'));
select tst.put('venda', (public.create_sale(tst.get('loja')::uuid, jsonb_build_object('customer_id', tst.get('cli'), 'items',
  jsonb_build_array(jsonb_build_object('product_id', tst.get('prod_v'), 'quantity', 1)))))->>'sale_id');
select tst.throws($$update public.customers set representative_id = null where id = tst.get('cli')::uuid$$, 'permission denied', 'operador não mexe na carteira');
reset role;
select tst.ok((select representative_id = tst.get('rep1')::uuid from public.sales where id = tst.get('venda')::uuid), 'venda gravada com o representante');

select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select jsonb_array_length(x) = 1 and not (x->0 ? 'cost_total') and not (x->0 ? 'paid_at')
                 from public.rep_customer_orders(tst.get('loja')::uuid, tst.get('cli')::uuid) x), 'histórico de pedidos sem custo nem pagamento');
reset role;

-- outro representante não vê nada disso
select tst.login('caio@acai.test');
set role authenticated;
select tst.ok(jsonb_array_length(public.rep_list_leads(tst.get('loja')::uuid)) = 0 and jsonb_array_length(public.rep_list_customers(tst.get('loja')::uuid)) = 0, 'carteiras isoladas');
select tst.throws($$select public.rep_customer_orders(tst.get('loja')::uuid, tst.get('cli')::uuid)$$, 'não encontrado', 'não lê pedidos de outro');
select tst.throws($$select public.rep_update_customer(tst.get('loja')::uuid, tst.get('cli')::uuid, '{}')$$, 'não encontrado', 'não altera cliente de outro');
reset role;

-- transferência
select tst.login('mae@acai.test');
set role authenticated;
select tst.ok(public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], tst.get('rep3')::uuid) = 1, 'admin transfere cliente');
select tst.throws($$select public.admin_transfer_customers(tst.get('loja')::uuid, array[tst.get('cli')::uuid], tst.get('rep_b')::uuid)$$, 'inválido', 'não transfere para outra loja');
select tst.throws($$select public.rep_list_leads(tst.get('loja')::uuid)$$, 'não tem acesso', 'funções do representante recusam admin');
reset role;
select tst.ok(exists (select 1 from public.commercial_activities where customer_id = tst.get('cli')::uuid and kind = 'transfer'), 'transferência registrada');
select tst.ok((select representative_id = tst.get('rep1')::uuid from public.sales where id = tst.get('venda')::uuid), 'venda antiga continua com quem vendeu');

-- lead lançado à mão não bloqueia o envio do mesmo contato pelo site
set role anon;
select public.submit_b2b_lead('José Silva', '11922220002', 'jose@x.com', 'Açaí do Zé', null, 'acaiteria', 'Santos', 'SP', 'operating', 'unknown', null, true, 'v1');
reset role;
select tst.ok(exists (select 1 from public.b2b_leads where email = 'jose@x.com' and origin = 'landing'), 'envio do site é gravado');
select 'leads e carteira: ok';
