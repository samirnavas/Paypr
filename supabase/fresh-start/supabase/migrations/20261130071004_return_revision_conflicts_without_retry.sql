-- PostgREST 14 retries SQLSTATE 40001 inside the same HTTP request. A stale
-- revision cannot succeed on retry. Keep the published error body for installed
-- clients, but return HTTP 409 using a SQLSTATE that PostgREST does not retry.
do $migration$
declare
  target record;
  definition text;
  updated_definition text;
begin
  for target in
    select * from (values
      ('ledgerpulse_internal.write_entity(uuid,text,uuid,bigint,jsonb)'::regprocedure,
        'entity revision conflict', 1),
      ('ledgerpulse_internal.post_journal(uuid,uuid,jsonb)'::regprocedure,
        'voucher revision conflict', 1),
      ('ledgerpulse_internal.wallet_occurrence(uuid,jsonb)'::regprocedure,
        'occurrence revision conflict', 1),
      ('public.ledgerpulse_command(uuid,uuid,text,jsonb,integer)'::regprocedure,
        'workspace revision conflict', 3),
      ('public.ledgerpulse_command(uuid,uuid,text,jsonb,integer)'::regprocedure,
        'voucher revision conflict', 2),
      ('public.ledgerpulse_update_user(bigint,text,text,text,text)'::regprocedure,
        'profile revision conflict', 1)
    ) as conflicts(signature, conflict_message, expected_count)
  loop
    definition := pg_get_functiondef(target.signature);
    if regexp_count(definition, format('raise exception %L using errcode = ''40001''',
        target.conflict_message)) <> target.expected_count then
      raise exception 'Unexpected revision conflict clauses in %', target.signature;
    end if;

    if target.conflict_message = 'entity revision conflict' then
      updated_definition := replace(definition,
        $old$raise exception 'entity revision conflict' using errcode = '40001',
      detail = jsonb_build_object('current_revision', previous->>'revision')::text;$old$,
        $new$raise sqlstate 'PGRST' using
      message = jsonb_build_object(
        'code', '40001', 'message', 'entity revision conflict',
        'details', jsonb_build_object('current_revision', previous->>'revision')::text
      )::text,
      detail = '{"status":409,"headers":{}}';$new$);
    else
      updated_definition := replace(definition,
        format('raise exception %L using errcode = ''40001'';', target.conflict_message),
        format($new$raise sqlstate 'PGRST' using message = %L, detail = '{"status":409,"headers":{}}';$new$,
          jsonb_build_object('code', '40001', 'message', target.conflict_message)::text));
    end if;

    if updated_definition = definition then
      raise exception 'Could not replace revision conflict in %', target.signature;
    end if;
    execute updated_definition;
  end loop;
end;
$migration$;
