-- Migration: 20261211000000_business_controls_brs_rbac_hardening.sql
-- Backward-compatible migration for:
--   1. Business settings, financial year, date/number formats, configurable numbering, books lock date
--   2. Financial period management (ledger_accounting_periods) & closed-period enforcement
--   3. Multi-user RBAC helper & member management RPCs (workspace_memberships)
--   4. Bank reconciliation tables (ledger_bank_statements, ledger_bank_statement_lines)
--   5. Created/modified-by tracking columns
--   6. Storage receipt policy regex hardening (preventing w.name shadowing)

begin;

-- 1. Extend ledger_profiles with business & accounting control columns (backward-compatible defaults)
alter table public.ledger_profiles
  add column if not exists financial_year_start_month smallint not null default 4
    check (financial_year_start_month between 1 and 12),
  add column if not exists date_format text not null default 'dd/MM/yyyy',
  add column if not exists number_format text not null default 'auto',
  add column if not exists voucher_numbering_json jsonb,
  add column if not exists books_locked_before date,
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

-- 2. Extend existing domain tables with created_by / modified_by actor tracking
alter table public.ledger_vouchers
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

alter table public.ledger_journals
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

alter table public.ledger_parties
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

alter table public.ledger_accounts
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

alter table public.ledger_inventory_items
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

alter table public.expense_transactions
  add column if not exists created_by uuid references public.users(id),
  add column if not exists modified_by uuid references public.users(id);

-- 3. Extend workspace_memberships role check to support granular staff roles
alter table public.workspace_memberships
  drop constraint if exists workspace_memberships_role_check;

alter table public.workspace_memberships
  add constraint workspace_memberships_role_check
  check (role in ('admin', 'accountant', 'editor', 'sales_staff', 'purchase_staff', 'viewer'));

-- 4. Multi-user RBAC helper (SECURITY DEFINER in ledgerpulse_internal, never public)
create or replace function ledgerpulse_internal.has_workspace_role(
  p_workspace_id uuid,
  p_allowed_roles text[]
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select exists (
    select 1
    from public.workspaces w
    where w.id = p_workspace_id
      and w.lifecycle_state <> 'deleted'
      and w.owner_user_id = (select auth.uid())
  )
  or exists (
    select 1
    from public.workspace_memberships m
    join public.workspaces w on w.id = m.workspace_id
    where m.workspace_id = p_workspace_id
      and w.lifecycle_state <> 'deleted'
      and m.user_id = (select auth.uid())
      and m.state = 'active'
      and m.role = any(p_allowed_roles)
  );
$$;
revoke all on function ledgerpulse_internal.has_workspace_role(uuid, text[]) from public, anon, authenticated;

-- 5. Accounting Periods table
create table if not exists public.ledger_accounting_periods (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null,
  start_date date not null,
  end_date date not null,
  status text not null default 'open' check (status in ('open', 'closed', 'locked')),
  closed_by uuid references public.users(id),
  closed_at timestamptz,
  created_by uuid references public.users(id),
  modified_by uuid references public.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  revision bigint not null default 1,
  check (end_date >= start_date)
);

create index if not exists ledger_accounting_periods_ws_dates_idx
  on public.ledger_accounting_periods (workspace_id, start_date, end_date)
  where deleted_at is null;

alter table public.ledger_accounting_periods enable row level security;

drop policy if exists accounting_periods_read on public.ledger_accounting_periods;
create policy accounting_periods_read on public.ledger_accounting_periods
  for select to authenticated
  using (ledgerpulse_internal.has_workspace_role(
    workspace_id,
    array['admin', 'accountant', 'editor', 'sales_staff', 'purchase_staff', 'viewer']
  ));

-- 6. Bank Reconciliation tables
create table if not exists public.ledger_bank_statements (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  bank_account_id uuid not null references public.ledger_accounts(id),
  statement_name text not null,
  start_date date not null,
  end_date date not null,
  opening_balance_in_cents bigint not null default 0,
  closing_balance_in_cents bigint not null default 0,
  status text not null default 'draft' check (status in ('draft', 'inProgress', 'reconciled')),
  reconciled_by uuid references public.users(id),
  reconciled_at timestamptz,
  created_by uuid references public.users(id),
  modified_by uuid references public.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  revision bigint not null default 1,
  check (end_date >= start_date)
);

create index if not exists ledger_bank_statements_ws_acct_idx
  on public.ledger_bank_statements (workspace_id, bank_account_id)
  where deleted_at is null;

alter table public.ledger_bank_statements enable row level security;

drop policy if exists bank_statements_read on public.ledger_bank_statements;
create policy bank_statements_read on public.ledger_bank_statements
  for select to authenticated
  using (ledgerpulse_internal.has_workspace_role(
    workspace_id,
    array['admin', 'accountant', 'editor', 'viewer']
  ));

create table if not exists public.ledger_bank_statement_lines (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  statement_id uuid not null references public.ledger_bank_statements(id) on delete cascade,
  transaction_date date not null,
  description text not null,
  reference_number text,
  debit_in_cents bigint not null default 0 check (debit_in_cents >= 0),
  credit_in_cents bigint not null default 0 check (credit_in_cents >= 0),
  balance_in_cents bigint,
  match_status text not null default 'unmatched'
    check (match_status in ('unmatched', 'matched', 'adjusted', 'reconciled')),
  matched_journal_id uuid references public.ledger_journals(id),
  matched_journal_line_id uuid,
  matched_voucher_id uuid references public.ledger_vouchers(id),
  adjustment_journal_id uuid references public.ledger_journals(id),
  notes text,
  created_by uuid references public.users(id),
  modified_by uuid references public.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  revision bigint not null default 1
);

create index if not exists ledger_bank_statement_lines_stmt_idx
  on public.ledger_bank_statement_lines (statement_id, transaction_date)
  where deleted_at is null;

alter table public.ledger_bank_statement_lines enable row level security;

drop policy if exists bank_statement_lines_read on public.ledger_bank_statement_lines;
create policy bank_statement_lines_read on public.ledger_bank_statement_lines
  for select to authenticated
  using (ledgerpulse_internal.has_workspace_role(
    workspace_id,
    array['admin', 'accountant', 'editor', 'viewer']
  ));

-- 7. Closed-period enforcement helper
create or replace function ledgerpulse_internal.assert_period_open(
  p_workspace_id uuid,
  p_date date
) returns void
language plpgsql
stable
set search_path = pg_catalog
as $$
declare
  v_lock_date date;
  v_period_name text;
  v_period_status text;
begin
  select books_locked_before into v_lock_date
  from public.ledger_profiles
  where workspace_id = p_workspace_id;

  if v_lock_date is not null and p_date <= v_lock_date then
    raise exception 'books are locked on or before %', v_lock_date
      using errcode = '42501';
  end if;

  select name, status into v_period_name, v_period_status
  from public.ledger_accounting_periods
  where workspace_id = p_workspace_id
    and deleted_at is null
    and p_date between start_date and end_date
    and status in ('closed', 'locked')
  limit 1;

  if found then
    raise exception 'accounting period "%" is %', v_period_name, v_period_status
      using errcode = '42501';
  end if;
end $$;
revoke all on function ledgerpulse_internal.assert_period_open(uuid, date) from public, anon, authenticated;

-- 8. Multi-user member management RPCs (owner/admin only)
create or replace function public.ledgerpulse_upsert_workspace_member(
  p_workspace_id uuid,
  p_target_user_id uuid,
  p_role text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_actor uuid := (select auth.uid());
  v_owner uuid;
  v_member_id uuid;
begin
  if v_actor is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  select owner_user_id into v_owner
  from public.workspaces
  where id = p_workspace_id and lifecycle_state <> 'deleted';

  if not found then
    raise exception 'workspace unavailable' using errcode = '42501';
  end if;

  if not ledgerpulse_internal.has_workspace_role(p_workspace_id, array['admin']) then
    raise exception 'admin permission required' using errcode = '42501';
  end if;

  if p_target_user_id = v_owner then
    raise exception 'cannot modify workspace owner membership' using errcode = '42501';
  end if;

  if p_role not in ('admin', 'accountant', 'editor', 'sales_staff', 'purchase_staff', 'viewer') then
    raise exception 'invalid role' using errcode = '22023';
  end if;

  insert into public.workspace_memberships (
    id, workspace_id, user_id, role, state, invited_by_user_id, created_at, updated_at
  )
  values (
    gen_random_uuid(), p_workspace_id, p_target_user_id, p_role, 'active', v_actor, now(), now()
  )
  on conflict (workspace_id, user_id) do update
    set role = excluded.role,
        state = 'active',
        updated_at = now()
  returning id into v_member_id;

  return jsonb_build_object(
    'id', v_member_id,
    'workspace_id', p_workspace_id,
    'user_id', p_target_user_id,
    'role', p_role,
    'state', 'active'
  );
end $$;
grant execute on function public.ledgerpulse_upsert_workspace_member(uuid, uuid, text) to authenticated;

create or replace function public.ledgerpulse_revoke_workspace_member(
  p_workspace_id uuid,
  p_target_user_id uuid
) returns void
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_actor uuid := (select auth.uid());
  v_owner uuid;
begin
  if v_actor is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  select owner_user_id into v_owner
  from public.workspaces
  where id = p_workspace_id and lifecycle_state <> 'deleted';

  if not found then
    raise exception 'workspace unavailable' using errcode = '42501';
  end if;

  if not ledgerpulse_internal.has_workspace_role(p_workspace_id, array['admin']) then
    raise exception 'admin permission required' using errcode = '42501';
  end if;

  if p_target_user_id = v_owner then
    raise exception 'cannot revoke workspace owner' using errcode = '42501';
  end if;

  update public.workspace_memberships
  set state = 'revoked', updated_at = now()
  where workspace_id = p_workspace_id and user_id = p_target_user_id;
end $$;
grant execute on function public.ledgerpulse_revoke_workspace_member(uuid, uuid) to authenticated;

-- 9. Harden storage.objects policies: restore strict path regex & qualify objects.name
drop policy if exists ledgerpulse_object_read on storage.objects;
create policy ledgerpulse_object_read on storage.objects
  for select to authenticated
  using (
    bucket_id = 'ledgerpulse-private'
    and objects.name ~ '^(users|workspaces)/[0-9a-f-]{36}/[0-9a-f-]{36}$'
    and (
      (split_part(objects.name, '/', 1) = 'users'
        and split_part(objects.name, '/', 2) = (select auth.uid())::text)
      or (split_part(objects.name, '/', 1) = 'workspaces'
        and exists (
          select 1 from public.workspaces w
          where w.id::text = split_part(objects.name, '/', 2)
            and w.owner_user_id = (select auth.uid())
        ))
    )
  );

drop policy if exists ledgerpulse_object_delete on storage.objects;
create policy ledgerpulse_object_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'ledgerpulse-private'
    and objects.name ~ '^workspaces/[0-9a-f-]{36}/[0-9a-f-]{36}$'
    and exists (
      select 1 from public.workspaces w
      where w.id::text = split_part(objects.name, '/', 2)
        and w.owner_user_id = (select auth.uid())
    )
  );

drop policy if exists ledgerpulse_personal_object_delete on storage.objects;
create policy ledgerpulse_personal_object_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'ledgerpulse-private'
    and objects.name ~ '^users/[0-9a-f-]{36}/[0-9a-f-]{36}$'
    and split_part(objects.name, '/', 2) = (select auth.uid())::text
  );

commit;

