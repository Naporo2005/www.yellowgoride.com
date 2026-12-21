// send-emergency-alert: texts one management contact about an open emergency.
// Called ONLY by the database (trigger trg_notify_emergency and escalate_open_emergencies()).
// Caller check: the Authorization header must carry the shared key stored in Vault as sms_service_key.
// Body: { emergency_id, contact_position }  (position 1 = first contact, 2 = next after 30 s, ...)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const ACK_URL = "https://wwwyellowgoridecom.vercel.app/sos-ack.html";
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}
async function getSecret(name: string): Promise<string | undefined> {
  const { data } = await supabase.rpc("get_sms_secret", { p_name: name });
  return (data as string | null) ?? undefined;
}
function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}
function toE164Ghana(phone: string): string {
  const digits = phone.replace(/[^\d+]/g, "");
  if (digits.startsWith("+")) return digits;
  if (digits.startsWith("233")) return "+" + digits;
  if (digits.startsWith("0") && digits.length === 10) return "+233" + digits.slice(1);
  return "+" + digits;
}
// Plain ASCII keeps the SMS cheap and readable on every phone.
function ascii(s: unknown, max = 30): string {
  return String(s ?? "").normalize("NFKD").replace(/[^\x20-\x7E]/g, "").trim().slice(0, max);
}
async function sendViaArkesel(phone: string, message: string): Promise<{ ok: boolean; error?: string }> {
  const apiKey = await getSecret("arkesel_api_key");
  const sender = await getSecret("arkesel_sender_id");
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
  } catch (err) {
    return { ok: false, error: String(err) };
  }
}

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

    const expected = await getSecret("sms_service_key");
    const given = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!expected || !given || !safeEqual(given, expected)) return json({ error: "Unauthorized" }, 401);

    const { emergency_id, contact_position } = await req.json().catch(() => ({}));
    const pos = Number(contact_position);
    if (typeof emergency_id !== "string" || !UUID_RE.test(emergency_id) || !Number.isInteger(pos) || pos < 1 || pos > 3) {
      return json({ error: "valid emergency_id and contact_position required" }, 400);
    }

    const { data: e } = await supabase.from("emergencies").select("*").eq("id", emergency_id).maybeSingle();
    if (!e) return json({ error: "Emergency not found" }, 404);
    if (e.status !== "open") return json({ skipped: "already answered" });

    const { data: contact } = await supabase.from("sos_contacts").select("name, phone_number").eq("position", pos).maybeSingle();
    if (!contact) return json({ skipped: "no contact at this position" });

    const d = (e.details ?? {}) as Record<string, string>;
    const who = e.triggered_role === "driver" ? "Driver" : "Passenger";
    const map = e.lat != null && e.lng != null ? ` Map: https://maps.google.com/?q=${e.lat},${e.lng}` : "";
    const plate = d.plate ? ` Plate ${ascii(d.plate, 12)}.` : "";
    const message =
      `YELLOWGO EMERGENCY! ${who} ${ascii(d.name)} ${ascii(d.phone, 15)} needs help.${plate}${map} ` +
      `Tap to confirm you are responding: ${ACK_URL}?t=${e.ack_token}`;

    const sms = await sendViaArkesel(contact.phone_number, message);
    await supabase.from("sms_log").insert({
      phone_number: contact.phone_number,
      message: message.replace(e.ack_token, "******"),
      purpose: "emergency",
      delivery_method: "sms",
      status: sms.ok ? "sent" : "failed",
      error_message: sms.error ?? null,
    });
    if (!sms.ok) console.error("Emergency SMS failed", sms.error);
    return json({ sent: sms.ok ? 1 : 0, failed: sms.ok ? 0 : 1, position: pos });
  } catch (err) {
    console.error(err);
    return json({ error: "Server error" }, 500);
  }
});
