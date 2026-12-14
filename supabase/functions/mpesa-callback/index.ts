import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

function adminClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const keys = Deno.env.get("SUPABASE_SECRET_KEYS");
  const secret = keys ? JSON.parse(keys).default : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !secret) throw new Error("Supabase server secret is not configured");
  return createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
}
function config() {
  const env = Deno.env.get("DARAJA_ENV") || "sandbox";
  const base = env === "production" ? "https://api.safaricom.co.ke" : "https://sandbox.safaricom.co.ke";
  const consumerKey = Deno.env.get("DARAJA_CONSUMER_KEY"), consumerSecret = Deno.env.get("DARAJA_CONSUMER_SECRET");
  const shortcode = Deno.env.get("DARAJA_SHORTCODE"), passkey = Deno.env.get("DARAJA_PASSKEY");
  const callbackToken = Deno.env.get("DARAJA_CALLBACK_TOKEN");
  if (!consumerKey || !consumerSecret || !shortcode || !passkey || !callbackToken) throw new Error("Daraja secrets are incomplete");
  return { base, consumerKey, consumerSecret, shortcode, passkey, callbackToken };
}
function timestamp() {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone:"Africa/Nairobi",year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",second:"2-digit",hourCycle:"h23" }).formatToParts(new Date()).map(x=>[x.type,x.value]));
  return p.year+p.month+p.day+p.hour+p.minute+p.second;
}
async function token(c:any) {
  const res=await fetch(c.base+"/oauth/v1/generate?grant_type=client_credentials",{headers:{Authorization:"Basic "+btoa(c.consumerKey+":"+c.consumerSecret)}});
  const data=await res.json(); if(!res.ok||!data.access_token)throw new Error("Daraja OAuth failed");
  return data.access_token;
}
function dateValue(v:any) {
  const s=String(v??""); if(!/^\d{14}$/.test(s))return null;
  const d=new Date(s.slice(0,4)+"-"+s.slice(4,6)+"-"+s.slice(6,8)+"T"+s.slice(8,10)+":"+s.slice(10,12)+":"+s.slice(12,14)+"+03:00");
  return Number.isNaN(d.getTime())?null:d.toISOString();
}
Deno.serve(async(req:Request)=>{
  if(req.method!=="POST")return new Response("Method not allowed",{status:405});
  try{
    const c=config();
    const supplied=new URL(req.url).searchParams.get("token")||"";
    if(supplied.length!==c.callbackToken.length||!crypto.subtle) return new Response("Unauthorized",{status:401});
    const a=new TextEncoder().encode(supplied),b=new TextEncoder().encode(c.callbackToken);
    const digestA=await crypto.subtle.digest("SHA-256",a),digestB=await crypto.subtle.digest("SHA-256",b);
    const da=new Uint8Array(digestA),db=new Uint8Array(digestB);let diff=0;for(let i=0;i<da.length;i++)diff|=da[i]^db[i];
    if(diff!==0)return new Response("Unauthorized",{status:401});
    const payload=await req.json(), cb=payload?.Body?.stkCallback;
    if(!cb?.CheckoutRequestID||!cb?.MerchantRequestID)return new Response("Invalid callback",{status:400});
    const admin=adminClient();
    const {data:payment,error}=await admin.from("mpesa_payments").select("*")
      .eq("checkout_request_id",cb.CheckoutRequestID).maybeSingle();
    if(error||!payment||payment.merchant_request_id!==cb.MerchantRequestID)return new Response("Payment reference not found",{status:404});
    if(payment.status==="paid")return Response.json({ResultCode:0,ResultDesc:"Already processed"});
    const resultCode=String(cb.ResultCode);
    if(resultCode!=="0"){
      await admin.from("mpesa_payments").update({
        status:"failed",result_code:resultCode,result_description:String(cb.ResultDesc||"Payment not completed"),
        callback_payload:payload,updated_at:new Date().toISOString(),
      }).eq("id",payment.id);
      return Response.json({ResultCode:0,ResultDesc:"Failure recorded"});
    }
    const items=cb.CallbackMetadata?.Item||[],meta:Record<string,any>={};
    for(const item of items)if(item?.Name)meta[item.Name]=item.Value;
    const amount=Number(meta.Amount),phone=String(meta.PhoneNumber||""),receipt=String(meta.MpesaReceiptNumber||"");
    if(!receipt||amount!==Number(payment.amount)||phone!==payment.phone_number){
      await admin.from("mpesa_payments").update({
        status:"verification_required",result_code:"callback_mismatch",
        result_description:"Callback metadata mismatch; contribution not confirmed.",
        callback_payload:payload,updated_at:new Date().toISOString(),
      }).eq("id",payment.id);
      return Response.json({ResultCode:0,ResultDesc:"Awaiting manual verification"});
    }
    const auth=await token(c),ts=timestamp(),password=btoa(c.shortcode+c.passkey+ts);
    const queryRes=await fetch(c.base+"/mpesa/stkpushquery/v1/query",{
      method:"POST",headers:{Authorization:"Bearer "+auth,"Content-Type":"application/json"},
      body:JSON.stringify({BusinessShortCode:c.shortcode,Password:password,Timestamp:ts,CheckoutRequestID:payment.checkout_request_id}),
    });
    const query=await queryRes.json();
    if(!queryRes.ok||String(query.ResultCode)!=="0"||
      (query.CheckoutRequestID&&query.CheckoutRequestID!==payment.checkout_request_id)||
      (query.MerchantRequestID&&query.MerchantRequestID!==payment.merchant_request_id)){
      await admin.from("mpesa_payments").update({
        status:"verification_required",result_code:String(query.ResultCode??"query_error"),
        result_description:"Callback received; independent Daraja query did not confirm. Contribution remains pending.",
        callback_payload:payload,verification_payload:query,updated_at:new Date().toISOString(),
      }).eq("id",payment.id);
      return Response.json({ResultCode:0,ResultDesc:"Verification pending"});
    }
    const transactionDate=dateValue(meta.TransactionDate);
    const {error:confirmError}=await admin.rpc("gs_confirm_mpesa_payment",{
      p_payment_id:payment.id,p_receipt:receipt,p_transaction_date:transactionDate,
      p_callback_payload:payload,p_verification_payload:query,
    });
    if(confirmError)throw new Error("Atomic payment confirmation failed: "+confirmError.message);
    return Response.json({ResultCode:0,ResultDesc:"Payment verified and recorded"});
  }catch(error){
    console.error("mpesa-callback error",error);
    return new Response("Callback processing failed",{status:500});
  }
});
