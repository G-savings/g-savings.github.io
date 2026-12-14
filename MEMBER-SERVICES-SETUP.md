# G-SAVINGS additional services

## Published pages
- Member account services: https://g-savings.github.io/member-services.html
- Administrator reports and withdrawal review: https://g-savings.github.io/admin-services.html

## Database additions
- `withdrawal_requests`: member requests, admin decisions, and separate paid status with required payment reference.
- `member_notifications`: in-app notices created by database triggers for contribution, loan, repayment, and withdrawal events.
- `admin_audit_logs`: administrator changes to profiles, contributions, loans, repayments, withdrawals, and groups.
- `member_transactions`: security-invoker view of member-visible contribution, paid-withdrawal, and repayment entries.
- `admin_financial_summary`: security-invoker report view; administrators only see aggregate data under the existing RLS rules.

All new public tables have RLS enabled. Members can create only their own pending withdrawal requests and read their own notices and withdrawals. Only an authenticated administrator can review and update withdrawal status. A paid withdrawal requires both a paid timestamp and payment reference.

## Member features
- Transaction history and net savings summary.
- Withdrawal request form and status tracking.
- In-app notifications with read/unread state.
- Printable statements (browser Print > Save as PDF) and CSV export.
- Printable contribution record receipts for confirmed entries. Receipts explicitly state they are platform records, not payment-provider receipts.
- Principal-only loan calculator and in-app upcoming/overdue repayment list.

## Admin features
- Financial summary, group performance and CSV export.
- Withdrawal approval/rejection and separate paid reconciliation.
- Administrator audit trail.

## Not yet activated
- M-Pesa is not connected. To enable it, the project owner must obtain Safaricom Daraja credentials and configure them as Supabase Edge Function secrets. Payment initiation and callback verification must run server-side; never put consumer key, consumer secret, passkey, or service-role key in a browser file or GitHub repository. Configure a production callback URL, validate callback authenticity, reconcile amount/account/reference, and only then mark a contribution or withdrawal paid/confirmed.
- Automated in-app repayment reminders are scheduled daily at 07:00 East Africa Time (04:00 UTC). Each instalment receives one due-soon notice (within three days) and, if unpaid, one overdue notice. SMS/email delivery is not enabled; outbound reminders require an approved messaging provider and server-side secrets.
- The platform records savings activity; it does not hold member funds or execute transfers. A pending/approved withdrawal is not proof of payment.
