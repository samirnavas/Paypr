-- Preserve the party_type wire contract and existing records. Trade account
-- eligibility is a property of the posting, independent of legacy party type.
begin;

do $migration$
declare
  definition text := replace(pg_get_functiondef(
    'ledgerpulse_internal.post_journal(uuid,uuid,jsonb)'::regprocedure
  ), E'\r\n', E'\n');
  legacy_guard constant text := $old$      select party_type into current_party_type from public.ledger_parties
        where workspace_id = p_workspace and id = party;
      if (system_code = 'accounts_receivable' and current_party_type <> 'customer')
        or (system_code = 'accounts_payable' and current_party_type <> 'supplier') then
        raise exception 'party type does not match the control account' using errcode = '23514';
      end if;
$old$;
  voucher_guard constant text := $new$      if kind = 'voucher' and (
        (voucher.document_type in ('sales','receipt') and system_code <> 'accounts_receivable')
        or (voucher.document_type in ('purchase','payment') and system_code <> 'accounts_payable')
      ) then
        raise exception 'trade control account does not match the voucher' using errcode = '23514';
      end if;
$new$;
begin
  if strpos(definition, replace(legacy_guard, E'\r\n', E'\n')) = 0 then
    raise exception 'Unexpected Ledger posting function definition';
  end if;
  definition := replace(definition, replace(legacy_guard, E'\r\n', E'\n'), voucher_guard);
  execute replace(definition, E'  current_party_type text;\n', '');
end;
$migration$;

-- An equal invoice and bill must not let an older client archive an entity
-- with outstanding obligations. Hosted journals retain their reversal lines.
do $migration$
declare
  definition text := pg_get_functiondef(
    'ledgerpulse_internal.write_entity(uuid,text,uuid,bigint,jsonb)'::regprocedure
  );
  next_guard constant text := $guard$  elsif p_table = 'expense_wallets' and p_data ? 'opening_balance_minor'$guard$;
  archive_guard constant text := $guard$  elsif p_table = 'ledger_parties' and previous->>'archived_at' is null
      and merged->>'archived_at' is not null and exists (
        select 1 from public.ledger_journal_lines l
        join public.ledger_accounts a on a.workspace_id = l.workspace_id and a.id = l.account_id
        where l.workspace_id = p_workspace and l.party_id = p_id
          and a.system_key in ('accounts_receivable','accounts_payable')
        group by a.system_key
        having sum(l.debit_minor - l.credit_minor) <> 0
      ) then
    raise exception 'entity has outstanding trade balances' using errcode = '23514';
$guard$;
begin
  if strpos(definition, next_guard) = 0 then
    raise exception 'Unexpected Ledger entity function definition';
  end if;
  execute replace(definition, next_guard, archive_guard || next_guard);
end;
$migration$;

commit;
