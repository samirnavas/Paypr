alter table public.expense_wallets
  drop constraint expense_wallets_wallet_type_check,
  add constraint expense_wallets_wallet_type_check
    check (wallet_type in (
      'cash', 'debit_card', 'credit_card', 'bank', 'liability_card',
      'digital_wallet', 'savings'
    ));
