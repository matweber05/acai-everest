-- Liga a atualização diária da Inteligência Comercial (rodar uma vez na produção, só com autorização).
-- 09:00 UTC = 6h em São Paulo. Só processa lojas com "Atualização automática" ligada na tela.
-- Não envia mensagem a ninguém: apenas gera e resolve alertas dentro do sistema.
select cron.schedule('inteligencia-comercial', '0 9 * * *', $$ select public.intel_tick() $$);

-- Para desligar: select cron.unschedule('inteligencia-comercial');
