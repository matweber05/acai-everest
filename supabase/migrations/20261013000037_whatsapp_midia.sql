-- =====================================================================
-- Açaí Everest — Migration 037: anexos no WhatsApp (PDF, imagem, áudio)
-- Arquivos num bucket privado, na pasta {store_id}/{conversation_id}/.
-- Só administradores da loja leem e enviam; a Edge Function usa service_role.
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('whatsapp-media', 'whatsapp-media', false, 16777216, null)
on conflict (id) do nothing;

create policy whatsapp_media_admin_read on storage.objects for select to authenticated
  using (bucket_id = 'whatsapp-media' and public.is_store_admin(((storage.foldername(name))[1])::uuid));
create policy whatsapp_media_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'whatsapp-media' and public.is_store_admin(((storage.foldername(name))[1])::uuid));

-- {kind, path, mime, filename, size, voice, caption, meta_id}
alter table public.whatsapp_messages add column media jsonb;

create or replace function public.admin_wa_send_media(p_store uuid, p_id uuid, p_path text, p_mime text, p_name text,
  p_size int, p_voice boolean default false, p_caption text default null, p_request_id uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations; v_kind text; v_caption text := nullif(trim(coalesce(p_caption, '')), '');
  v_name text := left(coalesce(nullif(trim(p_name), ''), 'arquivo'), 200);
begin
  c := public._wa_require_conv(p_store, p_id);
  if p_request_id is not null and exists (select 1 from public.whatsapp_messages where request_id = p_request_id) then return; end if;
  if c.mode <> 'human' then raise exception 'Assuma o atendimento antes de responder.' using errcode = 'P0001'; end if;
  if c.opted_out_at is not null then raise exception 'Este contato pediu para não receber mensagens.' using errcode = 'P0001'; end if;
  if c.last_inbound_at is null or c.last_inbound_at < now() - interval '24 hours' then
    raise exception 'Passaram 24 horas desde a última mensagem do contato. A Meta só permite responder com um modelo aprovado.' using errcode = 'P0001';
  end if;
  v_kind := case
    when p_mime in ('image/jpeg', 'image/png') then 'image'
    when p_mime in ('audio/ogg', 'audio/mpeg', 'audio/mp4', 'audio/aac', 'audio/amr') then 'audio'
    when p_mime in ('application/pdf', 'text/plain', 'application/msword', 'application/vnd.ms-excel', 'application/vnd.ms-powerpoint',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'application/vnd.openxmlformats-officedocument.presentationml.presentation') then 'document' end;
  if v_kind is null then raise exception 'Este tipo de arquivo não é aceito pelo WhatsApp.' using errcode = '22023'; end if;
  if coalesce(p_size, 0) <= 0 or p_size > (case when v_kind = 'image' then 5242880 else 16777216 end) then
    raise exception 'Arquivo grande demais: o limite é 5 MB para imagens e 16 MB para os demais.' using errcode = '22023';
  end if;
  if length(coalesce(v_caption, '')) > 1000 then raise exception 'A legenda passa de 1000 caracteres.' using errcode = '22023'; end if;
  -- o caminho precisa ser desta conversa e o arquivo precisa existir
  if p_path is null or p_path not like p_store::text || '/' || c.id::text || '/%' or p_path like '%..%'
     or not exists (select 1 from storage.objects where bucket_id = 'whatsapp-media' and name = p_path) then
    raise exception 'Arquivo não encontrado. Anexe novamente.' using errcode = '22023';
  end if;
  insert into public.whatsapp_messages(store_id, conversation_id, direction, body, media, author_id, request_id, status)
  values (c.store_id, c.id, 'out',
    coalesce(v_caption, case v_kind when 'image' then '[Imagem]' when 'audio' then case when p_voice then '[Mensagem de voz]' else '[Áudio]' end else '[Documento] ' || v_name end),
    jsonb_strip_nulls(jsonb_build_object('kind', v_kind, 'path', p_path, 'mime', p_mime, 'filename', v_name, 'size', p_size,
      'voice', v_kind = 'audio' and p_mime = 'audio/ogg' and coalesce(p_voice, false), 'caption', case when v_kind <> 'audio' then v_caption end)),
    auth.uid(), p_request_id, case when c.is_test then 'test' else 'queued' end);
  update public.whatsapp_conversations set updated_at = now() where id = c.id;
end $$;

-- Anexo recebido: guarda o que a Meta informou e, depois do download, o caminho do arquivo.
create or replace function public.wa_set_media(p_wa_message_id text, p_media jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  update public.whatsapp_messages
     set media = case when media ? 'path' then media else coalesce(media, '{}'::jsonb) || p_media end, updated_at = now()
   where wa_message_id = p_wa_message_id and direction = 'in'
  returning jsonb_build_object('store_id', store_id, 'conversation_id', conversation_id, 'media', media) into v;
  return v;
end $$;

revoke all on function public.admin_wa_send_media(uuid, uuid, text, text, text, int, boolean, text, uuid) from public, anon;
grant execute on function public.admin_wa_send_media(uuid, uuid, text, text, text, int, boolean, text, uuid) to authenticated;
revoke all on function public.wa_set_media(text, jsonb) from public, anon, authenticated;
grant execute on function public.wa_set_media(text, jsonb) to service_role;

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
    returning id, body, payload, template, media)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'to', c.phone, 'recipient', c.bsuid, 'body', body, 'payload', payload, 'template', template, 'media', media) order by id), '[]'::jsonb)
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
          'last_direction', (select direction from public.whatsapp_messages m where m.conversation_id = c.id order by m.id desc limit 1),
          'failed_count', (select count(*) from public.whatsapp_messages m where m.conversation_id = c.id and m.status = 'failed')) x
        from public.whatsapp_conversations c where c.store_id = p_store order by c.updated_at desc limit 500) q));
end $$;
