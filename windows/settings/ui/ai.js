"use strict";
// 「AI 翻译」: services, the ChatGPT account and the target language. The engine keeps them
// (encrypted) and does all the talking; keys never come back to this page.

let aiCatalog = null;
let aiState = null;          // null: engine not reachable
let aiAccountModels = null;
let aiPoll = 0;
let aiSeq = 0;
const aiWaiting = new Map();
const edit = { service: null, provider: null, busy: false, saved: false };

const aiPageVisible = () => $("#page-ai").classList.contains("active");

// One request to the engine; resolves with its answer.
function aiCall(op, extra = {}) {
  return new Promise((resolve) => {
    const seq = ++aiSeq;
    aiWaiting.set(seq, resolve);
    send({ cmd: "ai", op, seq, ...extra });
  });
}

function onAiMessage(msg) {
  const resolve = aiWaiting.get(msg.seq);
  aiWaiting.delete(msg.seq);
  if (resolve) resolve(msg.result || {});
}

function setAiState(answer) {
  if (answer.services) aiState = answer;
  else if (answer.error === "server") aiState = null;
  renderAi();
  clearTimeout(aiPoll);
  if (aiState && aiState.chatgpt.state === "waiting") aiPoll = setTimeout(refreshAi, 1000);
}

async function refreshAi() {
  const answer = await aiCall("get");
  setAiState(answer);
  if (aiState && aiState.chatgpt.state === "in" && !aiAccountModels) {
    aiAccountModels = [];
    const list = await aiCall("accountModels");
    aiAccountModels = list.models || [];
    if (list.model && aiState) aiState.chatgpt.model = list.model;
    if (!list.ok && list.message && aiState) aiState.chatgpt.error = list.message;
    renderAi();
  }
}

async function openAiPage() {
  if (!aiCatalog) {
    try { aiCatalog = await (await fetch("ai/catalog.json")).json(); } catch { aiCatalog = { groups: [], languages: [], providers: [] }; }
    const select = $("#ai-target");
    select.replaceChildren(...aiCatalog.languages.map((l) => new Option(l.name, l.id)));
  }
  renderAi();
  refreshAi();
}

const providerOf = (id) => aiCatalog.providers.find((p) => p.id === id) || { id, name: id, group: "custom", url: "" };
function hostOf(url) {
  try { return new URL(url).host; } catch { return ""; }
}

function aiIcon(provider) {
  const box = document.createElement("span");
  box.className = "ai-icon";
  if (provider.icon) {
    const img = document.createElement("img");
    img.alt = "";
    img.src = `ai/icons/${provider.icon}.png`;
    box.append(img);
  } else {
    box.classList.add("letter");
    box.textContent = (provider.name || "?").slice(0, 1).toUpperCase();
  }
  return box;
}

// ---------------------------------------------------------------- page

function choiceRow({ icon, title, detail, active, usable, onUse, buttons }) {
  const row = document.createElement("div");
  row.className = "row ai-row" + (usable ? " link" : "");
  const mark = document.createElement("span");
  mark.className = "ai-check" + (active ? " on" : "");
  mark.innerHTML = '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 8.5l3 3 6-7"/></svg>';
  const text = document.createElement("div");
  text.className = "text";
  text.innerHTML = '<div class="title"></div><div class="detail"></div>';
  text.firstChild.textContent = title;
  text.lastChild.textContent = detail;
  row.append(...(usable ? [mark] : []), icon, text, ...buttons);
  if (usable) {
    row.setAttribute("role", "radio");
    row.setAttribute("aria-checked", String(active));
    row.tabIndex = 0;
    row.addEventListener("click", (e) => { if (!e.target.closest("button, select")) onUse(); });
    row.addEventListener("keydown", (e) => { if (e.target === row && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); onUse(); } });
  }
  return row;
}

function smallButton(label, onClick, className = "button") {
  const b = document.createElement("button");
  b.className = className;
  b.textContent = label;
  b.addEventListener("click", onClick);
  return b;
}

function renderAi() {
  if (!aiCatalog) return;
  const st = aiState;
  $("#page-ai").classList.toggle("ai-off", !st);
  $("#ai-target").value = (st && st.target) || "en";
  $("#ai-target").disabled = !st;

  const list = $("#ai-services");
  const rows = [];
  for (const s of (st && st.services) || []) {
    const provider = providerOf(s.provider);
    rows.push(choiceRow({
      icon: aiIcon(provider),
      title: s.name,
      detail: s.model ? `${s.model} · ${hostOf(s.url)}` : "还没有选择模型",
      active: st.service === s.id,
      usable: true,
      onUse: async () => setAiState(await aiCall("use", { id: s.id })),
      buttons: [smallButton("编辑", () => openEdit(provider, s))],
    }));
  }
  list.replaceChildren(...rows, $("#ai-add"));
  $("#ai-add").classList.toggle("disabled", !st);

  // The ChatGPT account
  const account = (st && st.chatgpt) || { state: "out" };
  const openAi = { icon: "openAI", name: "ChatGPT" };
  let detail = "用你的 ChatGPT 套餐翻译，不需要 API Key。";
  const buttons = [];
  if (account.state === "waiting") {
    detail = "请在浏览器里完成登录…";
    buttons.push(smallButton("取消", async () => setAiState(await aiCall("signinCancel"))));
  } else if (account.state === "in") {
    detail = [account.email, "正在使用你的 ChatGPT 套餐"].filter(Boolean).join(" · ");
    if (aiAccountModels && aiAccountModels.length) {
      const wrap = document.createElement("div");
      wrap.className = "select compact";
      const select = document.createElement("select");
      select.setAttribute("aria-label", "模型");
      select.append(...aiAccountModels.map((m) => new Option(m.name, m.id)));
      select.value = account.model;
      select.addEventListener("change", async () => setAiState(await aiCall("accountModel", { id: select.value })));
      wrap.append(select);
      buttons.push(wrap);
    }
    buttons.push(smallButton("退出登录", async () => {
      aiAccountModels = null;
      setAiState(await aiCall("signout"));
    }));
  } else {
    buttons.push(smallButton("使用 ChatGPT 登录", signIn, "button primary"));
  }
  if (account.error) detail = account.error;
  $("#ai-account").replaceChildren(choiceRow({
    icon: aiIcon(openAi), title: "ChatGPT", detail,
    active: !!st && st.service === "chatgpt",
    usable: account.state === "in",
    onUse: async () => setAiState(await aiCall("use", { id: "chatgpt" })),
    buttons: st ? buttons : [],
  }));
  $("#ai-usage").hidden = account.state !== "in";
}

async function signIn() {
  aiAccountModels = null;
  const answer = await aiCall("signin");
  if (!answer.ok) toast(answer.message || "无法开始登录");
  refreshAi();
}

// ---------------------------------------------------------------- choosing a provider

function openPicker() {
  $("#ai-search").value = "";
  renderPicker();
  $("#ai-picker").classList.add("open");
  setTimeout(() => $("#ai-search").focus(), 60);
}

function renderPicker() {
  const words = $("#ai-search").value.trim().toLowerCase();
  const box = $("#ai-providers");
  box.textContent = "";
  for (const group of aiCatalog.groups) {
    const found = aiCatalog.providers.filter((p) => p.group === group.id &&
      (!words || `${p.name} ${p.id} ${p.search || ""}`.toLowerCase().includes(words)));
    if (!found.length) continue;
    const header = document.createElement("div");
    header.className = "ai-group";
    header.textContent = group.name;
    const grid = document.createElement("div");
    grid.className = "ai-grid";
    for (const p of found) {
      const b = document.createElement("button");
      const name = document.createElement("span");
      name.textContent = p.name;
      b.append(aiIcon(p), name);
      b.addEventListener("click", () => { $("#ai-picker").classList.remove("open"); openEdit(p, null); });
      grid.append(b);
    }
    box.append(header, grid);
  }
  if (!box.childElementCount) {
    const none = document.createElement("div");
    none.className = "ai-none";
    none.textContent = "没有找到。可以选「自定义」，填写任何兼容 OpenAI 的接口地址。";
    box.append(none);
  }
}

// ---------------------------------------------------------------- one service

function openEdit(provider, service) {
  Object.assign(edit, { service, provider, busy: false, saved: false });
  $("#ai-edit-icon").replaceChildren(aiIcon(provider));
  $("#ai-edit-title").textContent = service ? service.name : provider.name;
  $("#ai-name").value = service ? service.name : provider.name;
  $("#ai-url").value = service ? service.url : provider.url;
  $("#ai-key").value = "";
  $("#ai-key").placeholder = service && service.hasKey ? "已保存，留空表示不改" : provider.noKey ? "不需要" : "粘贴 API Key";
  $("#ai-model").value = service ? service.model : "";
  $("#ai-region").hidden = !provider.intl;
  $("#ai-models").replaceChildren();
  $("#ai-remove").hidden = !service;
  $("#ai-remove").textContent = "删除";
  $("#ai-remove").classList.remove("confirm");
  note("");
  renderRegion();
  setBusy(false);
  $("#ai-edit").classList.add("open");
  setTimeout(() => (service || provider.noKey ? $("#ai-model") : provider.url ? $("#ai-key") : $("#ai-url")).focus(), 60);
  if (service ? service.hasKey || provider.noKey : provider.noKey) loadModels();
}

function closeEdit() { $("#ai-edit").classList.remove("open"); }

function renderRegion() {
  const p = edit.provider;
  if (!p || !p.intl) return;
  $$("#ai-region button").forEach((b) =>
    b.setAttribute("aria-pressed", String($("#ai-url").value.trim() === (b.dataset.region === "intl" ? p.intl : p.url))));
}

function note(text, kind = "") {
  const n = $("#ai-note");
  n.textContent = text;
  n.className = `ai-note ${kind}`;
}

function setBusy(on) {
  edit.busy = on;
  $("#ai-save").disabled = on;
  $("#ai-load").disabled = on;
}

function formService() {
  const s = { provider: edit.provider.id, name: $("#ai-name").value, url: $("#ai-url").value.trim(), model: $("#ai-model").value.trim() };
  if (edit.service) s.id = edit.service.id;
  const key = $("#ai-key").value.trim();
  if (key) s.key = key;
  return s;
}

const problem = (r) => [r.message || (r.error === "server" ? "输入法引擎未运行" : "没有成功"), r.detail].filter(Boolean).join("\n");

async function loadModels() {
  const service = edit.service, provider = edit.provider;
  const s = formService();
  if (!s.url) return note("请先填写接口地址", "bad");
  setBusy(true);
  note("正在获取模型列表…");
  const r = await aiCall("models", { service: s });
  if (edit.service !== service || edit.provider !== provider) return;
  setBusy(false);
  if (!r.ok) return note(`${problem(r)}\n也可以直接填写模型名称。`, "bad");
  if (!r.models.length) return note("这个服务没有给出模型列表，请直接填写模型名称。", "bad");
  note(`共 ${r.models.length} 个模型，点一下就能选。`);
  renderModels(r.models);
}

function renderModels(models) {
  const box = $("#ai-models");
  box.replaceChildren(...models.map((id) => {
    const b = document.createElement("button");
    b.textContent = id;
    b.dataset.id = id;
    b.addEventListener("click", () => { $("#ai-model").value = id; filterModels(true); });
    return b;
  }));
  filterModels(true);
}

function filterModels(all) {
  const typed = $("#ai-model").value.trim();
  for (const b of $$("#ai-models button")) {
    b.setAttribute("aria-pressed", String(b.dataset.id === typed));
    b.hidden = !all && !!typed && !b.dataset.id.toLowerCase().includes(typed.toLowerCase());
  }
}

async function saveService() {
  const s = formService();
  if (!s.url) return note("请填写接口地址", "bad");
  if (!s.model) return note("请选择或填写一个模型", "bad");
  const kept = edit.service && edit.service.hasKey && hostOf(edit.service.url) === hostOf(s.url);   // a key belongs to its host
  if (!s.key && !edit.provider.noKey && !kept && edit.provider.id !== "other") return note("请填写 API Key", "bad");
  setBusy(true);
  note("正在保存…");
  const answer = await aiCall("save", { service: s });
  if (!answer.services) { setBusy(false); return note(problem(answer), "bad"); }
  setAiState(answer);
  const saved = answer.services.reduce((a, b) => (b.modified > a.modified ? b : a));
  const target = edit.service ? answer.services.find((x) => x.id === edit.service.id) || saved : saved;
  edit.service = target;
  $("#ai-key").value = "";
  note("已保存，正在试着翻译一句话…");
  const r = await aiCall("test", { id: target.id });
  if (edit.service !== target) return;
  setBusy(false);
  if (!r.ok) {
    $("#ai-remove").hidden = false;
    return note(`已保存，但还不能翻译：${problem(r)}`, "bad");
  }
  note(`可以用了：${r.text}（${(r.ms / 1000).toFixed(1)} 秒）`, "good");
  if (aiState && aiState.service !== target.id) setAiState(await aiCall("use", { id: target.id }));
  setTimeout(() => { if (edit.service === target && !edit.busy) closeEdit(); }, 1600);
}

async function removeService() {
  const button = $("#ai-remove");
  if (!button.classList.contains("confirm")) {
    button.classList.add("confirm");
    button.textContent = "确认删除";
    return;
  }
  const name = edit.service.name;
  setAiState(await aiCall("remove", { id: edit.service.id }));
  closeEdit();
  toast(`已删除「${name}」`);
}

function setupAi() {
  $("#ai-target").addEventListener("change", async (e) => setAiState(await aiCall("target", { id: e.target.value })));
  $("#ai-add").addEventListener("click", openPicker);
  $("#ai-search").addEventListener("input", renderPicker);
  $("#ai-picker-close").addEventListener("click", () => $("#ai-picker").classList.remove("open"));
  $("#ai-edit-close").addEventListener("click", closeEdit);
  $("#ai-load").addEventListener("click", loadModels);
  $("#ai-save").addEventListener("click", saveService);
  $("#ai-remove").addEventListener("click", removeService);
  $("#ai-model").addEventListener("input", () => filterModels(false));
  $("#ai-url").addEventListener("input", renderRegion);
  $$("#ai-region button").forEach((b) => b.addEventListener("click", () => {
    $("#ai-url").value = b.dataset.region === "intl" ? edit.provider.intl : edit.provider.url;
    renderRegion();
  }));
  $("#ai-edit").addEventListener("keydown", (e) => { if (e.key === "Enter" && e.target.tagName === "INPUT" && !edit.busy) saveService(); });
  for (const id of ["ai-picker", "ai-edit"])
    $(`#${id}`).addEventListener("mousedown", (e) => { if (e.target.id === id) e.target.classList.remove("open"); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") $$("#ai-picker, #ai-edit").forEach((s) => s.classList.remove("open")); });
  window.addEventListener("focus", () => { if (aiPageVisible()) refreshAi(); });
}
