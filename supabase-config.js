// =========================================================
// Installable app (PWA): manifest, service worker, and an "Install" tip on the login page.
// Everything here is wrapped so it can never break the app.
// =========================================================
(function () {
  try {
    var head = document.head;
    function addLink(rel, href) {
      if (document.querySelector('link[rel="' + rel + '"]')) return;
      var l = document.createElement("link"); l.rel = rel; l.href = href; head.appendChild(l);
    }
    function addMeta(name, content) {
      if (document.querySelector('meta[name="' + name + '"]')) return;
      var m = document.createElement("meta"); m.name = name; m.content = content; head.appendChild(m);
    }
    addLink("manifest", "manifest.webmanifest");
    addMeta("theme-color", "#F5B800");
    addMeta("mobile-web-app-capable", "yes");
    addMeta("apple-mobile-web-app-capable", "yes");
    addMeta("apple-mobile-web-app-title", "YellowGo");

    if ("serviceWorker" in navigator) {
      window.addEventListener("load", function () {
        navigator.serviceWorker.register("sw.js").catch(function () {});
      });
    }

    // Install tip: login page only, never when already installed, never again after "Not now".
    var onLogin = /login\.html$|\/$/.test(location.pathname);
    var standalone = (window.matchMedia && window.matchMedia("(display-mode: standalone)").matches) || window.navigator.standalone === true;
    var dismissed = false;
    try { dismissed = localStorage.getItem("yg_install_dismissed") === "1"; } catch (e) {}
    if (!onLogin || standalone || dismissed) return;

    var deferredPrompt = null;
    var isIos = /iphone|ipad|ipod/i.test(navigator.userAgent);

    function showBanner(text, withButton, dismissLabel) {
      if (document.getElementById("yg-install-banner")) return;
      var bar = document.createElement("div");
      bar.id = "yg-install-banner";
      bar.style.cssText = "position:fixed;left:12px;right:12px;bottom:calc(12px + env(safe-area-inset-bottom,0px));z-index:99998;background:#F5B800;color:#25221A;border-radius:14px;padding:12px 14px;display:flex;align-items:center;gap:10px;font:600 14px system-ui,-apple-system,sans-serif;box-shadow:0 6px 18px rgba(0,0,0,.25);";
      var span = document.createElement("span"); span.style.flex = "1"; span.textContent = text; bar.appendChild(span);
      if (withButton) {
        var yes = document.createElement("button"); yes.type = "button"; yes.textContent = "Install";
        yes.style.cssText = "border:none;background:#25221A;color:#fff;border-radius:10px;padding:9px 14px;font-weight:700;cursor:pointer;";
        yes.onclick = function () {
          if (!deferredPrompt) return;
          deferredPrompt.prompt();
          deferredPrompt.userChoice.then(function () { deferredPrompt = null; bar.remove(); });
        };
        bar.appendChild(yes);
      }
      var no = document.createElement("button"); no.type = "button"; no.textContent = dismissLabel || "Not now";
      no.style.cssText = "border:none;background:transparent;color:#25221A;font-weight:600;cursor:pointer;padding:9px 4px;";
      no.onclick = function () { try { localStorage.setItem("yg_install_dismissed", "1"); } catch (e) {} bar.remove(); };
      bar.appendChild(no);
      document.body.appendChild(bar);
    }

    window.addEventListener("beforeinstallprompt", function (e) {
      e.preventDefault();
      deferredPrompt = e;
      if (document.body) showBanner("Install YellowGo Ride on your phone", true);
      else document.addEventListener("DOMContentLoaded", function () { showBanner("Install YellowGo Ride on your phone", true); });
    });

    if (isIos) {
      document.addEventListener("DOMContentLoaded", function () {
        showBanner("iPhone: in Safari tap the Share icon (square with arrow), then Add to Home Screen", false, "Got it");
      });
    }
  } catch (err) { /* installing must never break the app */ }
})();

// =========================================================
// Sentry error monitoring (errors only: no session replay, no tracing)
// The loader key below is public and safe to commit.
// =========================================================
(function () {
  try {
    window.sentryOnLoad = function () {
      Sentry.init({
        tracesSampleRate: 0,
        replaysSessionSampleRate: 0,
        replaysOnErrorSampleRate: 0,
        sendDefaultPii: false
      });
    };
    var s = document.createElement("script");
    s.src = "https://js.sentry-cdn.com/57f729d91646a69f572e59d5e3bdd207.min.js";
    s.crossOrigin = "anonymous";
    s.async = true;
    document.head.appendChild(s);
  } catch (e) { /* monitoring must never break the app */ }
})();

// =========================================================
// YellowRide — supabase-config.js (v2)
// Core Supabase client + auth/session helpers
// Load this BEFORE any page-specific script.
// =========================================================
// AUTH MODEL:
//   Drivers ("Servers")   -> sign up & log in with a REAL email + password.
//                             (No OTP cost — Supabase's built-in "Confirm email"
//                              setting is turned OFF, so no email is ever sent.)
//   Passengers ("Clients")-> sign up & log in with PHONE NUMBER + password.
//                             Internally uses a hidden synthetic email
//                             (e.g. "0244000000@yellowride.local") since
//                             Supabase Auth needs an email-shaped identifier —
//                             the passenger never sees or types this.
//   Both paths require ZERO SMS/email spend.
// =========================================================

// --- Supabase Project Credentials ---
const SUPABASE_URL = "https://ygdydzwhtcfuoedyxvjb.supabase.co";
const SUPABASE_ANON_KEY = "sb_publishable_1OJYpFSbWz_YsfM1GkWo7Q_-48YPiHS";

// Requires the Supabase JS library loaded via CDN in your HTML:
// <script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2"></script>
const supabaseClient = window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);

// One standard phone format: 0XXXXXXXXX (accepts 024..., 23324..., +23324...).
// This matches normalize_phone() in the database.
function normalizePhone(phoneNumber) {
  const d = String(phoneNumber || '').replace(/\D/g, '');
  if (/^233\d{9}$/.test(d)) return '0' + d.slice(3);
  if (/^0\d{9}$/.test(d)) return d;
  if (/^\d{9}$/.test(d)) return '0' + d;
  return d;
}

function phoneToSyntheticEmail(phoneNumber) {
  return `${normalizePhone(phoneNumber)}@yellowride.local`;
}

// Asks the server (BEFORE creating a login) whether the phone number or email is already used.
async function checkSignupAvailable(phoneNumber, email) {
  const { data, error } = await supabaseClient.rpc('check_signup_available', {
    p_phone: phoneNumber, p_email: email || null,
  });
  if (error) return { phone_taken: false, email_taken: false }; // the database still blocks duplicates
  return data;
}

function friendlyAuthError(error) {
  const msg = error.message.toLowerCase();
  if (msg.includes('rate limit')) {
    return "Something went wrong while creating your account. Please try again later.";
  }
  if (msg.includes('already registered')) {
    return "An account already exists with these details. Try logging in instead.";
  }
  if (msg.includes('database error saving new user')) {
    return "We couldn't create your account. This phone number or email may already be registered, or a detail is missing. Please check and try again.";
  }
  if (msg.includes('invalid login credentials')) {
    return "Incorrect login details. Please check and try again.";
  }
  return error.message;
}

// =========================================================
// DRIVER ("SERVER") AUTH — real email + password
// =========================================================

/**
 * Sign up a new driver ("server"). Requires a real email — no OTP needed
 * since email confirmation is disabled in Supabase Auth settings.
 * @param {Object} params
 * @param {string} params.fullName
 * @param {string} params.email
 * @param {string} params.phoneNumber
 * @param {string} params.password
 * @param {string} params.vehiclePlateNumber
 */
async function signUpDriver({ fullName, email, phoneNumber, password, vehiclePlateNumber }) {
  const phone = normalizePhone(phoneNumber);
  const avail = await checkSignupAvailable(phone, email);
  if (avail.phone_taken) return { success: false, error: "This phone number is already registered. Try logging in instead." };
  if (avail.email_taken) return { success: false, error: "This email is already registered. Try logging in instead." };

  // The server creates the profile and driver record and decides the role. Nothing else to insert here.
  const { data: authData, error: authError } = await supabaseClient.auth.signUp({
    email, password,
    options: { data: { role: "driver", full_name: fullName, phone_number: phone, vehicle_plate_number: vehiclePlateNumber } },
  });
  if (authError) return { success: false, error: friendlyAuthError(authError) };
  if (!authData.user?.id) {
    return { success: false, error: "Something went wrong while creating your account. Please try again later." };
  }
  return { success: true, user: authData.user };
}

/**
 * Log in an existing driver with email + password.
 */
async function loginDriver({ email, password }) {
  const { data, error } = await supabaseClient.auth.signInWithPassword({ email, password });
  if (error) return { success: false, error: friendlyAuthError(error) };

  const profile = await getCurrentProfile();
  return { success: true, user: data.user, profile };
}

// =========================================================
// PASSENGER ("CLIENT") AUTH — phone number + password
// =========================================================

/**
 * Sign up a new passenger ("client"). Uses phone number as the real-world
 * identifier; email is optional and stored for contact purposes only.
 * @param {Object} params
 * @param {string} params.fullName
 * @param {string} params.phoneNumber
 * @param {string} [params.email] - optional, not used for login
 * @param {string} params.password
 */
async function signUpPassenger({ fullName, phoneNumber, email, password }) {
  const phone = normalizePhone(phoneNumber);
  const avail = await checkSignupAvailable(phone, email);
  if (avail.phone_taken) return { success: false, error: "This phone number is already registered. Try logging in instead." };
  if (avail.email_taken) return { success: false, error: "This email is already used by another account. Use a different email or leave it blank." };

  // The server creates the profile and passenger record and decides the role.
  const { data: authData, error: authError } = await supabaseClient.auth.signUp({
    email: phoneToSyntheticEmail(phone), password,
    options: { data: { role: "passenger", full_name: fullName, phone_number: phone, contact_email: email || "" } },
  });
  if (authError) return { success: false, error: friendlyAuthError(authError) };
  if (!authData.user?.id) {
    return { success: false, error: "Something went wrong while creating your account. Please try again later." };
  }
  return { success: true, user: authData.user };
}

/**
 * Log in an existing passenger using their phone number + password.
 */
async function loginPassenger({ phoneNumber, password }) {
  const syntheticEmail = phoneToSyntheticEmail(phoneNumber);
  const { data, error } = await supabaseClient.auth.signInWithPassword({ email: syntheticEmail, password });
  if (error) return { success: false, error: friendlyAuthError(error) };

  const profile = await getCurrentProfile();
  return { success: true, user: data.user, profile };
}

// =========================================================
// SHARED AUTH HELPERS
// =========================================================

async function logoutUser() {
  const { error } = await supabaseClient.auth.signOut();
  return { success: !error, error: error?.message };
}

async function getCurrentProfile() {
  const { data: { user } } = await supabaseClient.auth.getUser();
  if (!user) return null;

  const { data, error } = await supabaseClient.from("profiles").select("*").eq("id", user.id).single();
  if (error) {
    console.error("Failed to load profile:", error.message);
    return null;
  }
  return data;
}

/**
 * Route-guard helper: call at the top of each role-specific page.
 * @param {'passenger'|'driver'|'admin'} requiredRole
 */
async function requireRole(requiredRole) {
  const profile = await getCurrentProfile();

  if (!profile) {
    window.location.href = "login.html";
    return null;
  }
  if (profile.status === "suspended" || profile.status === "banned") {
    await logoutUser();
    window.location.href = "login.html?error=account_suspended";
    return null;
  }
  if (profile.role !== requiredRole) {
    const redirectMap = {
      passenger: "passenger-dashboard.html",
      driver: "driver-dashboard.html",
      admin: "admin-dashboard.html",
    };
    window.location.href = redirectMap[profile.role] || "login.html";
    return null;
  }
  return profile;
}

// =========================================================
// DRIVER DAILY FEE PAYMENTS
// =========================================================

/**
 * Submit today's fee payment claim (driver enters their MoMo transaction reference).
 * Goes to 'pending' until an admin approves it.
 */
async function submitFeePayment(driverId, amount, momoTransactionReference) {
  const { data, error } = await supabaseClient
    .from("driver_fee_payments")
    .upsert({
      driver_id: driverId,
      amount,
      momo_transaction_reference: momoTransactionReference,
      payment_date: new Date().toISOString().slice(0, 10), // today, YYYY-MM-DD
      status: "pending",
      submitted_at: new Date().toISOString(),
    }, { onConflict: "driver_id,payment_date" })
    .select()
    .single();

  if (error) return { success: false, error: error.message };
  return { success: true, payment: data };
}

/**
 * Check whether a driver is cleared to go online today.
 */
async function getFeeStatusToday(driverId) {
  const { data, error } = await supabaseClient
    .from("driver_fee_status_today")
    .select("*")
    .eq("driver_id", driverId)
    .single();

  if (error) return { isClearedToday: false, status: null };
  return { isClearedToday: data.is_cleared_today, status: data.today_payment_status };
}

/**
 * Get a driver's fee payment history.
 */
async function getFeePaymentHistory(driverId, limit = 30) {
  const { data, error } = await supabaseClient
    .from("driver_fee_payments")
    .select("*")
    .eq("driver_id", driverId)
    .order("payment_date", { ascending: false })
    .limit(limit);

  if (error) return [];
  return data;
}

// =========================================================
// REALTIME HELPERS
// =========================================================

function subscribeToRide(rideId, onChange) {
  const channel = supabaseClient
    .channel(`ride-${rideId}`)
    .on("postgres_changes",
      { event: "UPDATE", schema: "public", table: "rides", filter: `id=eq.${rideId}` },
      (payload) => onChange(payload.new)
    )
    .subscribe();
  return () => supabaseClient.removeChannel(channel);
}

function subscribeToDriverLocation(driverId, onLocationChange) {
  const channel = supabaseClient
    .channel(`driver-location-${driverId}`)
    .on("postgres_changes",
      { event: "UPDATE", schema: "public", table: "drivers", filter: `id=eq.${driverId}` },
      (payload) => {
        const { current_lat, current_lng } = payload.new;
        if (current_lat && current_lng) onLocationChange(current_lat, current_lng);
      }
    )
    .subscribe();
  return () => supabaseClient.removeChannel(channel);
}

async function updateDriverLocation(driverId, lat, lng) {
  const { error } = await supabaseClient.from("drivers").update({ current_lat: lat, current_lng: lng }).eq("id", driverId);
  return { success: !error, error: error?.message };
}

// =========================================================
// STORAGE HELPERS
// =========================================================

async function uploadAvatar(userId, file) {
  const filePath = `${userId}/${Date.now()}_${file.name}`;
  const { error } = await supabaseClient.storage.from("avatars").upload(filePath, file, { upsert: true });
  if (error) return { success: false, error: error.message };

  const { data } = supabaseClient.storage.from("avatars").getPublicUrl(filePath);
  await supabaseClient.from("profiles").update({ avatar_url: data.publicUrl }).eq("id", userId);
  return { success: true, url: data.publicUrl };
}

/**
 * Upload a driver document (license, national ID, selfie-with-ID, etc). Bucket: "driver-documents" (private)
 */
async function uploadDriverDocument(driverId, file, documentType) {
  const filePath = `${driverId}/${documentType}_${Date.now()}_${file.name}`;
  const { error: uploadError } = await supabaseClient.storage.from("driver-documents").upload(filePath, file, { upsert: true });
  if (uploadError) return { success: false, error: uploadError.message };

  const { error: insertError } = await supabaseClient.from("driver_documents").insert({
    driver_id: driverId, document_type: documentType, file_url: filePath, status: "pending",
  });
  if (insertError) return { success: false, error: insertError.message };
  return { success: true, path: filePath };
}

// =========================================================
// Export onto window for page scripts
// =========================================================
window.YellowRide = {
  supabaseClient,
  // driver auth
  normalizePhone,
  checkSignupAvailable,
  signUpDriver,
  loginDriver,
  // passenger auth
  signUpPassenger,
  loginPassenger,
  // shared
  logoutUser,
  getCurrentProfile,
  requireRole,
  // fee payments
  submitFeePayment,
  getFeeStatusToday,
  getFeePaymentHistory,
  // realtime
  subscribeToRide,
  subscribeToDriverLocation,
  updateDriverLocation,
  // storage
  uploadAvatar,
  uploadDriverDocument,
};
