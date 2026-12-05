begin;

alter table public.expense_profiles
  add column default_wallet_id uuid,
  add constraint expense_profiles_default_wallet_fk
    foreign key (workspace_id, default_wallet_id)
    references public.expense_wallets (workspace_id, id)
    deferrable initially deferred;

-- Use the existing owner check, workspace lock, receipt and change feed.
do $migration$
declare
  definition text := pg_get_functiondef(
    'public.ledgerpulse_command(uuid,uuid,text,jsonb,integer)'::regprocedure
  );
  anchor constant text := '  case p_command';
begin
  if strpos(definition, anchor) = 0 then
    raise exception 'Workspace command dispatch has changed';
  end if;
  execute replace(definition, anchor, anchor || $command$
    when 'set_default_wallet' then
      if scope.workspace_type <> 'expense' or not (p_data ? 'wallet_id') then
        raise exception 'invalid default wallet command' using errcode = '22023';
      end if;
      target_id := (p_data->>'wallet_id')::uuid;
      if target_id is not null then
        select case when archived_at is null and deleted_at is null then id end
          into target_id from public.expense_wallets
          where workspace_id = p_workspace and id = target_id;
        if not found then
          raise exception 'wallet unavailable in workspace' using errcode = '23514';
        end if;
      end if;
      update public.expense_profiles set default_wallet_id = target_id,
        revision = revision + 1, updated_at = clock_timestamp()
        where workspace_id = p_workspace;
$command$);
end;
$migration$;

create function ledgerpulse_internal.clear_inactive_default_wallet()
returns trigger language plpgsql set search_path = pg_catalog as $$
begin
  update public.expense_profiles set default_wallet_id = null,
    revision = revision + 1, updated_at = clock_timestamp()
    where workspace_id = new.workspace_id and default_wallet_id = new.id;
  return null;
end $$;

create trigger clear_inactive_default_wallet
after update of archived_at, deleted_at on public.expense_wallets
for each row when (new.archived_at is not null or new.deleted_at is not null)
execute function ledgerpulse_internal.clear_inactive_default_wallet();

commit;
