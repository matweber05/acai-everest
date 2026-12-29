-- Produção: envia a mensagem do lead do site na hora (usa pg_net e o segredo do follow-up no Vault).
-- Se a chamada falhar, o agendamento de cada minuto (follow_up_cron.sql) entrega o que ficou na fila.
create or replace function public._wa_kick() returns void language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(
    url := 'https://mshovioymbfoeagmmaor.supabase.co/functions/v1/followup-worker',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-worker-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'followup_worker_secret')),
    body := '{}'::jsonb);
end $$;
revoke all on function public._wa_kick() from public, anon, authenticated;
