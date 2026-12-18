-- =====================================================================
-- Açaí Everest — Migration 009: forma de pagamento padrão do cliente
--   payment_method: como o cliente costuma pagar (pré-preenche o pedido).
--   payment_terms:  condições livres (ex.: "boleto 30 dias", "Pix na entrega").
-- =====================================================================
alter table public.customers
  add column payment_method public.payment_method,
  add column payment_terms text check (payment_terms is null or length(payment_terms) <= 200);

grant insert (payment_method, payment_terms) on public.customers to authenticated;
grant update (payment_method, payment_terms) on public.customers to authenticated;
