-- 003_keep_alive_rpc.sql
-- PLAN.md T4.6: keep-alive ping without table access.
--
-- The GitHub Actions keep-alive workflow calls this function through
-- POST /rest/v1/rpc/keep_alive using the anon key. anon has no privileges
-- on public.entries (or any table), so the ping must not read a table.
-- The function touches no table and returns a constant.
--
-- search_path is empty so nothing can be resolved through a schema an
-- attacker controls. EXECUTE is limited to anon and authenticated.
--
-- Idempotent: CREATE OR REPLACE, REVOKE and GRANT are safe to run repeatedly.
-- No table privileges, RLS policies or earlier migrations are changed.

create or replace function public.keep_alive()
returns integer
language sql
stable
set search_path = ''
as $$
  select 1
$$;

revoke execute on function public.keep_alive() from public;
grant execute on function public.keep_alive() to anon, authenticated;
