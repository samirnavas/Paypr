-- Payment and receipt vouchers use source_voucher_id to link the invoice or bill
-- they settle. Only order/estimate conversions consume their source document.
do $migration$
declare
  definition text := pg_get_functiondef(
    'ledgerpulse_internal.post_journal(uuid,uuid,jsonb)'::regprocedure
  );
  old_source_check text := $old$
    if voucher.source_voucher_id is not null then
      select * into strict source_document from public.ledger_vouchers
        where workspace_id = p_workspace and id = voucher.source_voucher_id;
      if source_document.status <> 'issued' or source_document.deleted_at is not null
        or not ((voucher.document_type = 'sales' and source_document.document_type in ('sales_order','estimate'))
          or (voucher.document_type = 'purchase' and source_document.document_type = 'purchase_order')) then
        raise exception 'ineligible conversion source' using errcode = '23514';
      end if;
    end if;
$old$;
  new_source_check text := $new$
    if voucher.source_voucher_id is not null then
      select * into strict source_document from public.ledger_vouchers
        where workspace_id = p_workspace and id = voucher.source_voucher_id;
      if voucher.document_type in ('receipt','payment') then
        if source_document.status <> 'posted' or source_document.deleted_at is not null
          or source_document.document_type <> (case voucher.document_type
            when 'receipt' then 'sales' else 'purchase' end)
          or source_document.party_id is distinct from voucher.party_id then
          raise exception 'ineligible settlement source' using errcode = '23514';
        end if;
      elsif source_document.status <> 'issued' or source_document.deleted_at is not null
        or not ((voucher.document_type = 'sales' and source_document.document_type in ('sales_order','estimate'))
          or (voucher.document_type = 'purchase' and source_document.document_type = 'purchase_order')) then
        raise exception 'ineligible conversion source' using errcode = '23514';
      end if;
    end if;
$new$;
  old_source_update text := $old$
    if voucher.source_voucher_id is not null then
      update public.ledger_vouchers set status = 'converted', revision = revision + 1, updated_at = clock_timestamp()
        where workspace_id = p_workspace and id = voucher.source_voucher_id;
    end if;
$old$;
  new_source_update text := $new$
    if voucher.document_type in ('sales','purchase') and voucher.source_voucher_id is not null then
      update public.ledger_vouchers set status = 'converted', revision = revision + 1, updated_at = clock_timestamp()
        where workspace_id = p_workspace and id = voucher.source_voucher_id;
    end if;
$new$;
begin
  if position(new_source_check in definition) > 0
    and position(new_source_update in definition) > 0 then
    return;
  end if;
  if position(old_source_check in definition) = 0
    or position(old_source_update in definition) = 0 then
    raise exception 'Unexpected post_journal definition; sync fix was not applied';
  end if;
  definition := replace(definition, old_source_check, new_source_check);
  definition := replace(definition, old_source_update, new_source_update);
  execute definition;
end
$migration$;
