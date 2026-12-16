import { test } from "node:test";
import assert from "node:assert/strict";
import worker, {
  verifySignature, verifyChallenge, parseEvents, apnsPayload, dedupeKey, oauthCallbackRedirect, deviceCanReceivePush,
  healthStatus, isAllowedOAuthRedirectURI, expectedOAuthRedirectURI,
  getAPNsJWT, _resetAPNsJWTCache, isDeadAPNsToken, apnsCollapseID, sendAPNs, pushToDevices,
} from "../src/index.js";

const secret = "test-secret";
const relayKey = "r".repeat(32);
const auth = { "x-relay-key": relayKey };
const body = JSON.stringify({
  object: "page",
  entry: [{
    id: "page1",
    messaging: [
      { sender: { id: "psid1" }, recipient: { id: "page1" }, timestamp: 1700000000000,
        message: { mid: "m1", text: "Giá bao nhiêu?" } },
      { sender: { id: "page1" }, recipient: { id: "psid1" }, timestamp: 1700000001000,
        message: { mid: "m2", text: "echo", is_echo: true } },
      { sender: { id: "psid1" }, timestamp: 1700000002000,
        postback: { payload: "GET_STARTED", title: "Bắt đầu" } },
      { sender: { id: "psid1" }, timestamp: 1700000003000, delivery: { mids: ["m1"] } },
    ],
    changes: [
      { field: "feed", value: { item: "comment", verb: "add", comment_id: "c1",
        from: { id: "u1", name: "Khách" }, message: "Còn hàng không?", created_time: 1700000004 } },
      { field: "feed", value: { item: "comment", verb: "remove", comment_id: "c2",
        from: { id: "u1" }, created_time: 1700000005 } },
    ],
  }],
});

async function signedHeader(text) {
  const { hmacSHA256Hex } = await import("../src/index.js");
  return `sha256=${await hmacSHA256Hex(secret, text)}`;
}

// Mô phỏng ngữ nghĩa KV list: khoá sắp xếp từ điển, limit, cursor mờ
// (ở đây mã hoá khoá cuối trang — code relay không được tự parse cursor).
function memoryKV() {
  const map = new Map();
  return {
    map,
    async get(k) { return map.get(k) ?? null; },
    async put(k, v) { map.set(k, v); },
    async delete(k) { map.delete(k); },
    async list({ prefix = "", limit = 1000, cursor } = {}) {
      let names = [...map.keys()].filter((k) => k.startsWith(prefix)).sort();
      if (cursor !== undefined) {
        const after = Buffer.from(cursor, "base64url").toString();
        if (!after.startsWith(prefix)) throw new Error("invalid cursor");
        names = names.filter((k) => k > after);
      }
      const page = names.slice(0, limit);
      const complete = names.length <= limit;
      return {
        keys: page.map((name) => ({ name })),
        list_complete: complete,
        cursor: complete ? undefined : Buffer.from(page[page.length - 1]).toString("base64url"),
      };
    },
  };
}

async function makeAPNsEnv() {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${der.toString("base64")}\n-----END PRIVATE KEY-----`;
  return { APNS_TEAM_ID: "TEAM123456", APNS_KEY_ID: "KEY1234567", APNS_KEY_P8: pem };
}

const apnsEvent = {
  page_id: "page1", sender_psid: "psid1", message_id: "m1", kind: "message", text: "Xin chào",
};
const apnsDevice = {
  device_token: "ab".repeat(32), bundle_id: "app.swiftgram.mod",
  environment: "production", page_ids: ["page1"],
};

test("chữ ký webhook đúng/sai", async () => {
  assert.equal(await verifySignature(body, await signedHeader(body), secret), true);
  assert.equal(await verifySignature(body + "x", await signedHeader(body), secret), false);
  assert.equal(await verifySignature(body, "sha256=zz", secret), false);
  assert.equal(await verifySignature(body, null, secret), false);
});

test("verify challenge", () => {
  const p = new URLSearchParams({ "hub.mode": "subscribe", "hub.verify_token": "tok", "hub.challenge": "123" });
  assert.equal(verifyChallenge(p, "tok"), "123");
  assert.equal(verifyChallenge(p, "sai"), null);
});

test("parse events: message/echo/postback/comment, bỏ delivery/remove", () => {
  const events = parseEvents(JSON.parse(body));
  assert.equal(events.length, 4);
  assert.equal(events[0].kind, "message");
  assert.equal(events[1].is_from_page, true);
  assert.equal(events[1].sender_psid, "psid1");
  assert.equal(events[2].kind, "postback");
  assert.equal(events[3].kind, "comment");
  assert.equal(events[3].comment_id, "c1");
  assert.equal(dedupeKey(events[0]), "dedupe:page1:m1");
});

test("parse events: attachments media đến, chỉ giữ URL https an toàn", () => {
  const events = parseEvents({
    object: "page",
    entry: [{
      id: "page1",
      messaging: [{
        sender: { id: "psid1" }, recipient: { id: "page1" },
        timestamp: 1700000000000,
        message: {
          mid: "m-media",
          attachments: [
            { type: "image", payload: { url: "https://cdn.example.com/a.jpg" } },
            { type: "file", payload: { url: "http://cdn.example.com/b.pdf" } },
            { type: "fallback", title: "Trang", payload: { url: "javascript:alert(1)" } },
          ],
        },
      }],
    }],
  });
  assert.equal(events.length, 1);
  assert.equal(events[0].text, "[image]");
  assert.equal(events[0].attachments.length, 3);
  assert.equal(events[0].attachments[0].url, "https://cdn.example.com/a.jpg");
  assert.equal(events[0].attachments[1].url, "");
  assert.equal(events[0].attachments[2].url, "");
  assert.equal(events[0].attachments[2].title, "Trang");
});

test("APNs payload khớp parser phía app", () => {
  const payload = apnsPayload(parseEvents(JSON.parse(body))[0]);
  assert.equal(payload.sg_type, "facebook_message");
  assert.equal(payload.page_id, "page1");
  assert.equal(payload.sender_psid, "psid1");
  assert.equal(payload.message_id, "m1");
});

test("webhook POST: queue + chống trùng + poll/ack", async () => {
  const env = { FB_APP_SECRET: secret, FB_VERIFY_TOKEN: "tok", RELAY_API_KEY: relayKey, EVENTS: memoryKV(), DEVICES: memoryKV() };
  const ctx = { waitUntil() {} };
  const req = () => new Request("https://relay.test/facebook/webhook", {
    method: "POST", body, headers: { "x-hub-signature-256": "" },
  });
  const header = await signedHeader(body);
  const make = () => new Request("https://relay.test/facebook/webhook", {
    method: "POST", body, headers: { "x-hub-signature-256": header },
  });
  let res = await worker.fetch(make(), env, ctx);
  assert.equal(res.status, 200);
  assert.equal((await res.json()).queued, 3); // echo bị lọc
  res = await worker.fetch(make(), env, ctx);
  assert.equal((await res.json()).queued, 0); // gửi lại: dedupe

  res = await worker.fetch(new Request("https://relay.test/events?page_id=page1", { headers: auth }), env, ctx);
  const { events } = await res.json();
  assert.equal(events.length, 3);
  res = await worker.fetch(new Request("https://relay.test/events/ack", {
    method: "POST", headers: auth, body: JSON.stringify({ page_id: "page1", keys: events.map((e) => e.key) }),
  }), env, ctx);
  assert.equal((await res.json()).deleted, 3);
  void req;
});

test("webhook sai chữ ký bị chặn, đăng ký thiết bị validate", async () => {
  const env = { FB_APP_SECRET: secret, RELAY_API_KEY: relayKey, EVENTS: memoryKV(), DEVICES: memoryKV() };
  const ctx = { waitUntil() {} };
  let res = await worker.fetch(new Request("https://relay.test/facebook/webhook", {
    method: "POST", body, headers: { "x-hub-signature-256": "sha256=" + "0".repeat(64) },
  }), env, ctx);
  assert.equal(res.status, 403);

  res = await worker.fetch(new Request("https://relay.test/devices/register", {
    method: "POST", headers: auth,
    body: JSON.stringify({
      platform: "ios", device_token: "ab".repeat(32), bundle_id: "app.swiftgram.mod",
      environment: "production", page_ids: ["page1"], app_version: "1.0",
    }),
  }), env, ctx);
  assert.equal(res.status, 200);
  res = await worker.fetch(new Request("https://relay.test/devices/register", {
    method: "POST", headers: auth, body: JSON.stringify({ device_token: "xyz", bundle_id: "a.b" }),
  }), env, ctx);
  assert.equal(res.status, 400);
});

test("oauth callback chuyển code/state về app, bỏ query lạ", async () => {
  const target = oauthCallbackRedirect(new URLSearchParams({
    code: "abc", state: "xyz", next: "https://evil.example",
  }));
  assert.equal(target, "swiftgram-business://facebook-oauth?code=abc&state=xyz");
  const res = await worker.fetch(
    new Request("https://relay.example/facebook/oauth/callback?error=access_denied&state=s1"),
    { EVENTS: memoryKV(), DEVICES: memoryKV() }, {});
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"),
    "swiftgram-business://facebook-oauth?state=s1&error=access_denied");
});

test("fail-closed RELAY_API_KEY và scope page_id poll/ack", async () => {
  const ctx = { waitUntil() {} };
  const noKeyEnv = { FB_APP_SECRET: secret, EVENTS: memoryKV(), DEVICES: memoryKV() };
  let res = await worker.fetch(new Request("https://relay.test/events?page_id=page1", { headers: auth }), noKeyEnv, ctx);
  assert.equal(res.status, 503);
  const env = { FB_APP_SECRET: secret, RELAY_API_KEY: relayKey, EVENTS: memoryKV(), DEVICES: memoryKV() };
  await env.EVENTS.put("event:page1:1:m1", JSON.stringify({ page_id: "page1", message_id: "m1", timestamp_ms: 1 }));
  res = await worker.fetch(new Request("https://relay.test/events", { headers: auth }), env, ctx);
  assert.equal(res.status, 400);
  res = await worker.fetch(new Request("https://relay.test/events/ack", {
    method: "POST", headers: auth,
    body: JSON.stringify({ page_id: "page2", keys: ["event:page1:1:m1"] }),
  }), env, ctx);
  assert.equal(res.status, 400);
  assert.notEqual(await env.EVENTS.get("event:page1:1:m1"), null);
  assert.equal(deviceCanReceivePush({ page_ids: [] }, { page_id: "page1" }), false);
  assert.equal(deviceCanReceivePush({ page_ids: ["page1"] }, { page_id: "page1" }), true);
});

test("health: boolean cấu hình, không lộ giá trị secret", async () => {
  const env = {
    FB_APP_ID: "123456", FB_APP_SECRET: "super-secret-value", FB_VERIFY_TOKEN: "verify-value",
    RELAY_API_KEY: relayKey, APNS_TEAM_ID: "TEAM", APNS_KEY_ID: "KID", APNS_KEY_P8: "p8-value",
    EVENTS: memoryKV(), DEVICES: memoryKV(),
  };
  const res = await worker.fetch(new Request("https://relay.test/health"), env, {});
  assert.equal(res.status, 200);
  const text = await res.text();
  const health = JSON.parse(text);
  assert.equal(health.ok, true);
  assert.equal(health.ready, true);
  assert.deepEqual(health.configured, {
    facebook_app: true, webhook_verify: true, relay_key: true,
    apns: true, kv_events: true, kv_devices: true,
  });
  for (const leaked of ["super-secret-value", "verify-value", "p8-value", relayKey, "123456"]) {
    assert.equal(text.includes(leaked), false, `health lộ ${leaked}`);
  }
  const bare = healthStatus({});
  assert.equal(bare.ready, false);
  assert.equal(Object.values(bare.configured).every((v) => v === false), true);
  // Thiếu APNs vẫn ready (queue/poll chạy, chỉ không push).
  assert.equal(healthStatus({ ...env, APNS_KEY_P8: "" }).ready, true);
  assert.equal(healthStatus({ ...env, APNS_KEY_P8: "" }).configured.apns, false);
});

test("webhook thiếu KV EVENTS: fail-closed 503, không báo queued giả, không push", async () => {
  const header = await signedHeader(body);
  let pushes = 0;
  const ctx = { waitUntil() { pushes++; } };
  const res = await worker.fetch(new Request("https://relay.test/facebook/webhook", {
    method: "POST", body, headers: { "x-hub-signature-256": header },
  }), { FB_APP_SECRET: secret, DEVICES: memoryKV() }, ctx);
  assert.equal(res.status, 503);
  const data = await res.json();
  assert.equal(data.error, "relay-not-configured");
  assert.equal("queued" in data, false);
  assert.equal(pushes, 0);
});

test("register/unregister/poll/ack thiếu KV: 503 thay vì thành công giả", async () => {
  const ctx = { waitUntil() {} };
  const env = { RELAY_API_KEY: relayKey };
  const device = JSON.stringify({ device_token: "ab".repeat(32), bundle_id: "app.swiftgram.mod" });
  for (const [path, init] of [
    ["/devices/register", { method: "POST", headers: auth, body: device }],
    ["/devices/unregister", { method: "POST", headers: auth, body: device }],
    ["/events?page_id=page1", { headers: auth }],
    ["/events/ack", { method: "POST", headers: auth, body: JSON.stringify({ page_id: "page1", keys: [] }) }],
  ]) {
    const res = await worker.fetch(new Request(`https://relay.test${path}`, init), env, ctx);
    assert.equal(res.status, 503, path);
  }
});

test("device unregister: xoá thật, idempotent, validate + auth", async () => {
  const env = { RELAY_API_KEY: relayKey, DEVICES: memoryKV(), EVENTS: memoryKV() };
  const ctx = { waitUntil() {} };
  const token = "cd".repeat(32);
  const post = (path, payload, headers = auth) => worker.fetch(
    new Request(`https://relay.test${path}`, { method: "POST", headers, body: JSON.stringify(payload) }),
    env, ctx);
  assert.equal((await post("/devices/register", {
    device_token: token, bundle_id: "app.swiftgram.mod", page_ids: ["page1"],
  })).status, 200);
  assert.notEqual(await env.DEVICES.get(`device:${token}`), null);

  let res = await post("/devices/unregister", { device_token: token }, {});
  assert.equal(res.status, 401);
  assert.notEqual(await env.DEVICES.get(`device:${token}`), null);

  res = await post("/devices/unregister", { device_token: token.toUpperCase() });
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true, deleted: true });
  assert.equal(await env.DEVICES.get(`device:${token}`), null);

  res = await post("/devices/unregister", { device_token: token });
  assert.deepEqual(await res.json(), { ok: true, deleted: false });
  res = await post("/devices/unregister", { device_token: "xyz" });
  assert.equal(res.status, 400);
});

test("OAuth redirect_uri allowlist khớp callback relay", async () => {
  const exchange = "https://relay.example.com/facebook/oauth/exchange";
  assert.equal(expectedOAuthRedirectURI(exchange),
    "https://relay.example.com/facebook/oauth/callback");
  // Relay base có tiền tố đường dẫn vẫn suy ra đúng callback.
  assert.equal(expectedOAuthRedirectURI("https://relay.example.com/base/facebook/oauth/exchange"),
    "https://relay.example.com/base/facebook/oauth/callback");
  assert.equal(isAllowedOAuthRedirectURI(
    "https://relay.example.com/facebook/oauth/callback", exchange, {}), true);
  for (const bad of [
    "https://evil.example/facebook/oauth/callback",
    "https://relay.example.com/facebook/oauth/callback?next=https://evil.example",
    "https://relay.example.com/other/callback",
    "http://relay.example.com/facebook/oauth/callback",
    "swiftgram-business://facebook-oauth",
    "https://user:pass@relay.example.com/facebook/oauth/callback",
  ]) {
    assert.equal(isAllowedOAuthRedirectURI(bad, exchange, {}), false, bad);
  }
  // Callback công khai khác host: chỉ khi khai OAUTH_REDIRECT_URIS chính xác.
  const alias = "https://callback.example.com/facebook/oauth/callback";
  assert.equal(isAllowedOAuthRedirectURI(alias, exchange, {}), false);
  assert.equal(isAllowedOAuthRedirectURI(alias, exchange,
    { OAUTH_REDIRECT_URIS: `https://x.example/facebook/oauth/callback, ${alias}` }), true);
  assert.equal(isAllowedOAuthRedirectURI(alias, exchange,
    { OAUTH_REDIRECT_URIS: "https://callback.example.com/facebook/oauth/callback/extra" }), false);
});

test("OAuth exchange: redirect lạ bị chặn trước khi gọi Graph, redirect đúng thì đổi code", async () => {
  const env = {
    FB_APP_ID: "123", FB_APP_SECRET: secret, RELAY_API_KEY: relayKey, EVENTS: memoryKV(),
  };
  const ctx = { waitUntil() {} };
  const originalFetch = globalThis.fetch;
  let graphCalls = 0;
  globalThis.fetch = async (url) => {
    graphCalls++;
    assert.equal(new URL(url).searchParams.get("redirect_uri"),
      "https://relay.test/facebook/oauth/callback");
    return Response.json({ access_token: "user-token", expires_in: 3600 });
  };
  try {
    const post = (redirect_uri) => worker.fetch(new Request(
      "https://relay.test/facebook/oauth/exchange", {
        method: "POST", headers: auth,
        body: JSON.stringify({ code: "CODE", redirect_uri }),
      }), env, ctx);
    let res = await post("https://evil.example/facebook/oauth/callback");
    assert.equal(res.status, 400);
    assert.equal((await res.json()).error, "redirect-uri-not-allowed");
    assert.equal(graphCalls, 0);
    res = await post("https://relay.test/facebook/oauth/callback");
    assert.equal(res.status, 200);
    assert.equal((await res.json()).access_token, "user-token");
    assert.equal(graphCalls, 2); // token ngắn + thử đổi long-lived
  } finally { globalThis.fetch = originalFetch; }
});

test("poll limit/cursor: phân trang hết, tương thích khi không gửi tham số", async () => {
  const env = { RELAY_API_KEY: relayKey, EVENTS: memoryKV() };
  const ctx = { waitUntil() {} };
  for (let i = 1; i <= 5; i++) {
    const key = `event:page1:${String(1700000000000 + i).padStart(13, "0")}:m${i}`;
    await env.EVENTS.put(key, JSON.stringify({
      page_id: "page1", sender_psid: "psid1", message_id: `m${i}`, timestamp_ms: i,
    }));
  }
  await env.EVENTS.put("event:page2:1700000000001:x", JSON.stringify({
    page_id: "page2", sender_psid: "psid9", message_id: "x", timestamp_ms: 1,
  }));
  const poll = (qs) => worker.fetch(
    new Request(`https://relay.test/events?${qs}`, { headers: auth }), env, ctx);

  // App hiện tại: chỉ page_id.
  let data = await (await poll("page_id=page1")).json();
  assert.equal(data.events.length, 5);
  assert.equal(data.has_more, false);
  assert.equal(data.next_cursor, null);

  const seen = [];
  let cursor = null;
  for (let page = 0; page < 4; page++) {
    const qs = `page_id=page1&limit=2${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`;
    data = await (await poll(qs)).json();
    seen.push(...data.events.map((e) => e.message_id));
    cursor = data.next_cursor;
    if (!data.has_more) break;
  }
  assert.deepEqual(seen, ["m1", "m2", "m3", "m4", "m5"]);
  assert.equal(cursor, null);

  assert.equal((await poll("page_id=page1&limit=abc")).status, 400);
  assert.equal((await poll("page_id=page1&limit=-1")).status, 400);
  data = await (await poll("page_id=page1&limit=9999")).json();
  assert.equal(data.events.length, 5); // clamp về trần 100
  assert.equal((await poll("page_id=page1&cursor=%%%bad")).status, 400);
});

test("APNs JWT cache: tái dùng trong TTL, cấp mới sau TTL/khi xoay key", async () => {
  _resetAPNsJWTCache();
  const env = await makeAPNsEnv();
  const t0 = 1700000000000;
  const first = await getAPNsJWT(env, t0);
  assert.equal(first.split(".").length, 3);
  assert.equal(await getAPNsJWT(env, t0 + 20 * 60 * 1000), first);
  const claims = JSON.parse(Buffer.from(first.split(".")[1], "base64url").toString());
  assert.deepEqual(claims, { iss: "TEAM123456", iat: 1700000000 });
  const refreshed = await getAPNsJWT(env, t0 + 46 * 60 * 1000);
  assert.notEqual(refreshed, first);
  assert.equal(JSON.parse(Buffer.from(refreshed.split(".")[1], "base64url").toString()).iat,
    1700000000 + 46 * 60);
  const rotated = await getAPNsJWT({ ...env, APNS_KEY_ID: "OTHERKEY12" }, t0 + 47 * 60 * 1000);
  assert.notEqual(rotated, refreshed);
  assert.equal(await getAPNsJWT({}, t0), null);
  _resetAPNsJWTCache();
});

test("APNs headers: collapse theo hội thoại, expiration 24h, topic/priority", async () => {
  _resetAPNsJWTCache();
  const env = await makeAPNsEnv();
  const nowMs = 1700000000000;
  let captured;
  const fetchFn = async (url, init) => {
    captured = { url, init };
    return new Response(null, { status: 200 });
  };
  const result = await sendAPNs(env, apnsDevice, apnsEvent, fetchFn, nowMs);
  assert.deepEqual(result, { status: 200, reason: null, dead: false });
  assert.equal(captured.url, `https://api.push.apple.com/3/device/${apnsDevice.device_token}`);
  const headers = captured.init.headers;
  assert.equal(headers["apns-topic"], "app.swiftgram.mod");
  assert.equal(headers["apns-push-type"], "alert");
  assert.equal(headers["apns-priority"], "10");
  assert.equal(headers["apns-expiration"], String(1700000000 + 24 * 3600));
  assert.equal(headers["apns-collapse-id"], await apnsCollapseID(apnsEvent));
  assert.equal(headers["apns-collapse-id"].length, 64);
  // Cùng hội thoại -> cùng collapse; khách khác -> khác.
  assert.equal(await apnsCollapseID({ ...apnsEvent, message_id: "m2", text: "khác" }),
    headers["apns-collapse-id"]);
  assert.notEqual(await apnsCollapseID({ ...apnsEvent, sender_psid: "psid2" }),
    headers["apns-collapse-id"]);
  const payload = JSON.parse(captured.init.body);
  assert.equal(payload.aps["thread-id"], "fb:page1:psid1");
  _resetAPNsJWTCache();
});

test("APNs dead token: 410 và 400 BadDeviceToken/DeviceTokenNotForTopic xoá, lỗi config thì giữ", async () => {
  assert.equal(isDeadAPNsToken(410, "Unregistered"), true);
  assert.equal(isDeadAPNsToken(410, null), true);
  assert.equal(isDeadAPNsToken(400, "BadDeviceToken"), true);
  assert.equal(isDeadAPNsToken(400, "DeviceTokenNotForTopic"), true);
  assert.equal(isDeadAPNsToken(400, "BadTopic"), false);
  assert.equal(isDeadAPNsToken(400, "PayloadTooLarge"), false);
  assert.equal(isDeadAPNsToken(403, "InvalidProviderToken"), false);
  assert.equal(isDeadAPNsToken(429, "TooManyRequests"), false);

  _resetAPNsJWTCache();
  const env = { ...(await makeAPNsEnv()), DEVICES: memoryKV() };
  const tokens = { dead410: "11".repeat(32), dead400: "22".repeat(32), keep: "33".repeat(32) };
  for (const token of Object.values(tokens)) {
    await env.DEVICES.put(`device:${token}`, JSON.stringify({ ...apnsDevice, device_token: token }));
  }
  const replies = {
    [tokens.dead410]: [410, "Unregistered"],
    [tokens.dead400]: [400, "BadDeviceToken"],
    [tokens.keep]: [400, "BadTopic"],
  };
  const fetchFn = async (url) => {
    const token = url.split("/").pop();
    const [status, reason] = replies[token];
    return Response.json({ reason }, { status });
  };
  await pushToDevices(env, apnsEvent, fetchFn, 1700000000000);
  assert.equal(await env.DEVICES.get(`device:${tokens.dead410}`), null);
  assert.equal(await env.DEVICES.get(`device:${tokens.dead400}`), null);
  assert.notEqual(await env.DEVICES.get(`device:${tokens.keep}`), null);
  _resetAPNsJWTCache();
});

test("APNs ExpiredProviderToken: bỏ cache JWT, thử lại đúng một lần", async () => {
  _resetAPNsJWTCache();
  const env = await makeAPNsEnv();
  const auths = [];
  let calls = 0;
  const fetchFn = async (url, init) => {
    calls++;
    auths.push(init.headers.authorization);
    return calls === 1
      ? Response.json({ reason: "ExpiredProviderToken" }, { status: 403 })
      : new Response(null, { status: 200 });
  };
  const result = await sendAPNs(env, apnsDevice, apnsEvent, fetchFn, 1700000000000);
  assert.equal(result.status, 200);
  assert.equal(calls, 2);
  assert.notEqual(auths[0], auths[1]); // JWT ký mới
  _resetAPNsJWTCache();
});
