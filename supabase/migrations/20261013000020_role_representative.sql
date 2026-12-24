-- =====================================================================
-- Migration 020: perfil "representative" (representante comercial)
-- Rollback: supabase/rollback/20261013000020_rollback.sql
--
-- Arquivo separado porque um valor novo de enum não pode ser usado na mesma transação em que é
-- criado. A 021 (isolamento) precisa ser aplicada logo em seguida, antes de existir representante.
-- =====================================================================
alter type public.member_role add value if not exists 'representative';
