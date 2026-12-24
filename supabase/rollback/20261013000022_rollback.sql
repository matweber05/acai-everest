-- Rode antes o rollback da 023.
drop trigger if exists store_members_representative on public.store_members;
drop function if exists public.tg_store_members_representative();
drop function if exists public.my_rep_memberships();
drop table if exists public.representatives;
