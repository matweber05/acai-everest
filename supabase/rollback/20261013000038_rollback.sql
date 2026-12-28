-- Desfaz a migration 038 (apaga automações e histórico de follow-up; as mensagens ficam).
drop trigger if exists whatsapp_messages_follow_up on public.whatsapp_messages;
drop trigger if exists whatsapp_conversations_follow_up on public.whatsapp_conversations;
drop trigger if exists orders_follow_up on public.orders;
drop trigger if exists sales_follow_up on public.sales;
drop trigger if exists b2b_leads_follow_up on public.b2b_leads;
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p where p.pronamespace = 'public'::regnamespace
              and (p.proname like '\_fu\_%' or p.proname like 'tg\_fu\_%' or p.proname like 'admin\_fu\_%' or p.proname like 'rep\_fu\_%' or p.proname = 'fu_tick')
  loop execute format('drop function %s cascade', f.sig); end loop;
end $$;
drop table if exists public.follow_up_events, public.follow_up_jobs, public.follow_up_executions,
  public.follow_up_steps, public.follow_up_automations, public.follow_up_settings;
