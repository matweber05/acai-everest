-- =====================================================================
-- Migration 022: cadastro de representantes
-- Rollback: supabase/rollback/20261013000022_rollback.sql
--
-- O acesso continua em store_members (perfil e ativo/inativo). Aqui ficam os dados comerciais e a
-- chave usada por leads, clientes e pedidos. A linha é criada automaticamente quando alguém passa a
-- ter o perfil representative (convite, cadastro ou troca de perfil). user_id é nulo enquanto o
-- representante ainda não tem conta.
-- =====================================================================
create table public.representatives (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete set null,
  name text not null check (length(trim(name)) between 1 and 160),
  email text not null,
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, store_id),          -- alvo das FKs compostas (garante a mesma loja)
  unique (store_id, user_id)
);
create unique index representatives_store_email_uq on public.representatives(store_id, lower(email));
create trigger representatives_updated before update on public.representatives
  for each row execute function public.tg_set_updated_at();
create trigger audit_representatives after insert or update or delete on public.representatives
  for each row execute function public.tg_audit_row();

alter table public.representatives enable row level security;
create policy representatives_select on public.representatives for select to authenticated
  using (user_id = auth.uid() or public.is_store_admin(store_id));
revoke all on public.representatives from anon, authenticated;
grant select on public.representatives to authenticated;   -- escrita só por funções

create or replace function public.tg_store_members_representative() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_email text; v_name text;
begin
  if new.role::text <> 'representative' then return new; end if;
  select coalesce(email, ''), coalesce(nullif(trim(full_name), ''), split_part(coalesce(email, ''), '@', 1))
    into v_email, v_name from public.profiles where id = new.user_id;
  update public.representatives set user_id = new.user_id
   where store_id = new.store_id and user_id is null and lower(email) = lower(v_email);
  insert into public.representatives(store_id, user_id, name, email)
  values (new.store_id, new.user_id, left(coalesce(nullif(v_name, ''), 'Representante'), 160), v_email)
  on conflict do nothing;
  return new;
end $$;
revoke all on function public.tg_store_members_representative() from public, anon, authenticated;
create trigger store_members_representative after insert or update of role on public.store_members
  for each row execute function public.tg_store_members_representative();

-- O representante não lê a tabela stores (tem taxas e regras financeiras): só o necessário para a tela.
create or replace function public.my_rep_memberships()
returns table (store_id uuid, name text, logo_path text, timezone text, representative_id uuid)
language sql stable security definer set search_path = public as $$
  select s.id, s.name, s.logo_path, s.timezone, r.id
    from public.store_members m
    join public.stores s on s.id = m.store_id
    join public.representatives r on r.store_id = m.store_id and r.user_id = m.user_id
   where m.user_id = auth.uid() and m.active and m.role::text = 'representative'
$$;
revoke all on function public.my_rep_memberships() from public, anon;
grant execute on function public.my_rep_memberships() to authenticated;
