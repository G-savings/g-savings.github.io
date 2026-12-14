-- G-SAVINGS member savings goals and member-submitted contribution records.
-- Apply after supabase-admin-schema.sql, loan-system.sql and repayment-tracking.sql.
-- All member submissions are pending until an administrator reconciles actual receipt.
-- This schema does not move money or integrate with M-Pesa.

create table if not exists public.personal_savings_goals (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 1 and 50),
  target_amount numeric(14,2) not null check (target_amount > 0),
  created_at timestamptz not null default now()
);
create index if not exists personal_savings_goals_member_created_idx
  on public.personal_savings_goals(member_id,created_at desc);
alter table public.personal_savings_goals enable row level security;
revoke all on public.personal_savings_goals from anon, authenticated;
grant select,insert on public.personal_savings_goals to authenticated;
drop policy if exists "members read own personal goals" on public.personal_savings_goals;
create policy "members read own personal goals" on public.personal_savings_goals
for select to authenticated using (member_id=(select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "members create own personal goals" on public.personal_savings_goals;
create policy "members create own personal goals" on public.personal_savings_goals
for insert to authenticated with check (member_id=(select auth.uid()));
drop policy if exists "admins manage personal goals" on public.personal_savings_goals;
create policy "admins manage personal goals" on public.personal_savings_goals
for all to authenticated using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

alter table public.contributions add column if not exists personal_goal_id uuid
  references public.personal_savings_goals(id) on delete set null;
create index if not exists contributions_personal_goal_id_idx on public.contributions(personal_goal_id);
create index if not exists contributions_status_created_idx on public.contributions(status,created_at desc);
alter table public.contributions drop constraint if exists contributions_amount_check;
alter table public.contributions add constraint contributions_amount_check check (amount >= 10);
revoke all on public.contributions from anon,authenticated;
grant select,insert,update,delete on public.contributions to authenticated;
drop policy if exists "members see own contributions or admin" on public.contributions;
create policy "members see own contributions or admin" on public.contributions for select to authenticated
using (member_id=(select auth.uid()) or (select public.gs_is_admin())
  or (group_id is not null and exists(select 1 from public.group_members gm
      where gm.group_id=contributions.group_id and gm.member_id=(select auth.uid()))));
drop policy if exists "members create own contributions" on public.contributions;
create policy "members create own contributions" on public.contributions for insert to authenticated
with check (
  member_id=(select auth.uid())
  and (personal_goal_id is null or exists(select 1 from public.personal_savings_goals g
      where g.id=personal_goal_id and g.member_id=(select auth.uid())))
  and (group_id is null or exists(select 1 from public.group_members gm
      where gm.group_id=contributions.group_id and gm.member_id=(select auth.uid())))
);
drop policy if exists "admin manage contributions" on public.contributions;
create policy "admin manage contributions" on public.contributions for all to authenticated
using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

drop policy if exists "groups visible to members and admins" on public.savings_groups;
create policy "groups visible to members and admins" on public.savings_groups for select to authenticated
using (created_by=(select auth.uid()) or (select public.gs_is_admin()) or exists (
  select 1 from public.group_members gm where gm.group_id=id and gm.member_id=(select auth.uid())
));
drop policy if exists "members create own groups" on public.savings_groups;
create policy "members create own groups" on public.savings_groups for insert to authenticated
with check (created_by=(select auth.uid()));
drop policy if exists "members update own groups" on public.savings_groups;
create policy "members update own groups" on public.savings_groups for update to authenticated
using (created_by=(select auth.uid())) with check (created_by=(select auth.uid()));
drop policy if exists "members delete own groups" on public.savings_groups;
create policy "members delete own groups" on public.savings_groups for delete to authenticated
using (created_by=(select auth.uid()));

drop policy if exists "members join groups they created" on public.group_members;
create policy "members join groups they created" on public.group_members for insert to authenticated
with check (member_id=(select auth.uid()) and exists(
  select 1 from public.savings_groups sg where sg.id=group_id and sg.created_by=(select auth.uid())
));
