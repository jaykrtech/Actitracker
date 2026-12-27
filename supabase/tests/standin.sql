-- TEST ONLY. NEVER RUN THIS ON A REAL DATABASE.
--
-- A minimal imitation of the parts of Supabase that the migrations use, for
-- the throwaway container started by run.sh. It is not a copy of Supabase:
-- passing here does not replace trying a migration on the dev project.
--
-- psql variable auto_grants: on  = older projects (automatic grants)
--                            off = newer projects (no automatic grants)

do $$
begin
  if exists (select 1 from pg_namespace where nspname in ('auth', 'storage')) then
    raise exception 'This looks like a real or already prepared database. Refusing to run.';
  end if;
end $$;

create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;

grant usage on schema public to anon, authenticated, service_role;

\if :auto_grants
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
\endif

-- auth
create schema auth;
grant usage on schema auth to anon, authenticated, service_role;

create table auth.users (
  id    uuid primary key,
  email text
);

create function auth.jwt() returns jsonb
language sql stable
as $$
  select nullif(current_setting('request.jwt.claims', true), '')::jsonb;
$$;

create function auth.uid() returns uuid
language sql stable
as $$
  select nullif(auth.jwt() ->> 'sub', '')::uuid;
$$;

-- storage
create schema storage;
grant usage on schema storage to anon, authenticated, service_role;

create table storage.buckets (
  id                 text primary key,
  name               text not null unique,
  public             boolean default false,
  file_size_limit    bigint,
  allowed_mime_types text[]
);

create table storage.objects (
  id        uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets(id),
  name      text,
  -- The storage server fills this in, for example {"size": 1000, "mimetype": "image/png"}.
  metadata  jsonb
);
create unique index bucketid_objname on storage.objects (bucket_id, name);

-- On Supabase the app users hold these rights, so only the policies protect
-- the files.
alter table storage.buckets enable row level security;
alter table storage.objects enable row level security;
grant select, insert, update, delete on storage.buckets, storage.objects to anon, authenticated, service_role;

-- Folder parts of a path, without the file name.
create function storage.foldername(name text) returns text[]
language sql immutable
as $$
  select (string_to_array(name, '/'))[1 : cardinality(string_to_array(name, '/')) - 1];
$$;
