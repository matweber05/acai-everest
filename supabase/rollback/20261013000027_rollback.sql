drop trigger if exists sales_cancel_order on public.sales;
drop function if exists public.tg_sales_cancel_order();
drop function if exists public.rep_list_products(uuid),
  public.rep_save_order(uuid, uuid, jsonb, boolean, uuid),
  public.rep_cancel_order(uuid, uuid, text),
  public.rep_list_orders(uuid),
  public.rep_get_order(uuid, uuid),
  public.staff_list_orders(uuid),
  public.staff_get_order(uuid, uuid),
  public.admin_check_order(uuid, uuid),
  public.admin_review_order(uuid, uuid, text, text, boolean),
  public.admin_update_order(uuid, uuid, jsonb),
  public.admin_cancel_order(uuid, uuid, text),
  public.staff_convert_order(uuid, uuid, text, date),
  public.staff_advance_order(uuid, uuid, text);
drop function if exists public._order_log(public.orders, text, text, text, jsonb), public._order_write_items(uuid, uuid, jsonb, boolean),
  public._order_items_json(uuid), public._order_header(public.orders), public._order_detail(public.orders), public._order_lock(uuid, uuid);
