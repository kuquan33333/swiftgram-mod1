#!/usr/bin/env node
// Swiftgram Relay — deploy một chạm lên Cloudflare (chạy bởi chủ dự án).
//
// Việc script làm, theo thứ tự, dừng ngay khi một bước lỗi (fail rõ):
//   1. Kiểm tra file + chạy test relay (trừ khi --skip-tests).
//   2. Kiểm tra đăng nhập Cloudflare (`wrangler whoami`); chưa đăng nhập và
//      đang ở terminal thật thì mở `wrangler login` cho chủ dự án tự duyệt.
//   3. Đảm bảo 2 KV namespace EVENTS/DEVICES: đã có id thật trong
//      wrangler.toml thì dùng lại (và đối chiếu còn tồn tại trong tài khoản),
//      chưa có thì tìm namespace cũ theo tên, không thấy mới tạo — chạy lại
//      không tạo trùng (idempotent). Id được điền vào wrangler.toml, có sao
//      lưu .bak trước khi sửa, ghi nguyên tử (temp + rename).
//   4. Deploy Worker (bước này tạo Worker để đặt secret được; relay
//      fail-closed nên chưa có secret cũng không nhận/gửi gì giả).
//   5. Đặt secret qua prompt ẩn (không hiện ký tự, không ghi vào file/log,
//      truyền cho wrangler qua stdin). Secret đã có thì hỏi giữ nguyên hay
//      thay (--keep-existing-secrets để giữ tất cả khi chạy lại).
//      FB_VERIFY_TOKEN / RELAY_API_KEY để trống sẽ tự sinh ngẫu nhiên và
//      hiện MỘT lần để chép sang Meta App / app — không lưu ở đâu khác.
//      APNS_KEY_P8 nhập đường dẫn file .p8, script đọc và truyền thẳng,
//      không sao chép file.
//   6. Health-check GET /health tới khi ready=true (hoặc hết số lần thử).
//
// KHÔNG bao giờ: ghi secret thật vào repo/file, in secret người dùng tự
// nhập, deploy khi chưa xác nhận (trừ --yes), xoá KV/secret cũ.
//
// Dùng:
//   npm run deploy:one-touch            # chạy thật (có xác nhận)
//   npm run deploy:dry-run              # chỉ xem kế hoạch, không chạm gì
//   node scripts/deploy.mjs --yes --keep-existing-secrets   # chạy lại nhanh
//   node scripts/deploy.mjs --health-only --url https://<worker>
// Tuỳ chọn: --skip-apns | --require-apns | --skip-tests | --url <relay-base>
// Biến môi trường: WRANGLER_BIN (đường dẫn wrangler thay cho npx — dùng cho
// test mock), RELAY_HEALTH_ATTEMPTS, RELAY_HEALTH_DELAY_MS.

import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const RELAY_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const TOML_PATH = join(RELAY_DIR, "wrangler.toml");
const KV_BINDINGS = ["EVENTS", "DEVICES"];
const PLACEHOLDER = /^THAY_BANG_/;

export class DeployError extends Error {
  constructor(message, exitCode = 1) {
    super(message);
    this.exitCode = exitCode;
  }
}

// ---------- Hàm thuần (test được, không chạm mạng/file) ----------

export function parseArgs(argv) {
  const opts = {
    yes: false, dryRun: false, skipApns: false, requireApns: false,
    keepExistingSecrets: false, skipTests: false, healthOnly: false,
    url: null, help: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    switch (arg) {
      case "--yes": opts.yes = true; break;
      case "--dry-run": opts.dryRun = true; break;
      case "--skip-apns": opts.skipApns = true; break;
      case "--require-apns": opts.requireApns = true; break;
      case "--keep-existing-secrets": opts.keepExistingSecrets = true; break;
      case "--skip-tests": opts.skipTests = true; break;
      case "--health-only": opts.healthOnly = true; break;
      case "--help": case "-h": opts.help = true; break;
      case "--url": {
        const value = argv[++i];
        if (!value) throw new DeployError("Thiếu giá trị sau --url.", 2);
        opts.url = normalizeBaseURL(value);
        break;
      }
      default:
        throw new DeployError(`Tuỳ chọn không hiểu: ${arg} (xem --help).`, 2);
    }
  }
  if (opts.skipApns && opts.requireApns) {
    throw new DeployError("--skip-apns và --require-apns mâu thuẫn nhau.", 2);
  }
  if (opts.healthOnly && !opts.url) {
    throw new DeployError("--health-only cần --url https://<địa-chỉ-relay>.", 2);
  }
  return opts;
}

export function normalizeBaseURL(value) {
  let url;
  try { url = new URL(String(value).trim()); } catch {
    throw new DeployError(`Địa chỉ relay không hợp lệ: ${value}`, 2);
  }
  const isLocal = ["localhost", "127.0.0.1", "::1"].includes(url.hostname);
  if (url.protocol !== "https:" && !(isLocal && url.protocol === "http:")) {
    throw new DeployError("Địa chỉ relay phải là https:// (http chỉ cho localhost khi test).", 2);
  }
  if (url.username || url.password || url.search || url.hash) {
    throw new DeployError("Địa chỉ relay không được chứa tài khoản/mật khẩu, ? hay #.", 2);
  }
  return url.toString().replace(/\/+$/, "");
}

// Đọc id của từng binding KV trong wrangler.toml. Thiếu/trùng binding là lỗi
// cấu hình — fail rõ thay vì đoán.
export function getKvBindingIds(toml) {
  const ids = {};
  const blocks = toml.split(/^\[\[kv_namespaces\]\]\s*$/m).slice(1);
  for (const block of blocks) {
    const body = block.split(/^\[/m)[0];
    const binding = body.match(/^\s*binding\s*=\s*"([^"]+)"/m)?.[1];
    const id = body.match(/^\s*id\s*=\s*"([^"]*)"/m)?.[1];
    if (!binding) continue;
    if (binding in ids) throw new DeployError(`wrangler.toml khai binding ${binding} hai lần.`);
    ids[binding] = id ?? null;
  }
  for (const binding of KV_BINDINGS) {
    if (!(binding in ids)) {
      throw new DeployError(`wrangler.toml thiếu [[kv_namespaces]] binding = "${binding}".`);
    }
  }
  return ids;
}

// Thay id đúng trong block của binding, giữ nguyên mọi dòng khác.
export function setKvBindingId(toml, binding, id) {
  if (!/^[0-9a-f]{32}$/i.test(id)) throw new DeployError(`KV id không hợp lệ cho ${binding}: ${id}`);
  const parts = toml.split(/(^\[\[kv_namespaces\]\]\s*$)/m);
  let done = false;
  for (let i = 1; i < parts.length; i += 2) {
    const body = parts[i + 1] ?? "";
    const head = body.split(/^\[/m)[0];
    if (head.match(/^\s*binding\s*=\s*"([^"]+)"/m)?.[1] !== binding) continue;
    if (done) throw new DeployError(`wrangler.toml khai binding ${binding} hai lần.`);
    if (!/^\s*id\s*=\s*"[^"]*"/m.test(head)) {
      throw new DeployError(`Block KV ${binding} trong wrangler.toml thiếu dòng id = "...".`);
    }
    parts[i + 1] = body.replace(/^(\s*id\s*=\s*")[^"]*(")/m, `$1${id}$2`);
    done = true;
  }
  if (!done) throw new DeployError(`Không tìm thấy block KV ${binding} trong wrangler.toml.`);
  return parts.join("");
}

export function workerName(toml) {
  return toml.match(/^\s*name\s*=\s*"([^"]+)"/m)?.[1] ?? "swiftgram-relay";
}

// `wrangler kv namespace list` in JSON [{id, title}, ...] (có thể kèm dòng
// log trước/sau tuỳ phiên bản — cắt đúng đoạn JSON).
export function parseKvNamespaces(output) {
  const start = output.indexOf("[");
  const end = output.lastIndexOf("]");
  if (start < 0 || end <= start) {
    throw new DeployError("Không đọc được danh sách KV từ wrangler (output không phải JSON). " +
      "Kiểm tra phiên bản wrangler (>= 3) rồi chạy lại.");
  }
  let parsed;
  try { parsed = JSON.parse(output.slice(start, end + 1)); } catch {
    throw new DeployError("Danh sách KV từ wrangler không phải JSON hợp lệ.");
  }
  if (!Array.isArray(parsed)) throw new DeployError("Danh sách KV từ wrangler không phải mảng JSON.");
  return parsed
    .filter((ns) => ns && typeof ns.id === "string" && typeof ns.title === "string")
    .map((ns) => ({ id: ns.id, title: ns.title }));
}

// Namespace do `wrangler kv namespace create EVENTS` tạo thường mang tên
// "<worker>-EVENTS"; cũng chấp nhận tên đúng "EVENTS". Nhiều ứng viên khác
// nhau là mơ hồ — fail để chủ dự án chọn, không tự đoán (tránh gắn nhầm KV
// của dự án khác).
export function findKvNamespace(namespaces, binding, name) {
  const candidates = namespaces.filter(
    (ns) => ns.title === binding || ns.title === `${name}-${binding}`);
  const unique = [...new Map(candidates.map((ns) => [ns.id, ns])).values()];
  if (unique.length > 1) {
    throw new DeployError(
      `Có ${unique.length} KV namespace khớp ${binding} (${unique.map((n) => `${n.title}=${n.id}`).join(", ")}). ` +
      `Điền đúng id vào wrangler.toml rồi chạy lại — script không tự đoán.`);
  }
  return unique[0] ?? null;
}

// Output của `wrangler kv namespace create` chứa đoạn TOML id = "..." (bản
// mới) hoặc JSON "id": "...". Chỉ nhận id hex 32 ký tự của Cloudflare.
export function parseCreatedKvId(output) {
  const match = output.match(/"?\bid"?\s*[:=]\s*"([0-9a-f]{32})"/i);
  return match ? match[1].toLowerCase() : null;
}

export function parseSecretList(output) {
  const start = output.indexOf("[");
  const end = output.lastIndexOf("]");
  if (start < 0 || end <= start) return new Set();
  try {
    const parsed = JSON.parse(output.slice(start, end + 1));
    return new Set(parsed.map((s) => s?.name).filter((n) => typeof n === "string"));
  } catch { return new Set(); }
}

export function parseWorkerUrl(output) {
  const matches = output.match(/https:\/\/[A-Za-z0-9.-]+\.workers\.dev\b[^\s"']*/g);
  if (!matches?.length) return null;
  return matches[matches.length - 1].replace(/[).,]+$/, "").replace(/\/+$/, "");
}

// Kiểm tra định dạng từng secret trước khi gửi lên Cloudflare. Trả chuỗi lỗi
// tiếng Việt hoặc null nếu đạt. Không bao giờ đưa giá trị vào thông báo lỗi.
export function validateSecretValue(name, value) {
  const v = typeof value === "string" ? value : "";
  switch (name) {
    case "FB_APP_ID":
      return /^\d{5,25}$/.test(v) ? null : "FB_APP_ID phải là dãy số (App ID trong Meta App → Settings → Basic).";
    case "FB_APP_SECRET":
      return v.length >= 16 && !/\s/.test(v) ? null
        : "FB_APP_SECRET quá ngắn hoặc chứa khoảng trắng — chép đúng App Secret trong Meta App.";
    case "FB_VERIFY_TOKEN":
      return v.length >= 16 && !/\s/.test(v) ? null
        : "FB_VERIFY_TOKEN cần >= 16 ký tự, không khoảng trắng (để trống để script tự sinh).";
    case "RELAY_API_KEY":
      return v.length >= 32 && !/\s/.test(v) ? null
        : "RELAY_API_KEY cần >= 32 ký tự, không khoảng trắng (để trống để script tự sinh).";
    case "APNS_TEAM_ID":
    case "APNS_KEY_ID":
      return /^[A-Za-z0-9]{10}$/.test(v) ? null : `${name} phải đúng 10 ký tự chữ/số của Apple.`;
    case "APNS_KEY_P8":
      return v.includes("-----BEGIN PRIVATE KEY-----") && v.includes("-----END PRIVATE KEY-----")
        ? null : "File .p8 không đúng định dạng PRIVATE KEY của Apple.";
    default:
      return v ? null : `${name} không được để trống.`;
  }
}

export function healthVerdict(health, { requireApns = false } = {}) {
  if (!health || typeof health !== "object") return { ok: false, problems: ["không đọc được JSON /health"] };
  const problems = [];
  if (health.ready !== true) {
    const missing = Object.entries(health.configured ?? {})
      .filter(([key, value]) => value !== true && key !== "apns")
      .map(([key]) => key);
    problems.push(`ready=false${missing.length ? ` (thiếu: ${missing.join(", ")})` : ""}`);
  }
  if (health.configured?.apns !== true) {
    if (requireApns) problems.push("APNs chưa cấu hình (configured.apns=false)");
  }
  return {
    ok: problems.length === 0,
    problems,
    apnsConfigured: health.configured?.apns === true,
  };
}

// ---------- Prompt (ẩn khi nhập secret) ----------

class Prompter {
  constructor() {
    this.isTTY = Boolean(process.stdin.isTTY && process.stdout.isTTY);
    this.rl = null;
    this.lineQueue = [];
    this.lineWaiters = [];
    if (!this.isTTY) {
      // stdin là pipe (test mock / tự động hoá): đọc từng dòng. Cảnh báo:
      // đừng pipe secret thật từ lệnh shell còn lưu trong history.
      this.rl = createInterface({ input: process.stdin, terminal: false });
      this.rl.on("line", (line) => {
        const waiter = this.lineWaiters.shift();
        if (waiter) waiter(line); else this.lineQueue.push(line);
      });
      this.rl.on("close", () => {
        for (const waiter of this.lineWaiters.splice(0)) waiter(null);
      });
    }
  }

  close() { this.rl?.close(); }

  async ask(question, { hidden = false } = {}) {
    if (!this.isTTY) {
      process.stdout.write(question);
      const line = this.lineQueue.length
        ? this.lineQueue.shift()
        : await new Promise((resolveLine) => this.lineWaiters.push(resolveLine));
      if (line === null) throw new DeployError("Hết dữ liệu nhập (stdin đóng) giữa chừng — dừng, chưa deploy thêm gì.");
      return line;
    }
    return this.askTTY(question, hidden);
  }

  askTTY(question, hidden) {
    return new Promise((resolveAsk, rejectAsk) => {
      process.stdout.write(question);
      const stdin = process.stdin;
      stdin.setRawMode(true);
      stdin.resume();
      let value = "";
      const cleanup = () => {
        stdin.setRawMode(false);
        stdin.pause();
        stdin.off("data", onData);
      };
      const onData = (chunk) => {
        for (const ch of chunk.toString("utf8")) {
          if (ch === "\r" || ch === "\n") {
            cleanup();
            process.stdout.write("\n");
            resolveAsk(value);
            return;
          }
          if (ch === "\u0003") { // Ctrl-C
            cleanup();
            process.stdout.write("\n");
            rejectAsk(new DeployError("Đã huỷ bằng Ctrl-C."));
            return;
          }
          if (ch === "\u007f" || ch === "\b") {
            if (value.length) {
              value = value.slice(0, -1);
              if (!hidden) process.stdout.write("\b \b");
            }
            continue;
          }
          if (ch >= " ") {
            value += ch;
            if (!hidden) process.stdout.write(ch);
          }
        }
      };
      stdin.on("data", onData);
    });
  }
}

// ---------- Chạy lệnh ngoài ----------

function run(command, args, { input = null, inherit = false } = {}) {
  return new Promise((resolveRun, rejectRun) => {
    const child = spawn(command, args, {
      cwd: RELAY_DIR,
      stdio: inherit ? "inherit" : ["pipe", "pipe", "pipe"],
      env: process.env,
    });
    let stdout = "";
    let stderr = "";
    if (!inherit) {
      child.stdout.on("data", (d) => { stdout += d; });
      child.stderr.on("data", (d) => { stderr += d; });
      // Secret đi qua stdin của tiến trình con, không qua argv (argv lộ
      // trong danh sách tiến trình) và không ghi xuống file.
      if (input !== null) child.stdin.write(input);
      child.stdin.end();
    }
    child.on("error", (error) => rejectRun(new DeployError(
      `Không chạy được ${command}: ${error.message}. Kiểm tra Node/wrangler đã cài chưa.`)));
    child.on("close", (code) => resolveRun({ code: code ?? 1, stdout, stderr }));
  });
}

function wranglerCommand() {
  if (process.env.WRANGLER_BIN) return { command: process.env.WRANGLER_BIN, prefix: [] };
  const local = join(RELAY_DIR, "node_modules", ".bin", "wrangler");
  if (existsSync(local)) return { command: local, prefix: [] };
  // Chưa cài local: dùng npx tải wrangler bản 4 (cache của npm). Muốn cố
  // định phiên bản thì `npm install` sau khi thêm devDependency.
  return { command: process.platform === "win32" ? "npx.cmd" : "npx", prefix: ["--yes", "wrangler@4"] };
}

async function wrangler(args, options = {}) {
  const { command, prefix } = wranglerCommand();
  return run(command, [...prefix, ...args], options);
}

function failStep(step, result, hint) {
  const detail = (result.stderr || result.stdout || "").trim().split("\n").slice(-8).join("\n");
  throw new DeployError(
    `Bước "${step}" thất bại (mã ${result.code}).${hint ? `\n${hint}` : ""}` +
    (detail ? `\n--- wrangler báo ---\n${detail}` : ""));
}

const log = (message) => process.stdout.write(`${message}\n`);

// ---------- Các bước ----------

async function ensureLoggedIn(prompter) {
  let result = await wrangler(["whoami"]);
  if (result.code === 0) {
    const firstLine = result.stdout.trim().split("\n").find((l) => l.trim()) ?? "";
    log(`✓ Đã đăng nhập Cloudflare${firstLine ? ` (${firstLine.trim()})` : ""}`);
    return;
  }
  if (!prompter.isTTY) {
    throw new DeployError(
      "Chưa đăng nhập Cloudflare. Chạy `npx wrangler login` trong terminal, duyệt trên trình duyệt, rồi chạy lại script.");
  }
  log("Chưa đăng nhập Cloudflare — mở `wrangler login`, anh duyệt trên trình duyệt giúp em…");
  const login = await wrangler(["login"], { inherit: true });
  if (login.code !== 0) failStep("wrangler login", login, "Đăng nhập chưa xong; chạy lại script khi đã duyệt.");
  result = await wrangler(["whoami"]);
  if (result.code !== 0) failStep("wrangler whoami", result, "Vẫn chưa thấy phiên đăng nhập Cloudflare.");
  log("✓ Đã đăng nhập Cloudflare");
}

async function ensureKvNamespaces(toml) {
  const name = workerName(toml);
  const ids = getKvBindingIds(toml);
  const listResult = await wrangler(["kv", "namespace", "list"]);
  if (listResult.code !== 0) {
    failStep("liệt kê KV namespace", listResult,
      "Tài khoản Cloudflare cần quyền Workers KV Storage (Edit). Kiểm tra đúng tài khoản bằng `npx wrangler whoami`.");
  }
  let namespaces = parseKvNamespaces(listResult.stdout);
  let updated = toml;
  let changed = false;

  for (const binding of KV_BINDINGS) {
    const current = ids[binding];
    if (current && !PLACEHOLDER.test(current)) {
      if (!/^[0-9a-f]{32}$/i.test(current)) {
        throw new DeployError(
          `wrangler.toml: id của ${binding} không phải KV id hợp lệ. Sửa lại hoặc đặt placeholder rồi chạy lại.`);
      }
      if (!namespaces.some((ns) => ns.id.toLowerCase() === current.toLowerCase())) {
        throw new DeployError(
          `wrangler.toml: KV ${binding} id ${current} không có trong tài khoản Cloudflare đang đăng nhập. ` +
          "Sai tài khoản, hoặc namespace đã bị xoá — kiểm tra trước khi chạy lại (script không tự tạo thay).");
      }
      log(`✓ KV ${binding}: dùng lại id đã có trong wrangler.toml`);
      continue;
    }
    let found = findKvNamespace(namespaces, binding, name);
    if (found) {
      log(`✓ KV ${binding}: tìm thấy namespace cũ "${found.title}", dùng lại (không tạo trùng)`);
    } else {
      log(`… KV ${binding}: chưa có, đang tạo namespace mới`);
      const created = await wrangler(["kv", "namespace", "create", binding]);
      if (created.code !== 0) {
        // Có thể vừa có tiến trình khác tạo xong — liệt kê lại một lần.
        const relist = await wrangler(["kv", "namespace", "list"]);
        if (relist.code === 0) {
          namespaces = parseKvNamespaces(relist.stdout);
          found = findKvNamespace(namespaces, binding, name);
        }
        if (!found) failStep(`tạo KV ${binding}`, created, "Kiểm tra quyền Workers KV và giới hạn KV của gói Cloudflare.");
      } else {
        const id = parseCreatedKvId(`${created.stdout}\n${created.stderr}`);
        if (!id) {
          throw new DeployError(
            `Đã chạy tạo KV ${binding} nhưng không đọc được id từ output wrangler. ` +
            "Chạy `npx wrangler kv namespace list`, điền id vào wrangler.toml rồi chạy lại script.");
        }
        found = { id, title: `${name}-${binding}` };
        namespaces = [...namespaces, found];
        log(`✓ KV ${binding}: đã tạo namespace mới`);
      }
    }
    updated = setKvBindingId(updated, binding, found.id);
    changed = true;
  }

  if (changed) {
    const backup = `${TOML_PATH}.bak-${new Date().toISOString().replace(/[:.]/g, "-")}`;
    writeFileSync(backup, toml, { mode: 0o600 });
    const temp = `${TOML_PATH}.tmp-${process.pid}`;
    writeFileSync(temp, updated, { mode: 0o644 });
    renameSync(temp, TOML_PATH);
    log(`✓ Đã điền KV id vào wrangler.toml (sao lưu bản cũ: ${backup.split("/").pop()})`);
  }
  return updated;
}

async function deployWorker() {
  log("… Đang deploy Worker lên Cloudflare");
  const result = await wrangler(["deploy"]);
  if (result.code !== 0) {
    failStep("wrangler deploy", result,
      "Kiểm tra wrangler.toml (KV id, tên Worker) và quyền Workers Scripts (Edit) của tài khoản.");
  }
  const url = parseWorkerUrl(`${result.stdout}\n${result.stderr}`);
  log(url ? `✓ Đã deploy: ${url}` : "✓ Đã deploy (không đọc được URL workers.dev từ output)");
  return url;
}

async function putSecret(name, value) {
  const problem = validateSecretValue(name, value);
  if (problem) throw new DeployError(problem);
  const result = await wrangler(["secret", "put", name], { input: value });
  if (result.code !== 0) {
    failStep(`đặt secret ${name}`, result, "Secret chưa được đặt; các secret đã đặt trước đó vẫn giữ nguyên.");
  }
  log(`✓ Đã đặt secret ${name} (giá trị không hiện, không lưu file)`);
}

// Hỏi một secret: giữ nguyên nếu đã có và được đồng ý; để trống thì sinh
// ngẫu nhiên (chỉ với verify token / relay key) hoặc bỏ qua nhóm APNs.
async function askSecret(prompter, spec, existing, opts) {
  const { name, label, hidden = true, generatable = false, confirm = false, optional = false } = spec;
  if (existing.has(name)) {
    if (opts.keepExistingSecrets) {
      log(`✓ ${name}: đã có trên Cloudflare, giữ nguyên`);
      return { action: "kept" };
    }
    const answer = (await prompter.ask(`${name} đã có trên Cloudflare. Giữ nguyên? [Y/n] `)).trim().toLowerCase();
    if (answer === "" || answer === "y" || answer === "yes") {
      log(`✓ ${name}: giữ nguyên`);
      return { action: "kept" };
    }
  }
  for (let attempt = 1; attempt <= 3; attempt++) {
    const hint = generatable ? " (để trống = tự sinh ngẫu nhiên)"
      : optional ? " (để trống = bỏ qua APNs lần này)" : "";
    const value = (await prompter.ask(`${label}${hint}: `, { hidden })).trim();
    if (!value && generatable) {
      const generated = randomBytes(32).toString("hex");
      await putSecret(name, generated);
      log(`⚠ ${name} vừa tự sinh — chép NGAY giá trị dưới đây, script không lưu lại:`);
      log(`   ${name}=${generated}`);
      return { action: "generated" };
    }
    if (!value && optional) return { action: "skipped" };
    const problem = validateSecretValue(name, value);
    if (problem) {
      log(`✗ ${problem}${attempt < 3 ? " Nhập lại giúp em." : ""}`);
      continue;
    }
    if (confirm) {
      const again = (await prompter.ask(`Nhập lại ${name} để xác nhận: `, { hidden: true })).trim();
      if (again !== value) {
        log(`✗ Hai lần nhập ${name} không khớp.${attempt < 3 ? " Nhập lại giúp em." : ""}`);
        continue;
      }
    }
    await putSecret(name, value);
    return { action: "set" };
  }
  throw new DeployError(`Nhập ${name} sai định dạng 3 lần — dừng. Chạy lại script để thử tiếp (phần đã xong được giữ nguyên).`);
}

async function ensureSecrets(prompter, opts) {
  const listResult = await wrangler(["secret", "list"]);
  if (listResult.code !== 0) failStep("liệt kê secret", listResult);
  const existing = parseSecretList(listResult.stdout);

  await askSecret(prompter, { name: "FB_APP_ID", label: "Meta App ID (FB_APP_ID)", hidden: false }, existing, opts);
  await askSecret(prompter, { name: "FB_APP_SECRET", label: "Meta App Secret (FB_APP_SECRET)" }, existing, opts);
  await askSecret(prompter,
    { name: "FB_VERIFY_TOKEN", label: "Verify token webhook (FB_VERIFY_TOKEN)", generatable: true, confirm: true },
    existing, opts);
  await askSecret(prompter,
    { name: "RELAY_API_KEY", label: "Khoá relay cho app (RELAY_API_KEY)", generatable: true, confirm: true },
    existing, opts);

  if (opts.skipApns) {
    log("• Bỏ qua APNs theo --skip-apns: webhook vẫn xếp hàng, app vẫn poll được, chỉ chưa có push.");
    return;
  }
  const team = await askSecret(prompter,
    { name: "APNS_TEAM_ID", label: "Apple Team ID (APNS_TEAM_ID)", hidden: false, optional: !opts.requireApns },
    existing, opts);
  if (team.action === "skipped") {
    log("• Chưa đặt APNs: webhook vẫn xếp hàng, app vẫn poll được, chỉ chưa có push. Chạy lại script khi có key .p8.");
    return;
  }
  await askSecret(prompter,
    { name: "APNS_KEY_ID", label: "APNs Key ID (APNS_KEY_ID)", hidden: false }, existing, opts);
  if (existing.has("APNS_KEY_P8") && opts.keepExistingSecrets) {
    log("✓ APNS_KEY_P8: đã có trên Cloudflare, giữ nguyên");
    return;
  }
  if (existing.has("APNS_KEY_P8")) {
    const answer = (await prompter.ask("APNS_KEY_P8 đã có trên Cloudflare. Giữ nguyên? [Y/n] ")).trim().toLowerCase();
    if (answer === "" || answer === "y" || answer === "yes") {
      log("✓ APNS_KEY_P8: giữ nguyên");
      return;
    }
  }
  for (let attempt = 1; attempt <= 3; attempt++) {
    const path = (await prompter.ask("Đường dẫn file APNs .p8 trên máy này (APNS_KEY_P8): ")).trim()
      .replace(/^~(?=\/)/, process.env.HOME ?? "~");
    let content = null;
    try { content = readFileSync(path, "utf8"); } catch { /* báo bên dưới */ }
    if (content === null) {
      log(`✗ Không đọc được file .p8 ở đường dẫn vừa nhập.${attempt < 3 ? " Nhập lại giúp em." : ""}`);
      continue;
    }
    const problem = validateSecretValue("APNS_KEY_P8", content);
    if (problem) {
      log(`✗ ${problem}${attempt < 3 ? " Chọn file khác giúp em." : ""}`);
      continue;
    }
    await putSecret("APNS_KEY_P8", content.trim());
    return;
  }
  throw new DeployError("Chưa đặt được APNS_KEY_P8 sau 3 lần thử — dừng. Chạy lại script để thử tiếp.");
}

async function healthCheck(baseURL, opts) {
  const attempts = Math.max(1, parseInt(process.env.RELAY_HEALTH_ATTEMPTS ?? "12", 10) || 12);
  const delayMs = Math.max(0, parseInt(process.env.RELAY_HEALTH_DELAY_MS ?? "5000", 10) || 0);
  let lastProblem = "chưa gọi được /health";
  for (let attempt = 1; attempt <= attempts; attempt++) {
    try {
      const response = await fetch(`${baseURL}/health`, {
        signal: AbortSignal.timeout(10_000),
        headers: { accept: "application/json" },
      });
      const health = await response.json().catch(() => null);
      const verdict = healthVerdict(health, { requireApns: opts.requireApns });
      if (response.ok && verdict.ok) {
        log(`✓ Health-check đạt: ${baseURL}/health ready=true` +
          (verdict.apnsConfigured ? ", APNs đã cấu hình" : ", APNs CHƯA cấu hình (chưa có push)"));
        return verdict;
      }
      lastProblem = `HTTP ${response.status}, ${verdict.problems.join("; ") || "chưa ready"}`;
    } catch (error) {
      lastProblem = `không gọi được /health (${error?.cause?.code ?? error?.name ?? "lỗi mạng"})`;
    }
    if (attempt < attempts) {
      log(`… Health-check lần ${attempt}/${attempts} chưa đạt (${lastProblem}), chờ rồi thử lại`);
      await new Promise((r) => setTimeout(r, delayMs));
    }
  }
  throw new DeployError(
    `Deploy đã chạy nhưng health-check chưa đạt sau ${attempts} lần: ${lastProblem}. ` +
    `Mở ${baseURL}/health xem mục configured nào còn false, sửa rồi chạy lại script (idempotent).`, 3);
}

function printPlan(toml, opts) {
  const ids = getKvBindingIds(toml);
  log("Kế hoạch deploy relay (dry-run — không chạm Cloudflare, không hỏi secret):");
  log(`- Worker: ${workerName(toml)} (wrangler.toml)`);
  for (const binding of KV_BINDINGS) {
    const id = ids[binding];
    log(`- KV ${binding}: ${id && !PLACEHOLDER.test(id)
      ? `dùng lại id ${id} trong wrangler.toml`
      : "chưa có id — sẽ tìm namespace cũ theo tên, không thấy mới tạo, rồi điền id vào wrangler.toml"}`);
  }
  log("- Secret sẽ đặt qua prompt ẩn: FB_APP_ID, FB_APP_SECRET, FB_VERIFY_TOKEN, RELAY_API_KEY" +
    (opts.skipApns ? " (bỏ qua APNs)" : ", APNS_TEAM_ID, APNS_KEY_ID, APNS_KEY_P8 (từ file .p8)"));
  log("- Sau đó: wrangler deploy + health-check /health tới khi ready=true.");
  log("Chạy thật: npm run deploy:one-touch  (checklist đầy đủ: DEPLOY-CHECKLIST.vi.md)");
}

function printNextSteps(baseURL) {
  log("");
  log("Xong phần Cloudflare. Các giá trị dán sang Meta App / app:");
  log(`- Địa chỉ relay (nhập trong app):        ${baseURL}`);
  log(`- Webhook callback (Meta → Webhooks):    ${baseURL}/facebook/webhook`);
  log(`- OAuth redirect URI (Facebook Login):   ${baseURL}/facebook/oauth/callback`);
  log("- Verify token + khoá relay: đúng giá trị vừa nhập/tự sinh ở trên (script không lưu).");
  log("Bước tiếp theo từng màn hình: DEPLOY-CHECKLIST.vi.md (Meta App, Webhook, OAuth, App Review, APNs).");
}

const HELP = `Swiftgram Relay — deploy một chạm
  npm run deploy:one-touch     chạy thật (xác nhận + prompt ẩn cho secret)
  npm run deploy:dry-run       chỉ xem kế hoạch
Tuỳ chọn:
  --yes                        bỏ qua bước gõ xác nhận DEPLOY
  --keep-existing-secrets      secret đã có thì giữ nguyên, không hỏi
  --skip-apns                  không đặt APNs lần này (chưa có push)
  --require-apns               health-check bắt buộc APNs đã cấu hình
  --skip-tests                 bỏ qua chạy test relay trước deploy
  --url <https://...>          địa chỉ relay để health-check (custom domain)
  --health-only --url <...>    chỉ health-check, không deploy
Checklist: DEPLOY-CHECKLIST.vi.md`;

export async function main(argv = process.argv.slice(2)) {
  const opts = parseArgs(argv);
  if (opts.help) { log(HELP); return 0; }

  if (!existsSync(TOML_PATH) || !existsSync(join(RELAY_DIR, "src", "index.js"))) {
    throw new DeployError("Không thấy relay/wrangler.toml hoặc relay/src/index.js — chạy script từ thư mục relay.");
  }
  const toml = readFileSync(TOML_PATH, "utf8");
  getKvBindingIds(toml); // fail sớm nếu cấu hình KV sai

  if (opts.dryRun) { printPlan(toml, opts); return 0; }
  if (opts.healthOnly) { await healthCheck(opts.url, opts); return 0; }

  const prompter = new Prompter();
  try {
    log("[1/6] Kiểm tra trước deploy");
    if (opts.skipTests) {
      log("• Bỏ qua test theo --skip-tests");
    } else {
      const tests = await run(process.execPath, ["--test", "test/relay.test.js"]);
      if (tests.code !== 0) {
        process.stdout.write(tests.stdout);
        process.stderr.write(tests.stderr);
        throw new DeployError("Test relay chưa đạt — dừng, chưa deploy gì. Sửa test/code rồi chạy lại.");
      }
      log("✓ Test relay đạt");
    }

    log("[2/6] Đăng nhập Cloudflare");
    await ensureLoggedIn(prompter);

    if (!opts.yes) {
      const confirm = (await prompter.ask(
        "Script sẽ tạo/dùng lại KV, deploy Worker và đặt secret trên tài khoản Cloudflare vừa đăng nhập. " +
        "Gõ DEPLOY để tiếp tục: ")).trim();
      if (confirm !== "DEPLOY") throw new DeployError("Chưa xác nhận DEPLOY — dừng, chưa thay đổi gì trên Cloudflare.");
    }

    log("[3/6] KV namespace EVENTS/DEVICES");
    await ensureKvNamespaces(readFileSync(TOML_PATH, "utf8"));

    log("[4/6] Deploy Worker");
    const deployedURL = await deployWorker();
    const baseURL = opts.url ?? deployedURL;
    if (!baseURL) {
      throw new DeployError(
        "Đã deploy nhưng không xác định được địa chỉ relay để health-check. " +
        "Chạy lại với --url https://<worker>.<tài-khoản>.workers.dev (xem trong Cloudflare Dashboard → Workers).", 3);
    }

    log("[5/6] Secret (prompt ẩn — ký tự nhập không hiện trên màn hình)");
    await ensureSecrets(prompter, opts);

    log("[6/6] Health-check");
    await healthCheck(baseURL, opts);
    printNextSteps(baseURL);
    return 0;
  } finally {
    prompter.close();
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().then(
    (code) => { process.exitCode = code; },
    (error) => {
      process.stderr.write(`✗ ${error?.message ?? error}\n`);
      process.exitCode = error instanceof DeployError ? error.exitCode : 1;
    });
}
