# G-SAVINGS admin dashboard setup

## What this adds
- `admin.html`: separate Supabase-authenticated admin interface for member status, groups, and contribution review.
- `supabase-admin-schema.sql`: shared database tables, profile creation trigger, and row-level security policies.

## Setup steps
1. In Supabase, open **SQL Editor → New query**.
2. Copy the full contents of `supabase-admin-schema.sql`, run it, and confirm it succeeds.
3. Create your own G-SAVINGS account through the main site (`index.html`) using email/password.
4. In Supabase **SQL Editor**, run the following statement after replacing the email with the exact email you registered with:

```sql
update auth.users
set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb)
  || jsonb_build_object('role', 'admin')
where lower(email) = lower('YOUR-ADMIN-EMAIL@example.com');
```

5. Sign out and sign back in so the refreshed session contains the admin role.
6. Open `admin.html` from the same site origin as `index.html`.

## Important limitations
- Only an account whose server-managed Supabase `app_metadata.role` is `admin` can open the dashboard. Never assign admin roles through user-editable metadata.
- The SQL policies enforce admin access for management operations. Suspended profile status is an administrative flag; this prototype does not revoke existing auth sessions or disable the Supabase account itself.
- The current member app still saves its demo goals/groups/contributions in browser localStorage. Those entries do not automatically appear in this admin dashboard. The dashboard displays records created in the Supabase tables.
- Contributions are records only. Confirming a contribution does not verify a bank/mobile-money payment. No funds are collected, stored, or transferred.
- For production, add server-side workflows for account suspension, audit logs, invitations, payment reconciliation, and tested RLS policies before handling real savings.


## Loan application system

1. Run `loan-system.sql` in Supabase SQL Editor **after** `supabase-admin-schema.sql`.
2. Confirm the SQL completes successfully.
3. Sign in to the member site and open **Loan applications** from the member workspace.
4. Administrators can review requests in **Admin dashboard → Loan applications** and set each application to Approved or Rejected with a decision note.

### Initial eligibility policy

- Member account must be active and at least 3 months old.
- At least KSh 1,000 in confirmed contribution records.
- Confirmed contributions must span at least 3 different calendar months.
- Maximum request is 2 times confirmed savings, capped at KSh 50,000.
- Repayment terms offered: 3, 6, or 9 months.
- Minimum loan request: KSh 100.
- Each request is reviewed by an administrator; eligibility is not an approval or guarantee.

Only rows in `public.contributions` with status `confirmed` count toward eligibility. The existing member savings preview still stores records in browser localStorage, so those preview entries do not count. Administrators must only mark records confirmed after independently reconciling the actual payment. The loan application feature does not send money, collect repayments, calculate interest, or disburse loans. Before any real lending, define and disclose the interest/fee structure, affordability checks, repayment schedule, arrears handling, data protection and applicable Kenyan legal/regulatory requirements. Do not treat an Approved status alone as a loan offer or proof of disbursement.
