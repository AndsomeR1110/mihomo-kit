import { h, api, act, toast, toggle, live, plain, refresh, currentRoute, isRoute, onRouteCleanup } from './core.js';
import { color, seg, CATS } from './charts.js';
import { tone as toneOf, msText, splitRule, ruleLabel } from './parse.js';
import { routePill } from './route.js';
import { exclusive, setProxySwitch, onExternalWrite } from './ops.js';

export const REGION_NAME = { HK: '香港', TW: '台湾', MO: '澳门', JP: '日本', KR: '韩国', SG: '新加坡', US: '美国', CA: '加拿大', GB: '英国', DE: '德国', FR: '法国', NL: '荷兰' };
// 延迟的分档和节点页一样：绿 < 150 ms，黄 < 450 ms，红是更慢或不通；没测过不显示
const tone = (d) => { const t = toneOf(d); return t === 'idle' ? '' : '.' + t; };
export const signal = (d) => (d >= 0 ? h('small.signal' + tone(d), null, msText(d)) : null);
export const badge = (code) => /^[A-Z]{2}$/.test(code || '') && h('i.cc', { 'aria-hidden': 'true' }, code);

// 换出口：整个国家都不通时问一句，不闷头切过去断网
export async function go(path, method, body, back = '还是要切过去吗？') {
  const request = async () => {
    try { return await api(method, path, body); } catch (e) {
      if (e.code === 'region_down' && confirm(e.message + '。' + back)) return api(method, path, { ...body, force: true });
      if (e.code === 'region_down') return null;
      throw e;
    }
  };
  return path === '/api/exit' ? exclusive('kernel', request) : request();
}

const TO = { exit: '跟首页选的', auto: '自动选最快', direct: '直连', block: '不让访问' };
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
    }, s.label + ' 走哪', [], 'ghost-sel' + (s.custom ? '.is-custom' : '')));
}

// 服务分流：常用 / 全部，再按分类筛
const view = { all: false, cat: '' };
export function servicesCard(r, onFilter, onMutate = onFilter, beforeMutate) {
  const cats = CATS.filter(([k]) => r.services.some((s) => s.category === k));
  if (view.cat && !cats.some(([k]) => k === view.cat)) view.cat = '';
  const list = r.services.filter((s) => !view.cat || s.category === view.cat);
  const note = { global: '现在是全局模式，下面的分流暂时不起作用', direct: '现在是直连模式，下面的分流暂时不起作用' }[r.mode];
  return h('section.card', null,
    h('header', null, h('h2', null, '服务分流'), h('span.quiet.small', null, `${list.length} 个服务 · ${r.services.filter((s) => s.custom).length} 个单独指定`)),
    h('.row.filters', null,
      seg([['used', '常用'], ['all', '全部']], view.all ? 'all' : 'used', async (k) => { view.all = k === 'all'; await onFilter(); }, '服务范围'),
      seg([['', '全部分类'], ...cats], view.cat, async (k) => { view.cat = k; await onFilter(); }, '按分类筛')),
    note && h('p.small.warn', null, note),
    list.length ? h('ul.routes', null, list.map((s) => serviceRow(s, r, onMutate, beforeMutate))) : h('p.quiet.small', null, '这个分类下还没有服务'));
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
            await api('PUT', '/api/routes/site', { match: s.match, to: '' });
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

// 域名去向排查：命中哪条规则、经过哪些分组、最后哪个节点
let lastHost = '';
function explainCard(alive = () => true) {
  const input = h('input', { type: 'text', placeholder: '输入域名，如 claude.ai、github.com', autocomplete: 'off', spellcheck: false, 'aria-label': '要排查的域名', value: lastHost });
  const out = h('.trace-out', { 'aria-live': 'polite' });
  let explainSeq = 0;
  const run = act(async () => {
    const host = input.value.trim();
    if (!host) { input.focus(); return; }
    const seq = ++explainSeq;
    const e = await api('GET', '/api/explain?host=' + encodeURIComponent(host));
    if (!alive() || seq !== explainSeq) return;
    lastHost = e.host;
    out.replaceChildren(traceView(e));
  });
  input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') { ev.preventDefault(); run(); } });
  const card = h('section.card.explain', null,
    h('header', null, h('h2', null, '域名去向排查'), h('span.quiet.small', null, '照着内核正在用的规则算，网站打不开时先查这里')),
    h('.row.siteform', null, input, h('button.primary', { type: 'button', onclick: run }, '排查')),
    h('.row.examples', null, h('span.quiet.small', null, '试试'), ['claude.ai', 'github.com', 'youtube.com', 'bilibili.com'].map((x) =>
      h('button.chip', { type: 'button', onclick: () => { input.value = x; run(); } }, x))),
    out);
  if (lastHost) queueMicrotask(() => { if (alive()) run(); });
  return card;
}

function traceView(e) {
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
        h('small', null, '最终出口'),
        h('.trace-pill-row', null,
          routePill([end], { region: e.region, via: false, large: true }),
          signal(e.delay))),
      h('button', { type: 'button', onclick: () => {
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
    h('header', null, h('h2', null, title), hasActive && h('button', { type: 'button', onclick: act(async () => { const r = await api('POST', '/api/undo'); toast('已撤销：' + r.undone.what); await redraw(true); }) }, '撤销最近一次')),
    items.length > 0 && h('p.quiet.small', null, scopeNote),
    items.length ? h('ul.changes', null, items.slice(0, 12).map((c) => h('li', { class: c.undone ? 'undone' : '' }, h('time', null, when(c.at)), h('span', null, c.what), h('small', null, c.undone ? '已撤销' : c.by))))
      : h('p.quiet.small', null, '还没改过配置。以后网页、命令行和 Agent 的每次改动都记在这里，能一步步退回'));
}

export async function routes(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  const top = h('div'), svc = h('div'), changesWrap = h('div');
  let routesReqSeq = 0;
  let changesReqSeq = 0;

  const invalidateRoutes = () => { ++routesReqSeq; };

  const loadRoutes = async () => {
    const seq = ++routesReqSeq;
    const isCurrent = () => alive() && seq === routesReqSeq;
    try {
      const r = await api('GET', '/api/routes' + (view.all ? '?all=1' : ''));
      return isCurrent() ? r : null;
    } catch (err) {
      if (isCurrent()) throw err;
      return null;
    }
  };

  const drawChanges = async () => {
    const seq = ++changesReqSeq;
    const c = await api('GET', '/api/changes');
    if (!alive() || seq !== changesReqSeq) return;
    refresh(changesWrap, [changesCard(c.changes, drawAll)]);
  };

  const drawSvc = async () => {
    const r = await loadRoutes();
    if (!alive() || !r) return null;
    refresh(svc, [servicesCard(r, drawSvc, drawAll, invalidateRoutes)]);
    sitesCtrl.update(r);
    return r;
  };

  const drawAll = async () => {
    await Promise.all([drawSvc(), drawChanges()]);
  };

  const sitesCtrl = createSitesCard(drawAll, invalidateRoutes, alive);
  top.append(explainCard(alive));
  if (!alive()) return;
  page.replaceChildren(top, svc, sitesCtrl.card, changesWrap);
  onRouteCleanup(onExternalWrite(alive, (slot) => {
    if (slot === 'kernel' || slot === 'switch') {
      drawSvc().catch((err) => { if (alive()) toast(err.message); });
    }
  }));
  await drawAll();
  if (!alive()) return;
  // 正在选下拉框、打字的时候不重画
  live(6000, async () => { if (!svc.contains(document.activeElement)) await drawSvc(); }, rt);
}
