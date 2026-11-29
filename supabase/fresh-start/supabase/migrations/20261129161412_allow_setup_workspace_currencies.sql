alter table public.workspaces
  drop constraint workspaces_currency_code_check,
  add constraint workspaces_currency_code_check
    check (currency_code in ('INR', 'USD', 'EUR', 'GBP', 'JPY', 'AED', 'CAD', 'AUD', 'SGD'));
