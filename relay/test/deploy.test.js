// Test script deploy một chạm: hàm thuần + chạy thật với wrangler GIẢ
// (mock) và health server local — tuyệt đối không chạm Cloudflare thật,
// mọi secret ở đây là giá trị giả chỉ dùng trong test.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import {
  copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync,
  readdirSync, writeFileSync,
} from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  DeployError, findKvNamespace, getKvBindingIds, healthVerdict, parseArgs,
  parseCreatedKvId, parseKvNamespaces, parseSecretList, parseWorkerUrl,
  setKvBindingId, validateSecretValue,
} from "../scripts/deploy.mjs";

const RELAY_DIR = join(dirname(fileURLToPath(import.meta.url)), "..");

const TOML = `name = "swiftgram-relay"
main = "src/index.js"
compatibility_date = "2025-01-01"
workers_dev = true

[vars]
FB_GRAPH_VERSION = "v21.0"

[[kv_namespaces]]
binding = "EVENTS"
id = "THAY_BANG_KV_ID_EVENTS"

[[kv_namespaces]]
binding = "DEVICES"
id = "THAY_BANG_KV_ID_DEVICES"
`;

test("parseArgs: cờ hợp lệ và lỗi rõ khi sai", () => {
  assert.equal(parseArgs(["--yes", "--skip-apns"]).skipApns, true);
  assert.equal(parseArgs(["--url", "https://relay.example.com/"]).url, "https://relay.example.com");
  assert.throws(() => parseArgs(["--khong-co"]), DeployError);
  assert.throws(() => parseArgs(["--skip-apns", "--require-apns"]), DeployError);
  assert.throws(() => parseArgs(["--health-only"]), DeployError);
  assert.throws(() => parseArgs(["--url", "http://relay.example.com"]), DeployError);
});

test("wrangler.toml: đọc/điền KV id đúng block, giữ nguyên phần còn lại", () => {
  assert.deepEqual(getKvBindingIds(TOML), {
    EVENTS: "THAY_BANG_KV_ID_EVENTS", DEVICES: "THAY_BANG_KV_ID_DEVICES",
  });
  const eventsId = "a".repeat(32);
  const updated = setKvBindingId(TOML, "EVENTS", eventsId);
  assert.equal(getKvBindingIds(updated).EVENTS, eventsId);
  assert.equal(getKvBindingIds(updated).DEVICES, "THAY_BANG_KV_ID_DEVICES");
  assert.ok(updated.includes('FB_GRAPH_VERSION = "v21.0"'));
  assert.throws(() => setKvBindingId(TOML, "EVENTS", "khong-phai-id"), DeployError);
  assert.throws(() => getKvBindingIds('name = "x"\n'), DeployError);
});

test("parse output wrangler: KV list/create, secret list, URL deploy", () => {
  const namespaces = parseKvNamespaces(
    'log linh tinh\n[{"id":"' + "a".repeat(32) + '","title":"swiftgram-relay-EVENTS"}]\n');
  assert.equal(namespaces[0].title, "swiftgram-relay-EVENTS");
  assert.equal(findKvNamespace(namespaces, "EVENTS", "swiftgram-relay").id, "a".repeat(32));
  assert.equal(findKvNamespace(namespaces, "DEVICES", "swiftgram-relay"), null);
  assert.throws(() => findKvNamespace(
    [...namespaces, { id: "b".repeat(32), title: "EVENTS" }], "EVENTS", "swiftgram-relay"),
  DeployError); // mơ hồ -> fail, không đoán
  assert.equal(
    parseCreatedKvId('[[kv_namespaces]]\nbinding = "EVENTS"\nid = "' + "c".repeat(32) + '"'),
    "c".repeat(32));
  assert.equal(parseCreatedKvId("khong co id"), null);
  assert.deepEqual([...parseSecretList('[{"name":"FB_APP_ID","type":"secret_text"}]')], ["FB_APP_ID"]);
  assert.equal(
    parseWorkerUrl("Uploaded\nhttps://swiftgram-relay.example.workers.dev\n"),
    "https://swiftgram-relay.example.workers.dev");
});

test("validateSecretValue + healthVerdict", () => {
  assert.equal(validateSecretValue("FB_APP_ID", "1234567890"), null);
  assert.ok(validateSecretValue("FB_APP_ID", "abc"));
  assert.ok(validateSecretValue("RELAY_API_KEY", "ngan"));
  assert.equal(validateSecretValue("RELAY_API_KEY", "r".repeat(32)), null);
  assert.ok(validateSecretValue("APNS_TEAM_ID", "NGAN"));
  assert.equal(validateSecretValue("APNS_KEY_P8",
    "-----BEGIN PRIVATE KEY-----\nx\n-----END PRIVATE KEY-----"), null);

  const ready = { ready: true, configured: { facebook_app: true, webhook_verify: true, relay_key: true, apns: false, kv_events: true, kv_devices: true } };
  assert.equal(healthVerdict(ready).ok, true); // APNs thiếu vẫn ready, chỉ cảnh báo
  assert.equal(healthVerdict(ready, { requireApns: true }).ok, false);
  const notReady = { ready: false, configured: { ...ready.configured, relay_key: false } };
  assert.match(healthVerdict(notReady).problems[0], /relay_key/);
});

// ---------- Mock wrangler + health server local ----------

const MOCK_WRANGLER = `#!/usr/bin/env node
import { createHash } from "node:crypto";
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
const statePath = process.env.MOCK_STATE;
const state = existsSync(statePath)
  ? JSON.parse(readFileSync(statePath, "utf8"))
  : { namespaces: [], secrets: {} };
appendFileSync(process.env.MOCK_LOG, process.argv.slice(2).join(" ") + "\\n");
const save = () => writeFileSync(statePath, JSON.stringify(state));
const args = process.argv.slice(2);
if (args[0] === "whoami") {
  console.log("You are logged in with an OAuth Token (mock).");
} else if (args.join(" ") === "kv namespace list") {
  console.log(JSON.stringify(state.namespaces));
} else if (args[0] === "kv" && args[1] === "namespace" && args[2] === "create") {
  const binding = args[3];
  const id = (binding === "EVENTS" ? "a" : "b").repeat(32);
  state.namespaces.push({ id, title: "swiftgram-relay-" + binding });
  save();
  console.log('[[kv_namespaces]]\\nbinding = "' + binding + '"\\nid = "' + id + '"');
} else if (args[0] === "deploy") {
  console.log("Deployed swiftgram-relay triggers");
  console.log(process.env.MOCK_DEPLOY_URL);
} else if (args.join(" ") === "secret list") {
  console.log(JSON.stringify(Object.keys(state.secrets).map((name) => ({ name, type: "secret_text" }))));
} else if (args[0] === "secret" && args[1] === "put") {
  let input = "";
  process.stdin.on("data", (d) => { input += d; });
  process.stdin.on("end", () => {
    // Chỉ lưu hash để đối chiếu — mock cũng không giữ secret dạng rõ.
    state.secrets[args[2]] = createHash("sha256").update(input).digest("hex");
    save();
    console.log("Success! Uploaded secret " + args[2]);
  });
} else {
  console.error("mock wrangler: lenh khong ho tro: " + args.join(" "));
  process.exit(1);
}
`;

function runScript(fixture, args, stdinText, env) {
  return new Promise((resolveRun, rejectRun) => {
    const child = spawn(process.execPath, [join(fixture, "scripts", "deploy.mjs"), ...args], {
      cwd: fixture, env: { ...process.env, ...env },
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (d) => { stdout += d; });
    child.stderr.on("data", (d) => { stderr += d; });
    child.on("error", rejectRun);
    child.on("close", (code) => resolveRun({ code, stdout, stderr }));
    child.stdin.end(stdinText);
  });
}

test("mock deploy một chạm: tạo KV, điền id, đặt secret ẩn, health đạt; chạy lại idempotent", async () => {
  const fixture = mkdtempSync(join(tmpdir(), "relay-deploy-mock-"));
  mkdirSync(join(fixture, "scripts"));
  mkdirSync(join(fixture, "src"));
  copyFileSync(join(RELAY_DIR, "scripts", "deploy.mjs"), join(fixture, "scripts", "deploy.mjs"));
  writeFileSync(join(fixture, "wrangler.toml"), TOML);
  writeFileSync(join(fixture, "src", "index.js"), "export default {};\n");
  const p8Path = join(fixture, "AuthKey_MOCK.p8");
  const p8Content = "-----BEGIN PRIVATE KEY-----\nMOCKKEYMOCKKEY\n-----END PRIVATE KEY-----\n";
  writeFileSync(p8Path, p8Content);
  const mockBin = join(fixture, "mock-wrangler.mjs");
  writeFileSync(mockBin, MOCK_WRANGLER, { mode: 0o755 });
  const statePath = join(fixture, "mock-state.json");
  const logPath = join(fixture, "mock-log.txt");

  // Health server local: ready khi mock state đã có đủ secret lõi.
  const server = createServer((req, res) => {
    const state = existsSync(statePath)
      ? JSON.parse(readFileSync(statePath, "utf8")) : { secrets: {} };
    const has = (name) => name in state.secrets;
    const configured = {
      facebook_app: has("FB_APP_ID") && has("FB_APP_SECRET"),
      webhook_verify: has("FB_VERIFY_TOKEN"),
      relay_key: has("RELAY_API_KEY"),
      apns: has("APNS_TEAM_ID") && has("APNS_KEY_ID") && has("APNS_KEY_P8"),
      kv_events: true, kv_devices: true,
    };
    const ready = configured.facebook_app && configured.webhook_verify && configured.relay_key;
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: true, service: "swiftgram-relay", ready, configured }));
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const baseURL = `http://127.0.0.1:${server.address().port}`;
  const env = {
    WRANGLER_BIN: mockBin, MOCK_STATE: statePath, MOCK_LOG: logPath,
    MOCK_DEPLOY_URL: "https://swiftgram-relay.mock.workers.dev",
    RELAY_HEALTH_DELAY_MS: "10", RELAY_HEALTH_ATTEMPTS: "5",
  };

  try {
    // Dry-run: không gọi wrangler, không sửa file.
    const dry = await runScript(fixture, ["--dry-run"], "", env);
    assert.equal(dry.code, 0, dry.stderr);
    assert.match(dry.stdout, /dry-run/);
    assert.equal(existsSync(logPath), false);
    assert.equal(readFileSync(join(fixture, "wrangler.toml"), "utf8"), TOML);

    const fbSecret = "mock-fb-secret-123456";
    const relayKey = "mock-relay-key-0123456789abcdef0123456789";
    const stdinText = [
      "1234567890",        // FB_APP_ID
      fbSecret,            // FB_APP_SECRET (ẩn)
      "",                  // FB_VERIFY_TOKEN trống -> tự sinh
      relayKey, relayKey,  // RELAY_API_KEY + xác nhận
      "ABCDE12345",        // APNS_TEAM_ID
      "FGHIJ67890",        // APNS_KEY_ID
      p8Path,              // APNS_KEY_P8 qua đường dẫn file
      "",
    ].join("\n");
    const first = await runScript(
      fixture, ["--yes", "--skip-tests", "--url", baseURL], stdinText, env);
    assert.equal(first.code, 0, `${first.stdout}\n${first.stderr}`);
    assert.match(first.stdout, /Health-check đạt/);
    assert.match(first.stdout, /FB_VERIFY_TOKEN=[0-9a-f]{64}/); // sinh ra, hiện 1 lần
    assert.ok(!first.stdout.includes(fbSecret), "không in FB_APP_SECRET người dùng nhập");
    assert.ok(!first.stdout.includes(relayKey), "không in RELAY_API_KEY người dùng nhập");
    assert.ok(!first.stdout.includes("MOCKKEY"), "không in nội dung .p8");

    const tomlAfter = readFileSync(join(fixture, "wrangler.toml"), "utf8");
    assert.deepEqual(getKvBindingIds(tomlAfter), {
      EVENTS: "a".repeat(32), DEVICES: "b".repeat(32),
    });
    assert.ok(readdirSync(fixture).some((f) => f.startsWith("wrangler.toml.bak-")),
      "có sao lưu wrangler.toml trước khi sửa");

    const state = JSON.parse(readFileSync(statePath, "utf8"));
    const sha = (v) => createHash("sha256").update(v).digest("hex");
    assert.equal(state.secrets.FB_APP_SECRET, sha(fbSecret));
    assert.equal(state.secrets.RELAY_API_KEY, sha(relayKey));
    assert.equal(state.secrets.APNS_KEY_P8, sha(p8Content.trim()));
    assert.equal(Object.keys(state.secrets).length, 7);

    // Chạy lại: giữ secret, không tạo KV trùng, không hỏi gì thêm.
    const logBefore = readFileSync(logPath, "utf8");
    const second = await runScript(
      fixture, ["--yes", "--skip-tests", "--keep-existing-secrets", "--url", baseURL], "", env);
    assert.equal(second.code, 0, `${second.stdout}\n${second.stderr}`);
    assert.match(second.stdout, /dùng lại id đã có/);
    const newLog = readFileSync(logPath, "utf8").slice(logBefore.length);
    assert.ok(!newLog.includes("kv namespace create"), "không tạo KV trùng khi chạy lại");
    assert.ok(!newLog.includes("secret put"), "không đặt lại secret khi giữ nguyên");
    assert.deepEqual(JSON.parse(readFileSync(statePath, "utf8")).secrets, state.secrets);
  } finally {
    server.close();
  }
});
