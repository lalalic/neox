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
assert(process.env.NEO_ATLAS_CACHE, "validated private FrameAtlas cache required");
const [fixture, bin] = process.argv.slice(2);
assert.equal(path.basename(fixture || ""), "StyleWorkshopFixture");
assert(path.isAbsolute(bin));
const host = "my.neo.qili2.com";
const temp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "neo-art-qa-")));
const home = path.join(temp, "neo-home"),
  support = path.join(home, "data", "app");
fs.mkdirSync(support, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(home, "layout-v1"), "1\n", { mode: 0o600 });
const atlas = path.join(support, "style-workshop-atlas");
fs.cpSync(process.env.NEO_ATLAS_CACHE, atlas, { recursive: true });
fs.chmodSync(atlas, 0o700);
for (const file of fs.readdirSync(atlas)) fs.chmodSync(path.join(atlas, file), 0o600);
const original = JSON.parse(fs.readFileSync(path.join(atlas, "catalog.json")));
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
  for (let i = 0; i < 200; i++) {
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
  let p = spawn(exe, args, { env: { ...process.env, NEO_HOME: home }, stdio: ["ignore", "ignore", "pipe"] });
  p.stderr.on("data", () => {});
  children.push(p);
  return p;
}
const write = (name, val) => fs.writeFileSync(name, val, { mode: 0o600 });
try {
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
  write(path.join(state, "owner.key"), owner);
  write(path.join(state, "bridge.key"), bridge);
  let ledger = path.join(state, "seed.json");
  write(ledger, JSON.stringify({ version: 2, seats: [] }));
  execFileSync(path.join(bin, "neos-store"), ["import", ledger, path.join(state, "neos.db")], {
    stdio: "ignore",
  });
  start(path.join(bin, "neos-service"), [state, "" + backend, "" + edge, gatewayKey]);
  const org = "http://127.0.0.1:" + backend,
    body = (v, h = {}) => ({
      method: "POST",
      headers: { "Content-Type": "application/json", ...h },
      body: JSON.stringify(v),
    });
  await until(async () => (await fetch(org + "/health")).ok, "Rust service");
  const op = async (route, v) => {
    let r = await fetch(org + "/private/" + route, body(v, { Authorization: "Dot " + bridge }));
    assert.equal(r.status, 200);
    return r.json();
  };
  const reg = await op("register", {
    requestId: "art-seed",
    workers: Array.from({ length: 5 }, (_, i) => ({ label: "QA " + i, worker: "/root/synthetic_art_" + i })),
  });
  const worker = reg.workers[0];
  const { session } = await (await fetch(org + "/owner/login", body({ key: owner }, { Origin: org }))).json();
  const oh = { Authorization: "Seat " + session, Origin: org };
  const {
    id: seatId,
    slot,
    generation,
  } = (await (await fetch(org + "/owner/state", { headers: oh })).json()).seats[0];
  assert.equal(
    (await fetch(org + "/owner/mode", body({ seatId, slot, generation, mode: "api" }, oh))).status,
    200,
  );
  let seq = 0;
  const tool = (name, arg) =>
    op("tool", {
      name,
      arguments: { seatId: worker.seatId, runId: worker.runId, requestId: "fixture-" + ++seq, ...arg },
    });
  const poll = () => tool("dot.ask-questions", { action: "api-poll" });
  assert.equal((await poll()).status, "api-idle");
  start(fixture, [auth, "" + p, "" + edge]);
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
      (await gate("/style-workshop/", "GET", {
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
        if (loseNext && r.url.endsWith("/api/generate") && out.statusCode === 202) {
          loseNext = false;
          lost = true;
          out.resume();
          s.destroy();
          return;
        }
        const hdr = { ...out.headers };
        if (hdr["content-security-policy"])
          hdr["content-security-policy"] = hdr["content-security-policy"].replaceAll(
            "https://" + host + "/style-workshop/api/",
            "https://" + host + ":" + proxy.address().port + "/style-workshop/api/",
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
  // The domain root is a browser-only launcher; machine GET / remains MCP discovery.
  await page.goto(base + "/");
  assert(page.url().includes("/personal/login"));
  assert.equal(await page.locator("input[name=return]").inputValue(), "/apps/");
  await page.locator("input[name=code]").fill(code);
  await page.locator("input[name=code]").evaluate((e) => e.form.requestSubmit());
  await page.getByRole("heading", { name: "Neo 小程序" }).waitFor();
  assert.equal(new URL(page.url()).pathname, "/apps/");
  const cards = await page.locator("a.app").evaluateAll((els) => els.map(x=>x.getAttribute("href")));
  assert.deepEqual(cards, ["/style-workshop/","/digital-human/","/sprite-studio/","/sprite-studio/live/","/recording-plan/","/dots","/dashboard/"]);
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  // Static launcher has no connect-src; prove machine discovery from the
  // isolated native gateway without weakening that policy.
  const root = await new Promise((resolve,reject) => {
    http.get({host:"127.0.0.1",port:p,path:"/",headers:{host,"cf-ray":"fixture"}}, res => {
      let data = ""; res.on("data", b => data += b);
      res.on("end", () => resolve({status:res.statusCode,data:JSON.parse(data)}));
    }).on("error",reject);
  });
  assert.equal(root.status, 200);
  assert.equal(root.data.mcp_endpoint, "/mcp");
  assert.equal(await gate("/apps/","GET",{}), 403);
  assert(await page.evaluate(async()=>{try{await fetch("/");return false}catch{return true}}));
  assert.equal(await page.locator("a.app").first().evaluate(el=>getComputedStyle(el).display),"grid");
  await page.locator('a.app[href="/style-workshop/"]').click();
  await page.locator(".card").first().waitFor();
  console.log("PASS domain home signed in, seven app cards, responsive CSS, existing MCP discovery, no extra login");
  assert.equal(await page.locator("#tabs button").count(), 6);
  let titles = new Set(),
    seenThumbnails = new Set();
  for (const name of await page.locator("#tabs button").allTextContents()) {
    await page.getByRole("button", { name, exact: true }).click();
    for (const t of await page.locator(".card b").allTextContents()) titles.add(t);
    const images = await page.locator(".card img").evaluateAll(async (imgs) => {
      for (const img of imgs) {
        img.loading = "eager";
        await img.decode();
      }
      return imgs.map((img) => ({ src: img.src, width: img.naturalWidth }));
    });
    assert(images.every((i) => i.width > 0));
    images.forEach((i) => seenThumbnails.add(i.src));
  }
  assert.equal(titles.size, 32);
  assert.equal(seenThumbnails.size, 32);
  assert.deepEqual([...titles].sort(), original.styles.map((x) => x.name).sort());
  const double = original.styles.find((x) => x.images.length === 2);
  await page.getByRole("button", { name: double.group, exact: true }).click();
  await page.getByRole("button", { name: double.name + "，FrameAtlas 原始样片", exact: true }).click();
  assert.equal(await page.locator("#lookExamples img").count(), 2);
  await page.locator("#lookExamples img").evaluateAll(async (imgs) => {
    for (const img of imgs) await img.decode();
  });
  await page.locator("#example").selectOption("1");
  assert((await page.locator("#prompt").inputValue()).startsWith(double.scenes[1]));
  assert(await page.locator("#generate").isEnabled());
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await page.getByRole("button", { name: original.styles[0].group, exact: true }).click();
  await page
    .getByRole("button", { name: original.styles[0].name + "，FrameAtlas 原始样片", exact: true })
    .click();
  assert(await page.locator("#generate").isDisabled());
  await page.locator("#scene").fill("一只戴绿围巾的猫坐在木桥上。");
  assert((await page.locator("#prompt").inputValue()).includes("木桥"));
  assert((await page.locator("#prompt").inputValue()).startsWith(original.styles[0].recipe));
  assert.equal(records.filter((r) => r[1].endsWith("/api/generate")).length, 0);
  const policy = await page.evaluate(async () => {
    const r = await fetch("./api/generate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}",
    });
    return r.status;
  });
  assert.equal(policy, 403);
  for (const [cookie, origin, expected] of [
    ["", "https://" + host, 401],
    ["dummy", "https://other.invalid", 403],
  ]) {
    const z = await gate(
      "/style-workshop/api/generate",
      "POST",
      {
        "content-type": "application/json",
        "content-length": 2,
        Origin: origin,
        Cookie: cookie,
        "sec-fetch-site": origin.includes("other") ? "cross-site" : "same-origin",
        "sec-fetch-dest": "empty",
        "sec-fetch-mode": "cors",
        "x-neo-style": "art-v1",
      },
      "{}",
    );
    assert.equal(z, expected);
  }
  const count = () =>
    Number(
      execFileSync("/usr/bin/sqlite3", [path.join(state, "neos.db"), "select count(*) from api_responses"], {
        encoding: "utf8",
      }).trim(),
    );
  const pic64 = await page.evaluate(() => {
    const c = document.createElement("canvas");
    c.width = 72;
    c.height = 64;
    let x = c.getContext("2d");
    x.fillStyle = "#f4dd84";
    x.fillRect(0, 0, 72, 64);
    x.fillStyle = "#335143";
    x.fillRect(10, 10, 35, 35);
    return c.toDataURL("image/png").split(",")[1];
  });
  const img = Buffer.from(pic64, "base64");
  const drive = async (ref, bad = false) => {
    let j = await until(async () => (await poll()).job, "synthetic worker claim");
    let scope = j.fileAuthorization;
    assert(scope.outputPath.startsWith(fs.realpathSync(state) + "/style-workshop/"));
    assert.equal(scope.purpose, "style-workshop-image");
    assert.equal(scope.provider, "openai-imagegen");
    assert.equal(scope.references.length, ref ? 1 : 0);
    if (ref) assert.equal(Buffer.compare(fs.readFileSync(scope.references[0].path), img), 0);
    fs.writeFileSync(scope.outputPath, bad ? Buffer.from("not an image") : img, { mode: 0o600 });
    await tool("dot.report", {
      api: { kind: "completed", text: "fixture", responseId: j.responseId, leaseId: j.leaseId },
    });
  };
  loseNext = true;
  await page.locator("#generate").click();
  await page.locator("#retry").waitFor();
  assert(lost, JSON.stringify({post:records.filter(r=>r[1].endsWith("/api/generate")),message:await page.locator("#msg").textContent()}));
  assert.equal(count(), 1);
  await page.locator("#retry").click();
  await until(() => records.some((r) => r[1].endsWith("/api/status") && r[2] === 200), "admission readback");
  await page.reload();
  await page.locator(".card").first().waitFor();
  await drive(false);
  await page.locator("#output").waitFor();
  assert.equal(count(), 1);
  assert.equal(await page.locator("#image").evaluate((i) => i.naturalWidth), 72);
  const dl = page.waitForEvent("download");
  await page.locator("#save").click();
  assert.equal((await dl).suggestedFilename(), "neo-style.png");
  await page.locator("#scene").fill("");
  await page.locator("#photo").setInputFiles({ name: "handmade.png", mimeType: "image/png", buffer: img });
  await page.locator("#photoBox").waitFor();
  assert.equal(count(), 1);
  await page.locator("#generate").click();
  await drive(true, true);
  await page.waitForFunction(() => document.querySelector("#msg").textContent.includes("没有有效图片"));
  assert.equal(count(), 2);
  assert(await page.locator("#output").isHidden());
  // Owner explicitly retries a failed generation: one new job, same reference.
  await page.locator("#generate").click();
  await drive(true);
  await page.locator("#output").waitFor();
  assert.equal(count(), 3);
  // Unacknowledged accepted request, still-open suspended tab, server TTL passed.
  // A stale retry must never issue generate again, even if the server no longer remembers this key.
  loseNext = true;
  await page.locator("#generate").click();
  await page.locator("#retry").waitFor();
  assert.equal(count(), 4);
  await drive(true);
  const generates = records.filter((r) => r[1].endsWith("/api/generate")).length;
  await page.evaluate(() => {
    const old = Date.now.bind(Date);
    Date.now = () => old() + 25 * 3600_000;
  });
  await page.locator("#retry").click();
  await page.waitForFunction(() => document.querySelector("#msg").textContent.includes("重试期限已过"));
  assert(await page.locator("#retry").isHidden());
  assert.equal(records.filter((r) => r[1].endsWith("/api/generate")).length, generates);
  assert.equal(count(), 4);
  assert.equal(
    await gate("/style-workshop/thumb/1-1.webp", "GET", {
      "sec-fetch-site": "same-origin",
      "sec-fetch-dest": "image",
    }),
    401,
  );
  assert.equal(
    await gate("/style-workshop/api/catalog", "GET", {
      "sec-fetch-site": "cross-site",
      "sec-fetch-dest": "empty",
      "x-neo-style": "art-v1",
    }),
    403,
  );
  fs.renameSync(atlas, atlas + "-withheld");
  await page.reload();
  await page.locator("#catalogError").waitFor();
  assert(await page.locator("#generate").isDisabled());
  assert.equal(await page.locator(".card").count(), 0);
  assert((await page.locator("#catalogError").textContent()).includes("FrameAtlas"));
  fs.renameSync(atlas + "-withheld", atlas);
  assert.equal(errors.length, 0, errors.join("; "));
  assert(!records.some((x) => x[1].includes("/files/")));
  console.log(
    "PASS 390×844 Chromium: actual bundled route + Neo Personal login + Rust + synthetic seat; actual FrameAtlas 32 names/33 decoded thumbnails, scene prompts, missing cache denied; text, photo, scoped files, cross-origin/unsigned rejection, lost receipt retry -> one admission, valid PNG download, invalid result rejected, expired retry issues no second POST. No provider call.",
  );
} finally {
  await browser?.close();
  proxy?.closeAllConnections();
  proxy?.close();
  for (const c of children) c.kill("SIGTERM");
  await wait(200);
  fs.rmSync(temp, { recursive: true, force: true });
}
