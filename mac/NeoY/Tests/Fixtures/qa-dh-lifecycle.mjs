// Launch ONLY the linked fixture executable, never the installed Neo.app.
// Tests real Neo Personal login, release assets, Rust gateway and job protocol.
// A synthetic worker returns a fixed PNG. No provider, private photo or live seat.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import https from "node:https";
import net from "node:net";
import { once } from "node:events";
import { spawn, execFileSync } from "node:child_process";
import { createHash, createPublicKey, createHmac, randomBytes } from "node:crypto";
import { createRequire } from "node:module";
import assert from "node:assert/strict";
const req = createRequire(import.meta.url);
const { chromium } = req(process.env.NEO_PLAYWRIGHT || "playwright");
const [fixture] = process.argv.slice(2);
assert.equal(path.basename(fixture || ""), "StyleWorkshopFixture");

const host = "my.neo.qili2.com";
const temp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "neo-dh-qa-")));
const wait = (t) => new Promise((r) => setTimeout(r, t));
let children = [],
  proxy,
  browser;
async function port() {
  const s = net.createServer().listen(0, "127.0.0.1");
  await once(s, "listening");
  let p = s.address().port;
  await new Promise((r) => s.close(r));
  return p;
}
async function until(fn, label) {
  let last;
  for (let i = 0; i < 350; i++) {
    try {
      let x = await fn();
      if (x) return x;
    } catch (e) {
      last = e;
    }
    await wait(65);
  }
  throw Error("Timed out: " + label + (last ? " " + last.message : ""));
}
function start(exe, args) {
  let p = spawn(exe, args, {
    env: { ...process.env, NEO_HOME: path.join(temp, "neo-home") },
    stdio: ["ignore", "ignore", "pipe"],
  });
  p.stderr.on("data", () => {});
  children.push(p);
  return p;
}
const write = (name, val) => fs.writeFileSync(name, val, { mode: 0o600 });
try {
  fs.mkdirSync(path.join(temp, "neo-home"), { mode: 0o700 });
  write(path.join(temp, "neo-home", "layout-v1"), "1\n");
  const p = await port(),
    edge = await port(),
    backend = await port();
  assert.equal(new Set([p, edge, backend]).size, 3);
  const state = path.join(temp, "state"),
    auth = path.join(temp, "auth"),
    otp = path.join(auth, "otp");
  for (const f of [state, path.join(state, "uploads"), auth, otp]) fs.mkdirSync(f, { mode: 0o700 });
  const owner = randomBytes(24).toString("hex"),
    bridge = randomBytes(24).toString("hex"),
    k = randomBytes(32),
    id = "fictional",
    code = "012345",
    gatewayKey = path.join(auth, "dots-upstream.key");
  write(gatewayKey, randomBytes(32).toString("hex"));
  write(path.join(otp, "dots-code-key"), k.toString("hex"));
  write(
    path.join(otp, "dots-once.json"),
    JSON.stringify({
      id,
      expiresAt: Date.now() + 119000,
      failures: 0,
      mac: createHmac("sha256", k)
        .update(id + ":" + code)
        .digest("hex"),
    }),
  );
  write(
    path.join(auth, "policy.json"),
    JSON.stringify({ enabled: true, publicFiles: [], privateMounts: [] }),
  );

  // Use real browser/gateway/lab + real local supervisor. The only substituted
  // component is an explicit temporary bundled renderer; no provider is invoked.
  const resources = path.resolve(path.dirname(fixture), "../Resources");
  const ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].find((p) => fs.existsSync(p));
  assert(ffmpeg);
  const video = path.join(temp, "synthetic.mp4"),
    voice = path.join(temp, "synthetic.wav");
  execFileSync(ffmpeg, [
    "-v",
    "error",
    "-f",
    "lavfi",
    "-i",
    "color=c=blue:s=64x64:r=25",
    "-f",
    "lavfi",
    "-i",
    "sine=frequency=440:sample_rate=16000",
    "-t",
    "1",
    "-c:v",
    "libx264",
    "-c:a",
    "aac",
    video,
  ]);
  execFileSync(ffmpeg, ["-v", "error", "-i", video, "-vn", "-c:a", "pcm_s16le", voice]);
  const corrupt = path.join(temp, "corrupt.mp4");
  write(corrupt, "bad");
  const fake = path.join(resources, "fixture-job.py");
  write(
    fake,
    "import pathlib,shutil,subprocess,sys,time\nvideo,voice,out,budget,kind = sys.argv[1:]\nsubprocess.run([sys.executable,str(pathlib.Path(__file__).with_name('neo_dh_media.py')),video,voice,str(pathlib.Path(out).parent)],check=True)\npathlib.Path('launch-count').write_text('1')\npathlib.Path('budget.txt').write_text(budget)\ntime.sleep(4)\nshutil.copyfile(video,out) if kind == 'valid' else pathlib.Path(out).write_text('not a movie')\n",
  );
  const methods = ["valid", "bad"].map((kind) => ({
    id: "fixture-" + kind,
    name: "Synthetic " + kind,
    family: "lip_sync",
    provider: "hf",
    runs_on: "isolated local test",
    free: false,
    usd_per_output_second: 0.0034,
    keeps_background: true,
    needs: ["video", "voice"],
    pros: [],
    cons: [],
    max_voice_s: 120,
    argv: ["python3", "{scripts}/fixture-job.py", "{video}", "{voice}", "{out}", "{budget_usd}", kind],
  }));
  write(path.join(resources, "DigitalHumanMethods.json"), JSON.stringify({ methods }));
  let hostProc = start(fixture, [auth, "" + p, "" + edge]);
  const records = [];
  const gate = (url, method, headers, data) =>
    new Promise((ok, bad) => {
      const request = http.request(
        {
          host: "127.0.0.1",
          port: p,
          path: url,
          method,
          headers: { host, "cf-ray": "fictional-art", ...headers },
        },
        (response) => {
          response.resume();
          ok(response.statusCode);
        },
      );
      request.on("error", bad);
      request.end(data);
    });
  await until(
    async () =>
      (await gate("/digital-human/", "GET", {
        "Sec-Fetch-Mode": "navigate",
        "Sec-Fetch-Dest": "document",
      })) === 303,
    "Native gateway login boundary",
  );
  const key = path.join(temp, "key"),
    cert = path.join(temp, "cert");
  execFileSync(
    "/usr/bin/openssl",
    [
      "req",
      "-new",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-x509",
      "-keyout",
      key,
      "-out",
      cert,
      "-days",
      "1",
      "-subj",
      "/CN=" + host,
    ],
    { stdio: "ignore" },
  );
  const pem = fs.readFileSync(cert);
  let lost = false,
    loseNext = false;
  proxy = https.createServer({ key: fs.readFileSync(key), cert: pem }, (r, s) => {
    const h = { ...r.headers, host, "cf-ray": "style-workshop-fixture" };
    if (h.origin === "https://" + host + ":" + proxy.address().port) h.origin = "https://" + host;
    const up = http.request(
      { hostname: "127.0.0.1", port: p, path: r.url, method: r.method, headers: h },
      (out) => {
        records.push([r.method, r.url, out.statusCode]);
        if (loseNext && r.url.endsWith("/api/command") && out.statusCode === 200) {
          loseNext = false;
          lost = true;
          out.resume();
          s.destroy();
          return;
        }
        const hdr = { ...out.headers };
        if (hdr["content-security-policy"])
          hdr["content-security-policy"] = hdr["content-security-policy"].replaceAll(
            "https://" + host + "/digital-human/api/",
            "https://" + host + ":" + proxy.address().port + "/digital-human/api/",
          );
        s.writeHead(out.statusCode, hdr);
        out.pipe(s);
      },
    );
    up.on("error", () => s.destroy());
    r.pipe(up);
  });
  proxy.listen(0, "127.0.0.1");
  await once(proxy, "listening");
  const base = "https://" + host + ":" + proxy.address().port;
  const pin = createHash("sha256")
    .update(createPublicKey(pem).export({ type: "spki", format: "der" }))
    .digest("base64");
  browser = await chromium.launch({
    executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    args: [
      "--disable-background-networking",
      "--no-proxy-server",
      "--host-resolver-rules=MAP " + host + " 127.0.0.1",
      "--ignore-certificate-errors-spki-list=" + pin,
    ],
  });
  const ctx = await browser.newContext({
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 1,
    isMobile: true,
    hasTouch: true,
  });
  await ctx.route("**/*", (route) =>
    route
      .request()
      .url()
      .startsWith(base + "/") || route.request().url().startsWith("blob:")
      ? route.continue()
      : route.abort(),
  );
  const page = await ctx.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));

  await page.goto(base + "/digital-human/");
  await page.locator("input[name=code]").fill(code);
  await page.locator("input[name=code]").evaluate((e) => e.form.requestSubmit());
  await page.waitForFunction(() => typeof window.neoDigitalHuman?.get_state === "function");
  await until(
    async () => page.evaluate(() => window.neoDigitalHuman.get_state()).catch(() => false),
    "signed page data",
  );
  const invoke = (method, args) =>
    page.evaluate(async ([m, a]) => window.neoDigitalHuman[m](a), [method, args]);
  const v = await invoke("add_source", { path: video, kind: "video" }),
    a = await invoke("add_source", { path: voice, kind: "voice" });
  const bad = await invoke("add_source", { path: corrupt, kind: "video" });
  const runArgs = {
    method: "fixture-valid",
    video: v.id,
    voice: a.id,
    request_id: "10000000-0000-4000-8000-000000000001",
    confirm_cost_usd: 0.5,
  };
  await assert.rejects(invoke("start_run", { ...runArgs, video: bad.id }), /.+/);
  await assert.rejects(invoke("start_run", { ...runArgs, confirm_cost_usd: 0.01 }), /预算不足/);
  const quote = await invoke("list_methods", { video: v.id, voice: a.id });
  assert.equal(quote[0].estimate.budget_usd, 0.5);
  await page.locator("#pick-video").selectOption(v.id);
  await page.locator("#pick-voice").selectOption(a.id);
  await page.locator("#pick-method").selectOption("fixture-valid");
  assert((await page.locator("#estimate").textContent()).includes("$0.50"));
  loseNext = true;
  await assert.rejects(invoke("start_run", runArgs));
  assert(lost);
  const returned = await invoke("start_run", runArgs);
  const run = returned.id;
  // Browser/gateway restart while local attempt processes sleep; recover via
  // the durable run+attempt, not by re-invoking the mocked renderer.
  hostProc.kill("SIGKILL");
  await once(hostProc, "exit");
  hostProc = start(fixture, [auth, "" + p, "" + edge]);
  await until(
    async () =>
      (await gate("/digital-human/", "GET", {
        "Sec-Fetch-Mode": "navigate",
        "Sec-Fetch-Dest": "document",
      })) === 303,
    "fixture restarted",
  );
  await page.reload();
  await until(
    async () => (await invoke("get_state")).runs?.some((r) => r.id === run && r.status === "done"),
    "durable completion after gateway crash",
  );
  let uiState = await invoke("get_state");
  assert.equal(uiState.runs.length, 1);
  const directory = path.join(temp, "neo-home", "data", "app", "digital-human", "runs", run);
  assert.equal(fs.readFileSync(path.join(directory, "budget.txt"), "utf8"), "0.50");
  assert.equal(fs.readFileSync(path.join(directory, "launch-count"), "utf8"), "1");
  const normalized = JSON.parse(fs.readFileSync(path.join(directory, "normalized", "receipt.json")));
  assert.equal(normalized.video.frames, 25);
  assert.equal(normalized.voice.codec, "mp3");
  const normalizedRun = uiState.runs.find((r) => r.id === run);
  assert.equal(normalizedRun.normalized_input.video_bytes, normalized.video.bytes);
  assert.equal(normalizedRun.normalized_input.voice_codec, "MP3");
  const again = await invoke("start_run", runArgs);
  assert.equal(again.id, run);
  await assert.rejects(invoke("start_run", { ...runArgs, prompt: "changed" }), /提交 ID/);
  const badRun = await invoke("start_run", {
    ...runArgs,
    method: "fixture-bad",
    request_id: "20000000-0000-4000-8000-000000000002",
  });
  try {
    await until(
      async () =>
        (await invoke("get_state")).runs?.some(
          (r) => r.id === badRun.id && ["failed", "interrupted"].includes(r.status),
        ),
      "corrupt result rejected",
    );
  } catch (e) {
    console.log(
      "fixture bad run",
      badRun.id,
      "states",
      (await invoke("get_state")).runs.map((r) => ({ id: r.id, status: r.status })),
    );
    const f = path.join(temp, "neo-home", "data", "app", "digital-human", "lab.json");
    if (fs.existsSync(f))
      console.log(
        "persisted",
        JSON.parse(fs.readFileSync(f)).runs.map((r) => ({
          id: r.id,
          status: r.status,
          error: r.error,
          attempt: r.local_attempt,
        })),
      );
    throw e;
  }
  uiState = await invoke("get_state");
  assert.equal(uiState.runs.find((r) => r.id === badRun.id).status, "interrupted");
  assert.equal(errors.length, 0, errors.join("; "));
  console.log(
    "PASS signed 390px browser -> actual lab/supervisor; invalid input/budget rejected; dropped reply dedup; original result recovered after gateway crash; $0.50 exact budget; corrupt result never done; no provider.",
  );
} finally {
  await browser?.close();
  proxy?.closeAllConnections();
  proxy?.close();
  for (const c of children) c.kill("SIGTERM");
  await wait(200);
  fs.rmSync(temp, { recursive: true, force: true });
}
