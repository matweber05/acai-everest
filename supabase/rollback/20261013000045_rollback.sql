-- Rollback da migration 045. Só funciona se não houver pedido sem representante (cancele não basta: a coluna volta a exigir).
-- A função admin_wa_conversation com um campo a mais pode permanecer: a tela antiga o ignora.
drop function if exists public.admin_create_order(uuid, jsonb, uuid);
drop trigger if exists orders_needs_rep on public.orders;
drop function if exists public.tg_orders_needs_rep();
alter table public.orders alter column representative_id set not null;
