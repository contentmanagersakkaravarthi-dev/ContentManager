-- A dedicated OAuth client is bound to one resource. Only a database administrator
-- can change the registration. First-party (OTP) tokens retain their original claims.
create table public.cm_mcp_binding (
  singleton boolean primary key default true check (singleton),
  client_id uuid not null unique,
  resource text not null check (resource ~ '^https://[^/?#[:space:]]+/mcp$')
);
alter table public.cm_mcp_binding enable row level security;
revoke all on public.cm_mcp_binding from public, anon, authenticated, service_role;
grant select on public.cm_mcp_binding to supabase_auth_admin;
create policy cm_read_hook_binding on public.cm_mcp_binding for select to supabase_auth_admin using (true);

create function public.cm_mcp_token_hook(event jsonb)
returns jsonb
language plpgsql stable security invoker
set search_path = ''
as $$
declare
  claims jsonb := event->'claims';
  resource_id text;
begin
  select b.resource into resource_id from public.cm_mcp_binding b
   where b.client_id::text = coalesce(claims->>'client_id', event->>'client_id');
  if resource_id is not null then
    claims := jsonb_set(claims, '{aud}', to_jsonb(resource_id));
  end if;
  return jsonb_build_object('claims', claims);
end;
$$;
revoke all on function public.cm_mcp_token_hook(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.cm_mcp_token_hook(jsonb) to supabase_auth_admin;
grant usage on schema public to supabase_auth_admin;

-- Read only the request's server-validated JWT; callers never supply validation arguments.
create function public.cm_client_allowed()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select auth.jwt()->>'client_id' is null or exists (
    select 1 from public.cm_mcp_binding b where b.client_id::text = auth.jwt()->>'client_id'
      and auth.jwt()->>'aud' = b.resource
  );
$$;
revoke all on function public.cm_client_allowed() from public, anon;
grant execute on function public.cm_client_allowed() to authenticated;

create policy cm_profile_client on public.profiles as restrictive to authenticated
  using ((select public.cm_client_allowed())) with check ((select public.cm_client_allowed()));
create policy cm_draft_client on public.drafts as restrictive to authenticated
  using ((select public.cm_client_allowed())) with check ((select public.cm_client_allowed()));
