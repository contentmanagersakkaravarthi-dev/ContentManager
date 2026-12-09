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
\ir ../supabase/migrations/202612020001_key_image_access.sql
\ir ../supabase/migrations/202612020002_widget_pending.sql
\ir ../supabase/migrations/202612090001_profile_draft_bulk.sql
\ir ../supabase/migrations/202612090002_push_devices.sql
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
set request.jwt.claims = '{"amr":[{"method":"password","timestamp":1764612000}]}';
insert into storage.objects(bucket_id,name) values ('content-manager-images','11111111-1111-4111-8111-111111111111/' || repeat('c',64));
do $$
begin
 if (select count(*) from storage.objects) <> 2 then raise exception 'Expected server owner credential to import an image'; end if;
end $$;
set request.jwt.claim.sub = '22222222-2222-4222-8222-222222222222';
do $$
begin
 if exists (select from public.drafts) or exists (select from public.profiles) or exists (select from storage.objects) then raise exception 'Unexpected cross-user visibility'; end if;
 begin
  insert into storage.objects(bucket_id,name) values ('content-manager-images','22222222-2222-4222-8222-222222222222/' || repeat('d',64));
  raise exception 'An outsider password session must not import an image';
 exception when insufficient_privilege then null; end;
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

-- Deterministic timestamps and UUIDs exercise both ordering tie-breakers.
begin;
insert into public.profiles (id, owner_id, name, platform) values
 ('40000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', 'First in a tie', 'x'),
 ('40000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', 'Second in a tie', 'linkedin'),
 ('40000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', 'Newest profile group', 'mastodon'),
 ('40000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', 'No pending drafts', 'threads'),
 ('40000000-0000-4000-8000-000000000005', '22222222-2222-4222-8222-222222222222', 'Outside profile', 'x');
insert into public.drafts (id, owner_id, profile_id, request_id, title, body, status, created_at) values
 ('50000000-0000-4000-8000-000000000001', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000001', 'w1', 'Older ready', 'Private body', 'ready', '2020-01-01T00:00:00Z'),
 ('50000000-0000-4000-8000-000000000002', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000001', 'w2', 'Lower UUID', 'Private body', 'ready', '2026-12-01T10:00:00Z'),
 ('50000000-0000-4000-8000-000000000003', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000001', 'w3', 'Higher UUID', 'Private body', 'ready', '2026-12-01T10:00:00Z'),
 ('50000000-0000-4000-8000-000000000004', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000001', 'w4', 'New but shared', 'Private body', 'shared', '2026-12-01T22:00:00Z'),
 ('50000000-0000-4000-8000-000000000005', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000001', 'w5', 'New but archived', 'Private body', 'archived', '2026-12-01T23:00:00Z'),
 ('50000000-0000-4000-8000-000000000006', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000002', 'w6', 'Tied group', 'Private body', 'ready', '2026-12-01T10:00:00Z'),
 ('50000000-0000-4000-8000-000000000007', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000003', 'w7', 'Newest ready', 'Private body', 'ready', '2026-12-01T11:00:00Z'),
 ('50000000-0000-4000-8000-000000000008', '11111111-1111-4111-8111-111111111111', '40000000-0000-4000-8000-000000000004', 'w8', 'Only archived', 'Private body', 'archived', '2026-12-01T11:00:00Z'),
 ('50000000-0000-4000-8000-000000000009', '22222222-2222-4222-8222-222222222222', '40000000-0000-4000-8000-000000000005', 'w9', 'Outside draft', 'Private body', 'ready', '2026-12-01T12:00:00Z');

set local role authenticated;
set local request.jwt.claim.sub = '11111111-1111-4111-8111-111111111111';
set local request.jwt.claims = '{"amr":[{"method":"password"}]}';
do $$
declare expected jsonb := '{"profiles":[
 {"id":"40000000-0000-4000-8000-000000000003","name":"Newest profile group","platform":"mastodon","pending_count":1,
  "drafts":[{"id":"50000000-0000-4000-8000-000000000007","title":"Newest ready"}]},
 {"id":"40000000-0000-4000-8000-000000000001","name":"First in a tie","platform":"x","pending_count":3,
  "drafts":[{"id":"50000000-0000-4000-8000-000000000003","title":"Higher UUID"},{"id":"50000000-0000-4000-8000-000000000002","title":"Lower UUID"}]},
 {"id":"40000000-0000-4000-8000-000000000002","name":"Second in a tie","platform":"linkedin","pending_count":1,
  "drafts":[{"id":"50000000-0000-4000-8000-000000000006","title":"Tied group"}]}
]}'::jsonb;
begin
 if public.cm_widget_pending() is distinct from expected then raise exception 'Unexpected pending widget snapshot'; end if;
 update public.drafts set status = 'shared' where request_id = 'w7';
 if public.cm_widget_pending() is distinct from jsonb_build_object('profiles', (expected->'profiles') - 0) then
  raise exception 'Sharing the last ready draft should remove its profile';
 end if;
 update public.drafts set status = 'ready' where request_id = 'w7';
 if public.cm_widget_pending() is distinct from expected then raise exception 'Restoring a ready draft should restore its profile'; end if;
end $$;

do $$
declare
 target uuid := '40000000-0000-4000-8000-000000000001';
 previous_archive timestamptz := (select updated_at from public.drafts where request_id = 'w5');
begin
 if public.cm_manage_profile_drafts(target, 'archive') is distinct from 4 then raise exception 'Expected four newly archived drafts'; end if;
 if (select count(*) from public.drafts where profile_id = target and status = 'archived') <> 5 or
    (select updated_at from public.drafts where request_id = 'w5') is distinct from previous_archive or
    (select status from public.drafts where request_id = 'w6') is distinct from 'ready' then
  raise exception 'Bulk archive changed an already archived draft or another profile';
 end if;
 if public.cm_manage_profile_drafts(target, 'archive') is distinct from 0 then raise exception 'Repeat archive should be a no-op'; end if;
 if public.cm_manage_profile_drafts('40000000-0000-4000-8000-000000000005', 'delete') is not null then
  raise exception 'Outside profile should appear missing';
 end if;
 begin
  perform public.cm_manage_profile_drafts(null, 'delete');
  raise exception 'A missing profile must be rejected';
 exception when invalid_parameter_value then null; end;
 update public.drafts set status = 'ready' where request_id = 'w1';
 update public.drafts set status = 'shared' where request_id = 'w4';
 if public.cm_manage_profile_drafts(target, 'delete') is distinct from 5 then raise exception 'Expected all five drafts deleted regardless of status'; end if;
 if exists (select from public.drafts where profile_id = target) or
    not exists (select from public.profiles where id = target) or
    (select count(*) from public.drafts where request_id in ('w6', 'w7', 'w8')) <> 3 or
    (select count(*) from storage.objects) <> 2 then
  raise exception 'Bulk delete must preserve the selected profile, other drafts, and reusable images';
 end if;
 if public.cm_manage_profile_drafts(target, 'delete') is distinct from 0 then raise exception 'Empty profile should remain usable'; end if;
end $$;

set local request.jwt.claim.sub = '22222222-2222-4222-8222-222222222222';
do $$
begin
 if public.cm_widget_pending() is distinct from '{"profiles":[]}'::jsonb then raise exception 'Outsider can read the widget'; end if;
 begin
  perform public.cm_manage_profile_drafts('40000000-0000-4000-8000-000000000005', 'delete');
  raise exception 'An authenticated non-owner cannot use bulk delete';
 exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '11111111-1111-4111-8111-111111111111';
set local request.jwt.claims = '{"client_id":"33333333-3333-4333-8333-333333333333","aud":"https://studio.example.test/mcp"}';
do $$
begin
 if public.cm_widget_pending() is distinct from '{"profiles":[]}'::jsonb then raise exception 'OAuth client can read the widget'; end if;
 begin
  perform public.cm_manage_profile_drafts('40000000-0000-4000-8000-000000000002', 'archive');
  raise exception 'OAuth client cannot use bulk archive';
 exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$
begin
 begin
  perform public.cm_widget_pending();
  raise exception 'Anonymous widget read should fail';
 exception when insufficient_privilege then null; end;
 begin
  perform public.cm_manage_profile_drafts('40000000-0000-4000-8000-000000000002', 'delete');
  raise exception 'Anonymous bulk delete should fail';
 exception when insufficient_privilege then null; end;
end $$;
rollback;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '11111111-1111-4111-8111-111111111111';
set local request.jwt.claims = '{"amr":[{"method":"password"}]}';
do $$
declare
 initial_device uuid := '60000000-0000-4000-8000-000000000001';
 new_install uuid := '60000000-0000-4000-8000-000000000002';
 second_device uuid := '60000000-0000-4000-8000-000000000003';
 old_revision uuid;
 first_token text := repeat('ab', 32);
begin
 perform public.cm_register_push_device(initial_device, upper(first_token));
 select revision into strict old_revision from public.cm_push_targets() where device_id = initial_device and token = first_token;
 perform public.cm_register_push_device(initial_device, first_token);
 perform public.cm_remove_push_device(initial_device, old_revision);
 if (select count(*) from public.cm_push_targets()) <> 1 then
  raise exception 'Re-registration should preserve a single target against stale APNs cleanup';
 end if;
 perform public.cm_register_push_device(second_device, repeat('bc', 12));
 perform public.cm_register_push_device(new_install, first_token);
 if exists (select from public.cm_push_targets() where device_id = initial_device) or
    not exists (select from public.cm_push_targets() where device_id = new_install and token = first_token) then
  raise exception 'Reinstalled token should transfer to the new device ID';
 end if;
 perform public.cm_remove_push_device(initial_device);
 perform public.cm_remove_push_device(second_device);
 perform public.cm_remove_push_device(second_device);
 if (select count(*) from public.cm_push_targets() where device_id = new_install) <> 1 or
    (select count(*) from public.cm_push_targets()) <> 1 then
  raise exception 'Removing a device must keep other installs opted in';
 end if;
 begin
  perform token from private.push_devices;
  raise exception 'Direct access to push tokens must fail';
 exception when insufficient_privilege then null; end;
 begin
  perform public.cm_register_push_device(second_device, 'a0z0');
  raise exception 'Malformed push tokens must be rejected';
 exception when invalid_parameter_value then null; end;
end $$;

set local request.jwt.claims = '{"amr":[{"method":"otp"}]}';
do $$
begin
 begin
  perform public.cm_register_push_device('60000000-0000-4000-8000-000000000001', repeat('ab', 32));
  raise exception 'Legacy OTP sessions cannot register push tokens';
 exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claims = '{"client_id":"33333333-3333-4333-8333-333333333333","amr":[{"method":"password"}]}';
do $$
begin
 begin
  perform public.cm_push_targets();
  raise exception 'OAuth clients cannot access push tokens';
 exception when insufficient_privilege then null; end;
end $$;
set local request.jwt.claim.sub = '22222222-2222-4222-8222-222222222222';
set local request.jwt.claims = '{"amr":[{"method":"password"}]}';
do $$
begin
 begin
  perform public.cm_remove_push_device('60000000-0000-4000-8000-000000000002');
  raise exception 'Outsiders cannot remove an owner device';
 exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$
begin
 begin
  perform public.cm_push_targets();
  raise exception 'Anonymous access to push tokens must fail';
 exception when insufficient_privilege then null; end;
end $$;
rollback;
