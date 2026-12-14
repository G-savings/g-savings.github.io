-- G-SAVINGS member services migration
create table if not exists public.withdrawal_requests (
 id uuid primary key default gen_random_uuid(),
 member_id uuid not null references auth.users(id) on delete restrict,
 personal_goal_id uuid references public.personal_savings_goals(id) on delete set null,
 amount numeric(14,2) not null check (amount >= 10),
 reason text not null check (char_length(trim(reason)) between 5 and 300),
 status text not null default 'pending' check (status in ('pending','approved','rejected','paid')),
 admin_note text, reviewed_by uuid references auth.users(id), reviewed_at timestamptz,
 paid_at timestamptz, payment_reference text, created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 constraint withdrawal_payment_state check (status <> 'paid' or (paid_at is not null and payment_reference is not null))
);
create index if not exists withdrawal_requests_member_created_idx on public.withdrawal_requests(member_id,created_at desc);
alter table public.withdrawal_requests enable row level security;
drop policy if exists "members read own withdrawals" on public.withdrawal_requests;
create policy "members read own withdrawals" on public.withdrawal_requests for select to authenticated using (member_id=(select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "members request own withdrawals" on public.withdrawal_requests;
create policy "members request own withdrawals" on public.withdrawal_requests for insert to authenticated with check (member_id=(select auth.uid()) and status='pending' and reviewed_by is null and reviewed_at is null and paid_at is null and payment_reference is null);
drop policy if exists "admins manage withdrawals" on public.withdrawal_requests;
create policy "admins manage withdrawals" on public.withdrawal_requests for all to authenticated using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));
grant select,insert,update,delete on public.withdrawal_requests to authenticated;

create table if not exists public.member_notifications (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade,
 category text not null default 'account', title text not null, body text not null,
 read_at timestamptz, created_at timestamptz not null default now()
);
create index if not exists member_notifications_user_created_idx on public.member_notifications(user_id,created_at desc);
alter table public.member_notifications enable row level security;
drop policy if exists "members read own notifications" on public.member_notifications;
create policy "members read own notifications" on public.member_notifications for select to authenticated using (user_id=(select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "members mark own notifications read" on public.member_notifications;
create policy "members mark own notifications read" on public.member_notifications for update to authenticated using (user_id=(select auth.uid())) with check (user_id=(select auth.uid()));
grant select on public.member_notifications to authenticated;
grant update(read_at) on public.member_notifications to authenticated;

create table if not exists public.admin_audit_logs (
 id bigint generated always as identity primary key, actor_id uuid references auth.users(id) on delete set null,
 action text not null, table_name text not null, record_id text, old_data jsonb, new_data jsonb, created_at timestamptz not null default now()
);
create index if not exists admin_audit_logs_created_idx on public.admin_audit_logs(created_at desc);
alter table public.admin_audit_logs enable row level security;
drop policy if exists "admins read audit logs" on public.admin_audit_logs;
create policy "admins read audit logs" on public.admin_audit_logs for select to authenticated using ((select public.gs_is_admin()));
grant select on public.admin_audit_logs to authenticated;
revoke insert,update,delete on public.admin_audit_logs from anon,authenticated;

create or replace function public.gs_notify_member()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare v_user uuid; v_category text; v_title text; v_body text; v_changed boolean:=false;
begin
 if tg_table_name='contributions' then
  v_user:=new.member_id; v_category:='savings';
  if tg_op='INSERT' then v_title:='Contribution submitted'; v_body:='Your contribution record is pending administrator verification.';
  elsif old.status is distinct from new.status then v_changed:=true; v_title:='Contribution status updated'; v_body:='Your contribution record is now '||new.status||'.'; end if;
 elsif tg_table_name='loan_applications' then
  v_user:=new.member_id; v_category:='loan';
  if tg_op='INSERT' then v_title:='Loan application received'; v_body:='Your loan application has been submitted for review.';
  elsif old.status is distinct from new.status then v_changed:=true; v_title:='Loan application update'; v_body:='Your loan application status is now '||new.status||'.'; end if;
 elsif tg_table_name='loan_repayments' then
  v_user:=new.member_id; v_category:='loan'; v_title:='Repayment record updated'; v_body:='Your repayment schedule has been updated.';
 elsif tg_table_name='withdrawal_requests' then
  v_user:=new.member_id; v_category:='withdrawal';
  if tg_op='INSERT' then v_title:='Withdrawal request received'; v_body:='Your withdrawal request is pending administrator review.';
  elsif old.status is distinct from new.status then v_changed:=true; v_title:='Withdrawal request update'; v_body:='Your withdrawal request status is now '||new.status||'.'; end if;
 end if;
 if v_user is not null and (tg_op='INSERT' or v_changed) then insert into public.member_notifications(user_id,category,title,body) values(v_user,v_category,v_title,v_body); end if;
 return new;
end $$;
revoke all on function public.gs_notify_member() from public,anon,authenticated;
drop trigger if exists gs_notify_contributions on public.contributions;
create trigger gs_notify_contributions after insert or update of status on public.contributions for each row execute function public.gs_notify_member();
drop trigger if exists gs_notify_loans on public.loan_applications;
create trigger gs_notify_loans after insert or update of status on public.loan_applications for each row execute function public.gs_notify_member();
drop trigger if exists gs_notify_repayments on public.loan_repayments;
create trigger gs_notify_repayments after insert or update of amount_paid on public.loan_repayments for each row execute function public.gs_notify_member();
drop trigger if exists gs_notify_withdrawals on public.withdrawal_requests;
create trigger gs_notify_withdrawals after insert or update of status on public.withdrawal_requests for each row execute function public.gs_notify_member();

create or replace function public.gs_write_admin_audit()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare v_old jsonb; v_new jsonb; v_id text;
begin
 if tg_op in ('UPDATE','DELETE') then v_old:=to_jsonb(old); end if;
 if tg_op in ('INSERT','UPDATE') then v_new:=to_jsonb(new); end if;
 v_id:=coalesce(v_new->>'id',v_old->>'id',v_new->>'member_id',v_old->>'member_id');
 if (select public.gs_is_admin()) then
  insert into public.admin_audit_logs(actor_id,action,table_name,record_id,old_data,new_data) values(auth.uid(),tg_op,tg_table_name,v_id,v_old,v_new);
 end if;
 if tg_op='DELETE' then return old; else return new; end if;
end $$;
revoke all on function public.gs_write_admin_audit() from public,anon,authenticated;
drop trigger if exists gs_audit_withdrawals on public.withdrawal_requests;
create trigger gs_audit_withdrawals after insert or update or delete on public.withdrawal_requests for each row execute function public.gs_write_admin_audit();
drop trigger if exists gs_audit_contributions on public.contributions;
create trigger gs_audit_contributions after update or delete on public.contributions for each row execute function public.gs_write_admin_audit();
drop trigger if exists gs_audit_loans on public.loan_applications;
create trigger gs_audit_loans after update or delete on public.loan_applications for each row execute function public.gs_write_admin_audit();
drop trigger if exists gs_audit_repayments on public.loan_repayments;
create trigger gs_audit_repayments after insert or update or delete on public.loan_repayments for each row execute function public.gs_write_admin_audit();
drop trigger if exists gs_audit_groups on public.savings_groups;
create trigger gs_audit_groups after update or delete on public.savings_groups for each row execute function public.gs_write_admin_audit();
drop trigger if exists gs_audit_members on public.profiles;
create trigger gs_audit_members after update on public.profiles for each row execute function public.gs_write_admin_audit();

create or replace view public.member_transactions with (security_invoker=true) as
 select c.id,c.member_id,'contribution'::text transaction_type,c.amount,c.status,c.note description,c.created_at occurred_at,null::text reference from public.contributions c
 union all
 select w.id,w.member_id,'withdrawal'::text,-w.amount,w.status,w.reason,coalesce(w.paid_at,w.created_at),w.payment_reference from public.withdrawal_requests w where w.status='paid'
 union all
 select r.id,r.member_id,'loan_repayment'::text,-r.amount_paid,case when r.amount_paid>=r.amount_due then 'paid' else 'partial' end,'Loan repayment instalment #'||r.installment_no,coalesce(r.paid_at,r.created_at),r.payment_reference from public.loan_repayments r where r.amount_paid>0;
grant select on public.member_transactions to authenticated;

create or replace view public.admin_financial_summary with (security_invoker=true) as
 select (select count(*) from public.profiles where status='active') active_members,
 (select count(*) from public.savings_groups) savings_groups,
 (select coalesce(sum(amount),0) from public.contributions where status='confirmed') confirmed_contributions,
 (select coalesce(sum(amount),0) from public.withdrawal_requests where status='paid') paid_withdrawals,
 (select coalesce(sum(disbursed_amount),0) from public.loan_applications where disbursed_on is not null) loans_disbursed,
 (select coalesce(sum(amount_due-amount_paid),0) from public.loan_repayments) loan_outstanding,
 (select count(*) from public.withdrawal_requests where status='pending') pending_withdrawals;
grant select on public.admin_financial_summary to authenticated;

-- Daily in-app repayment reminders (04:00 UTC / 07:00 East Africa Time).
create extension if not exists pg_cron with schema pg_catalog;
create schema if not exists private;
revoke all on schema private from public,anon,authenticated;
create table if not exists private.gs_repayment_reminder_log (
 repayment_id uuid not null references public.loan_repayments(id) on delete cascade,
 reminder_type text not null check (reminder_type in ('due_soon','overdue')),
 created_at timestamptz not null default now(),
 primary key(repayment_id,reminder_type)
);
alter table private.gs_repayment_reminder_log enable row level security;
create or replace function public.gs_enqueue_repayment_reminders()
returns integer language plpgsql security definer set search_path=public,private,pg_temp as $$
declare v_count integer:=0;
begin
 with due as (
  select r.id,r.member_id,r.installment_no,r.due_date,
   case when r.due_date<current_date then 'overdue' else 'due_soon' end reminder_type,
   greatest(r.amount_due-r.amount_paid,0) balance
  from public.loan_repayments r
  where r.amount_due>r.amount_paid and (r.due_date<current_date or r.due_date between current_date and current_date+3)
 ), fresh as (
  insert into private.gs_repayment_reminder_log(repayment_id,reminder_type)
  select id,reminder_type from due on conflict do nothing returning repayment_id,reminder_type
 ), notices as (
  insert into public.member_notifications(user_id,category,title,body)
  select d.member_id,'repayment_reminder',
   case when d.reminder_type='overdue' then 'Loan repayment overdue' else 'Loan repayment due soon' end,
   'Instalment #'||d.installment_no||' is '||case when d.reminder_type='overdue' then 'overdue' else 'due on '||d.due_date::text end||
   '. Outstanding amount: KSh '||to_char(d.balance,'FM999,999,990.00')||'.'
  from due d join fresh f on f.repayment_id=d.id and f.reminder_type=d.reminder_type returning id
 ) select count(*) into v_count from notices;
 return v_count;
end $$;
revoke all on function public.gs_enqueue_repayment_reminders() from public,anon,authenticated;
do $$ begin
 if not exists(select 1 from cron.job where jobname='gsavings-daily-repayment-reminders') then
  perform cron.schedule('gsavings-daily-repayment-reminders','0 4 * * *','select public.gs_enqueue_repayment_reminders();');
 end if;
end $$;
