import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "https://g-savings.github.io",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: cors });

function adminClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const keys = Deno.env.get("SUPABASE_SECRET_KEYS");
  const secret = keys ? JSON.parse(keys).default : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !secret) throw new Error("Supabase server secret is not configured");
  return createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
}
function config() {
  const env = Deno.env.get("DARAJA_ENV") || "sandbox";
  if (!["sandbox", "production"].includes(env)) throw new Error("DARAJA_ENV must be sandbox or production");
  const base = env === "production" ? "https://api.safaricom.co.ke" : "https://sandbox.safaricom.co.ke";
  const consumerKey = Deno.env.get("DARAJA_CONSUMER_KEY");
  const consumerSecret = Deno.env.get("DARAJA_CONSUMER_SECRET");
  const shortcode = Deno.env.get("DARAJA_SHORTCODE");
  const passkey = Deno.env.get("DARAJA_PASSKEY");
  const callbackToken = Deno.env.get("DARAJA_CALLBACK_TOKEN");
  if (!consumerKey || !consumerSecret || !shortcode || !passkey || !callbackToken) {
    throw new Error("Daraja secrets are incomplete. Configure all required DARAJA_* secrets in Supabase.");
  }
  const transactionType = Deno.env.get("DARAJA_TRANSACTION_TYPE") || "CustomerPayBillOnline";
  if (!["CustomerPayBillOnline", "CustomerBuyGoodsOnline"].includes(transactionType)) {
    throw new Error("DARAJA_TRANSACTION_TYPE must be CustomerPayBillOnline or CustomerBuyGoodsOnline");
  }
  return { base, consumerKey, consumerSecret, shortcode, passkey, callbackToken, transactionType };
}
function eatTimestamp() {
  const parts = new Intl.DateTimeFormat("en-GB", {
    timeZone: "Africa/Nairobi", year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23",
  }).formatToParts(new Date());
  const v = Object.fromEntries(parts.map(p => [p.type, p.value]));
  return v.year + v.month + v.day + v.hour + v.minute + v.second;
}
function normalizePhone(value: unknown) {
  let s = String(value ?? "").replace(/[\s()+-]/g, "");
  if (s.startsWith("0")) s = "254" + s.slice(1);
  if (s.startsWith("7") || s.startsWith("1")) s = "254" + s;
  if (!/^254[17]\d{8}$/.test(s)) throw new Error("Enter a valid Kenyan M-Pesa number, e.g. 0712345678.");
  return s;
}
async function accessToken(c: ReturnType<typeof config>) {
  const auth = btoa(c.consumerKey + ":" + c.consumerSecret);
  const res = await fetch(c.base + "/oauth/v1/generate?grant_type=client_credentials", {
    headers: { Authorization: "Basic " + auth },
  });
  const data = await res.json();
  if (!res.ok || !data.access_token) throw new Error("Daraja OAuth failed: " + (data.errorMessage || res.status));
  return data.access_token as string;
}
async function stkQuery(c: ReturnType<typeof config>, token: string, checkoutId: string) {
  const timestamp = eatTimestamp();
  const password = btoa(c.shortcode + c.passkey + timestamp);
  const res = await fetch(c.base + "/mpesa/stkpushquery/v1/query", {
    method: "POST",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: JSON.stringify({ BusinessShortCode: c.shortcode, Password: password, Timestamp: timestamp, CheckoutRequestID: checkoutId }),
  });
  const data = await res.json();
  if (!res.ok) throw new Error("Daraja STK query failed: " + (data.errorMessage || res.status));
  return data;
}
function resultParams(data: any) {
  const list = data?.Body?.stkCallback?.CallbackMetadata?.Item
    || data?.Result?.ResultParameters?.ResultParameter
    || data?.ResultParameters?.ResultParameter || [];
  const out: Record<string, unknown> = {};
  for (const item of list) if (item?.Name || item?.Key) out[item.Name || item.Key] = item.Value;
  return out;
}
function parseDarajaDate(value: unknown) {
  const s = String(value ?? "");
  if (!/^\d{14}$/.test(s)) return null;
  const iso = s.slice(0,4)+"-"+s.slice(4,6)+"-"+s.slice(6,8)+"T"+s.slice(8,10)+":"+s.slice(10,12)+":"+s.slice(12,14)+"+03:00";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}
async function verifyAndConfirm(admin: any, payment: any, callbackPayload: any, callbackMeta: any, c: ReturnType<typeof config>, token: string) {
  const receipt = String(callbackMeta.MpesaReceiptNumber || "");
  const amount = Number(callbackMeta.Amount);
  const phone = String(callbackMeta.PhoneNumber || "");
  if (!receipt || !Number.isFinite(amount) || amount !== Number(payment.amount) || phone !== payment.phone_number) {
    await admin.from("mpesa_payments").update({
      status: "verification_required", callback_payload: callbackPayload,
      result_description: "Callback metadata did not match the stored payment. No savings were confirmed.",
      updated_at: new Date().toISOString(),
    }).eq("id", payment.id);
    return { verified: false, reason: "Callback details did not match the payment record." };
  }
  const query = await stkQuery(c, token, payment.checkout_request_id);
  if (String(query.ResultCode) !== "0") {
    await admin.from("mpesa_payments").update({
      status: "verification_required", callback_payload: callbackPayload, verification_payload: query,
      result_code: String(query.ResultCode ?? "unconfirmed"),
      result_description: "Daraja has not independently confirmed payment. Contribution remains pending.",
      updated_at: new Date().toISOString(),
    }).eq("id", payment.id);
    return { verified: false, reason: "Daraja status query did not confirm payment." };
  }
  if (query.CheckoutRequestID && query.CheckoutRequestID !== payment.checkout_request_id) {
    throw new Error("Daraja verification returned a different checkout ID");
  }
  if (query.MerchantRequestID && payment.merchant_request_id && query.MerchantRequestID !== payment.merchant_request_id) {
    throw new Error("Daraja verification returned a different merchant request ID");
  }
  const { data, error } = await admin.rpc("gs_confirm_mpesa_payment", {
    p_payment_id: payment.id,
    p_receipt: receipt,
    p_transaction_date: parseDarajaDate(callbackMeta.TransactionDate),
    p_callback_payload: callbackPayload,
    p_verification_payload: query,
  });
  if (error) throw new Error("Atomic payment confirmation failed: " + error.message);
  return { verified: Boolean(data), receipt };
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "POST only" }, 405);
  try {
    const admin = adminClient();
    const c = config();
    const body = await req.json();
    const action = body?.action || "start";
    const authHeader = req.headers.get("Authorization") || "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    if (!jwt) return reply({ error: "Sign in is required." }, 401);
    const { data: authData, error: authError } = await admin.auth.getUser(jwt);
    if (authError || !authData.user) return reply({ error: "Your session is invalid. Please sign in again." }, 401);
    const memberId = authData.user.id;

    if (action === "start") {
      const contributionId = String(body.contributionId || "");
      const phone = normalizePhone(body.phone);
      const { data: contribution, error: contributionError } = await admin.from("contributions")
        .select("id,member_id,amount,status,note").eq("id", contributionId).eq("member_id", memberId).maybeSingle();
      if (contributionError || !contribution) return reply({ error: "Pending contribution was not found for this member." }, 404);
      if (contribution.status !== "pending") return reply({ error: "Only pending contributions can be paid." }, 409);
      const amount = Number(contribution.amount);
      if (!Number.isSafeInteger(amount) || amount < 10) return reply({ error: "M-Pesa STK Push requires a whole-number KSh amount of at least 10." }, 400);
      const { data: prior } = await admin.from("mpesa_payments").select("id,status")
        .eq("contribution_id", contributionId).in("status", ["initiated","pending","verification_required","paid"])
        .order("created_at", { ascending: false }).limit(1).maybeSingle();
      if (prior?.status === "paid") return reply({ error: "This contribution has already been paid." }, 409);
      if (prior && ["initiated","pending","verification_required"].includes(prior.status)) {
        return reply({ error: "A payment attempt is already being processed. Refresh payment status before trying again.", paymentId: prior.id }, 409);
      }
      const accountReference = "GS" + contributionId.replaceAll("-", "").slice(0, 10);
      const { data: payment, error: insertError } = await admin.from("mpesa_payments").insert({
        contribution_id: contributionId, member_id: memberId, amount, phone_number: phone,
        account_reference: accountReference, status: "initiated",
      }).select("*").single();
      if (insertError) throw insertError;
      const token = await accessToken(c);
      const timestamp = eatTimestamp();
      const password = btoa(c.shortcode + c.passkey + timestamp);
      const callbackUrl = Deno.env.get("SUPABASE_URL") + "/functions/v1/mpesa-callback?token=" + encodeURIComponent(c.callbackToken);
      const request = {
        BusinessShortCode: c.shortcode, Password: password, Timestamp: timestamp,
        TransactionType: c.transactionType, Amount: amount, PartyA: phone, PartyB: c.shortcode,
        PhoneNumber: phone, CallBackURL: callbackUrl, AccountReference: accountReference,
        TransactionDesc: "GS Savings",
      };
      const res = await fetch(c.base + "/mpesa/stkpush/v1/processrequest", {
        method: "POST", headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
        body: JSON.stringify(request),
      });
      const data = await res.json();
      if (!res.ok || String(data.ResponseCode) !== "0" || !data.CheckoutRequestID) {
        await admin.from("mpesa_payments").update({
          status: "failed", result_code: String(data.errorCode || data.ResponseCode || res.status),
          result_description: String(data.errorMessage || data.ResponseDescription || "Daraja rejected the STK request"),
          verification_payload: data, updated_at: new Date().toISOString(),
        }).eq("id", payment.id);
        return reply({ error: data.errorMessage || data.ResponseDescription || "Safaricom could not start the payment prompt." }, 502);
      }
      const { error: updateError } = await admin.from("mpesa_payments").update({
        status: "pending", merchant_request_id: data.MerchantRequestID,
        checkout_request_id: data.CheckoutRequestID, result_code: "0",
        result_description: data.CustomerMessage || "STK Push sent to phone",
        verification_payload: data, updated_at: new Date().toISOString(),
      }).eq("id", payment.id);
      if (updateError) throw updateError;
      return reply({ success: true, paymentId: payment.id, message: data.CustomerMessage || "Check your phone and enter your M-Pesa PIN to pay." });
    }

    if (action === "status") {
      const paymentId = String(body.paymentId || "");
      const { data: payment, error } = await admin.from("mpesa_payments").select("*")
        .eq("id", paymentId).eq("member_id", memberId).maybeSingle();
      if (error || !payment) return reply({ error: "Payment record not found." }, 404);
      if (payment.status === "paid") return reply({ status: "paid", receipt: payment.mpesa_receipt_number });
      if (!payment.checkout_request_id) return reply({ status: payment.status, message: "No Safaricom checkout reference is available." });
      const token = await accessToken(c);
      const query = await stkQuery(c, token, payment.checkout_request_id);
      if (String(query.ResultCode) === "0") {
        const callbackItems = payment.callback_payload?.Body?.stkCallback?.CallbackMetadata?.Item || [];
        const callbackMeta: Record<string, unknown> = {};
        for (const item of callbackItems) if (item?.Name) callbackMeta[item.Name] = item.Value;
        const meta = callbackMeta.MpesaReceiptNumber ? callbackMeta : resultParams(query);
        if (meta.MpesaReceiptNumber && meta.Amount !== undefined && meta.PhoneNumber) {
          const result = await verifyAndConfirm(admin, payment, payment.callback_payload || { statusQuery: query }, meta, c, token);
          if (result.verified) return reply({ status: "paid", receipt: result.receipt });
        } else {
          await admin.from("mpesa_payments").update({
            status: "verification_required", verification_payload: query,
            result_description: "Safaricom query indicates success but receipt metadata is unavailable. Awaiting callback verification.",
            updated_at: new Date().toISOString(),
          }).eq("id", payment.id);
        }
      }
      return reply({ status: "pending", message: "Payment is not yet independently verified. Keep this page open or refresh shortly." });
    }
    return reply({ error: "Unsupported action." }, 400);
  } catch (error) {
    console.error("mpesa-stk error", error);
    return reply({ error: error instanceof Error ? error.message : "Payment service error" }, 500);
  }
});
