-- Restrict loan pricing changes to administrator updates only.
revoke all on table public.gs_loan_settings from public, anon;
revoke insert, delete on table public.gs_loan_settings from authenticated;
grant select, update on table public.gs_loan_settings to authenticated;
