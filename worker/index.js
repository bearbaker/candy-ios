// candy-voice: relays Candy's Hinglish speech (Sarvam) without putting the Sarvam key in the app.
//
// POST /v1/session   {deviceToken, install}  -> {token, expires, limits}
//   The phone proves it's a genuine iPhone running Candy (Apple DeviceCheck) and gets a 24-hour pass.
// GET  /v1/stt?...   WebSocket -> Sarvam realtime speech-to-text   (Authorization: Bearer <token>)
// GET  /v1/tts?...   WebSocket -> Sarvam Bulbul text-to-speech     (Authorization: Bearer <token>)
//
// Secrets (Settings -> Variables and Secrets): SARVAM_KEY, DEVICECHECK_KEY (.p8 text),
// DEVICECHECK_KEY_ID, SESSION_SECRET. Binding: DB (D1). Limits are plain variables, see LIMITS.

const LIMITS = {
  sttSeconds: 900, // per phone per day (15 min of listening)
  ttsChars: 20000, // per phone per day
  dailyBudgetInr: 300, // all users together
  sessionsPerIp: 30, // passes handed out per IP per day
};
const INR_PER_STT_SECOND = 30 / 3600; // ~₹30 per hour of audio
const INR_PER_TTS_CHAR = 1 / 1000; // ~₹1 per 1,000 characters (Bulbul v4 Flash)
const SESSION_HOURS = 24;
const QUOTA_CLOSE = 4429; // WebSocket close code: today's free voice is used up

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/v1/session" && request.method === "POST") return await session(request, env);
      if (url.pathname === "/v1/stt") return await relay(request, env, ctx, "stt", url);
      if (url.pathname === "/v1/tts") return await relay(request, env, ctx, "tts", url);
      if (url.pathname === "/") return json({ ok: true, service: "candy-voice" });
      return json({ error: "not_found" }, 404);
    } catch (error) {
      console.error(error && error.stack ? error.stack : String(error));
      return json({ error: "server_error" }, 500);
    }
  },
};

function limits(env) {
  return {
    sttSeconds: Number(env.STT_SECONDS_PER_DAY || LIMITS.sttSeconds),
    ttsChars: Number(env.TTS_CHARS_PER_DAY || LIMITS.ttsChars),
    dailyBudgetInr: Number(env.DAILY_BUDGET_INR || LIMITS.dailyBudgetInr),
    sessionsPerIp: Number(env.SESSIONS_PER_IP || LIMITS.sessionsPerIp),
  };
}

// MARK: Sessions

async function session(request, env) {
  const body = await request.json().catch(() => null);
  const install = typeof body?.install === "string" ? body.install : "";
  const deviceToken = typeof body?.deviceToken === "string" ? body.deviceToken : "";
  if (!/^[A-Za-z0-9-]{16,64}$/.test(install) || deviceToken.length < 20 || deviceToken.length > 8000) {
    return json({ error: "bad_request" }, 400);
  }
  await ensureSchema(env);
  const limit = limits(env);
  const today = day();
  await cleanup(env, today);
  // Only a one-way hash of the IP (salted with the day) is kept, for the per-IP limit.
  const ip = await sha256(`${request.headers.get("CF-Connecting-IP") || "unknown"}|${today}|${env.SESSION_SECRET}`);
  const row = await env.DB.prepare(
    "INSERT INTO sessions (ip, day, count) VALUES (?1, ?2, 1) ON CONFLICT(ip, day) DO UPDATE SET count = count + 1 RETURNING count"
  ).bind(ip, today).first();
  if ((row?.count ?? 0) > limit.sessionsPerIp) return json({ error: "too_many_sessions" }, 429);

  if (!(await deviceIsGenuine(env, deviceToken))) return json({ error: "device_not_verified" }, 403);

  const expires = Math.floor(Date.now() / 1000) + SESSION_HOURS * 3600;
  const token = await signSession(env, install, expires);
  const used = await usage(env, install, today);
  return json({
    token,
    expires,
    limits: {
      sttSecondsLeft: Math.max(0, limit.sttSeconds - used.stt),
      ttsCharsLeft: Math.max(0, limit.ttsChars - used.tts),
    },
  });
}

async function signSession(env, install, expires) {
  const payload = `v1.${install}.${expires}`;
  return `${payload}.${await hmac(env.SESSION_SECRET, payload)}`;
}

async function verifySession(env, header) {
  const token = (header || "").replace(/^Bearer\s+/i, "");
  const parts = token.split(".");
  if (parts.length !== 4 || parts[0] !== "v1") return null;
  const [, install, expires, signature] = parts;
  if (Number(expires) < Date.now() / 1000) return null;
  const expected = await hmac(env.SESSION_SECRET, `v1.${install}.${expires}`);
  if (!timingSafeEqual(expected, signature)) return null;
  return install;
}

// MARK: Apple DeviceCheck

async function deviceIsGenuine(env, deviceToken) {
  const jwt = await appleJWT(env);
  const payload = JSON.stringify({
    device_token: deviceToken,
    transaction_id: crypto.randomUUID(),
    timestamp: Date.now(),
  });
  // TestFlight and App Store builds use production; builds from Xcode use the development endpoint.
  for (const host of ["api.devicecheck.apple.com", "api.development.devicecheck.apple.com"]) {
    const response = await fetch(`https://${host}/v1/validate_device_token`, {
      method: "POST",
      headers: { Authorization: `Bearer ${jwt}`, "Content-Type": "application/json" },
      body: payload,
    });
    if (response.status === 200) return true;
    if (response.status === 401) {
      console.error("DeviceCheck rejected our key: check DEVICECHECK_KEY, DEVICECHECK_KEY_ID and TEAM_ID");
      return false;
    }
  }
  return false;
}

let cachedJWT = null;
async function appleJWT(env) {
  const now = Math.floor(Date.now() / 1000);
  if (cachedJWT && cachedJWT.iat > now - 1800) return cachedJWT.value;
  const header = b64url(JSON.stringify({ alg: "ES256", kid: env.DEVICECHECK_KEY_ID }));
  const claims = b64url(JSON.stringify({ iss: env.TEAM_ID || "QLKLMZHH2G", iat: now }));
  const pem = String(env.DEVICECHECK_KEY || "").replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"]
  );
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(`${header}.${claims}`)
  );
  const value = `${header}.${claims}.${b64url(new Uint8Array(signature))}`;
  cachedJWT = { value, iat: now };
  return value;
}

// MARK: Relay

async function relay(request, env, ctx, kind, url) {
  if ((request.headers.get("Upgrade") || "").toLowerCase() !== "websocket") return json({ error: "expected_websocket" }, 426);
  const install = await verifySession(env, request.headers.get("Authorization"));
  if (!install) return json({ error: "session_expired" }, 401);

  await ensureSchema(env);
  const limit = limits(env);
  const today = day();
  const used = await usage(env, install, today);
  const spent = await spentToday(env, today);
  const sttLeft = limit.sttSeconds - used.stt;
  const ttsLeft = limit.ttsChars - used.tts;
  if (spent >= limit.dailyBudgetInr || (kind === "stt" ? sttLeft <= 0 : ttsLeft <= 0)) {
    return json({ error: "quota" }, 429);
  }

  const upstreamURL = new URL(kind === "stt" ? "https://api.sarvam.ai/speech-to-text-realtime/ws" : "https://api.sarvam.ai/text-to-speech/ws");
  upstreamURL.search = url.search;
  const upstreamResponse = await fetch(upstreamURL.toString(), {
    headers: { Upgrade: "websocket", "api-subscription-key": env.SARVAM_KEY },
  });
  const upstream = upstreamResponse.webSocket;
  if (!upstream) {
    console.error(`Sarvam refused the ${kind} socket: ${upstreamResponse.status}`);
    return json({ error: "upstream", status: upstreamResponse.status }, upstreamResponse.status === 429 ? 503 : 502);
  }
  upstream.accept();

  const [client, server] = Object.values(new WebSocketPair());
  server.accept();

  const started = Date.now();
  let chars = 0;
  let closed = false;
  let recorded = false;
  const record = () => {
    if (recorded) return;
    recorded = true;
    const seconds = kind === "stt" ? (Date.now() - started) / 1000 : 0;
    ctx.waitUntil(addUsage(env, install, today, seconds, chars));
  };
  const closeBoth = (code, reason) => {
    if (closed) return;
    closed = true;
    record();
    try { server.close(code, reason); } catch {}
    try { upstream.close(code === QUOTA_CLOSE ? 1000 : code, reason); } catch {}
  };

  // Listening time is limited by a timer; voice by the characters sent.
  const timer = kind === "stt" ? setTimeout(() => closeBoth(QUOTA_CLOSE, "quota"), Math.max(1, sttLeft) * 1000) : null;

  server.addEventListener("message", (event) => {
    if (kind === "tts" && typeof event.data === "string" && event.data.includes('"text"')) {
      try {
        const message = JSON.parse(event.data);
        if (message?.type === "text") {
          chars += String(message?.data?.text || "").length;
          if (chars > ttsLeft) return closeBoth(QUOTA_CLOSE, "quota");
        }
      } catch {}
    }
    try { upstream.send(event.data); } catch { closeBoth(1011, "upstream"); }
  });
  upstream.addEventListener("message", (event) => {
    try { server.send(event.data); } catch { closeBoth(1011, "client"); }
  });
  server.addEventListener("close", (event) => { if (timer) clearTimeout(timer); closeBoth(event.code === 1005 ? 1000 : event.code, event.reason); });
  upstream.addEventListener("close", (event) => { if (timer) clearTimeout(timer); closeBoth(event.code === 1005 ? 1000 : event.code, event.reason); });
  server.addEventListener("error", () => closeBoth(1011, "client"));
  upstream.addEventListener("error", () => closeBoth(1011, "upstream"));

  return new Response(null, { status: 101, webSocket: client });
}

// MARK: Usage (D1)

let schemaReady = false;
async function ensureSchema(env) {
  if (schemaReady) return;
  await env.DB.batch([
    env.DB.prepare("CREATE TABLE IF NOT EXISTS usage (install TEXT NOT NULL, day TEXT NOT NULL, stt_seconds REAL NOT NULL DEFAULT 0, tts_chars INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (install, day))"),
    env.DB.prepare("CREATE TABLE IF NOT EXISTS sessions (ip TEXT NOT NULL, day TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (ip, day))"),
  ]);
  schemaReady = true;
}

// Usage counts are kept 30 days, IP hashes 2 days.
let lastCleanup = "";
async function cleanup(env, today) {
  if (lastCleanup === today) return;
  lastCleanup = today;
  const daysAgo = (n) => new Date(Date.parse(today) - n * 86400 * 1000).toISOString().slice(0, 10);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM usage WHERE day < ?1").bind(daysAgo(30)),
    env.DB.prepare("DELETE FROM sessions WHERE day < ?1").bind(daysAgo(2)),
  ]);
}

async function usage(env, install, today) {
  const row = await env.DB.prepare("SELECT stt_seconds AS stt, tts_chars AS tts FROM usage WHERE install = ?1 AND day = ?2").bind(install, today).first();
  return { stt: row?.stt ?? 0, tts: row?.tts ?? 0 };
}

async function spentToday(env, today) {
  const row = await env.DB.prepare("SELECT COALESCE(SUM(stt_seconds), 0) AS stt, COALESCE(SUM(tts_chars), 0) AS tts FROM usage WHERE day = ?1").bind(today).first();
  return (row?.stt ?? 0) * INR_PER_STT_SECOND + (row?.tts ?? 0) * INR_PER_TTS_CHAR;
}

async function addUsage(env, install, today, seconds, chars) {
  if (seconds <= 0 && chars <= 0) return;
  await env.DB.prepare(
    "INSERT INTO usage (install, day, stt_seconds, tts_chars) VALUES (?1, ?2, ?3, ?4) ON CONFLICT(install, day) DO UPDATE SET stt_seconds = stt_seconds + ?3, tts_chars = tts_chars + ?4"
  ).bind(install, today, seconds, chars).run();
}

// MARK: Helpers

function day() {
  // Indian calendar day, so the free minutes reset at midnight IST.
  return new Date(Date.now() + 5.5 * 3600 * 1000).toISOString().slice(0, 10);
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function b64url(input) {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function hmac(secret, text) {
  if (!secret || secret.length < 32) throw new Error("SESSION_SECRET is missing or too short");
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return b64url(new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(text))));
}

async function sha256(text) {
  return b64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))));
}

function timingSafeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
