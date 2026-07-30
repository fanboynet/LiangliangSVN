// LiangliangSVN 第一版前端脚本。
// 设计目标是“无构建、可维护、能跑通管理主流程”，后续可平滑迁移到 Vue/React。

function browserPersonalStorageKey(kind, username = localStorage.getItem("llsvn_user") || "") {
  // 最近访问和收藏按账号隔离，避免同一浏览器切换用户时泄露其他账号看过的路径。
  const account = String(username || "anonymous").trim().toLowerCase();
  return `llsvn_browser_${kind}:${encodeURIComponent(account)}`;
}

function loadStoredBrowserRecent(username) {
  try {
    const rows = JSON.parse(localStorage.getItem(browserPersonalStorageKey("recent", username)) || "[]");
    return Array.isArray(rows) ? rows : [];
  } catch (err) {
    return [];
  }
}

function loadStoredBrowserFavorites(username) {
  try {
    const rows = JSON.parse(localStorage.getItem(browserPersonalStorageKey("favorites", username)) || "[]");
    return Array.isArray(rows) ? rows : [];
  } catch (err) {
    return [];
  }
}

const state = {
  csrfToken: localStorage.getItem("llsvn_csrf") || "",
  username: localStorage.getItem("llsvn_user") || "",
  role: localStorage.getItem("llsvn_role") || "user",
  permissions: {},
  users: [],
  groups: [],
  repos: [],
  rules: [],
  audit: [],
  backups: [],
  hookRows: [],
  snapshots: [],
  ruleSnapshots: [],
  takeover: null,
  initializer: {
    detected: null,
    preview: null,
    status: null,
    lastMode: "",
    defaultsApplied: false
  },
  browser: {
    repos: [],
    repoId: 0,
    path: "/",
    rev: "HEAD",
    youngest: "",
    view: "tree",
    tree: null,
    info: null,
    file: null,
    readmePreview: null,
    history: null,
    commit: null,
    searchResult: null,
    blame: null,
    selectedFilePath: "",
    readmeAutoKey: "",
    recent: loadStoredBrowserRecent(),
    favorites: loadStoredBrowserFavorites()
  },
  pages: {},
  selectedPermissionRepoId: 0,
  permissionSubjectType: "group",
  permissionMatrix: { rows: [], columns: [], cells: [] },
  ruleQuality: { ok: true, errorCount: 0, warningCount: 0, infoCount: 0, errors: [], warnings: [], infos: [] }
};

const PAGE_SIZE = 50;
let modalSaveHandler = null;
let browserSuggestTimer = null;
let initializerPollTimer = null;

function loadBrowserPersonalState() {
  state.browser.recent = loadStoredBrowserRecent(state.username);
  state.browser.favorites = loadStoredBrowserFavorites(state.username);
}

const titles = {
  dashboard: ["工作台", "管理 SVN 用户、用户组、仓库与 authz 权限"],
  users: ["用户", "维护平台账号和 SVN passwd 输出"],
  groups: ["用户组", "维护 authz [groups] 段"],
  repos: ["仓库", "登记已有 SVN 仓库"],
  browser: ["仓库浏览", "类 VisualSVN 的在线目录、文件预览和修订查看"],
  backups: ["备份", "查看 hotcopy 备份并恢复到新仓库"],
  hooks: ["Hook", "查看、编辑、禁用并重新应用 SVN Hook 模板"],
  rules: ["权限", "按仓库给用户组或用户分配访问权限"],
  generated: ["生成配置", "预览并写入 authz/passwd 文件"],
  takeover: ["接管导入", "扫描现有 SVN 仓库、passwd 和 authz 并导入到 SQLite"],
  audit: ["审计", "查看平台管理操作记录"],
  initializer: ["系统初始化", "检测服务器并生成、审阅和执行 SVN 环境安装脚本"],
  system: ["系统", "查看数据库、SVN 命令、目录和 Apache reload 状态"]
};

function $(id) {
  return document.getElementById(id);
}

function repairMojibake(value) {
  const text = String(value ?? "");
  if (!text || /[\u4e00-\u9fff]/.test(text)) return text;
  if (!/[\u0080-\u00ff]/.test(text)) return text;
  try {
    // 兼容 Linux/FPC 环境中 UTF-8 文本被误按 Latin1/CP1252 输出后的历史数据。
    const fixed = decodeURIComponent(escape(text));
    return /[\u4e00-\u9fff]/.test(fixed) ? fixed : text;
  } catch (err) {
    return text;
  }
}

function html(value) {
  return repairMojibake(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function jsArg(value) {
  // inline onclick 只用于无构建静态页面；所有动态参数先 JSON 字符串化再 HTML 转义。
  return html(JSON.stringify(repairMojibake(value ?? "")));
}

function fileExtension(path) {
  const name = String(path || "").toLowerCase();
  const dot = name.lastIndexOf(".");
  return dot >= 0 ? name.slice(dot + 1) : "";
}

function highlightCodeLine(line, path) {
  let out = html(line);
  const ext = fileExtension(path);
  const keywordMap = {
    pas: "\\b(program|unit|interface|implementation|uses|type|class|record|function|procedure|begin|end|var|const|try|finally|except|if|then|else|for|while|do|case|of|exit|result)\\b",
    pp: "\\b(program|unit|interface|implementation|uses|type|class|record|function|procedure|begin|end|var|const|try|finally|except|if|then|else|for|while|do|case|of|exit|result)\\b",
    lpr: "\\b(program|unit|interface|implementation|uses|type|class|record|function|procedure|begin|end|var|const|try|finally|except|if|then|else|for|while|do|case|of|exit|result)\\b",
    js: "\\b(const|let|var|function|async|await|return|if|else|for|while|class|new|try|catch|finally|true|false|null|undefined)\\b",
    ts: "\\b(const|let|var|function|async|await|return|if|else|for|while|class|new|try|catch|finally|true|false|null|undefined|interface|type)\\b",
    java: "\\b(public|private|protected|class|interface|static|final|void|new|return|if|else|for|while|try|catch|finally|true|false|null)\\b",
    py: "\\b(def|class|return|if|elif|else|for|while|try|except|finally|import|from|as|True|False|None)\\b",
    sql: "\\b(select|from|where|insert|update|delete|join|left|right|inner|outer|group|order|by|having|create|table|alter|drop|and|or)\\b",
    sh: "\\b(if|then|else|fi|for|while|do|done|case|esac|function|echo|exit|export)\\b"
  };
  const pattern = keywordMap[ext];
  if (pattern) {
    out = out.replace(new RegExp(pattern, "gi"), match => `<span class="code-keyword">${match}</span>`);
  }
  return out;
}

function renderCodePreview(content, path) {
  const lines = String(content || "").replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n");
  return `<div class="code-preview">${lines.map((line, index) => `
    <div class="code-line" data-line="${index + 1}">
      <span class="line-no">${index + 1}</span>
      <code>${highlightCodeLine(line, path) || " "}</code>
    </div>`).join("")}</div>`;
}

function renderDiffPreview(content) {
  const lines = String(content || "").replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n");
  return `<div class="code-preview diff-preview">${lines.map((line, index) => {
    let kind = "";
    if (line.startsWith("+") && !line.startsWith("+++")) kind = "diff-add";
    if (line.startsWith("-") && !line.startsWith("---")) kind = "diff-del";
    if (line.startsWith("@@")) kind = "diff-hunk";
    return `
      <div class="code-line ${kind}">
        <span class="line-no">${index + 1}</span>
        <code>${html(line) || " "}</code>
      </div>`;
  }).join("")}</div>`;
}

function browserExternalButtons(url) {
  if (!url) return "";
  return `
    <button onclick="openSvnPublicUrl(${jsArg(url)})">打开 SVN 地址</button>
    <button onclick="copySvnPublicUrl(${jsArg(url)})">复制 SVN 地址</button>`;
}

function roleLabel(role) {
  return {
    super: "超级管理员",
    sysadmin: "系统管理员",
    repo_admin: "仓库管理员",
    auditor: "审计员",
    user: "普通用户"
  }[role || "user"] || role || "普通用户";
}

function hasPerm(name) {
  return Boolean(state.permissions && state.permissions[name]);
}

function isOrdinaryUser() {
  return state.role === "user";
}

function applyRoleUi() {
  $("currentUser").textContent = `${state.username || "admin"} · ${roleLabel(state.role)}`;
  // 普通用户只有仓库浏览入口，移动端使用单列导航，避免唯一按钮被四列网格压窄。
  document.querySelector(".sidebar nav")?.classList.toggle("single-nav", isOrdinaryUser());
  document.querySelectorAll("[data-perm]").forEach(el => {
    const perm = el.getAttribute("data-perm");
    el.classList.toggle("hidden", !hasPerm(perm));
  });
  document.querySelectorAll("[data-roles]").forEach(el => {
    const roles = (el.getAttribute("data-roles") || "").split(/\s+/).filter(Boolean);
    el.classList.toggle("hidden", !roles.includes(state.role));
  });
}

function apiUrl(path) {
  return path;
}

function utf8Base64(text) {
  const value = String(text ?? "");
  if (window.TextEncoder) {
    const bytes = new TextEncoder().encode(value);
    let binary = "";
    bytes.forEach(byte => {
      binary += String.fromCharCode(byte);
    });
    return btoa(binary);
  }
  return btoa(unescape(encodeURIComponent(value)));
}

function encodePayloadUtf8(value) {
  if (typeof value === "string") {
    return { __llsvnUtf8: utf8Base64(value) };
  }
  if (Array.isArray(value)) {
    return value.map(item => encodePayloadUtf8(item));
  }
  if (value && typeof value === "object") {
    const out = {};
    Object.entries(value).forEach(([key, item]) => {
      out[key] = encodePayloadUtf8(item);
    });
    return out;
  }
  return value;
}

function jsonBody(payload) {
  return JSON.stringify(encodePayloadUtf8(payload));
}

function prepareBody(body) {
  if (typeof body !== "string") return body;
  const text = body.trim();
  if (!text || !["{", "["].includes(text[0])) return body;
  try {
    return jsonBody(JSON.parse(body));
  } catch (err) {
    return body;
  }
}

async function api(path, options = {}) {
  const method = (options.method || "GET").toUpperCase();
  const fetchOptions = {
    ...options,
    credentials: "same-origin",
    headers: {
      "Content-Type": "application/json",
      ...(method === "GET" ? {} : { "X-CSRF-Token": state.csrfToken }),
      ...(options.headers || {})
    }
  };
  if ("body" in fetchOptions) {
    fetchOptions.body = prepareBody(fetchOptions.body);
  }
  const resp = await fetch(apiUrl(path), {
    ...fetchOptions
  });
  const data = await resp.json();
  if (resp.status === 401) {
    const err = new Error(data.message || "会话已失效，请重新登录。");
    err.sessionExpired = true;
    clearLoginState(err.message);
    throw err;
  }
  if (!resp.ok || !data.ok) {
    throw new Error(data.message || `HTTP ${resp.status}`);
  }
  return data.data;
}

async function loadAppVersion() {
  try {
    const data = await api("/api/health");
    const text = data.version ? `版本 ${data.version}` : "版本未知";
    if ($("loginVersion")) $("loginVersion").textContent = text;
    if ($("appVersion")) $("appVersion").textContent = text;
  } catch (err) {
    if ($("loginVersion")) $("loginVersion").textContent = "版本检查失败";
    if ($("appVersion")) $("appVersion").textContent = "版本检查失败";
  }
}

async function login() {
  $("loginMessage").textContent = "";
  try {
    const resp = await fetch("/api/login", {
      method: "POST",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json" },
      body: jsonBody({
        username: $("loginUser").value.trim(),
        password: $("loginPass").value
      })
    });
    const data = await resp.json();
    if (!resp.ok || !data.ok) {
      throw new Error(data.message || "登录失败");
    }
    state.csrfToken = data.data.csrfToken;
    state.username = data.data.username;
    state.role = data.data.role || "user";
    state.permissions = data.data.permissions || {};
    localStorage.setItem("llsvn_csrf", state.csrfToken);
    localStorage.setItem("llsvn_user", state.username);
    localStorage.setItem("llsvn_role", state.role);
    await enterApp();
  } catch (err) {
    $("loginMessage").textContent = err.message;
  }
}

function clearLoginState(message = "") {
  localStorage.removeItem("llsvn_csrf");
  localStorage.removeItem("llsvn_user");
  localStorage.removeItem("llsvn_role");
  state.csrfToken = "";
  state.username = "";
  state.role = "user";
  state.permissions = {};
  if (initializerPollTimer) {
    clearTimeout(initializerPollTimer);
    initializerPollTimer = null;
  }
  state.browser.repos = [];
  state.browser.recent = [];
  state.browser.favorites = [];
  state.browser.repoId = 0;
  state.browser.path = "/";
  state.browser.selectedFilePath = "";
  closeModal();
  $("appView").classList.add("hidden");
  $("loginView").classList.remove("hidden");
  $("loginPass").value = "";
  $("loginMessage").textContent = message;
}

async function logout() {
  try {
    if (state.username) {
      await api("/api/logout", { method: "POST" });
    }
  } catch (err) {
    if (err.sessionExpired) return;
    clearLoginState("本地已退出；服务端注销请求未完成，请确认网络状态。");
    return;
  }
  clearLoginState("已退出登录。");
}

async function enterApp() {
  applyRoleUi();
  $("loginView").classList.add("hidden");
  $("appView").classList.remove("hidden");
  try {
    await loadMe();
    if (isOrdinaryUser()) {
      showPage("browser");
    } else {
      showPage("dashboard");
      await loadAll();
    }
  } catch (err) {
    showError(err);
  }
}

async function loadMe() {
  const me = await api("/api/me");
  state.username = me.username || state.username;
  state.role = me.role || "user";
  state.permissions = me.permissions || {};
  localStorage.setItem("llsvn_user", state.username);
  localStorage.setItem("llsvn_role", state.role);
  loadBrowserPersonalState();
  applyRoleUi();
}

function showPage(page) {
  // 普通用户的客户端界面只允许进入仓库浏览；真正的权限边界仍由服务端 API 保证。
  if (isOrdinaryUser() && page !== "browser") page = "browser";
  // 初始化器拥有系统安装权限，只有超级管理员可以进入；服务端仍会再次执行 RBAC 校验。
  if (page === "initializer" && state.role !== "super") page = "dashboard";
  document.querySelectorAll(".page").forEach(el => el.classList.add("hidden"));
  document.querySelectorAll(".nav").forEach(el => el.classList.remove("active"));
  const pageElement = $(`${page}Page`);
  const navElement = document.querySelector(`[data-page="${page}"]`);
  if (!pageElement || !navElement) return;
  pageElement.classList.remove("hidden");
  navElement.classList.add("active");
  $("pageTitle").textContent = titles[page][0];
  $("subTitle").textContent = titles[page][1];
  if (page === "generated") {
    previewGenerated().catch(showError);
    loadSnapshots().catch(showError);
    loadRuleSnapshots().catch(showError);
  }
  if (page === "rules") {
    renderPermissionWorkspace();
  }
  if (page === "backups") {
    loadBackups().catch(showError);
  }
  if (page === "hooks") {
    loadHooks().catch(showError);
  }
  if (page === "browser") {
    loadBrowserRepos().catch(showError);
  }
  if (page === "takeover") {
    loadTakeoverPreview().catch(showError);
  }
  if (page === "initializer") {
    loadInitializerDetect(false).catch(showError);
    loadInitializerStatus().catch(showError);
  }
  if (page === "system") {
    loadSystemStatus().catch(showError);
  }
}

function toast(message) {
  const el = $("toast");
  el.textContent = message;
  el.classList.remove("hidden");
  setTimeout(() => el.classList.add("hidden"), 2400);
}

function showError(err) {
  if (err && err.sessionExpired) return;
  toast(err.message || String(err));
}

function pageSlice(key, rows) {
  const list = Array.isArray(rows) ? rows : [];
  const totalPages = Math.max(1, Math.ceil(list.length / PAGE_SIZE));
  const page = Math.min(Math.max(Number(state.pages[key] || 1), 1), totalPages);
  state.pages[key] = page;
  const start = (page - 1) * PAGE_SIZE;
  return list.slice(start, start + PAGE_SIZE);
}

function renderPager(key, total) {
  const el = $(`${key}Pager`);
  if (!el) return;
  const totalPages = Math.max(1, Math.ceil(Number(total || 0) / PAGE_SIZE));
  const page = Math.min(Math.max(Number(state.pages[key] || 1), 1), totalPages);
  state.pages[key] = page;
  el.innerHTML = `
    <span>共 ${total || 0} 条，每页 ${PAGE_SIZE} 条，第 ${page} / ${totalPages} 页</span>
    <button ${page <= 1 ? "disabled" : ""} onclick="setPage('${key}', 1)">首页</button>
    <button ${page <= 1 ? "disabled" : ""} onclick="setPage('${key}', ${page - 1})">上一页</button>
    <button ${page >= totalPages ? "disabled" : ""} onclick="setPage('${key}', ${page + 1})">下一页</button>
    <button ${page >= totalPages ? "disabled" : ""} onclick="setPage('${key}', ${totalPages})">末页</button>`;
}

function setPage(key, page) {
  state.pages[key] = page;
  const renderers = {
    users: renderUsers,
    groups: renderGroups,
    repos: renderRepos,
    rules: renderPermissionWorkspace,
    audit: renderAudit,
    backups: renderBackups,
    hooks: renderHooks,
    browserRepos: renderBrowserRepos,
    permissionAssignments: renderPermissionWorkspace,
    permissionMatrix: renderPermissionMatrix,
    snapshots: renderSnapshots,
    ruleSnapshots: renderRuleSnapshots,
    ruleQuality: renderRuleQuality,
    takeoverRepos: renderTakeoverPreview,
    takeoverUsers: renderTakeoverPreview,
    takeoverGroups: renderTakeoverPreview,
    takeoverRules: renderTakeoverPreview,
    takeoverWarnings: renderTakeoverPreview
  };
  if (renderers[key]) renderers[key]();
}

function openModal(title, bodyHtml, onSave, options = {}) {
  modalSaveHandler = onSave;
  $("modalRoot").innerHTML = `
    <section class="modal" role="dialog" aria-modal="true">
      <div class="modal-head">
        <h3>${html(title)}</h3>
        <button class="modal-close" onclick="closeModal()" title="关闭">×</button>
      </div>
      <div class="modal-body">${bodyHtml}</div>
      <div class="modal-foot">
        <button onclick="closeModal()">取消</button>
        <button class="primary" onclick="saveModal()">${html(options.saveText || "保存")}</button>
      </div>
    </section>`;
  $("modalRoot").classList.remove("hidden");
  setTimeout(() => {
    const first = $("modalRoot").querySelector("input:not([readonly]), select, textarea");
    if (first) first.focus();
  }, 0);
}

function closeModal() {
  modalSaveHandler = null;
  $("modalRoot").classList.add("hidden");
  $("modalRoot").innerHTML = "";
}

async function saveModal() {
  if (!modalSaveHandler) return;
  await modalSaveHandler();
}

function modalValue(id) {
  return ($(id)?.value || "").trim();
}

function checkedValues(selector) {
  return Array.from(document.querySelectorAll(selector))
    .filter(input => input.checked)
    .map(input => input.value);
}

function setAllMemberChecks(checked) {
  document.querySelectorAll(".member-check").forEach(input => {
    input.checked = checked;
  });
}

window.addEventListener("unhandledrejection", event => {
  // inline onclick 调用 async 函数时，异常不会自动显示到页面；统一转成 toast 便于现场排查。
  event.preventDefault();
  showError(event.reason || "操作失败");
});

async function loadAll() {
  const [users, groups, repos, rules, audit, permissionMatrix, ruleQuality] = await Promise.all([
    api("/api/users"),
    api("/api/groups"),
    api("/api/repos"),
    api("/api/permissions/rules"),
    api("/api/audit"),
    api("/api/permissions/matrix"),
    api("/api/permissions/quality")
  ]);
  state.users = users || [];
  state.groups = groups || [];
  state.repos = repos || [];
  state.rules = rules || [];
  state.audit = audit || [];
  state.permissionMatrix = permissionMatrix || { rows: [], columns: [], cells: [] };
  state.ruleQuality = ruleQuality || { ok: true, errorCount: 0, warningCount: 0, infoCount: 0, errors: [], warnings: [], infos: [] };
  renderAll();
}

function renderAll() {
  $("mUsers").textContent = state.users.length;
  $("mGroups").textContent = state.groups.length;
  $("mRepos").textContent = state.repos.length;
  $("mRules").textContent = state.rules.length;
  renderUsers();
  renderGroups();
  renderRepos();
  renderBrowserRepos();
  renderPermissionWorkspace();
  renderAudit();
  applyRoleUi();
}

function renderUsers() {
  const rows = pageSlice("users", state.users);
  renderPager("users", state.users.length);
  $("usersTable").innerHTML = `
    <thead><tr><th>ID</th><th>用户名</th><th>显示名</th><th>邮箱</th><th>状态</th><th>角色</th><th>最后登录</th><th>操作</th></tr></thead>
    <tbody>${rows.map(u => `
      <tr>
        <td>${u.id}</td>
        <td>${html(u.username)}</td>
        <td>${html(u.displayName)}</td>
        <td>${html(u.email)}</td>
        <td>${html(u.status)}</td>
        <td>${html(roleLabel(u.role))}</td>
        <td>${html(u.lastLoginAt)}</td>
        <td>
          ${hasPerm("canManageUsers") ? `<button onclick="editUser(${u.id})">编辑</button>` : ""}
          ${hasPerm("canManageUsers") ? `<button onclick="resetPassword(${u.id})">改密</button>` : ""}
          ${hasPerm("canManageUsers") ? `<button onclick="setUserStatus(${u.id}, '${u.status === "enabled" ? "disabled" : "enabled"}')">${u.status === "enabled" ? "禁用" : "启用"}</button>` : ""}
          ${hasPerm("canSetRole") ? `<button onclick="setUserRole(${u.id}, '${html(u.role || "user")}')">角色</button>` : ""}
          ${hasPerm("canManageUsers") ? `<button class="danger" onclick="deleteUser(${u.id})">删除</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

function renderGroups() {
  const rows = pageSlice("groups", state.groups);
  renderPager("groups", state.groups.length);
  $("groupsTable").innerHTML = `
    <thead><tr><th>ID</th><th>组名</th><th>显示名</th><th>成员</th><th>说明</th><th>操作</th></tr></thead>
    <tbody>${rows.map(g => `
      <tr>
        <td>${g.id}</td>
        <td>${html(g.groupName)}</td>
        <td>${html(g.displayName)}</td>
        <td>${html((g.members || []).join(", "))}</td>
        <td>${html(g.description)}</td>
        <td>
          ${hasPerm("canManageGroups") ? `<button onclick="editGroup(${g.id})">编辑</button>` : ""}
          ${hasPerm("canManageGroups") ? `<button onclick="editGroupMembers(${g.id})">成员</button>` : ""}
          ${hasPerm("canManageGroups") ? `<button class="danger" onclick="deleteGroup(${g.id})">删除</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

function renderRepos() {
  const rows = pageSlice("repos", state.repos);
  renderPager("repos", state.repos.length);
  $("reposTable").innerHTML = `
    <thead><tr><th>ID</th><th>仓库标识</th><th>显示名</th><th>服务器路径</th><th>实体</th><th>状态</th><th>说明</th><th>操作</th></tr></thead>
    <tbody>${rows.map(r => `
      <tr>
        <td>${r.id}</td>
        <td>${html(r.repoKey)}</td>
        <td>${html(r.displayName)}</td>
        <td>${html(r.repoPath)}</td>
        <td>${r.physicalExists ? "已创建" : "未创建"}</td>
        <td>${html(r.status)}</td>
        <td>${html(r.description)}</td>
        <td>
          ${hasPerm("canManageRepos") ? `<button onclick="editRepo(${r.id})">编辑</button>` : ""}
          ${hasPerm("canManageRepos") && !r.physicalExists ? `<button onclick="createRepoPhysical(${r.id})">创建实体仓库</button>` : ""}
          ${hasPerm("canManageRepos") ? `<button onclick="backupRepo(${r.id})">备份</button>` : ""}
          ${hasPerm("canManageRepos") ? `<button onclick="applyHook(${r.id})">应用Hook</button>` : ""}
          ${hasPerm("canManageRepos") ? `<button class="danger" ${r.physicalExists ? "disabled title=\"实体仓库存在，需先由管理员删除实体仓库目录\"" : `onclick="deleteRepo(${r.id})"`}>删除登记</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

function renderRuleRepos() {
  $("ruleRepo").innerHTML = state.repos
    .map(r => `<option value="${r.id}">${html(r.repoKey)} - ${html(r.displayName)}</option>`)
    .join("");
}

function renderBrowserRepos() {
  const list = $("browserRepoList");
  if (!list) return;
  const keyword = ($("browserRepoFilter")?.value || "").trim().toLowerCase();
  const repos = (state.browser.repos || []).filter(repo => {
    const text = `${repo.repoKey || ""} ${repo.displayName || ""} ${repo.description || ""}`.toLowerCase();
    return !keyword || text.includes(keyword);
  });
  const rows = pageSlice("browserRepos", repos);
  renderPager("browserRepos", repos.length);
  list.innerHTML = rows.length ? rows.map(repo => `
    <button class="repo-browser-item ${Number(repo.id) === Number(state.browser.repoId) ? "active" : ""}"
      onclick="selectBrowserRepo(${Number(repo.id)})">
      <strong>${html(repo.repoKey)}</strong>
      <span>${html(repo.displayName || repo.description || repo.repoPath || "")}</span>
      <small>${repo.physicalExists ? "实体已创建" : "实体缺失"} · 根权限 ${html(accessLabel(repo.rootAccess || ""))}</small>
    </button>`).join("") : `<div class="empty-state compact">没有可浏览的仓库</div>`;
  renderBrowserFavorites();
  renderBrowserRecent();
}

function storeBrowserRecent() {
  localStorage.setItem(browserPersonalStorageKey("recent", state.username), JSON.stringify(state.browser.recent || []));
}

function recordBrowserRecent(path, isFile) {
  const repo = browserSelectedRepo();
  if (!repo) return;
  const entry = {
    repoId: Number(repo.id),
    repoKey: repo.repoKey || "",
    displayName: repo.displayName || "",
    path: normalizeBrowserPath(path),
    isFile: Boolean(isFile),
    rev: state.browser.rev || "HEAD",
    lastAt: new Date().toISOString()
  };
  state.browser.recent = [
    entry,
    ...(state.browser.recent || []).filter(item =>
      !(Number(item.repoId) === Number(entry.repoId) && normalizeBrowserPath(item.path) === entry.path)
    )
  ].slice(0, 12);
  storeBrowserRecent();
  renderBrowserRecent();
}

function renderBrowserRecent() {
  const el = $("browserRecentList");
  if (!el) return;
  const rows = state.browser.recent || [];
  el.innerHTML = rows.length ? rows.map((item, index) => `
    <button class="repo-browser-item recent-item" onclick="openBrowserRecent(${index})">
      <strong>${html(item.path)}</strong>
      <span>${html(item.repoKey || item.displayName || `#${item.repoId}`)}</span>
      <small>${item.isFile ? "文件" : "目录"} · ${html(item.rev || "HEAD")}</small>
    </button>`).join("") : `<div class="empty-state compact">暂无最近访问</div>`;
}

async function openBrowserRecent(index) {
  const item = (state.browser.recent || [])[Number(index)];
  if (!item) return;
  state.browser.repoId = Number(item.repoId || 0);
  await loadBrowserYoungest();
  await prepareBrowserRevision(item.rev || "HEAD", false);
  renderBrowserRepos();
  if (item.isFile) {
    state.browser.path = browserParentPath(item.path);
    await loadBrowserTree(false);
    await openBrowserFile(item.path, item.rev);
  } else {
    await openBrowserPath(item.path);
  }
}

function clearBrowserRecent() {
  state.browser.recent = [];
  storeBrowserRecent();
  renderBrowserRecent();
}

function storeBrowserFavorites() {
  localStorage.setItem(browserPersonalStorageKey("favorites", state.username), JSON.stringify(state.browser.favorites || []));
}

function browserCurrentTargetPath() {
  return normalizeBrowserPath(state.browser.selectedFilePath || state.browser.path || "/");
}

function browserFavoriteKey(repoId, path) {
  return `${Number(repoId || 0)}|${normalizeBrowserPath(path)}`;
}

function isBrowserFavorite(path) {
  const key = browserFavoriteKey(state.browser.repoId, path);
  return (state.browser.favorites || []).some(item => browserFavoriteKey(item.repoId, item.path) === key);
}

function toggleBrowserFavorite(path, isFile) {
  const repo = browserSelectedRepo();
  if (!repo) return;
  const normalizedPath = normalizeBrowserPath(path || browserCurrentTargetPath());
  const key = browserFavoriteKey(repo.id, normalizedPath);
  if (isBrowserFavorite(normalizedPath)) {
    state.browser.favorites = (state.browser.favorites || []).filter(item => browserFavoriteKey(item.repoId, item.path) !== key);
    toast("已取消收藏");
  } else {
    state.browser.favorites = [{
      repoId: Number(repo.id),
      repoKey: repo.repoKey || "",
      displayName: repo.displayName || "",
      path: normalizedPath,
      isFile: Boolean(isFile),
      rev: state.browser.rev || "HEAD",
      addedAt: new Date().toISOString()
    }, ...(state.browser.favorites || [])].slice(0, 40);
    toast("已加入收藏");
  }
  storeBrowserFavorites();
  renderBrowserFavorites();
  renderBrowserWorkspace();
}

function renderBrowserFavorites() {
  const el = $("browserFavoriteList");
  if (!el) return;
  const rows = state.browser.favorites || [];
  el.innerHTML = rows.length ? rows.map((item, index) => `
    <button class="repo-browser-item recent-item" onclick="openBrowserFavorite(${index})">
      <strong>${html(item.path)}</strong>
      <span>${html(item.repoKey || item.displayName || `#${item.repoId}`)}</span>
      <small>${item.isFile ? "文件" : "目录"} · ${html(item.rev || "HEAD")}</small>
    </button>`).join("") : `<div class="empty-state compact">暂无收藏路径</div>`;
}

async function openBrowserFavorite(index) {
  const item = (state.browser.favorites || [])[Number(index)];
  if (!item) return;
  state.browser.repoId = Number(item.repoId || 0);
  await prepareBrowserRevision(item.rev || "HEAD", false);
  renderBrowserRepos();
  if (item.isFile) {
    state.browser.path = browserParentPath(item.path);
    await loadBrowserTree(false);
    await openBrowserFile(item.path, item.rev, true);
  } else {
    await openBrowserPath(item.path);
  }
}

function clearBrowserFavorites() {
  state.browser.favorites = [];
  storeBrowserFavorites();
  renderBrowserFavorites();
  renderBrowserWorkspace();
}

function renderSimulateRepos() {
  $("simulateRepo").innerHTML = state.repos
    .map(r => `<option value="${r.id}">${html(r.repoKey)} - ${html(r.displayName)}</option>`)
    .join("");
}

function repoName(id) {
  const repo = state.repos.find(r => Number(r.id) === Number(id));
  return repo ? repo.repoKey : id;
}

function accessLabel(value) {
  return {
    none: "无权限",
    r: "只读",
    rw: "读写",
    "": "未设置"
  }[value || ""] || value || "未设置";
}

function normalizePermissionPath() {
  const input = $("permissionPath");
  if (!input) return "/";
  let value = (input.value || "/").trim().replaceAll("\\", "/");
  if (!value) value = "/";
  if (!value.startsWith("/")) value = `/${value}`;
  while (value.includes("//")) value = value.replaceAll("//", "/");
  input.value = value;
  return value;
}

function selectedPermissionRepo() {
  let repo = state.repos.find(item => Number(item.id) === Number(state.selectedPermissionRepoId));
  if (!repo && state.repos.length) {
    repo = state.repos[0];
    state.selectedPermissionRepoId = Number(repo.id);
  }
  return repo || null;
}

function directPermissionRule(repoId, path, subjectType, subjectKey) {
  for (let i = state.rules.length - 1; i >= 0; i -= 1) {
    const rule = state.rules[i];
    if (
      Number(rule.repoId) === Number(repoId) &&
      (rule.path || "/") === path &&
      rule.subjectType === subjectType &&
      (subjectType === "all" || (rule.subjectKey || "") === (subjectKey || ""))
    ) {
      return rule;
    }
  }
  return null;
}

function strongerAccess(left, right) {
  const weight = { none: 0, "": 0, r: 1, rw: 2 };
  return (weight[left || ""] || 0) >= (weight[right || ""] || 0) ? left : right;
}

function inheritedGroupAccess(repoId, path, username) {
  let inherited = "";
  state.groups.forEach(group => {
    if (!(group.members || []).includes(username)) return;
    const rule = directPermissionRule(repoId, path, "group", group.groupName);
    if (rule) inherited = strongerAccess(inherited, rule.accessLevel || "");
  });
  return inherited;
}

function permissionSubjectRows() {
  if (state.permissionSubjectType === "user") {
    return state.users.map(user => ({
      type: "user",
      key: user.username,
      name: user.username,
      displayName: user.displayName || user.username,
      extra: user.email || ""
    }));
  }

  return state.groups.map(group => ({
    type: "group",
    key: group.groupName,
    name: group.groupName,
    displayName: group.displayName || group.groupName,
    extra: `${(group.members || []).length} 个成员`
  }));
}

function renderAccessButtons(row, directAccess) {
  const disabled = hasPerm("canManagePermissions") ? "" : "disabled";
  return ["none", "r", "rw"].map(access => `
    <button
      class="access-choice ${directAccess === access ? "active" : ""} access-${access}"
      data-type="${html(row.type)}"
      data-key="${html(encodeURIComponent(row.key || ""))}"
      data-access="${access}"
      onclick="setVisualPermissionFromButton(this)"
      ${disabled}>${accessLabel(access)}</button>`).join("");
}

// 渲染权限工作台：左侧选择仓库，右侧按用户组/用户批量配置当前路径权限。
function renderPermissionWorkspace() {
  const repoList = $("permissionRepoList");
  const table = $("permissionAssignmentsTable");
  if (!repoList || !table) return;

  const repo = selectedPermissionRepo();
  const path = normalizePermissionPath();
  repoList.innerHTML = state.repos.length
    ? state.repos.map(item => `
      <button class="repo-item ${Number(item.id) === Number(state.selectedPermissionRepoId) ? "active" : ""}"
        onclick="selectPermissionRepo(${Number(item.id)})">
        <strong>${html(item.repoKey)}</strong>
        <span>${html(item.displayName || item.repoPath || "")}</span>
      </button>`).join("")
    : `<p class="muted">暂无仓库，请先在“仓库”模块登记仓库。</p>`;

  $("permissionRepoTitle").textContent = repo
    ? `${repairMojibake(repo.repoKey)} 权限`
    : "请选择仓库";

  const groupTab = $("permissionTabGroup");
  const userTab = $("permissionTabUser");
  if (groupTab) groupTab.classList.toggle("active", state.permissionSubjectType === "group");
  if (userTab) userTab.classList.toggle("active", state.permissionSubjectType === "user");

  if (!repo) {
    table.innerHTML = `<tbody><tr><td>暂无可分配权限的仓库。</td></tr></tbody>`;
    renderPager("permissionAssignments", 0);
    applyRoleUi();
    return;
  }

  const allRows = permissionSubjectRows();
  const rows = pageSlice("permissionAssignments", allRows);
  renderPager("permissionAssignments", allRows.length);
  table.innerHTML = `
    <thead><tr><th>主体</th><th>说明</th><th>当前权限</th><th>配置</th></tr></thead>
    <tbody>${rows.length ? rows.map(row => {
      const direct = directPermissionRule(repo.id, path, row.type, row.key);
      const directAccess = direct ? (direct.accessLevel || "none") : "";
      const inherited = row.type === "user" ? inheritedGroupAccess(repo.id, path, row.key) : "";
      const inheritedText = (!directAccess && inherited) ? `，继承用户组：${accessLabel(inherited)}` : "";
      return `
        <tr>
          <td><strong>${html(row.displayName)}</strong><br><span class="muted">${html(row.name)}</span></td>
          <td>${html(row.extra || "")}</td>
          <td>${html(accessLabel(directAccess))}${html(inheritedText)}</td>
          <td><div class="access-buttons">${renderAccessButtons(row, directAccess)}</div></td>
        </tr>`;
    }).join("") : `<tr><td colspan="4">暂无${state.permissionSubjectType === "user" ? "用户" : "用户组"}可分配。</td></tr>`}</tbody>`;
  applyRoleUi();
}

function selectPermissionRepo(id) {
  state.selectedPermissionRepoId = Number(id || 0);
  state.pages.permissionAssignments = 1;
  renderPermissionWorkspace();
}

function setPermissionSubjectType(type) {
  state.permissionSubjectType = type === "user" ? "user" : "group";
  state.pages.permissionAssignments = 1;
  renderPermissionWorkspace();
}

async function setVisualPermissionFromButton(button) {
  await setVisualPermission(
    button.dataset.type || "user",
    decodeURIComponent(button.dataset.key || ""),
    button.dataset.access || "none"
  );
}

// 将界面化的“无权限/只读/读写”按钮转换为结构化权限规则保存到后端。
async function setVisualPermission(subjectType, subjectKey, accessLevel) {
  const repo = selectedPermissionRepo();
  if (!repo) {
    toast("请先选择仓库");
    return;
  }
  await api("/api/permissions/rules", {
    method: "POST",
    body: JSON.stringify({
      repoId: Number(repo.id),
      path: normalizePermissionPath(),
      subjectType,
      subjectKey,
      accessLevel
    })
  });
  toast("权限已保存");
  await loadAll();
}

function renderRules() {
  const rows = pageSlice("rules", state.rules);
  renderPager("rules", state.rules.length);
  $("rulesTable").innerHTML = `
    <thead><tr><th>ID</th><th>仓库</th><th>路径</th><th>主体类型</th><th>主体</th><th>权限</th><th>操作</th></tr></thead>
    <tbody>${rows.map(r => `
      <tr>
        <td>${r.id}</td>
        <td>${html(repoName(r.repoId))}</td>
        <td>${html(r.path)}</td>
        <td>${html(r.subjectType)}</td>
        <td>${html(r.subjectKey || "*")}</td>
        <td>${html(r.accessLevel)}</td>
        <td>${hasPerm("canManagePermissions") ? `<button onclick="deleteRule(${r.id})">删除</button>` : ""}</td>
      </tr>`).join("")}</tbody>`;
}

function renderRuleQuality() {
  const summary = $("ruleQualitySummary");
  const table = $("ruleQualityTable");
  if (!summary || !table) return;

  const quality = state.ruleQuality || {};
  const errors = quality.errors || [];
  const warnings = quality.warnings || [];
  const infos = quality.infos || [];
  const rows = [
    ...errors.map(item => ({ ...item, severity: item.severity || "error" })),
    ...warnings.map(item => ({ ...item, severity: item.severity || "warning" })),
    ...infos.map(item => ({ ...item, severity: item.severity || "info" }))
  ];
  const pageRows = pageSlice("ruleQuality", rows);
  renderPager("ruleQuality", rows.length);
  const isOk = Number(quality.errorCount || 0) === 0;
  summary.className = `message ${isOk ? "quality-ok" : "quality-error"}`;
  summary.textContent = isOk
    ? `检查通过：错误 ${quality.errorCount || 0}，警告 ${quality.warningCount || 0}，提示 ${quality.infoCount || 0}`
    : `发现 ${quality.errorCount || 0} 个错误，生成 authz/passwd 前需要先处理。警告 ${quality.warningCount || 0}，提示 ${quality.infoCount || 0}`;

  table.innerHTML = `
    <thead><tr><th>级别</th><th>规则</th><th>仓库</th><th>路径</th><th>主体</th><th>说明</th></tr></thead>
    <tbody>${rows.length ? pageRows.map(item => `
      <tr>
        <td class="issue-${html(item.severity)}">${html(item.severity)}</td>
        <td>${item.ruleId ? `#${item.ruleId}` : "-"}</td>
        <td>${html(repoName(item.repoId || ""))}</td>
        <td>${html(item.path || "")}</td>
        <td>${html(item.subjectType || "")}:${html(item.subjectKey || "*")}</td>
        <td>${html(item.message || "")}</td>
      </tr>`).join("") : `<tr><td colspan="6">暂无质量问题。</td></tr>`}</tbody>`;
}

function permissionColumns() {
  const columns = state.permissionMatrix?.columns || [];
  if (columns.length) {
    return columns;
  }

  const map = new Map();
  state.repos.forEach(repo => map.set(`${repo.id}:/`, { repoId: repo.id, path: "/", title: `${repo.repoKey}:/` }));
  state.rules.forEach(rule => {
    const repo = state.repos.find(r => Number(r.id) === Number(rule.repoId));
    if (!repo) return;
    map.set(`${rule.repoId}:${rule.path}`, { repoId: rule.repoId, path: rule.path, title: `${repo.repoKey}:${rule.path}` });
  });
  return Array.from(map.values());
}

function permissionRows() {
  const rowsFromApi = state.permissionMatrix?.rows || [];
  if (rowsFromApi.length) {
    return rowsFromApi;
  }

  const rows = [];
  state.groups.forEach(group => rows.push({ type: "group", key: group.groupName, title: `@${group.groupName}` }));
  state.users.forEach(user => rows.push({ type: "user", key: user.username, title: user.username }));
  rows.push({ type: "all", key: "*", title: "*" });
  return rows;
}

function directAccessFor(row, col) {
  const cell = (state.permissionMatrix?.cells || []).find(item =>
    Number(item.repoId) === Number(col.repoId) &&
    item.path === col.path &&
    item.rowType === row.type &&
    item.rowKey === row.key
  );
  if (cell) {
    return { accessLevel: cell.accessLevel || "", ruleId: cell.ruleId || 0 };
  }

  let rule = null;
  state.rules.forEach(item => {
    if (
    Number(item.repoId) === Number(col.repoId) &&
    item.path === col.path &&
    item.subjectType === row.type &&
    (row.type === "all" || item.subjectKey === row.key)
    ) {
      rule = item;
    }
  });
  return rule ? { accessLevel: rule.accessLevel, ruleId: rule.id } : { accessLevel: "", ruleId: 0 };
}

function renderPermissionMatrix() {
  const table = $("permissionMatrixTable");
  if (!table) return;
  const cols = permissionColumns();
  const allRows = permissionRows();
  const rows = pageSlice("permissionMatrix", allRows);
  renderPager("permissionMatrix", allRows.length);
  table.innerHTML = `
    <thead><tr><th>主体</th>${cols.map(col => `<th>${html(col.title)}</th>`).join("")}</tr></thead>
    <tbody>${rows.map(row => `
      <tr>
        <td>${html(row.title)}</td>
        ${cols.map(col => {
          const cell = directAccessFor(row, col);
          const access = cell.accessLevel || "";
          const title = access ? `规则 #${cell.ruleId}：${access}` : (hasPerm("canManagePermissions") ? "点击设置权限" : "无直接规则");
          const click = hasPerm("canManagePermissions") ? `onclick="quickSetMatrixRuleFromButton(this)"` : "disabled";
          return `<td><button class="matrix-btn ${access ? "has-access" : "empty-access"}" title="${html(title)}" data-type="${html(row.type)}" data-key="${html(encodeURIComponent(row.key || ""))}" data-repo-id="${Number(col.repoId)}" data-path="${html(encodeURIComponent(col.path || "/"))}" ${click}>${html(access || "-")}</button></td>`;
        }).join("")}
      </tr>`).join("")}</tbody>`;
}

async function quickSetMatrixRuleFromButton(button) {
  await quickSetMatrixRule(
    button.dataset.type || "user",
    decodeURIComponent(button.dataset.key || ""),
    Number(button.dataset.repoId || 0),
    decodeURIComponent(button.dataset.path || "/"),
    button.textContent === "-" ? "rw" : button.textContent
  );
}

async function quickSetMatrixRule(type, key, repoId, path, defaultAccess = "rw") {
  if (!hasPerm("canManagePermissions")) {
    toast("当前角色只能查看权限矩阵");
    return;
  }
  const accessLevel = (prompt("请输入权限：none / r / rw", defaultAccess) || "").trim();
  if (!accessLevel) return;
  if (!["none", "r", "rw"].includes(accessLevel)) {
    toast("权限只能填写 none / r / rw");
    return;
  }
  await api("/api/permissions/rules", {
    method: "POST",
    body: JSON.stringify({
      repoId,
      path,
      subjectType: type,
      subjectKey: type === "all" ? "" : key,
      accessLevel
    })
  });
  toast("矩阵规则已保存");
  await loadAll();
}

function renderAudit() {
  const recent = state.audit.slice(-6).reverse();
  const rows = pageSlice("audit", state.audit.slice().reverse());
  renderPager("audit", state.audit.length);
  $("recentAudit").innerHTML = recent.map(a => `
    <div class="timeline-item">
      <span class="muted">${html(a.createdAt)}</span>
      <span>${html(a.actor)} ${html(a.action)} ${html(a.targetType)}:${html(a.targetId)} ${html(a.result)}</span>
    </div>`).join("");

  $("auditTable").innerHTML = `
    <thead><tr><th>ID</th><th>时间</th><th>操作人</th><th>动作</th><th>对象</th><th>结果</th><th>IP</th><th>User-Agent</th><th>消息</th><th>变更前</th><th>变更后</th></tr></thead>
    <tbody>${rows.map(a => `
      <tr>
        <td>${a.id}</td>
        <td>${html(a.createdAt)}</td>
        <td>${html(a.actor)}</td>
        <td>${html(a.action)}</td>
        <td>${html(a.targetType)}:${html(a.targetId)}</td>
        <td>${html(a.result)}</td>
        <td>${html(a.clientIp || "")}</td>
        <td>${html(a.userAgent || "")}</td>
        <td>${html(a.message)}</td>
        <td><code>${html(shortJson(a.beforeJson))}</code></td>
        <td><code>${html(shortJson(a.afterJson))}</code></td>
      </tr>`).join("")}</tbody>`;
}

function shortJson(value) {
  const text = String(value || "");
  return text.length > 120 ? `${text.slice(0, 120)}...` : text;
}

function openUserModal(id = 0) {
  const user = state.users.find(u => Number(u.id) === Number(id));
  const editing = Boolean(user);
  openModal(editing ? "编辑用户" : "新增用户", `
    <div class="modal-form">
      <label>用户名<input id="modalUserName" ${editing ? "readonly" : ""} value="${html(user?.username || "")}" placeholder="zhangsan" /></label>
      <label>显示名<input id="modalUserDisplay" value="${html(user?.displayName || "")}" placeholder="张三" /></label>
      <label>邮箱<input id="modalUserEmail" value="${html(user?.email || "")}" placeholder="user@example.com" /></label>
      ${editing ? "" : `<label>初始密码<input id="modalUserPass" type="password" placeholder="不少于 1 位" /></label>`}
    </div>`, async () => {
      if (editing) {
        await api("/api/users/update", {
          method: "POST",
          body: JSON.stringify({
            id,
            displayName: modalValue("modalUserDisplay"),
            email: modalValue("modalUserEmail")
          })
        });
        toast("用户已更新");
      } else {
        await api("/api/users", {
          method: "POST",
          body: JSON.stringify({
            username: modalValue("modalUserName"),
            displayName: modalValue("modalUserDisplay"),
            email: modalValue("modalUserEmail"),
            password: $("modalUserPass").value
          })
        });
        toast("用户已保存");
      }
      closeModal();
      await loadAll();
    });
}

function editUser(id) {
  openUserModal(id);
}

async function deleteUser(id) {
  const user = state.users.find(u => Number(u.id) === Number(id));
  if (!user) return;
  if (!confirm(`确认删除用户 ${repairMojibake(user.username)}？会同步清理用户组成员关系和该用户权限规则。`)) return;
  await api("/api/users/delete", {
    method: "POST",
    body: JSON.stringify({ id })
  });
  toast("用户已删除");
  await loadAll();
}

async function resetPassword(id) {
  const password = prompt("请输入新密码");
  if (!password) return;
  await api("/api/users/password", {
    method: "POST",
    body: JSON.stringify({ id, password })
  });
  toast("密码已重置");
  await loadAll();
}

async function setUserStatus(id, status) {
  await api("/api/users/status", {
    method: "POST",
    body: JSON.stringify({ id, status })
  });
  toast("用户状态已更新");
  await loadAll();
}

function setUserRole(id, currentRole) {
  openModal("分配角色", `
    <div class="modal-form">
      <label class="wide">角色
        <select id="modalUserRole">
          <option value="super">超级管理员</option>
          <option value="sysadmin">系统管理员</option>
          <option value="repo_admin">仓库管理员</option>
          <option value="auditor">审计员</option>
          <option value="user">普通用户</option>
        </select>
      </label>
    </div>`, async () => {
      await api("/api/users/role", {
        method: "POST",
        body: JSON.stringify({ id, role: $("modalUserRole").value })
      });
      toast("用户角色已更新");
      closeModal();
      await loadMe();
      await loadAll();
    });
  $("modalUserRole").value = currentRole || "user";
}

function openGroupModal(id = 0) {
  const group = state.groups.find(g => Number(g.id) === Number(id));
  const editing = Boolean(group);
  openModal(editing ? "编辑用户组" : "新增用户组", `
    <div class="modal-form">
      <label>组名<input id="modalGroupName" ${editing ? "readonly" : ""} value="${html(group?.groupName || "")}" placeholder="dev" /></label>
      <label>显示名<input id="modalGroupDisplay" value="${html(group?.displayName || "")}" placeholder="开发组" /></label>
      <label class="wide">说明<input id="modalGroupDesc" value="${html(group?.description || "")}" placeholder="负责项目开发" /></label>
    </div>`, async () => {
      if (editing) {
        await api("/api/groups/update", {
          method: "POST",
          body: JSON.stringify({
            id,
            displayName: modalValue("modalGroupDisplay"),
            description: modalValue("modalGroupDesc")
          })
        });
        toast("用户组已更新");
      } else {
        await api("/api/groups", {
          method: "POST",
          body: JSON.stringify({
            groupName: modalValue("modalGroupName"),
            displayName: modalValue("modalGroupDisplay"),
            description: modalValue("modalGroupDesc")
          })
        });
        toast("用户组已保存");
      }
      closeModal();
      await loadAll();
    });
}

function editGroup(id) {
  openGroupModal(id);
}

async function deleteGroup(id) {
  const group = state.groups.find(g => Number(g.id) === Number(id));
  if (!group) return;
  if ((group.members || []).length > 0) {
    toast("用户组下还有成员，不能删除。请先在成员窗口移除成员。");
    return;
  }
  if (!confirm(`确认删除用户组 ${repairMojibake(group.groupName)}？会同步清理成员关系和该组权限规则。`)) return;
  await api("/api/groups/delete", {
    method: "POST",
    body: JSON.stringify({ id })
  });
  toast("用户组已删除");
  await loadAll();
}

function editGroupMembers(id) {
  const group = state.groups.find(g => Number(g.id) === Number(id));
  if (!group) return;
  const selected = new Set((group.members || []).map(String));
  const choices = state.users.map(user => `
    <label class="choice-row">
      <input class="member-check" type="checkbox" value="${html(user.username)}" ${selected.has(user.username) ? "checked" : ""} />
      <span>${html(user.username)} · ${html(user.displayName || "")}</span>
    </label>`).join("");
  openModal("维护用户组成员", `
    <div class="actions">
      <button onclick="setAllMemberChecks(true)">全选</button>
      <button onclick="setAllMemberChecks(false)">清空</button>
    </div>
    <div class="choice-list">${choices || "<p class=\"message\">暂无用户可选。</p>"}</div>`, async () => {
      const members = checkedValues(".member-check").join(",");
      await api("/api/groups/members", {
        method: "POST",
        body: JSON.stringify({ id, members })
      });
      toast("成员已更新");
      closeModal();
      await loadAll();
    });
}

function openRepoModal(id = 0) {
  const repo = state.repos.find(r => Number(r.id) === Number(id));
  const editing = Boolean(repo);
  openModal(editing ? "编辑仓库登记" : "新增仓库登记", `
    <div class="modal-form">
      <label>仓库标识<input id="modalRepoKey" ${editing ? "readonly" : ""} value="${html(repo?.repoKey || "")}" placeholder="project-a" /></label>
      <label>显示名<input id="modalRepoDisplay" value="${html(repo?.displayName || "")}" placeholder="项目 A" /></label>
      <label class="wide">服务器路径<input id="modalRepoPath" value="${html(repo?.repoPath || "")}" placeholder="/var/svn/repos/project-a" /></label>
      <label class="wide">说明<input id="modalRepoDesc" value="${html(repo?.description || "")}" placeholder="业务系统源码仓库" /></label>
    </div>`, async () => {
      if (editing) {
        await api("/api/repos/update", {
          method: "POST",
          body: JSON.stringify({
            id,
            displayName: modalValue("modalRepoDisplay"),
            repoPath: modalValue("modalRepoPath"),
            description: modalValue("modalRepoDesc")
          })
        });
        toast("仓库登记已更新");
      } else {
        await api("/api/repos", {
          method: "POST",
          body: JSON.stringify({
            repoKey: modalValue("modalRepoKey"),
            displayName: modalValue("modalRepoDisplay"),
            repoPath: modalValue("modalRepoPath"),
            description: modalValue("modalRepoDesc")
          })
        });
        toast("仓库登记已保存");
      }
      closeModal();
      await loadAll();
    });
}

function editRepo(id) {
  openRepoModal(id);
}

async function createRepoPhysical(id) {
  const repo = state.repos.find(r => Number(r.id) === Number(id));
  if (!repo) return;
  if (!confirm(`确认创建实体仓库 ${repairMojibake(repo.repoKey)}？`)) return;
  const data = await api("/api/repos/create-physical", {
    method: "POST",
    body: JSON.stringify({ repoId: id })
  });
  toast(`实体仓库已创建：${data.createdPath || data.repoPath}`);
  await loadAll();
}

async function deleteRepo(id) {
  if (!confirm("确认删除这个仓库登记？只删除平台记录和相关权限规则，不会删除磁盘上的 SVN 仓库目录。")) return;
  await api("/api/repos/delete", {
    method: "POST",
    body: JSON.stringify({ repoId: id })
  });
  toast("仓库登记已删除");
  await loadAll();
}

async function addRule() {
  await api("/api/permissions/rules", {
    method: "POST",
    body: JSON.stringify({
      repoId: Number($("ruleRepo").value),
      path: $("rulePath").value.trim() || "/",
      subjectType: $("ruleSubjectType").value,
      subjectKey: $("ruleSubjectKey").value.trim(),
      accessLevel: $("ruleAccess").value
    })
  });
  $("ruleSubjectKey").value = "";
  toast("权限规则已保存");
  await loadAll();
}

async function loadRuleQuality() {
  state.ruleQuality = await api("/api/permissions/quality");
  renderRuleQuality();
}

async function deleteRule(id) {
  if (!confirm("确认删除这条权限规则？")) return;
  await api("/api/permissions/rules/delete", {
    method: "POST",
    body: JSON.stringify({ id })
  });
  toast("权限规则已删除");
  await loadAll();
}

async function simulatePermission() {
  const data = await api("/api/permissions/simulate", {
    method: "POST",
    body: JSON.stringify({
      username: $("simulateUser").value.trim(),
      repoId: Number($("simulateRepo").value || 0),
      path: $("simulatePath").value.trim() || "/"
    })
  });
  $("simulateOutput").textContent = JSON.stringify(data, null, 2);
}

async function previewGenerated() {
  const data = await api("/api/permissions/preview");
  if (data.quality) {
    state.ruleQuality = data.quality;
    renderRuleQuality();
  }
  $("authzPreview").value = data.authz || "";
  $("passwdPreview").value = data.passwd || "";
  const authzDiff = data.authzDiff || {};
  const passwdDiff = data.passwdDiff || {};
  $("authzDiffPreview").value = authzDiff.text || "";
  $("passwdDiffPreview").value = passwdDiff.text || "";
  if (data.canGenerate === false) {
    $("generatedMessage").textContent =
      `${data.message || "权限规则存在错误，已阻止生成预览。"} 错误 ${state.ruleQuality.errorCount || 0}，警告 ${state.ruleQuality.warningCount || 0}。`;
    return;
  }
  $("generatedMessage").textContent =
    `输出路径：${data.authzPath} / ${data.passwdPath}；` +
    `最近快照：${data.hasSnapshot ? data.lastSnapshotAt : "无"}；` +
    `authz 变更 ${authzDiff.adds || 0}/${authzDiff.deletes || 0}/${authzDiff.changes || 0}，` +
    `passwd 变更 ${passwdDiff.adds || 0}/${passwdDiff.deletes || 0}/${passwdDiff.changes || 0}`;
}

async function applyGenerated() {
  if (!confirm("确认写入生成的 authz/passwd 文件？")) return;
  const data = await api("/api/permissions/apply", { method: "POST", body: "{}" });
  $("generatedMessage").textContent = `已写入：${data.authzPath} / ${data.passwdPath}`;
  toast("配置文件已生成");
  await loadAll();
  await previewGenerated();
  await loadSnapshots();
}

async function loadSnapshots() {
  const table = $("snapshotsTable");
  if (!table) return;
  state.snapshots = await api("/api/permissions/snapshots");
  renderSnapshots();
}

function renderSnapshots() {
  const table = $("snapshotsTable");
  if (!table) return;
  const rows = pageSlice("snapshots", state.snapshots || []);
  renderPager("snapshots", (state.snapshots || []).length);
  table.innerHTML = `
    <thead><tr><th>ID</th><th>时间</th><th>操作人</th><th>结果</th><th>消息</th><th>操作</th></tr></thead>
    <tbody>${rows.map(s => `
      <tr>
        <td>${s.id}</td>
        <td>${html(s.createdAt)}</td>
        <td>${html(s.createdBy)}</td>
        <td>${html(s.result)}</td>
        <td>${html(s.message)}</td>
        <td>
          <button onclick="viewSnapshot(${s.id})">查看</button>
          <button onclick="previewRollback(${s.id})">预览回滚</button>
          ${hasPerm("canManagePermissions") ? `<button class="danger" onclick="rollbackSnapshot(${s.id})">回滚</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

async function viewSnapshot(id) {
  const data = await api(`/api/permissions/snapshots/view?id=${id}`);
  $("authzPreview").value = data.authz || "";
  $("passwdPreview").value = data.passwd || "";
  $("authzDiffPreview").value = "";
  $("passwdDiffPreview").value = "";
  $("generatedMessage").textContent = `正在查看快照 #${data.id}，创建时间：${data.createdAt}`;
}

async function previewRollback(id) {
  const data = await api(`/api/permissions/snapshots/rollback-preview?id=${id}`);
  $("authzPreview").value = data.snapshot?.authz || "";
  $("passwdPreview").value = data.snapshot?.passwd || "";
  $("authzDiffPreview").value = data.authzDiff?.text || "";
  $("passwdDiffPreview").value = data.passwdDiff?.text || "";
  $("generatedMessage").textContent =
    `回滚预览 #${id}：authz 变更 ${data.authzDiff?.adds || 0}/${data.authzDiff?.deletes || 0}/${data.authzDiff?.changes || 0}，` +
    `passwd 变更 ${data.passwdDiff?.adds || 0}/${data.passwdDiff?.deletes || 0}/${data.passwdDiff?.changes || 0}`;
}

async function rollbackSnapshot(id) {
  await previewRollback(id);
  if (!confirm(`确认回滚到快照 #${id}？当前 authz/passwd 会先备份再替换。`)) return;
  const data = await api("/api/permissions/snapshots/rollback", {
    method: "POST",
    body: JSON.stringify({ id })
  });
  $("generatedMessage").textContent = data.message || `已回滚到快照 #${id}`;
  toast("快照回滚完成");
  await loadAll();
  await previewGenerated();
  await loadSnapshots();
}

async function loadRuleSnapshots() {
  const table = $("ruleSnapshotsTable");
  if (!table) return;
  state.ruleSnapshots = await api("/api/permissions/rule-snapshots");
  renderRuleSnapshots();
}

function renderRuleSnapshots() {
  const table = $("ruleSnapshotsTable");
  if (!table) return;
  const rows = pageSlice("ruleSnapshots", state.ruleSnapshots || []);
  renderPager("ruleSnapshots", (state.ruleSnapshots || []).length);
  table.innerHTML = `
    <thead><tr><th>ID</th><th>时间</th><th>操作人</th><th>用户</th><th>组</th><th>仓库</th><th>规则</th><th>说明</th><th>操作</th></tr></thead>
    <tbody>${rows.map(s => `
      <tr>
        <td>${s.id}</td>
        <td>${html(s.createdAt)}</td>
        <td>${html(s.createdBy)}</td>
        <td>${s.userCount}</td>
        <td>${s.groupCount}</td>
        <td>${s.repoCount}</td>
        <td>${s.ruleCount}</td>
        <td>${html(s.message)}</td>
        <td>
          <button onclick="viewRuleSnapshot(${s.id})">查看</button>
          <button onclick="previewRuleSnapshotRollback(${s.id})">预览回滚</button>
          ${hasPerm("canManageRuleSnapshots") ? `<button class="danger" onclick="rollbackRuleSnapshot(${s.id})">回滚</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

async function createRuleSnapshot() {
  const message = prompt("快照说明", "手工结构化规则快照") || "";
  const data = await api("/api/permissions/rule-snapshots", {
    method: "POST",
    body: JSON.stringify({ message })
  });
  $("ruleSnapshotPreview").value = JSON.stringify(data.content || data, null, 2);
  $("generatedMessage").textContent = `已创建结构化规则快照 #${data.id}`;
  toast("结构化规则快照已创建");
  await loadRuleSnapshots();
}

async function viewRuleSnapshot(id) {
  const data = await api(`/api/permissions/rule-snapshots/view?id=${id}`);
  $("ruleSnapshotPreview").value = JSON.stringify(data.content || data, null, 2);
  $("generatedMessage").textContent = `正在查看结构化规则快照 #${data.id}`;
}

async function previewRuleSnapshotRollback(id) {
  const data = await api(`/api/permissions/rule-snapshots/rollback-preview?id=${id}`);
  $("ruleSnapshotPreview").value = JSON.stringify(data.target || {}, null, 2);
  $("authzDiffPreview").value = data.diff?.text || "";
  $("passwdDiffPreview").value = "";
  $("generatedMessage").textContent =
    `结构化回滚预览 #${id}：变更 ${data.diff?.adds || 0}/${data.diff?.deletes || 0}/${data.diff?.changes || 0}`;
}

async function rollbackRuleSnapshot(id) {
  await previewRuleSnapshotRollback(id);
  if (!confirm(`确认回滚到结构化规则快照 #${id}？用户、用户组、仓库和权限规则会恢复到该版本。`)) return;
  const data = await api("/api/permissions/rule-snapshots/rollback", {
    method: "POST",
    body: JSON.stringify({ id })
  });
  $("authzPreview").value = data.generated?.authz || "";
  $("passwdPreview").value = data.generated?.passwd || "";
  $("authzDiffPreview").value = data.generated?.authzDiff?.text || "";
  $("passwdDiffPreview").value = data.generated?.passwdDiff?.text || "";
  $("generatedMessage").textContent = `已回滚结构化规则快照 #${id}`;
  toast("结构化规则已回滚");
  await loadAll();
  await previewGenerated();
  await loadRuleSnapshots();
}

function browserSelectedRepo() {
  return (state.browser.repos || []).find(repo => Number(repo.id) === Number(state.browser.repoId)) || null;
}

function normalizeBrowserPath(path) {
  let value = String(path || "/").replaceAll("\\", "/").trim();
  if (!value) value = "/";
  if (!value.startsWith("/")) value = `/${value}`;
  while (value.includes("//")) value = value.replaceAll("//", "/");
  return value;
}

function browserParentPath(path) {
  const value = normalizeBrowserPath(path).replace(/\/+$/, "");
  if (!value || value === "/") return "/";
  const index = value.lastIndexOf("/");
  return index <= 0 ? "/" : value.slice(0, index);
}

function browserRevValue() {
  return String(state.browser.rev || $("browserRev")?.value || "HEAD").trim() || "HEAD";
}

function browserIsHeadRevision() {
  return browserRevValue().toUpperCase() === "HEAD";
}

function browserRevisionLabel() {
  const rev = browserRevValue();
  if (rev.toUpperCase() === "HEAD") {
    return state.browser.youngest ? `最新 r${state.browser.youngest}` : "最新版本";
  }
  return String(rev).startsWith("r") ? `${rev} 快照` : `r${rev} 快照`;
}

function syncBrowserRevisionControl() {
  if ($("browserRev")) $("browserRev").value = state.browser.rev || "HEAD";
  if ($("browserVersionButton")) $("browserVersionButton").textContent = browserRevisionLabel();
}

async function loadBrowserYoungest() {
  if (!state.browser.repoId) return;
  try {
    const data = await api(`/api/repos/browser/youngest?repoId=${Number(state.browser.repoId)}`);
    state.browser.youngest = data.youngest || "";
  } catch (err) {
    state.browser.youngest = "";
  }
  syncBrowserRevisionControl();
}

async function prepareBrowserRevision(rev, reload = true) {
  state.browser.rev = String(rev || "HEAD").trim() || "HEAD";
  syncBrowserRevisionControl();
  if (reload) {
    if (state.browser.selectedFilePath) {
      await openBrowserFile(state.browser.selectedFilePath, state.browser.rev, false);
    } else {
      await loadBrowserTree();
    }
  }
}

function browserQuery(path) {
  return `repoId=${Number(state.browser.repoId)}&path=${encodeURIComponent(path || state.browser.path || "/")}&rev=${encodeURIComponent(browserRevValue())}`;
}

function browserQueryWithRev(path, rev) {
  return `repoId=${Number(state.browser.repoId)}&path=${encodeURIComponent(path || state.browser.path || "/")}&rev=${encodeURIComponent(rev || browserRevValue())}`;
}

async function loadBrowserRepos() {
  state.browser.repos = await api("/api/repos/browser/repos");
  if (!state.browser.repos.some(repo => Number(repo.id) === Number(state.browser.repoId))) {
    state.browser.repoId = state.browser.repos[0] ? Number(state.browser.repos[0].id) : 0;
    state.browser.path = "/";
    state.browser.view = "tree";
    state.browser.rev = "HEAD";
    state.browser.file = null;
    state.browser.readmePreview = null;
    state.browser.selectedFilePath = "";
    state.browser.readmeAutoKey = "";
  }
  renderBrowserRepos();
  if (state.browser.repoId) {
    await loadBrowserYoungest();
    await loadBrowserTree();
  } else {
    state.browser.tree = null;
    state.browser.info = null;
    renderBrowserWorkspace();
  }
}

async function selectBrowserRepo(id) {
  state.browser.repoId = Number(id || 0);
  state.browser.path = "/";
  state.browser.view = "tree";
  state.browser.rev = "HEAD";
  state.browser.file = null;
  state.browser.readmePreview = null;
  state.browser.history = null;
  state.browser.commit = null;
  state.browser.searchResult = null;
  state.browser.blame = null;
  state.browser.selectedFilePath = "";
  state.browser.readmeAutoKey = "";
  renderBrowserRepos();
  await loadBrowserYoungest();
  await loadBrowserTree();
}

async function refreshBrowserTree() {
  state.browser.rev = browserRevValue();
  if (state.browser.selectedFilePath && state.browser.view === "file") {
    await openBrowserFile(state.browser.selectedFilePath, state.browser.rev, false);
  } else {
    await loadBrowserTree();
  }
}

async function loadBrowserTree(previewReadme = true) {
  if (!state.browser.repoId) {
    renderBrowserWorkspace();
    return;
  }
  state.browser.rev = browserRevValue();
  const qs = browserQuery(state.browser.path);
  const [tree, info] = await Promise.all([
    api(`/api/repos/browser/tree?${qs}`),
    api(`/api/repos/browser/info?${qs}`)
  ]);
  state.browser.tree = tree;
  state.browser.info = info;
  if (state.browser.view !== "file" && state.browser.view !== "history" && state.browser.view !== "commit" && state.browser.view !== "search" && state.browser.view !== "blame") {
    state.browser.view = "tree";
  }
  renderBrowserWorkspace();
  if (previewReadme && state.browser.view === "tree") {
    await previewReadmeIfPresent();
  }
}

async function openBrowserPath(path) {
  state.browser.path = normalizeBrowserPath(path);
  state.browser.view = "tree";
  state.browser.file = null;
  state.browser.readmePreview = null;
  state.browser.history = null;
  state.browser.commit = null;
  state.browser.searchResult = null;
  state.browser.blame = null;
  state.browser.selectedFilePath = "";
  await loadBrowserTree();
  recordBrowserRecent(state.browser.path, false);
}

async function openBrowserFile(path, rev, shouldRecord = true) {
  const filePath = normalizeBrowserPath(path);
  if (rev) {
    state.browser.rev = String(rev);
  }
  syncBrowserRevisionControl();
  const data = await api(`/api/repos/browser/file?${browserQueryWithRev(filePath, state.browser.rev)}`);
  state.browser.file = data;
  state.browser.view = "file";
  state.browser.selectedFilePath = filePath;
  state.browser.path = browserParentPath(filePath);
  state.browser.history = null;
  state.browser.commit = null;
  state.browser.searchResult = null;
  state.browser.blame = null;
  renderBrowserWorkspace();
  if (shouldRecord) {
    recordBrowserRecent(filePath, true);
  }
}

async function previewReadmeIfPresent() {
  if (!state.browser.repoId || state.browser.file) return;
  const tree = state.browser.tree || { items: [] };
  const key = `${state.browser.repoId}|${state.browser.path}|${state.browser.rev}`;
  if (state.browser.readmeAutoKey === key) return;

  const readme = (tree.items || []).find(item => {
    if (item.isDir) return false;
    const name = String(item.name || "").toLowerCase();
    return ["readme.md", "readme.txt", "readme"].includes(name);
  });
  if (!readme) return;

  state.browser.readmeAutoKey = key;
  try {
    state.browser.readmePreview = await api(`/api/repos/browser/file?${browserQueryWithRev(readme.path, state.browser.rev)}`);
    renderBrowserWorkspace();
  } catch (err) {
    // README 自动预览失败不阻断目录浏览；手工点击文件时仍会显示具体错误。
    console.warn("README 自动预览失败", err);
  }
}

function renderBrowserBreadcrumb() {
  const el = $("browserBreadcrumb");
  if (!el) return;
  const current = normalizeBrowserPath(state.browser.selectedFilePath && ["file", "blame"].includes(state.browser.view) ? state.browser.selectedFilePath : state.browser.path);
  const parts = current.split("/").filter(Boolean);
  const buttons = [`<button onclick="openBrowserPath('/')">根目录</button>`];
  let path = "";
  parts.forEach((part, index) => {
    path += `/${part}`;
    const isLast = index === parts.length - 1;
    if (isLast && state.browser.selectedFilePath && ["file", "blame"].includes(state.browser.view)) {
      buttons.push(`<button onclick="openBrowserFile(${jsArg(path)})">${html(part)}</button>`);
    } else {
      buttons.push(`<button onclick="openBrowserPath(${jsArg(path)})">${html(part)}</button>`);
    }
  });
  el.innerHTML = buttons.join(`<span>/</span>`);
}

function renderBrowserWorkspace() {
  const repo = browserSelectedRepo();
  const body = $("browserWorkspaceBody");
  if (!body) return;

  syncBrowserRevisionControl();
  renderBrowserRepos();
  renderBrowserBreadcrumb();
  renderBrowserViewTabs();

  if (!repo) {
    $("browserRepoTitle").textContent = "请选择仓库";
    $("browserMeta").textContent = "";
    body.innerHTML = `<div class="empty-state">当前账号没有可浏览的仓库。</div>`;
    if ($("browserEmpty")) $("browserEmpty").classList.add("hidden");
    closeBrowserFile(false);
    return;
  }

  const info = state.browser.info || {};
  $("browserRepoTitle").textContent = `${repairMojibake(repo.repoKey)} / ${repairMojibake(repo.displayName || "")}`;
  $("browserMeta").textContent = [
    `路径 ${state.browser.path || "/"}`,
    `版本 ${state.browser.rev || "HEAD"}`,
    info.author ? `作者 ${repairMojibake(info.author)}` : "",
    info.date ? `时间 ${repairMojibake(info.date)}` : "",
    info.log ? `说明 ${repairMojibake(info.log).replace(/\s+/g, " ").slice(0, 120)}` : ""
  ].filter(Boolean).join(" · ");

  if (state.browser.view === "file") {
    body.innerHTML = renderBrowserFileView();
  } else if (state.browser.view === "history") {
    body.innerHTML = renderBrowserHistoryView();
  } else if (state.browser.view === "commit") {
    body.innerHTML = renderBrowserCommitView();
  } else if (state.browser.view === "search") {
    body.innerHTML = renderBrowserSearchView();
  } else if (state.browser.view === "blame") {
    body.innerHTML = renderBrowserBlameView();
  } else {
    body.innerHTML = renderBrowserTreeView();
  }
  if ($("browserEmpty")) $("browserEmpty").classList.add("hidden");
}

function renderBrowserViewTabs() {
  const el = $("browserViewTabs");
  if (!el) return;
  const filePath = state.browser.selectedFilePath;
  const tabs = [
    { key: "tree", text: "浏览", action: filePath ? `openBrowserFile(${jsArg(filePath)})` : `openBrowserPath(${jsArg(state.browser.path || "/")})` },
    { key: "history", text: "历史", action: "showBrowserHistoryView()" }
  ];
  if (filePath) {
    tabs.push({ key: "blame", text: "Blame", action: "showBrowserBlame()" });
  }
  el.innerHTML = tabs.map(tab => `
    <button class="${state.browser.view === tab.key ? "active" : ""}" onclick="${tab.action}">${tab.text}</button>`).join("");
}

function renderBrowserTreeView() {
  const tree = state.browser.tree || { items: [] };
  const rows = [...(tree.items || [])].sort((a, b) => {
    if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
    return String(a.name || "").localeCompare(String(b.name || ""), "zh-CN");
  });
  const parentRow = normalizeBrowserPath(state.browser.path) === "/" ? "" : `
    <tr class="browser-row" onclick="openBrowserPath(${jsArg(browserParentPath(state.browser.path))})">
      <td><span class="kind-badge dir">目录</span></td>
      <td><button class="link-button">..</button></td>
      <td>${html(browserParentPath(state.browser.path))}</td>
      <td></td><td></td><td></td>
    </tr>`;
  const favoriteButton = `<button onclick="toggleBrowserFavorite(${jsArg(state.browser.path)}, false)">${isBrowserFavorite(state.browser.path) ? "取消收藏" : "收藏路径"}</button>`;
  const externalButtons = browserExternalButtons(tree.publicUrl || "");
  const readme = state.browser.readmePreview;
  const readmeHtml = readme && !readme.tooLarge && !readme.isBinary ? `
    <section class="readme-panel">
      <div class="panel-head"><h3>${html(readme.path || "README")}</h3><span class="muted">${readme.encoding ? `编码 ${html(readme.encoding)}` : ""}</span></div>
      <div class="browser-output readme-output">${renderCodePreview(repairMojibake(readme.content || ""), readme.path || "")}</div>
    </section>` : "";
  return `
    <div class="browser-subbar">
      <span>${html(state.browser.path || "/")}</span>
      <div class="actions">
        ${favoriteButton}
        ${externalButtons}
        <button onclick="showBrowserHistoryView(${jsArg(state.browser.path || "/")})">历史</button>
        <button onclick="showBrowserDiff(${jsArg(state.browser.path || "/")})">差异</button>
      </div>
    </div>
    <div class="table-wrap browser-table-wrap"><table class="browser-table">
    <thead><tr><th>类型</th><th>名称</th><th>路径</th><th>最后修订</th><th>大小</th><th>操作</th></tr></thead>
    <tbody>${parentRow}${rows.map(item => `
      <tr class="browser-row">
        <td><span class="kind-badge ${item.isDir ? "dir" : "file"}">${item.isDir ? "目录" : "文件"}</span></td>
        <td>
          <button class="link-button" onclick="${item.isDir ? `openBrowserPath(${jsArg(item.path)})` : `openBrowserFile(${jsArg(item.path)})`}">
            ${html(item.name || item.path)}
          </button>
        </td>
        <td>${html(item.path)}</td>
        <td>${html(browserRevisionLabel())}</td>
        <td>${item.isDir ? "" : "-"}</td>
        <td>
          ${item.isDir ? `<button onclick="openBrowserPath(${jsArg(item.path)})">打开</button>` : `<button onclick="openBrowserFile(${jsArg(item.path)})">预览</button>`}
          <button onclick="showBrowserHistoryView(${jsArg(item.path)})">历史</button>
          ${item.publicUrl ? `<button onclick="copySvnPublicUrl(${jsArg(item.publicUrl)})">SVN地址</button>` : ""}
          ${item.isDir ? "" : `<button onclick="showBrowserDiff(${jsArg(item.path)})">差异</button>`}
        </td>
      </tr>`).join("")}</tbody>
    </table></div>
    ${rows.length || parentRow ? "" : `<div class="empty-state">${tree.filteredByPermission ? "该目录下没有当前账号可见的内容。" : "该目录为空。"}</div>`}
    ${readmeHtml}`;
}

function renderBrowserFileView() {
  const file = state.browser.file;
  if (!file) {
    return `<div class="empty-state">请选择要预览的文件。</div>`;
  }
  const path = file.path || state.browser.selectedFilePath || "";
  const favoriteButton = `<button onclick="toggleBrowserFavorite(${jsArg(path)}, true)">${isBrowserFavorite(path) ? "取消收藏" : "收藏文件"}</button>`;
  const externalButtons = browserExternalButtons(file.publicUrl || "");
  const encodingText = file.encoding ? ` · 编码 ${file.encoding}` : "";
  let contentHtml = "";
  if (file.tooLarge) {
    contentHtml = `<pre class="browser-output">文件大小 ${file.size} 字节，超过在线预览上限。可使用“原始文件”查看。</pre>`;
  } else if (file.isBinary) {
    contentHtml = `<pre class="browser-output">检测到二进制内容，已阻止在线预览。大小：${file.size} 字节。</pre>`;
  } else {
    contentHtml = `<div class="browser-output">${renderCodePreview(repairMojibake(file.content || ""), path)}</div>`;
  }
  return `
    <div class="browser-subbar">
      <span>${html(path)}${html(encodingText)}</span>
      <div class="actions">
        ${favoriteButton}
        ${externalButtons}
        <button onclick="showBrowserBlame()">Blame</button>
        <button onclick="showBrowserDiff(${jsArg(path)})">差异</button>
        <button onclick="showBrowserHistoryView(${jsArg(path)})">历史</button>
        <button onclick="downloadBrowserFile(${jsArg(path)})">原始文件</button>
        <button onclick="openBrowserPath(${jsArg(browserParentPath(path))})">返回目录</button>
      </div>
    </div>
    ${contentHtml}`;
}

function closeBrowserFile(shouldRender = true) {
  state.browser.file = null;
  state.browser.selectedFilePath = "";
  if ($("browserFilePanel")) $("browserFilePanel").classList.add("hidden");
  if (shouldRender) renderBrowserWorkspace();
}

function downloadBrowserFile(path) {
  path = path || state.browser.selectedFilePath || state.browser.file?.path || "";
  if (!path) return;
  const cleanPath = normalizeBrowserPath(path);
  const name = cleanPath.split("/").filter(Boolean).pop() || "download";
  window.open(`/api/repos/browser/raw/${encodeURIComponent(name)}?${browserQuery(path)}`, "_blank");
}

function openSvnPublicUrl(url) {
  if (!url) return;
  window.open(url, "_blank");
}

async function copySvnPublicUrl(url) {
  if (!url) return;
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(url);
    } else {
      const input = document.createElement("textarea");
      input.value = url;
      input.style.position = "fixed";
      input.style.left = "-9999px";
      document.body.appendChild(input);
      input.select();
      document.execCommand("copy");
      document.body.removeChild(input);
    }
    toast("已复制 SVN 地址");
  } catch (err) {
    prompt("复制 SVN 地址", url);
  }
}

async function searchBrowser(type = "path") {
  if (!state.browser.repoId) return;
  const keyword = ($("browserSearch")?.value || "").trim();
  if (!keyword) {
    toast("请输入搜索关键字");
    return;
  }
  hideBrowserSuggest();
  const data = await api(`/api/repos/browser/search?${browserQuery(state.browser.path)}&q=${encodeURIComponent(keyword)}&limit=${type === "content" ? 80 : 200}&type=${encodeURIComponent(type)}`);
  state.browser.searchResult = data;
  state.browser.view = "search";
  renderBrowserWorkspace();
}

async function openBrowserSearchResult(path, isDir) {
  if (isDir) {
    await openBrowserPath(path);
  } else {
    state.browser.path = browserParentPath(path);
    await loadBrowserTree(false);
    await openBrowserFile(path);
  }
}

function renderBrowserSearchView() {
  const data = state.browser.searchResult || {};
  const rows = data.items || [];
  const isContent = data.type === "content";
  const summary = isContent
    ? `命中 ${rows.length} 条；已扫描 ${data.scannedFiles || 0}/${data.candidateFiles || 0} 个文件；跳过大文件 ${data.skippedLarge || 0}，二进制 ${data.skippedBinary || 0}`
    : (data.truncated ? "结果较多，已按上限截断。" : `共 ${rows.length} 条结果。`);
  return `
    <div class="browser-subbar">
      <span>搜索：${html(data.keyword || "")}</span>
      <div class="actions">
        <button onclick="searchBrowser('path')">路径搜索</button>
        <button onclick="searchBrowser('content')">全文搜索</button>
      </div>
    </div>
    <p class="message">${html(summary)}${data.truncated ? "，可缩小范围或关键字后重试。" : ""}</p>
    <div class="table-wrap browser-table-wrap"><table class="browser-table">
      <thead><tr><th>类型</th><th>名称</th><th>路径</th>${isContent ? "<th>行号</th><th>命中内容</th>" : ""}<th>操作</th></tr></thead>
      <tbody>${rows.length ? rows.map(item => `
        <tr>
          <td>${item.isDir ? "目录" : "文件"}</td>
          <td>${html(item.name || "")}</td>
          <td>${html(item.path || "")}</td>
          ${isContent ? `<td>${html(item.lineNo || "")}</td><td><code>${html(item.line || "")}</code></td>` : ""}
          <td>
            <button onclick="openBrowserSearchResult(${jsArg(item.path)}, ${item.isDir ? "true" : "false"})">${item.isDir ? "打开" : "预览"}</button>
            ${isContent ? `<button onclick="openBrowserFileAtLine(${jsArg(item.path)}, ${Number(item.lineNo || 0)})">定位</button>` : ""}
          </td>
        </tr>`).join("") : `<tr><td colspan="${isContent ? 6 : 4}">没有匹配结果</td></tr>`}</tbody>
    </table></div>`;
}

async function openBrowserFileAtLine(path, lineNo) {
  await openBrowserSearchResult(path, false);
  setTimeout(() => {
    const el = document.querySelector(`[data-line="${Number(lineNo || 0)}"]`);
    if (el) el.scrollIntoView({ block: "center" });
  }, 50);
}

async function showBrowserHistoryView(path) {
  if (!state.browser.repoId) return;
  const targetPath = normalizeBrowserPath(path || state.browser.selectedFilePath || state.browser.path || "/");
  const targetIsFile = Boolean(path || state.browser.selectedFilePath);
  const data = await api(`/api/repos/browser/history?${browserQuery(targetPath)}&limit=40`);
  data.targetPath = targetPath;
  data.targetIsFile = targetIsFile;
  state.browser.history = data;
  state.browser.view = "history";
  renderBrowserWorkspace();
}

function renderBrowserHistoryView() {
  const data = state.browser.history || {};
  const rows = data.items || [];
  const targetPath = data.targetPath || state.browser.selectedFilePath || state.browser.path || "/";
  return `
    <div class="browser-subbar">
      <span>路径历史：${html(targetPath)}</span>
      <div class="actions">
        <button onclick="openBrowserPath(${jsArg(browserParentPath(targetPath))})">返回浏览</button>
      </div>
    </div>
    <div class="table-wrap browser-table-wrap"><table class="browser-table">
      <thead><tr><th>版本</th><th>作者</th><th>时间</th><th>路径</th><th>说明</th><th>操作</th></tr></thead>
      <tbody>${rows.length ? rows.map(item => `
        <tr>
          <td><button class="link-button" onclick="openBrowserCommit(${jsArg(item.revision || browserRevValue())}, ${jsArg(item.path || targetPath)})">r${html(item.revision || "")}</button></td>
          <td>${html(item.author || "")}</td>
          <td>${html(item.date || "")}</td>
          <td>${html(item.path || "")}</td>
          <td>${html(String(item.log || "").replace(/\s+/g, " ").slice(0, 160))}</td>
          <td>
            <button onclick="openBrowserCommit(${jsArg(item.revision || browserRevValue())}, ${jsArg(item.path || targetPath)})">详情</button>
            <button onclick="browseBrowserRevision(${jsArg(item.path || targetPath)}, ${jsArg(item.revision || browserRevValue())}, ${data.targetIsFile ? "true" : "false"})">浏览此版本</button>
          </td>
        </tr>`).join("") : `<tr><td colspan="6">没有历史记录</td></tr>`}</tbody>
    </table></div>`;
}

async function openBrowserHistoryItem(path, rev, isFile) {
  await browseBrowserRevision(path, rev, isFile);
}

async function browseBrowserRevision(path, rev, isFile) {
  await prepareBrowserRevision(rev || "HEAD", false);
  if (isFile) {
    state.browser.path = browserParentPath(path);
    await loadBrowserTree(false);
    await openBrowserFile(path, rev);
  } else {
    await openBrowserPath(path);
  }
}

async function openBrowserCommit(rev, path) {
  if (!state.browser.repoId) return;
  const targetPath = normalizeBrowserPath(path || state.browser.selectedFilePath || state.browser.path || "/");
  const data = await api(`/api/repos/browser/commit?repoId=${Number(state.browser.repoId)}&rev=${encodeURIComponent(rev || browserRevValue())}&path=${encodeURIComponent(targetPath)}`);
  state.browser.commit = data;
  state.browser.view = "commit";
  renderBrowserWorkspace();
}

function renderBrowserCommitView() {
  const data = state.browser.commit || {};
  const changed = data.changedInfo?.items || [];
  const diffText = data.diffTooLarge ? `差异内容 ${data.diffSize} 字节，超过在线预览上限。` : (data.diff || "没有差异内容");
  return `
    <div class="commit-info-panel">
      <div class="browser-subbar">
        <span>Revision r${html(data.revision || "")} · ${html(data.author || "")} · ${html(data.date || "")}</span>
        <div class="actions">
          <button onclick="browseBrowserRevision(${jsArg(data.path || "/")}, ${jsArg(data.revision || "HEAD")}, ${Boolean(state.browser.selectedFilePath) ? "true" : "false"})">浏览此版本</button>
          <button onclick="showBrowserHistoryView(${jsArg(data.path || "/")})">返回历史</button>
        </div>
      </div>
      <pre class="commit-log">${html(data.log || "无提交说明")}</pre>
    </div>
    <div class="table-wrap browser-table-wrap"><table class="browser-table">
      <thead><tr><th>动作</th><th>路径</th><th>操作</th></tr></thead>
      <tbody>${changed.length ? changed.map(item => `
        <tr>
          <td>${html(item.action || "")}</td>
          <td>${html(item.path || "")}</td>
          <td>
            <button onclick="${String(item.path || "").endsWith("/") ? `openBrowserPath(${jsArg(item.path)})` : `openBrowserFile(${jsArg(item.path)}, ${jsArg(data.revision || browserRevValue())})`}">查看</button>
          </td>
        </tr>`).join("") : `<tr><td colspan="3">当前账号无权查看该修订的变更路径，或该路径没有变更。</td></tr>`}</tbody>
    </table></div>
    <div class="browser-output commit-diff">${renderDiffPreview(diffText)}</div>`;
}

async function showBrowserBlame() {
  if (!state.browser.repoId || !state.browser.selectedFilePath) return;
  const data = await api(`/api/repos/browser/blame?${browserQuery(state.browser.selectedFilePath)}&limit=4000`);
  state.browser.blame = data;
  state.browser.view = "blame";
  renderBrowserWorkspace();
}

function renderBrowserBlameView() {
  const data = state.browser.blame || {};
  const rows = data.items || [];
  return `
    <div class="browser-subbar">
      <span>Blame：${html(data.path || state.browser.selectedFilePath || "")}</span>
      <div class="actions">
        <button onclick="openBrowserFile(${jsArg(data.path || state.browser.selectedFilePath || "")})">普通视图</button>
        <button onclick="downloadBrowserFile(${jsArg(data.path || state.browser.selectedFilePath || "")})">原始文件</button>
      </div>
    </div>
    <div class="browser-output blame-output">
      <div class="blame-grid">${rows.length ? rows.map(row => `
        <span class="blame-rev" onclick="openBrowserCommit(${jsArg(row.revision || "")}, ${jsArg(data.path || state.browser.selectedFilePath || "")})">r${html(row.revision || "")}</span>
        <span class="blame-author">${html(row.author || "")}</span>
        <span class="line-no">${html(row.lineNo || "")}</span>
        <code>${html(row.content || " ")}</code>`).join("") : `<span></span><span></span><span></span><code>没有 Blame 内容</code>`}</div>
    </div>
    ${data.truncated ? `<p class="message">文件行数 ${data.lineCount}，当前只显示前 ${data.maxLines} 行。</p>` : ""}`;
}

async function showBrowserChanged() {
  if (!state.browser.repoId) return;
  const targetPath = browserCurrentTargetPath();
  const data = await api(`/api/repos/browser/changed?repoId=${Number(state.browser.repoId)}&rev=${encodeURIComponent(browserRevValue())}&path=${encodeURIComponent(targetPath)}`);
  const text = data.items && data.items.length
    ? data.items.map(item => `${item.action} ${repairMojibake(item.path)}`).join("\n")
    : (data.changed || "");
  openModal(`版本变更：${targetPath}`, `<pre class="browser-output compact-output">${html(text || "没有变更记录")}</pre>`, () => closeModal(), { saveText: "关闭" });
}

async function showBrowserDiffForCurrent() {
  await showBrowserDiff(browserCurrentTargetPath());
}

async function showBrowserDiff(path) {
  if (!state.browser.repoId) return;
  const targetPath = path ? normalizeBrowserPath(path) : "";
  const data = await api(`/api/repos/browser/diff?repoId=${Number(state.browser.repoId)}&rev=${encodeURIComponent(browserRevValue())}${targetPath ? `&path=${encodeURIComponent(targetPath)}` : ""}`);
  const text = data.tooLarge ? `差异内容 ${data.size} 字节，超过在线预览上限。` : (data.diff || "没有差异内容");
  const title = targetPath ? `文件差异：${targetPath}` : "版本差异";
  openModal(title, `<div class="browser-output compact-output">${renderDiffPreview(text)}</div>`, () => closeModal(), { saveText: "关闭" });
}

function hideBrowserSuggest() {
  const el = $("browserSuggest");
  if (!el) return;
  el.classList.add("hidden");
  el.innerHTML = "";
}

function updateBrowserSuggest() {
  clearTimeout(browserSuggestTimer);
  const keyword = ($("browserSearch")?.value || "").trim();
  if (!keyword || keyword.length < 2 || !state.browser.repoId) {
    hideBrowserSuggest();
    return;
  }
  browserSuggestTimer = setTimeout(async () => {
    const data = await api(`/api/repos/browser/search?${browserQuery(state.browser.path)}&q=${encodeURIComponent(keyword)}&limit=10`);
    renderBrowserSuggest(data.items || [], keyword);
  }, 260);
}

function renderBrowserSuggest(items, keyword) {
  const el = $("browserSuggest");
  if (!el) return;
  el.innerHTML = `
    <button onclick="searchBrowser('path')">搜索路径：${html(keyword)}</button>
    <button onclick="searchBrowser('content')">全文搜索：${html(keyword)}</button>
    ${items.length ? `<div class="suggest-title">文件和目录</div>` : ""}
    ${items.map(item => `<button onclick="openBrowserSuggestPath(${jsArg(item.path)}, ${item.isDir ? "true" : "false"})">${item.isDir ? "目录" : "文件"} · ${html(item.path || "")}</button>`).join("")}`;
  el.classList.toggle("hidden", !keyword);
}

async function openBrowserSuggestPath(path, isDir) {
  hideBrowserSuggest();
  await openBrowserSearchResult(path, isDir);
}

function handleBrowserSearchKey(event) {
  if (event.key === "Enter") {
    event.preventDefault();
    searchBrowser("path");
  }
  if (event.key === "Escape") {
    hideBrowserSuggest();
  }
}

async function openBrowserRevisionMenu() {
  if (!state.browser.repoId) return;
  let rows = [];
  try {
    const data = await api(`/api/repos/browser/history?${browserQuery(browserCurrentTargetPath())}&limit=12`);
    rows = data.items || [];
  } catch (err) {
    rows = [];
  }
  openModal("选择浏览版本", `
    <div class="revision-menu">
      <button class="primary" onclick="applyBrowserRevisionFromModal('HEAD')">最新版本 ${state.browser.youngest ? `r${html(state.browser.youngest)}` : ""}</button>
      <label class="wide">输入修订号<input id="browserManualRev" placeholder="例如 123 或 r123" /></label>
      <div class="modal-table-wrap">
        <table>
          <thead><tr><th>版本</th><th>作者</th><th>时间</th><th>说明</th><th>操作</th></tr></thead>
          <tbody>${rows.length ? rows.map(item => `
            <tr>
              <td>r${html(item.revision || "")}</td>
              <td>${html(item.author || "")}</td>
              <td>${html(item.date || "")}</td>
              <td>${html(String(item.log || "").replace(/\s+/g, " ").slice(0, 120))}</td>
              <td><button onclick="applyBrowserRevisionFromModal(${jsArg(item.revision || "HEAD")})">使用</button></td>
            </tr>`).join("") : `<tr><td colspan="5">当前路径没有可列出的历史版本。</td></tr>`}</tbody>
        </table>
      </div>
    </div>`, async () => {
      const value = modalValue("browserManualRev").replace(/^r/i, "");
      if (!value) {
        toast("请输入修订号，或直接点最新版本");
        return;
      }
      closeModal();
      await prepareBrowserRevision(value, true);
    }, { saveText: "应用版本" });
}

async function applyBrowserRevisionFromModal(rev) {
  closeModal();
  await prepareBrowserRevision(rev, true);
}

async function backupRepo(id) {
  const data = await api("/api/repos/backup", {
    method: "POST",
    body: JSON.stringify({ repoId: id })
  });
  toast(`备份完成：${data.backupPath}`);
  await loadBackups();
}

async function loadBackups() {
  state.backups = await api("/api/backups");
  renderBackups();
}

function renderBackups() {
  const rows = pageSlice("backups", state.backups || []);
  renderPager("backups", (state.backups || []).length);
  const backupSelect = $("restoreBackupPath");
  if (backupSelect) {
    const selectedPath = backupSelect.value;
    backupSelect.innerHTML = `<option value="">请选择有效备份</option>` +
      (state.backups || []).map(item =>
        `<option value="${html(item.path)}">${html(item.name)} · ${html(item.modifiedAt || "")}</option>`
      ).join("");
    if ((state.backups || []).some(item => item.path === selectedPath)) {
      backupSelect.value = selectedPath;
    }
  }
  $("backupsTable").innerHTML = `
    <thead><tr><th>名称</th><th>路径</th><th>时间</th></tr></thead>
    <tbody>${rows.map(b => `
      <tr>
        <td>${html(b.name)}</td>
        <td>${html(b.path)}</td>
        <td>${html(b.modifiedAt)}</td>
      </tr>`).join("")}</tbody>`;
}

async function restoreBackup() {
  const backupPath = $("restoreBackupPath").value;
  if (!backupPath) {
    toast("请选择一个服务端有效备份");
    return;
  }
  await api("/api/repos/restore-backup", {
    method: "POST",
    body: JSON.stringify({
      backupPath,
      repoKey: $("restoreRepoKey").value.trim(),
      displayName: $("restoreDisplay").value.trim()
    })
  });
  toast("恢复完成");
  await loadAll();
  await loadBackups();
}

async function loadHooks() {
  if (!state.repos.length) {
    await loadAll();
  }
  const rows = [];
  for (const repo of state.repos) {
    try {
      const data = await api(`/api/repos/hooks/status?repoId=${repo.id}`);
      (data.hooks || []).forEach(hook => rows.push({
        repoId: repo.id,
        repoKey: repo.repoKey,
        repoPath: data.repoPath,
        ...hook
      }));
    } catch (err) {
      rows.push({
        repoId: repo.id,
        repoKey: repo.repoKey,
        name: "-",
        path: repo.repoPath,
        exists: false,
        executable: false,
        shebangOk: false,
        size: 0,
        modifiedAt: "",
        disabledBackups: [],
        error: err.message || String(err)
      });
    }
  }
  state.hookRows = rows;
  renderHooks();
}

function renderHooks() {
  const table = $("hooksTable");
  if (!table) return;
  const rows = pageSlice("hooks", state.hookRows || []);
  renderPager("hooks", (state.hookRows || []).length);
  table.innerHTML = `
    <thead><tr><th>仓库</th><th>Hook</th><th>存在</th><th>可执行</th><th>Shebang</th><th>大小</th><th>修改时间</th><th>备份</th><th>操作</th></tr></thead>
    <tbody>${rows.map(row => `
      <tr>
        <td>${html(row.repoKey)}</td>
        <td>${html(row.name)}</td>
        <td>${row.error ? html(row.error) : (row.exists ? "是" : "否")}</td>
        <td>${row.executable ? "是" : "否"}</td>
        <td>${row.shebangOk ? "是" : "否"}</td>
        <td>${row.size || 0}</td>
        <td>${html(row.modifiedAt || "")}</td>
        <td>${(row.disabledBackups || []).length}</td>
        <td>
          ${hasPerm("canEditRawHooks") && row.exists ? `<button onclick="editHook(${row.repoId}, '${html(row.name)}')">编辑</button>` : ""}
          ${hasPerm("canManageRepos") && row.exists ? `<button class="danger" onclick="disableHook(${row.repoId}, '${html(row.name)}')">禁用</button>` : ""}
          ${hasPerm("canManageRepos") && row.exists ? `<button class="danger" onclick="deleteHook(${row.repoId}, '${html(row.name)}')">删除</button>` : ""}
          ${hasPerm("canManageRepos") ? `<button onclick="applyHook(${row.repoId})">应用模板</button>` : ""}
        </td>
      </tr>`).join("")}</tbody>`;
}

// 在内部窗口中编辑 Hook 文件内容，保存后后端会重新设置 Linux 可执行权限。
async function editHook(repoId, hook) {
  const data = await api(`/api/repos/hooks/content?repoId=${repoId}&hook=${encodeURIComponent(hook)}`);
  if (data.tooLarge) {
    toast(`Hook 文件过大，当前限制不直接在线编辑：${data.path}`);
    return;
  }
  openModal(`编辑 Hook：${hook}`, `
    <div class="modal-form">
      <label class="wide">文件路径<input readonly value="${html(data.path || "")}" /></label>
      <label class="wide">Hook 内容<textarea id="modalHookContent" class="hook-editor" spellcheck="false">${html(data.content || "")}</textarea></label>
    </div>`, async () => {
    await api("/api/repos/hooks/save", {
      method: "POST",
      body: JSON.stringify({
        repoId,
        hook,
        content: $("modalHookContent").value
      })
    });
    closeModal();
    toast("Hook 内容已保存");
    await loadHooks();
  });
}

async function disableHook(repoId, hook) {
  if (!confirm(`确认禁用 ${hook}？文件会被重命名为 .disabled 备份。`)) return;
  const data = await api("/api/repos/hooks/disable", {
    method: "POST",
    body: JSON.stringify({ repoId, hook })
  });
  toast(`Hook 已禁用：${data.disabledPath}`);
  await loadHooks();
}

async function deleteHook(repoId, hook) {
  if (!confirm(`确认删除 ${hook}？活动 Hook 会被重命名为 .deleted 备份。`)) return;
  const data = await api("/api/repos/hooks/delete", {
    method: "POST",
    body: JSON.stringify({ repoId, hook })
  });
  toast(`Hook 已删除为备份：${data.deletedBackupPath}`);
  await loadHooks();
}

async function applyHook(id) {
  const template = prompt("Hook 模板：require-log / max-size / block-extensions / webhook", "require-log");
  if (!template) return;
  let param = "";
  if (template === "max-size") {
    param = prompt("最大字节数", "10485760") || "10485760";
  } else if (template === "block-extensions") {
    param = prompt("禁止扩展名，多个用逗号分隔，如 exe,dll,zip", "exe,dll,zip") || "";
  } else if (template === "webhook") {
    param = prompt("Webhook URL", "https://example.com/svn-webhook") || "";
  }
  const data = await api("/api/repos/hooks/template", {
    method: "POST",
    body: JSON.stringify({ repoId: id, template, param })
  });
  toast(`Hook 已写入：${data.hookPath}`);
  if ($("hooksTable")) {
    await loadHooks();
  }
}

function boolText(value) {
  return value ? "是" : "否";
}

function renderTakeoverTable(tableId, pagerKey, rows, columns, emptyText) {
  const table = $(tableId);
  if (!table) return;
  const pageRows = pageSlice(pagerKey, rows || []);
  renderPager(pagerKey, (rows || []).length);
  table.innerHTML = `
    <thead><tr>${columns.map(col => `<th>${html(col.title)}</th>`).join("")}</tr></thead>
    <tbody>${pageRows.length ? pageRows.map(row => `
      <tr>${columns.map(col => `<td>${html(col.render(row))}</td>`).join("")}</tr>`).join("") :
      `<tr><td colspan="${columns.length}">${html(emptyText || "暂无数据")}</td></tr>`}</tbody>`;
}

function renderTakeoverPreview() {
  const data = state.takeover || {};
  const counts = data.counts || {};
  const repos = data.repos || [];
  const users = data.passwdUsers || [];
  const groups = data.groups || [];
  const rules = data.rules || [];
  const warnings = data.warnings || [];

  if ($("takeoverSummary")) {
    $("takeoverSummary").innerHTML = [
      ["仓库", counts.repos || 0],
      ["passwd 用户", counts.passwdUsers || 0],
      ["用户组", counts.groups || 0],
      ["权限规则", counts.rules || 0]
    ].map(item => `<article class="metric"><span>${html(item[0])}</span><strong>${item[1]}</strong></article>`).join("");
  }

  if ($("takeoverPaths")) {
    const pathRows = [
      `仓库根目录：${data.repoRoot || "-"}`,
      `authz 文件：${data.authzPath || "-"}`,
      `passwd 文件：${data.passwdPath || "-"}`
    ];
    $("takeoverPaths").innerHTML = pathRows.map(item => `
      <div class="timeline-item"><span>${html(item)}</span></div>`).join("");
  }

  renderTakeoverTable("takeoverReposTable", "takeoverRepos", repos, [
    { title: "仓库", render: row => row.repoKey || "" },
    { title: "路径", render: row => row.repoPath || "" },
    { title: "已登记", render: row => boolText(row.existsInDb) },
    { title: "可导入", render: row => boolText(row.valid && !row.existsInDb) }
  ], "没有扫描到 SVN 仓库。");

  renderTakeoverTable("takeoverUsersTable", "takeoverUsers", users, [
    { title: "用户名", render: row => row.username || "" },
    { title: "已存在", render: row => boolText(row.existsInDb) },
    { title: "有效", render: row => boolText(row.valid) },
    { title: "Hash", render: row => row.hashPreview || "" }
  ], "没有读取到 passwd 用户。");

  renderTakeoverTable("takeoverGroupsTable", "takeoverGroups", groups, [
    { title: "用户组", render: row => row.groupName || "" },
    { title: "成员数", render: row => (row.members || []).length },
    { title: "成员", render: row => (row.members || []).join(", ") },
    { title: "已存在", render: row => boolText(row.existsInDb) }
  ], "没有读取到 authz 用户组。");

  renderTakeoverTable("takeoverRulesTable", "takeoverRules", rules, [
    { title: "仓库", render: row => row.appliesAllRepos ? "全部仓库" : (row.repoKey || "") },
    { title: "路径", render: row => row.path || "/" },
    { title: "主体", render: row => row.subjectType === "group" ? `用户组 ${row.subjectKey}` : (row.subjectType === "all" ? "所有人" : `用户 ${row.subjectKey}`) },
    { title: "权限", render: row => accessLabel(row.accessLevel || "none") },
    { title: "行号", render: row => row.lineNo || "" }
  ], "没有读取到 authz 权限规则。");

  const warningRows = pageSlice("takeoverWarnings", warnings);
  renderPager("takeoverWarnings", warnings.length);
  if ($("takeoverWarnings")) {
    $("takeoverWarnings").innerHTML = warningRows.length ? warningRows.map(item => `
      <div class="timeline-item"><span>${html(item)}</span></div>`).join("") :
      `<div class="timeline-item"><span>暂无警告。</span></div>`;
  }
}

async function loadTakeoverPreview() {
  state.takeover = await api("/api/takeover/preview");
  renderTakeoverPreview();
  if ($("takeoverMessage")) {
    $("takeoverMessage").textContent = `扫描完成：仓库 ${state.takeover.counts?.repos || 0}，用户 ${state.takeover.counts?.passwdUsers || 0}，用户组 ${state.takeover.counts?.groups || 0}，规则 ${state.takeover.counts?.rules || 0}`;
  }
}

async function importTakeoverData() {
  if (!state.takeover) {
    await loadTakeoverPreview();
  }
  const clearRules = $("takeoverClearRules")?.checked || false;
  const overwriteUsers = $("takeoverOverwriteUsers")?.checked || false;
  const confirmText = clearRules
    ? "确认导入并清空现有权限规则？该操作只写入 LiangliangSVN 数据库，不会直接覆盖 /etc/svn/authz 或 passwd。"
    : "确认导入扫描结果？该操作只写入 LiangliangSVN 数据库，不会直接覆盖 /etc/svn/authz 或 passwd。";
  if (!confirm(confirmText)) return;

  const data = await api("/api/takeover/import", {
    method: "POST",
    body: JSON.stringify({
      importRepos: $("takeoverImportRepos")?.checked !== false,
      importUsers: $("takeoverImportUsers")?.checked !== false,
      importAuthz: $("takeoverImportAuthz")?.checked !== false,
      overwriteUserPasswords: overwriteUsers,
      clearRules
    })
  });
  state.takeover = data.preview || state.takeover;
  renderTakeoverPreview();
  $("takeoverMessage").textContent =
    `导入完成：仓库 ${data.importedRepos}，新用户 ${data.importedUsers}，更新用户 ${data.updatedUsers}，用户组 ${data.importedGroups}，权限规则 ${data.importedRules}，跳过规则 ${data.skippedRules}`;
  toast("现有 SVN 数据已导入");
  await loadAll();
}

function initializerMode() {
  return document.querySelector('input[name="initializerMode"]:checked')?.value || "apache_http";
}

function initializerEffectivePlatform() {
  const selected = $("initializerPlatform")?.value || "auto";
  if (selected !== "auto") return selected;
  return state.initializer.detected?.suggestedPlatform || "debian";
}

function setInitializerStatusBadge(element, status, label) {
  if (!element) return;
  element.classList.remove("status-idle", "status-running", "status-success", "status-failed");
  const cssStatus = status === "succeeded" ? "success" : status;
  element.classList.add(`status-${["running", "success", "failed"].includes(cssStatus) ? cssStatus : "idle"}`);
  element.textContent = label;
}

function initializerPlatformChanged() {
  const platform = initializerEffectivePlatform();
  const modeInputs = Array.from(document.querySelectorAll('input[name="initializerMode"]'));
  const apacheInput = modeInputs.find(input => input.value === "apache_http");
  if (apacheInput) apacheInput.disabled = platform === "windows";
  if (platform === "windows" && initializerMode() === "apache_http") {
    const svnserveInput = modeInputs.find(input => input.value === "svnserve");
    if (svnserveInput) svnserveInput.checked = true;
  }

  // 切换目标平台时同步一组可直接使用的路径，避免把 Linux 路径误带到 PowerShell 计划。
  if (platform === "windows") {
    $("initializerRepoRoot").value = "C:\\SVN";
    $("initializerAuthzPath").value = "C:\\ProgramData\\LiangliangSVN\\authz";
    $("initializerPasswdPath").value = "C:\\ProgramData\\LiangliangSVN\\passwd";
    $("initializerSvnservePasswdPath").value = "C:\\ProgramData\\LiangliangSVN\\svnserve-passwd";
    $("initializerCertificatePath").value = "C:\\ProgramData\\LiangliangSVN\\tls\\server.crt";
    $("initializerPrivateKeyPath").value = "C:\\ProgramData\\LiangliangSVN\\tls\\server.key";
  } else {
    $("initializerRepoRoot").value = state.initializer.detected?.currentConfig?.repoRoot || "/var/svn";
    $("initializerAuthzPath").value = "/etc/liangliangsvn/authz";
    $("initializerPasswdPath").value = "/etc/liangliangsvn/passwd";
    $("initializerSvnservePasswdPath").value = "/etc/liangliangsvn/svnserve-passwd";
    $("initializerCertificatePath").value = "/etc/liangliangsvn/tls/server.crt";
    $("initializerPrivateKeyPath").value = "/etc/liangliangsvn/tls/server.key";
  }
  state.initializer.lastMode = "";
  state.initializer.defaultsApplied = false;
  renderInitializerFields();
}

function renderInitializerFields() {
  const mode = initializerMode();
  const platform = initializerEffectivePlatform();
  const protocol = $("initializerHttpProtocol")?.value || "https";
  const showService = mode !== "tools_only";
  document.querySelectorAll(".initializer-service-fields").forEach(el => el.classList.toggle("hidden", !showService));
  document.querySelectorAll(".initializer-apache-fields").forEach(el => el.classList.toggle("hidden", mode !== "apache_http"));
  document.querySelectorAll(".initializer-svnserve-fields").forEach(el => el.classList.toggle("hidden", mode !== "svnserve"));
  document.querySelectorAll(".initializer-certificate-field").forEach(el => {
    el.classList.toggle("hidden", mode !== "apache_http" || protocol !== "https");
  });
  $("initializerRepoNameRow")?.classList.toggle("hidden", !$("initializerCreateRepo")?.checked);

  if (state.initializer.lastMode !== mode) {
    // 仅在部署模式真正变化时更新服务账号，用户之后手工填写的值不会被其他开关覆盖。
    if (mode === "svnserve") {
      $("initializerServiceUser").value = platform === "windows" ? "LocalSystem" : "svn";
      $("initializerServiceGroup").value = platform === "windows" ? "LocalSystem" : "svn";
      $("initializerCreateServiceUser").checked = platform !== "windows";
    } else if (mode === "apache_http") {
      if (platform === "debian") {
        $("initializerServiceUser").value = "www-data";
        $("initializerServiceGroup").value = "www-data";
      } else if (platform === "suse") {
        $("initializerServiceUser").value = "wwwrun";
        $("initializerServiceGroup").value = "www";
      } else {
        $("initializerServiceUser").value = "apache";
        $("initializerServiceGroup").value = "apache";
      }
      $("initializerCreateServiceUser").checked = false;
    } else {
      $("initializerServiceUser").value = "root";
      $("initializerServiceGroup").value = "root";
      $("initializerCreateServiceUser").checked = false;
    }
    state.initializer.lastMode = mode;
  }

  $("initializerCreateServiceUser").disabled = mode !== "svnserve" || platform === "windows";
  $("initializerConfigureSelinux").disabled = platform !== "rhel" || mode !== "apache_http";
  if ($("initializerConfigureSelinux").disabled) $("initializerConfigureSelinux").checked = false;
  if (platform === "rhel" && mode === "apache_http" && !state.initializer.defaultsApplied) {
    $("initializerConfigureSelinux").checked = true;
  }
  const portInput = $("initializerApachePort");
  if (mode === "apache_http" && portInput) {
    if (protocol === "http" && portInput.value === "443") portInput.value = "80";
    if (protocol === "https" && portInput.value === "80") portInput.value = "443";
  }
  state.initializer.defaultsApplied = true;
}

function renderInitializerDetection(data) {
  const targetText = data.compiledTarget === "windows" ? "Windows" : "Linux";
  const privilegeOk = !data.privilegeKnown || data.isAdministrator;
  const metrics = [
    ["运行目标", targetText],
    ["操作系统", data.distroName || data.distroId || "未识别"],
    ["包管理器", data.packageManager || "未识别"],
    ["系统权限", data.privilegeMessage || "未知"]
  ];
  $("initializerEnvironment").innerHTML = metrics.map(([label, value]) => `
    <article class="metric ${label === "系统权限" && !privilegeOk ? "metric-warning" : ""}">
      <span>${html(label)}</span><strong>${html(value)}</strong>
    </article>`).join("");

  const commandLabels = {
    svn: "svn",
    svnadmin: "svnadmin",
    svnserve: "svnserve",
    apache: "apache2ctl",
    httpd: "httpd",
    openssl: "openssl",
    systemctl: "systemctl"
  };
  $("initializerCommandChecks").innerHTML = Object.entries(commandLabels).map(([key, label]) => {
    const command = data.commands?.[key] || {};
    return `<span class="command-check ${command.exists ? "available" : "missing"}">
      <strong>${html(label)}</strong><small>${command.exists ? html(command.path || "已安装") : "未安装"}</small>
    </span>`;
  }).join("");

  setInitializerStatusBadge(
    $("initializerExecutePolicy"),
    data.executionEnabled ? "success" : "idle",
    data.executionEnabled ? "允许页面执行" : "仅生成脚本"
  );
}

async function loadInitializerDetect(force = false) {
  if (state.initializer.detected && !force) {
    renderInitializerDetection(state.initializer.detected);
    renderInitializerFields();
    return state.initializer.detected;
  }
  const firstDetection = !state.initializer.detected;
  const data = await api("/api/initializer/detect");
  state.initializer.detected = data;
  renderInitializerDetection(data);
  if (firstDetection) {
    $("initializerPlatform").value = "auto";
    initializerPlatformChanged();
  } else {
    renderInitializerFields();
  }
  return data;
}

function collectInitializerOptions() {
  return {
    platform: $("initializerPlatform").value,
    deploymentMode: initializerMode(),
    repoRoot: $("initializerRepoRoot").value.trim(),
    createInitialRepo: $("initializerCreateRepo").checked,
    initialRepoName: $("initializerRepoName").value.trim(),
    serverName: $("initializerServerName").value.trim(),
    serviceUser: $("initializerServiceUser").value.trim(),
    serviceGroup: $("initializerServiceGroup").value.trim(),
    authzPath: $("initializerAuthzPath").value.trim(),
    passwdPath: $("initializerPasswdPath").value.trim(),
    svnservePasswdPath: $("initializerSvnservePasswdPath").value.trim(),
    createAuthFiles: $("initializerCreateAuthFiles").checked,
    createServiceUser: $("initializerCreateServiceUser").checked,
    httpProtocol: $("initializerHttpProtocol").value,
    apachePort: Number($("initializerApachePort").value),
    apacheUrlPath: $("initializerApacheUrlPath").value.trim(),
    certificateMode: $("initializerCertificateMode").value,
    certificatePath: $("initializerCertificatePath").value.trim(),
    privateKeyPath: $("initializerPrivateKeyPath").value.trim(),
    svnservePort: Number($("initializerSvnservePort").value),
    openFirewall: $("initializerOpenFirewall").checked,
    configureSelinux: $("initializerConfigureSelinux").checked,
    enableService: $("initializerEnableService").checked,
    startService: $("initializerStartService").checked,
    updatePackageIndex: $("initializerUpdatePackageIndex").checked
  };
}

function initializerCanExecute(preview) {
  const detected = state.initializer.detected || {};
  const platform = preview?.options?.platform || "";
  const targetMatches = platform === "windows"
    ? detected.compiledTarget === "windows"
    : detected.compiledTarget === "linux";
  const privilegeOk = !detected.privilegeKnown || detected.isAdministrator;
  return Boolean(preview?.executionEnabled && targetMatches && privilegeOk);
}

async function generateInitializerPreview() {
  $("initializerFormMessage").textContent = "正在生成脚本...";
  const preview = await api("/api/initializer/preview", {
    method: "POST",
    body: JSON.stringify(collectInitializerOptions())
  });
  state.initializer.preview = preview;
  $("initializerPreviewPanel").classList.remove("hidden");
  $("initializerScriptPath").textContent = preview.scriptPath || "";
  $("initializerScriptPreview").value = preview.script || "";
  $("initializerRecommendedConfig").textContent = JSON.stringify(preview.recommendedConfig || {}, null, 2);
  $("initializerWarnings").innerHTML = (preview.warnings || []).map(item => `
    <div class="initializer-warning">${html(item)}</div>`).join("");
  const canExecute = initializerCanExecute(preview);
  $("initializerExecuteButton").disabled = !canExecute;
  $("initializerExecuteButton").title = canExecute
    ? "执行刚刚审阅的脚本"
    : "页面执行未开启、目标平台不匹配或当前服务权限不足";
  $("initializerFormMessage").textContent = `脚本已生成，计划 ${preview.planId}`;
  $("initializerPreviewPanel").scrollIntoView({ behavior: "smooth", block: "start" });
}

async function copyInitializerScript() {
  const script = $("initializerScriptPreview").value;
  if (!script) return;
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(script);
  } else {
    $("initializerScriptPreview").select();
    document.execCommand("copy");
  }
  toast("安装脚本已复制");
}

function openInitializerExecuteModal() {
  const preview = state.initializer.preview;
  if (!preview || !initializerCanExecute(preview)) {
    toast("当前环境不允许从页面执行该计划");
    return;
  }
  openModal("确认执行系统安装", `
    <div class="initializer-confirm">
      <p>计划将安装系统软件包、写入服务配置并可能修改防火墙。确认已完整审阅脚本后输入 <strong>INSTALL</strong>。</p>
      <label>确认文字<input id="initializerConfirmText" autocomplete="off" /></label>
    </div>`, async () => {
      if (modalValue("initializerConfirmText") !== "INSTALL") {
        toast("请输入 INSTALL 后再执行");
        return;
      }
      try {
        const status = await api("/api/initializer/execute", {
          method: "POST",
          body: JSON.stringify({ planId: preview.planId })
        });
        closeModal();
        state.initializer.status = status;
        renderInitializerStatus(status);
        scheduleInitializerPoll();
      } catch (err) {
        showError(err);
      }
    }, { saveText: "执行安装" });
}

function initializerStatusLabel(status) {
  return {
    idle: "未执行",
    running: "执行中",
    succeeded: "执行成功",
    failed: "执行失败"
  }[status] || status || "未知";
}

function renderInitializerStatus(data) {
  const status = data?.status || "idle";
  setInitializerStatusBadge(
    $("initializerTaskStatus"),
    status,
    initializerStatusLabel(status)
  );
  const meta = [];
  if (data?.startedAt) meta.push(`开始 ${data.startedAt}`);
  if (data?.finishedAt) meta.push(`结束 ${data.finishedAt}`);
  if (Number(data?.exitCode) >= 0) meta.push(`退出码 ${data.exitCode}`);
  if (data?.logPath) meta.push(`日志 ${data.logPath}`);
  $("initializerExecutionMeta").textContent = meta.join(" · ") || "当前没有初始化任务";
  $("initializerExecutionLog").textContent = data?.log || (status === "running" ? "任务已启动，等待日志输出..." : "等待执行任务。");
  $("initializerApplyConfigButton").classList.toggle("hidden", !data?.canApplyConfig);
  if (status === "running") {
    $("initializerExecutionLog").scrollTop = $("initializerExecutionLog").scrollHeight;
  }
}

function scheduleInitializerPoll() {
  if (initializerPollTimer) clearTimeout(initializerPollTimer);
  initializerPollTimer = setTimeout(() => {
    loadInitializerStatus().catch(showError);
  }, 1500);
}

async function loadInitializerStatus() {
  if (state.role !== "super") return;
  const data = await api("/api/initializer/status");
  state.initializer.status = data;
  renderInitializerStatus(data);
  if (data.status === "running") scheduleInitializerPoll();
  else if (initializerPollTimer) {
    clearTimeout(initializerPollTimer);
    initializerPollTimer = null;
  }
}

async function applyInitializerConfig() {
  const planId = state.initializer.preview?.planId || state.initializer.status?.planId;
  if (!planId) {
    toast("找不到可应用的初始化计划");
    return;
  }
  if (!confirm("确认把本次安装的仓库路径、命令路径、访问地址和 Apache reload 参数写入 app.ini？")) return;
  const data = await api("/api/initializer/apply-config", {
    method: "POST",
    body: JSON.stringify({ planId })
  });
  $("initializerRecommendedConfig").textContent = JSON.stringify(data.recommendedConfig || {}, null, 2);
  $("initializerExecutionMeta").textContent = `${data.message} 备份：${data.backupPath || "无"}`;
  $("initializerApplyConfigButton").classList.add("hidden");
  toast("推荐配置已应用");
  await loadSystemStatus();
}

async function loadSystemStatus() {
  const data = await api("/api/system/status");
  const commands = data.commands || {};
  const hookRepos = data.hooks || [];
  const hookErrors = hookRepos.filter(repo => repo.error).length;
  const hookMissing = hookRepos.reduce((count, repo) => {
    return count + ((repo.hooks || []).filter(h => !h.exists).length);
  }, 0);
  const summary = [
    `版本：${data.version || "未知"}`,
    `SQLite：${data.database?.sqliteExists ? "已存在" : "首次启动后创建"}；路径 ${data.database?.sqlitePath || ""}`,
    `svn：${commands.svn?.version || (commands.svn?.exists ? "可执行" : "未找到")}`,
    `svnadmin：${commands.svnadmin?.version || (commands.svnadmin?.exists ? "可执行" : "未找到")}`,
    `svnlook：${commands.svnlook?.version || (commands.svnlook?.exists ? "可执行" : "未找到")}`,
    `svnauthz：${commands.svnauthz?.version || (commands.svnauthz?.exists ? "可执行" : "未找到")}`,
    `htpasswd：${commands.htpasswd?.resolvedPath || (commands.htpasswd?.exists ? "可执行" : "未找到")}；bcrypt cost ${data.security?.htpasswdBcryptCost || 12}`,
    `安全：监听 ${data.security?.listenHost || ""}:${data.security?.listenPort || ""}；Cookie Secure ${data.security?.cookieSecure ? "已启用" : "未启用"}；authz 校验 ${data.security?.authzValidateEnabled ? "已启用" : "未启用"}`,
    `原始 Hook 编辑：${data.security?.rawHookEditorEnabled ? "已启用" : "已关闭"}；上限 ${data.security?.rawHookMaxBytes || 0} 字节`,
    `Apache reload：${data.apache?.reloadConfigured ? "已配置" : "未启用或命令不存在"}；dry-run ${data.apache?.sudoDryRunCommand || ""}`,
    `Hook：仓库 ${hookRepos.length} 个，异常 ${hookErrors} 个，缺失文件 ${hookMissing} 个`
  ];
  $("systemSummary").innerHTML = summary.map(item => `
    <div class="timeline-item"><span>${html(item)}</span></div>`).join("");
  $("systemOutput").textContent = JSON.stringify(data, null, 2);
}

async function exportMigrationData() {
  const data = await api("/api/migration/export", {
    method: "POST",
    body: "{}"
  });
  $("migrationData").value = JSON.stringify(data, null, 2);
  $("migrationMessage").textContent = `已导出：${data.exportedAt}`;
}

async function importMigrationData() {
  const text = $("migrationData").value.trim();
  if (!text) {
    toast("请先粘贴迁移 JSON");
    return;
  }
  if (!confirm("导入会清空当前数据库并替换为 JSON 内容，确认继续？")) return;
  const payload = JSON.parse(text);
  const data = await api("/api/migration/import", {
    method: "POST",
    body: JSON.stringify({ replace: true, payload })
  });
  $("migrationMessage").textContent = `导入完成：用户 ${data.users}，用户组 ${data.groups}，仓库 ${data.repos}，权限 ${data.rules}`;
  toast("迁移数据已导入");
  await loadAll();
  await loadSystemStatus();
}

async function loadChanged() {
  await showBrowserChanged();
}

async function loadDiff() {
  await showBrowserDiff();
}

document.addEventListener("keydown", event => {
  if (event.key === "Enter" && !$("loginView").classList.contains("hidden")) {
    login();
  }
});

loadAppVersion();

if (state.username) {
  enterApp();
}
