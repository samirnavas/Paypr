begin;

alter table public.expense_transactions
  add column payee_or_payer text,
  add column is_cleared boolean not null default true;

alter table public.expense_budgets
  add column end_on date,
  add column alert_threshold_percent integer not null default 80
    check (alert_threshold_percent between 0 and 100);

alter table public.expense_recurring_rules
  add column next_run_at timestamptz,
  add column reference_number text,
  add column receipt_object_key text;

-- Keep the existing scoped revision checks and SQL identifier allowlist.
-- The feed and snapshots already serialize complete rows.
do $migration$
declare
  definition text := pg_get_functiondef(
    'ledgerpulse_internal.write_entity(uuid,text,uuid,bigint,jsonb)'::regprocedure
  );
  field_list record;
begin
  for field_list in select * from (values
    ($$'occurred_at','note','reference_number','receipt_object_key','deleted_at'$$,
     $$'occurred_at','note','reference_number','receipt_object_key','deleted_at','payee_or_payer','is_cleared'$$),
    ($$'start_on','rollover_enabled','is_active','deleted_at'$$,
     $$'start_on','rollover_enabled','is_active','deleted_at','end_on','alert_threshold_percent'$$),
    ($$'anchor_on','next_occurrence_on','ends_on','is_active','deleted_at'$$,
     $$'anchor_on','next_occurrence_on','ends_on','is_active','deleted_at','next_run_at','reference_number','receipt_object_key'$$)
  ) as fields(original, extended)
  loop
    if strpos(definition, field_list.original) = 0 then
      raise exception 'Expense entity command allowlist has changed';
    end if;
    definition := replace(definition, field_list.original, field_list.extended);
  end loop;
  execute definition;
end;
$migration$;

-- A server calendar advance invalidates a timestamp from the previous run.
create function ledgerpulse_internal.clear_stale_expense_run_time()
returns trigger language plpgsql set search_path = pg_catalog as $$
begin
  if new.next_occurrence_on is distinct from old.next_occurrence_on
      and new.next_run_at is not distinct from old.next_run_at then
    new.next_run_at := null;
  end if;
  return new;
end $$;

create trigger clear_stale_expense_run_time
before update on public.expense_recurring_rules
for each row execute function ledgerpulse_internal.clear_stale_expense_run_time();

commit;
