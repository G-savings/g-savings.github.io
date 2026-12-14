-- Configurable G-SAVINGS loan pricing.
-- Defaults preserve the prior principal-only policy (0% interest, KSh 0 fee).
create table if not exists public.gs_loan_settings (
  singleton boolean primary key default true check (singleton),
  annual_interest_rate_pct numeric(7,4) not null default 0 check (annual_interest_rate_pct between 0 and 60),
  processing_fee_type text not null default 'fixed' check (processing_fee_type in ('fixed','percent')),
  processing_fee_value numeric(12,2) not null default 0 check (
    processing_fee_value >= 0 and
    ((processing_fee_type='fixed' and processing_fee_value <= 5000) or
     (processing_fee_type='percent' and processing_fee_value <= 10))
  ),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
insert into public.gs_loan_settings(singleton) values(true) on conflict(singleton) do nothing;
alter table public.gs_loan_settings enable row level security;
drop policy if exists "Members read current loan pricing" on public.gs_loan_settings;
create policy "Members read current loan pricing" on public.gs_loan_settings for select to authenticated using (true);
drop policy if exists "Admins manage loan pricing" on public.gs_loan_settings;
create policy "Admins manage loan pricing" on public.gs_loan_settings for update to authenticated using (public.gs_is_admin()) with check (public.gs_is_admin());
revoke all on table public.gs_loan_settings from public, anon;
revoke insert, delete on table public.gs_loan_settings from authenticated;
grant select, update on public.gs_loan_settings to authenticated;

alter table public.loan_applications
  add column if not exists annual_interest_rate_pct numeric(7,4) not null default 0,
  add column if not exists processing_fee_type text not null default 'fixed',
  add column if not exists processing_fee_value numeric(12,2) not null default 0,
  add column if not exists processing_fee_amount numeric(14,2) not null default 0,
  add column if not exists total_interest numeric(14,2) not null default 0,
  add column if not exists total_repayment numeric(14,2) not null default 0,
  add column if not exists monthly_installment numeric(14,2) not null default 0,
  add column if not exists net_disbursement numeric(14,2) not null default 0;
update public.loan_applications
set total_repayment=requested_amount,
    monthly_installment=round(requested_amount/term_months,2),
    net_disbursement=requested_amount
where total_repayment=0 and requested_amount>0;

create or replace function public.gs_calculate_loan_quote(p_amount numeric,p_term_months integer)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare
  v_settings public.gs_loan_settings%rowtype;
  v_rate numeric;
  v_payment numeric;
  v_interest numeric;
  v_fee numeric;
  v_total numeric;
  v_net numeric;
begin
  if auth.uid() is null then raise exception 'Sign in is required.'; end if;
  if p_amount is null or p_amount<100 or p_amount>50000 then raise exception 'Enter a loan amount between KSh 100 and KSh 50,000.'; end if;
  if p_term_months not in (3,6,9) then raise exception 'Choose 3, 6, or 9 months.'; end if;
  select * into v_settings from public.gs_loan_settings where singleton=true;
  if not found then raise exception 'Loan pricing has not been configured.'; end if;
  v_rate:=v_settings.annual_interest_rate_pct/1200;
  if v_rate=0 then v_payment:=round(p_amount/p_term_months,2); v_total:=p_amount;
  else v_payment:=round(p_amount*v_rate/(1-power(1+v_rate,-p_term_months)),2); v_total:=v_payment*p_term_months; end if;
  v_total:=round(v_total,2);
  v_interest:=greatest(v_total-p_amount,0);
  v_fee:=case when v_settings.processing_fee_type='percent'
    then round(p_amount*v_settings.processing_fee_value/100,2)
    else round(v_settings.processing_fee_value,2) end;
  if v_fee>=p_amount then raise exception 'The processing fee must be less than the requested loan amount.'; end if;
  v_net:=round(p_amount-v_fee,2);
  return jsonb_build_object('principal',round(p_amount,2),'annual_interest_rate_pct',v_settings.annual_interest_rate_pct,
    'interest_method','reducing_balance','processing_fee_type',v_settings.processing_fee_type,
    'processing_fee_value',v_settings.processing_fee_value,'processing_fee_amount',v_fee,
    'total_interest',v_interest,'total_repayment',v_total,'monthly_installment',v_payment,
    'net_disbursement',v_net,'term_months',p_term_months);
end; $$;
revoke all on function public.gs_calculate_loan_quote(numeric,integer) from public,anon;
grant execute on function public.gs_calculate_loan_quote(numeric,integer) to authenticated;

create or replace function public.gs_apply_for_loan(p_amount numeric,p_term_months integer,p_purpose text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_uid uuid:=auth.uid(); v_check jsonb; v_quote jsonb; v_id uuid; v_amount numeric(14,2);
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  if p_amount is null or p_amount<100 then raise exception 'The minimum loan request is KSh 100.'; end if;
  if p_term_months not in (3,6,9) then raise exception 'Choose a repayment period of 3, 6, or 9 months.'; end if;
  if p_purpose is null or char_length(trim(p_purpose))<10 or char_length(trim(p_purpose))>500 then
    raise exception 'Explain the loan purpose in 10 to 500 characters.'; end if;
  v_check:=public.gs_loan_eligibility();
  if not coalesce((v_check->>'eligible')::boolean,false) then raise exception 'You do not currently meet the G-SAVINGS loan eligibility criteria.'; end if;
  v_amount:=round(p_amount,2);
  if v_amount>(v_check->>'maximum_loan')::numeric then raise exception 'Requested amount exceeds your current eligible maximum of KSh %.',(v_check->>'maximum_loan'); end if;
  v_quote:=public.gs_calculate_loan_quote(v_amount,p_term_months);
  insert into public.loan_applications(member_id,requested_amount,term_months,purpose,savings_at_application,eligible_max_at_application,
    annual_interest_rate_pct,processing_fee_type,processing_fee_value,processing_fee_amount,total_interest,total_repayment,monthly_installment,net_disbursement)
  values(v_uid,v_amount,p_term_months,trim(p_purpose),(v_check->>'confirmed_savings')::numeric,(v_check->>'maximum_loan')::numeric,
    (v_quote->>'annual_interest_rate_pct')::numeric,v_quote->>'processing_fee_type',(v_quote->>'processing_fee_value')::numeric,
    (v_quote->>'processing_fee_amount')::numeric,(v_quote->>'total_interest')::numeric,(v_quote->>'total_repayment')::numeric,
    (v_quote->>'monthly_installment')::numeric,(v_quote->>'net_disbursement')::numeric) returning id into v_id;
  return v_id;
end; $$;
revoke all on function public.gs_apply_for_loan(numeric,integer,text) from public,anon;
grant execute on function public.gs_apply_for_loan(numeric,integer,text) to authenticated;

drop function if exists public.gs_create_repayment_schedule(uuid,date,date);
create function public.gs_create_repayment_schedule(p_loan_id uuid,p_disbursed_on date,p_first_due_date date,p_actual_disbursed_amount numeric)
returns integer language plpgsql security definer set search_path=''
as $$
declare v_loan public.loan_applications%rowtype; v_inst integer; v_amount numeric(14,2); v_created integer:=0;
begin
  if auth.uid() is null or not public.gs_is_admin() then raise exception 'Administrator access required.'; end if;
  if p_disbursed_on is null or p_first_due_date is null or p_first_due_date<p_disbursed_on then raise exception 'Enter valid disbursement and first due dates.'; end if;
  select * into v_loan from public.loan_applications where id=p_loan_id for update;
  if not found then raise exception 'Loan application not found.'; end if;
  if v_loan.status<>'approved' then raise exception 'Only approved loans can be disbursed.'; end if;
  if exists(select 1 from public.loan_repayments where loan_application_id=p_loan_id) then raise exception 'A repayment schedule already exists for this loan.'; end if;
  if p_actual_disbursed_amount is null or abs(p_actual_disbursed_amount-v_loan.net_disbursement)>0.01 then
    raise exception 'Actual disbursement must match the quoted net payout of KSh %.',v_loan.net_disbursement; end if;
  update public.loan_applications set disbursed_on=p_disbursed_on,disbursed_amount=p_actual_disbursed_amount where id=p_loan_id;
  for v_inst in 1..v_loan.term_months loop
    if v_inst=v_loan.term_months then v_amount:=round(v_loan.total_repayment-(v_loan.monthly_installment*(v_loan.term_months-1)),2);
    else v_amount:=v_loan.monthly_installment; end if;
    insert into public.loan_repayments(loan_application_id,member_id,installment_no,due_date,amount_due)
    values(p_loan_id,v_loan.member_id,v_inst,(p_first_due_date+((v_inst-1)*interval '1 month'))::date,v_amount);
    v_created:=v_created+1;
  end loop;
  return v_created;
end; $$;
revoke all on function public.gs_create_repayment_schedule(uuid,date,date,numeric) from public,anon;
grant execute on function public.gs_create_repayment_schedule(uuid,date,date,numeric) to authenticated;
