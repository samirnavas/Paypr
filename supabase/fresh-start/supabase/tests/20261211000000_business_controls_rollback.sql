-- Rollback plan for 20261211000000_business_controls_brs_rbac_hardening.sql
begin;

drop function if exists public.ledgerpulse_upsert_workspace_member(uuid, uuid, text);
drop function if exists public.ledgerpulse_revoke_workspace_member(uuid, uuid);
drop function if exists ledgerpulse_internal.assert_period_open(uuid, date);
drop function if exists ledgerpulse_internal.has_workspace_role(uuid, text[]);

drop table if exists public.ledger_bank_statement_lines;
drop table if exists public.ledger_bank_statements;
drop table if exists public.ledger_accounting_periods;

alter table public.ledger_profiles
  drop column if exists financial_year_start_month,
  drop column if exists date_format,
  drop column if exists number_format,
  drop column if exists voucher_numbering_json,
  drop column if exists books_locked_before,
  drop column if exists created_by,
  drop column if exists modified_by;

alter table public.ledger_vouchers drop column if exists created_by, drop column if exists modified_by;
alter table public.ledger_journals drop column if exists created_by, drop column if exists modified_by;
alter table public.ledger_parties drop column if exists created_by, drop column if exists modified_by;
alter table public.ledger_accounts drop column if exists created_by, drop column if exists modified_by;
alter table public.ledger_inventory_items drop column if exists created_by, drop column if exists modified_by;
alter table public.expense_transactions drop column if exists created_by, drop column if exists modified_by;

commit;

