-- Rollback da migration 047. APAGA orçamentos, alertas, configurações e o histórico do módulo.
-- Os contatos registrados permanecem em commercial_activities. Se o agendador foi ligado:
--   select cron.unschedule('inteligencia-comercial');
drop trigger if exists sales_intel on public.sales;
drop trigger if exists customers_intel on public.customers;
do $$
declare f regprocedure;
begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'public'::regnamespace
            and proname ~ '^(_intel_|intel_|rep_intel_|admin_intel_)' loop
    execute format('drop function if exists %s cascade', f);
  end loop;
end $$;
drop table if exists public.sales_opportunity_events, public.sales_opportunities, public.intel_settings, public.sales_quotes cascade;
drop function if exists public.tg_intel_event() cascade;
delete from public.store_counters where key = 'quote';
