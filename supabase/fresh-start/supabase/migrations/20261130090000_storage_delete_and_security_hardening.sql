begin;

-- Allow workspace owners to delete their private receipt objects before account erasure.
create policy ledgerpulse_object_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'ledgerpulse-private'
    and split_part(name, '/', 1) = 'workspaces'
    and exists (
      select 1
      from public.workspaces w
      where w.id::text = split_part(name, '/', 2)
        and w.owner_user_id = auth.uid()
    )
  );

-- Restrict platform event-trigger helper from direct PostgREST RPC execution.
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;

commit;
