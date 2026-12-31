// 更新中心：套件、内核、面板、规则集四样东西的新版提示、进度、更新和退回
import { h, api, act, toast, toggle, notes, bytes, refresh } from './core.js';

const PHASES = { ready: '准备切换', backup: '正在备份旧内核', stop: '正在停下旧内核', swap: '正在换文件', start: '正在启动新内核', verify: '正在确认新内核能上网', back: '新内核没起来，正在换回旧内核' };
const STEPS = ['下载', '预检', '切换', '确认'];
const time = (v) => new Date(v).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' });
const working = (c) => c.state !== 'idle' && c.state !== 'checking';
const ABOUT = {
  kit: '助手、托盘和脚本。装不上会自动退回，更新时上网不断',
  kernel: '负责上网的程序。先下载和预检，最后换的几秒会断一下网；起不来会自动换回旧的',
  panel: '进阶面板 zashboard，换的时候不影响上网',
  rules: '判断哪些网站走代理的名单，更新时不影响上网',
};
const opened = new Set(); // 展开着的更新说明，定时重画时别合上
const URL_CENTER = '#/updates';

// 一个组件正在干什么，说成一句话
export function doing(c) {
  if (c.state === 'downloading') return c.id === 'rules' ? '正在更新规则集，上网不受影响' : `正在下载 ${c.latest || ''}（${c.progress || 0}%），上网不受影响`;
  if (c.state === 'testing') return '正在核对摘要，并用现在的配置预检新内核。旧内核照常上网';
  if (c.state === 'confirming') return '等你允许系统的授权窗口。没看到的话，看看任务栏有没有闪烁的盾牌图标';
  if (c.state === 'switching') return c.id === 'kernel' ? (PHASES[c.phase] || '正在换内核') + '，会断网几秒' : '正在换上，马上就好';
  if (c.state === 'applying') return `正在换上 ${c.latest || '新版'}，本页会自己刷新。上网不受影响`;
  if (c.state === 'checking') return '正在查新版…';
  return '';
}

// 首页顶部的紧凑提示条：正在更新时显示进度，有新版时可以展开看说明
export function updateBanner(u, done) {
  if (!u) return null;
  const now = u.components.find(working);
  if (now) {
    return h('section.update-strip.busy', null,
      h('.update-strip-top', null,
        h('span.pill.accent', null, '更新中'),
        h('span.update-strip-msg', null, now.name + '：' + doing(now)),
        h('a.small', { href: URL_CENTER }, '看进度')),
      h('progress', { max: 100, value: now.state === 'downloading' ? now.progress || 0 : 100 }));
  }
  const list = u.components.filter((c) => u.notify.includes(c.id));
  if (!list.length) return null;
  const post = (path, body) => act(async (e) => { e.stopPropagation(); await api('POST', path, body); await done?.(); });
  return h('details.update-strip', null,
    h('summary', null,
      h('span.pill.accent', null, list.length > 1 ? `${list.length} 个新版本` : '新版本 ' + list[0].latest),
      h('span.update-strip-msg', null, list.map((c) => `${c.name} ${c.latest}`).join('、')),
      h('span.update-strip-hint.quiet.small', null, '查看说明'),
      h('i.ico.chevron', { 'aria-hidden': 'true' })),
    h('.update-strip-body', null,
      list.map((c) => h('.stack', null,
        h('b.small', null, `${c.name}：${c.current} → ${c.latest}`),
        c.id === 'kit' && c.notes && notes(c.notes),
        h('p.quiet.small', null, ABOUT[c.id]),
        c.error && h('p.bad.small', null, c.error),
        h('.row', null,
          h('button.primary', { type: 'button', onclick: post('/api/updates/apply', { component: c.id }) }, '立即更新'),
          h('button', { type: 'button', onclick: post('/api/updates/snooze', { component: c.id }) }, '三天后再说'),
          h('button.plain', { type: 'button', onclick: post('/api/updates/skip', { component: c.id, version: c.latest }) }, '跳过此版')))),
      h('p.small', null, h('a', { href: URL_CENTER }, '打开更新中心'))));
}

function lastLine(c) {
  const l = c.last;
  if (!l) return null;
  const verb = l.kind === 'rollback' ? '退回' : '更新';
  if (l.ok) return h('p.quiet.small', null, `${time(l.at)} 从 ${l.from || '旧版'} ${verb}到 ${l.to || '新版'}`, l.note && '。' + l.note);
  const end = l.needs_restore ? '。没能自动换回来，请点「恢复」' : l.rolled_back ? `，已自动换回 ${l.from}` : '，原来的没动';
  return h('p.small.warn', null, `${time(l.at)} ${verb}到 ${l.to} 没成功${end}。${l.error || ''}`);
}

// 内核要走四步，让人看得见走到哪了
function steps(c) {
  const at = { downloading: 0, testing: 1, confirming: 2, switching: c.phase === 'verify' ? 3 : 2 }[c.state] ?? 0;
  return h('ol.up-steps', null, STEPS.map((s, i) => h('li', { class: i < at ? 'done' : i === at ? 'now' : '', 'aria-current': i === at && 'step' }, s)));
}

function card(c, u, post) {
  const busy = u.busy, restore = c.last?.needs_restore;
  const newer = c.available && !c.blocked;
  const status = working(c) ? ['更新中', 'accent'] : restore ? ['需要恢复', 'warn-pill'] : newer ? ['有新版', 'accent'] : c.error ? ['没查到', 'warn-pill'] : c.latest ? ['最新', 'soft'] : ['还没查过', 'soft'];
  const back = () => confirm(`把${c.name}退回到 ${c.previous}？` + (c.id === 'kernel' ? '会断网几秒。' : '')) && post('rollback', { component: c.id });
  const ver = (label, v, extra) => h('div', null, h('span.label', null, label), h('b', null, v || '—'), extra);
  return h('section.card.stack.up-card', { 'data-component': c.id },
    h('header', null, h('h2', null, c.name), h('span.pill.' + status[1], null, status[0])),
    h('.up-vers', null,
      ver('现在', c.current),
      ver('最新', c.latest, c.source && c.available && h('small.quiet', null, c.source === 'signed' ? '本套件推荐' : '上游最新稳定版'))),
    working(c)
      ? h('.stack.up-progress', { role: 'status' }, c.id === 'kernel' && steps(c),
        h('progress', { max: 100, value: c.state === 'downloading' ? c.progress || 0 : 100 }), h('p.small', null, doing(c)))
      : h('p.quiet.small', null, c.blocked || ABOUT[c.id]),
    newer && c.notes && h('details.up-notes', { open: opened.has(c.id), ontoggle: (e) => { if (e.target.open) opened.add(c.id); else opened.delete(c.id); } },
      h('summary', null, '更新说明', h('span.quiet.small', null, [c.date, c.size && bytes(c.size)].filter(Boolean).join(' · '))), notes(c.notes)),
    c.error && h('p.small.bad', null, c.error),
    !working(c) && lastLine(c),
    !working(c) && h('.row.up-actions', null,
      restore && h('button.primary', { type: 'button', disabled: busy, onclick: act(() => post('rollback', { component: c.id })) }, '恢复'),
      newer && h('button' + (restore ? '' : '.primary'), { type: 'button', disabled: busy, onclick: act(() => post('apply', { component: c.id, version: c.id === 'kernel' ? c.latest : '' })) }, '更新到 ' + c.latest),
      (c.others || []).map((o) => h('button', { type: 'button', disabled: busy, onclick: act(() => post('apply', { component: c.id, version: o.version })) },
        `装${o.source === 'signed' ? '推荐版' : '上游'} ${o.version}`)),
      !restore && c.previous && h('button.plain', { type: 'button', disabled: busy, onclick: act(back) }, '退回 ' + c.previous),
      newer && c.id !== 'rules' && (c.skipped
        ? h('button.plain', { type: 'button', onclick: act(() => post('skip', { component: c.id, version: '' })) }, '恢复提示这一版')
        : c.notify && h('button.plain', { type: 'button', onclick: act(() => post('skip', { component: c.id, version: c.latest })) }, '跳过这一版'))));
}

export async function checkAll() {
  const u = await api('POST', '/api/updates/check');
  const bad = u.components.filter((c) => c.error && !c.available);
  toast(u.summary || (bad.length ? bad.map((c) => c.name).join('、') + ' 没查到，稍后再试' : '都是最新的'));
  return u;
}

// 设置 → 更新中心
export async function drawUpdates(body, alive, live) {
  const box = h('.sections.updates'), grid = h('.up-grid');
  let seq = 0;
  const draw = (u) => {
    const checked = u.components.map((c) => c.checked_at).filter(Boolean).sort().pop();
    refresh(grid, u.components.map((c) => card(c, u, post)));
    refresh(box, [
      h('section.card.up-head', null,
        h('header', null, h('div', null, h('h2', null, '更新中心'),
          h('p.quiet.small', { role: 'status' }, u.summary || (checked ? '没有要提示的新版' : '还没查过新版'), checked && `。上次检查：${time(checked)}`)),
          h('button.primary', { type: 'button', disabled: u.busy, onclick: act(async () => { const n = ++seq; const r = await checkAll(); if (alive() && n === seq) draw(r); }) }, '检查更新'))),
      grid,
      h('section.card', null,
        setting('自动查新版', '一天两次，有新版就在托盘和首页提示，装不装由你点', toggle(u.auto_check, '自动查新版', (v) => api('PATCH', '/api/settings', { update_check: v }))),
        setting('规则集自动更新', '每天悄悄更新一次规则集，出错自动用回旧的。套件、内核和面板不会自己装', toggle(u.auto_rules, '规则集自动更新', (v) => api('PATCH', '/api/settings', { rules_auto: v })))),
    ]);
  };
  const load = async () => {
    const n = ++seq;
    const u = await api('GET', '/api/updates');
    if (alive() && n === seq) draw(u);
    return u;
  };
  const post = async (what, ask) => {
    const n = ++seq;
    const u = await api('POST', '/api/updates/' + what, ask);
    if (alive() && n === seq) draw(u);
  };
  await load();
  if (!alive()) return;
  body.replaceChildren(box);
  live(1500, load);
}
const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), h('p.quiet.small', null, text)), control);
