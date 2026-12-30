import { loadCatalog } from "./looks.mjs";
const $ = (s) => document.getElementById(s);
let looks = [],
  groups = [];
let style = null,
  photo = null,
  revision = 0,
  group = null,
  custom = false,
  attempt = null,
  strictBusy = false,
  reading = false,
  view = null;
const hold = "neo.style.pending.v1";
function saveKey(k) {
  try {
    k ? sessionStorage.setItem(hold, k) : sessionStorage.removeItem(hold);
  } catch {}
}
const base = () => {
  if (!style) return "";
  const example = $("example").value;
  return [
    example === "" ? style.recipe : style.scenes[Number(example)],
    $("scene").value.trim() || (photo ? "保留参考照片的主体、构图和关键特征。" : ""),
    style.negative ? "避免：" + style.negative : "",
  ]
    .filter(Boolean)
    .join("\n");
};
function syncPrompt() {
  if (!custom) $("prompt").value = base();
  $("chosen").textContent = style?.name ?? "图鉴未加载";
  buttons();
}
function selectedLook() {
  $("lookNote").textContent = style.note;
  $("example").replaceChildren(
    new Option("通用画风（输入自己的场景）", ""),
    ...style.scenes.map((_, i) => new Option(`样片场景 ${i + 1} · ${style.caption}`, String(i))),
  );
  $("lookExamples").replaceChildren(
    ...style.images.map((im, i) => {
      const button = document.createElement("button"),
        img = document.createElement("img");
      button.type = "button";
      button.title = "套用这张样片的原始提示词";
      img.src = "./thumb/" + im.name;
      img.onerror = () => {
        $("catalogError").hidden = false;
        $("catalogError").textContent = "FrameAtlas 样片缓存不完整，请修复图鉴。";
      };
      img.alt = style.name + " · 样片 " + (i + 1);
      button.append(img);
      button.onclick = () => {
        $("example").value = String(i);
        custom = false;
        syncPrompt();
      };
      return button;
    }),
  );
  syncPrompt();
}
$("example").onchange = () => {
  custom = false;
  syncPrompt();
};
function buttons() {
  const tooLong = new TextEncoder().encode($("prompt").value).length > 6000;
  $("promptLimit").hidden = !tooLong;
  $("generate").disabled =
    !style ||
    reading ||
    strictBusy ||
    !(
      $("scene").value.trim() ||
      photo ||
      $("example").value !== "" ||
      (custom && $("prompt").value.trim())
    ) ||
    !$("prompt").value.trim() ||
    tooLong;
}
function render() {
  $("tabs").replaceChildren(
    ...groups.map((g) => {
      const b = document.createElement("button");
      b.type = "button";
      b.textContent = g;
      b.setAttribute("aria-pressed", String(group === g));
      b.onclick = () => {
        group = g;
        render();
      };
      return b;
    }),
  );
  $("cards").replaceChildren(
    ...looks
      .filter((x) => x.group === group)
      .map((l) => {
        const b = document.createElement("button"),
          c = document.createElement("img"),
          n = document.createElement("small"),
          t = document.createElement("b");
        b.type = "button";
        b.className = "card";
        b.setAttribute("aria-label", l.name + "，FrameAtlas 原始样片");
        b.setAttribute("aria-pressed", String(style === l));
        c.alt = l.name + " · FrameAtlas";
        c.src = "./thumb/" + l.images[0].name;
        c.onerror = () => {
          $("catalogError").hidden = false;
          $("catalogError").textContent = "FrameAtlas 样片缓存不完整，请修复图鉴。";
        };
        c.loading = "lazy";
        n.textContent = l.sourceID + " · " + l.group;
        t.textContent = l.name;
        b.append(c, n, t);
        b.onclick = () => {
          style = l;
          custom = false;
          selectedLook();
          render();
        };
        return b;
      }),
  );
}
$("scene").oninput = () => {
  syncPrompt();
};
$("prompt").oninput = () => {
  custom = true;
  buttons();
};
$("reset").onclick = () => {
  custom = false;
  syncPrompt();
};
function clearPhoto() {
  ++revision;
  reading = false;
  photo = null;
  $("photo").value = "";
  $("thumb").removeAttribute("src");
  $("photoBox").hidden = true;
  $("fileMessage").textContent = "";
  syncPrompt();
}
$("remove").onclick = clearPhoto;
$("photo").onchange = async () => {
  const file = $("photo").files?.[0];
  clearPhoto();
  if (!file) return;
  const rev = revision;
  reading = true;
  buttons();
  try {
    if (!["image/png", "image/jpeg", "image/webp"].includes(file.type) || file.size > 12 * 1024 ** 2)
      throw Error("请选择 12 MB 以内的 PNG、JPEG 或 WebP。");
    const pic = new Image(),
      url = URL.createObjectURL(file);
    try {
      pic.src = url;
      await pic.decode();
      if (!pic.naturalWidth || pic.naturalWidth * pic.naturalHeight > 42_000_000)
        throw Error("照片尺寸太大，请裁剪后重试。");
      const canvas = document.createElement("canvas");
      let s = Math.min(1, 1024 / Math.max(pic.naturalWidth, pic.naturalHeight));
      let uri;
      for (let i = 0; i < 8; i++) {
        canvas.width = Math.max(1, Math.round(pic.naturalWidth * s));
        canvas.height = Math.max(1, Math.round(pic.naturalHeight * s));
        canvas.getContext("2d").drawImage(pic, 0, 0, canvas.width, canvas.height);
        uri = canvas.toDataURL("image/png");
        if (uri.length < 1_398_100) break;
        s *= 0.77;
      }
      if (!uri || uri.length >= 1_398_100) throw Error("无法缩小参考图。");
      if (rev !== revision) return;
      photo = uri.split(",")[1];
      $("thumb").src = uri;
      $("photoBox").hidden = false;
      $("fileMessage").textContent = "已在本机缩小并移除原照片元数据。";
    } finally {
      URL.revokeObjectURL(url);
    }
  } catch (e) {
    if (rev === revision) $("fileMessage").textContent = e.message;
  } finally {
    if (rev === revision) {
      reading = false;
      syncPrompt();
    }
  }
};
async function call(op, fields) {
  let r;
  try {
    r = await fetch("./api/" + op, {
      method: "POST",
      credentials: "same-origin",
      redirect: "error",
      headers: { "content-type": "application/json", "x-neo-style": "art-v1" },
      body: JSON.stringify(fields),
      signal: AbortSignal.timeout(15000),
    });
  } catch {
    throw Error("暂时连不上 Neo，请重试同一次提交。");
  }
  if (!r.ok) {
    const terms = {
      401: "登录已过期，请刷新页面重新登录。",
      403: "当前页面没有操作权限。",
      404: "此任务不存在或已过期。",
      409: "这次提交尚未接收，或内容已更改。",
      413: "参考图太大。",
      422: "图片、描述或生成结果无效。",
      429: "当前队列或暂存空间已满。",
      503: "图像工作席位暂时不可用。",
    };
    let e = Error(terms[r.status] || "图像服务未能完成请求。");
    e.status = r.status;
    throw e;
  }
  return r.json();
}
const delay = (t) => new Promise((r) => setTimeout(r, t));
async function showResult(key) {
  const r = await call("result", { key });
  if (r.key !== key || r.status !== "completed" || !r.png || r.png.length > 7_000_000)
    throw Error("未收到有效成品。");
  const b = Uint8Array.from(atob(r.png), (c) => c.charCodeAt(0));
  let sha = [...new Uint8Array(await crypto.subtle.digest("SHA-256", b))]
    .map((x) => x.toString(16).padStart(2, "0"))
    .join("");
  if (sha !== r.sha256) throw Error("图片校验失败。");
  const uri = URL.createObjectURL(new Blob([b], { type: "image/png" }));
  const img = new Image();
  try {
    img.src = uri;
    await img.decode();
  } catch {
    URL.revokeObjectURL(uri);
    throw Error("生成结果不是可解码的图片。");
  }
  if (view) URL.revokeObjectURL(view);
  view = uri;
  $("image").src = uri;
  $("save").href = uri;
  $("output").hidden = false;
}
async function run(a, send) {
  if (strictBusy) return;
  // The server reaps idempotency records after 24h. Never replay an
  // unacknowledged upload near that boundary; a new drawing needs a new click.
  if (send) {
    const wallAge = Date.now() - a.wall,
      monoAge = performance.now() - a.monotonic;
    if (![wallAge, monoAge].every((n) => Number.isFinite(n) && n >= 0 && n < 23 * 3600_000)) {
      attempt = null;
      saveKey(null);
      $("retry").hidden = true;
      $("msg").textContent = "这次提交的重试期限已过，不会重新提交。如需再画，请点击生成。";
      buttons();
      return;
    }
  }
  attempt = a;
  strictBusy = true;
  buttons();
  $("retry").hidden = true;
  $("msg").textContent = send ? "正在提交…" : "正在查看任务…";
  try {
    if (send) {
      saveKey(a.key);
      let x = await call("generate", a.payload);
      if (x.key !== a.key) throw Error("提交回执不匹配。");
      a.accepted = true;
      saveKey(a.key);
    }
    for (let i = 0; i < 320; i++) {
      const r = await call("status", { key: a.key });
      if (r.key !== a.key) throw Error("任务不匹配。");
      if (r.status === "completed") {
        await showResult(a.key);
        $("msg").textContent = "已完成，可以保存 PNG。";
        attempt = null;
        saveKey(null);
        return;
      }
      if (r.status === "failed") {
        saveKey(null);
        attempt = null;
        $("msg").textContent =
          r.code === "invalid_image"
            ? "任务结束，但没有有效图片。可重新生成。"
            : "生成未完成。请检查工作席位后重新生成。";
        return;
      }
      if (r.status !== "working" && r.status !== "submitted") throw Error("任务状态未知。");
      $("msg").textContent = "已提交，正在排队或绘制…";
      await delay(i < 5 ? 1000 : 2300);
    }
    throw Error("等待较久，可以重新查看同一任务。");
  } catch (e) {
    $("msg").textContent = e.message;
    if (
      (e.status === 404 && a.accepted) ||
      (e.status === 409 && a.accepted && !a.payload) ||
      e.status === 422 ||
      e.status === 403
    ) {
      attempt = null;
      saveKey(null);
    } else if (!a.accepted && !a.payload) {
      attempt = null;
      saveKey(null);
    } else {
      $("retry").textContent = a.accepted ? "继续查看此任务" : "重试同一次提交";
      $("retry").hidden = false;
    }
  } finally {
    strictBusy = false;
    buttons();
  }
}
$("generate").onclick = () => {
  if (attempt) {
    $("msg").textContent = "请先重试或查看已有的提交，以免重复生成。";
    return;
  }
  if (view) {
    URL.revokeObjectURL(view);
    view = null;
    $("image").removeAttribute("src");
    $("save").removeAttribute("href");
    $("output").hidden = true;
  }
  const key = crypto.randomUUID();
  const payload = { key, style: style.id, prompt: $("prompt").value.trim(), png: photo };
  run({ key, payload, accepted: false, wall: Date.now(), monotonic: performance.now() }, true);
};
$("retry").onclick = () => {
  if (attempt) run(attempt, !attempt.accepted);
};
try {
  looks = await loadCatalog();
  groups = [...new Set(looks.map((x) => x.group))];
  style = looks[0];
  group = style.group;
  selectedLook();
  render();
} catch (e) {
  $("catalogError").hidden = false;
  $("catalogError").textContent = e.message;
  $("chosen").textContent = "图鉴不可用";
  buttons();
}
try {
  const key = sessionStorage.getItem(hold);
  if (key && /^[a-f0-9-]{36}$/.test(key)) run({ key, accepted: true }, false);
} catch {}
