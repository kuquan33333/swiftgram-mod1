// Swiftgram Muse — Facebook relay (Cloudflare Worker)
// Bí mật CHỈ ở env/secret của Worker, không ghi trong code:
//   FB_APP_ID, FB_APP_SECRET, FB_VERIFY_TOKEN,
//   APNS_TEAM_ID, APNS_KEY_ID, APNS_KEY_P8 (nội dung .p8),
//   RELAY_API_KEY (BẮT BUỘC >=32 ký tự, app gửi header X-Relay-Key; thiếu là fail-closed)
// Bindings: KV EVENTS (hàng đợi sự kiện + dedupe), KV DEVICES (thiết bị APNs)

const MAX_BODY = 256 * 1024;
const EVENT_TTL = 7 * 24 * 3600;
const DEDUPE_TTL = 3 * 24 * 3600;

// ---------- Tiện ích thuần (test được) ----------

export function timingSafeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function hmacSHA256Hex(secret, bodyText) {
  const key = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(bodyText));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function verifySignature(bodyText, headerValue, appSecret) {
  if (!headerValue || !appSecret) return false;
  const provided = headerValue.trim().toLowerCase();
  if (!provided.startsWith("sha256=")) return false;
  const hex = provided.slice(7);
  if (!/^[0-9a-f]{64}$/.test(hex)) return false;
  return timingSafeEqual(hex, await hmacSHA256Hex(appSecret, bodyText));
}

export function verifyChallenge(params, expectedToken) {
  const mode = params.get("hub.mode");
  const token = params.get("hub.verify_token");
  const challenge = params.get("hub.challenge");
  if (mode !== "subscribe" || !challenge || !expectedToken) return null;
  return timingSafeEqual(token || "", expectedToken) ? challenge : null;
}

const sid = (v) => (typeof v === "string" && v ? v : typeof v === "number" ? String(v) : null);

// Bóc payload Messenger thành sự kiện gọn, khớp SGFBWebhookEvent phía app.

// Callback OAuth: Meta chuyển hướng trình duyệt về relay (redirect_uri https
// đã khai trong Meta App), relay chuyển tiếp code/state về app qua custom
// scheme để ASWebAuthenticationSession bắt được. Chỉ chuyển các trường OAuth
// đã biết, không phản chiếu query tuỳ ý (tránh open-redirect/XSS qua scheme).
export const APP_CALLBACK_SCHEME = "swiftgram-business";
export function oauthCallbackRedirect(params) {
  const target = new URL(`${APP_CALLBACK_SCHEME}://facebook-oauth`);
  for (const name of ["code", "state", "error", "error_reason", "error_description"]) {
    const value = params.get(name);
    if (value) target.searchParams.set(name, value.slice(0, 1024));
  }
  return target.toString();
}

export function parseEvents(payload) {
  if (!payload || payload.object !== "page" || !Array.isArray(payload.entry)) return [];
  const events = [];
  for (const entry of payload.entry) {
    const pageID = sid(entry.id);
    if (!pageID) continue;
    for (const m of entry.messaging || []) {
      const senderID = sid(m.sender?.id);
      if (!senderID) continue;
      const ts = typeof m.timestamp === "number" ? m.timestamp : Date.now();
      if (m.message?.mid) {
        const isEcho = !!m.message.is_echo;
        let text = m.message.text || "";
        if (!text && m.message.attachments?.length) text = `[${m.message.attachments[0].type || "file"}]`;
        events.push({
          page_id: pageID,
          sender_psid: isEcho ? (sid(m.recipient?.id) || senderID) : senderID,
          message_id: sid(m.message.mid),
          text: String(text).slice(0, 500),
          timestamp_ms: ts,
          kind: "message",
          is_from_page: senderID === pageID || isEcho,
        });
      } else if (m.postback) {
        const payloadStr = m.postback.payload || "";
        events.push({
          page_id: pageID,
          sender_psid: senderID,
          message_id: sid(m.postback.mid) || `postback-${senderID}-${ts}-${payloadStr}`,
          text: String(m.postback.title || payloadStr).slice(0, 500),
          timestamp_ms: ts,
          kind: "postback",
          is_from_page: senderID === pageID,
        });
      }
    }
    for (const change of entry.changes || []) {
      const v = change.value || {};
      if (change.field !== "feed" || v.item !== "comment" || v.verb !== "add") continue;
      const commentID = sid(v.comment_id);
      const senderID = sid(v.from?.id) || sid(v.sender_id);
      if (!commentID || !senderID) continue;
      const rawTs = typeof v.created_time === "number" ? v.created_time : Date.now() / 1000;
      events.push({
        page_id: pageID,
        sender_psid: senderID,
        sender_name: v.from?.name || "",
        message_id: commentID,
        comment_id: commentID,
        text: String(v.message || "").slice(0, 500),
        timestamp_ms: rawTs > 1e10 ? rawTs : rawTs * 1000,
        kind: "comment",
        is_from_page: senderID === pageID,
      });
    }
  }
  return events;
}

export const dedupeKey = (e) => `dedupe:${e.page_id}:${e.message_id}`;
export const eventKey = (e, now = Date.now()) =>
  `event:${e.page_id}:${String(now).padStart(13, "0")}:${e.message_id}`;

// Giới hạn tần suất cửa sổ cố định, lưu KV (đủ cho relay nhỏ; chặt hơn dùng Durable Object).
export async function rateLimited(kv, bucket, limit, windowSeconds, now = Date.now()) {
  if (!kv) return false;
  const window = Math.floor(now / 1000 / windowSeconds);
  const key = `rate:${bucket}:${window}`;
  const count = parseInt((await kv.get(key)) || "0", 10);
  if (count >= limit) return true;
  await kv.put(key, String(count + 1), { expirationTtl: windowSeconds + 5 });
  return false;
}

export function apnsPayload(event) {
  return {
    aps: {
      alert: {
        title: event.kind === "comment" ? "Bình luận mới trên Fanpage" : "Tin nhắn Fanpage mới",
        body: (event.text || "").slice(0, 120) || "Khách vừa liên hệ",
      },
      sound: "default",
      "mutable-content": 1,
    },
    sg_type: "facebook_message",
    page_id: event.page_id,
    sender_psid: event.sender_psid,
    message_id: event.message_id,
    kind: event.kind,
  };
}

// ---------- APNs (ES256 JWT từ .p8 trong env) ----------

function b64url(bytes) {
  let bin = "";
  for (const b of new Uint8Array(bytes)) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function apnsJWT(env) {
  const pem = (env.APNS_KEY_P8 || "").replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  if (!pem || !env.APNS_TEAM_ID || !env.APNS_KEY_ID) return null;
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const header = b64url(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID })));
  const claims = b64url(new TextEncoder().encode(
    JSON.stringify({ iss: env.APNS_TEAM_ID, iat: Math.floor(Date.now() / 1000) })));
  const unsigned = `${header}.${claims}`;
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${b64url(sig)}`;
}

async function sendAPNs(env, device, event) {
  const jwt = await apnsJWT(env);
  if (!jwt || !device.device_token || !device.bundle_id) return { skipped: true };
  const host = device.environment === "sandbox"
    ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
  const res = await fetch(`${host}/3/device/${device.device_token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${jwt}`,
      "apns-topic": device.bundle_id,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    },
    body: JSON.stringify(apnsPayload(event)),
  });
  // 410 = token chết: caller xoá thiết bị.
  return { status: res.status, dead: res.status === 410 };
}

// ---------- HTTP ----------

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), { status, headers: { "content-type": "application/json" } });

export function relayAuthError(request, env) {
  if (typeof env.RELAY_API_KEY !== "string" || env.RELAY_API_KEY.length < 32) {
    return json({ error: "relay-not-configured" }, 503);
  }
  return timingSafeEqual(request.headers.get("x-relay-key") || "", env.RELAY_API_KEY)
    ? null : json({ error: "unauthorized" }, 401);
}
export const isValidPageID = (v) => typeof v === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(v);
export function deviceCanReceivePush(device, event) {
  return Array.isArray(device?.page_ids) && device.page_ids.includes(event.page_id);
}

async function readBody(request) {
  const text = await request.text();
  if (text.length > MAX_BODY) throw new Error("body-too-large");
  return text;
}

async function handleWebhookPost(request, env, ctx) {
  const body = await readBody(request);
  const ok = await verifySignature(body, request.headers.get("x-hub-signature-256"), env.FB_APP_SECRET);
  if (!ok) return json({ error: "bad-signature" }, 403);
  if (await rateLimited(env.EVENTS, "webhook", 600, 60)) return json({ error: "rate-limited" }, 429);

  let payload;
  try { payload = JSON.parse(body); } catch { return json({ error: "bad-json" }, 400); }
  const events = parseEvents(payload).filter((e) => !e.is_from_page);

  let queued = 0;
  for (const event of events) {
    if (env.EVENTS) {
      if (await env.EVENTS.get(dedupeKey(event))) continue;
      await env.EVENTS.put(dedupeKey(event), "1", { expirationTtl: DEDUPE_TTL });
      await env.EVENTS.put(eventKey(event), JSON.stringify(event), { expirationTtl: EVENT_TTL });
    }
    queued++;
    ctx.waitUntil(pushToDevices(env, event));
  }
  // Meta cần 200 nhanh; xử lý nặng đã đưa vào waitUntil.
  return json({ ok: true, queued });
}

async function pushToDevices(env, event) {
  if (!env.DEVICES) return;
  const list = await env.DEVICES.list({ prefix: "device:" });
  for (const { name } of list.keys) {
    const raw = await env.DEVICES.get(name);
    if (!raw) continue;
    const device = JSON.parse(raw);
    if (!deviceCanReceivePush(device, event)) continue;
    try {
      const result = await sendAPNs(env, device, event);
      if (result.dead) await env.DEVICES.delete(name);
    } catch { /* push lỗi không làm hỏng webhook */ }
  }
}

async function handleOAuthExchange(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  if (!env.FB_APP_ID || !env.FB_APP_SECRET) return json({ error: "relay-not-configured" }, 500);
  if (await rateLimited(env.EVENTS, "oauth", 30, 60)) return json({ error: "rate-limited" }, 429);
  const { code, redirect_uri } = JSON.parse(await readBody(request) || "{}");
  if (!code || !redirect_uri) return json({ error: "missing-code" }, 400);

  const version = env.FB_GRAPH_VERSION || "v21.0";
  const tokenURL = new URL(`https://graph.facebook.com/${version}/oauth/access_token`);
  tokenURL.searchParams.set("client_id", env.FB_APP_ID);
  tokenURL.searchParams.set("client_secret", env.FB_APP_SECRET);
  tokenURL.searchParams.set("redirect_uri", redirect_uri);
  tokenURL.searchParams.set("code", code);
  const res = await fetch(tokenURL);
  const data = await res.json().catch(() => ({}));
  if (!res.ok || !data.access_token) {
    return json({ error: { message: data.error?.message || "oauth-exchange-failed" } }, 400);
  }
  // Đổi tiếp long-lived token (60 ngày) nếu được; lỗi thì giữ token ngắn.
  try {
    const longURL = new URL(`https://graph.facebook.com/${version}/oauth/access_token`);
    longURL.searchParams.set("grant_type", "fb_exchange_token");
    longURL.searchParams.set("client_id", env.FB_APP_ID);
    longURL.searchParams.set("client_secret", env.FB_APP_SECRET);
    longURL.searchParams.set("fb_exchange_token", data.access_token);
    const longRes = await fetch(longURL);
    const longData = await longRes.json().catch(() => ({}));
    if (longRes.ok && longData.access_token) {
      return json({ access_token: longData.access_token, expires_in: longData.expires_in || null });
    }
  } catch { /* giữ token ngắn */ }
  return json({ access_token: data.access_token, expires_in: data.expires_in || null });
}

async function handleDeviceRegister(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  const body = JSON.parse(await readBody(request) || "{}");
  const token = String(body.device_token || "").toLowerCase();
  if (!/^[0-9a-f]{32,200}$/.test(token) || !body.bundle_id) {
    return json({ error: "bad-device" }, 400);
  }
  const device = {
    platform: "ios",
    device_token: token,
    bundle_id: String(body.bundle_id).slice(0, 200),
    environment: body.environment === "sandbox" ? "sandbox" : "production",
    page_ids: Array.isArray(body.page_ids)
      ? [...new Set(body.page_ids.map(String).filter(isValidPageID))].slice(0, 50) : [],
    app_version: String(body.app_version || "").slice(0, 50),
    updated_at: new Date().toISOString(),
  };
  if (env.DEVICES) await env.DEVICES.put(`device:${token}`, JSON.stringify(device));
  return json({ ok: true });
}

async function handleEventsPoll(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  const url = new URL(request.url);
  const pageID = url.searchParams.get("page_id") || "";
  if (!isValidPageID(pageID)) return json({ error: "page-id-required" }, 400);
  const prefix = `event:${pageID}:`;
  if (!env.EVENTS) return json({ events: [] });
  const list = await env.EVENTS.list({ prefix, limit: 100 });
  const events = [];
  for (const { name } of list.keys) {
    const raw = await env.EVENTS.get(name);
    if (raw) events.push({ key: name, ...JSON.parse(raw) });
  }
  events.sort((a, b) => a.timestamp_ms - b.timestamp_ms);
  return json({ events });
}

async function handleEventsAck(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  const { page_id: pageID, keys } = JSON.parse(await readBody(request) || "{}");
  if (!isValidPageID(pageID) || !Array.isArray(keys)) {
    return json({ error: "page-id-required" }, 400);
  }
  const prefix = `event:${pageID}:`;
  const scoped = keys.slice(0, 100);
  if (scoped.some((key) => typeof key !== "string" || !key.startsWith(prefix))) {
    return json({ error: "event-key-out-of-scope" }, 400);
  }
  let deleted = 0;
  for (const key of scoped) {
    if (env.EVENTS) { await env.EVENTS.delete(key); deleted++; }
  }
  return json({ ok: true, deleted });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/health") return json({ ok: true, service: "swiftgram-relay" });
      if (url.pathname === "/facebook/webhook" && request.method === "GET") {
        const challenge = verifyChallenge(url.searchParams, env.FB_VERIFY_TOKEN);
        return challenge
          ? new Response(challenge, { status: 200 })
          : json({ error: "bad-verify-token" }, 403);
      }
      if (url.pathname === "/facebook/webhook" && request.method === "POST") {
        return await handleWebhookPost(request, env, ctx);
      }
      if (url.pathname === "/facebook/oauth/callback" && request.method === "GET") {
        return Response.redirect(oauthCallbackRedirect(url.searchParams), 302);
      }
      if (url.pathname === "/facebook/oauth/exchange" && request.method === "POST") {
        return await handleOAuthExchange(request, env);
      }
      if (url.pathname === "/devices/register" && request.method === "POST") {
        return await handleDeviceRegister(request, env);
      }
      if (url.pathname === "/events" && request.method === "GET") {
        return await handleEventsPoll(request, env);
      }
      if (url.pathname === "/events/ack" && request.method === "POST") {
        return await handleEventsAck(request, env);
      }
      return json({ error: "not-found" }, 404);
    } catch (error) {
      return json({ error: String(error?.message || "internal").slice(0, 200) }, 500);
    }
  },
};
