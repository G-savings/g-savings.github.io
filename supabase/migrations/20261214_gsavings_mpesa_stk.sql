-- G-SAVINGS M-Pesa STK Push payment records
create table if not exists public.mpesa_payments (
 id uuid primary key default gen_random_uuid(),
 contribution_id uuid not null references public.contributions(id) on delete restrict,
 member_id uuid not null references auth.users(id) on delete restrict,
 amount numeric(14,2) not null check (amount>=10 and amount=trunc(amount)),
 phone_number text not null check (phone_number ~ '^254[17][0-9]{8}$'),
 account_reference text not null,
 merchant_request_id text,
 checkout_request_id text unique,
 mpesa_receipt_number text unique,
 transaction_date timestamptz,
 status text not null default 'initiated' check (status in ('initiated','pending','paid','failed','verification_required')),
 result_code text,
 result_description text,
 callback_payload jsonb,
 verification_payload jsonb,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 verified_at timestamptz
);
create index if not exists mpesa_payments_member_created_idx on public.mpesa_payments(member_id,created_at desc);
create index if not exists mpesa_payments_contribution_idx on public.mpesa_payments(contribution_id);
create unique index if not exists mpesa_one_paid_payment_per_contribution on public.mpesa_payments(contribution_id) where status='paid';
create unique index if not exists mpesa_one_active_attempt_per_contribution on public.mpesa_payments(contribution_id) where status in ('initiated','pending','verification_required');
alter table public.mpesa_payments enable row level security;
drop policy if exists "members read own mpesa payments" on public.mpesa_payments;
create policy "members read own mpesa payments" on public.mpesa_payments for select to authenticated using (member_id=(select auth.uid()) or (select public.gs_is_admin()));
grant select on public.mpesa_payments to authenticated;
revoke insert,update,delete on public.mpesa_payments from anon,authenticated;
comment on table public.mpesa_payments is 'Server-managed Daraja STK Push intents. Members can only read their own records; Edge Functions alone write verification outcomes.';

create or replace function public.gs_confirm_mpesa_payment(
 p_payment_id uuid,p_receipt text,p_transaction_date timestamptz,p_callback_payload jsonb,p_verification_payload jsonb
) returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare v_payment public.mpesa_payments%rowtype;
begin
 if coalesce(current_setting('request.jwt.claim.role',true),'') <> 'service_role' then raise exception 'Not authorized'; end if;
 select * into v_payment from public.mpesa_payments where id=p_payment_id for update;
 if not found then raise exception 'Payment record not found'; end if;
 if v_payment.status='paid' then return true; end if;
 if v_payment.status not in ('initiated','pending','verification_required') then raise exception 'Payment is not in a payable state'; end if;
 if p_receipt is null or length(trim(p_receipt))<5 then raise exception 'Invalid M-Pesa receipt'; end if;
 if not exists(select 1 from public.contributions c where c.id=v_payment.contribution_id and c.member_id=v_payment.member_id and c.amount=v_payment.amount and c.status='pending') then
  raise exception 'Contribution does not match this payment or is no longer pending';
 end if;
 update public.mpesa_payments set status='paid',mpesa_receipt_number=trim(p_receipt),transaction_date=p_transaction_date,
  callback_payload=p_callback_payload,verification_payload=p_verification_payload,result_code='0',
  result_description='Payment independently verified with Daraja STK query',verified_at=now(),updated_at=now() where id=p_payment_id;
 update public.contributions set status='confirmed',note=concat_ws(' | ',nullif(note,''),'M-Pesa receipt: '||trim(p_receipt))
  where id=v_payment.contribution_id and member_id=v_payment.member_id and status='pending';
 return true;
end $$;
revoke all on function public.gs_confirm_mpesa_payment(uuid,text,timestamptz,jsonb,jsonb) from public,anon,authenticated;
grant execute on function public.gs_confirm_mpesa_payment(uuid,text,timestamptz,jsonb,jsonb) to service_role;
