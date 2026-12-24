drop trigger if exists order_approvals_notify on public.order_approvals;
drop trigger if exists b2b_leads_notify on public.b2b_leads;
drop function if exists public.tg_order_notify();
drop function if exists public.tg_lead_notify();
drop function if exists public._notify(uuid, uuid, text, text, text, text);
drop table if exists public.notifications;
