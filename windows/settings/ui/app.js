"use strict";
// 月影输入法 settings page. Talks to AYIMESettings.exe through WebView2 messages;
// everything it changes ends up in %APPDATA%\AY-IME\settings.json (docs/SETTINGS.md).

const host = window.chrome && window.chrome.webview;
const send = (msg) => { if (host) host.postMessage(msg); };
const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

const DEFAULTS = {
  version: 1,
  appearance: { theme: "system", fontFamily: "system", fontWeight: 400, candidateCount: 6, showPinyin: true, accent: "system" },
  input: {
    fuzzy: { zh_z: false, ch_c: false, sh_s: false, n_l: false, f_h: false, r_l: false, an_ang: false, en_eng: false, in_ing: false },
    spaceSelectsFirst: true,
  },
  hotwords: { autoUpdate: true },
  windows: { candidateLayout: "horizontal", fontSize: 16, cornerRadius: 10, toggleKey: "shift", pageKeys: ["minus_equal", "comma_period"], selectKeys: "none" },
};

const ACCENTS = ["system", "#5E51D9", "#FF2D55", "#AF52DE", "#FF9500", "#34C759", "#30B0C7", "#8E8E93"];
const ACCENT_NAMES = { system: "跟随系统", "#5E51D9": "月影紫", "#FF2D55": "粉红", "#AF52DE": "紫色", "#FF9500": "橙色", "#34C759": "绿色", "#30B0C7": "青色", "#8E8E93": "石墨" };
const SAMPLE = ["月影", "越影", "月", "悦", "越", "约"];

let doc = structuredClone(DEFAULTS);
let systemFonts = [];
let userFonts = [];
let bundledFont = true;
let saveTimer = 0;
let loaded = false;

// ---------------------------------------------------------------- model

function isObject(v) { return v && typeof v === "object" && !Array.isArray(v); }

// Defaults filled in, values of the wrong type replaced, unknown keys kept.
function merge(defaults, value) {
  if (!isObject(value)) return structuredClone(defaults);
  const out = { ...value };
  for (const [k, d] of Object.entries(defaults)) {
    const v = value[k];
    if (isObject(d)) out[k] = merge(d, v);
    else if (Array.isArray(d)) out[k] = Array.isArray(v) ? v : structuredClone(d);
    else out[k] = typeof v === typeof d ? v : d;
  }
  return out;
}

function get(path) { return path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), doc); }
function set(path, value) {
  const keys = path.split(".");
  let o = doc;
  for (const k of keys.slice(0, -1)) { if (!isObject(o[k])) o[k] = {}; o = o[k]; }
  o[keys.at(-1)] = value;
  changed();
}

function changed() {
  render();
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => send({ cmd: "save", text: JSON.stringify(doc, null, 2) + "\n" }), 350);
}

// ---------------------------------------------------------------- controls

function setupSegmented(el) {
  const buttons = $$("button", el);
  const thumb = document.createElement("span");
  thumb.className = "thumb";
  thumb.style.width = `calc((100% - 4px) / ${buttons.length})`;
  el.prepend(thumb);
  const numeric = el.dataset.type === "number";
  buttons.forEach((b) => b.addEventListener("click", () => set(el.dataset.bind, numeric ? Number(b.dataset.value) : b.dataset.value)));
}

function renderSegmented(el) {
  const value = String(get(el.dataset.bind));
  const buttons = $$("button", el);
  let index = buttons.findIndex((b) => b.dataset.value === value);
  if (index < 0) index = 0;
  buttons.forEach((b, i) => b.setAttribute("aria-pressed", String(i === index)));
  $(".thumb", el).style.transform = `translateX(${index * 100}%)`;
}

function renderRange(input) {
  const value = Number(get(input.dataset.bind));
  input.value = value;
  const pct = ((value - input.min) / (input.max - input.min)) * 100;
  input.style.setProperty("--fill-pct", `${pct}%`);
  input.parentElement.querySelector(".value").textContent = input.dataset.bind.endsWith("fontSize") ? `${value}` : `${value}`;
}

function setupControls() {
  $$(".segmented[data-bind]").forEach(setupSegmented);
  $$('input[type="checkbox"][data-bind]').forEach((input) =>
    input.addEventListener("change", () => set(input.dataset.bind, input.checked)));
  $$('input[type="range"][data-bind]').forEach((input) =>
    input.addEventListener("input", () => set(input.dataset.bind, Number(input.value))));

  const pageKey = (id, key) => $(id).addEventListener("change", (e) => {
    const keys = new Set(get("windows.pageKeys"));
    e.target.checked ? keys.add(key) : keys.delete(key);
    set("windows.pageKeys", ["minus_equal", "comma_period"].filter((k) => keys.has(k)));
  });
  pageKey("#page-minus", "minus_equal");
  pageKey("#page-comma", "comma_period");

  const accents = $("#accents");
  for (const value of ACCENTS) {
    const b = document.createElement("button");
    b.className = "swatch" + (value === "system" ? " system" : "");
    b.title = ACCENT_NAMES[value];
    b.dataset.value = value;
    if (value !== "system") { b.style.background = value; b.style.color = value; } else { b.style.color = "var(--secondary)"; }
    b.addEventListener("click", () => set("appearance.accent", value));
    accents.append(b);
  }

  $("#font-select").addEventListener("change", (e) => set("appearance.fontFamily", e.target.value));
  $("#import-font").addEventListener("click", () => send({ cmd: "importFont" }));
}

function render() {
  $$(".segmented[data-bind]").forEach(renderSegmented);
  $$('input[type="checkbox"][data-bind]').forEach((i) => { i.checked = !!get(i.dataset.bind); });
  $$('input[type="range"][data-bind]').forEach(renderRange);
  const pages = get("windows.pageKeys") || [];
  $("#page-minus").checked = pages.includes("minus_equal");
  $("#page-comma").checked = pages.includes("comma_period");
  $$("#accents .swatch").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.value === get("appearance.accent"))));
  renderFontSelect();
  renderPreview();
}

// ---------------------------------------------------------------- fonts

function renderFontSelect() {
  const select = $("#font-select");
  const current = get("appearance.fontFamily");
  select.textContent = "";
  const add = (parent, value, label) => {
    const o = document.createElement("option");
    o.value = value;
    o.textContent = label;
    parent.append(o);
    return o;
  };
  add(select, "system", bundledFont ? "HarmonyOS Sans（默认）" : "默认字体");
  if (userFonts.length) {
    const g = document.createElement("optgroup");
    g.label = "导入的字体";
    const seen = new Set();
    for (const f of userFonts) if (!seen.has(f.family)) { seen.add(f.family); add(g, f.family, f.display); }
    select.append(g);
  }
  if (systemFonts.length) {
    const g = document.createElement("optgroup");
    g.label = "系统字体";
    for (const f of systemFonts) add(g, f.family, f.display === f.family ? f.family : `${f.display}（${f.family}）`);
    select.append(g);
  }
  const known = $$("option", select).some((o) => o.value === current);
  if (!known && current) add(select, current, `${current}（未安装）`);
  select.value = current || "system";
}

function renderUserFonts() {
  const list = $("#user-fonts");
  list.textContent = "";
  if (!userFonts.length) {
    const row = document.createElement("div");
    row.className = "row";
    row.innerHTML = '<span class="empty">还没有导入字体。</span>';
    list.append(row);
    return;
  }
  const byFile = new Map();
  for (const f of userFonts) {
    if (!byFile.has(f.file)) byFile.set(f.file, []);
    byFile.get(f.file).push(f.display);
  }
  for (const [file, names] of byFile) {
    const row = document.createElement("div");
    row.className = "row";
    const text = document.createElement("div");
    text.className = "text";
    text.innerHTML = '<div class="title"></div><div class="detail"></div>';
    text.firstChild.textContent = names.join("、");
    text.lastChild.textContent = file;
    const remove = document.createElement("button");
    remove.className = "button";
    remove.textContent = "移除";
    remove.addEventListener("click", () => send({ cmd: "removeFont", file }));
    row.append(text, remove);
    list.append(row);
  }
}

function registerUserFonts() {
  for (const f of userFonts) {
    try {
      const face = new FontFace(f.family, `url("https://userfonts.ayime.local/${encodeURIComponent(f.file)}")`);
      document.fonts.add(face);
      face.load().catch(() => {});
    } catch { /* unreadable font: ignore */ }
  }
}

// ---------------------------------------------------------------- preview

function renderPreview() {
  const box = $("#preview");
  const theme = get("appearance.theme");
  const dark = theme === "dark" || (theme === "system" && document.documentElement.dataset.dark === "true");
  box.classList.toggle("dark", dark);
  box.classList.toggle("vertical", get("windows.candidateLayout") === "vertical");
  const radius = Number(get("windows.cornerRadius"));
  box.style.borderRadius = `${radius}px`;
  box.style.setProperty("--c-radius", `${Math.max(radius, 6)}px`);
  const accent = get("appearance.accent");
  box.style.setProperty("--c-accent", accent === "system" ? "var(--accent)" : accent);
  const family = get("appearance.fontFamily");
  box.style.fontFamily = family === "system" ? '"HarmonyOS Sans SC", "Microsoft YaHei UI", sans-serif' : `"${family}", "HarmonyOS Sans SC", sans-serif`;
  box.style.fontSize = `${get("windows.fontSize")}px`;
  box.style.fontWeight = String(get("appearance.fontWeight"));
  $("#preview-pinyin").hidden = !get("appearance.showPinyin");

  const list = $("#preview-list");
  list.textContent = "";
  SAMPLE.slice(0, Number(get("appearance.candidateCount"))).forEach((word, i) => {
    const item = document.createElement("div");
    item.className = "item" + (i === 0 ? " hl" : "");
    item.innerHTML = '<span class="n"></span><span class="w"></span>';
    item.firstChild.textContent = String(i + 1);
    item.lastChild.textContent = word;
    list.append(item);
  });
}

// ---------------------------------------------------------------- status

function relativeTime(seconds) {
  if (!seconds) return "从未";
  const diff = Date.now() / 1000 - seconds;
  if (diff < 60) return "刚刚";
  if (diff < 3600) return `${Math.floor(diff / 60)} 分钟前`;
  if (diff < 86400) return `${Math.floor(diff / 3600)} 小时前`;
  const d = new Date(seconds * 1000);
  return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
}

function renderStatus(state = {}, running = true) {
  $("#hot-version").textContent = state.hotwordsVersion || "随安装包";
  $("#hot-checked").textContent = relativeTime(state.hotwordsCheckedAt);
  const dv = String(state.dataVersion || "");
  const m = dv.match(/^wx-([^+]*)\+hot-([^+]*)/);
  $("#data-version").textContent = m ? `万象 ${m[1]}` : (dv || "—");
  $("#deploy-time").textContent = relativeTime(state.deployStamp);
  $("#engine-dot").classList.toggle("off", !running);
  $("#engine-title").textContent = running ? "正在运行" : "引擎未运行";
  $("#engine-detail").textContent = running ? "输入法引擎已在后台就绪。" : "启动后即可在任意程序中输入中文。";
  $("#engine-start").hidden = running;
}

// ---------------------------------------------------------------- chrome

let toastTimer = 0;
function toast(text) {
  const t = $("#toast");
  t.textContent = text;
  t.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove("show"), 1800);
}

function showPage(name) {
  $$(".nav").forEach((n) => n.classList.toggle("active", n.dataset.page === name));
  $$(".page").forEach((p) => p.classList.toggle("active", p.id === `page-${name}`));
  $(".content").scrollTop = 0;
  try { localStorage.setItem("page", name); } catch { /* storage unavailable */ }
}

async function openDoc(url, title) {
  $("#sheet-title").textContent = title;
  $("#sheet-body").textContent = "载入中…";
  $("#sheet").classList.add("open");
  try {
    const res = await fetch(url);
    $("#sheet-body").textContent = res.ok ? await res.text() : "无法读取该文件。";
  } catch {
    $("#sheet-body").textContent = "无法读取该文件。";
  }
}

function setupChrome() {
  $$(".nav").forEach((n) => n.addEventListener("click", () => showPage(n.dataset.page)));
  $$("[data-open]").forEach((b) => b.addEventListener("click", () => send({ cmd: "open", target: b.dataset.open })));
  $$("[data-url]").forEach((r) => r.addEventListener("click", () => send({ cmd: "open", target: "url", url: r.dataset.url })));
  $$("[data-doc]").forEach((r) => r.addEventListener("click", () => openDoc(r.dataset.doc, r.dataset.docTitle)));
  $("#sheet-close").addEventListener("click", () => $("#sheet").classList.remove("open"));
  $("#sheet").addEventListener("click", (e) => { if (e.target.id === "sheet") $("#sheet").classList.remove("open"); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") $("#sheet").classList.remove("open"); });

  $("#hot-check").addEventListener("click", () => {
    send({ cmd: "hotwords" });
    toast("正在检查热词…");
    setTimeout(() => send({ cmd: "status" }), 5000);
  });
  $("#deploy").addEventListener("click", () => {
    send({ cmd: "deploy" });
    toast("正在重新部署，期间可以照常打字");
    setTimeout(() => send({ cmd: "status" }), 8000);
  });
  $("#engine-start").addEventListener("click", () => {
    send({ cmd: "startServer" });
    setTimeout(() => send({ cmd: "status" }), 1500);
  });

  const media = window.matchMedia("(prefers-color-scheme: dark)");
  const applyTheme = (dark) => { document.documentElement.dataset.dark = String(dark); renderPreview(); };
  media.addEventListener("change", (e) => applyTheme(e.matches));
  applyTheme(media.matches);

  let page = "general";
  try { page = localStorage.getItem("page") || page; } catch { /* storage unavailable */ }
  if ($(`#page-${page}`)) showPage(page);
}

// ---------------------------------------------------------------- host messages

function onMessage(msg) {
  switch (msg.type) {
    case "init": {
      doc = merge(DEFAULTS, msg.settings);
      systemFonts = msg.fonts || [];
      userFonts = msg.userFonts || [];
      bundledFont = msg.bundledFont !== false;
      document.documentElement.dataset.mica = String(!!msg.mica);
      document.documentElement.dataset.dark = String(!!msg.dark);
      $("#side-version").textContent = `版本 ${msg.version}`;
      $("#about-version").textContent = `版本 ${msg.version}`;
      registerUserFonts();
      renderUserFonts();
      renderStatus(msg.state, msg.serverRunning);
      render();
      loaded = true;
      $("#app").classList.add("ready");
      break;
    }
    case "fonts":
      systemFonts = msg.fonts || systemFonts;
      userFonts = msg.userFonts || [];
      registerUserFonts();
      renderUserFonts();
      renderFontSelect();
      break;
    case "saved":
      toast(msg.ok ? "已保存" : "保存失败，请检查磁盘空间");
      break;
    case "status":
      if (loaded) renderStatus(msg.state, msg.serverRunning);
      break;
    case "theme":
      document.documentElement.dataset.dark = String(!!msg.dark);
      renderPreview();
      break;
  }
}

setupControls();
setupChrome();
if (host) {
  host.addEventListener("message", (e) => onMessage(e.data));
  send({ cmd: "init" });
} else {
  // Opened in a normal browser (design work): show defaults.
  render();
  renderUserFonts();
  renderStatus({}, true);
  $("#app").classList.add("ready");
}
