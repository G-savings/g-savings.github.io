-- G-SAVINGS admin and shared savings schema
-- Run in Supabase SQL Editor. Admin privileges are stored in auth.users.raw_app_meta_data,
-- which ordinary users cannot edit through the client SDK.

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  full_name text not null default 'Saver',
  status text not null default 'active' check (status in ('active','suspended')),
  created_at timestamptz not null default now()
);
create table if not exists public.savings_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text,
  target_amount numeric(14,2) not null default 0 check (target_amount >= 0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create table if not exists public.group_members (
  group_id uuid not null references public.savings_groups(id) on delete cascade,
  member_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (group_id, member_id)
);
create table if not exists public.contributions (
  id uuid primary key default gen_random_uuid(),
  group_id uuid references public.savings_groups(id) on delete set null,
  member_id uuid not null references auth.users(id) on delete cascade,
  amount numeric(14,2) not null check (amount > 0),
  status text not null default 'pending' check (status in ('pending','confirmed','rejected')),
  note text,
  created_at timestamptz not null default now()
);

create or replace function public.gs_is_admin()
returns boolean language sql stable security definer
set search_path = '' as $$
  select coalesce((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin', false);
$$;

create or replace function public.gs_handle_new_user()
returns trigger language plpgsql security definer
set search_path = '' as $$
begin
  insert into public.profiles(id,email,full_name)
  values (new.id,new.email,coalesce(new.raw_user_meta_data ->> 'full_name','Saver'))
  on conflict (id) do update set email=excluded.email;
  return new;
end;
$$;

drop trigger if exists gs_on_auth_user_created on auth.users;
create trigger gs_on_auth_user_created after insert on auth.users
for each row execute procedure public.gs_handle_new_user();

-- Backfill accounts that existed before this schema was installed.
insert into public.profiles(id,email,full_name)
select id,email,coalesce(raw_user_meta_data ->> 'full_name','Saver')
from auth.users
on conflict (id) do update set email=excluded.email;

alter table public.profiles enable row level security;
alter table public.savings_groups enable row level security;
alter table public.group_members enable row level security;
alter table public.contributions enable row level security;

drop policy if exists "profile read self or admin" on public.profiles;
create policy "profile read self or admin" on public.profiles for select to authenticated
using (id = (select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "profile update self safe fields" on public.profiles;
create policy "profile update self safe fields" on public.profiles for update to authenticated
using (id = (select auth.uid()) and status = 'active')
with check (id = (select auth.uid()) and status = 'active');
drop policy if exists "admin manage profiles" on public.profiles;
create policy "admin manage profiles" on public.profiles for all to authenticated
using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

drop policy if exists "groups visible to members and admins" on public.savings_groups;
create policy "groups visible to members and admins" on public.savings_groups for select to authenticated
using ((select public.gs_is_admin()) or exists (
  select 1 from public.group_members gm where gm.group_id=id and gm.member_id=(select auth.uid())
));
drop policy if exists "admin manage groups" on public.savings_groups;
create policy "admin manage groups" on public.savings_groups for all to authenticated
using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

drop policy if exists "members see own memberships or admin" on public.group_members;
create policy "members see own memberships or admin" on public.group_members for select to authenticated
using (member_id=(select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "admin manage memberships" on public.group_members;
create policy "admin manage memberships" on public.group_members for all to authenticated
using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

drop policy if exists "members see own contributions or admin" on public.contributions;
create policy "members see own contributions or admin" on public.contributions for select to authenticated
using (member_id=(select auth.uid()) or (select public.gs_is_admin()));
drop policy if exists "admin manage contributions" on public.contributions;
create policy "admin manage contributions" on public.contributions for all to authenticated
using ((select public.gs_is_admin())) with check ((select public.gs_is_admin()));

grant usage on schema public to authenticated;
grant select, update on public.profiles to authenticated;
grant select, insert, update, delete on public.savings_groups to authenticated;
grant select, insert, update, delete on public.group_members to authenticated;
grant select, insert, update, delete on public.contributions to authenticated;
