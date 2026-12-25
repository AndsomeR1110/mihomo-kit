import { h, api, live, act, bytes, plain, refresh } from './core.js';
import { amount, bars, categoryBar, color, columns, hideTip, moments, percent, quotaCard, seg, tile } from './charts.js';

const RANGES = [['today', '今天'], ['yesterday', '昨天'], ['7d', '近 7 天'], ['30d', '近 30 天'], ['month', '本月']];
const VIAS = [['proxy', '走代理'], ['direct', '直连'], ['all', '全部']];
const state = { range: 'today', via: 'proxy', table: false };
const dayName = (d) => { const [, m, x] = d.split('-').map(Number); return `${m} 月 ${x} 日`; };

export function liveStrip(l) {
  return h('section.card', null, h('header', null, h('h2', null, '现在'), h('span.quiet.small', null, l.running ? `${l.connections} 条连接` : '')),
    l.running
      ? [h('.tiles', null, tile('下载', amount(l.down, '/秒'), { icon: 'down' }), tile('上传', amount(l.up, '/秒'), { icon: 'up' })),
        l.items.length > 0 && h('ul.flows', null, l.items.slice(0, 4).map((i) => h('li', null,
          h('i.dot', { style: { '--c': color(i.category) } }),
          h('.name', null, h('b', null, i.label), h('small', null, [i.app, plain(i.node)].filter(Boolean).join(' · '))),
          h('span.num', null, bytes(i.up + i.down) + '/秒'))))]
      : h('p.quiet', null, '代理没在运行，或刚启动还没量到'));
}

export async function traffic(page) {
  const quotaBox = h('.cols'), liveBox = h('div'), box = h('.sections');
  const pick = (k) => (v) => { state[k] = v; hideTip(); draw(); };
  const drawQuota = async (path = 'GET') => {
    const q = await (path === 'POST' ? api('POST', '/api/quota/refresh') : api('GET', '/api/quota'));
    refresh(quotaBox, q.subscriptions.map((s) => quotaCard(s, act(() => drawQuota('POST')))));
    quotaBox.hidden = !q.subscriptions.length;
  };
  const drawLive = async () => refresh(liveBox, [liveStrip(await api('GET', '/api/live'))]);

  const draw = async () => {
    const q = `?range=${state.range}&via=${state.via}`;
    const r = await api('GET', '/api/usage' + q);
    const single = r.from === r.to;
    const tl = single ? await api('GET', '/api/usage/timeline' + q) : null;
    const custom = !RANGES.some((x) => x[0] === state.range);
    const word = { proxy: '走代理', direct: '直连', all: '一共' }[state.via];
    const filters = h('.row.spread', null,
      h('.row', null, seg(RANGES, state.range, pick('range'), '时间'), custom && h('b', null, dayName(r.from))),
      seg(VIAS, state.via, pick('via'), '走法'));
    if (!r.bytes) {
      refresh(box, [filters, h('section.card', null, h('p.quiet', null, '这段时间没有记录。助手装好后才开始记，之前的流量看不到。'))]);
      return;
    }
    const other = state.via === 'proxy' ? `直连 ${bytes(r.direct)}，不耗套餐` : state.via === 'direct' ? `走代理 ${bytes(r.proxy)}` : `走代理 ${bytes(r.proxy)}，直连 ${bytes(r.direct)}`;
    refresh(box, [filters,
      h('section.card', null,
        h('header', null, h('h2', null, '流量去向'), h('button.plain', { onclick: () => { state.table = !state.table; draw(); } }, state.table ? '看图' : '看表格')),
        h('p.total', null, h('small', null, word), h('b.figure', null, amount(r.bytes))),
        h('p.quiet.small', null, other, r.untracked > r.bytes * 0.02 && `；另有 ${bytes(r.untracked)} 是一闪而过的短连接，分不清去向`),
        categoryBar(r.categories),
        state.table ? usageTable(r.services) : bars(r.services, { sub: (i) => (i.sites || []).join('、') })),
      h('section.card', null, h('header', null, h('h2', null, single ? '每小时' : '每天'), h('span.quiet.small', null, single ? '点一根柱子看那一小时' : '点一根柱子看那一天')),
        single
          ? columns(r.hours, { label: (k) => `${k}:00 到 ${k}:59`, tick: (k, i) => i % 3 ? '' : Number(k) + ' 点', onpick: (k) => document.getElementById('h' + Number(k))?.scrollIntoView({ behavior: 'smooth', block: 'center' }) })
          : columns(r.days, { label: dayName, tick: (k, i, n) => i % Math.ceil(n / 8) ? '' : k.slice(5).replace('-', '/').replace(/^0/, ''), onpick: pick('range') })),
      tl?.hours.length > 0 && h('section.card', null, h('header', null, h('h2', null, '几点干了什么')), moments(tl.hours)),
      h('.cols', null,
        h('section.card', null, h('header', null, h('h2', null, '哪个应用用的')), bars(r.apps, { neutral: true, tight: true, limit: 8 })),
        h('section.card', null, h('header', null, h('h2', null, '从哪里出去')), bars(r.exits.map((e) => ({ ...e, label: plain(e.label) })), { neutral: true, tight: true, limit: 8 })))]);
  };
  page.replaceChildren(quotaBox, liveBox, box);
  await Promise.all([drawQuota(), drawLive(), draw()]);
  live(2000, drawLive);
  live(15000, () => drawQuota());
  live(20000, async () => { if (state.range === 'today' && !document.querySelector('.tip:not([hidden])')) await draw(); });
}

function usageTable(list) {
  return h('.scroll', null, h('table', null,
    h('thead', null, h('tr', null, ['去向', '分类', '主要网站'].map((t) => h('th', null, t)), ['占比', '下载', '上传', '合计'].map((t) => h('th.num', null, t)))),
    h('tbody', null, list.map((i) => h('tr', null, h('td', null, i.label), h('td', null, i.category_label || ''), h('td', null, (i.sites || []).join('、')),
      h('td.num', null, percent(i.share)), h('td.num', null, bytes(i.down)), h('td.num', null, bytes(i.up)), h('td.num', null, bytes(i.bytes)))))));
}
