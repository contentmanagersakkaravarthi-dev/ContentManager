begin;

create table private.push_devices (
  owner_id uuid not null references auth.users(id) on delete cascade,
  device_id uuid not null,
  token text not null unique check (length(token) between 2 and 512 and length(token) % 2 = 0 and token !~ '[^a-f0-9]'),
  revision uuid not null default gen_random_uuid(),
  registered_at timestamptz not null default clock_timestamp(),
  primary key (owner_id, device_id)
);
revoke all on private.push_devices from public, anon, authenticated;

create function private.cm_push_owner()
returns uuid language plpgsql stable set search_path = ''
as $$
declare
  owner uuid := auth.uid();
  claims jsonb := auth.jwt();
begin
  if owner is null or not private.is_content_owner() or (claims ->> 'client_id') is not null
    or not coalesce((claims -> 'amr') @> '[{"method":"password"}]'::jsonb, false) then
    raise insufficient_privilege using message = 'Push devices are reserved for the server owner session.';
  end if;
  return owner;
end;
$$;
revoke all on function private.cm_push_owner() from public, anon, authenticated;

create function public.cm_register_push_device(target_device_id uuid, device_token text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  owner uuid := private.cm_push_owner();
  clean_token text := lower(device_token);
begin
  if target_device_id is null or clean_token is null or length(clean_token) not between 2 and 512
    or length(clean_token) % 2 <> 0 or clean_token ~ '[^a-f0-9]' then
    raise invalid_parameter_value using message = 'A device identifier and valid push token are required.';
  end if;

  -- Serialize token assignment so reinstalling can move a token to the new device ID.
  perform pg_advisory_xact_lock(hashtextextended('content-manager-push-devices', 0));
  delete from private.push_devices as device
    where device.token = clean_token and (device.owner_id, device.device_id) <> (owner, target_device_id);
  insert into private.push_devices (owner_id, device_id, token)
    values (owner, target_device_id, clean_token)
    on conflict (owner_id, device_id) do update
      set token = excluded.token, revision = excluded.revision, registered_at = excluded.registered_at;
end;
$$;

create function public.cm_remove_push_device(target_device_id uuid, expected_revision uuid default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  owner uuid := private.cm_push_owner();
begin
  if target_device_id is null then
    raise invalid_parameter_value using message = 'A device identifier is required.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('content-manager-push-devices', 0));
  delete from private.push_devices as device
    where device.owner_id = owner and device.device_id = target_device_id
      and (expected_revision is null or device.revision = expected_revision);
end;
$$;

create function public.cm_push_targets()
returns table(device_id uuid, token text, revision uuid)
language plpgsql stable security definer set search_path = ''
as $$
declare
  owner uuid := private.cm_push_owner();
begin
  return query select device.device_id, device.token, device.revision
    from private.push_devices as device
    where device.owner_id = owner
    order by device.registered_at desc, device.device_id
    limit 12;
end;
$$;

revoke all on function public.cm_register_push_device(uuid, text), public.cm_remove_push_device(uuid, uuid),
  public.cm_push_targets() from public, anon, authenticated;
grant execute on function public.cm_register_push_device(uuid, text), public.cm_remove_push_device(uuid, uuid),
  public.cm_push_targets() to authenticated;

commit;
