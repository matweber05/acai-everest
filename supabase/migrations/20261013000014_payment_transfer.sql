-- Forma de pagamento "Transferência"
alter type public.payment_method add value if not exists 'transfer';
