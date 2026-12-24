-- =====================================================================
-- Migration 018: gestão dos leads B2B dentro do sistema (menu "Leads")
-- Rollback: supabase/rollback/20261013000018_rollback.sql
--
-- Os leads não pertencem a nenhuma loja (vêm da landing page pública). Decisão: qualquer ADMINISTRADOR
-- de qualquer loja pode ver e atualizar os leads. Operadores não têm acesso.
-- Se o sistema passar a atender várias empresas, os leads precisarão de um dono (organization_id).
-- A tabela continua sem acesso direto: tudo passa pelas funções abaixo (security definer).
-- =====================================================================

alter table public.b2b_leads
  add column internal_note text check (internal_note is null or length(internal_note) <= 2000),
  add column status_changed_at timestamptz,
  add column handled_by uuid references public.profiles(id) on delete set null;

create or replace function public.is_any_store_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members where user_id = auth.uid() and active and role = 'admin')
$$;

create or replace function public._require_lead_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000'; end if;
  if not public.is_any_store_admin() then
    raise exception 'Apenas administradores podem ver os leads.' using errcode = '42501';
  end if;
end $$;

-- Lista os leads, do mais recente para o mais antigo (teto de 2000 linhas).
create or replace function public.list_b2b_leads() returns setof public.b2b_leads
language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_lead_admin();
  return query select * from public.b2b_leads order by created_at desc limit 2000;
end $$;

-- Atualiza o andamento comercial do lead. A observação interna é sempre substituída pelo valor enviado.
create or replace function public.update_b2b_lead(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_old text;
begin
  perform public._require_lead_admin();
  if p_status not in ('new', 'contacted', 'qualified', 'won', 'lost') then
    raise exception 'Situação inválida.' using errcode = '22023';
  end if;
  if length(coalesce(p_note, '')) > 2000 then
    raise exception 'A observação deve ter no máximo 2000 caracteres.' using errcode = '22023';
  end if;
  select status into v_old from public.b2b_leads where id = p_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  update public.b2b_leads
     set status = p_status,
         internal_note = nullif(trim(coalesce(p_note, '')), ''),
         status_changed_at = case when status is distinct from p_status then now() else status_changed_at end,
         handled_by = auth.uid()
   where id = p_id;
end $$;

revoke all on function public.is_any_store_admin(), public._require_lead_admin(),
  public.list_b2b_leads(), public.update_b2b_lead(uuid, text, text) from public;
grant execute on function public.is_any_store_admin(), public.list_b2b_leads(),
  public.update_b2b_lead(uuid, text, text) to authenticated;
