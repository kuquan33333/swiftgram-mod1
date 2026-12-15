import { test } from "node:test";
import assert from "node:assert/strict";
import worker, {
  verifySignature, verifyChallenge, parseEvents, apnsPayload, dedupeKey, oauthCallbackRedirect, deviceCanReceivePush,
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

function memoryKV() {
  const map = new Map();
  return {
    map,
    async get(k) { return map.get(k) ?? null; },
    async put(k, v) { map.set(k, v); },
    async delete(k) { map.delete(k); },
    async list({ prefix }) {
      return { keys: [...map.keys()].filter((k) => k.startsWith(prefix)).map((name) => ({ name })) };
    },
  };
}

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
