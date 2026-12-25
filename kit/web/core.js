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
  const m = location.hash.match(/^#t=([0-9a-f]+)$/);
  if (!m) return;
  history.replaceState(null, '', '#/');
  const r = await fetch('/api/session', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ticket: m[1] }) });
  if (r.ok) token.set((await r.json()).token);
}

export class ApiError extends Error { constructor(code, msg) { super(msg); this.code = code; } }
export async function api(method, path, body) {
  let r;
  try {
    r = await fetch(path, {
      method,
      headers: { 'X-Kit-Client': 'page', Authorization: 'Bearer ' + token.get(), ...(body === undefined ? {} : { 'Content-Type': 'application/json' }) },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch { throw new ApiError('offline', '连不上助手，它可能正在重启'); }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new ApiError(j.error?.code || 'error', j.error?.message || '出错了（' + r.status + '）');
  return j;
}

export function toast(text) {
  const el = h('div.glass-strong', null, text);
  document.getElementById('toast').append(el);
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
    try { await fn(e); } catch (err) { toast(err.message); } finally { if (b) b.disabled = false; }
  };
}
// 拨开关：失败拨回去
export function toggle(checked, label, fn, props) {
  return h('input.switch', { type: 'checkbox', role: 'switch', checked, 'aria-label': label, ...props, onchange: async (e) => {
    const b = e.currentTarget;
    b.disabled = true;
    try { await fn(b.checked); } catch (err) { b.checked = !b.checked; toast(err.message); } finally { b.disabled = false; }
  } });
}

// 页面在看着的时候才轮询；换页时停，也支持子签单独停
const timers = new Set();
export function live(ms, fn) {
  let on = true, timer;
  const run = async () => {
    if (!on) return;
    if (!document.hidden) await fn().catch(() => {});
    if (on) timer = setTimeout(run, ms);
  };
  timer = setTimeout(run, ms);
  const stop = () => { on = false; clearTimeout(timer); timers.delete(stop); };
  timers.add(stop);
  return stop;
}
export function stopLive() { for (const stop of [...timers]) stop(); }

// 定时重画用：内容没变的卡片原样留着，变了的只换里面，悬停、焦点和呼吸灯不会每隔几秒断一下。
// cards 的外框上只能有类名，别的属性和监听写在里面的元素上
const shown = (el) => el.outerHTML + [...el.querySelectorAll('select, input, textarea')].map((x) => x.type === 'checkbox' ? x.checked : x.value).join();
export function refresh(box, cards) {
  const next = cards.filter(Boolean);
  next.forEach((el, i) => {
    const old = box.children[i];
    if (!old) box.append(el);
    else if (old.tagName !== el.tagName) old.replaceWith(el);
    else if (shown(old) !== shown(el)) { old.className = el.className; old.replaceChildren(...el.childNodes); }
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
