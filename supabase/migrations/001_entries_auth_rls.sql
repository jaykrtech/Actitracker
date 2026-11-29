-- 001_entries_auth_rls.sql
-- PLAN.md T1.1: entries table, RLS, private storage bucket 'entry-files'.
-- Idempotent. Does NOT touch the legacy `certificates` table or bucket.

-- ---------------------------------------------------------------
-- Helper: is the caller a college (@bmsce.ac.in) user?
-- Reads the email claim from the JWT. Defined once, used everywhere.
-- ---------------------------------------------------------------
create or replace function public.is_college_user()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce(
    lower(auth.jwt() ->> 'email') ~ '^[^@]+@bmsce\.ac\.in$',
    false  -- null/missing email claim => false
  );
$$;

grant execute on function public.is_college_user() to authenticated;

-- ---------------------------------------------------------------
-- Table
-- ---------------------------------------------------------------
create table if not exists public.entries (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid()
                  references auth.users(id) on delete cascade,
  category_id   text not null,
  activity_id   text not null,
  criteria_id   text,
  event_name    text not null
                  constraint entries_event_name_not_blank
                  check (length(btrim(event_name)) > 0),
  points        numeric(5,1) not null
                  constraint entries_points_range
                  check (points between 0 and 20),
  units         numeric
                  constraint entries_units_positive
                  check (units is null or units > 0),
  event_datetime timestamptz not null,
  file_path     text not null,
  -- Not owner-checked in DB; rules engine must ignore supersedes_id values not found in the user's own entries.
  supersedes_id uuid references public.entries(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- file_path must live in the owner's folder and contain no path traversal
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'entries_file_path_owner'
      and conrelid = 'public.entries'::regclass
  ) then
    alter table public.entries
      add constraint entries_file_path_owner
      check (
        starts_with(file_path, user_id::text || '/')
        and position('..' in file_path) = 0
      );
  end if;
end $$;

create index if not exists entries_user_id_idx on public.entries (user_id);

-- updated_at trigger
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists entries_set_updated_at on public.entries;
create trigger entries_set_updated_at
  before update on public.entries
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------
-- Row Level Security (no policy for anon => anon gets nothing)
-- ---------------------------------------------------------------
alter table public.entries enable row level security;

drop policy if exists entries_select_own on public.entries;
create policy entries_select_own on public.entries
  for select to authenticated
  using (user_id = (select auth.uid()) and public.is_college_user());

drop policy if exists entries_insert_own on public.entries;
create policy entries_insert_own on public.entries
  for insert to authenticated
  with check (user_id = (select auth.uid()) and public.is_college_user());

drop policy if exists entries_update_own on public.entries;
create policy entries_update_own on public.entries
  for update to authenticated
  using (user_id = (select auth.uid()) and public.is_college_user())
  with check (user_id = (select auth.uid()) and public.is_college_user());

drop policy if exists entries_delete_own on public.entries;
create policy entries_delete_own on public.entries
  for delete to authenticated
  using (user_id = (select auth.uid()) and public.is_college_user());

-- ---------------------------------------------------------------
-- Storage bucket (private, 2 MB, pdf/jpeg/png)
-- ---------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'entry-files',
  'entry-files',
  false,
  2097152,
  array['application/pdf', 'image/jpeg', 'image/png']
)
on conflict (id) do update set
  name               = excluded.name,
  public             = excluded.public,
  file_size_limit    = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- ---------------------------------------------------------------
-- Storage policies: path must be <auth.uid()>/<filename>
-- ---------------------------------------------------------------
drop policy if exists entry_files_select_own on storage.objects;
create policy entry_files_select_own on storage.objects
  for select to authenticated
  using (
    bucket_id = 'entry-files'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.is_college_user()
  );

drop policy if exists entry_files_insert_own on storage.objects;
create policy entry_files_insert_own on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'entry-files'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.is_college_user()
  );

drop policy if exists entry_files_update_own on storage.objects;
create policy entry_files_update_own on storage.objects
  for update to authenticated
  using (
    bucket_id = 'entry-files'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.is_college_user()
  )
  with check (
    bucket_id = 'entry-files'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.is_college_user()
  );

drop policy if exists entry_files_delete_own on storage.objects;
create policy entry_files_delete_own on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'entry-files'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.is_college_user()
  );

-- ---------------------------------------------------------------
-- Verification queries (run manually after applying; comments only)
-- ---------------------------------------------------------------
-- Policies on public.entries:
--   select policyname, cmd, roles, qual, with_check
--   from pg_policies
--   where schemaname = 'public' and tablename = 'entries'
--   order by cmd;
--
-- Policies on storage.objects for this bucket:
--   select policyname, cmd, roles, qual, with_check
--   from pg_policies
--   where schemaname = 'storage' and tablename = 'objects'
--     and (qual like '%entry-files%' or with_check like '%entry-files%')
--   order by cmd;
--
-- Bucket settings:
--   select id, name, public, file_size_limit, allowed_mime_types
--   from storage.buckets
--   where id = 'entry-files';
--
-- RLS enabled?
--   select relrowsecurity from pg_class where oid = 'public.entries'::regclass;
