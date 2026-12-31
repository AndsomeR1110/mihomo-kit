// 公用：造元素、调接口、提示、轮询
export function h(tag, props, ...kids) {
  const [name, ...cls] = tag.split('.');
  const el = document.createElement(name || 'div');
  if (cls.length) el.className = cls.join(' ');
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'style') for (const [p, x] of Object.entries(v)) el.style.setProperty(p, x);
    else if (k in el && k !== 'list' && typeof v !== 'string') el[k] = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  add(el, kids);
  return el;
}
export function svg(tag, props, ...kids) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    el.setAttribute(k, v === true ? '' : String(v));
  }
  add(el, kids);
  return el;
}
function add(el, kids) {
  for (const k of kids) {
    if (Array.isArray(k)) add(el, k);
    else if (k != null && k !== false) el.append(k);
  }
}

export function hashQuery() {
  const i = location.hash.indexOf('?');
  return new URLSearchParams(i >= 0 ? location.hash.slice(i + 1) : '');
}

const KEY = 'mihomo-kit/token';
// 有的浏览器设置不让网页存东西：那就只记在这次打开里
let inMemory = '';
export const token = {
  get() { try { return localStorage.getItem(KEY) || inMemory; } catch { return inMemory; } },
  set(t) { inMemory = t; try { localStorage.setItem(KEY, t); } catch { /* 只留在内存里 */ } },
};
// 从托盘或 kit 命令打开时，地址里带着一张用一次就作废的票据，换成钥匙后立刻从地址栏抹掉
export async function signIn() {
  const m = location.hash.match(/^#t=([0-9a-f]+)(?:&go=([a-z]+))?$/); // go：换好钥匙后直接到哪一页
  if (!m) return;
  history.replaceState(null, '', '#/' + (m[2] || ''));
  const r = await fetch('/api/session', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ticket: m[1] }) });
  if (r.ok) token.set((await r.json()).token);
}

export class ApiError extends Error { constructor(code, msg) { super(msg); this.code = code; } }
export async function api(method, path, body, expectedStatus) {
  let r;
  try {
    r = await fetch(path, {
      method,
      headers: { 'X-Kit-Client': 'page', Authorization: 'Bearer ' + token.get(), ...(body === undefined ? {} : { 'Content-Type': 'application/json' }) },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch { throw new ApiError('offline', '连不上助手，它可能正在重启'); }
  let txt = '';
  try {
    txt = typeof r.text === 'function' ? await r.text() : JSON.stringify(await r.json());
  } catch {
    if (!r.ok) throw new ApiError('error', '出错了（' + r.status + '）');
    throw new ApiError('bad_response', '接口返回格式异常，请稍后重试或刷新确认');
  }
  let j = null;
  let parsed = false;
  if (typeof txt === 'string' && txt.trim()) {
    try {
      j = JSON.parse(txt);
      parsed = true;
    } catch {
      parsed = false;
    }
  }
  if (!r.ok) {
    const errObj = parsed && j && typeof j === 'object' ? j.error : null;
    throw new ApiError(errObj?.code || 'error', errObj?.message || '出错了（' + r.status + '）');
  }
  if ((expectedStatus != null && r.status !== expectedStatus) || !parsed || j === null || typeof j !== 'object' || Array.isArray(j)) {
    throw new ApiError('bad_response', '接口返回格式异常，请稍后重试或刷新确认');
  }
  return j;
}

export function providerUpdateResult(result, label) {
  const { updated, failed, ok } = result;
  if (!Array.isArray(updated) || !Array.isArray(failed) || (failed.length === 0 && ok !== true)) {
    throw new ApiError('bad_response', '更新结果不明确，请刷新列表核实');
  }
  if (!failed.length) return { text: updated.length ? `${label}更新完成，成功 ${updated.length} 项` : `没有需要更新的${label}`, tone: 'good' };
  const details = failed.map((item) => `${item?.name || '未知来源'}：${item?.error || '更新失败'}`).join('；');
  return { text: `${label}更新${updated.length ? '部分失败' : '失败'}，成功 ${updated.length} 项、失败 ${failed.length} 项。 ${details}`, tone: 'bad' };
}

export function providerDate(value) {
  const date = value && new Date(value);
  return date && Number.isFinite(date.getTime())
    ? date.toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' })
    : '—';
}

export function toast(text, undo) {
  const host = document.getElementById('toast');
  if (!host) return;
  const el = h('div.glass-strong', null, text, undo && h('button.mini', { onclick: act(async () => {
    el.remove();
    await undo();
  }) }, '撤销'));
  host.append(el);
  setTimeout(() => el.remove(), 5000);
}
export async function copyText(text, okMsg = '已复制') {
  try { await navigator.clipboard.writeText(text); toast(okMsg); } catch { toast('浏览器不让复制，请手动选中'); }
}
// 按钮动作：做的时候按钮变灰，失败弹出原因
export function act(fn) {
  return async (e) => {
    const b = e?.currentTarget;
    if (b) b.disabled = true;
    try { await fn(e); } catch (err) { toast(err?.message || '操作失败'); } finally { if (b) b.disabled = false; }
  };
}
// 拨开关：失败拨回去
export function toggle(checked, label, fn, props) {
  return h('input.switch', { type: 'checkbox', role: 'switch', checked, 'aria-label': label, ...props, onchange: async (e) => {
    const b = e.currentTarget;
    b.disabled = true;
    try { await fn(b.checked); } catch (err) { b.checked = !b.checked; toast(err?.message || '操作失败'); } finally { b.disabled = false; }
  } });
}

// 路由与子签生命周期令牌：切页或切子签时立刻作废旧异步任务并清理旧轮询
let routeToken = 0;
let subToken = 0;
let routeRetryTimer = null;
const timers = new Set();
const subTimers = new Set();
const routeCleanups = new Set();
const subCleanups = new Set();

function onCleanup(bucket, fn) {
  bucket.add(fn);
  return () => bucket.delete(fn);
}
function runCleanups(bucket) {
  const cleanups = [...bucket];
  bucket.clear();
  for (const fn of cleanups) fn();
}
export function onRouteCleanup(fn) { return onCleanup(routeCleanups, fn); }
export function onSubCleanup(fn) { return onCleanup(subCleanups, fn); }

export function currentRoute() { return routeToken; }
export function isRoute(t) { return t === routeToken; }
export function nextRoute() {
  if (routeRetryTimer != null) { clearTimeout(routeRetryTimer); routeRetryTimer = null; }
  stopLive();
  const rt = ++routeToken;
  ++subToken;
  runCleanups(subCleanups);
  runCleanups(routeCleanups);
  return rt;
}
export function scheduleRouteRetry(rt, fn, ms) {
  if (!isRoute(rt)) return null;
  if (routeRetryTimer != null) clearTimeout(routeRetryTimer);
  routeRetryTimer = setTimeout(() => {
    routeRetryTimer = null;
    if (isRoute(rt)) fn();
  }, ms);
  return routeRetryTimer;
}

export function currentSub() { return subToken; }
export function isSub(t) { return t === subToken; }
export function nextSub() {
  stopSubLive();
  const st = ++subToken;
  runCleanups(subCleanups);
  return st;
}
export function stopSubLive() {
  for (const stop of [...subTimers]) stop();
}
export function stopLive() {
  stopSubLive();
  for (const stop of [...timers]) stop();
}
export function liveCount() { return timers.size + subTimers.size; }

// 页面在看着的时候才轮询；支持 live(ms, fn, guard) 或 live(fn, ms, guard)
// guard 可为 routeToken 数字、{ rt, sub } 对象，或自定义存活断言函数
export function live(a, b, guard) {
  const fn = typeof a === 'function' ? a : b;
  const ms = typeof a === 'function' ? b : a;
  const rt = typeof guard === 'number'
    ? guard
    : (guard && typeof guard === 'object' ? (guard.rt ?? guard.route ?? routeToken) : routeToken);
  const st = guard && typeof guard === 'object' ? (guard.sub ?? guard.subToken ?? null) : null;
  const alive = typeof guard === 'function'
    ? () => isRoute(rt) && guard()
    : () => isRoute(rt) && (st == null || isSub(st));
  const noop = () => {};
  if (!alive()) return noop;
  const bucket = st != null ? subTimers : timers;
  let on = true, timer = null;
  const stop = () => {
    on = false;
    if (timer != null) { clearTimeout(timer); timer = null; }
    bucket.delete(stop);
  };
  const run = async () => {
    timer = null;
    if (!on || !alive()) { stop(); return; }
    if (!document.hidden) {
      try { await fn(); } catch { /* 轮询静默容错，下次重试 */ }
    }
    if (!on || !alive()) { stop(); return; }
    timer = setTimeout(run, ms);
  };
  timer = setTimeout(run, ms);
  bucket.add(stop);
  return stop;
}

// 定时重画用：内容没变的卡片原样留着，变了的只换里面，悬停、焦点和呼吸灯不会每隔几秒断一下。
// cards 的外框上只能有类名，别的属性和监听写在里面的元素上
// isEqualNode 比较结构和属性，用户刚输入的值与勾选状态还要单独比较。
function sameCard(a, b) {
  if (!a.isEqualNode(b)) return false;
  const controls = 'select, input, textarea';
  const next = b.querySelectorAll(controls);
  return [...a.querySelectorAll(controls)].every((x, i) =>
    x.value === next[i].value && x.checked === next[i].checked);
}
export function refresh(box, cards) {
  const next = cards.filter(Boolean);
  next.forEach((el, i) => {
    const old = box.children[i];
    if (!old) box.append(el);
    else if (old.tagName !== el.tagName) old.replaceWith(el);
    else if (!sameCard(old, el)) { old.className = el.className; old.replaceChildren(...el.childNodes); }
  });
  while (box.children.length > next.length) box.lastElementChild.remove();
}

export const REGION = /^\p{Regional_Indicator}{2}\s*/u;
export const plain = (name) => ({ DIRECT: '直连', REJECT: '拒绝', GLOBAL: '全局' })[name] || String(name || '').replace(REGION, '');
export function bytes(n) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  let v = Number(n) || 0;
  while (v >= 1000 && i < 4) { v /= 1024; i++; }
  return (i === 0 ? Math.round(v) : v < 10 ? v.toFixed(2) : v < 100 ? v.toFixed(1) : Math.round(v)) + ' ' + u[i];
}
// 更新说明里的一点点 Markdown：列表、加粗、代码
export function notes(md) {
  const box = h('.notes');
  let ul;
  const inline = (s) => s.split(/(\*\*[^*]+\*\*|`[^`]+`)/).map((p) => p.startsWith('**') ? h('b', null, p.slice(2, -2)) : p.startsWith('`') ? h('code', null, p.slice(1, -1)) : p);
  for (const line of md.split('\n')) {
    const m = line.match(/^\s*[-*] (.*)/);
    if (m) { if (!ul) box.append(ul = h('ul')); ul.append(h('li', null, inline(m[1]))); continue; }
    ul = null;
    if (line.trim()) box.append(line.startsWith('#') ? h('h3', null, line.replace(/^#+\s*/, '')) : h('p', null, inline(line)));
  }
  return box;
}
