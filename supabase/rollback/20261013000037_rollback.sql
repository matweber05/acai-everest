-- Desfaz a migration 037. Os arquivos já enviados continuam no bucket whatsapp-media.
drop function if exists public.admin_wa_send_media(uuid, uuid, text, text, text, int, boolean, text, uuid);
drop function if exists public.wa_set_media(text, jsonb);
drop policy if exists whatsapp_media_admin_read on storage.objects;
drop policy if exists whatsapp_media_admin_insert on storage.objects;

create or replace function public.wa_claim_outbox(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v jsonb;
begin
  select * into c from public.whatsapp_conversations where id = p_conversation for update;
  if not found or c.is_test then return '[]'::jsonb; end if;
  update public.whatsapp_messages set status = 'failed', error = 'Fora da janela de 24 horas.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is null
     and (c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours');
  update public.whatsapp_messages set status = 'failed', error = 'O contato pediu para não receber mensagens.', updated_at = now()
   where conversation_id = c.id and status = 'queued' and template is not null and c.opted_out_at is not null;
  with claimed as (
    update public.whatsapp_messages set status = 'sending', attempts = attempts + 1, updated_at = now()
     where conversation_id = c.id and status = 'queued'
    returning id, body, payload, template)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'to', c.phone, 'recipient', c.bsuid, 'body', body, 'payload', payload, 'template', template) order by id), '[]'::jsonb)
    into v from claimed;
  return v;
end $$;

create or replace function public.admin_wa_overview(p_store uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.whatsapp_settings; v_status text;
begin
  perform public._require_role(p_store, true);
  perform public._wa_sweep(p_store);
  s := public._wa_settings(p_store);
  v_status := case
    when coalesce(s.last_check_ok, false) is false and s.last_webhook_at is null and s.last_success_at is null then 'not_connected'
    when s.last_error_at > coalesce(s.last_success_at, '-infinity') then 'attention'
    when coalesce(s.last_check_ok, false) and s.last_webhook_at is not null then 'connected'
    else 'attention' end;
  return jsonb_build_object(
    'status', v_status,
    'settings', to_jsonb(s),
    'conversations', (select coalesce(jsonb_agg(x order by x->>'updated_at' desc), '[]'::jsonb) from (
      select to_jsonb(c) - 'answers' - 'referral' - 'first_event_id' || jsonb_build_object(
          'contact_name', case when c.answers->'name' ? 'skipped' then null else c.answers->'name'->>'value' end,
          'business_name', case when c.answers->'business' ? 'skipped' then null else c.answers->'business'->>'value' end,
          'last_message', (select left(body, 120) from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'representative_name', (select name from public.representatives r where r.id = public._wa_rep(c.lead_id, c.customer_id)),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;

alter table public.whatsapp_messages drop column if exists media;
