begin;

-- Permit only the account erasure path to remove owned facts or anonymize
-- the departing account's attribution on another workspace's facts.
create or replace function ledgerpulse_internal.immutable_fact() returns trigger
language plpgsql set search_path = pg_catalog as $$
declare
  actor uuid := auth.uid();
begin
  if actor is not null and current_setting('ledgerpulse.deleting_account', true) = actor::text then
    if tg_op = 'DELETE' and exists (
      select 1 from public.workspaces where id = old.workspace_id and owner_user_id = actor
    ) then
      return old;
    end if;
    if tg_op = 'UPDATE' then
      if tg_table_name = 'ledger_journals'
        and to_jsonb(old)->>'posted_by_user_id' = actor::text
        and to_jsonb(new) = to_jsonb(old) || '{"posted_by_user_id":null}'::jsonb then
        return new;
      end if;
      if tg_table_name = 'ledger_audit_events'
        and to_jsonb(old)->>'actor_user_id' = actor::text
        and to_jsonb(new) = to_jsonb(old) || '{"actor_user_id":null,"actor_kind":"system"}'::jsonb then
        return new;
      end if;
    end if;
  end if;
  raise exception 'posted accounting facts are immutable' using errcode = '23514';
end $$;

create function public.ledgerpulse_delete_account(p_workspace uuid, p_confirmation text)
returns void language plpgsql security definer set search_path = pg_catalog as $$
declare
  actor uuid := auth.uid();
  owned_workspaces uuid[];
begin
  if actor is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  -- Serialize deletion with workspace creation and lock owned workspaces
  -- before removing their dependents so in-flight commands finish first.
  perform 1 from public.users where id = actor for update;
  if not found then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  select array(select id from public.workspaces where owner_user_id = actor order by id for update)
    into owned_workspaces;

  if not exists (
    select 1 from public.workspaces where id = p_workspace and owner_user_id = actor
      and lifecycle_state = 'active' and name = p_confirmation
  ) then
    raise exception 'workspace confirmation does not match' using errcode = '22023';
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

  delete from public.workspace_memberships where workspace_id = any(owned_workspaces) or user_id = actor;
  delete from private.workspace_commits where workspace_id = any(owned_workspaces);
  delete from public.workspaces where id = any(owned_workspaces);

  update public.ledger_journals set posted_by_user_id = null where posted_by_user_id = actor;
  update public.ledger_audit_events set actor_user_id = null, actor_kind = 'system' where actor_user_id = actor;
  update private.workspace_commits set actor_user_id = null where actor_user_id = actor;

  delete from public.users where id = actor;
  delete from auth.users where id = actor;
  perform set_config('ledgerpulse.deleting_account', '', true);
end $$;

revoke all on function public.ledgerpulse_delete_account(uuid, text) from public, anon, authenticated;
grant execute on function public.ledgerpulse_delete_account(uuid, text) to authenticated;

commit;
