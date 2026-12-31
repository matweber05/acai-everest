-- Liga o agendador do resumo diário (rodar uma vez na produção, depois de publicar daily-report).
-- Usa o mesmo segredo do follow-up (vault: followup_worker_secret).
-- 12:00 UTC = 9h em São Paulo; as duas passadas seguintes só repetem falhas temporárias.
select cron.schedule('resumo-diario', '0,15,30 12 * * *', $$
  select net.http_post(
    url := 'https://mshovioymbfoeagmmaor.supabase.co/functions/v1/daily-report',
    headers := jsonb_build_object('content-type', 'application/json',
      'x-worker-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'followup_worker_secret')),
    body := '{}'::jsonb)
  where exists (select 1 from public.daily_report_settings where enabled)
$$);

-- Para desligar: select cron.unschedule('resumo-diario');
