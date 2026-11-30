-- 002_entries_update_columns.sql
-- PLAN.md T4.5: column-level privileges on public.entries.
--
-- After insert, the API (role `authenticated`) may only change
-- event_name and event_datetime. points, category_id, activity_id,
-- criteria_id, units, file_path and supersedes_id (and user_id, id,
-- created_at) cannot be changed via the API once inserted.
--
-- The updated_at trigger still works: values assigned inside a trigger
-- function (new.updated_at = now()) are not subject to column privileges.
--
-- Idempotent: REVOKE/GRANT are safe to run repeatedly.
-- RLS policies from 001 are unchanged and still apply on top of this.

revoke update on public.entries from authenticated;
grant update (event_name, event_datetime) on public.entries to authenticated;

revoke all on public.entries from anon;

-- ---------------------------------------------------------------
-- Verification (run manually after applying; comments only)
-- ---------------------------------------------------------------
-- begin; set local role authenticated; update public.entries set event_name = event_name where false; rollback;   -- expected: success, UPDATE 0
-- begin; set local role authenticated; update public.entries set points = points where false; rollback;           -- expected: ERROR permission denied for table entries
