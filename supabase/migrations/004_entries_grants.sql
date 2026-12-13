-- Explicit table privileges for signed-in users.
-- Newer Supabase projects do not grant these automatically.
-- Safe to run more than once. Row level security still applies.

revoke all on public.entries from authenticated;
grant select, insert, delete on public.entries to authenticated;
grant update (event_name, event_datetime) on public.entries to authenticated;
