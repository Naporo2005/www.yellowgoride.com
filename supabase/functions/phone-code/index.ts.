// phone-code: sends and confirms 6-digit SMS codes for phone verification.
//   mode "send_signup"    (no login)  : send a code to a not-yet-verified account's number
//   mode "send_change"    (logged in) : send a code to a NEW number the user wants to switch to
//   mode "confirm_change" (logged in) : check the code, then switch the number
// Signup codes are checked by the database function verify_signup_code (called from the page).
// SMS settings come from Edge Function secrets first, then the database Vault (same as clever-responder).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS_HEADERS, "Content-Type": "application/json" } });
}
const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

function generateOtp(): string {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return String(buf[0] % 1000000).padStart(6, "0");
}
function normalizeLocal(phone: string): string {
  const d = String(phone || "").replace(/\D/g, "");
  if (/^233\d{9}$/.test(d)) return "0" + d.slice(3);
  if (/^0\d{9}$/.test(d)) return d;
  if (/^\d{9}$/.test(d)) return "0" + d;
  return d;
}

// ---------- SMS sending (provider switch, same as clever-responder) ----------
type SmsResult = { ok: boolean; error?: string };
async function getSecret(vaultName: string, envName: string): Promise<string | undefined> {
  const fromEnv = Deno.env.get(envName);
  if (fromEnv) return fromEnv;
  const { data } = await supabase.rpc("get_sms_secret", { p_name: vaultName });
  return (data as string | null) ?? undefined;
}
function toE164Ghana(phone: string): string {
  const digits = phone.replace(/[^\d+]/g, "");
  if (digits.startsWith("+")) return digits;
  if (digits.startsWith("233")) return "+" + digits;
  if (digits.startsWith("0") && digits.length === 10) return "+233" + digits.slice(1);
  return "+" + digits;
}
async function sendViaArkesel(phone: string, message: string): Promise<SmsResult> {
  const apiKey = await getSecret("arkesel_api_key", "ARKESEL_API_KEY");
  const sender = await getSecret("arkesel_sender_id", "ARKESEL_SENDER_ID");
  if (!apiKey || !sender) return { ok: false, error: "Arkesel is not configured (key or sender ID missing)" };
  try {
    const res = await fetch("https://sms.arkesel.com/api/v2/sms/send", {
      method: "POST",
      headers: { "api-key": apiKey, "Content-Type": "application/json" },
      body: JSON.stringify({ sender, message, recipients: [toE164Ghana(phone)] }),
    });
    const data = await res.json().catch(() => null);
    if (res.ok && data?.status === "success") return { ok: true };
    return { ok: false, error: JSON.stringify(data) };
  } catch (err) { return { ok: false, error: String(err) }; }
}
async function sendViaInfiniReach(phone: string, message: string): Promise<SmsResult> {
  const apiKey = Deno.env.get("INFINIREACH_API_KEY");
  const fromNumber = Deno.env.get("INFINIREACH_FROM_NUMBER");
  if (!apiKey || !fromNumber) return { ok: false, error: "InfiniReach is not configured" };
  try {
    const res = await fetch("https://api.infinireach.io/api/v1/messages", {
      method: "POST",
      headers: { "X-API-Key": apiKey, "Content-Type": "application/json" },
      body: JSON.stringify({ to: toE164Ghana(phone), message, from: fromNumber, channel: "sms" }),
    });
    const data = await res.json().catch(() => null);
    if (res.ok && data?.success) return { ok: true };
    return { ok: false, error: JSON.stringify(data) };
  } catch (err) { return { ok: false, error: String(err) }; }
}
async function sendSms(phone: string, message: string): Promise<SmsResult> {
  const provider = ((await getSecret("sms_provider", "SMS_PROVIDER")) ?? "infinireach").toLowerCase();
  return provider === "arkesel" ? sendViaArkesel(phone, message) : sendViaInfiniReach(phone, message);
}
// -----------------------------------------------------------------------------

// Creates a code, replaces older active ones, sends the SMS. Limits: 1 per 60 s, 5 per hour per number.
async function issueCode(userId: string, phone: string, purpose: "signup" | "change") {
  const { data: recent } = await supabase.from("otp_codes").select("created_at")
    .eq("user_id", userId).eq("purpose", purpose).order("created_at", { ascending: false }).limit(1).maybeSingle();
  if (recent && Date.now() - new Date(recent.created_at).getTime() < 60_000) {
    return jsonResponse({ error: "Please wait a moment before requesting another code." }, 429);
  }
  const hourAgo = new Date(Date.now() - 3600_000).toISOString();
  const { count } = await supabase.from("otp_codes").select("id", { count: "exact", head: true })
    .eq("phone_number", phone).eq("purpose", purpose).gte("created_at", hourAgo);
  if ((count ?? 0) >= 5) return jsonResponse({ error: "Too many codes requested. Please try again later." }, 429);

  await supabase.from("otp_codes").update({ status: "replaced" })
    .eq("user_id", userId).eq("purpose", purpose).eq("status", "active");

  const otp = generateOtp();
  const expiresAt = new Date(Date.now() + 5 * 60_000).toISOString();
  const { data: otpRow, error: insertErr } = await supabase.from("otp_codes")
    .insert({ user_id: userId, phone_number: phone, otp, purpose, expires_at: expiresAt, status: "active", delivery_status: "pending" })
    .select().single();
  if (insertErr || !otpRow) return jsonResponse({ error: "Could not generate code. Try again." }, 500);

  const message = `YellowGo code: ${otp}. Expires in 5 min. Do not share it with anyone.`;
  const smsResult = await sendSms(phone, message);
  await supabase.from("sms_log").insert({
    phone_number: phone,
    message: message.replace(otp, "******"),
    purpose: purpose === "signup" ? "otp_signup" : "otp_change_phone",
    delivery_method: "sms",
    status: smsResult.ok ? "sent" : "failed",
    error_message: smsResult.error ?? null,
  });
  if (smsResult.ok) {
    await supabase.from("otp_codes").update({ delivery_method: "sms", delivery_status: "sent" }).eq("id", otpRow.id);
    return jsonResponse({ success: true, message: "Code sent via SMS." });
  }
  await supabase.from("otp_codes").update({ delivery_method: "sms", delivery_status: "failed", delivery_error: smsResult.error }).eq("id", otpRow.id);
  return jsonResponse({ success: false, error: "We couldn't send your verification code right now. Please try again in a few minutes." }, 200);
}

async function getLoggedInUser(req: Request) {
  const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!jwt) return null;
  const { data, error } = await supabase.auth.getUser(jwt);
  return error || !data?.user ? null : data.user;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS_HEADERS });
  if (req.method !== "POST") return jsonResponse({ error: "Method not allowed" }, 405);

  const body = await req.json().catch(() => ({}));
  const mode = body?.mode;

  // ---- signup: send a code to an account whose number is not verified yet ----
  if (mode === "send_signup") {
    const phone = normalizeLocal(body.phone_number);
    if (!/^0\d{9}$/.test(phone)) return jsonResponse({ error: "Enter a valid phone number." }, 400);
    const { data: profile } = await supabase.from("profiles").select("id").eq("phone_number", phone).is("phone_verified_at", null).maybeSingle();
    if (!profile) return jsonResponse({ success: true, message: "If this number needs verification, a code has been sent." });
    return await issueCode(profile.id, phone, "signup");
  }

  // ---- change number: logged-in users only ----
  const user = await getLoggedInUser(req);
  if (!user) return jsonResponse({ error: "Please log in first." }, 401);

  if (mode === "send_change") {
    const newPhone = normalizeLocal(body.new_phone);
    if (!/^0\d{9}$/.test(newPhone)) return jsonResponse({ error: "Enter a valid phone number." }, 400);
    const { data: me } = await supabase.from("profiles").select("phone_number").eq("id", user.id).single();
    if (me?.phone_number === newPhone) return jsonResponse({ error: "This is already your number." }, 400);
    const { data: taken } = await supabase.from("profiles").select("id").eq("phone_number", newPhone).maybeSingle();
    if (taken) return jsonResponse({ error: "This number is already used by another account." }, 409);
    return await issueCode(user.id, newPhone, "change");
  }

  if (mode === "confirm_change") {
    const code = String(body.code ?? "").trim();
    if (!/^\d{6}$/.test(code)) return jsonResponse({ error: "Enter the 6-digit code." }, 400);
    const { data: row } = await supabase.from("otp_codes").select("*")
      .eq("user_id", user.id).eq("purpose", "change").eq("status", "active").gt("expires_at", new Date().toISOString())
      .order("created_at", { ascending: false }).limit(1).maybeSingle();
    if (!row) return jsonResponse({ error: "This code has expired. Please request a new one." }, 400);
    if (row.attempts >= 5) {
      await supabase.from("otp_codes").update({ status: "locked" }).eq("id", row.id);
      return jsonResponse({ error: "Too many wrong tries. Please request a new code." }, 400);
    }
    if (row.otp !== code) {
      await supabase.from("otp_codes").update({ attempts: row.attempts + 1 }).eq("id", row.id);
      return jsonResponse({ error: "Wrong code. Please try again." }, 400);
    }
    const newPhone = row.phone_number as string;
    const { data: taken } = await supabase.from("profiles").select("id").eq("phone_number", newPhone).neq("id", user.id).maybeSingle();
    if (taken) return jsonResponse({ error: "This number is already used by another account." }, 409);

    const { data: me } = await supabase.from("profiles").select("role, phone_number").eq("id", user.id).single();
    const oldPhone = me?.phone_number as string;
    await supabase.from("otp_codes").update({ status: "used", used_at: new Date().toISOString() }).eq("id", row.id);

    const { error: upErr } = await supabase.from("profiles")
      .update({ phone_number: newPhone, phone_verified_at: new Date().toISOString(), phone_verify_method: "code" }).eq("id", user.id);
    if (upErr) return jsonResponse({ error: "Could not change your number. Please try again." }, 500);

    // Passengers log in with phone + password through a hidden email made from the number, so keep it in step.
    if (me?.role === "passenger") {
      const { error: authErr } = await supabase.auth.admin.updateUserById(user.id, {
        email: `${newPhone}@yellowride.local`,
        user_metadata: { ...(user.user_metadata ?? {}), phone_number: newPhone },
      });
      if (authErr) {
        await supabase.from("profiles").update({ phone_number: oldPhone }).eq("id", user.id);
        return jsonResponse({ error: "Could not change your number. Please try again." }, 500);
      }
    } else {
      await supabase.auth.admin.updateUserById(user.id, { user_metadata: { ...(user.user_metadata ?? {}), phone_number: newPhone } });
    }
    return jsonResponse({ success: true, message: "Your number has been changed." });
  }

  return jsonResponse({ error: "Unknown request." }, 400);
});
