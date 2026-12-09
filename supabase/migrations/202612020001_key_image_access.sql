begin;

alter policy cm_import_owner_image on storage.objects
with check (
  bucket_id = 'content-manager-images'
  and (select private.is_content_owner()) and (select public.cm_client_allowed())
  and (
    ((select auth.jwt()) ->> 'client_id') is not null
    or ((select auth.jwt()) -> 'amr') @> '[{"method":"password"}]'::jsonb
  )
  and name ~ ('^' || (select auth.uid())::text || '/[0-9a-f]{64}$')
);

commit;
