-- =====================================================================
-- Açaí Everest — Migration 007: formas de pagamento "Apps" e "Faturado"
-- 'app'      = cliente pagou pelo aplicativo (iFood, 99Food, Keeta…)
-- 'invoiced' = venda faturada (paga depois, por boleto/transferência)
-- =====================================================================
alter type public.payment_method add value if not exists 'app';
alter type public.payment_method add value if not exists 'invoiced';
