import { h, bytes, toast } from './core.js';

function safeCall(fn, arg) {
  try {
    const r = fn?.(arg);
    if (r && typeof r.then === 'function') r.catch((err) => toast(err?.message || '操作失败'));
  } catch (err) {
    toast(err?.message || '操作失败');
  }
}

export const CATS = [['ai', 'AI'], ['video', '视频'], ['web', '搜索与常用网站'], ['social', '社交'], ['dev', '开发'], ['game', '游戏'], ['update', '下载与更新'], ['ip', 'IP 直连'], ['other', '其他']];
export const color = (cat) => `var(--c-${CATS.some((c) => c[0] === cat) ? cat : 'other'})`;

export const seg = (items, cur, pick, label) => h('.seg', { role: 'group', 'aria-label': label }, items.map(([k, t]) =>
  h('button', { type: 'button', 'aria-pressed': String(k === cur), onclick: () => safeCall(pick, k) }, t)));

// 数值大、单位小：62.4 GB、1.2 MB/秒
export const amount = (n, per = '') => { const [x, unit] = bytes(n).split(' '); return [x, h('small', null, ' ' + unit + per)]; };
// 指标格：小标题下面一个大数字
export const tile = (label, value, { icon, tone } = {}) => h('.tile', null,
  h('span.label', null, icon && h('i.ico.' + icon), label), h('b.figure' + (tone ? '.' + tone : ''), null, value));

const tip = h('.tip.glass-strong', { hidden: true });
function hover(el, title, rows) {
  const show = (x, y) => {
    tip.replaceChildren(h('b', null, title), ...rows.map(([c, name, n]) => h('div', null, c && h('i.dot', { style: { '--c': color(c) } }), h('span', null, name), h('span', null, bytes(n)))));
    if (!tip.isConnected) document.body.append(tip);
    tip.hidden = false;
    const r = tip.getBoundingClientRect();
    tip.style.left = Math.max(8, Math.min(x + 14, innerWidth - r.width - 8)) + 'px';
    tip.style.top = Math.max(8, y - r.height - 12) + 'px';
  };
  el.addEventListener('pointermove', (e) => show(e.clientX, e.clientY));
  el.addEventListener('focus', () => { const b = el.getBoundingClientRect(); show(b.left, b.top + 30); });
  for (const e of ['pointerleave', 'blur']) el.addEventListener(e, () => { tip.hidden = true; });
}
export const hideTip = () => { tip.hidden = true; };

// 一条横条看清各类占比，下面的图例带着数字
export function categoryBar(cats) {
  const order = CATS.map((c) => c[0]);
  const list = [...cats].sort((a, b) => order.indexOf(a.key) - order.indexOf(b.key));
  return h('.share', null,
    h('.stackbar', { 'aria-hidden': 'true' }, list.map((c) => h('i', { style: { '--c': color(c.key), flex: String(Math.max(c.share, 0.004)) } }))),
    h('ul.legend', null, [...cats].map((c) => h('li', null, h('i.dot', { style: { '--c': color(c.key) } }), c.label, h('b', null, percent(c.share))))));
}
export const percent = (s) => s >= 0.995 ? '100%' : s >= 0.1 ? Math.round(s * 100) + '%' : s >= 0.001 ? (s * 100).toFixed(1) + '%' : '<0.1%';

export function bars(items, { cat, sub, limit = 12, tight, neutral } = {}) {
  const max = Math.max(...items.map((i) => i.bytes), 1);
  const shown = items.slice(0, limit), rest = items.slice(limit);
  return h('ul.bars' + (tight ? '.tight' : ''), null,
    shown.map((i) => h('li', null,
      h('.name', { title: i.label }, h('b', null, i.label), sub && sub(i) && h('small', null, sub(i))),
      h('.track', null, h('.bar', { style: { '--c': neutral ? 'var(--bar)' : color(cat ? cat(i) : i.category), width: (i.bytes / max * 100) + '%' } })),
      h('.num', null, bytes(i.bytes)))),
    rest.length > 0 && h('li', null, h('.name.quiet', null, `另外 ${rest.length} 项`), h('.track.none'), h('.num.quiet', null, bytes(rest.reduce((a, i) => a + i.bytes, 0)))));
}

function niceMax(n) {
  if (n <= 0) return 1;
  const unit = 1024 ** Math.max(0, Math.floor(Math.log(n) / Math.log(1024)));
  const v = n / unit, p = 10 ** Math.floor(Math.log10(v));
  return ([1, 2, 5, 10].find((m) => m * p >= v)) * p * unit;
}
// 柱：按小时或按天，每根柱子按分类叠
export function columns(list, { label, tick, onpick }) {
  const max = niceMax(Math.max(...list.map((b) => b.bytes)));
  return h('.chart', null,
    h('.columns', null,
      [1, 0.5].map((f) => h('.rule', { style: { bottom: f * 100 + '%' } }, h('span', null, bytes(max * f).replace(/\.0+ /, ' ')))),
      list.map((b) => {
        const parts = CATS.map(([k, t]) => [k, t, b.by?.[k] || 0]).filter((p) => p[2] > 0);
        const el = h('button', { type: 'button', disabled: !b.bytes || !onpick, 'aria-label': `${label(b.key)} ${bytes(b.bytes)}`, onclick: () => safeCall(onpick, b.key) },
          [...parts].reverse().map((p) => h('i', { style: { '--c': color(p[0]), height: `calc(${p[2] / max * 100}% - 2px)` } })));
        if (b.bytes) hover(el, `${label(b.key)}　${bytes(b.bytes)}`, [...parts].sort((x, y) => y[2] - x[2]));
        return el;
      })),
    h('.ticks', { 'aria-hidden': 'true' }, list.map((b, i) => h('span', null, tick(b.key, i, list.length)))));
}

export function moments(hours) {
  return h('ul.moments', null, hours.map((m) => h('li', { id: 'h' + m.hour },
    h('time', null, `${String(m.hour).padStart(2, '0')}:00`),
    h('.what', null, m.items.filter((i) => i.share > 0.01).slice(0, 6).map((i) => h('span', { title: (i.sites || []).join('、') },
      h('i.dot', { style: { '--c': color(i.category) } }), i.label + (i.apps ? `（${i.apps[0]}）` : ''), h('span.quiet', null, bytes(i.bytes))))),
    h('b', null, bytes(m.bytes)))));
}

// 进度条分十段，一段一成，走到哪一段那段按比例填
export const meter = (share, tone) => h('.meter' + (tone ? '.' + tone : ''), { role: 'img', 'aria-label': '已用 ' + percent(share) },
  Array.from({ length: 10 }, (_, i) => h('i', { style: { '--f': Math.max(0, Math.min(1, share * 10 - i)) * 100 + '%' } })));

export function quotaCard(s, refresh) {
  const day = s.expire && new Date(s.expire);
  const days = day && Math.ceil((day - Date.now()) / 864e5);
  const head = h('header', null, h('h2', null, s.title), h('.row', null,
    refresh && h('button.plain', { onclick: refresh }, '刷新'), s.page && h('a.small', { href: s.page, target: '_blank', rel: 'noopener noreferrer' }, '成员页')));
  if (s.level === 'unknown') return h('section.card', null, head, h('p.quiet', null, s.error ? '没问到剩余流量：' + s.error : '这个订阅没有报剩余流量'));
  const tone = s.level === 'out' ? 'bad' : s.total > 0 && s.left < s.total / 10 ? 'warn' : '';
  const facts = [s.total > 0 && `已用 ${bytes(s.used)}，共 ${bytes(s.total)}`, day && `${day.getMonth() + 1} 月 ${day.getDate()} 日到期或重置`].filter(Boolean).join('。');
  return h('section.card', null, head,
    h('.tiles', null,
      s.total > 0 ? tile('还剩流量', amount(s.left), { tone }) : tile('已用', amount(s.used)),
      day && tile('还剩天数', days <= 0 ? '已到期' : [String(days), h('small', null, ' 天')], { tone: days <= 0 ? 'bad' : days <= 3 ? 'warn' : '' })),
    s.total > 0 && meter(s.used / s.total, tone),
    facts && h('p.quiet.small', null, facts),
    h('p.quiet.small', null, s.estimated ? '含本机刚用掉的估算，' : '', s.at ? ago(s.at) + '更新' : '', s.error && '；刚才没问到：' + s.error));
}
export function ago(t) {
  const m = Math.floor((Date.now() - new Date(t)) / 6e4);
  return m < 1 ? '刚刚' : m < 60 ? m + ' 分钟前' : m < 1440 ? Math.floor(m / 60) + ' 小时前' : Math.floor(m / 1440) + ' 天前';
}
