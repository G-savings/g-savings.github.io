-- G-SAVINGS repayment tracking
-- Run AFTER loan-system.sql. This tracks principal-only instalments.
-- It does not collect money or verify a payment. Admins must reconcile
-- each payment against the actual M-Pesa/bank statement before recording it.

alter table public.loan_applications
  add column if not exists disbursed_on date,
  add column if not exists disbursed_amount numeric(14,2);

create table if not exists public.loan_repayments (
  id uuid primary key default gen_random_uuid(),
  loan_application_id uuid not null references public.loan_applications(id) on delete cascade,
  member_id uuid not null references auth.users(id) on delete cascade,
  installment_no integer not null check (installment_no > 0),
  due_date date not null,
  amount_due numeric(14,2) not null check (amount_due > 0),
  amount_paid numeric(14,2) not null default 0 check (amount_paid >= 0 and amount_paid <= amount_due),
  paid_at timestamptz,
  payment_reference text,
  admin_note text,
  created_at timestamptz not null default now(),
  unique(loan_application_id, installment_no)
);
create index if not exists loan_repayments_member_due_idx
  on public.loan_repayments(member_id, due_date);
alter table public.loan_repayments enable row level security;

drop policy if exists "members and admins read repayments" on public.loan_repayments;
create policy "members and admins read repayments" on public.loan_repayments
for select to authenticated
using (member_id = (select auth.uid()) or (select public.gs_is_admin()));
grant select on public.loan_repayments to authenticated;

create or replace function public.gs_create_repayment_schedule(
  p_loan_id uuid,
  p_disbursed_on date,
  p_first_due_date date
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_loan public.loan_applications%rowtype;
  v_inst integer;
  v_base numeric(14,2);
  v_amount numeric(14,2);
  v_created integer := 0;
begin
  if auth.uid() is null or not public.gs_is_admin() then
    raise exception 'Administrator access required.';
  end if;
  if p_disbursed_on is null or p_first_due_date is null or p_first_due_date < p_disbursed_on then
    raise exception 'Enter valid disbursement and first due dates.';
  end if;

  select * into v_loan from public.loan_applications
   where id = p_loan_id for update;
  if not found then raise exception 'Loan application not found.'; end if;
  if v_loan.status <> 'approved' then raise exception 'Only approved loans can be disbursed.'; end if;
  if exists(select 1 from public.loan_repayments where loan_application_id = p_loan_id) then
    raise exception 'A repayment schedule already exists for this loan.';
  end if;

  update public.loan_applications
     set disbursed_on = p_disbursed_on,
         disbursed_amount = v_loan.requested_amount
   where id = p_loan_id;

  v_base := floor((v_loan.requested_amount / v_loan.term_months) * 100) / 100;
  for v_inst in 1..v_loan.term_months loop
    if v_inst = v_loan.term_months then
      v_amount := v_loan.requested_amount - (v_base * (v_loan.term_months - 1));
    else
      v_amount := v_base;
    end if;
    insert into public.loan_repayments(
      loan_application_id, member_id, installment_no, due_date, amount_due
    ) values (
      p_loan_id, v_loan.member_id, v_inst,
      (p_first_due_date + ((v_inst - 1) * interval '1 month'))::date,
      v_amount
    );
    v_created := v_created + 1;
  end loop;
  return v_created;
end;
$$;

create or replace function public.gs_record_repayment(
  p_repayment_id uuid,
  p_amount numeric,
  p_payment_reference text default null,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.loan_repayments%rowtype;
begin
  if auth.uid() is null or not public.gs_is_admin() then
    raise exception 'Administrator access required.';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Payment amount must be greater than zero.';
  end if;
  select * into v_row from public.loan_repayments
   where id = p_repayment_id for update;
  if not found then raise exception 'Repayment instalment not found.'; end if;
  if v_row.amount_paid + p_amount > v_row.amount_due then
    raise exception 'Payment exceeds the remaining instalment balance.';
  end if;

  update public.loan_repayments
     set amount_paid = amount_paid + p_amount,
         paid_at = case when amount_paid + p_amount = amount_due then now() else paid_at end,
         payment_reference = coalesce(nullif(trim(p_payment_reference),''),payment_reference),
         admin_note = coalesce(nullif(trim(p_admin_note),''),admin_note)
   where id = p_repayment_id;
end;
$$;

revoke all on function public.gs_create_repayment_schedule(uuid,date,date) from public;
revoke all on function public.gs_record_repayment(uuid,numeric,text,text) from public;
grant execute on function public.gs_create_repayment_schedule(uuid,date,date) to authenticated;
grant execute on function public.gs_record_repayment(uuid,numeric,text,text) to authenticated;
