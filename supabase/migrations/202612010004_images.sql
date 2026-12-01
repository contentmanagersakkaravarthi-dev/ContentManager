begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('content-manager-images', 'content-manager-images', false, 4194304,
        array['image/png', 'image/jpeg', 'image/webp']);

create policy cm_import_owner_image on storage.objects for insert to authenticated
with check (
  bucket_id = 'content-manager-images'
  and (select private.is_content_owner()) and (select public.cm_client_allowed())
  and ((select auth.jwt()) ->> 'client_id') is not null
  and name ~ ('^' || (select auth.uid())::text || '/[0-9a-f]{64}$')
);

create policy cm_read_owner_image on storage.objects for select to authenticated
using (
  bucket_id = 'content-manager-images'
  and (select private.is_content_owner()) and (select public.cm_client_allowed())
  and name ~ ('^' || (select auth.uid())::text || '/[0-9a-f]{64}$')
);

commit;
