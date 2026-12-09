begin;

create function public.cm_manage_profile_drafts(target_profile_id uuid, operation text)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := auth.uid();
  affected bigint;
begin
  if owner is null or not private.is_content_owner() or (auth.jwt() ->> 'client_id') is not null then
    raise insufficient_privilege using message = 'Only the Content Manager owner can manage all drafts.';
  end if;
  if target_profile_id is null or operation is null or operation not in ('archive', 'delete') then
    raise invalid_parameter_value using message = 'A profile and a valid draft operation are required.';
  end if;
  if not exists (select from public.profiles as profile where profile.owner_id = owner and profile.id = target_profile_id) then
    return null;
  end if;

  if operation = 'archive' then
    update public.drafts as draft
      set status = 'archived'
      where draft.owner_id = owner and draft.profile_id = target_profile_id and draft.status in ('ready', 'shared');
  else
    delete from public.drafts as draft
      where draft.owner_id = owner and draft.profile_id = target_profile_id;
  end if;
  get diagnostics affected = row_count;
  return affected;
end;
$$;

revoke all on function public.cm_manage_profile_drafts(uuid, text) from public, anon, authenticated;
grant execute on function public.cm_manage_profile_drafts(uuid, text) to authenticated;

commit;
