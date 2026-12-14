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
