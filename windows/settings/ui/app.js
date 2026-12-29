"use strict";
// 月影输入法 settings page. Talks to AYIMESettings.exe through WebView2 messages;
// everything it changes ends up in %APPDATA%\AY-IME\settings.json (docs/SETTINGS.md).

const host = window.chrome && window.chrome.webview;
const send = (msg) => { if (host) host.postMessage(msg); };
const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

const DEFAULTS = {
  version: 1,
  appearance: { theme: "system", fontFamily: "system", fontSize: 20, fontWeight: 400, candidateCount: 6, showPinyin: true, accent: "system" },
  input: {
    fuzzy: { zh_z: false, ch_c: false, sh_s: false, n_l: false, f_h: false, r_l: false, an_ang: false, en_eng: false, in_ing: false },
    spaceSelectsFirst: true,
    directCapitals: true,
    faces: true,
    fixTypos: true,
    sense: true,
    traditional: false,
  },
  hotwords: { autoUpdate: true },
  sync: { enabled: false, clipboard: true, dictionary: true, ai: true },
  windows: { candidateLayout: "horizontal", fontSize: 16, cornerRadius: 14, transparency: 60, trayIcon: false, toggleKey: "shift", pageKeys: ["minus_equal", "comma_period"], selectKeys: "none", grammarModel: true, translateShortcut: true, spanishShortcut: true, pairSymbols: true, candidateCount: 9, showPinyin: false },
};

const ACCENTS = ["system", "#0A84FF", "#3FA9F5", "#30B0C7", "#34C759", "#FF9500", "#FF3B30", "#8E8E93"];
const ACCENT_NAMES = { system: "跟随 Windows 主题色", "#0A84FF": "蓝色", "#3FA9F5": "天蓝", "#30B0C7": "青色", "#34C759": "绿色", "#FF9500": "橙色", "#FF3B30": "红色", "#8E8E93": "石墨" };
const SAMPLE = ["月影", "越影", "月", "悦", "越", "约", "乐", "阅", "跃"];
const HEX_RE = /^#[0-9a-fA-F]{6}$/;

let doc = structuredClone(DEFAULTS);
let systemFonts = [];
let userFonts = [];
let loadedFontFaces = [];
let bundledFont = true;
let saveTimer = 0;
let loaded = false;
let previewSelected = 0;
let systemAccent = { light: "#0067C0", dark: "#4CC2FF", light1: "#4CC2FF", base: "#0078D4" };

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
  changed(path);
}

function flushSave() {
  if (!saveTimer) return;
  clearTimeout(saveTimer);
  saveTimer = 0;
  send({ cmd: "save", text: JSON.stringify(doc, null, 2) + "\n" });
}

function changed(path) {
  render();
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    saveTimer = 0;
    send({ cmd: "save", text: JSON.stringify(doc, null, 2) + "\n" });
  }, 350);
  if (path === "windows.grammarModel") {
    setTimeout(() => send({ cmd: "status" }), 1200);
  }
}

function cssQuote(name) {
  return `"${String(name).replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/[\r\n\f]/g, " ")}"`;
}

function relativeLuminance(hex) {
  if (!HEX_RE.test(hex)) return 0.2;
  const n = parseInt(hex.slice(1), 16);
  const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((c) => {
    const v = c / 255;
    return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
  });
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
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
  input.parentElement.querySelector(".value").textContent = `${value}${input.dataset.unit || ""}`;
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
    b.setAttribute("aria-label", ACCENT_NAMES[value]);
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
  renderSync();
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
  if (bundledFont) {
    const g = document.createElement("optgroup");
    g.label = "内置字体";
    add(g, "system", "AtlanYuey Sans 黑体（默认）");
    add(g, "rounded", "AtlanYuey Sans R 圆体");
    select.append(g);
  } else {
    add(select, "system", "默认字体");
  }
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
  for (const face of loadedFontFaces) {
    try { document.fonts.delete(face); } catch { /* ignore */ }
  }
  loadedFontFaces = [];
  for (const f of userFonts) {
    try {
      const face = new FontFace(cssQuote(f.family), `url("https://userfonts.ayime.local/${encodeURIComponent(f.file)}")`,
        f.weights ? { weight: f.weights } : {});
      document.fonts.add(face);
      loadedFontFaces.push(face);
      face.load().catch(() => {});
    } catch { /* unreadable font: ignore */ }
  }
}

// ---------------------------------------------------------------- preview

function renderPreview() {
  const stage = $("#preview-stage");
  const box = $("#preview");
  const theme = get("appearance.theme");
  const dark = theme === "dark" || (theme === "system" && document.documentElement.dataset.dark === "true");
  stage.classList.toggle("dark-stage", dark);
  stage.classList.toggle("light-stage", !dark);
  box.classList.toggle("dark", dark);
  box.classList.toggle("vertical", get("windows.candidateLayout") === "vertical");

  // Same spacing rules as the real window (CandidateWindow::Layout): one inset on every
  // side and a highlight strictly concentric with the card.
  const radius = Number(get("windows.cornerRadius"));
  const size = Number(get("windows.fontSize"));
  const inset = Math.max(3, Math.round(size * 0.16));
  const itemH = Math.round(size * 1.5);
  const cardRadius = Math.min(radius, itemH / 2 + inset);
  const pill = Math.min(Math.max(cardRadius - inset, 3), itemH / 2);
  const padX = Math.round(Math.max(size * 0.36, pill * 0.45 + 1));
  document.documentElement.style.setProperty("--clear", String(Number(get("windows.transparency")) / 100));
  box.style.borderRadius = `${cardRadius}px`;
  box.style.padding = `${inset}px`;
  box.style.setProperty("--c-pill", `${pill}px`);
  box.style.setProperty("--c-row", `${itemH}px`);
  box.style.setProperty("--c-gap", `${Math.round(size * 0.24)}px`);
  box.style.setProperty("--c-between", `${Math.round(size * 0.22)}px`);
  box.style.setProperty("--c-pad-x", `${padX}px`);

  const rawAccent = String(get("appearance.accent") || "system");
  const resolvedAccent = HEX_RE.test(rawAccent) ? rawAccent : (dark ? systemAccent.light1 : systemAccent.base);
  const lightAccent = relativeLuminance(resolvedAccent) > 0.40;
  box.style.setProperty("--c-accent", resolvedAccent);
  box.style.setProperty("--c-accent-text", lightAccent ? "#111113" : "#FFFFFF");
  box.style.setProperty("--c-accent-sub", lightAccent ? "rgba(17, 17, 19, 0.72)" : "rgba(255, 255, 255, 0.80)");

  const family = get("appearance.fontFamily");
  const builtIn = { system: "AtlanYuey Sans SC", rounded: "AtlanYuey Sans R SC", os: "Microsoft YaHei UI" };
  box.style.fontFamily = `${cssQuote(builtIn[family] || family)}, "AtlanYuey Sans SC", "Microsoft YaHei UI", sans-serif`;
  box.style.fontSize = `${size}px`;
  box.style.fontWeight = String(get("appearance.fontWeight"));
  $("#preview-pinyin").hidden = !get("windows.showPinyin");

  const count = Math.max(3, Math.min(9, Number(get("windows.candidateCount")) || 9));
  if (previewSelected >= count) previewSelected = 0;
  const list = $("#preview-list");
  list.textContent = "";
  SAMPLE.slice(0, count).forEach((word, i) => {
    const item = document.createElement("div");
    item.className = "item" + (i === previewSelected ? " hl" : "");
    item.innerHTML = '<span class="n"></span><span class="w"></span>';
    item.firstChild.textContent = String(i + 1);
    item.lastChild.textContent = word;
    item.addEventListener("click", () => { previewSelected = i; renderPreview(); });
    list.append(item);
  });
  // The preview keeps the real size: words that do not fit are left out, not squeezed.
  const room = stage.clientWidth - 48;
  if (room > 0) while (list.childElementCount > 1 && box.offsetWidth > room) list.lastElementChild.remove();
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

// The grammar model downloads in the background; poll while it does.
let grammarTimer = 0;
function renderGrammar(g = {}) {
  g = g || {};
  const mb = (n) => Math.round((n || 0) / 1048576);
  let text;
  switch (g.state) {
    case "ready": text = "已启用"; break;
    case "downloading":
      text = g.total ? `正在下载 ${Math.floor((g.done * 100) / g.total)}%（${mb(g.done)} / ${mb(g.total)} MB）` : "正在下载…";
      break;
    case "failed": text = g.done ? `已暂停（${mb(g.done)} MB），稍后自动继续` : "暂时无法下载，稍后自动重试"; break;
    case "off": text = "未启用"; break;
    default: text = doc.windows.grammarModel ? "等待下载" : "未启用";
  }
  $("#grammar-status").textContent = text;
  clearTimeout(grammarTimer);
  if (g.state === "downloading") grammarTimer = setTimeout(() => send({ cmd: "status" }), 2000);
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
  if (running) {
    $("#engine-start").textContent = "启动";
    $("#engine-logs").hidden = true;
  }
}

// ---------------------------------------------------------------- sync

let syncStatus = null;      // last answer from the engine (null: engine not reachable)
let syncPoll = 0;
let armedRemoveId = "";
let armedRemoveTimer = 0;
let renaming = null;        // { id, row }: the row whose name is being typed
const pair = { open: false, requested: false, started: false, url: "", deadline: 0, done: false };

const syncCall = (op, extra = {}) => send({ cmd: "sync", op, ...extra });
const syncPageVisible = () => $("#page-sync").classList.contains("active");

function scheduleSyncPoll() {
  clearTimeout(syncPoll);
  if (!host || (!pair.open && !syncPageVisible())) return;
  if (pair.open && pair.done) return;
  syncPoll = setTimeout(() => { syncCall("status"); scheduleSyncPoll(); }, pair.open ? 1000 : 4000);
}

const glyphs = {
  phone: `<rect x="6.5" y="2.5" width="11" height="19" rx="2.6"/><path d="M10.5 18.5h3"/>`,
  pad: `<rect x="4" y="2.5" width="16" height="19" rx="2.6"/><path d="M10.5 18.5h3"/>`,
  pc: `<rect x="3" y="4" width="18" height="12.5" rx="2"/><path d="M8.5 20.5h7M12 16.5v4"/>`,
};

// The name of a device turns into a field; Enter or a click elsewhere keeps it, Esc does not.
// Without a name of its own a device goes by what it calls itself.
function startRename(d, row) {
  if (renaming) return;
  const field = document.createElement("input");
  field.className = "field rename";
  field.maxLength = 40;
  field.spellcheck = false;
  field.value = d.given || d.name;
  field.placeholder = d.auto || d.name;
  field.setAttribute("aria-label", "设备名称");
  renaming = { id: d.id, row };
  $(".name", row).replaceWith(field);
  row.classList.add("renaming");
  field.focus();
  field.select();
  let over = false;
  const finish = (keep) => {
    if (over) return;
    over = true;
    renaming = null;
    const typed = field.value.trim();
    // Left as it was, also a number that only tells two of the same name apart.
    const same = typed === (d.given || d.name);
    if (keep && !same) {
      syncCall("rename", { id: d.id, name: typed });
      const name = typed || d.auto;
      if (d.id) Object.assign(d, { name, given: typed });
      else Object.assign(syncStatus, { name, given: typed });
    }
    renderSync();
  };
  field.addEventListener("keydown", (e) => {
    if (e.isComposing) return;   // typing pinyin into it
    if (e.key === "Enter") finish(true);
    else if (e.key === "Escape") { e.stopPropagation(); finish(false); }
  });
  field.addEventListener("blur", () => finish(true));
}

const pencil = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20l1-4.2L16.3 4.5a2 2 0 0 1 2.8 0l.4.4a2 2 0 0 1 0 2.8L8.2 19 4 20Z"/><path d="M14.5 6.5l3 3"/></svg>`;

function setName(row, name, d) {
  $(".name span", row).textContent = name;
  $(".name", row).title = "点击改名，所有设备上都会显示新名称";
  $(".name", row).addEventListener("click", () => startRename(d, row));
}

const nameButton = `<button class="name"><span></span>${pencil}</button>`;
const glyphOf = (kind) => `<span class="device-glyph"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${glyphs[kind]}</svg></span>`;

function ownRow(st) {
  const row = document.createElement("div");
  row.className = "row device-row";
  row.innerHTML = `${glyphOf("pc")}<div class="text"><div class="title">${nameButton}</div><div class="detail">这台电脑</div></div>`;
  setName(row, st.name, { id: "", name: st.name, given: st.given, auto: st.auto });
  return row;
}

function deviceRow(d) {
  const row = document.createElement("div");
  row.className = "row device-row";
  const recent = d.lastSeen && Date.now() / 1000 - d.lastSeen < 120;
  const kind = glyphs[d.kind] ? d.kind : "phone";
  const name = d.name || (kind === "pc" ? "电脑" : "手机");
  row.innerHTML = `${glyphOf(kind)}
    <div class="text"><div class="title">${nameButton}</div><div class="detail"></div></div>
    <button class="button destructive">移除</button>`;
  setName(row, name, d);
  if (d.online) $(".detail", row).innerHTML = `<span class="online"></span>已连接`;
  else if (recent) $(".detail", row).innerHTML = `<span class="online"></span>刚刚连接过`;
  else $(".detail", row).textContent = d.lastSeen ? `上次连接：${relativeTime(d.lastSeen)}` : "由其他设备介绍加入，还没有直接连接过";
  if (get("sync.dictionary")) {
    const backup = document.createElement("div");
    backup.className = "detail";
    backup.textContent = d.dictTime
      ? `已备份它的 ${d.dictWords.toLocaleString("zh-CN")} 个词 · ${relativeTime(d.dictTime)}`
      : kind === "pc" ? "词库还没有备份，两台电脑连上后自动进行" : "词库还没有备份，下次打开它的键盘时自动进行";
    $(".text", row).append(backup);
  }
  const button = $(".button", row);
  if (armedRemoveId === d.id) {
    button.textContent = "确认移除";
    button.classList.add("confirm");
  }
  button.addEventListener("click", () => {
    if (armedRemoveId !== d.id) {
      armedRemoveId = d.id;
      clearTimeout(armedRemoveTimer);
      armedRemoveTimer = setTimeout(() => { armedRemoveId = ""; renderSync(); }, 3500);
      renderSync();
      return;
    }
    clearTimeout(armedRemoveTimer);
    armedRemoveId = "";
    syncCall("remove", { id: d.id });
    toast(`已移除「${name}」，其他设备也会断开它`);
  });
  return row;
}

function renderSync() {
  const enabled = !!get("sync.enabled");
  $("#page-sync").classList.toggle("sync-on", enabled);
  const st = syncStatus;
  let detail = "已关闭";
  if (enabled) {
    if (!st) detail = "输入法引擎未运行";
    else if (!st.listening) detail = "正在启动…";
    else detail = st.addresses && st.addresses.length ? `已开启 · ${st.name}` : "已开启，但电脑没有连接到局域网";
  }
  $("#sync-detail").textContent = detail;

  $("#sync-words").textContent = st && st.words ? `这台电脑有 ${st.words.toLocaleString("zh-CN")} 个词。` : "";

  $$(".firewall").forEach((e) => { e.hidden = !(enabled && st && st.listening && st.firewall === "blocked"); });

  const list = $("#sync-devices");
  const add = $("#sync-add");
  const rows = [];
  if (st && st.name && st.listening) rows.push(ownRow(st));
  for (const d of (st && st.devices) || []) rows.push(deviceRow(d));
  if (!renaming) list.replaceChildren(...rows, add);   // the row somebody types in stays
  add.classList.toggle("disabled", !st || !st.listening);
  $("#sync-address").textContent = st && st.listening && st.addresses && st.addresses.length
    ? st.addresses.length > 1
      ? `这台电脑连着 ${st.addresses.length} 个网络：${st.addresses.join("、")}（端口 ${st.port}）。其他设备连着其中任何一个都行，会自己找到。`
      : `本机地址：${st.addresses[0]}（端口 ${st.port}）。其他设备需要连接同一个网络。`
    : "";
  renderPair();
}

function renderPair() {
  if (!pair.open) return;
  const st = syncStatus;
  const qr = $("#pair-qr"), done = $("#pair-done"), title = $("#pair-title"), note = $("#pair-note");
  const p = st && st.pairing;

  if (pair.started && p && p.paired) {
    pair.done = true;
    clearTimeout(syncPoll);
    qr.hidden = true;
    done.hidden = false;
    $("#pair-steps").hidden = true;
    title.textContent = `已与「${p.paired}」配对`;
    note.textContent = "它和你的其他设备已经互相认识，可以直接同步。";
    $("#pair-close").textContent = "完成";
    return;
  }
  if (!st) { title.textContent = "输入法引擎未运行"; note.textContent = ""; return; }
  if (!st.listening) { title.textContent = "正在开启同步…"; note.textContent = ""; return; }
  if (!pair.requested) { pair.requested = true; syncCall("pair"); return; }
  if (!pair.started) return;

  if (p && p.active && p.url) {
    if (p.url !== pair.url) {
      pair.url = p.url;
      try {
        qr.innerHTML = QR.svg(QR.encode(p.url));
      } catch {
        qr.textContent = "二维码生成失败";
      }
    }
    qr.classList.toggle("expired", false);
    title.textContent = "用手机扫描二维码";
    const left = Math.max(0, Math.round((pair.deadline - Date.now()) / 1000));
    note.textContent = `二维码 ${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")} 后失效，只能使用一次`;
  } else {
    qr.classList.toggle("expired", true);
    title.textContent = "二维码已失效";
    // Do not clobber #pair-again on every 1 Hz poll tick while waiting for the user to click it.
    if (!$("#pair-again", note)) {
      note.innerHTML = `<button class="button primary" id="pair-again">重新生成</button>`;
      $("#pair-again", note).addEventListener("click", () => {
        pair.requested = false;
        pair.started = false;
        pair.url = "";
        note.textContent = "";
        renderPair();
      });
    }
  }
}

function openPair() {
  if (!syncStatus || !syncStatus.listening) return;
  Object.assign(pair, { open: true, requested: false, started: false, url: "", deadline: 0, done: false });
  $("#pair-qr").hidden = false;
  $("#pair-qr").classList.toggle("expired", false);
  $("#pair-qr").innerHTML = `<div class="spinner"></div>`;
  $("#pair-done").hidden = true;
  $("#pair-steps").hidden = false;
  $("#pair-close").textContent = "取消";
  $("#pair-title").textContent = "正在准备…";
  $("#pair-note").textContent = "";
  $("#pair-sheet").classList.add("open");
  renderPair();
  scheduleSyncPoll();
}

function closePair() {
  if (!pair.open) return;
  pair.open = false;
  $("#pair-sheet").classList.toggle("open", false);
  if (!pair.done) syncCall("cancelPair");
  syncCall("status");
  scheduleSyncPoll();
}

function onSyncMessage(msg) {
  const r = msg.result || {};
  if (r.ok) syncStatus = r;
  else if (r.error !== "disabled") syncStatus = null;
  if (msg.op === "pair" && r.ok && r.pairing) {
    pair.started = true;
    pair.deadline = Date.now() + (r.pairing.expiresIn || 300) * 1000;
  }
  renderSync();
}

function setupSync() {
  $("#sync-add").addEventListener("click", openPair);
  $$("[data-firewall]").forEach((b) => b.addEventListener("click", () => send({ cmd: "firewall" })));
  $("#pair-close").addEventListener("click", closePair);
  $("#pair-sheet").addEventListener("click", (e) => { if (e.target.id === "pair-sheet") closePair(); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") closePair(); });
  $$('[data-bind^="sync."]').forEach((i) => i.addEventListener("change", () => setTimeout(() => syncCall("status"), 900)));
}

// ---------------------------------------------------------------- chrome

let toastTimer = 0;
function toast(text) {
  const t = $("#toast");
  t.textContent = text;
  t.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove("show"), 2000);
}

function showPage(name) {
  $$(".nav").forEach((n) => n.classList.toggle("active", n.dataset.page === name));
  $$(".page").forEach((p) => p.classList.toggle("active", p.id === `page-${name}`));
  $(".content").scrollTop = 0;
  if (name === "sync") { syncCall("status"); scheduleSyncPoll(); renderCloud(); refreshCloud(); }
  if (name === "ai") openAiPage();
  if (name === "appearance") renderPreview();   // needs the page's width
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

function setGlass(on) {
  document.documentElement.dataset.mica = String(!!on);
  $("#clear-detail").textContent = on
    ? "候选窗和设置窗口的毛玻璃。"
    : "Windows 现在没有开启透明效果（系统设置里关闭了，或正处于省电模式），所以显示为纯色。";
}

function setupWindow() {
  const op = (name) => send({ cmd: "window", op: name });
  $$("[data-window]").forEach((b) => b.addEventListener("click", () => {
    flushSave();
    op(b.dataset.window);
  }));
  $$("[data-edge]").forEach((e) => e.addEventListener("mousedown", (ev) => { if (ev.button === 0) op(e.dataset.edge); }));
  $$("[data-drag]").forEach((e) => {
    // The drag starts with the first movement, so that a double click still arrives here.
    let from = null;
    e.addEventListener("mousedown", (ev) => { from = ev.button === 0 ? { x: ev.screenX, y: ev.screenY } : null; });
    e.addEventListener("mousemove", (ev) => {
      if (!from || !(ev.buttons & 1) || (ev.screenX === from.x && ev.screenY === from.y)) return;
      from = null;
      op("drag");
    });
    e.addEventListener("mouseup", () => { from = null; });
    e.addEventListener("dblclick", () => op("maximize"));
  });
  let resize = 0;
  window.addEventListener("resize", () => { cancelAnimationFrame(resize); resize = requestAnimationFrame(renderPreview); });
}

function setupChrome() {
  $$(".nav").forEach((n) => n.addEventListener("click", () => showPage(n.dataset.page)));
  $$("[data-open]").forEach((b) => b.addEventListener("click", () => send({ cmd: "open", target: b.dataset.open })));
  $$("[data-url]").forEach((r) => r.addEventListener("click", (e) => { e.preventDefault(); send({ cmd: "open", target: "url", url: r.dataset.url }); }));
  $$("[data-doc]").forEach((r) => r.addEventListener("click", () => openDoc(r.dataset.doc, r.dataset.docTitle)));
  $$(".row.link").forEach((r) => r.addEventListener("keydown", (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      r.click();
    }
  }));
  $("#sheet-close").addEventListener("click", () => $("#sheet").classList.remove("open"));
  $("#sheet").addEventListener("click", (e) => { if (e.target.id === "sheet") $("#sheet").classList.remove("open"); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") $("#sheet").classList.remove("open"); });
  window.addEventListener("pagehide", flushSave);
  window.addEventListener("beforeunload", flushSave);

  $("#hot-check").addEventListener("click", () => {
    send({ cmd: "hotwords" });
    toast("正在检查热词…");
    setTimeout(() => send({ cmd: "status" }), 5000);
  });
  $("#deploy").addEventListener("click", () => {
    send({ cmd: "deploy" });
    toast("正在后台重建，可以照常打字");
    setTimeout(() => send({ cmd: "status" }), 8000);
  });
  $("#engine-start").addEventListener("click", () => {
    const button = $("#engine-start");
    button.disabled = true;
    button.textContent = "正在启动…";
    $("#engine-logs").hidden = true;
    send({ cmd: "startServer" });
  });
  $("#engine-logs").addEventListener("click", () => send({ cmd: "openLogs" }));

  const media = window.matchMedia("(prefers-color-scheme: dark)");
  const applyTheme = (dark) => { document.documentElement.dataset.dark = String(dark); renderPreview(); };
  media.addEventListener("change", (e) => applyTheme(e.matches));
  applyTheme(media.matches);

  let page = "general";
  try { page = localStorage.getItem("page") || page; } catch { /* storage unavailable */ }
  if ($(`#page-${page}`)) showPage(page);
}

// ---------------------------------------------------------------- host messages

// The Windows accent palette: a darker shade on light backgrounds, a lighter one
// on dark backgrounds (as Windows 11 itself does) and light1/base for the candidate highlight.
function applyAccent(accent) {
  if (!accent) return;
  const root = document.documentElement.style;
  if (HEX_RE.test(accent.light)) { systemAccent.light = accent.light; root.setProperty("--accent-light", accent.light); }
  if (HEX_RE.test(accent.dark)) { systemAccent.dark = accent.dark; root.setProperty("--accent-dark", accent.dark); }
  if (HEX_RE.test(accent.light1)) { systemAccent.light1 = accent.light1; root.setProperty("--accent-light1", accent.light1); }
  if (HEX_RE.test(accent.base)) { systemAccent.base = accent.base; root.setProperty("--accent-base", accent.base); }
  const isDark = document.documentElement.dataset.dark === "true";
  const uiAccent = isDark ? systemAccent.dark : systemAccent.light;
  root.setProperty("--accent-text", relativeLuminance(uiAccent) > 0.40 ? "#0B0C0E" : "#FFFFFF");
}

function onMessage(msg) {
  switch (msg.type) {
    case "init": {
      setGlass(msg.mica);
      document.documentElement.dataset.dark = String(!!msg.dark);
      applyAccent(msg.accent);
      doc = merge(DEFAULTS, msg.settings);
      systemFonts = msg.fonts || [];
      userFonts = msg.userFonts || [];
      bundledFont = msg.bundledFont !== false;
      $("#side-version").textContent = `版本 ${msg.version}`;
      $("#about-version").textContent = `版本 ${msg.version}`;
      registerUserFonts();
      renderUserFonts();
      renderStatus(msg.state, msg.serverRunning);
      renderGrammar(msg.grammar);
      render();
      loaded = true;
      if (msg.page) showPage(msg.page);
      $("#app").classList.add("ready");
      break;
    }
    case "fonts":
      systemFonts = msg.fonts || systemFonts;
      userFonts = msg.userFonts || [];
      registerUserFonts();
      renderUserFonts();
      renderFontSelect();
      if (msg.fontError) toast(msg.fontError);
      break;
    case "saved":
      toast(msg.ok ? "已保存" : "保存失败，请检查磁盘空间");
      break;
    case "status":
      if (loaded) {
        renderStatus(msg.state, msg.serverRunning);
        renderGrammar(msg.grammar);
      }
      break;
    case "window":
      document.documentElement.dataset.zoomed = String(!!msg.zoomed);
      document.documentElement.dataset.active = String(!!msg.active);
      break;
    case "theme":
      document.documentElement.dataset.dark = String(!!msg.dark);
      if (msg.mica !== undefined) setGlass(msg.mica);
      applyAccent(msg.accent);
      renderPreview();
      break;
    case "sync":
      onSyncMessage(msg);
      break;
    case "cloud":
      onCloudMessage(msg);
      break;
    case "ai":
      onAiMessage(msg);
      break;
    case "page":
      showPage(msg.page);
      break;
    case "engineStart": {
      const button = $("#engine-start");
      button.disabled = false;
      button.textContent = msg.ok ? "启动" : "重试";
      if (!msg.ok) {
        $("#engine-title").textContent = "引擎启动失败";
        $("#engine-detail").textContent = msg.error || "未知原因。";
        $("#engine-logs").hidden = false;
      }
      break;
    }
  }
}

setupControls();
setupSync();
setupCloud();
setupAi();
setupWindow();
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
