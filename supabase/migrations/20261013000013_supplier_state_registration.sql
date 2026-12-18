-- Inscrição estadual no cadastro de fornecedor
alter table public.suppliers add column if not exists state_registration text;
