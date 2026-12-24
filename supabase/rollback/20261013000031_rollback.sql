-- Desfaz o motor de comissão. APAGA políticas, comissões e o histórico delas.
drop trigger sale_receipts_commission on public.sale_receipts;
drop trigger sales_a_commission_terms on public.sales;
drop trigger stores_commission_policy on public.stores;
drop function public.admin_save_commission_policy(uuid, jsonb, uuid);
drop function public.admin_list_commission_pending(uuid);
drop function public.admin_reprocess_commission(uuid, uuid, numeric, text);
drop function public._commission_generate(uuid);
drop function public._commission_reverse(uuid);
drop function public._commission_event(public.commissions, text, text, text);
drop function public._commission_policy(uuid, uuid, timestamptz);
drop table public.commission_events;
drop table public.commissions;
drop table public.sale_commission_terms;
drop table public.commission_policies;
drop function public.tg_sale_receipts_commission();
drop function public.tg_sales_commission_terms();
drop function public.tg_stores_commission_policy();
alter table public.sale_receipts drop constraint sale_receipts_id_store_uq;
