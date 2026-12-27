import { h, api, act, toast, live, plain, refresh, currentRoute, isRoute, onRouteCleanup } from './core.js';
import { seg } from './charts.js';
import { tone, msText, signalBars, regionCode, nodeTags } from './parse.js';
import { writes, selectGroup, testNodes, onExternalWrite } from './ops.js';

// 节点页和首页共用的小零件
export const cc = (code) => h('i.cc' + (code ? '' : '.none'), { 'aria-hidden': 'true' }, code || '··');
export const latency = (d) => h('span.lat.' + tone(d), null,
  h('i.led.sig', { 'data-bars': String(signalBars(d)), 'aria-hidden': 'true' }),
  msText(d));

export function groupKind(g) {
  if (g.type === 'select') return '手动选择';
  if (/故障|fallback/i.test(g.name)) return '故障转移';
  if (/负载|balance/i.test(g.name)) return '负载均衡';
  return '自动测速';
}
// 节点的延迟；成员是分组时后端已经换成它最后落到的那个节点
export const delayOf = (g) => (g.members.find((m) => m.name === g.now) || { delay: -1 }).delay;

export async function openPanel() {
  const popup = window.open('', '_blank');
  if (popup) popup.opener = null;
  try {
    const { url } = await api('GET', '/api/panel');
    if (typeof url !== 'string' || !url) throw new Error('没有可用的进阶面板地址');
    const link = (popup?.document || document).createElement('a');
    link.href = url;
    link.rel = 'noopener noreferrer';
    link.click();
  } catch (e) {
    popup?.close();
    throw e;
  }
}

export async function testAll(after) {
  const r = await testNodes();
  toast(`测完了，${Object.keys(r.delays).length} 个节点能用`);
  await after?.();
}

const state = { q: '', sort: 'delay', active: '', only: 'all', shut: new Set() };

function nodeCard(g, m, mutate) {
  const on = m.name === g.now, auto = g.type !== 'select';
  const code = regionCode(m.name, m.region);
  const tags = nodeTags(m.name, m.group);
  const pick = h('button.pick', {
    type: 'button', 'aria-pressed': String(on), disabled: auto && !on ? true : undefined, 'aria-disabled': auto ? 'true' : undefined,
    title: auto ? `「${plain(g.name)}」是自动分组，内核会自己挑最快的` : `让「${plain(g.name)}」走 ${plain(m.name)}`,
    onclick: act(async () => {
      if (auto || on) return;
      await mutate(async () => {
        await selectGroup(g.name, m.name);
        toast(`${plain(g.name)} → ${plain(m.name)}`);
      });
    }),
  },
  cc(code),
  h('span.nm', null, h('b', null, plain(m.name)), tags.length ? h('small', null, tags.map((t) => h('em', null, t))) : h('small', null, code ? '节点' : '出口')),
  h('span.tail', null, on && h('i.ico.check', { 'aria-hidden': 'true' }), latency(m.delay)));
  const canPing = m.name !== 'DIRECT' && m.name !== 'REJECT';
  const ping = canPing && h('button.ping.node-ping', {
    type: 'button', 'aria-label': '测速 ' + plain(m.name), title: m.group ? '测这个分组' : '单独测这个',
    onclick: act(async (e) => {
      e.stopPropagation();
      await mutate(async () => {
        if (m.group) {
          const r = await testNodes({ group: m.name });
          toast(`${plain(m.name)}：${Object.keys(r.delays).length} 个能用`);
        } else {
          const r = await testNodes({ node: m.name });
          const d = r.delays[m.name];
          toast(d ? `${plain(m.name)}：${d} ms` : `${plain(m.name)} 测不通`);
        }
      });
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

export function delayBand(d) {
  return d == null || d < 0 ? '未测' : d === 0 ? '超时' : d < 80 ? '近 · <80 ms' : d <= 200 ? '可用 · 80–200 ms' : '远 · >200 ms';
}
function matrix(g, list, mutate) {
  const grid = items => h('.node-grid', null, items.map(m => nodeCard(g, m, mutate)));
  if (state.sort === 'default') return grid(list);
  const bands = new Map();
  for (const m of list) {
    const band = delayBand(m.delay);
    if (!bands.has(band)) bands.set(band, []);
    bands.get(band).push(m);
  }
  return [...bands].map(([band, items]) => {
    const fold = band === '超时';
    return h(fold ? 'details.delay-band' : 'section.delay-band', null,
      h(fold ? 'summary' : 'h3', null, band, h('small', null, ' · ' + items.length)), grid(items));
  });
}

function groupCard(g, list, mutate, onToggle) {
  const shut = state.shut.has(g.name);
  const ok = g.members.filter((m) => m.delay > 0).length;
  const total = g.members.length;
  const ratio = total > 0 ? Math.round((ok / total) * 100) : 0;
  const availTone = ok === 0 ? 'bad' : ok < total ? 'warn' : 'good';
  const now = g.members.find((m) => m.name === g.now);
  return h('section.card.pgroup', null,
    h('.pg-head.pg-sticky', null,
      h('button.pg-toggle', { type: 'button', 'aria-expanded': String(!shut), onclick: () => { if (state.shut.has(g.name)) state.shut.delete(g.name); else state.shut.add(g.name); onToggle(); } },
        h('i.ico.chevron', { 'aria-hidden': 'true' }), h('b', null, plain(g.name)), h('span.kind' + (g.type === 'select' ? '' : '.auto'), null, groupKind(g))),
      h('.pg-meta', null,
        h('span.now-pill', { title: g.now }, cc(regionCode(g.now, now?.region)), h('span', null, plain(g.now)), now && latency(now.delay)),
        h('span.avail-meter', { title: `可用 ${ok}/${total}`, 'aria-label': `可用 ${ok}/${total}` },
          h('span.avail-track', null, h('i.' + availTone, { style: { width: ratio + '%' } })),
          h('small.count', null, `${ok}/${total}`)),
        h('button.mini', {
          type: 'button',
          onclick: act(() => mutate(async () => {
            const r = await testNodes({ group: g.name });
            toast(`${plain(g.name)}：${Object.keys(r.delays).length} 个能用`);
          })),
        },
        h('i.ico.bolt', { 'aria-hidden': 'true' }), '测速'))),
    !shut && (list.length ? matrix(g, list, mutate) : h('p.quiet.small', null, '没有符合条件的节点')));
}

export async function proxies(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  let groups = [];
  let readSeq = 0;
  let mutatingCount = 0;
  let mutGen = 0;
  const index = h('aside.group-index', { 'aria-label': '策略组' });
  const box = h('.sections'), stat = h('p.quiet.small.pstat');
  const mutate = async (fn) => {
    if (!alive()) return;
    mutatingCount++;
    mutGen++;
    readSeq++;
    try {
      await fn();
    } finally {
      if (--mutatingCount === 0 && alive()) {
        await load().catch((err) => { if (alive()) toast(err.message); });
      }
    }
  };
  const draw = (r) => {
    if (!alive()) return;
    if (r) groups = r.groups || [];
    const q = state.q.trim();
    const shown = groups.map((g) => [g, visible(g)]).filter(([g, l]) => l.length || !q);
    const nodes = new Map();
    for (const g of groups) for (const m of g.members) if (!m.group && m.name !== 'DIRECT' && m.name !== 'REJECT') nodes.set(m.name, m.delay);
    const aliveCount = [...nodes.values()].filter((d) => d > 0).length;
    stat.textContent = `${groups.length} 个策略组 · ${nodes.size} 个节点 · ${aliveCount} 个可用` + (q ? ` · 筛出 ${shown.length} 组` : '');
    const current = shown.find(([g]) => g.name === state.active) || shown[0];
    const links = shown.map(([g]) => {
      const count = g.members.filter(m => m.delay > 0).length;
      return h('button.index-item', { 'aria-pressed': String(g === current[0]),
        onclick: () => { state.active = g.name; draw(); } },
        h('span.row.spread', null, h('b.ell', null, plain(g.name)), h('small', null, count + '/' + g.members.length)),
        h('span.avail-track', null, h('i.good', { style: { width: count * 100 / (g.members.length || 1) + '%' } })),
        h('small.ell', { title: g.now }, plain(g.now), ' · ', msText(delayOf(g))));
    });
    if (links.length !== index.children.length || links.some((el, i) => !el.isEqualNode(index.children[i]))) index.replaceChildren(...links);
    let cards;
    if (!groups.length) {
      cards = [h('section.card.stack', null,
        h('p.quiet', null, '当前暂无策略组，请先导入订阅或添加节点'),
        h('.row', null, h('a.btn.primary', { href: '#/import' }, '去导入订阅')))];
    } else if (!shown.length) {
      cards = [h('section.card', null, h('p.quiet', null,
        q ? `未找到匹配「${q}」的节点或策略组`
          : state.only === 'ok' ? '当前没有可用节点，可先点击「全部测速」或切换为「全部」'
            : '当前策略组暂无节点'))];
    } else {
      cards = [groupCard(current[0], current[1], mutate, () => draw())];
    }
    refresh(box, cards);
  };
  const load = async () => {
    if (!alive() || mutatingCount > 0) return;
    const seq = ++readSeq, startMutGen = mutGen;
    const isCurrent = () => alive() && seq === readSeq && startMutGen === mutGen && mutatingCount === 0;
    try {
      const r = await api('GET', '/api/groups');
      if (isCurrent() && (!groups.length || !writes.kernel)) draw(r);
    } catch (err) {
      if (isCurrent()) throw err;
    }
  };
  const search = h('input.search', { type: 'search', placeholder: '搜索节点或策略组', autocomplete: 'off', spellcheck: false, 'aria-label': '搜索节点', value: state.q,
    oninput: (e) => { state.q = e.currentTarget.value; draw(); } });
  const segs = h('.row.tool-segs');
  const drawSegs = () => segs.replaceChildren(
    seg([['delay', '延迟分带'], ['default', '原序']], state.sort, (k) => { state.sort = k; drawSegs(); draw(); }, '排序'),
    seg([['all', '全部'], ['ok', '仅可用']], state.only, (k) => { state.only = k; drawSegs(); draw(); }, '筛选'));
  drawSegs();
  const bar = h('section.card.toolbar', null,
    h('.row.tool-main', null,
      h('label.searchbox', null, h('i.ico.search', { 'aria-hidden': 'true' }), search),
      h('button.primary', {
        type: 'button',
        onclick: act(() => mutate(testAll)),
      }, h('i.ico.bolt', { 'aria-hidden': 'true' }), '全部测速')),
    h('.row.spread.tool-sub', null, segs,
      h('.row', null,
        h('a.btn', { href: '#/import?tab=add' }, h('i.ico.plus', { 'aria-hidden': 'true' }), '导入订阅'))),
    stat);
  if (!alive()) return;
  page.replaceChildren(h('h1.page-title', null, '节点'), bar, h('.node-workbench', null, index, box));
  onRouteCleanup(onExternalWrite(alive, (slot) => {
    if (slot === 'kernel' || slot === 'subscription') {
      load().catch((err) => { if (alive()) toast(err.message); });
    }
  }));
  await load();
  if (!alive()) return;
  live(10000, async () => { if (!box.contains(document.activeElement)) await load(); }, rt);
}
