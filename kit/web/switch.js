import { h, api, act, toast, toggle, live, plain } from './core.js';
import { seg } from './charts.js';

export const REGION_NAME = { HK: '香港', TW: '台湾', MO: '澳门', JP: '日本', KR: '韩国', SG: '新加坡', US: '美国', CA: '加拿大', GB: '英国', DE: '德国', FR: '法国', NL: '荷兰' };
const ms = (d) => d > 0 ? d + ' ms' : d === 0 ? '不通' : '';
const badge = (code) => /^[A-Z]{2}$/.test(code || '') && h('i.cc', { 'aria-hidden': 'true' }, code);

// 换出口：整个国家都不通时问一句，不闷头切过去断网
async function go(path, method, body, back = '还是要切过去吗？') {
  try { return await api(method, path, body); } catch (e) {
    if (e.code === 'region_down' && confirm(e.message + '。' + back)) return api(method, path, { ...body, force: true });
    if (e.code === 'region_down') return null;
    throw e;
  }
}

// 首页最上面那块：开关、现在从哪出去、一排国家
export function switchCard(v, redraw) {
  const x = v.exit, way = v.way === 'system' ? '系统代理' : '全局接管';
  const turn = h('label.power', null, h('span', null, v.on ? '已开' : '已关'),
    toggle(v.on, '代理开关', async (on) => { await api('POST', '/api/switch', { on }); await redraw(); }, { class: 'switch big' }));
  if (!v.running || !x) {
    return h('section.line-card.off', null,
      h('.now', null, h('div', null, h('small', null, v.running ? '读不到出口' : '内核没在运行'), h('b', null, v.running ? '分组写法认不出来' : '直连')), turn),
      h('ol.stops', null, h('li', null, h('span', null, '本机')), h('li', null, h('span', null, '不经过代理'))));
  }
  const mode = { global: '全局模式', direct: '直连模式' }[v.mode];
  const chain = v.on ? x.chain : [];
  const tail = v.on ? [ms(x.delay) || '没测过延迟', mode || way].join('，') : '流量不经过代理，下面选好的国家打开后生效';
  return h('section.line-card' + (v.on ? '' : '.off'), null,
    h('.now', null, h('div', null, h('small', null, v.on ? '现在从这里出去' : '代理关着'), h('b', null, v.on ? plain(x.node) : '直连'), h('small', null, tail)), turn),
    h('ol.stops', null, v.on ? ['本机', ...chain.slice(0, -1).map(plain), plain(x.node)].map((s) => h('li', null, h('span', { title: s }, s)))
      : [h('li', null, h('span', null, '本机')), h('li', null, h('span', null, '不经过代理'))]),
    v.choices.length > 0 && h('.places', { role: 'group', 'aria-label': '从哪个国家或地区出去' }, v.choices.map((c) => h('button', {
      type: 'button', 'aria-pressed': String(c.now), title: `${c.nodes} 个节点`,
      onclick: act(async (e) => { e.currentTarget.classList.add('busy'); if (await go('/api/exit', 'POST', { to: c.key })) toast('已切到' + c.label); await redraw(); }),
    }, badge(c.key), h('span', null, c.label), h('small', null, ms(c.delay) || c.nodes + ' 个')))));
}

const TO = { exit: '跟首页选的', auto: '自动选最快', direct: '直连', block: '不让访问' };
const toName = (to, node) => TO[to] || REGION_NAME[to] || plain(node);

function picker(choices, cur, first, onpick, label, extra = []) {
  const opts = [first, ['exit', '跟首页选的'], ...choices.map((c) => [c.key, c.label]), ['direct', '直连'], ...extra].filter(Boolean);
  if (cur !== undefined && !opts.some((o) => o[0] === cur)) opts.splice(1, 0, [cur, cur === 'node' ? '指定的节点' : toName(cur)]);
  return h('select', { 'aria-label': label, onchange: async (e) => {
    const s = e.currentTarget, old = cur;
    s.disabled = true;
    try { await onpick(s.value); } catch (err) { s.value = old; toast(err.message); } finally { s.disabled = false; }
  } }, opts.map(([k, t]) => h('option', { value: k, selected: k === cur }, t)));
}

function serviceRow(s, r, redraw) {
  const rule = toName(s.to, s.node);
  const where = s.to === 'direct' ? '直连' : s.to === 'block' ? '不让访问' : plain(s.node);
  return h('li', null,
    h('.name', null, h('b', { title: s.label }, s.label), h('small', null, s.custom ? '单独指定' : s.unsure ? '按规则，可能不准' : '按规则')),
    h('.where', { title: s.rule }, badge(s.region), h('span', null, where), s.delay >= 0 && s.to !== 'direct' && h('small', { class: s.delay === 0 ? 'bad' : '' }, ms(s.delay))),
    picker(r.choices, s.custom ? s.to : '', ['', s.custom ? '按规则走' : '按规则：' + rule], async (to) => {
      if (to === 'node') return;
      await go('/api/routes/service', 'PUT', { service: s.key, to }); await redraw();
    }, s.label + ' 走哪'));
}

export function servicesCard(r, redraw, { limit, more } = {}) {
  const list = limit ? [...r.services].sort((a, b) => b.custom - a.custom).slice(0, limit) : r.services;
  const note = { global: '现在是全局模式，下面的分流暂时不起作用', direct: '现在是直连模式，下面的分流暂时不起作用' }[r.mode];
  return h('section.card', null,
    h('header', null, h('h2', null, '哪个服务走哪'), more),
    note && h('p.small.warn', { style: { 'margin-bottom': '10px' } }, note),
    h('ul.routes', null, list.map((s) => serviceRow(s, r, redraw))));
}

function sitesCard(r, redraw) {
  const input = h('input', { type: 'text', id: 'site', placeholder: 'example.com 或 chrome.exe', autocomplete: 'off', spellcheck: false });
  const answer = h('p.small', { hidden: true });
  const target = h('select', { 'aria-label': '走哪' }, [...r.choices.map((c) => [c.key, c.label]), ['exit', '跟首页选的'], ['direct', '直连'], ['block', '不让访问']].map(([k, t]) => h('option', { value: k }, t)));
  const ask = act(async () => {
    const e = await api('GET', '/api/explain?host=' + encodeURIComponent(input.value));
    answer.hidden = false;
    answer.replaceChildren(h('b', null, e.host), '（' + e.service + '）从 ', h('b', null, plain(e.chain.at(-1))), ' 出去', e.chain.length > 1 ? '，经过 ' + e.chain.slice(0, -1).map(plain).join('、') : '', e.note ? '。' + e.note : '');
  });
  return h('section.card', null,
    h('header', null, h('h2', null, '指定网站或程序')),
    h('.row.siteform', null, input, h('button', { onclick: ask }, '查它现在走哪'), target,
      h('button.primary', { onclick: act(async () => { if (await go('/api/routes/site', 'PUT', { match: input.value, to: target.value })) { input.value = ''; await redraw(true); } }) }, '指定')),
    answer,
    r.sites.length ? h('ul.routes', { style: { 'margin-top': '14px' } }, r.sites.map((s) => h('li', null,
      h('.name', null, h('b', { title: s.match }, s.match.replace(/^process:/, '程序 '))),
      h('.where', null, badge(s.region), h('span', null, toName(s.to, s.target)), s.region && h('small', null, plain(s.node))),
      h('button.plain', { onclick: act(async () => { await api('PUT', '/api/routes/site', { match: s.match, to: '' }); await redraw(true); }) }, '去掉'))))
      : h('p.quiet.small', { style: { 'margin-top': '12px' } }, '还没有单独指定的。网址会连同它的子域名一起算'));
}

const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

function advanced(v, redraw) {
  const set = (body) => act(async () => { await api('POST', '/api/switch', body); await redraw(true); });
  const MODES = [['rule', '按规则'], ['global', '全局'], ['direct', '直连']];
  return h('section.card', null,
    h('header', null, h('h2', null, '进阶')),
    setting('打开代理用哪种办法', '全局接管：所有程序都算，推荐。系统代理：只有浏览器这类听话的程序走，和别的 VPN 冲突时用',
      seg([['tun', '全局接管'], ...(v.can_system_proxy || v.way === 'system' ? [['system', '系统代理']] : [])], v.way, (way) => set({ way })({ currentTarget: {} }), '接管办法')),
    setting('代理模式', '全局模式下所有网站都走同一个出口，分流不起作用', seg(MODES, v.mode, (mode) => set({ mode })({ currentTarget: {} }), '代理模式')),
    setting('防 DNS 泄露', v.dns_guard === 'custom' ? 'config.yaml 里是自己改过的 DNS 写法，打开会换成套件的方案' : '域名都用境外 DNS 查。打开后校园网登录页这类内网网站会打不开',
      toggle(v.dns_guard === 'on', '防 DNS 泄露', async (on) => { await api('POST', '/api/switch', { dns_guard: on }); await redraw(true); })),
    v.other_proxy && h('p.small.warn', { style: { 'margin-top': '12px' } }, '系统代理现在指着别的地址：' + v.other_proxy));
}

const openGroups = new Set();
function groupsCard(list, redraw) {
  return h('section.card', null,
    h('header', null, h('h2', null, '每个分组选哪个节点'), h('button', { onclick: act(async () => { const r = await api('POST', '/api/test', {}); toast(`测完了，${Object.keys(r.delays).length} 个能用`); await redraw(true); }) }, '全部测速')),
    list.map((g) => h('details.group', { open: openGroups.has(g.name), ontoggle: (e) => { if (e.currentTarget.open) openGroups.add(g.name); else openGroups.delete(g.name); } },
      h('summary', null, h('b', null, plain(g.name)), h('span.quiet', null, plain(g.now) + (g.type === 'auto' ? '（自动）' : ''))),
      h('.nodes', null, g.members.map((m) => h('button', { type: 'button', disabled: g.type === 'auto', 'aria-pressed': String(m.name === g.now),
        onclick: act(async () => { await api('POST', '/api/groups/select', { group: g.name, name: m.name }); await redraw(true); }) },
      h('span', null, plain(m.name)), h('small', { class: m.delay === 0 ? 'bad' : '' }, ms(m.delay))))))));
}

function changesCard(list, redraw) {
  const last = list.find((c) => !c.undone);
  const when = (t) => new Date(t).toLocaleString('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' });
  return h('section.card', null,
    h('header', null, h('h2', null, '改过什么'), last && h('button', { onclick: act(async () => { const r = await api('POST', '/api/undo'); toast('已撤销：' + r.undone.what); await redraw(true); }) }, '撤销最近一次')),
    list.length ? h('ul.changes', null, list.slice(0, 12).map((c) => h('li', { class: c.undone ? 'undone' : '' }, h('time', null, when(c.at)), h('span', null, c.what), h('small', null, c.undone ? '已撤销' : c.by))))
      : h('p.quiet.small', null, '还没改过配置。以后网页、命令行和 Agent 的每次改动都记在这里，能一步步退回'));
}

export async function routes(page) {
  let all = false;
  const top = h('.stack', { style: { gap: '18px' } }), rest = h('.stack', { style: { gap: '18px' } });
  const drawTop = async () => {
    const r = await api('GET', '/api/routes' + (all ? '?all=1' : ''));
    const more = h('button.plain', { onclick: act(async () => { all = !all; await drawTop(); }) }, all ? '只看用过的' : '显示全部服务');
    top.replaceChildren(servicesCard(r, drawTop, { more }));
    return r;
  };
  const draw = async () => {
    const [r, v, g, c] = await Promise.all([drawTop(), api('GET', '/api/switch'), api('GET', '/api/groups'), api('GET', '/api/changes')]);
    rest.replaceChildren(sitesCard(r, draw), advanced(v, draw), groupsCard(g.groups, draw), changesCard(c.changes, draw));
  };
  page.replaceChildren(top, rest);
  await draw();
  // 正在选下拉框、打字的时候不重画
  live(6000, async () => { if (!top.contains(document.activeElement)) await drawTop(); });
}
