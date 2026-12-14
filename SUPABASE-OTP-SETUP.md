# G-SAVINGS — real phone OTP setup

The frontend now uses Supabase Auth's SMS OTP flow. GitHub stores the code; Supabase performs the phone verification and sends the SMS.

## 1. Create a Supabase project
1. Create a project at https://supabase.com/dashboard.
2. In Project Settings → API, copy the Project URL and the publishable key (or legacy anon key).
3. Edit `supabase-config.js` in this GitHub repository and replace:
   - `https://YOUR_PROJECT_REF.supabase.co`
   - `YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY`
4. Commit the change to GitHub.

The publishable/anon key is intended for browser use. Never add a `service_role` key, database password, or SMS provider secret to GitHub or frontend code.

## 2. Enable phone authentication
1. In Supabase Dashboard, open Authentication → Sign In / Providers (the exact menu label may vary).
2. Enable Phone.
3. Configure an SMS provider under the phone authentication settings. Supabase supports providers such as Twilio, Vonage and MessageBird; provider account credentials and message costs are managed with that provider.
4. Set the OTP expiry and request limits appropriately. Keep CAPTCHA/rate limiting enabled for production.
5. Use a phone number in international format, e.g. `+2547XXXXXXXX`. The G-SAVINGS form also converts Kenyan local format `07XXXXXXXX` to `+2547XXXXXXXX`.

Supabase's SMS provider must be configured before real SMS delivery can work. Merely enabling Phone without an SMS provider is not sufficient for production.

## 3. Configure allowed site URLs
In Supabase Authentication → URL Configuration, add the actual website origin that will serve this GitHub project to the allowed Site URL / redirect URL list. For local testing, use your local development origin as appropriate. Do not guess the final URL before choosing a hosting method.

## 4. Test
1. Open the website from its configured hosting origin.
2. Enter a phone number you control.
3. Request a code and enter the SMS OTP.
4. Confirm the app returns to the signed-in dashboard. Refresh and confirm the Supabase session is restored.

## Important current limitation
Only authentication is connected to Supabase in this commit. Personal goals, group plans, and contribution/activity entries remain in browser local storage and are not yet shared across devices or members. Do not treat them as verified financial transactions or balances. Before real savings operations, add database tables with Row Level Security, server-side authorization, audit trails, backups, and a properly reviewed payment integration.

## Official references
- Supabase phone login: https://supabase.com/docs/guides/auth/phone-login
- Supabase JavaScript OTP request: https://supabase.com/docs/reference/javascript/auth-signinwithotp
