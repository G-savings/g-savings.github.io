-- G-SAVINGS loan applications and eligibility rules
-- Run AFTER supabase-admin-schema.sql in Supabase SQL Editor.
-- Initial policy: active member for 3+ months, at least KSh 1,000 in
-- confirmed contribution records across 3 distinct calendar months.
-- Maximum principal: 2x confirmed contributions, capped at KSh 50,000.
-- Available terms: 3, 6, or 9 months. No interest/fees are assumed here;
-- any cost must be separately approved, disclosed and legally reviewed.

create table if not exists public.loan_applications (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references auth.users(id) on delete cascade,
  requested_amount numeric(14,2) not null check (requested_amount >= 100),
  term_months integer not null check (term_months in (3,6,9)),
  purpose text not null check (char_length(trim(purpose)) between 10 and 500),
  savings_at_application numeric(14,2) not null default 0,
  eligible_max_at_application numeric(14,2) not null default 0,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  admin_note text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists loan_applications_member_created_idx
  on public.loan_applications(member_id, created_at desc);
alter table public.loan_applications enable row level security;

drop policy if exists "members read own loan applications" on public.loan_applications;
create policy "members read own loan applications" on public.loan_applications
for select to authenticated using (member_id = (select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "admins manage loan applications" on public.loan_applications;
create policy "admins manage loan applications" on public.loan_applications
for all to authenticated using ((select public.gs_is_admin()))
with check ((select public.gs_is_admin()));
grant select, update on public.loan_applications to authenticated;

create or replace function public.gs_loan_eligibility()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_joined timestamptz;
  v_status text;
  v_savings numeric(14,2);
  v_months integer;
  v_max numeric(14,2);
  v_eligible boolean;
  v_reasons text[] := array[]::text[];
begin
  if v_uid is null then
    raise exception 'Sign in is required.';
  end if;

  select p.created_at, p.status into v_joined, v_status
  from public.profiles p where p.id = v_uid;

  if not found then
    v_reasons := array_append(v_reasons, 'Complete member registration first.');
  else
    if v_status <> 'active' then
      v_reasons := array_append(v_reasons, 'Your membership must be active.');
    end if;
    if v_joined > now() - interval '3 months' then
      v_reasons := array_append(v_reasons, 'Membership must be at least 3 months old.');
    end if;
  end if;

  select coalesce(sum(c.amount),0),
         count(distinct date_trunc('month', c.created_at))::integer
    into v_savings, v_months
  from public.contributions c
  where c.member_id = v_uid and c.status = 'confirmed';

  if v_savings < 1000 then
    v_reasons := array_append(v_reasons, 'At least KSh 1,000 in confirmed savings records is required.');
  end if;
  if v_months < 3 then
    v_reasons := array_append(v_reasons, 'Confirmed contributions must appear in at least 3 different calendar months.');
  end if;

  v_max := least(v_savings * 2, 50000);
  v_eligible := coalesce(v_status = 'active', false)
    and v_joined <= now() - interval '3 months'
    and v_savings >= 1000 and v_months >= 3;

  return jsonb_build_object(
    'eligible', v_eligible,
    'confirmed_savings', v_savings,
    'contribution_months', v_months,
    'maximum_loan', case when v_eligible then v_max else 0 end,
    'membership_months_required', 3,
    'minimum_confirmed_savings', 1000,
    'reasons', to_jsonb(v_reasons),
    'terms_months', jsonb_build_array(3,6,9)
  );
end;
$$;

create or replace function public.gs_apply_for_loan(
  p_amount numeric,
  p_term_months integer,
  p_purpose text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_check jsonb;
  v_id uuid;
  v_amount numeric(14,2);
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  if p_amount is null or p_amount < 100 then
    raise exception 'The minimum loan request is KSh 100.';
  end if;
  if p_term_months not in (3,6,9) then
    raise exception 'Choose a repayment period of 3, 6, or 9 months.';
  end if;
  if p_purpose is null or char_length(trim(p_purpose)) < 10 or char_length(trim(p_purpose)) > 500 then
    raise exception 'Explain the loan purpose in 10 to 500 characters.';
  end if;

  v_check := public.gs_loan_eligibility();
  if not coalesce((v_check->>'eligible')::boolean,false) then
    raise exception 'You do not currently meet the G-SAVINGS loan eligibility criteria.';
  end if;

  v_amount := round(p_amount,2);
  if v_amount > (v_check->>'maximum_loan')::numeric then
    raise exception 'Requested amount exceeds your current eligible maximum of KSh %.',
      (v_check->>'maximum_loan');
  end if;

  insert into public.loan_applications(
    member_id, requested_amount, term_months, purpose,
    savings_at_application, eligible_max_at_application
  ) values (
    v_uid, v_amount, p_term_months, trim(p_purpose),
    (v_check->>'confirmed_savings')::numeric,
    (v_check->>'maximum_loan')::numeric
  ) returning id into v_id;
  return v_id;
end;
$$;

revoke all on function public.gs_loan_eligibility() from public;
revoke all on function public.gs_apply_for_loan(numeric,integer,text) from public;
grant execute on function public.gs_loan_eligibility() to authenticated;
grant execute on function public.gs_apply_for_loan(numeric,integer,text) to authenticated;
