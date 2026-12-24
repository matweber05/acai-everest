-- Gestão de leads no sistema (migration 018). Roda depois de 01 e 05.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.put('lead', (select id::text from public.b2b_leads order by created_at limit 1));

-- admin (da loja 1) vê tudo
select tst.login('mae@acai.test');
set role authenticated;
select tst.ok((select count(*) from public.list_b2b_leads()) = 3, 'admin lista os leads');
select tst.ok((select id::text from public.list_b2b_leads() limit 1) is not null, 'lista retorna colunas');
select public.update_b2b_lead(tst.get('lead')::uuid, 'contacted', '  Liguei, pediu proposta  ');
reset role;
select tst.ok((select status = 'contacted' and internal_note = 'Liguei, pediu proposta' and status_changed_at is not null and handled_by is not null
                 from public.b2b_leads where id = tst.get('lead')::uuid), 'admin atualiza situação e observação');
select tst.put('t1', (select status_changed_at::text from public.b2b_leads where id = tst.get('lead')::uuid));

-- mesma situação, só muda a nota: não mexe em status_changed_at
set role authenticated;
select public.update_b2b_lead(tst.get('lead')::uuid, 'contacted', 'Nova nota');
reset role;
select tst.ok((select status_changed_at::text from public.b2b_leads where id = tst.get('lead')::uuid) = tst.get('t1'), 'só a nota mudou: data da situação preservada');

-- validações
set role authenticated;
select tst.throws($$select public.update_b2b_lead(tst.get('lead')::uuid, 'xpto', null)$$, 'Situação inválida', 'situação inválida é recusada');
select tst.throws($$select public.update_b2b_lead('00000000-0000-0000-0000-000000000000', 'won', null)$$, 'não encontrado', 'lead inexistente');
reset role;

-- operador (não admin) é barrado
select tst.login('func@acai.test');
set role authenticated;
select tst.throws($$select * from public.list_b2b_leads()$$, 'Apenas administradores', 'operador não lista leads');
select tst.throws($$select public.update_b2b_lead(tst.get('lead')::uuid, 'won', null)$$, 'Apenas administradores', 'operador não atualiza lead');
reset role;

-- admin de OUTRA loja também enxerga (decisão: leads não pertencem a uma loja)
select tst.login('outra@loja.test');
set role authenticated;
select tst.ok((select count(*) from public.list_b2b_leads()) = 3, 'admin de qualquer loja vê os leads');
reset role;

-- anônimo e usuário sem loja
set role anon;
select tst.throws($$select * from public.list_b2b_leads()$$, 'permission denied', 'anon não lista leads');
reset role;
insert into auth.users(email) values ('semloja@x.test');
select tst.login('semloja@x.test');
set role authenticated;
select tst.throws($$select * from public.list_b2b_leads()$$, 'Apenas administradores', 'usuário sem loja não lista leads');
reset role;
select 'leads admin: ok';
