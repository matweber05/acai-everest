-- Administrador edita os dados básicos do lead (o representante já editava os dele).
create or replace function public.admin_update_lead(p_store uuid, p_lead uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_role(p_store, true);
  if not exists (select 1 from public.b2b_leads where id = p_lead and store_id = p_store) then
    raise exception 'Lead não encontrado.' using errcode = 'P0001';
  end if;
  perform public._save_lead(p_store, p_lead, p_data, null, null);   -- responsável e origem não mudam na edição
end $$;
revoke all on function public.admin_update_lead(uuid, uuid, jsonb) from public, anon;
grant execute on function public.admin_update_lead(uuid, uuid, jsonb) to authenticated;
