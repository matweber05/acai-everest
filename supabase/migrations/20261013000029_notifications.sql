-- =====================================================================
-- Migration 029: notificações internas
-- Rollback: supabase/rollback/20261013000029_rollback.sql
-- Cada pessoa lê só as próprias, enquanto for membro ativo da loja, e só pode marcar como lidas.
-- São criadas pelo banco (gatilhos); quem fez a ação não é avisado dela.
-- =====================================================================
create table public.notifications (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null,
  title text not null,
  body text,
  link text,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index notifications_user_idx on public.notifications(user_id, store_id, id desc);
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (read_at) on public.notifications to authenticated;

create policy notifications_read on public.notifications for select to authenticated
  using (user_id = auth.uid() and exists (select 1 from public.store_members m
          where m.store_id = notifications.store_id and m.user_id = auth.uid() and m.active));
create policy notifications_mark on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Avisa uma pessoa, se for membro ativo da loja e não for quem fez a ação.
create or replace function public._notify(p_store uuid, p_user uuid, p_kind text, p_title text, p_body text, p_link text)
returns void language sql security definer set search_path = public as $$
  insert into public.notifications(store_id, user_id, kind, title, body, link)
  select p_store, p_user, p_kind, p_title, left(p_body, 400), p_link
   where p_user is distinct from auth.uid()
     and exists (select 1 from public.store_members m where m.store_id = p_store and m.user_id = p_user and m.active)
$$;

create or replace function public.tg_order_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v record;
begin
  select o.number, o.store_id, r.user_id as rep_user, r.name as rep_name, coalesce(c.trade_name, c.name) as customer into v
    from public.orders o join public.representatives r on r.id = o.representative_id
    join public.customers c on c.id = o.customer_id where o.id = new.order_id;

  if new.action = 'submitted' then
    perform public._notify(v.store_id, m.user_id, 'order_submitted', 'Pedido #' || v.number || ' para aprovar',
              v.rep_name || ' · ' || v.customer, '/pedidos?pedido=' || new.order_id)
       from public.store_members m where m.store_id = v.store_id and m.active and m.role::text = 'admin';
  elsif new.action in ('approved', 'rejected', 'revision_requested', 'converted', 'shipped', 'delivered', 'cancelled') then
    perform public._notify(v.store_id, v.rep_user, 'order_' || new.action,
      'Pedido #' || v.number || ' ' || case new.action
        when 'approved' then 'aprovado' when 'rejected' then 'rejeitado' when 'revision_requested' then 'precisa de ajustes'
        when 'converted' then 'em processamento' when 'shipped' then 'enviado' when 'delivered' then 'entregue' else 'cancelado' end,
      v.customer || coalesce(' — ' || new.notes, ''), '/pedidos?pedido=' || new.order_id);
  end if;
  return new;
end $$;
create trigger order_approvals_notify after insert on public.order_approvals
  for each row execute function public.tg_order_notify();

create or replace function public.tg_lead_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_old uuid;
begin
  if tg_op = 'UPDATE' then
    if new.representative_id is not distinct from old.representative_id then return new; end if;
    v_old := old.representative_id;
  end if;
  if new.store_id is null then return new; end if;
  if v_old is not null then
    perform public._notify(new.store_id, (select user_id from public.representatives where id = v_old),
      'lead_transferred', 'Lead transferido', new.business_name || ' saiu da sua lista', '/leads');
  end if;
  if new.representative_id is not null then
    perform public._notify(new.store_id, (select user_id from public.representatives where id = new.representative_id),
      'lead_assigned', 'Novo lead para você', new.business_name || ' · ' || new.contact_name, '/leads');
  end if;
  return new;
end $$;
create trigger b2b_leads_notify after insert or update of representative_id on public.b2b_leads
  for each row execute function public.tg_lead_notify();

revoke all on function public._notify(uuid, uuid, text, text, text, text), public.tg_order_notify(), public.tg_lead_notify()
  from public, anon, authenticated;
