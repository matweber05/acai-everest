-- Os clientes já criados pela conversão permanecem; só o vínculo com o lead é perdido.
drop function if exists public.convert_b2b_lead(uuid, uuid, jsonb, text);
alter table public.b2b_leads drop column if exists customer_id;
