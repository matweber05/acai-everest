-- =====================================================================
-- Açaí Everest — Migration 006: regras de repasse dos canais de aplicativo
-- stores.payout_rules guarda, por canal (ifood, 99food, keeta…), quando a plataforma paga a loja:
--   {"keeta": {"cycle":"weekly","weekday":3}}   -- semana seg–dom, paga na quarta seguinte
--   {"ifood": {"cycle":"delay","days":30}}      -- N dias após a venda
--   {"99food": {"cycle":"monthly","day":10}}    -- dia X do mês seguinte
-- Canal sem regra salva usa o padrão do app (semanal, quarta-feira).
-- =====================================================================
alter table public.stores
  add column payout_rules jsonb not null default '{}'::jsonb,
  add constraint payout_rules_is_object check (jsonb_typeof(payout_rules) = 'object');

grant update (payout_rules) on public.stores to authenticated;
