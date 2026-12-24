-- Apaga todos os pedidos (as vendas geradas permanecem). Exporte antes. Rode antes o rollback da 027.
drop table if exists public.order_approvals, public.order_items, public.orders;
delete from public.store_counters where key = 'order';
alter table public.stores drop column if exists max_order_discount_pct;
