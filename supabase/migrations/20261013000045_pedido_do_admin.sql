-- =====================================================================
-- Migration 045: o administrador emite pedido sem aprovação
-- Rollback: supabase/rollback/20261013000045_rollback.sql
--
-- O pedido nasce aprovado. Fica com o representante do cliente; cliente sem representante gera
-- pedido sem representante (sem comissão). Converter em venda continua sendo o passo que baixa estoque.
-- =====================================================================
alter table public.orders alter column representative_id drop not null;

-- sem representante não há quem ajuste nem reenvie: o pedido não pode voltar para essas situações
create or replace function public.tg_orders_needs_rep() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.representative_id is null and new.status in ('PENDING_APPROVAL', 'NEEDS_REVISION', 'REJECTED') then
    raise exception 'Este pedido não tem representante. Cancele e emita um novo.' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function public.tg_orders_needs_rep() from public, anon, authenticated;
create trigger orders_needs_rep before update on public.orders for each row execute function public.tg_orders_needs_rep();

create or replace function public._order_header(o public.orders) returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(o) || jsonb_build_object(
    'customer_name', coalesce(c.trade_name, c.name), 'customer_code', c.code,
    'representative_name', (select name from public.representatives where id = o.representative_id),
    'sale_number', (select number from public.sales where id = o.converted_sale_id))
  from public.customers c where c.id = o.customer_id
$$;

create or replace function public.tg_order_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare v record;
begin
  select o.number, o.store_id, r.user_id as rep_user, r.name as rep_name, coalesce(c.trade_name, c.name) as customer into v
    from public.orders o join public.customers c on c.id = o.customer_id
    left join public.representatives r on r.id = o.representative_id where o.id = new.order_id;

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

-- p_data: {customer_id, items:[{product_id, quantity, unit_price}], discount, notes, delivery_address, commercial_terms}
create or replace function public.admin_create_order(p_store uuid, p_data jsonb, p_request_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_key uuid; v_prev jsonb; o public.orders; c public.customers; v_subtotal numeric; v_discount numeric;
begin
  perform public._require_role(p_store, true);
  v_key := case when p_request_id is not null then md5('admin_order:' || auth.uid()::text || ':' || p_request_id::text)::uuid end;
  v_prev := public._idem_begin(p_store, v_key);
  if v_prev is not null then return v_prev; end if;

  select * into c from public.customers where id = (p_data->>'customer_id')::uuid and store_id = p_store and active;
  if not found then raise exception 'Escolha um cliente ativo.' using errcode = '22023'; end if;

  -- nasce rascunho e é aprovado em seguida: os avisos e o follow-up reagem à aprovação
  insert into public.orders(store_id, number, customer_id, representative_id, created_by)
  values (p_store, public._next_number(p_store, 'order'), c.id, c.representative_id, auth.uid()) returning * into o;
  v_subtotal := public._order_write_items(p_store, o.id, p_data->'items', true);
  v_discount := round(coalesce(nullif(p_data->>'discount', '')::numeric, 0), 2);
  if v_discount < 0 or v_discount > v_subtotal then raise exception 'Desconto inválido.' using errcode = '22023'; end if;

  begin
    update public.orders set subtotal = v_subtotal, discount = v_discount, total = v_subtotal - v_discount,
           notes = nullif(trim(coalesce(p_data->>'notes', '')), ''),
           delivery_address = nullif(trim(coalesce(p_data->>'delivery_address', '')), ''),
           commercial_terms = nullif(trim(coalesce(p_data->>'commercial_terms', '')), ''),
           status = 'APPROVED', approved_at = now(), approved_by = auth.uid()
     where id = o.id returning * into o;
  exception when check_violation then
    raise exception 'Observações, endereço ou condição comercial longos demais.' using errcode = '22023';
  end;

  perform public._order_log(o, 'created', null);
  perform public._order_log(o, 'approved', 'DRAFT');
  return public._idem_end(p_store, v_key, 'admin_create_order',
    jsonb_build_object('id', o.id, 'number', o.number, 'status', o.status, 'total', o.total));
end $$;
revoke all on function public.admin_create_order(uuid, jsonb, uuid) from public, anon;
grant execute on function public.admin_create_order(uuid, jsonb, uuid) to authenticated;

-- a conversa informa o cliente para o botão "Fazer novo pedido" (lead já convertido conta)
create or replace function public.admin_wa_conversation(p_store uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.whatsapp_conversations;
begin
  c := public._wa_require_conv(p_store, p_id);
  return jsonb_build_object('conversation', to_jsonb(c),
    'order_customer_id', coalesce(c.customer_id, (select customer_id from public.b2b_leads where id = c.lead_id)),
    'window_open', coalesce(c.last_inbound_at > now() - interval '24 hours', false),
    'assigned_name', (select full_name from public.profiles where id = c.assigned_to),
    'representative_name', (select name from public.representatives where id = public._wa_rep(c.lead_id, c.customer_id)),
    'messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'store_id' - 'conversation_id' order by m.id), '[]'::jsonb)
                   from (select m.*, p.full_name as author_name from public.whatsapp_messages m
                          left join public.profiles p on p.id = m.author_id
                         where m.conversation_id = c.id order by m.id desc limit 300) m));
end $$;
