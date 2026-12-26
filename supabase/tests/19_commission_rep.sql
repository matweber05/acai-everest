-- Consultas do representante (migration 034). Roda depois de 18.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.rep_total(p_email text) returns numeric language sql security definer as $$
  select coalesce(sum(commission_amount), 0) from public.commissions c join public.representatives r on r.id = c.representative_id
    join auth.users u on u.id = r.user_id where u.email = p_email and c.status not in ('CANCELLED', 'REVERSED') $$;
grant execute on function tst.rep_total(text) to authenticated;

select tst.login('rep@acai.test');
set role authenticated;
select tst.ok((select (x->>'generated')::numeric = tst.rep_total('rep@acai.test') and (x->>'generated')::numeric > 0
    and jsonb_array_length(x->'monthly') = 12 and (x->>'customers_new')::int >= 1
  from public.rep_get_commission_summary(tst.get('loja')::uuid, current_date - 30, current_date + 1) x), 'resumo soma só as próprias comissões');
select tst.ok((select jsonb_array_length(l) > 0 and not exists (select 1 from jsonb_array_elements(l) e where e ? 'representative_name' or e ? 'representative_id')
  from public.rep_list_commissions(tst.get('loja')::uuid) l), 'lista as próprias');
select tst.ok((select bool_and(e->>'status' = 'PENDING') from jsonb_array_elements(public.rep_list_commissions(tst.get('loja')::uuid, null, null, 'PENDING')) e), 'filtra por situação');
select tst.ok(jsonb_array_length(public.rep_list_commission_payments(tst.get('loja')::uuid)) = 0, 'não vê pagamentos de outro representante');
select tst.ok((select count(*) = 0 from public.commissions) and (select count(*) = 0 from public.commission_payments)
  and (select count(*) = 0 from public.commission_payment_items) and (select count(*) = 0 from public.commission_policies)
  and (select count(*) = 0 from public.sale_commission_terms) and (select count(*) = 0 from public.commission_events), 'tabelas continuam fechadas');
select tst.throws($$select public.admin_approve_commissions(tst.get('loja')::uuid, '{}')$$, 'não tem acesso', 'não aprova');
select tst.throws($$select public.admin_list_commissions(tst.get('loja')::uuid)$$, 'não tem acesso', 'não usa a lista do admin');
select tst.throws($$select public.rep_list_commissions('00000000-0000-0000-0000-0000000000b2')$$, 'não tem acesso', 'não consulta outra loja');
reset role;

-- outro representante não vê nada do primeiro
select tst.login('caio@acai.test');
set role authenticated;
select tst.ok((select (x->>'generated')::numeric = tst.rep_total('caio@acai.test')
  from public.rep_get_commission_summary(tst.get('loja')::uuid, current_date - 30, current_date + 1) x), 'cada um vê o seu');
select tst.ok(not exists (select 1 from jsonb_array_elements(public.rep_list_commissions(tst.get('loja')::uuid)) e
  where e->>'customer_name' in ('Comissão c1', 'Cliente pagamento')), 'sem clientes dos outros');
reset role;

select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select public.rep_list_commissions(tst.get('loja')::uuid)$$, 'não tem acesso', 'operador não usa a área do representante');
reset role;
