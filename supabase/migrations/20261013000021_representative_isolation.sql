-- =====================================================================
-- Migration 021: o representante não enxerga nem opera nada da loja
-- Rollback: supabase/rollback/20261013000021_rollback.sql
--
-- Até aqui "membro ativo" significava equipe interna. Todas as políticas RLS usam is_store_member()
-- e todas as funções de operação usam _require_role(); fechando as duas, o representante fica sem
-- acesso às tabelas, views e funções existentes. O que ele puder ver virá de funções próprias.
--
-- As comparações usam role::text para o setup_completo.sql rodar numa única transação.
-- =====================================================================

-- Equipe interna: administrador ou operador.
create or replace function public.is_store_member(p_store uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.store_members
                  where store_id = p_store and user_id = auth.uid() and active
                    and role::text in ('admin', 'operator'))
$$;

create or replace function public._require_role(p_store uuid, p_admin_only boolean default false)
returns public.member_role language plpgsql stable security definer set search_path = public as $$
declare v_role public.member_role;
begin
  if auth.uid() is null then
    raise exception 'Sessão expirada. Faça login novamente.' using errcode = '28000';
  end if;
  v_role := public.current_role_in_store(p_store);
  if v_role is null or v_role::text not in ('admin', 'operator') then
    raise exception 'Você não tem acesso a esta loja.' using errcode = '42501';
  end if;
  if p_admin_only and v_role <> 'admin' then
    raise exception 'Apenas administradores podem realizar esta operação.' using errcode = '42501';
  end if;
  return v_role;
end $$;

-- O convite não pode trocar, sem querer, o perfil de quem já tem acesso para/de representante.
create or replace function public.invite_member(p_store uuid, p_email text, p_role public.member_role)
returns text language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_email text := lower(trim(p_email)); v_current text;
begin
  perform public._require_role(p_store, true);
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido.' using errcode = '22023'; end if;
  select id into v_user from public.profiles where lower(email) = v_email;
  if v_user is not null then
    select role::text into v_current from public.store_members
     where store_id = p_store and user_id = v_user and active;
    if v_current is distinct from p_role::text and 'representative' in (v_current, p_role::text) and v_current is not null then
      raise exception 'Esta pessoa já tem acesso com outro perfil. Para trocar, use a lista de usuários.' using errcode = 'P0001';
    end if;
    insert into public.store_members(store_id, user_id, role) values (p_store, v_user, p_role)
    on conflict (store_id, user_id) do update set role = excluded.role, active = true;
    return 'added';
  end if;
  insert into public.store_invites(store_id, email, role, invited_by) values (p_store, v_email, p_role, auth.uid())
  on conflict (store_id, lower(email)) where accepted_at is null do update set role = excluded.role;
  perform public._audit(p_store, 'member_invited', 'store_invites', null, jsonb_build_object('email', v_email, 'role', p_role));
  return 'invited';
end $$;
