-- Testes da captação de leads B2B (migration 017). Roda depois de 01 (usa o schema tst).
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function tst.lead(p_wa text default '(11) 98765-4321', p_email text default 'ana@loja.com',
  p_cnpj text default null, p_consent boolean default true, p_honey text default null, p_state text default 'SP')
returns jsonb language sql as $$
  select public.submit_b2b_lead('Ana Souza', p_wa, p_email, 'Açaí da Ana', p_cnpj, 'acaiteria', 'Santo André', p_state,
    'operating', '100_to_300', 'Quero cotar', p_consent, 'v1', 'google', 'teste', p_honey) $$;
grant execute on function tst.lead(text,text,text,boolean,text,text) to anon;

set role anon;
select tst.ok((tst.lead())->>'ok' = 'true', 'anon envia lead válido');
select tst.ok((tst.lead())->>'ok' = 'true', 'reenvio igual devolve ok');
reset role;
select tst.ok((select count(*) from public.b2b_leads) = 1, 'duplicado (mesmo WhatsApp/e-mail em 24h) não grava de novo');
select tst.ok((select whatsapp from public.b2b_leads) = '11987654321', 'WhatsApp guardado só com dígitos');

set role anon;
select tst.ok((select tst.lead(p_wa => '+55 11 91234-5678', p_email => 'b@x.com'))->>'ok' = 'true', 'aceita prefixo +55');
select tst.ok((tst.lead(p_wa => '11 90000-0001', p_email => 'c@x.com', p_cnpj => '11.222.333/0001-81'))->>'ok' = 'true', 'aceita CNPJ válido com máscara');
select tst.ok((tst.lead(p_wa => '11 90000-0002', p_email => 'd@x.com', p_honey => 'robo'))->>'ok' = 'true', 'honeypot devolve ok');
reset role;
select tst.ok((select count(*) from public.b2b_leads) = 3, 'honeypot não grava');
select tst.ok((select whatsapp from public.b2b_leads where email = 'b@x.com') = '11912345678', 'prefixo 55 removido');

set role anon;
do $$ declare r int := 0; begin
  begin perform tst.lead(p_wa => '123', p_email => 'e1@x.com'); exception when sqlstate '22023' then r := r + 1; end;
  begin perform tst.lead(p_wa => '11 90000-0003', p_email => 'sem-arroba'); exception when sqlstate '22023' then r := r + 1; end;
  begin perform tst.lead(p_wa => '11 90000-0004', p_email => 'e3@x.com', p_cnpj => '11.222.333/0001-80'); exception when sqlstate '22023' then r := r + 1; end;
  begin perform tst.lead(p_wa => '11 90000-0005', p_email => 'e4@x.com', p_consent => false); exception when sqlstate '22023' then r := r + 1; end;
  begin perform tst.lead(p_wa => '11 90000-0006', p_email => 'e5@x.com', p_state => 'XX'); exception when sqlstate '22023' then r := r + 1; end;
  if r <> 5 then raise exception 'validações rejeitadas: % de 5', r; end if;
end $$;
-- acesso direto à tabela é negado
do $$ begin
  begin perform count(*) from public.b2b_leads; raise exception 'anon leu a tabela'; exception when insufficient_privilege then null; end;
  begin insert into public.b2b_leads(contact_name) values ('x'); raise exception 'anon inseriu'; exception when insufficient_privilege then null; end;
end $$;
reset role;
set role authenticated;
do $$ begin
  begin perform count(*) from public.b2b_leads; raise exception 'authenticated leu a tabela'; exception when insufficient_privilege then null; end;
end $$;
reset role;
select tst.ok((select count(*) from public.b2b_leads) = 3, 'nenhuma validação inválida gravou');
select 'leads: ok';
