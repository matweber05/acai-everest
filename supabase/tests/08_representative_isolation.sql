-- Isolamento do perfil representante e loja dos leads (migrations 020–023). Roda depois de 07.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

select tst.put('loja', (select m.store_id::text from public.store_members m join auth.users u on u.id = m.user_id where u.email = 'mae@acai.test' and m.role = 'admin' limit 1));
select tst.put('outra_loja', '00000000-0000-0000-0000-0000000000b2');

-- ---------- criação ----------
select tst.login('mae@acai.test');
set role authenticated;
select tst.ok(public.invite_member(tst.get('loja')::uuid, 'rep@acai.test', 'representative') = 'invited', 'admin convida representante');
reset role;
insert into auth.users(email, raw_user_meta_data) values ('rep@acai.test', '{"full_name":"Rita Representante"}');
select tst.ok((select r.name = 'Rita Representante' and r.user_id is not null from public.representatives r where r.email = 'rep@acai.test'),
  'cadastro pelo convite cria o representante');

set role authenticated;
select tst.throws($$select public.invite_member(tst.get('loja')::uuid, 'mae@acai.test', 'representative')$$, 'outro perfil', 'convite não rebaixa administrador');
select tst.throws($$select public.invite_member(tst.get('loja')::uuid, 'func@acai.test', 'representative')$$, 'outro perfil', 'convite não troca perfil de operador');
reset role;

-- troca de perfil pela lista de usuários também cria o representante
insert into auth.users(email) values ('rep2@acai.test');
set role authenticated;
select public.invite_member(tst.get('loja')::uuid, 'rep2@acai.test', 'operator');
update public.store_members set role = 'representative' where store_id = tst.get('loja')::uuid
  and user_id = (select id from public.profiles where email = 'rep2@acai.test');
select tst.ok((select count(*) from public.representatives) = 2, 'admin vê os representantes da loja');
reset role;

select tst.login('func@acai.test');
set role authenticated;
select tst.ok((select count(*) from public.representatives) = 0, 'operador não vê o cadastro de representantes');
reset role;

-- ---------- tabelas e views ----------
select tst.login('rep@acai.test');
set role authenticated;
do $$
declare t record; n bigint; v_expected bigint;
begin
  for t in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p')
            order by 1 loop
    v_expected := case when t.relname in ('profiles', 'store_members', 'representatives') then 1 else 0 end;
    begin
      execute format('select count(*) from public.%I', t.relname) into n;
    exception when insufficient_privilege then n := 0; v_expected := 0;
    end;
    perform tst.ok(n = v_expected, format('representante lê %s linha(s) em %s', v_expected, t.relname));
  end loop;
end $$;

-- ---------- funções: toda função exposta precisa estar classificada aqui ----------
do $$
declare f record; v_args text; v_known text[] := array[
  'is_store_member', 'is_store_admin', 'is_any_store_admin', 'current_role_in_store', 'can_bootstrap_store',
  'create_store', 'list_b2b_leads', 'update_b2b_lead', 'convert_b2b_lead', 'submit_b2b_lead', 'my_rep_memberships',
  -- conversas do WhatsApp: o representante usa, só na própria carteira (cobertas em 25_rep_chat.sql)
  'admin_wa_overview', 'admin_wa_conversation', 'admin_wa_take', 'admin_wa_release', 'admin_wa_send', 'admin_wa_send_media',
  'admin_wa_lookup', 'admin_wa_start', 'wa_templates', '_wa_rep_object'];
begin
  for f in
    select p.oid, p.proname, p.proargnames, p.proargtypes::oid[] as types
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prorettype <> 'trigger'::regtype
       and has_function_privilege('authenticated', p.oid, 'execute')
       and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
     order by p.proname
  loop
    -- rep_* são as funções do próprio representante: cobertas em 09_leads_wallet.sql
    if f.proname = any(v_known) or f.proname like 'rep\_%' then continue; end if;
    perform tst.ok(f.proargnames[1] = 'p_store', format('função %s recebe p_store ou está classificada no teste', f.proname));
    select string_agg(case when i = 1 then quote_literal(tst.get('loja')) else 'null' end || '::' || format_type(ty, null), ', ' order by i)
      into v_args from unnest(f.types) with ordinality as a(ty, i);
    perform tst.throws(format('select public.%I(%s)', f.proname, v_args), 'não tem acesso', format('representante não executa %s', f.proname));
  end loop;
end $$;

select tst.ok(not public.is_store_member(tst.get('loja')::uuid) and not public.is_store_admin(tst.get('loja')::uuid)
  and not public.is_any_store_admin() and not public.can_bootstrap_store(), 'representante não passa nas checagens de equipe');
select tst.throws($$select public.create_store('Loja do Rep')$$, 'Somente administradores', 'representante não cria loja');
select tst.throws($$select * from public.list_b2b_leads()$$, 'Apenas administradores', 'representante não usa a lista de leads do admin');
select tst.throws($$select public.update_b2b_lead(gen_random_uuid(), 'won', null)$$, 'Apenas administradores', 'representante não usa a atualização de lead do admin');
select tst.throws($$select public.convert_b2b_lead(gen_random_uuid(), tst.get('loja')::uuid, '{}')$$, 'Apenas administradores', 'representante não converte lead pela função do admin');
select tst.ok((select count(*) from public.my_rep_memberships()) = 1, 'representante vê o próprio vínculo');

-- ---------- escritas ----------
select tst.throws($$insert into public.customers(store_id, name) values (tst.get('loja')::uuid, 'Intruso')$$, 'row-level security', 'não cadastra cliente direto');
select tst.throws($$insert into public.representatives(store_id, name, email) values (tst.get('loja')::uuid, 'X', 'x@x.com')$$, 'permission denied', 'não cria representante');
select tst.throws($$update public.representatives set store_id = tst.get('outra_loja')::uuid$$, 'permission denied', 'não altera o próprio vínculo');
update public.store_members set role = 'admin';
update public.products set sale_price = 0;
update public.customers set name = 'Alterado';
reset role;
select tst.ok((select role::text from public.store_members m join public.profiles p on p.id = m.user_id where p.email = 'rep@acai.test') = 'representative', 'não se promove');
select tst.ok(not exists (select 1 from public.customers where name = 'Alterado'), 'não altera clientes');

-- ---------- representante desativado ----------
update public.store_members set active = false where user_id = (select id from public.profiles where email = 'rep2@acai.test');
select tst.login('rep2@acai.test');
set role authenticated;
select tst.ok((select count(*) from public.my_rep_memberships()) = 0, 'representante desativado perde o vínculo');
reset role;

-- ---------- loja dos leads ----------
select tst.ok((select count(*) from public.stores where receives_site_leads) = 1
  and (select receives_site_leads from public.stores where id = tst.get('loja')::uuid), 'primeira loja recebe os leads do site');
set role anon;
select public.submit_b2b_lead('Bia Lima', '11955554444', 'bia@x.com', 'Açaí da Bia', null, 'acaiteria', 'Santos', 'SP',
  'operating', 'unknown', null, true, 'v1');
reset role;
select tst.put('lead_novo', (select id::text from public.b2b_leads where email = 'bia@x.com'));
select tst.ok((select store_id = tst.get('loja')::uuid and origin = 'landing' and representative_id is null
                 from public.b2b_leads where id = tst.get('lead_novo')::uuid), 'lead do site entra na loja padrão, sem representante');

select tst.login('outra@loja.test');
set role authenticated;
select tst.ok((select count(*) from public.list_b2b_leads()) = 0, 'admin de outra loja não vê os leads');
select tst.throws($$select public.update_b2b_lead(tst.get('lead_novo')::uuid, 'lost', null)$$, 'não encontrado', 'admin de outra loja não altera o lead');
select tst.throws($$select public.convert_b2b_lead(tst.get('lead_novo')::uuid, tst.get('outra_loja')::uuid, '{"name":"Roubo Ltda"}')$$, 'não encontrado', 'admin de outra loja não converte o lead');
reset role;

insert into public.representatives(store_id, name, email) values (tst.get('outra_loja')::uuid, 'Rep B', 'repb@x.com');
select tst.throws($$update public.b2b_leads set representative_id = (select id from public.representatives where email = 'repb@x.com')
  where id = tst.get('lead_novo')::uuid$$, 'b2b_leads_representative_fk', 'lead não recebe representante de outra loja');
select 'representantes: ok';
