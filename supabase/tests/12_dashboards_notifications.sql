-- Indicadores e notificações (migrations 028–029). Roda depois de 11.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.put('hoje', (now() at time zone 'America/Sao_Paulo')::date::text);
create or replace function tst.dash() returns jsonb language sql as $$
  select public.admin_commercial_dashboard(tst.get('loja')::uuid, tst.get('hoje')::date - 29, tst.get('hoje')::date) $$;
grant execute on function tst.dash() to authenticated;

-- ---------- pedidos × vendas ----------
select tst.login('mae@acai.test');
set role authenticated;
select tst.put('d', tst.dash()::text);
reset role;
select tst.ok((tst.get('d')::jsonb->'period'->>'sales_value')::numeric =
  (select coalesce(sum(total), 0) from public.sales where store_id = tst.get('loja')::uuid and status = 'confirmed' and representative_id is not null),
  'vendas efetivadas = vendas confirmadas com representante');
select tst.ok((tst.get('d')::jsonb->'period'->>'orders_value')::numeric =
  (select coalesce(sum(total), 0) from public.orders where store_id = tst.get('loja')::uuid and status not in ('DRAFT', 'REJECTED', 'CANCELLED')),
  'valor dos pedidos vem só dos pedidos enviados e válidos');

reset role;
select tst.login('rep@acai.test');
set role authenticated;
select tst.put('o3', (public.rep_save_order(tst.get('loja')::uuid, null, tst.order_data(1), true))->>'id');
reset role;
select tst.login('mae@acai.test');
set role authenticated;
select tst.ok((tst.dash()->'period'->>'sales_value') = (tst.get('d')::jsonb->'period'->>'sales_value')
  and (tst.dash()->'period'->>'orders_value')::numeric = (tst.get('d')::jsonb->'period'->>'orders_value')::numeric + 25,
  'pedido pendente soma em pedidos e não em vendas');
select tst.ok((tst.dash()->'now'->>'pending_orders')::int = (tst.get('d')::jsonb->'now'->>'pending_orders')::int + 1, 'conta o pendente');
select tst.ok((select sum((x->>'sales_value')::numeric) from jsonb_array_elements(tst.dash()->'by_rep') x) = (tst.dash()->'period'->>'sales_value')::numeric
  and (select sum((x->>'sales_value')::numeric) from jsonb_array_elements(tst.dash()->'series') x) = (tst.dash()->'period'->>'sales_value')::numeric,
  'soma por representante e por dia fecha com o total');
select tst.ok(jsonb_array_length(tst.dash()->'series') = 30 and tst.dash()->>'unit' = 'day', 'série diária sem buracos');
select tst.ok(public.admin_commercial_dashboard(tst.get('loja')::uuid, tst.get('hoje')::date - 364, tst.get('hoje')::date)->>'unit' = 'month', 'período longo agrupa por mês');
select tst.ok(jsonb_array_length(public.admin_commercial_dashboard(tst.get('loja')::uuid, tst.get('hoje')::date, tst.get('hoje')::date, tst.get('rep1')::uuid)->'by_rep') = 1, 'filtro por representante');
select tst.ok((public.admin_commercial_dashboard(tst.get('loja')::uuid, tst.get('hoje')::date, tst.get('hoje')::date, null, 'lost', 'landing', 'REJECTED')->'period'->>'orders_approved')::int = 0, 'filtros de situação e origem');
select tst.throws($$select public.admin_commercial_dashboard(tst.get('loja')::uuid, date '2020-01-01', date '2026-01-01')$$, 'Período inválido', 'limita o período');

reset role;
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select tst.dash()$$, 'Apenas administradores', 'operador não vê o painel comercial');
reset role;
select tst.login('outra@loja.test');
set role authenticated;
select tst.throws($$select tst.dash()$$, 'não tem acesso', 'outra loja não vê');

reset role;
select tst.login('rep@acai.test');
set role authenticated;
select tst.throws($$select tst.dash()$$, 'não tem acesso', 'representante não vê o painel do admin');
select tst.put('r', public.rep_dashboard(tst.get('loja')::uuid, tst.get('hoje')::date - 29, tst.get('hoje')::date)::text);
reset role;
select tst.ok(not (tst.get('r')::jsonb ? 'by_rep'), 'sem dados de outros representantes');
select tst.ok((tst.get('r')::jsonb->'period'->>'sales_value')::numeric =
  (select coalesce(sum(total), 0) from public.sales where status = 'confirmed' and representative_id = tst.get('rep1')::uuid)
  and (tst.get('r')::jsonb->'now'->>'active_customers')::int =
  (select count(*) from public.customers where active and representative_id = tst.get('rep1')::uuid), 'representante recebe só os próprios números');

-- ---------- notificações ----------
select tst.ok((select count(*) from public.notifications n join public.profiles p on p.id = n.user_id
                where p.email = 'mae@acai.test' and n.kind = 'order_submitted' and n.link = '/pedidos?pedido=' || tst.get('o3')) = 1,
  'admin avisado do pedido para aprovar');
set role authenticated;
reset role;
select tst.login('mae@acai.test');
set role authenticated;
select public.admin_review_order(tst.get('loja')::uuid, tst.get('o3')::uuid, 'reject', 'fora da rota');
reset role;
select tst.ok((select count(*) from public.notifications n join public.profiles p on p.id = n.user_id
                where p.email = 'rep@acai.test' and n.kind = 'order_rejected' and n.body like '%fora da rota%') = 1, 'representante avisado da rejeição');
select tst.ok((select count(distinct kind) from public.notifications n join public.profiles p on p.id = n.user_id
                where p.email = 'rep@acai.test' and kind in ('order_approved', 'order_revision_requested', 'order_converted', 'order_shipped', 'order_delivered')) = 5,
  'demais situações do pedido avisadas');

set role authenticated;
select public.admin_create_lead(tst.get('loja')::uuid,
  jsonb_build_object('contact_name', 'Lia Lead', 'business_name', 'Lanchonete Aviso', 'whatsapp', '11988887766'), tst.get('rep1')::uuid);
reset role;
select tst.put('lead_av', (select id::text from public.b2b_leads where business_name = 'Lanchonete Aviso'));
select tst.put('rep_caio', (select id::text from public.representatives where email = 'caio@acai.test'));
set role authenticated;
select public.admin_assign_leads(tst.get('loja')::uuid, array[tst.get('lead_av')::uuid], tst.get('rep_caio')::uuid);
reset role;
select tst.ok((select count(*) from public.notifications n join public.profiles p on p.id = n.user_id
                where p.email = 'rep@acai.test' and n.body like 'Lanchonete Aviso%' and n.kind in ('lead_assigned', 'lead_transferred')) = 2,
  'atribuição e transferência avisadas');

set role authenticated;
reset role;
select tst.login('caio@acai.test');
set role authenticated;
select tst.ok((select count(*) from public.notifications where body like 'Lanchonete Aviso%') = 1
  and not exists (select 1 from public.notifications where kind like 'order\_%'), 'cada um lê só as próprias');
select tst.throws($$insert into public.notifications(store_id, user_id, kind, title) values (tst.get('loja')::uuid, auth.uid(), 'x', 'x')$$, 'permission denied', 'não cria notificação');
select tst.throws($$update public.notifications set title = 'outro'$$, 'permission denied', 'não altera o texto');
update public.notifications set read_at = now();
reset role;
select tst.ok((select bool_and((read_at is not null) = (p.email = 'caio@acai.test')) from public.notifications n join public.profiles p on p.id = n.user_id
                where p.email in ('caio@acai.test', 'rep@acai.test')), 'marcar como lida só afeta as próprias');
update public.store_members set active = false where user_id = (select id from public.profiles where email = 'caio@acai.test');
set role authenticated;
select tst.ok((select count(*) from public.notifications) = 0, 'representante desativado não lê');
reset role;
update public.store_members set active = true where user_id = (select id from public.profiles where email = 'caio@acai.test');
select 'indicadores e notificações: ok';
