-- Isolated PostgreSQL test fixture. Run on an empty disposable database only.
-- Run: psql "$DISPOSABLE_DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/content-policies.sql
-- BOOTSTRAP
create schema auth;
create role anon;
create role authenticated;
create role service_role;
create role supabase_auth_admin;
create schema storage;
create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(bucket_id text references storage.buckets(id), name text, primary key(bucket_id,name));
alter table storage.objects enable row level security;
grant usage on schema storage to authenticated;
grant select, insert, update, delete on storage.objects to authenticated;
create table auth.users (id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
$$;
grant usage on schema auth, public to authenticated, anon;
\ir ../supabase/migrations/001_content.sql
\ir ../supabase/migrations/002_mcp_oauth.sql
\ir ../supabase/migrations/202612010004_images.sql
-- ASSERTIONS
insert into auth.users values ('11111111-1111-4111-8111-111111111111','owner@example.test'), ('22222222-2222-4222-8222-222222222222','outsider@example.test');
insert into private.content_owner (user_id) values ('11111111-1111-4111-8111-111111111111');
insert into public.cm_mcp_binding(client_id, resource) values ('33333333-3333-4333-8333-333333333333', 'https://studio.example.test/mcp');
set role supabase_auth_admin;
do $$
declare output jsonb;
begin
 output := public.cm_mcp_token_hook('{"claims":{"client_id":"33333333-3333-4333-8333-333333333333","aud":"authenticated"}}');
 if output->'claims'->>'aud' <> 'https://studio.example.test/mcp' then raise exception 'MCP audience binding failed'; end if;
 output := public.cm_mcp_token_hook('{"claims":{"aud":"authenticated"}}');
 if output->'claims'->>'aud' <> 'authenticated' then raise exception 'Direct audience should be unchanged'; end if;
end $$;
set role authenticated;
set request.jwt.claim.sub = '11111111-1111-4111-8111-111111111111';
insert into public.profiles(name,platform,handle) values ('AI Desk','x','@aidesk') on conflict (owner_id,platform,handle) do nothing returning id;
insert into public.profiles(name,platform,handle) values ('AI Desk','x','@aidesk') on conflict (owner_id,platform,handle) do nothing returning id;
insert into public.drafts(profile_id, request_id, title, body, source_url) select id,'hour-1','One','First','https://example.test/path' from public.profiles on conflict(owner_id, request_id) do nothing returning id;
insert into public.drafts(profile_id, request_id, title, body) select id,'hour-1','Different','Conflict' from public.profiles on conflict(owner_id, request_id) do nothing returning id;
update public.drafts set status = 'shared' where request_id='hour-1';
do $$
begin
 if (select count(*) from public.profiles) <> 1 or (select count(*) from public.drafts where status='shared' and title='One') <> 1 then raise exception 'Create, deduplication or owner status update failed'; end if;
 begin
  update public.drafts set title='Unwanted';
  raise exception 'Content update should fail';
 exception when insufficient_privilege then null; end;
 begin
  delete from public.drafts;
  raise exception 'Delete should fail';
 exception when insufficient_privilege then null; end;
 begin
  insert into public.drafts(profile_id,request_id,title,body) values ('22222222-2222-4222-8222-222222222222','bad-ref','Title','Body');
  raise exception 'Foreign-key validation should fail';
 exception when foreign_key_violation then null; end;
end $$;

set request.jwt.claims = '{"client_id":"33333333-3333-4333-8333-333333333333","aud":"https://studio.example.test/mcp"}';
insert into storage.objects(bucket_id,name) values ('content-manager-images','11111111-1111-4111-8111-111111111111/' || repeat('a',64));
do $$
begin
 if (select count(*) from public.drafts) <> 1 or (select count(*) from storage.objects) <> 1 then raise exception 'Expected bound connector to read drafts and imported image'; end if;
 begin
  insert into storage.objects(bucket_id, name) values ('content-manager-images','22222222-2222-4222-8222-222222222222/' || repeat('b',64));
  raise exception 'Image must belong to owner';
 exception when insufficient_privilege then null; end;
end $$;
do $$
declare changed integer;
begin
 update public.drafts set status = 'archived';
 get diagnostics changed = row_count;
 if changed <> 0 then raise exception 'OAuth status change should fail'; end if;
end $$;
set request.jwt.claims = '{"client_id":"33333333-3333-4333-8333-333333333333","aud":"https://wrong.example.test/mcp"}';
do $$
begin
 if exists(select from public.drafts) or exists(select from storage.objects) then raise exception 'Wrong audience can read'; end if;
end $$;
set request.jwt.claims = '{"client_id":"44444444-4444-4444-8444-444444444444","aud":"https://studio.example.test/mcp"}';
do $$
begin
 if exists(select from public.profiles) then raise exception 'Wrong client can read'; end if;
end $$;
set request.jwt.claims = '{}';
do $$
begin
 if (select count(*) from storage.objects) <> 1 then raise exception 'Expected direct mobile image read'; end if;
 begin
  insert into storage.objects(bucket_id,name) values ('content-manager-images','11111111-1111-4111-8111-111111111111/' || repeat('b',64));
  raise exception 'Direct image upload should fail';
 exception when insufficient_privilege then null; end;
end $$;
set request.jwt.claim.sub = '22222222-2222-4222-8222-222222222222';
do $$
begin
 if exists (select from public.drafts) or exists (select from public.profiles) or exists (select from storage.objects) then raise exception 'Unexpected cross-user visibility'; end if;
 begin
  insert into public.profiles(name,platform,handle) values ('Outsider','x','@other');
  raise exception 'Expected RLS insert rejection';
 exception when insufficient_privilege then null; end;
 begin
  insert into private.content_owner(user_id) values ('22222222-2222-4222-8222-222222222222');
  raise exception 'Expected owner registration rejection';
 exception when insufficient_privilege then null; end;
end $$;
set role anon;
do $$
begin
 begin
  perform id from public.drafts;
  raise exception 'Anonymous read should fail';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
