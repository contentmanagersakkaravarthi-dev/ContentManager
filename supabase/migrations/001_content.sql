begin;

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- Provision exactly one Auth user with the SQL in the setup guide.
create table private.content_owner (
  singleton boolean primary key default true check (singleton),
  user_id uuid not null unique references auth.users(id) on delete cascade
);
revoke all on table private.content_owner from public, anon, authenticated;

create function private.is_content_owner()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from private.content_owner where user_id = (select auth.uid()))
$$;
revoke all on function private.is_content_owner() from public, anon;
grant execute on function private.is_content_owner() to authenticated;

create table public.profiles (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 100),
  platform text not null check (platform ~ '^[a-z0-9][a-z0-9_-]{0,31}$'),
  handle text not null default '' check (length(handle) <= 150),
  created_at timestamptz not null default now(),
  unique (owner_id, platform, handle),
  unique (owner_id, id)
);

create table public.drafts (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  profile_id uuid not null,
  request_id text not null check (length(trim(request_id)) between 1 and 160),
  title text not null check (length(trim(title)) between 1 and 180),
  body text not null check (length(trim(body)) between 1 and 15000),
  source_url text check (length(source_url) <= 2048 and source_url ~* '^https://[^/@[:space:]]+([/?#]|$)'),
  image_url text check (length(image_url) <= 2048 and image_url ~* '^https://[^/@[:space:]]+([/?#]|$)'),
  status text not null default 'ready' check (status in ('ready', 'shared', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, request_id),
  foreign key (owner_id, profile_id) references public.profiles(owner_id, id) on delete cascade
);
create index drafts_inbox on public.drafts (owner_id, created_at desc, id desc);
create index drafts_profile_inbox on public.drafts (owner_id, profile_id, created_at desc, id desc);

create function private.touch_draft() returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.status is distinct from old.status then
    new.updated_at := clock_timestamp();
  end if;
  return new;
end
$$;
revoke all on function private.touch_draft() from public, anon, authenticated;
create trigger touch_draft before update on public.drafts
for each row execute function private.touch_draft();

alter table public.profiles enable row level security;
alter table public.drafts enable row level security;
revoke all on public.profiles, public.drafts from public, anon, authenticated;
grant select on public.profiles, public.drafts to authenticated;
grant insert (name, platform, handle) on public.profiles to authenticated;
grant insert (profile_id, request_id, title, body, source_url, image_url) on public.drafts to authenticated;
grant update (status) on public.drafts to authenticated;

create policy owner_read_profiles on public.profiles for select to authenticated
using ((select private.is_content_owner()) and owner_id = (select auth.uid()));
create policy owner_create_profiles on public.profiles for insert to authenticated
with check ((select private.is_content_owner()) and owner_id = (select auth.uid()));
create policy owner_read_drafts on public.drafts for select to authenticated
using ((select private.is_content_owner()) and owner_id = (select auth.uid()));
create policy owner_create_drafts on public.drafts for insert to authenticated
with check ((select private.is_content_owner()) and owner_id = (select auth.uid()));
create policy owner_update_draft_status on public.drafts for update to authenticated
using ((select private.is_content_owner()) and owner_id = (select auth.uid()) and ((select auth.jwt()) ->> 'client_id') is null)
with check ((select private.is_content_owner()) and owner_id = (select auth.uid()) and ((select auth.jwt()) ->> 'client_id') is null);

commit;
