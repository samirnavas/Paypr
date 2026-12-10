-- Verification queries for 20261211000000_business_controls_brs_rbac_hardening.sql

-- 1. Verify new tables have RLS enabled
select relname, relrowsecurity
from pg_class
where relname in (
  'ledger_accounting_periods',
  'ledger_bank_statements',
  'ledger_bank_statement_lines'
);

-- 2. Verify new columns on ledger_profiles
select column_name, data_type
from information_schema.columns
where table_schema = 'public'
  and table_name = 'ledger_profiles'
  and column_name in (
    'financial_year_start_month',
    'date_format',
    'number_format',
    'voucher_numbering_json',
    'books_locked_before',
    'created_by',
    'modified_by'
  );

-- 3. Verify storage policies qualify objects.name and enforce regex
select policyname, cmd, qual
from pg_policies
where schemaname = 'storage' and tablename = 'objects'
  and policyname like 'ledgerpulse_%';

-- 4. Verify member management RPCs exist and are executable by authenticated
select routine_name, security_type
from information_schema.routines
where routine_schema = 'public'
  and routine_name in (
    'ledgerpulse_upsert_workspace_member',
    'ledgerpulse_revoke_workspace_member'
  );

