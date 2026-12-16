// Swiftgram Muse — Facebook relay (Cloudflare Worker)
// Bí mật CHỈ ở env/secret của Worker, không ghi trong code:
//   FB_APP_ID, FB_APP_SECRET, FB_VERIFY_TOKEN,
//   APNS_TEAM_ID, APNS_KEY_ID, APNS_KEY_P8 (nội dung .p8),
//   RELAY_API_KEY (BẮT BUỘC >=32 ký tự, app gửi header X-Relay-Key; thiếu là fail-closed)
// Tuỳ chọn: OAUTH_REDIRECT_URIS (danh sách redirect_uri chính xác, cách nhau
//   dấu phẩy — chỉ khi callback công khai khác host của request exchange;
//   mặc định allowlist suy ra từ chính URL exchange của relay).
// Bindings: KV EVENTS (hàng đợi sự kiện + dedupe), KV DEVICES (thiết bị APNs)
// Thiếu binding KV cần thiết là fail-closed 503, không báo thành công giả.

const MAX_BODY = 256 * 1024;
const EVENT_TTL = 7 * 24 * 3600;
const DEDUPE_TTL = 3 * 24 * 3600;
const POLL_DEFAULT_LIMIT = 100;
const POLL_MAX_LIMIT = 100;
// APNs provider token sống 1 giờ; Apple yêu cầu không cấp mới quá 1 lần/20
// phút. Cache 45 phút: tái dùng trong isolate, vẫn còn biên an toàn 15 phút.
const APNS_JWT_TTL_MS = 45 * 60 * 1000;
// Push chờ thiết bị offline tối đa 24 giờ; quá hạn APNs bỏ push nhưng sự
// kiện vẫn nằm trong hàng đợi KV 7 ngày để app poll.
const APNS_EXPIRATION_SECONDS = 24 * 3600;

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

// Allowlist redirect_uri cho /facebook/oauth/exchange: app dựng redirect_uri
// = <relay base>/facebook/oauth/callback (SGFanpageRelayConfig.redirectURI)
// và gọi exchange tại <relay base>/facebook/oauth/exchange, nên callback hợp
// lệ suy ra trực tiếp từ URL request exchange (đúng cả khi relay base có
// tiền tố đường dẫn). Không nhận redirect_uri tuỳ ý từ client: code OAuth
// chỉ được đổi với đúng callback của relay này. Trường hợp callback công
// khai khác host request (custom domain đứng trước workers.dev...) khai thêm
// OAUTH_REDIRECT_URIS — vẫn chỉ nhận khớp chính xác từng chuỗi đã khai.
export function expectedOAuthRedirectURI(requestURL) {
  const url = new URL(requestURL);
  if (!url.pathname.endsWith("/facebook/oauth/exchange")) return null;
  url.pathname = url.pathname.slice(0, -"/exchange".length) + "/callback";
  url.search = "";
  url.hash = "";
  return url.toString();
}

function isWellFormedCallbackURI(value) {
  try {
    const url = new URL(value);
    return url.protocol === "https:" && !url.username && !url.password &&
      !url.search && !url.hash && url.pathname.endsWith("/facebook/oauth/callback");
  } catch { return false; }
}

export function isAllowedOAuthRedirectURI(redirectURI, requestURL, env) {
  if (typeof redirectURI !== "string" || !isWellFormedCallbackURI(redirectURI)) return false;
  if (redirectURI === expectedOAuthRedirectURI(requestURL)) return true;
  const extra = typeof env?.OAUTH_REDIRECT_URIS === "string"
    ? env.OAUTH_REDIRECT_URIS.split(/[,\s]+/).filter(Boolean) : [];
  return extra.some((entry) => isWellFormedCallbackURI(entry) && entry === redirectURI);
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
        // Media đến: giữ type + payload.url để app hiện thumbnail/
        // nhãn/link. Chỉ URL https có host, không user/pass, trần
        // độ dài/số lượng; app kiểm tra lại lần nữa phía Swift.
        const attachments = (Array.isArray(m.message.attachments)
          ? m.message.attachments.slice(0, 10) : []).map((a) => {
          let url = "";
          const rawURL = typeof a?.payload?.url === "string" ? a.payload.url : "";
          if (rawURL.length <= 4096) {
            try {
              const parsed = new URL(rawURL);
              if (parsed.protocol === "https:" && parsed.hostname.includes(".")
                && !parsed.username && !parsed.password) {
                url = parsed.toString();
              }
            } catch { url = ""; }
          }
          return {
            type: String(a?.type || "file").slice(0, 32),
            url,
            title: String(a?.title || a?.payload?.title || "").slice(0, 200),
          };
        });
        events.push({
          page_id: pageID,
          sender_psid: isEcho ? (sid(m.recipient?.id) || senderID) : senderID,
          message_id: sid(m.message.mid),
          text: String(text).slice(0, 500),
          timestamp_ms: ts,
          kind: "message",
          is_from_page: senderID === pageID || isEcho,
          ...(attachments.length ? { attachments } : {}),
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
      // Gom thông báo cùng một hội thoại trên iOS.
      "thread-id": `fb:${event.page_id}:${event.sender_psid}`.slice(0, 64),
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

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// Cache provider token trong isolate: ký lại mỗi push vừa tốn CPU vừa dễ
// chạm giới hạn cấp token của Apple (429 TooManyProviderTokenUpdates).
// Khoá cache theo fingerprint của team/key/.p8 để xoay key là token cũ bị
// bỏ ngay; promise dùng chung để các push đồng thời chỉ ký một lần.
let apnsJWTCache = null; // { fingerprint, issuedAtMs, promise }
export function _resetAPNsJWTCache() { apnsJWTCache = null; }
function invalidateAPNsJWT(jwt) {
  if (apnsJWTCache?.jwt === jwt) apnsJWTCache = null;
}

async function signAPNsJWT(env, pem, nowMs) {
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const header = b64url(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID })));
  const claims = b64url(new TextEncoder().encode(
    JSON.stringify({ iss: env.APNS_TEAM_ID, iat: Math.floor(nowMs / 1000) })));
  const unsigned = `${header}.${claims}`;
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${b64url(sig)}`;
}

export async function getAPNsJWT(env, nowMs = Date.now()) {
  const pem = (env.APNS_KEY_P8 || "").replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  if (!pem || !env.APNS_TEAM_ID || !env.APNS_KEY_ID) return null;
  const fingerprint = await sha256Hex(`${env.APNS_TEAM_ID}|${env.APNS_KEY_ID}|${pem}`);
  const cached = apnsJWTCache;
  if (cached?.fingerprint === fingerprint &&
      nowMs >= cached.issuedAtMs && nowMs - cached.issuedAtMs < APNS_JWT_TTL_MS) {
    return cached.promise;
  }
  const entry = { fingerprint, issuedAtMs: nowMs, jwt: null, promise: null };
  entry.promise = signAPNsJWT(env, pem, nowMs).then(
    (jwt) => { entry.jwt = jwt; return jwt; },
    (error) => { if (apnsJWTCache === entry) apnsJWTCache = null; throw error; });
  apnsJWTCache = entry;
  return entry.promise;
}

// Token chết hẳn: 410 Unregistered, hoặc 400 với reason thuộc về chính
// device token. 400 khác (BadTopic, PayloadTooLarge...) là lỗi cấu hình/
// payload — không xoá thiết bị, tránh một lỗi config quét sạch danh sách.
const DEAD_TOKEN_REASONS = new Set(["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered"]);
export function isDeadAPNsToken(status, reason) {
  return status === 410 || (status === 400 && DEAD_TOKEN_REASONS.has(reason));
}

// Collapse-id theo hội thoại (Page + khách): push chưa giao của cùng hội
// thoại bị push mới nhất thay thế, thiết bị offline không nhận một chồng
// thông báo cũ. Giới hạn APNs 64 byte nên dùng hash hex đúng 64 ký tự.
export async function apnsCollapseID(event) {
  return sha256Hex(`${event.page_id}:${event.sender_psid}`);
}

export async function sendAPNs(env, device, event, fetchFn = fetch, nowMs = Date.now()) {
  if (!device.device_token || !device.bundle_id) return { skipped: true };
  const host = device.environment === "sandbox"
    ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
  const collapseID = await apnsCollapseID(event);
  const body = JSON.stringify(apnsPayload(event));
  // Token hết hạn phía Apple (lệch đồng hồ/cache cũ): bỏ cache, ký mới,
  // thử lại đúng một lần.
  for (let attempt = 0; attempt < 2; attempt++) {
    const jwt = await getAPNsJWT(env, nowMs);
    if (!jwt) return { skipped: true };
    const res = await fetchFn(`${host}/3/device/${device.device_token}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${jwt}`,
        "apns-topic": device.bundle_id,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "apns-collapse-id": collapseID,
        "apns-expiration": String(Math.floor(nowMs / 1000) + APNS_EXPIRATION_SECONDS),
        "content-type": "application/json",
      },
      body,
    });
    let reason = null;
    if (res.status !== 200) {
      reason = (await res.json().catch(() => ({})))?.reason || null;
    }
    if (attempt === 0 && res.status === 403 && reason === "ExpiredProviderToken") {
      invalidateAPNsJWT(jwt);
      continue;
    }
    return { status: res.status, reason, dead: isDeadAPNsToken(res.status, reason) };
  }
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
// /health chỉ báo boolean đã-cấu-hay-chưa, không bao giờ lộ giá trị/độ dài
// của secret. `ready` = đủ phần lõi (Facebook + verify + relay key + KV);
// APNs thiếu vẫn ready vì webhook xếp hàng/poll hoạt động, chỉ không push.
export function healthStatus(env) {
  const configured = {
    facebook_app: Boolean(env.FB_APP_ID && env.FB_APP_SECRET),
    webhook_verify: Boolean(env.FB_VERIFY_TOKEN),
    relay_key: typeof env.RELAY_API_KEY === "string" && env.RELAY_API_KEY.length >= 32,
    apns: Boolean(env.APNS_TEAM_ID && env.APNS_KEY_ID && env.APNS_KEY_P8),
    kv_events: Boolean(env.EVENTS),
    kv_devices: Boolean(env.DEVICES),
  };
  const ready = configured.facebook_app && configured.webhook_verify &&
    configured.relay_key && configured.kv_events && configured.kv_devices;
  return { ok: true, service: "swiftgram-relay", ready, configured };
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
  // Thiếu KV hàng đợi là fail-closed: trả 503 để Meta gửi lại sau khi sửa
  // cấu hình, tuyệt đối không báo queued cho sự kiện không hề được lưu.
  if (!env.EVENTS) return json({ error: "relay-not-configured" }, 503);
  if (await rateLimited(env.EVENTS, "webhook", 600, 60)) return json({ error: "rate-limited" }, 429);

  let payload;
  try { payload = JSON.parse(body); } catch { return json({ error: "bad-json" }, 400); }
  const events = parseEvents(payload).filter((e) => !e.is_from_page);

  let queued = 0;
  for (const event of events) {
    if (await env.EVENTS.get(dedupeKey(event))) continue;
    // Lưu sự kiện trước, dedupe sau: nếu ghi dedupe lỗi, Meta gửi lại chỉ
    // tạo bản trùng (app chống trùng theo message_id) thay vì mất sự kiện.
    await env.EVENTS.put(eventKey(event), JSON.stringify(event), { expirationTtl: EVENT_TTL });
    await env.EVENTS.put(dedupeKey(event), "1", { expirationTtl: DEDUPE_TTL });
    queued++;
    ctx.waitUntil(pushToDevices(env, event));
  }
  // Meta cần 200 nhanh; xử lý nặng đã đưa vào waitUntil.
  return json({ ok: true, queued });
}

export async function pushToDevices(env, event, fetchFn = fetch, nowMs = Date.now()) {
  if (!env.DEVICES) return;
  // Liệt kê hết thiết bị theo cursor KV (một trang tối đa 1000 khoá),
  // gửi theo lô nhỏ để không chờ tuần tự từng thiết bị.
  const names = [];
  let cursor;
  do {
    const list = await env.DEVICES.list({ prefix: "device:", cursor });
    names.push(...list.keys.map((k) => k.name));
    cursor = list.list_complete ? undefined : list.cursor;
  } while (cursor);
  for (let i = 0; i < names.length; i += 10) {
    await Promise.all(names.slice(i, i + 10).map(async (name) => {
      try {
        const raw = await env.DEVICES.get(name);
        if (!raw) return;
        const device = JSON.parse(raw);
        if (!deviceCanReceivePush(device, event)) return;
        const result = await sendAPNs(env, device, event, fetchFn, nowMs);
        if (result.dead) await env.DEVICES.delete(name);
      } catch { /* push lỗi không làm hỏng webhook */ }
    }));
  }
}

async function handleOAuthExchange(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  if (!env.FB_APP_ID || !env.FB_APP_SECRET) return json({ error: "relay-not-configured" }, 500);
  if (await rateLimited(env.EVENTS, "oauth", 30, 60)) return json({ error: "rate-limited" }, 429);
  const { code, redirect_uri } = JSON.parse(await readBody(request) || "{}");
  if (!code || typeof code !== "string" || code.length > 2048 || !redirect_uri) {
    return json({ error: "missing-code" }, 400);
  }
  if (!isAllowedOAuthRedirectURI(redirect_uri, request.url, env)) {
    return json({ error: "redirect-uri-not-allowed" }, 400);
  }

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

const isValidDeviceToken = (v) => typeof v === "string" && /^[0-9a-f]{32,200}$/.test(v);

async function handleDeviceRegister(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  if (!env.DEVICES) return json({ error: "relay-not-configured" }, 503);
  const body = JSON.parse(await readBody(request) || "{}");
  const token = String(body.device_token || "").toLowerCase();
  if (!isValidDeviceToken(token) ||
      typeof body.bundle_id !== "string" || !/^[A-Za-z0-9][A-Za-z0-9.-]{0,199}$/.test(body.bundle_id)) {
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
  await env.DEVICES.put(`device:${token}`, JSON.stringify(device));
  return json({ ok: true });
}

// App gọi khi ngắt Fanpage/đăng xuất để relay ngừng push và xoá hẳn thiết
// bị (thay cho cách đăng ký lại page_ids rỗng). Idempotent: token không
// còn tồn tại vẫn ok, `deleted` cho biết có bản ghi bị xoá hay không.
async function handleDeviceUnregister(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  if (!env.DEVICES) return json({ error: "relay-not-configured" }, 503);
  const body = JSON.parse(await readBody(request) || "{}");
  const token = String(body.device_token || "").toLowerCase();
  if (!isValidDeviceToken(token)) return json({ error: "bad-device" }, 400);
  const existed = (await env.DEVICES.get(`device:${token}`)) !== null;
  if (existed) await env.DEVICES.delete(`device:${token}`);
  return json({ ok: true, deleted: existed });
}

// Poll tương thích ngược: app hiện tại chỉ gửi page_id và đọc `events`.
// limit/cursor là tuỳ chọn cho app sau: cursor là token mờ của KV list,
// trả nguyên văn qua next_cursor, client không tự dựng. Khoá sự kiện chứa
// mốc nhận đã đệm 13 chữ số nên thứ tự KV là thứ tự nhận.
async function handleEventsPoll(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  const url = new URL(request.url);
  const pageID = url.searchParams.get("page_id") || "";
  if (!isValidPageID(pageID)) return json({ error: "page-id-required" }, 400);
  if (!env.EVENTS) return json({ error: "relay-not-configured" }, 503);
  let limit = POLL_DEFAULT_LIMIT;
  const rawLimit = url.searchParams.get("limit");
  if (rawLimit !== null) {
    if (!/^\d+$/.test(rawLimit)) return json({ error: "bad-limit" }, 400);
    limit = Math.min(POLL_MAX_LIMIT, Math.max(1, parseInt(rawLimit, 10)));
  }
  const cursor = url.searchParams.get("cursor") || undefined;
  if (cursor !== undefined && cursor.length > 512) return json({ error: "bad-cursor" }, 400);
  let list;
  try {
    list = await env.EVENTS.list({ prefix: `event:${pageID}:`, limit, cursor });
  } catch { return json({ error: "bad-cursor" }, 400); }
  const events = [];
  for (const { name } of list.keys) {
    const raw = await env.EVENTS.get(name);
    if (raw) events.push({ key: name, ...JSON.parse(raw) });
  }
  events.sort((a, b) => a.timestamp_ms - b.timestamp_ms);
  const hasMore = !list.list_complete && Boolean(list.cursor);
  return json({ events, has_more: hasMore, next_cursor: hasMore ? list.cursor : null });
}

async function handleEventsAck(request, env) {
  const authError = relayAuthError(request, env); if (authError) return authError;
  if (!env.EVENTS) return json({ error: "relay-not-configured" }, 503);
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
    await env.EVENTS.delete(key); deleted++;
  }
  return json({ ok: true, deleted });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/health" && request.method === "GET") return json(healthStatus(env));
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
      if (url.pathname === "/devices/unregister" && request.method === "POST") {
        return await handleDeviceUnregister(request, env);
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
