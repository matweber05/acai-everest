-- Inteligência Comercial (migration 047). Usa uma loja própria para os números serem exatos.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

insert into auth.users(email, raw_user_meta_data) values
  ('intel@loja.test', '{"full_name":"Ivo Admin"}'), ('iop@loja.test', '{}'), ('irep@loja.test', '{"full_name":"Rui Vendedor"}');
insert into public.stores(id, name) values ('00000000-0000-0000-0000-0000000000c3', 'Loja Inteligência');
insert into public.store_members(store_id, user_id, role)
select '00000000-0000-0000-0000-0000000000c3', id,
       (case email when 'intel@loja.test' then 'admin' when 'iop@loja.test' then 'operator' else 'representative' end)::public.member_role
  from auth.users where email in ('intel@loja.test', 'iop@loja.test', 'irep@loja.test');
select public._seed_store_defaults('00000000-0000-0000-0000-0000000000c3');
select tst.put('s', '00000000-0000-0000-0000-0000000000c3');
select tst.put('rep', (select id::text from public.representatives where store_id = tst.get('s')::uuid));

create or replace function tst.cli(p_name text, p_active boolean default true) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.customers(store_id, name, active) values (tst.get('s')::uuid, p_name, p_active) returning id into v;
  perform tst.put(p_name, v::text);
  return v;
end $$;
create or replace function tst.buy(p_name text, p_days_ago int, p_value numeric) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.sales(store_id, number, sold_at, subtotal, total, channel, customer_id)
  values (tst.get('s')::uuid, (select coalesce(max(number), 0) + 1 from public.sales where store_id = tst.get('s')::uuid),
          now() - make_interval(days => p_days_ago), p_value, p_value, 'revenda', tst.get(p_name)::uuid) returning id into v;
  return v;
end $$;
-- alertas abertos do cliente, ex.: 'inactive:medium'
create or replace function tst.open(p_name text) returns text language sql as $$
  select coalesce(string_agg(kind || ':' || priority, ',' order by kind), '') from public.sales_opportunities
   where customer_id = tst.get(p_name)::uuid and status in ('new', 'viewed', 'in_progress') $$;
create or replace function tst.refresh() returns void language sql as $$ select public._intel_refresh(tst.get('s')::uuid) $$;

select tst.cli('parado'), tst.cli('recente'), tst.cli('semhist'), tst.cli('inativo', false), tst.cli('proximo'),
       tst.cli('atrasado'), tst.cli('poucos'), tst.cli('queda'), tst.cli('alta'), tst.cli('orcado');
select tst.buy('parado', 31, 100), tst.buy('recente', 10, 100), tst.buy('inativo', 90, 100);
select tst.buy('proximo', d, 100) from unnest(array[38, 28, 18, 8]) d;              -- intervalos de 10, previsão em 2 dias
select tst.buy('atrasado', d, 100) from unnest(array[50, 40, 30, 20]) d;            -- previsão há 10 dias
select tst.buy('poucos', d, 100) from unnest(array[40, 30, 20]) d;                  -- só 2 intervalos
select tst.buy('queda', 50, 300), tst.buy('queda', 40, 300), tst.buy('queda', 5, 200);
select tst.buy('alta', 45, 100), tst.buy('alta', 12, 150), tst.buy('alta', 2, 150);

-- ---------- nada é gravado sem pedir ----------
select tst.ok((select count(*) from public.sales_opportunities where store_id = tst.get('s')::uuid) = 0, 'atualização automática nasce desligada');
select tst.login('intel@loja.test');
set role authenticated;
select tst.ok((public.admin_intel_preview(tst.get('s')::uuid)->>'total')::int > 0, 'prévia calcula');
select tst.ok((public.intel_list(tst.get('s')::uuid)->>'total')::int = 0, 'prévia não grava');
select public.admin_intel_refresh(tst.get('s')::uuid);
reset role;

-- ---------- regras ----------
select tst.ok(tst.open('parado') = 'inactive:medium', 'sem compra há 31 dias gera alerta');
select tst.ok(tst.open('recente') = '', 'compra há 10 dias não gera');
select tst.ok(tst.open('semhist') = '' and tst.open('inativo') = '', 'sem histórico ou inativo não gera');
select tst.ok(tst.open('proximo') like '%repurchase:medium%', 'próximo da recompra');
select tst.ok((select evidence->>'median_days' = '10' and evidence->>'intervals' = '3' from public.sales_opportunities
                where customer_id = tst.get('proximo')::uuid and kind = 'repurchase'), 'mediana e intervalos na evidência');
select tst.ok(tst.open('atrasado') like '%repurchase:high%', 'recompra atrasada é prioridade alta');
select tst.ok(tst.open('poucos') not like '%repurchase%', 'histórico insuficiente não gera previsão');
select tst.ok(tst.open('queda') = 'drop:high', 'queda de 67% é alta');
select tst.ok((select evidence->'previous'->>'value' = '600.00' and evidence->'current'->>'value' = '200.00' and evidence->>'value_pct' = '-66.7'
                 and evidence->'previous'->>'orders' = '2' and evidence->'current'->>'orders' = '1'
                 from public.sales_opportunities where customer_id = tst.get('queda')::uuid and kind = 'drop'), 'números da queda');
select tst.ok(tst.open('alta') = 'rise:opportunity', 'aumento de consumo');

-- ---------- idempotência ----------
select tst.put('n', (select count(*)::text from public.sales_opportunities));
select tst.put('ev', (select count(*)::text from public.sales_opportunity_events));
select tst.refresh(); select tst.refresh(); select tst.refresh();
select tst.ok((select count(*)::text from public.sales_opportunities) = tst.get('n')
          and (select count(*)::text from public.sales_opportunity_events) = tst.get('ev'), 'rodar várias vezes não duplica nada');

-- ---------- pedido não é compra ----------
insert into public.orders(store_id, number, customer_id, representative_id, status, subtotal, total)
values (tst.get('s')::uuid, 1, tst.get('parado')::uuid, tst.get('rep')::uuid, 'PENDING_APPROVAL', 50, 50);
select tst.refresh();
select tst.ok(tst.open('parado') = 'inactive:medium', 'pedido pendente não altera a última compra');

-- ---------- tratar e dispensar ----------
select tst.put('parado_op', (select id::text from public.sales_opportunities where customer_id = tst.get('parado')::uuid));
select tst.login('iop@loja.test');
set role authenticated;
select tst.ok((public.intel_get(tst.get('s')::uuid, tst.get('parado_op')::uuid))->>'status' = 'viewed', 'abrir marca como visto');
select tst.throws($$select public.intel_act(tst.get('s')::uuid, tst.get('parado_op')::uuid, 'dismiss', '{}')$$, 'motivo', 'dispensar exige motivo');
select public.intel_act(tst.get('s')::uuid, tst.get('parado_op')::uuid, 'contact', '{"note":"Liguei, volta semana que vem"}');
select tst.ok(jsonb_array_length((public.intel_customer(tst.get('s')::uuid, tst.get('parado')::uuid))->'contacts') = 1, 'contato entra no histórico do cliente');
select public.intel_act(tst.get('s')::uuid, tst.get('parado_op')::uuid, 'dismiss', '{"note":"Cliente sazonal"}');
select tst.throws($$select public.intel_act(tst.get('s')::uuid, tst.get('parado_op')::uuid, 'treat', '{}')$$, 'encerrada', 'não age em alerta encerrado');
select tst.throws($$select public.admin_intel_save_settings(tst.get('s')::uuid, '{"enabled":true}')$$, 'Apenas administradores', 'operador não muda as regras');
select tst.throws($$select * from public.sales_opportunities$$, 'permission denied', 'tabela não é lida direto');
reset role;
select tst.refresh();
select tst.ok(tst.open('parado') = '', 'dispensado não volta enquanto não houver compra nova');

-- ---------- compra resolve (atualização por evento) ----------
select tst.login('intel@loja.test');
set role authenticated;
select public.admin_intel_save_settings(tst.get('s')::uuid, '{"enabled":true}');
select tst.throws($$select public.admin_intel_save_settings(tst.get('s')::uuid, '{"drop_pct":0}')$$, 'fora do permitido', 'limite inválido');
reset role;
select tst.buy('atrasado', 0, 100);
select tst.ok(tst.open('atrasado') not like '%repurchase%' and tst.open('atrasado') not like '%inactive%', 'compra confirmada resolve a recompra no ato');
select tst.ok((select status = 'resolved' from public.sales_opportunities where customer_id = tst.get('atrasado')::uuid and kind = 'repurchase'), 'fica como resolvido');
update public.sales set status = 'cancelled' where customer_id = tst.get('atrasado')::uuid and sold_at > now() - interval '1 day';
select tst.ok(tst.open('atrasado') like '%repurchase:high%', 'venda cancelada reabre a condição');

-- ---------- orçamento ----------
select tst.login('iop@loja.test');
set role authenticated;
select tst.put('q1', public.intel_save_quote(tst.get('s')::uuid, jsonb_build_object('customer_id', tst.get('orcado'), 'amount', 1500,
  'sent_on', (current_date - 10)::text))::text);
select tst.put('q2', public.intel_save_quote(tst.get('s')::uuid, jsonb_build_object('customer_id', tst.get('orcado'), 'amount', 80))::text);
select tst.throws($$select public.intel_save_quote(tst.get('s')::uuid, jsonb_build_object('customer_id', tst.get('orcado'), 'amount', 0))$$, 'valor', 'orçamento sem valor');
reset role;
select tst.ok(tst.open('orcado') = 'quote:high', 'orçamento relevante parado gera alerta; o de hoje não');
select tst.login('iop@loja.test');
set role authenticated;
select public.intel_quote_status(tst.get('s')::uuid, tst.get('q1')::uuid, 'accepted');
reset role;
select tst.ok(tst.open('orcado') = '', 'orçamento aceito deixa de aparecer');
-- expirado é encerrado pela rotina
insert into public.sales_quotes(store_id, number, customer_id, amount, sent_on, valid_until)
values (tst.get('s')::uuid, 99, tst.get('orcado')::uuid, 10, current_date - 20, current_date - 5);
select tst.refresh();
select tst.ok((select status = 'expired' from public.sales_quotes where store_id = tst.get('s')::uuid and number = 99) and tst.open('orcado') = '', 'orçamento vencido expira');
select tst.ok(public._intel_business_days(date '2027-01-01', date '2027-01-04') = 1, 'fim de semana não conta');

-- ---------- representante e outra loja ----------
update public.customers set representative_id = tst.get('rep')::uuid where id = tst.get('queda')::uuid;
select tst.put('queda_op', (select id::text from public.sales_opportunities where customer_id = tst.get('queda')::uuid and status = 'new' limit 1));
select tst.put('alta_op', (select id::text from public.sales_opportunities where customer_id = tst.get('alta')::uuid and status = 'new' limit 1));
select tst.login('irep@loja.test');
set role authenticated;
select tst.ok((select (r->>'total')::int = 1 and r->'rows'->0->>'customer_id' = tst.get('queda') from public.rep_intel_list(tst.get('s')::uuid) r), 'representante vê só a carteira');
select tst.ok((select (r->>'total')::int = 1 from public.rep_intel_list(tst.get('s')::uuid, '{"representative":"none"}') r), 'filtro de vendedor não amplia o escopo');
select public.rep_intel_act(tst.get('s')::uuid, tst.get('queda_op')::uuid, 'task', jsonb_build_object('note', 'Visitar', 'due_on', (current_date + 1)::text));
select tst.throws($$select public.rep_intel_get(tst.get('s')::uuid, tst.get('alta_op')::uuid)$$, 'não encontrada', 'não abre alerta de fora da carteira');
select tst.throws($$select public.rep_intel_customer(tst.get('s')::uuid, tst.get('alta')::uuid)$$, 'não encontrado', 'não lê cliente de fora');
select tst.throws($$select public.rep_intel_save_quote(tst.get('s')::uuid, jsonb_build_object('customer_id', tst.get('alta'), 'amount', 10))$$, 'não encontrado', 'não orça para cliente de fora');
select tst.throws($$select public.rep_intel_quote_status(tst.get('s')::uuid, tst.get('q2')::uuid, 'accepted')$$, 'não encontrado', 'não altera orçamento de fora');
select tst.throws($$select public.intel_list(tst.get('s')::uuid)$$, 'não tem acesso', 'representante não usa a lista da equipe');
select tst.throws($$select public.admin_intel_refresh(tst.get('s')::uuid)$$, 'não tem acesso', 'representante não recalcula');
select tst.throws($$select public.intel_tick()$$, 'permission denied', 'rotina agendada não é exposta');
reset role;
select tst.login('mae@acai.test');
set role authenticated;
select tst.throws($$select public.intel_list(tst.get('s')::uuid)$$, 'não tem acesso', 'admin de outra loja não vê');
select tst.throws($$select public.intel_get(tst.get('loja')::uuid, tst.get('alta_op')::uuid)$$, 'não encontrada', 'id de outra loja não abre');
reset role;

-- ---------- métricas e rotina ----------
select tst.login('intel@loja.test');
set role authenticated;
select tst.ok((select (m->>'generated')::int > 0 and m->'dismissed'->0->>'reason' = 'Cliente sazonal' and m->>'avg_hours_to_action' is not null
                 from public.admin_intel_metrics(tst.get('s')::uuid, current_date - 30, current_date + 1) m), 'métricas');
reset role;
select public.intel_tick();
select tst.ok(not exists (select 1 from public.sales_opportunities where status in ('new','viewed','in_progress') group by store_id, dedup_key having count(*) > 1), 'sem duplicados');
select 'inteligência comercial: ok';
