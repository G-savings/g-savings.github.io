# G-SAVINGS M-Pesa (Daraja) setup

## What is deployed
- `mpesa-stk`: authenticated Edge Function. A signed-in member can request an STK Push only for their own pending contribution.
- `mpesa-callback`: public callback endpoint with a private callback token in its URL. It checks checkout/merchant IDs, amount and phone, then calls Daraja STK Push Query before an atomic database confirmation.
- `mpesa_payments`: server-managed payment ledger. Members can read only their own records; browser clients cannot insert/update payment outcomes.
- `gs_confirm_mpesa_payment`: service-role-only database function that atomically marks the payment paid and the matching contribution confirmed.
- Member portal includes an M-Pesa checkout and status refresh. Admin services includes a read-only payment ledger.

## Required Daraja secrets
Open [Supabase Edge Function Secrets](https://supabase.com/dashboard/project/heazchvfizcjnnwmuzss/functions/secrets) and add:

| Secret name | Value |
| --- | --- |
| `DARAJA_ENV` | `sandbox` initially; use `production` only after Safaricom production approval |
| `DARAJA_CONSUMER_KEY` | Consumer key from your Daraja app |
| `DARAJA_CONSUMER_SECRET` | Consumer secret from your Daraja app |
| `DARAJA_SHORTCODE` | Safaricom test shortcode for sandbox, or your approved PayBill/Till shortcode for production |
| `DARAJA_PASSKEY` | Lipa Na M-Pesa Online passkey for that shortcode |
| `DARAJA_CALLBACK_TOKEN` | A newly generated random secret of at least 32 bytes (64 hex characters). Keep it private. |
| `DARAJA_TRANSACTION_TYPE` | `CustomerPayBillOnline` for PayBill, or `CustomerBuyGoodsOnline` for Buy Goods/Till |

Do not put these values in GitHub, HTML, JavaScript, or this documentation. Do not send them in ChatGPT. Never use a Supabase service-role/secret key as a Daraja credential.

The callback URL is assembled automatically by the Edge Function as:

`https://heazchvfizcjnnwmuzss.supabase.co/functions/v1/mpesa-callback?token=<DARAJA_CALLBACK_TOKEN>`

You do not need to manually paste this callback URL into the website. It is sent with each STK Push request. If Safaricom asks you to register a callback URL for another API product, use the specific registration instructions for that API.

## Safaricom onboarding
1. Sign in or register at the [Safaricom Daraja Developer Portal](https://developer.safaricom.co.ke/).
2. Create a Daraja app and enable Lipa Na M-Pesa Online (STK Push).
3. Start in sandbox and copy the sandbox consumer key, consumer secret, shortcode and passkey from the portal.
4. Add the secrets above in Supabase. Never share the values in chat.
5. Sign in to G-SAVINGS, create a pending contribution for a whole-number amount of at least KSh 10, open Account services → Pay with M-Pesa, select it, enter a Kenyan phone number and send the STK Push.
6. Approve the prompt on the phone with the M-Pesa PIN. The member portal and admin ledger should show the resulting status and receipt.
7. Before production, obtain Safaricom's production approval and your own production PayBill/Till shortcode and passkey. Change `DARAJA_ENV` and replace sandbox credentials with production credentials in Supabase secrets.

## Verification and safeguards
- A successful HTTP response from STK Push only means the prompt was accepted, not that funds were received.
- The callback must match the saved checkout and merchant request IDs, member phone and exact amount.
- The backend then performs a server-to-server Daraja STK Push Query. Only a success result plus a matching receipt/amount/phone can confirm the contribution.
- Confirmation uses one database transaction; duplicate callbacks are idempotent, and only one active payment attempt and one paid payment are allowed per contribution.
- Callback requests use a long random URL token. Keep it private and rotate it if exposed.
- Failed, timed-out, mismatched or unverifiable requests do not confirm savings.
- M-Pesa PIN is never collected by G-SAVINGS.

## Current activation status
The database migration and both Edge Functions are deployed. The browser pages are committed. Live STK payment cannot be started until the required Daraja secrets are entered in Supabase. Sandbox end-to-end verification still requires a valid sandbox app configuration and a test phone.
