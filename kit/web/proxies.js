import { h, api, act, toast, live, plain, refresh } from './core.js';
import { seg } from './charts.js';
import { tone, msText, regionCode, nodeTags } from './parse.js';

// 节点页和首页共用的小零件
export const cc = (code) => h('i.cc' + (code ? '' : '.none'), { 'aria-hidden': 'true' }, code || '··');
export const latency = (d) => h('span.lat.' + tone(d), null, h('i.led', { 'aria-hidden': 'true' }), msText(d));
export function groupKind(g) {
  if (g.type === 'select') return '手动选择';
  if (/故障|fallback/i.test(g.name)) return '故障转移';
  if (/负载|balance/i.test(g.name)) return '负载均衡';
  return '自动测速';
}
// 节点的延迟；成员是分组时后端已经换成它最后落到的那个节点
export const delayOf = (g) => (g.members.find((m) => m.name === g.now) || { delay: -1 }).delay;

export async function openPanel() {
  const w = window.open('', '_blank');
  const { url } = await api('GET', '/api/panel');
  if (w) { w.opener = null; w.location = url; } else location = url;
}

export async function testAll(after) {
  const r = await api('POST', '/api/test', {});
  toast(`测完了，${Object.keys(r.delays).length} 个节点能用`);
  await after?.();
}

const state = { q: '', sort: 'default', only: 'all', shut: new Set() };

function nodeCard(g, m, done) {
  const on = m.name === g.now, auto = g.type !== 'select';
  const code = regionCode(m.name, m.region);
  const tags = nodeTags(m.name, m.group);
  const pick = h('button.pick', {
    type: 'button', 'aria-pressed': String(on), disabled: auto && !on ? true : undefined, 'aria-disabled': auto ? 'true' : undefined,
    title: auto ? `「${plain(g.name)}」是自动分组，内核会自己挑最快的` : `让「${plain(g.name)}」走 ${plain(m.name)}`,
    onclick: act(async () => { if (auto || on) return; const r = await api('POST', '/api/groups/select', { group: g.name, name: m.name }); toast(`${plain(g.name)} → ${plain(m.name)}`); done(r); }),
  },
  cc(code),
  h('span.nm', null, h('b', null, plain(m.name)), tags.length ? h('small', null, tags.map((t) => h('em', null, t))) : h('small', null, code ? '节点' : '出口')),
  h('span.tail', null, on && h('i.ico.check', { 'aria-hidden': 'true' }), latency(m.delay)));
  const canPing = m.name !== 'DIRECT' && m.name !== 'REJECT';
  const ping = canPing && h('button.ping', {
    type: 'button', 'aria-label': '测速 ' + plain(m.name), title: m.group ? '测这个分组' : '单独测这个',
    onclick: act(async (e) => {
      e.stopPropagation();
      if (m.group) {
        const r = await api('POST', '/api/test', { group: m.name });
        toast(`${plain(m.name)}：${Object.keys(r.delays).length} 个能用`);
      } else {
        const r = await api('POST', '/api/test', { node: m.name });
        const d = r.delays[m.name];
        toast(d ? `${plain(m.name)}：${d} ms` : `${plain(m.name)} 测不通`);
      }
      done();
    }),
  }, h('i.ico.bolt', { 'aria-hidden': 'true' }));
  return h('.node' + (on ? '.on' : '') + (auto ? '.auto' : ''), null, pick, ping);
}

function visible(g) {
  const q = state.q.trim().toLowerCase();
  let list = g.members;
  if (q && !g.name.toLowerCase().includes(q)) list = list.filter((m) => m.name.toLowerCase().includes(q));
  if (state.only === 'ok') list = list.filter((m) => m.delay > 0);
  if (state.sort === 'delay') list = [...list].sort((a, b) => (a.delay > 0 ? a.delay : 1e9) - (b.delay > 0 ? b.delay : 1e9));
  return list;
}

function groupCard(g, list, done) {
  const shut = state.shut.has(g.name);
  const ok = g.members.filter((m) => m.delay > 0).length;
  const now = g.members.find((m) => m.name === g.now);
  return h('section.card.pgroup', null,
    h('.pg-head', null,
      h('button.pg-toggle', { type: 'button', 'aria-expanded': String(!shut), onclick: () => { if (state.shut.has(g.name)) state.shut.delete(g.name); else state.shut.add(g.name); done(); } },
        h('i.ico.chevron', { 'aria-hidden': 'true' }), h('b', null, plain(g.name)), h('span.kind' + (g.type === 'select' ? '' : '.auto'), null, groupKind(g))),
      h('.pg-meta', null,
        h('span.now-pill', { title: g.now }, cc(regionCode(g.now, now?.region)), h('span', null, plain(g.now)), now && latency(now.delay)),
        h('small.count', null, `可用 ${ok}/${g.members.length}`),
        h('button.mini', { type: 'button', onclick: act(async () => { const r = await api('POST', '/api/test', { group: g.name }); toast(`${plain(g.name)}：${Object.keys(r.delays).length} 个能用`); done(); }) },
          h('i.ico.bolt', { 'aria-hidden': 'true' }), '测速'))),
    !shut && (list.length ? h('.node-grid', null, list.map((m) => nodeCard(g, m, done))) : h('p.quiet.small', null, '没有符合条件的节点')));
}

export async function proxies(page) {
  let groups = [];
  const box = h('.sections'), stat = h('p.quiet.small.pstat');
  const draw = (r) => {
    if (r) groups = r.groups;
    const shown = groups.map((g) => [g, visible(g)]).filter(([g, l]) => l.length || !state.q);
    const nodes = new Map();
    for (const g of groups) for (const m of g.members) if (!m.group && m.name !== 'DIRECT' && m.name !== 'REJECT') nodes.set(m.name, m.delay);
    const alive = [...nodes.values()].filter((d) => d > 0).length;
    stat.textContent = `${groups.length} 个策略组 · ${nodes.size} 个节点 · ${alive} 个可用` + (state.q ? ` · 筛出 ${shown.length} 组` : '');
    refresh(box, shown.length ? shown.map(([g, l]) => groupCard(g, l, (x) => (x ? draw(x) : load()))) : [h('section.card', null, h('p.quiet', null, '没找到名字里带「' + state.q + '」的节点'))]);
  };
  const load = async () => draw(await api('GET', '/api/groups'));
  const search = h('input.search', { type: 'search', placeholder: '搜索节点或策略组', autocomplete: 'off', spellcheck: false, 'aria-label': '搜索节点', value: state.q,
    oninput: (e) => { state.q = e.currentTarget.value; draw(); } });
  const segs = h('.row.tool-segs');
  const drawSegs = () => segs.replaceChildren(
    seg([['default', '默认'], ['delay', '按延迟']], state.sort, (k) => { state.sort = k; drawSegs(); draw(); }, '排序'),
    seg([['all', '全部'], ['ok', '仅可用']], state.only, (k) => { state.only = k; drawSegs(); draw(); }, '筛选'));
  drawSegs();
  const bar = h('section.card.toolbar', null,
    h('.row.tool-main', null,
      h('label.searchbox', null, h('i.ico.search', { 'aria-hidden': 'true' }), search),
      h('button.primary', { type: 'button', onclick: act(() => testAll(load)) }, h('i.ico.bolt', { 'aria-hidden': 'true' }), '全部测速')),
    h('.row.spread.tool-sub', null, segs,
      h('.row', null,
        h('a.btn', { href: '#/import' }, h('i.ico.plus', { 'aria-hidden': 'true' }), '导入订阅'),
        h('button', { type: 'button', onclick: act(openPanel) }, '进阶面板 zashboard'))),
    stat);
  page.replaceChildren(bar, box);
  await load();
  live(10000, async () => { if (!box.contains(document.activeElement)) await load(); });
}
