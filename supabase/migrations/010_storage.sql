-- 010_storage.sql
-- V2-10: the private bucket for submission files, and every storage rule of
-- v2. Does not touch the v1 bucket entry-files or its rules.
--
-- Path: <person id>/<submission id>/<file id>, three lowercase uuids, the same
-- as submission_files.storage_path.
--
--   upload   a student, into their own folder. The files come before the
--            submission is saved, so the submission may not exist yet. If it
--            exists, it must be theirs and not approved or withdrawn.
--   read     the student: their own folder. The current proctor: only files
--            listed in submission_files. An admin: never.
--   change   nobody. There is no update or delete rule, so nobody using the
--            app can replace or remove a file.
--
-- Size and type are limits of the bucket. The storage server checks them, not
-- the database.
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once. Needs 009_access.sql.

begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'submission-files',
  'submission-files',
  false,
  2097152,
  array['application/pdf', 'image/jpeg', 'image/png']
)
on conflict (id) do update set
  name               = excluded.name,
  public             = excluded.public,
  file_size_limit    = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- May the caller upload a file to this path? A badly formed path gives false:
-- the case makes sure that nothing is read as a uuid before the format is
-- known to be right.
-- SECURITY DEFINER: the caller cannot see the submissions of others, so
-- without it another student's submission would look like one that does not
-- exist yet.
create or replace function public.can_upload_file(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when path ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}){2}$' then
      split_part(path, '/', 1)::uuid = (select public.current_person_id())
      and (select public.has_role('student'))
      and not exists (
        select 1 from public.submissions s
        where s.id = split_part(path, '/', 2)::uuid
          and (s.student_id <> split_part(path, '/', 1)::uuid or s.status in ('approved', 'withdrawn')))
    else false
  end;
$$;

revoke all on function public.can_upload_file(text) from public, anon, authenticated, service_role;
grant execute on function public.can_upload_file(text) to authenticated;

drop policy if exists submission_files_upload on storage.objects;
create policy submission_files_upload on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'submission-files'
    and public.can_upload_file(name)
  );

-- The second part follows the rules of public.submission_files (009): a
-- current proctor finds the files of their students there, an admin nothing.
drop policy if exists submission_files_download on storage.objects;
create policy submission_files_download on storage.objects
  for select to authenticated
  using (
    bucket_id = 'submission-files'
    and (
      (split_part(name, '/', 1) = (select public.current_person_id())::text
       and (select public.has_role('student')))
      or name in (select f.storage_path from public.submission_files f)
    )
  );

commit;
