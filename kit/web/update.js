import { h, api, act, toast, notes, bytes } from './core.js';

// 首页顶部的紧凑可展开更新胶囊条（不霸屏）
export function updateBanner(u, done) {
  if (!u) return null;
  if (u.state === 'downloading' || u.state === 'applying') {
    return h('section.update-strip.busy', null,
      h('.update-strip-top', null,
        h('span.pill.accent', null, '更新中'),
        h('span.update-strip-msg', null, u.state === 'applying' ? `正在换上 ${u.latest}，本页将自动刷新` : `正在下载 ${u.latest}（${u.progress || 0}%）`),
        h('span.quiet.small', null, '上网不受影响')),
      h('progress', { max: 100, value: u.state === 'applying' ? 100 : u.progress || 0 }));
  }
  if (!u.available || !u.notify) return null;
  const post = (path, body) => act(async (e) => { e.stopPropagation(); await api('POST', path, body); await done?.(); });
  const meta = [u.date, u.size && bytes(u.size)].filter(Boolean).join(' · ');
  return h('details.update-strip', null,
    h('summary', null,
      h('span.pill.accent', null, '新版本 ' + u.latest),
      h('span.update-strip-msg', null, `当前 ${u.current}` + (meta ? ` · ${meta}` : '')),
      h('span.update-strip-hint.quiet.small', null, '查看说明'),
      h('i.ico.chevron', { 'aria-hidden': 'true' })),
    h('.update-strip-body', null,
      u.notes && notes(u.notes),
      u.error && h('p.bad.small', null, u.error),
      h('.row', null,
        h('button.primary', { type: 'button', onclick: post('/api/update/apply') }, '立即更新'),
        h('button', { type: 'button', onclick: post('/api/update/snooze', {}) }, '三天后再说'),
        h('button.plain', { type: 'button', onclick: post('/api/update/skip', { version: u.latest }) }, '跳过此版'))));
}

// 设置页的完整更新卡片；没有就返回 null。done 在状态变了之后重画
export function updateCard(u, done) {
  if (!u) return null;
  if (u.state === 'downloading' || u.state === 'applying') {
    return h('section.card.new.stack', null, h('h2', null, '正在更新到 ' + u.latest),
      h('progress', { max: 100, value: u.state === 'applying' ? 100 : u.progress || 0 }),
      h('p.quiet', null, u.state === 'applying' ? '正在换上新版，本页会自己刷新。上网不受影响' : '正在下载，上网不受影响'));
  }
  if (!u.available || (!u.notify && !u.showAll)) return null;
  const post = (path, body) => act(async () => { await api('POST', path, body); await done?.(); });
  return h('section.card.new.stack', null,
    h('.row.spread', null, h('h2', null, '有新版 ' + u.latest), h('span.quiet.small', null, [u.date, u.size && bytes(u.size)].filter(Boolean).join('，'))),
    u.notes && notes(u.notes),
    u.error && h('p.bad', null, u.error),
    h('.row', null,
      h('button.primary', { onclick: post('/api/update/apply') }, '现在更新'),
      h('button', { onclick: post('/api/update/snooze', {}) }, '三天后再说'),
      u.skipped ? h('button.plain', { onclick: post('/api/update/skip', { version: '' }) }, '恢复提示这一版')
        : h('button.plain', { onclick: post('/api/update/skip', { version: u.latest }) }, '跳过这一版')),
    h('p.quiet.small', null, `现在是 ${u.current}。更新时上网不会断，装不上会自动退回`));
}

export function lastUpdate(u) {
  const l = u?.last;
  if (!l) return null;
  const when = new Date(l.at).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' });
  return l.ok ? h('p.quiet.small', null, `${when} 从 ${l.from} 更新到 ${l.to}`, l.note && '。' + l.note)
    : h('p.small.warn', null, `${when} 更新到 ${l.to} 没成功，已退回 ${l.from}：${l.error}`);
}

export async function checkNow() {
  const u = await api('POST', '/api/update/check');
  toast(u.available ? '有新版 ' + u.latest : '已经是最新版');
  return u;
}
