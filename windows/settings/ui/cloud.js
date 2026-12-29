"use strict";
// 「网盘同步」: the personal dictionary and the configuration in the user's own cloud storages. The
// engine keeps the accounts and does all the talking.

let cloudState = null;       // null: engine not reachable
let cloudPoll = 0;
let cloudSeq = 0;
let cloudOpen = "";          // the storage whose details are shown
const cloudWaiting = new Map();
const cloudForm = { open: false, kind: "", asking: false, busy: false, signing: false };

const cloudKinds = {
  icloud: { name: "iCloud 云盘", glyph: '<path d="M7 18.5h10.2a3.8 3.8 0 0 0 .7-7.54 5.6 5.6 0 0 0-10.75-1.2A4.4 4.4 0 0 0 7 18.5Z"/>' },
  gdrive: { name: "Google Drive", glyph: '<path d="M9 4.5h6l6 10.5-3 4.5H6L3 15 9 4.5Zm0 0 6 10.5h6M15 4.5 6 19.5"/>' },
  webdav: { name: "WebDAV", glyph: '<rect x="3.5" y="4.5" width="17" height="6.5" rx="2"/><rect x="3.5" y="13" width="17" height="6.5" rx="2"/><path d="M7 7.8h.01M7 16.3h.01"/>' },
  folder: { name: "其他网盘的文件夹", glyph: '<path d="M3.5 7.5a2 2 0 0 1 2-2h4l2 2.5h7a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2v-9.5Z"/>' },
};

const cloudProblems = {
  auth: "账号或密码不对，或者登录已失效",
  forbidden: "网盘拒绝了访问",
  offline: "连不上网盘，请检查网络或代理",
  timeout: "网盘没有回应",
  tls: "网盘的安全证书有问题，没有连接",
  insecure: "请使用 https 地址（只有家里的设备可以用 http）",
  url: "这不是一个有效的地址",
  path: "找不到这个位置，请检查地址或文件夹",
  quota: "网盘空间满了",
  busy: "网盘暂时忙，稍后会再试",
  server: "网盘给出了看不懂的回答",
  api: "Google 那边还没有启用 Drive 接口",
  waiting: "这台电脑上还没有 iPhone 的 iCloud 文件夹",
  damaged: "有一个文件还没传完，稍后会再试",
  engine: "输入法引擎正忙，稍后会再试",
  disk: "这台电脑的磁盘写不进去",
  listen: "无法在本机接收登录结果",
  password: "同步密码不对，网盘里的内容是用另一个密码加密的",
  "password-typo": "同步密码抄错了，请再核对一遍",
  "no-client": "请在 iPhone 上登录 Google Drive",
};
const ago = (ms) => relativeTime(ms / 1000);
const cloudProblem = (code) => cloudProblems[code] || code || "没有成功";

function cloudCall(op, extra = {}) {
  return new Promise((resolve) => {
    const seq = ++cloudSeq;
    cloudWaiting.set(seq, resolve);
    send({ cmd: "cloud", op, seq, ...extra });
  });
}

function onCloudMessage(msg) {
  const resolve = cloudWaiting.get(msg.seq);
  cloudWaiting.delete(msg.seq);
  if (resolve) resolve(msg.result || {});
}

async function refreshCloud() {
  clearTimeout(cloudPoll);
  const answer = await cloudCall("get");
  cloudState = answer.ok ? answer : null;
  renderCloud();
  clearTimeout(cloudPoll);
  const quick = cloudForm.signing || (cloudState && cloudState.accounts.some((a) => a.busy));
  if (host && (cloudForm.open || syncPageVisible())) cloudPoll = setTimeout(refreshCloud, quick ? 1000 : 4000);
}

function cloudGlyph(kind) {
  const box = document.createElement("span");
  box.className = "device-glyph";
  box.innerHTML = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${cloudKinds[kind].glyph}</svg>`;
  return box;
}

function cloudRow(title, detail, ...rest) {
  const row = document.createElement("div");
  row.className = "row";
  const text = document.createElement("div");
  text.className = "text";
  text.innerHTML = '<div class="title"></div><div class="detail"></div>';
  text.firstChild.textContent = title;
  text.lastChild.textContent = detail;
  row.append(text, ...rest);
  return row;
}

// One storage: the row, and what belongs to it when it is open.
function cloudPlace(a) {
  const where = { webdav: `${hostOf(a.url)} · ${a.user}`, gdrive: a.email, folder: a.folder, icloud: "" }[a.kind];
  let detail = a.busy ? "正在同步…" : a.lastSync ? `${ago(a.lastSync)}同步过 · ${a.words.toLocaleString("zh-CN")} 个词` : "还没有同步过";
  if (!a.on) detail = "已在这台电脑上关闭";
  else if (a.error) detail = cloudProblem(a.error);
  const toggle = document.createElement("label");
  toggle.className = "switch";
  toggle.innerHTML = '<input type="checkbox"><span class="track"></span>';
  toggle.firstChild.checked = a.on;
  toggle.firstChild.setAttribute("aria-label", "在这台电脑上同步");
  toggle.firstChild.addEventListener("change", async (e) => { await cloudCall("on", { id: a.id, on: e.target.checked }); refreshCloud(); });
  const chevron = document.createElement("span");
  chevron.className = "chevron";
  chevron.innerHTML = '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="m4 6.2 4 4 4-4"/></svg>';
  const main = cloudRow(cloudKinds[a.kind].name, [where, detail].filter(Boolean).join(" · "), toggle, chevron);
  main.prepend(cloudGlyph(a.kind));
  const isOpen = cloudOpen === a.id;
  main.classList.add("link", "cloud-place");
  main.classList.toggle("open", isOpen);
  main.classList.toggle("problem", a.on && !!a.error);
  main.tabIndex = 0;
  main.setAttribute("role", "button");
  main.setAttribute("aria-expanded", String(isOpen));
  const flip = (e) => {
    if (e.target.closest(".switch") || (e.type === "keydown" && e.key !== "Enter" && e.key !== " ")) return;
    e.preventDefault();
    cloudOpen = isOpen ? "" : a.id;
    renderCloud();
  };
  main.addEventListener("click", flip);
  main.addEventListener("keydown", flip);
  const rows = [main];
  if (a.strangers) rows.push(cloudRow("有设备用的是另一个同步密码", "读不到它的内容。请在那台设备上输入这个网盘的同步密码。"));
  if (!isOpen) return rows;

  const others = a.devices.map((d) => `${d.name || "未命名"}（${ago(d.time)}）`).join("、");
  rows.push(cloudRow("其他设备", others || "还没有其他设备连上这个网盘"));

  const code = document.createElement("span");
  code.className = "cloud-code";
  code.textContent = a.password;
  rows.push(cloudRow("同步密码", "组里的设备会自动拿到。组外的设备连接同一个网盘时，要输入它。",
    code, smallButton("复制", () => { send({ cmd: "copy", text: a.password }); toast("已复制同步密码"); })));

  const off = smallButton("断开", () => {
    if (!off.classList.contains("confirm")) {
      off.classList.add("confirm");
      off.textContent = "确定断开";
      off.dataset.armed = "1";
      setTimeout(() => { delete off.dataset.armed; renderCloud(); }, 4000);
      return;
    }
    delete off.dataset.armed;
    cloudCall("disconnect", { id: a.id }).then(refreshCloud);
  }, "button destructive");
  const change = { webdav: "修改…", gdrive: "重新登录…" }[a.kind];
  const tools = cloudRow("", a.kind === "folder" ? "断开只影响这台电脑，网盘里的文件会留着。"
    : "断开后，组里的其他设备也会断开它，网盘里的文件会留着。只想在这台电脑上停用，请关闭上面的开关。",
    smallButton("立即同步", async () => { await cloudCall("now"); refreshCloud(); }),
    ...(change ? [smallButton(change, () => openCloud(a))] : []), off);
  tools.querySelector(".title").textContent = "这个网盘";
  rows.push(tools);
  rows.slice(1).forEach((row) => row.classList.add("cloud-more"));
  return rows;
}

function renderCloud() {
  const st = cloudState;
  const accounts = (st && st.accounts) || [];
  $("#page-sync").classList.toggle("cloud-on", accounts.length > 0);
  const add = cloudRow(accounts.length ? "再连一个网盘…" : "添加网盘…",
    "iCloud、Google Drive、WebDAV，或者 OneDrive 等网盘的文件夹。先加密再上传，网盘那边看不到内容。");
  const glyph = document.createElement("span");
  glyph.className = "device-glyph add";
  glyph.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg>';
  add.prepend(glyph);
  add.id = "cloud-add";
  add.classList.add("link");
  add.classList.toggle("disabled", !st);
  $(".title", add).classList.add("accent");
  add.tabIndex = 0;
  add.setAttribute("role", "button");
  add.addEventListener("click", () => openCloud());
  add.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); openCloud(); } });
  const card = $("#cloud-card");
  if (!card.querySelector("[data-armed]")) {
    const parts = () => $$("[tabindex], button, input", card);
    const focused = parts().indexOf(document.activeElement);
    card.replaceChildren(...accounts.flatMap(cloudPlace), add);
    if (focused >= 0 && parts()[focused]) parts()[focused].focus({ preventScroll: true });
  }
  if (cloudForm.open) followSignIn();
}

// ---------------------------------------------------------------- setting it up

function cloudNote(text, kind = "") {
  $("#cloud-note").textContent = text;
  $("#cloud-note").className = `ai-note ${kind}`;
}

function showCloudKind(kind) {
  const st = cloudState || {};
  cloudForm.kind = kind;
  cloudForm.asking = false;
  $$("#cloud-kinds button").forEach((b) => {
    b.setAttribute("aria-pressed", String(b.dataset.kind === kind));
    b.hidden = b.dataset.kind === "icloud" && (st.accounts || []).some((a) => a.kind === "icloud");   // there is only one
  });
  $$("#cloud-sheet [data-for]").forEach((e) => { e.hidden = !e.dataset.for.split(" ").includes(kind); });
  $("#cloud-again").hidden = true;
  const google = kind === "gdrive" && !st.canGoogle;
  $("#cloud-google-phone").hidden = !google;
  $("#cloud-google").hidden = kind !== "gdrive" || google;
  $("#cloud-no-icloud").hidden = kind !== "icloud" || st.hasICloud;
  $("#cloud-save").textContent = kind === "gdrive" ? "登录 Google" : "连接";
  $("#cloud-save").disabled = google;
  cloudNote("");
}

// `a`: an account to change; otherwise another one.
function openCloud(a = {}) {
  Object.assign(cloudForm, { open: true, busy: false, signing: false });
  $("#cloud-url").value = a.url || "";
  $("#cloud-user").value = a.user || "";
  $("#cloud-pass").value = "";
  $("#cloud-pass").placeholder = a.kind === "webdav" ? "留空表示不改" : "";
  $("#cloud-folder").value = "";
  $("#cloud-password").value = "";
  showCloudKind(a.kind || "webdav");
  $("#cloud-sheet").classList.add("open");
  refreshCloud();
}

function closeCloud() {
  if (!cloudForm.open) return;
  if (cloudForm.signing) cloudCall("signinCancel");
  Object.assign(cloudForm, { open: false, signing: false, asking: false });
  $("#cloud-sheet").classList.remove("open");
  refreshCloud();
}

function askCloudPassword() {
  cloudForm.asking = true;
  $$("#cloud-sheet [data-for]").forEach((e) => { e.hidden = e.dataset.for !== "password"; });
  $("#cloud-again").hidden = false;
  $("#cloud-save").textContent = "继续";
  $("#cloud-save").disabled = false;
  cloudNote("");
  $("#cloud-password").focus();
}

function cloudBusy(on) {
  cloudForm.busy = on;
  $("#cloud-save").disabled = on;
}

function cloudDone() {
  cloudNote("已连接，正在同步…", "good");
  refreshCloud();
  setTimeout(closeCloud, 900);
}

async function connectCloud() {
  if (cloudForm.busy) return;
  const kind = cloudForm.kind;
  if (kind === "gdrive" && !cloudForm.asking) {
    cloudBusy(true);
    const r = await cloudCall("signin");
    if (!r.ok) { cloudBusy(false); return cloudNote(cloudProblem(r.error), "bad"); }
    cloudForm.signing = true;
    cloudNote("请在浏览器里完成登录…");
    return refreshCloud();
  }
  const request = cloudForm.asking ? { password: $("#cloud-password").value.trim() } : { kind };
  if (cloudForm.asking && !request.password) return cloudNote("请输入同步密码", "bad");
  if (!cloudForm.asking && kind === "webdav") Object.assign(request, { url: $("#cloud-url").value.trim(), user: $("#cloud-user").value.trim(), pass: $("#cloud-pass").value });
  if (!cloudForm.asking && kind === "folder") request.folder = $("#cloud-folder").value.trim();
  if (request.kind === "webdav" && !request.url) return cloudNote("请填写地址", "bad");
  if (request.kind === "folder" && !request.folder) return cloudNote("请先选择文件夹", "bad");
  cloudBusy(true);
  cloudNote("正在连接…");
  const r = await cloudCall("connect", request);
  cloudBusy(false);
  if (!cloudForm.open) return;
  if (r.ok) return cloudDone();
  if (r.error === "need-password") return askCloudPassword();
  cloudNote(cloudProblem(r.error), "bad");
}

// The sign-in goes on in the browser; the answer is in the state.
function followSignIn() {
  const st = cloudState;
  if (!cloudForm.signing || !st || st.signIn) return;
  cloudForm.signing = false;
  cloudBusy(false);
  if (st.signInError) cloudNote(cloudProblem(st.signInError), "bad");
  else if (st.pending === "gdrive") askCloudPassword();
  else if (st.accounts.some((a) => a.kind === "gdrive")) cloudDone();
}

async function startCloudAgain(e) {
  const button = e.target;
  if (!button.classList.contains("confirm")) {
    button.classList.add("confirm");
    button.textContent = "确定清空网盘里的内容";
    setTimeout(() => { button.classList.remove("confirm"); button.textContent = "忘记密码，重新开始"; }, 4000);
    return;
  }
  cloudBusy(true);
  cloudNote("正在清空…");
  const r = await cloudCall("again");
  cloudBusy(false);
  if (r.ok) cloudDone();
  else cloudNote(cloudProblem(r.error), "bad");
}

function setupCloud() {
  $$("#cloud-kinds button").forEach((b) => b.addEventListener("click", () => { if (!cloudForm.busy) showCloudKind(b.dataset.kind); }));
  $$("[data-dav]").forEach((b) => b.addEventListener("click", () => { $("#cloud-url").value = b.dataset.dav; $("#cloud-user").focus(); }));
  $("#cloud-pick").addEventListener("click", async () => {
    const r = await cloudCall("pick");
    if (r.folder) $("#cloud-folder").value = r.folder;
  });
  $("#cloud-save").addEventListener("click", connectCloud);
  $("#cloud-again").addEventListener("click", startCloudAgain);
  $("#cloud-close").addEventListener("click", closeCloud);
  $("#cloud-sheet").addEventListener("click", (e) => { if (e.target.id === "cloud-sheet") closeCloud(); });
  $("#cloud-sheet").addEventListener("keydown", (e) => { if (e.key === "Enter" && e.target.matches("input")) connectCloud(); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeCloud(); });
}
