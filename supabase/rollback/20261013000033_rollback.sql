-- Desfaz a etapa 4. APAGA o registro dos pagamentos a representantes (as comissões
-- mantêm paid_amount e status).
drop trigger commissions_cancelled_sale on public.commissions;
drop function public.tg_commissions_cancelled_sale();
drop function public.admin_approve_commissions(uuid, uuid[]);
drop function public.admin_cancel_commission(uuid, uuid, text);
drop function public.admin_create_commission_payment(uuid, uuid, numeric, text, date, text, text, uuid);
drop function public.admin_cancel_commission_payment(uuid, uuid, text);
drop function public.admin_list_commissions(uuid, jsonb);
drop function public.admin_get_commission(uuid, uuid);
drop function public.admin_list_commission_payments(uuid, uuid);
drop function public.admin_get_commission_dashboard(uuid, date, date);
drop table public.commission_payment_items;
drop table public.commission_payments;
alter table public.sale_commission_terms drop column cancelled_at, drop column cancelled_reason, drop column cancelled_by;
