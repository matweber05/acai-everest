drop function if exists public.update_b2b_lead(uuid, text, text);
drop function if exists public.list_b2b_leads();
drop function if exists public._require_lead_admin();
drop function if exists public.is_any_store_admin();
alter table public.b2b_leads drop column if exists handled_by, drop column if exists status_changed_at, drop column if exists internal_note;
