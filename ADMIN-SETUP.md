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
- Member savings goals and contribution submissions are stored in Supabase by the member workspace. Contribution rows start as `pending`; only an administrator should change them to `confirmed` after checking the actual M-Pesa/bank receipt. The member app displays confirmed totals separately from pending entries.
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


## Loan repayment tracking

1. Run `repayment-tracking.sql` in Supabase SQL Editor **after** `loan-system.sql`.
2. In the admin dashboard, open **Loan applications**. Approve an application using the existing decision control.
3. After the principal has actually been sent to the member, choose the first instalment due date, click **Record disbursement & schedule**, and confirm the actual disbursement date. The system creates one principal-only instalment per month for the approved term (3, 6, or 9 months). The final instalment absorbs any rounding difference.
4. Under **Repayment instalments**, click **Record payment** only after reconciling the payment against the actual M-Pesa/bank statement. Enter the amount received and optional transaction reference / admin note. Partial payments are supported; a payment cannot exceed the remaining instalment balance.
5. Members can see their own schedule, due dates, recorded payments and outstanding balances on `loans.html`.

The repayment ledger is a manual recordkeeping feature. It does not initiate collections, connect to M-Pesa, verify transactions automatically, or disburse funds. The schedule currently tracks principal only and does not calculate interest, fees, penalties or late charges. Agree and disclose any such terms separately and obtain appropriate Kenyan legal/regulatory review before offering real loans. Keep transaction references and personal data confidential.


## Member savings and contribution forms

1. The live member page now reads personal goals, savings groups and contribution records from Supabase after sign-in.
2. Run `member-savings-schema.sql` after the base, loan and repayment schemas. It creates `personal_savings_goals`, links contributions to personal goals, permits members to create their own groups and submit their own contribution records, and enforces a minimum contribution of KSh 10.
3. Members can create personal goals, create a group (the creator is added as its first member), submit personal deposits and submit group contributions. These entries are saved to `public.contributions` with status `pending`.
4. Members see only their own personal goals and contributions, plus contribution records for groups they belong to. Administrators can review all records in `admin.html`.
5. In the admin dashboard, change a contribution to `confirmed` only after independently reconciling the payment. Confirmed contributions update member savings totals and are the only contributions counted by loan eligibility.
6. The form records a claim of payment; it does not collect money, verify a transaction automatically, connect to M-Pesa or move funds. Do not treat a pending or confirmed database entry as a bank balance unless the actual funds have been reconciled and held under an appropriate arrangement.
