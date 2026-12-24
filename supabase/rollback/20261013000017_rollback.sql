-- Rollback da migration 017 (apaga os leads capturados!). Exporte antes, se precisar.
drop function if exists public.submit_b2b_lead(text,text,text,text,text,text,text,text,text,text,text,boolean,text,text,text,text);
drop function if exists public._cnpj_valid(text);
drop table if exists public.b2b_leads;
