begin;

create or replace function public.cm_widget_pending()
returns jsonb language sql stable security invoker set search_path = ''
as $$
  with ready as (
    select d.profile_id, d.id, d.title, d.created_at,
           row_number() over (partition by d.profile_id order by d.created_at desc, d.id desc) as position
    from public.drafts d
    where d.owner_id = (select auth.uid())
      and d.status = 'ready'
      and ((select auth.jwt()) ->> 'client_id') is null
  ), pending as (
    select r.profile_id, count(*) as pending_count, max(r.created_at) as newest_ready,
           jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title) order by r.created_at desc, r.id desc)
             filter (where r.position <= 2) as drafts
    from ready r
    group by r.profile_id
  )
  select jsonb_build_object('profiles', coalesce(jsonb_agg(
    jsonb_build_object('id', p.id, 'name', p.name, 'platform', p.platform,
                       'pending_count', s.pending_count, 'drafts', s.drafts)
    order by s.newest_ready desc, p.id
  ), '[]'::jsonb))
  from pending s
  join public.profiles p on p.id = s.profile_id and p.owner_id = (select auth.uid());
$$;

revoke all on function public.cm_widget_pending() from public, anon;
grant execute on function public.cm_widget_pending() to authenticated;

commit;
