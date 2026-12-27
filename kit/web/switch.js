import { h, api, act, toast, toggle, live, plain, refresh, currentRoute, isRoute, hashQuery, onRouteCleanup } from './core.js';
import { icon, dot, flip, steps, inspectorHost, exitColor, policy, signal as bars } from './ferry.js';
import { openPicker } from './command.js';
import { color, seg, CATS } from './charts.js';
import { tone as toneOf, msText, splitRule, ruleLabel } from './parse.js';
import { routePill } from './route.js';
import { exclusive, setProxySwitch, onExternalWrite } from './ops.js';

export const REGION_NAME = { HK: '香港', TW: '台湾', MO: '澳门', JP: '日本', KR: '韩国', SG: '新加坡', US: '美国', CA: '加拿大', GB: '英国', DE: '德国', FR: '法国', NL: '荷兰' };
// 延迟的分档和节点页一样：150 / 450 ms 两个阈值；没测过不显示
const tone = (d) => { const t = toneOf(d); return t === 'idle' ? '' : '.' + t; };
export const signal = (d) => (d >= 0 ? h('small.signal' + tone(d), null, msText(d)) : null);
export const badge = (code) => /^[A-Z]{2}$/.test(code || '') && h('i.cc', { 'aria-hidden': 'true' }, code);

// 与命令、节点、首页共用写锁，整区不可用时保留强制切换确认。
export async function go(path, method, body, back = '还是要切过去吗？') {
  const request = async () => {
    try { return await api(method, path, body); } catch (e) {
      if (e.code === 'region_down' && confirm(e.message + '。' + back)) return api(method, path, { ...body, force: true });
      if (e.code === 'region_down') return null;
      throw e;
    }
  };
  return exclusive('kernel', request);
}

const TO = { exit: '跟随默认', auto: '自动选最快', direct: '直连', block: '拦截', node: '指定节点' };
const toName = (to, node) => TO[to] || REGION_NAME[to] || plain(node);

function picker(choices, cur, first, onpick, label, extra = [], cls = '') {
  const opts = [first, ['exit', '跟首页选的'], ...choices.map((c) => [c.key, c.label]), ['direct', '直连'], ...extra].filter(Boolean);
  if (cur !== undefined && !opts.some((o) => o[0] === cur)) opts.splice(1, 0, [cur, cur === 'node' ? '指定的节点' : toName(cur)]);
  return h('select' + (cls ? '.' + cls : ''), { 'aria-label': label, onchange: async (e) => {
    const s = e.currentTarget, old = cur;
    s.disabled = true;
    try { await onpick(s.value); } catch (err) { s.value = old; toast(err.message); } finally { s.disabled = false; }
  } }, opts.map(([k, t]) => h('option', { value: k, selected: k === cur }, t)));
}

function serviceRow(s, r, redraw, beforeMutate) {
  const rule = toName(s.to, s.node);
  const chain = s.to === 'direct' ? ['DIRECT'] : s.to === 'block' ? ['REJECT'] : [s.node || rule];
  return h('li' + (s.custom ? '.is-custom' : ''), null,
    h('i.mono', { 'aria-hidden': 'true', style: { '--c': color(s.category) } }, [...s.label][0]),
    h('.name', null,
      h('b', { title: s.label }, s.label),
      s.custom ? h('small.tag', null, '单独指定') : (s.unsure ? h('small', null, '可能不准') : null)),
    h('.where', { title: s.rule },
      routePill(chain, { region: s.region, via: false }),
      s.to !== 'direct' && s.to !== 'block' && signal(s.delay)),
    picker(r.choices, s.custom ? s.to : '', ['', s.custom ? '按规则走' : '按规则：' + rule], async (to) => {
      if (to === 'node') return;
      beforeMutate?.();
      await go('/api/routes/service', 'PUT', { service: s.key, to });
      await redraw();
    }, s.label + ' 走哪', [['block', '拦截']], 'ghost-sel' + (s.custom ? '.is-custom' : '')));
}

export function destinations(choices = []) {
  return [{ key: 'exit', name: '跟随默认' }, ...choices.map(c => ({ ...c, name: c.label })),
    { key: 'direct', name: '直连' }, { key: 'block', name: '拦截' }];
}

function portName(to) {
  return REGION_NAME[to] ? REGION_NAME[to] + '组' : TO[to] || plain(to);
}

// 分组只读策略意图。组内实际落地和延迟更新时不移动磁贴。
export function portsFor(r, cat, probe) {
  const ports = new Map();
  const port = to => {
    if (!ports.has(to)) ports.set(to, { to, items: [], sites: [] });
    return ports.get(to);
  };
  if (!cat) {
    for (const to of ['exit', 'US', 'direct', 'block']) {
      if (to !== 'US' || r.choices?.some(c => c.key === to)) port(to);
    }
    for (const rule of r.sites || []) port(rule.to).sites.push(rule);
  }
  for (const item of r.services || []) if (!cat || cat === item.category) port(item.to).items.push(item);
  if (probe) port(probe.to).ghost = probe;
  return [...ports.values()].sort((a, b) => b.items.length - a.items.length);
}

function sitesListView(sites, onMutate, beforeMutate) {
  return sites.length
    ? h('ul.routes.sites', null, sites.map((s) => {
      const chain = s.to === 'direct' ? ['DIRECT'] : s.to === 'block' ? ['REJECT'] : [s.target, s.node].filter(Boolean);
      return h('li', null,
        h('.name', null, h('b', { title: s.match }, s.match.replace(/^process:/, '程序 ')), h('small', null, /^process:/.test(s.match) ? '程序' : /\/\d+$/.test(s.match) ? 'IP 段' : '网站')),
        h('.where', null, routePill(chain, { region: s.region })),
        h('button.plain', {
          type: 'button',
          onclick: act(async () => {
            beforeMutate?.();
            await go('/api/routes/site', 'PUT', { match: s.match, to: '' });
            await onMutate(true);
          }),
        }, '去掉'));
    }))
    : h('p.quiet.small', null, '还没有自定义规则。上面的排查器查到哪个网站走错了，可以一键加到这里');
}

function createSitesCard(onMutate, beforeMutate, alive) {
  const input = h('input', { type: 'text', id: 'site', placeholder: 'example.com、1.2.3.0/24 或 chrome.exe', autocomplete: 'off', spellcheck: false, 'aria-label': '网址、IP 段或程序名' });
  const target = h('select', { 'aria-label': '走哪', disabled: true });
  const listWrap = h('div');
  let optsSig = '';
  let optionsReady = false;
  let validTargets = new Set();

  const syncChoices = (choices = []) => {
    const opts = [...choices.map((c) => [c.key, c.label]), ['exit', '跟首页选的'], ['direct', '直连'], ['block', '不让访问']];
    const sig = JSON.stringify(opts);
    if (sig === optsSig) return;
    const prev = target.value;
    optsSig = sig;
    validTargets = new Set(opts.map(([k]) => k));
    target.replaceChildren(...opts.map(([k, t]) => h('option', { value: k }, t)));
    if (prev && validTargets.has(prev)) target.value = prev;
    else if (opts.length) target.value = opts[0][0];
  };

  const addBtn = h('button.primary', {
    type: 'button', disabled: true,
    onclick: async () => {
      const matchVal = input.value;
      const to = target.value;
      if (!optionsReady || !to || !validTargets.has(to)) {
        toast('正在加载出口列表，请稍候');
        return;
      }
      addBtn.disabled = true;
      input.disabled = true;
      target.disabled = true;
      beforeMutate?.();
      try {
        if (await go('/api/routes/site', 'PUT', { match: matchVal, to })) {
          if (!alive()) return;
          if (input.value === matchVal) input.value = '';
          toast('已加上规则');
          await onMutate(true);
        }
      } catch (err) {
        toast(err?.message || '操作失败');
      } finally {
        if (alive()) {
          addBtn.disabled = false;
          input.disabled = false;
          target.disabled = false;
        }
      }
    },
  }, '添加规则');

  const card = h('section.card', null,
    h('header', null, h('h2', null, '自定义规则'), h('span.quiet.small', null, '网站连同子域名一起算；程序写成 chrome.exe')),
    h('.row.siteform', null, input, target, addBtn),
    listWrap);

  return {
    card,
    update(r) {
      syncChoices(r.choices || []);
      if (!optionsReady) {
        optionsReady = true;
        target.disabled = false;
        addBtn.disabled = false;
      }
      refresh(listWrap, [sitesListView(r.sites || [], onMutate, beforeMutate)]);
    },
  };
}

function traceView(e, rules) {
  const chain = e.chain || [];
  const end = chain.at(-1) || '';
  const hops = chain.slice(0, -1).map(plain);
  const [rtype, rval] = splitRule(e.rule || '');
  const breadcrumb = [
    h('span.trace-host', { title: e.host }, e.host),
    e.rule && h('span.rule-pill', { title: e.rule },
      h('span.rule-kind', null, ruleLabel(rtype)),
      rval && h('span.rule-val', null, rval)),
    ...hops.map((g) => h('span.trace-hop', null, g)),
  ].filter(Boolean);

  const pathNodes = [];
  breadcrumb.forEach((node, i) => {
    if (i > 0) pathNodes.push(h('span.trace-sep', { 'aria-hidden': 'true' }, '›'));
    pathNodes.push(node);
  });

  return h('.trace', null,
    h('.trace-hero', null,
      h('.trace-outcome', null,
        h('small', null, '预计落地'),
        h('.trace-pill-row', null,
          routePill([end], { region: e.region, via: false, large: true }),
          signal(e.delay))),
      h('button', { type: 'button', onclick: () => {
        rules();
        const box = document.getElementById('site');
        if (!box) return;
        box.value = e.host; box.scrollIntoView({ behavior: 'smooth', block: 'center' }); box.focus({ preventScroll: true });
      } }, '为该域名设分流')),
    h('.trace-path', null, ...pathNodes),
    h('p.small.quiet', null, h('b', null, e.service || '其他网站'), e.note ? '：' + e.note : '：按当前规则推算'));
}

const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

// 代理方式：设置页「常规」里用；首页有同样的快捷胶囊
export function advanced(v) {
  const set = (body) => setProxySwitch(body).catch((e) => toast(e.message));
  const MODES = [['rule', '规则'], ['global', '全局'], ['direct', '直连']];
  return h('section.card', null,
    h('header', null, h('h2', null, '代理方式')),
    setting('接管方式', 'TUN 全局：所有程序都算，推荐。系统代理：只有浏览器这类听话的程序走，和别的 VPN 冲突时用',
      seg([['tun', 'TUN 全局'], ...(v.can_system_proxy || v.way === 'system' ? [['system', '系统代理']] : [])], v.way, (way) => set({ way }), '接管方式')),
    setting('代理模式', '全局模式下所有网站都走同一个出口，分流不起作用', seg(MODES, v.mode, (mode) => set({ mode }), '代理模式')),
    setting('防 DNS 泄露', v.dns_guard === 'custom' ? 'config.yaml 里是自己改过的 DNS 写法，打开会换成套件的方案' : '域名都用境外 DNS 查。打开后校园网登录页这类内网网站会打不开',
      toggle(v.dns_guard === 'on', '防 DNS 泄露', (on) => setProxySwitch({ dns_guard: on }))),
    v.other_proxy && h('p.small.warn', null, '系统代理现在指着别的地址：' + v.other_proxy));
}

export function changesCard(list, redraw, title = '改动记录') {
  const items = Array.isArray(list) ? list : [];
  const hasActive = items.some((c) => !c.undone);
  const when = (t) => new Date(t).toLocaleString('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' });
  const scopeNote = '点击撤销会回退最近一次包含配置快照的修改（不含快照的日志记录如导入会自动跳过）';
  return h('section.card', null,
    h('header', null, h('h2', null, title), hasActive && h('button', { type: 'button', onclick: act(async () => { const r = await exclusive('kernel', () => api('POST', '/api/undo')); toast('已撤销：' + r.undone.what); await redraw(true); }) }, '撤销最近一次')),
    items.length > 0 && h('p.quiet.small', null, scopeNote),
    items.length ? h('ul.changes', null, items.slice(0, 12).map((c) => h('li', { class: c.undone ? 'undone' : '' }, h('time', null, when(c.at)), h('span', null, c.what), h('small', null, c.undone ? '已撤销' : c.by))))
      : h('p.quiet.small', null, '还没改过配置。以后网页、命令行和 Agent 的每次改动都记在这里，能一步步退回'));
}

export async function routes(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  const changesWrap = h('div'), board = h('.rt-board'), tools = h('.rt-tools');
  const wrap = h('.with-ins', null, board);
  let routesReqSeq = 0, changesReqSeq = 0, explainSeq = 0;
  let data, probe, panel, cat = '', all = false, view = 'ports';
  const invalidateRoutes = () => { ++routesReqSeq; };
  const sitesCtrl = createSitesCard(drawAll, invalidateRoutes, alive);
  const stash = h('div', { hidden: true }, sitesCtrl.card, changesWrap);
  const input = h('input', { type: 'text', placeholder: '输入域名或网址，查它走哪里', 'aria-label': '要排查的域名',
    autocomplete: 'off', spellcheck: false, onkeydown: e => {
      if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); run(input.value); }
    } });
  const msg = h('p.probe-msg', { role: 'status' });
  const top = h('header.rt-top', null, h('h1.page-title', null, '服务分流'),
    h('.probe', null,
      h('.field.lg', null, icon('search'), input, h('button.btn.primary', { onclick: () => run(input.value) }, '排查')),
      h('.probe-eg', null, ['claude.ai', 'github.com', 'youtube.com', 'bilibili.com'].map(host =>
        h('button.chip', { onclick: () => run(host) }, host))), msg));
  const ins = inspectorHost(wrap, () => {
    ++explainSeq;
    stash.append(sitesCtrl.card, changesWrap);
    panel = probe = null;
    msg.textContent = '';
    if (hashQuery().has('probe')) history.replaceState(null, '', '#/routes');
    render();
  });
  onRouteCleanup(() => ins.destroy());
  page.replaceChildren(top, tools, wrap, stash);

  function open(name) {
    if (panel === name && name !== 'probe') { ins.close(); return; }
    stash.append(sitesCtrl.card, changesWrap);
    if (name !== 'probe') {
      ++explainSeq;
      probe = null;
      msg.textContent = '';
      if (hashQuery().has('probe')) history.replaceState(null, '', '#/routes');
    }
    panel = name;
    if (name === 'rules') ins.show('自定义规则', [sitesCtrl.card]);
    if (name === 'history') ins.show('改动记录', [changesWrap]);
    if (name === 'probe') {
      const { host, chain, rule, service, delay, to, unsure } = probe;
      ins.show(host, [
        steps([['命中服务', service || '其他网站'], ['命中规则', rule || '—'], ['策略链路', chain.map(plain).join(' → ') || '—']], to),
        traceView(probe, () => open('rules')),
        h('p.note', null, (unsure ? '匹配存在不确定性。' : '') + '预计路径仅适用于新连接，已建立的连接仍可能走原出口。'),
        h('.ins-acts', null, h('a.btn', { href: '#/traffic?q=' + encodeURIComponent(host) }, icon('pulse'), '查看相关连接')),
      ]);
      msg.textContent = `${portName(to)} · 预计落地 ${plain(chain.at(-1)) || '—'}${delay > 0 ? ' · ' + msText(delay) : ''}`;
    }
    render();
  }

  async function run(raw) {
    const host = raw.trim();
    if (!host) { input.focus(); return; }
    const seq = ++explainSeq;
    input.value = host;
    try {
      const e = await api('GET', '/api/explain?host=' + encodeURIComponent(host));
      if (!alive() || seq !== explainSeq) return;
      const chain = e.chain || [];
      const matched = data?.services?.find(s => s.label === e.service);
      const code = policy(chain);
      const to = code === 'unknown' || code === e.service ? matched?.to || code : code;
      probe = { ...e, chain, to };
      view = 'ports';
      open('probe');
      board.querySelector('.port.hit')?.scrollIntoView?.({ block: 'nearest' });
    } catch (err) {
      if (!alive() || seq !== explainSeq) return;
      if (probe) ins.close(false);
      msg.textContent = err.message;
    }
  }

  async function move(s, to) {
    invalidateRoutes();
    const result = await go('/api/routes/service', 'PUT', { service: s.key, to });
    if (!result || !alive()) return;
    // 写锁释放时触发的读请求不能抢先重建磁贴，否则会中断迁移动画。
    invalidateRoutes();
    const after = result.services?.find(row => row.key === s.key);
    if (!after) { await drawAll(); throw new Error('请刷新列表核实分流状态'); }
    data = { ...data, services: data.services.map(row => row.key === s.key ? after : row) };
    await flip(board, '[data-flip]', render, s.key);
    if (!alive()) return;
    toast(s.label + (to ? ' → ' + portName(to) : ' 已恢复按规则走'), async () => {
      const latest = await api('GET', '/api/routes?all=1');
      const current = latest.services?.find(row => row.key === s.key);
      if (!alive() || !current || current.to !== after.to || current.custom !== after.custom)
        throw new Error('分流已变化，请在改动记录中核对');
      await go('/api/routes/service', 'PUT', { service: s.key, to: s.custom ? s.to : '' });
      if (alive()) await drawAll();
    });
    await drawAll();
  }

  function tile(s) {
    const land = plain(s.node) || '—';
    const button = h('button.tile', { 'data-flip': s.key, title: s.label + ' · ' + land + ' · ' + (s.rule || '—'),
      'aria-haspopup': 'dialog', onclick: () => openPicker({
        anchor: button, rt, title: s.label + ' 走哪里', subtitle: '只影响新连接',
        items: [{ key: '', name: '按规则走' }, ...destinations(data.choices)],
        current: s.custom ? s.to : '', onPick: (_, item) => move(s, item.key),
      }) }, h('span.mark', null, [...s.label][0]),
      h('span.tile-main', null, h('b.ell', null, s.label),
        h('small', null, h('span.ell', null, land), s.delay >= 0 && msText(s.delay))),
      s.custom && h('i.custom-mark', { title: '单独指定' }));
    return button;
  }

  function port({ to, items, sites, ghost }) {
    const first = items[0];
    return h('section.port' + (ghost ? '.hit' : ''), {
      'data-to': to, style: { '--c': exitColor(to), '--n': Math.max(1, items.length + Number(!!ghost)) } },
      h('.port-head', null, dot(to), h('h2', null, portName(to)), h('small', null, items.length),
        first && first.delay > 0 && h('span.port-land', null, bars(first.delay), h('span.ell', null, plain(first.node)))),
      h('.tiles', null, items.map(tile), ghost && h('.tile.ghost', null, h('span.mark', null, icon('search')),
        h('span.tile-main', null, h('b', null, ghost.host), h('small', null, '预计路径')))),
      !items.length && !ghost && h('p.port-empty', null, '还没有服务走这里'),
      sites.length > 0 && h('button.port-rules', { onclick: () => open('rules') }, '自定义规则 · ' + sites.map(s => s.match).join('、')));
  }

  function render() {
    if (!data) return;
    const cats = CATS.filter(([k]) => data.services.some(s => s.category === k));
    if (!cats.some(([k]) => k === cat)) cat = '';
    const rows = data.services.filter(s => !cat || cat === s.category);
    tools.replaceChildren(
      h('.rt-cats', null,
        seg([['used', '常用'], ['all', '全部']], all ? 'all' : 'used', k => { all = k === 'all'; return drawSvc(); }, '服务范围'),
        seg([['', '全部分类'], ...cats], cat, k => { cat = k; render(); }, '按分类筛')),
      h('.rt-acts', null, h('button.btn.sm', { onclick: () => open('rules') }, '自定义规则'),
        h('button.btn.sm', { onclick: () => open('history') }, icon('history'), '改动记录'),
        seg([['ports', '港区'], ['list', '列表']], view, k => { view = k; render(); }, '视图')));
    const note = { global: '现在是全局模式，下面的分流暂时不起作用', direct: '现在是直连模式，下面的分流暂时不起作用' }[data.mode];
    board.replaceChildren(
      h('.mode-note', { hidden: !note }, note, h('button.btn.sm', { onclick: act(() => setProxySwitch({ mode: 'rule' })) }, '切回规则模式')),
      h('.ports', { hidden: view !== 'ports' }, portsFor(data, cat, probe).map(port)),
      h('ul.face.routes.rt-list', { hidden: view !== 'list' }, rows.map(s => serviceRow(s, data, drawAll, invalidateRoutes))));
  }

  async function drawSvc() {
    const seq = ++routesReqSeq;
    try {
      const r = await api('GET', '/api/routes' + (all ? '?all=1' : ''));
      if (!alive() || seq !== routesReqSeq) return;
      data = r;
      render();
      sitesCtrl.update(r);
    } catch (err) { if (alive() && seq === routesReqSeq) throw err; }
  }
  async function drawChanges() {
    const seq = ++changesReqSeq;
    const c = await api('GET', '/api/changes');
    if (alive() && seq === changesReqSeq) refresh(changesWrap, [changesCard(c.changes, drawAll)]);
  }
  async function drawAll() {
    await Promise.all([drawSvc(), drawChanges()]);
    if (alive() && probe) await run(probe.host);
  }
  const show = query => query.has('probe') ? run(query.get('probe')) : ins.close(false);
  opts.registerSamePage?.(show);
  onRouteCleanup(onExternalWrite(alive, slot => {
    if (slot === 'kernel' || slot === 'switch') drawSvc().catch(err => { if (alive()) toast(err.message); });
  }));
  await drawAll();
  if (!alive()) return;
  await show(opts.query ?? hashQuery());
  live(6000, async () => {
    if (!board.contains(document.activeElement) && !document.querySelector('.group-picker')) await drawSvc();
  }, rt);
}
