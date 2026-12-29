-- Liga o agendador do follow-up (rodar uma vez na produção, depois de publicar followup-worker).
-- Antes: select vault.create_secret('<mesmo valor de FOLLOWUP_WORKER_SECRET>', 'followup_worker_secret');
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.schedule('follow-up', '* * * * *', $$
  select net.http_post(
    url := 'https://mshovioymbfoeagmmaor.supabase.co/functions/v1/followup-worker',
    headers := jsonb_build_object('content-type', 'application/json',
      'x-worker-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'followup_worker_secret')),
    body := '{}'::jsonb)
  where exists (select 1 from public.follow_up_settings where sending_enabled)
     -- ou há mensagem de lead do site que não saiu na hora
     or exists (select 1 from public.whatsapp_messages m join public.whatsapp_conversations c on c.id = m.conversation_id
                 where m.status = 'queued' and c.lp_sent_at is not null)
$$);

-- Para desligar: select cron.unschedule('follow-up');
