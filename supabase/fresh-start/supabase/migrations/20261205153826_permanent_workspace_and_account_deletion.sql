begin;

-- Completed UUID receipts prevent stale workspace creation from replaying.
create table private.workspace_erasures (
  workspace_id uuid primary key,
  owner_id uuid,
  completed boolean not null default false
);
create table private.account_erasures (
  user_id uuid primary key references public.users(id) on delete cascade
);
revoke all on private.workspace_erasures, private.account_erasures from public, anon, authenticated;

-- Workspace commands lock their parent before starting a commit. Uploads
-- participate in the same locking protocol before adding Storage metadata.
create function ledgerpulse_internal.guard_erasure() returns trigger
language plpgsql security definer set search_path = pg_catalog as $$
declare
  scope_id uuid;
  owner_id uuid;
begin
  if tg_table_schema = 'storage' then
    if new.bucket_id <> 'ledgerpulse-private' then return new; end if;
    if split_part(new.name, '/', 1) = 'users' then
      owner_id := split_part(new.name, '/', 2)::uuid;
      perform 1 from public.users where id = owner_id for share;
      if not found then raise exception 'account unavailable' using errcode = '42501'; end if;
    elsif split_part(new.name, '/', 1) = 'workspaces' then
      scope_id := split_part(new.name, '/', 2)::uuid;
      select w.owner_user_id into owner_id from public.workspaces w where w.id = scope_id for share;
      if not found then raise exception 'workspace unavailable' using errcode = '42501'; end if;
    end if;
  elsif tg_table_name = 'workspaces' then
    scope_id := new.id;
    owner_id := new.owner_user_id;
    perform 1 from public.users where id = owner_id for share;
    if not found then raise exception 'account unavailable' using errcode = '42501'; end if;
  else
    scope_id := new.workspace_id;
    owner_id := new.actor_user_id;
  end if;
  if exists (select 1 from private.workspace_erasures e where e.workspace_id = scope_id)
    or exists (select 1 from private.account_erasures e where e.user_id = owner_id) then
    raise exception 'deletion in progress or completed' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger guard_workspace_erasure before insert on public.workspaces
  for each row execute function ledgerpulse_internal.guard_erasure();
create trigger guard_commit_erasure before insert on private.workspace_commits
  for each row execute function ledgerpulse_internal.guard_erasure();
create trigger guard_storage_erasure before insert or update on storage.objects
  for each row execute function ledgerpulse_internal.guard_erasure();
revoke all on function ledgerpulse_internal.guard_erasure() from public, anon, authenticated;

-- Storage DELETE needs SELECT. Owners must be able to erase objects from
-- workspaces that were already soft-deleted under the old flow.
drop policy ledgerpulse_object_read on storage.objects;
create policy ledgerpulse_object_read on storage.objects for select to authenticated using (
  bucket_id = 'ledgerpulse-private'
  and (
    (split_part(name,'/',1) = 'users' and split_part(name,'/',2) = (select auth.uid())::text)
    or (split_part(name,'/',1) = 'workspaces' and exists (
      select 1 from public.workspaces w where w.id::text = split_part(objects.name,'/',2)
        and w.owner_user_id = (select auth.uid())))
  )
);
create policy ledgerpulse_personal_object_delete on storage.objects for delete to authenticated using (
  bucket_id = 'ledgerpulse-private' and split_part(name, '/', 1) = 'users'
  and split_part(name, '/', 2) = (select auth.uid())::text
);
drop policy ledgerpulse_object_delete on storage.objects;
create policy ledgerpulse_object_delete on storage.objects for delete to authenticated using (
  bucket_id = 'ledgerpulse-private' and split_part(name, '/', 1) = 'workspaces'
  and exists (
    select 1 from public.workspaces w
    where w.id::text = split_part(objects.name, '/', 2)
      and w.owner_user_id = (select auth.uid())
  )
);

create function ledgerpulse_internal.erase_workspaces(actor uuid, owned_workspaces uuid[])
returns void language plpgsql set search_path = pg_catalog as $$
begin
  if exists (select 1 from public.workspaces
      where id = any(owned_workspaces) and owner_user_id <> actor) then
    raise exception 'workspace unavailable' using errcode = '42501';
  end if;
  perform set_config('ledgerpulse.deleting_account', actor::text, true);
  set constraints public.expense_subtype, public.ledger_subtype deferred;

  delete from public.expense_transactions where workspace_id = any(owned_workspaces);
  delete from public.expense_recurring_rules where workspace_id = any(owned_workspaces);
  delete from public.expense_budgets where workspace_id = any(owned_workspaces);
  delete from public.expense_wallets where workspace_id = any(owned_workspaces);
  delete from public.expense_categories where workspace_id = any(owned_workspaces);
  delete from public.expense_profiles where workspace_id = any(owned_workspaces);

  delete from public.ledger_audit_events where workspace_id = any(owned_workspaces);
  delete from public.ledger_stock_movements where workspace_id = any(owned_workspaces);
  delete from public.ledger_journal_lines where workspace_id = any(owned_workspaces);
  delete from public.ledger_journals where workspace_id = any(owned_workspaces);
  delete from public.ledger_voucher_lines where workspace_id = any(owned_workspaces);
  delete from public.ledger_vouchers where workspace_id = any(owned_workspaces);
  delete from public.ledger_accounts where workspace_id = any(owned_workspaces);
  delete from public.ledger_inventory_items where workspace_id = any(owned_workspaces);
  delete from public.ledger_parties where workspace_id = any(owned_workspaces);
  delete from public.ledger_profiles where workspace_id = any(owned_workspaces);

  delete from public.workspace_memberships where workspace_id = any(owned_workspaces);
  delete from private.workspace_commits where workspace_id = any(owned_workspaces);
  delete from public.workspaces where id = any(owned_workspaces);

  update private.workspace_erasures set completed = true
    where workspace_id = any(owned_workspaces);
  perform set_config('ledgerpulse.deleting_account', '', true);
end $$;
revoke all on function ledgerpulse_internal.erase_workspaces(uuid, uuid[]) from public, anon, authenticated;

drop function public.ledgerpulse_delete_account(uuid, text);

-- Remove returned paths through Storage, then resume with p_finish.
create function public.ledgerpulse_erase(
  p_account uuid, p_workspace uuid, p_confirmation text,
  p_expected_workspaces uuid[], p_finish boolean
) returns jsonb language plpgsql security definer set search_path = pg_catalog as $$
declare
  actor uuid := auth.uid();
  scope_ids uuid[];
  scope_name text;
  prefixes text[];
  objects text[];
begin
  if actor is null or actor is distinct from p_account or not exists (
    select 1 from auth.sessions s where s.user_id = actor
      and s.id::text = auth.jwt()->>'session_id'
  ) then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  perform 1 from public.users where id = actor for update;
  if not found then raise exception 'authentication required' using errcode = '42501'; end if;

  if p_workspace is null then
    if p_confirmation is distinct from 'DELETE MY ACCOUNT' then
      raise exception 'account confirmation does not match' using errcode = '22023';
    end if;
    select array(select id from public.workspaces where owner_user_id = actor order by id for update)
      into scope_ids;
    if scope_ids is distinct from array(select distinct unnest(p_expected_workspaces) order by 1)
      or p_expected_workspaces is null then
      raise exception 'owned workspaces changed' using errcode = '40001';
    end if;
    insert into private.account_erasures values (actor) on conflict do nothing;
  else
    if exists (select 1 from private.workspace_erasures e
        where e.workspace_id = p_workspace and e.owner_id = actor and e.completed) then
      return jsonb_build_object('completed', true);
    end if;
    if exists (select 1 from private.account_erasures where user_id = actor) then
      raise exception 'finish account deletion first' using errcode = '55000';
    end if;
    select name into scope_name from public.workspaces
      where id = p_workspace and owner_user_id = actor for update;
    if not found then raise exception 'workspace unavailable' using errcode = '42501'; end if;
    if scope_name is distinct from p_confirmation then
      raise exception 'workspace confirmation does not match' using errcode = '22023';
    end if;
    scope_ids := array[p_workspace];
  end if;

  insert into private.workspace_erasures (workspace_id, owner_id)
    select id, actor from unnest(scope_ids) id on conflict do nothing;
  prefixes := array(select 'workspaces/' || id || '/' from unnest(scope_ids) id);
  if p_workspace is null then prefixes := array_append(prefixes, 'users/' || actor || '/'); end if;
  select array(select o.name from storage.objects o
    where o.bucket_id = 'ledgerpulse-private'
      and exists (select 1 from unnest(prefixes) prefix where starts_with(o.name, prefix))
    order by o.name limit 100) into objects;
  if not coalesce(p_finish, false) or cardinality(objects) <> 0 then
    return jsonb_build_object('completed', false, 'objects', objects);
  end if;

  perform ledgerpulse_internal.erase_workspaces(actor, scope_ids);
  if p_workspace is null then
    perform set_config('ledgerpulse.deleting_account', actor::text, true);
    update public.ledger_journals set posted_by_user_id = null where posted_by_user_id = actor;
    update public.ledger_audit_events set actor_user_id = null, actor_kind = 'system'
      where actor_user_id = actor;
    update private.workspace_commits set actor_user_id = null where actor_user_id = actor;
    delete from public.workspace_memberships where user_id = actor;
    update private.workspace_erasures set owner_id = null where owner_id = actor;
    delete from public.users where id = actor;
    delete from auth.users where id = actor;
    perform set_config('ledgerpulse.deleting_account', '', true);
  end if;
  return jsonb_build_object('completed', true);
end $$;
revoke all on function public.ledgerpulse_erase(uuid,uuid,text,uuid[],boolean)
  from public, anon, authenticated;
grant execute on function public.ledgerpulse_erase(uuid,uuid,text,uuid[],boolean)
  to authenticated;

create function public.ledgerpulse_erased_workspaces() returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
  select coalesce(jsonb_agg(workspace_id order by workspace_id), '[]'::jsonb)
  from private.workspace_erasures
  where owner_id = auth.uid() and completed
$$;
revoke all on function public.ledgerpulse_erased_workspaces() from public, anon, authenticated;
grant execute on function public.ledgerpulse_erased_workspaces() to authenticated;

create function public.ledgerpulse_deletion_workspaces() returns jsonb
language sql stable security invoker set search_path = pg_catalog as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'name', name, 'workspace_type', workspace_type,
    'lifecycle_state', lifecycle_state
  ) order by name, id), '[]'::jsonb)
  from public.workspaces where owner_user_id = auth.uid()
$$;
revoke all on function public.ledgerpulse_deletion_workspaces() from public, anon, authenticated;
grant execute on function public.ledgerpulse_deletion_workspaces() to authenticated;

create function ledgerpulse_internal.workspace_snapshot(p_workspace uuid, p_include_removed boolean) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog as $$
declare
  scope public.workspaces%rowtype;
  relation text;
  entity_rows jsonb;
  result jsonb := '{}'::jsonb;
begin
  select * into scope from public.workspaces where id = p_workspace and owner_user_id = auth.uid();
  if not found then raise exception 'workspace unavailable' using errcode = '42501'; end if;
  if p_include_removed or scope.lifecycle_state <> 'deleted' then
    foreach relation in array ledgerpulse_internal.workspace_tables() loop
      execute format('select coalesce(jsonb_agg(ledgerpulse_internal.wire_row(to_jsonb(t))),''[]'')
        from public.%I t where workspace_id = $1',relation) into entity_rows using p_workspace;
      result := result || jsonb_build_object(relation,entity_rows);
    end loop;
  end if;
  return jsonb_build_object('protocol',1,'head',scope.sync_head::text,
    'workspace',ledgerpulse_internal.wire_row(to_jsonb(scope)),'tables',result);
end $$;

revoke all on function ledgerpulse_internal.workspace_snapshot(uuid,boolean)
  from public, anon, authenticated;

create or replace function public.ledgerpulse_snapshot(p_workspace uuid) returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
  select ledgerpulse_internal.workspace_snapshot(p_workspace, false)
$$;

-- The export is owner-only and can include rows concealed from sync by the
-- old reversible lifecycle state.
create function public.ledgerpulse_export_workspace(p_workspace uuid) returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
  select ledgerpulse_internal.workspace_snapshot(p_workspace, true)
$$;
revoke all on function public.ledgerpulse_export_workspace(uuid) from public, anon, authenticated;
grant execute on function public.ledgerpulse_export_workspace(uuid) to authenticated;

commit;
