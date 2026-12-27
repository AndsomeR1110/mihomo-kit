import { h, svg, api, live, act, toast, bytes, plain, refresh, copyText, hashQuery, currentRoute, isRoute, nextSub, isSub, onSubCleanup } from './core.js';
import { amount, bars, categoryBar, color, columns, hideTip, moments, percent, quotaCard, seg, tile } from './charts.js';
import { logLine, splitRule, ruleLabel } from './parse.js';
import { routePill } from './route.js';
import { destinations, go, REGION_NAME } from './switch.js';
import { openPicker } from './command.js';
import { icon, exitColor, policy, reconcile, inspectorHost, steps } from './ferry.js';
import { writes, closeConnection, closeAllConnections, onExternalWrite } from './ops.js';

const TABS = [['connections', '实时连接'], ['usage', '流量分析'], ['logs', '实时日志']];
const RANGES = [['today', '今天'], ['yesterday', '昨天'], ['7d', '近 7 天'], ['30d', '近 30 天'], ['month', '本月']];
const VIAS = [['proxy', '走代理'], ['direct', '直连'], ['all', '全部']];
const LOG_SOURCES = [['kernel', '内核日志'], ['helper', '助手日志']];
const LOG_LINES = [['80', '80 行'], ['200', '200 行'], ['500', '500 行']];
const LOG_LEVELS = [['', '全部'], ['INFO', 'INFO'], ['WARN', 'WARN'], ['ERROR', 'ERROR']];

const state = {
  tab: 'connections',
  range: 'today',
  via: 'proxy',
  table: false,
  connQuery: '',
  connPaused: false,
  logOf: 'kernel',
  logLines: '80',
  logGrep: '',
  logLevel: '',
  logAuto: true,
};

const dayName = (d) => { const [, m, x] = d.split('-').map(Number); return `${m} 月 ${x} 日`; };

function tabErrorCard(title, err, onRetry) {
  return h('section.card.stack', null,
    h('h2', null, title),
    h('p.quiet', null, err?.message || '请稍后重试'),
    h('.row', null, h('button.primary', { type: 'button', onclick: onRetry }, '重试')));
}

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

function usageTable(list) {
  return h('.scroll', null, h('table', null,
    h('thead', null, h('tr', null, ['去向', '分类', '主要网站'].map((t) => h('th', null, t)), ['占比', '下载', '上传', '合计'].map((t) => h('th.num', null, t)))),
    h('tbody', null, list.map((i) => h('tr', null, h('td', null, i.label), h('td', null, i.category_label || ''), h('td', null, (i.sites || []).join('、')),
      h('td.num', null, percent(i.share)), h('td.num', null, bytes(i.down)), h('td.num', null, bytes(i.up)), h('td.num', null, bytes(i.bytes)))))));
}

async function mountUsage(body, ctx) {
  const quotaBox = h('.cols'), liveBox = h('div'), box = h('.sections.usage-board');
  let usageSeq = 0;
  const pick = (k) => (v) => { state[k] = v; hideTip(); return draw(); };
  const drawQuota = async (path = 'GET') => {
    try {
      const q = await (path === 'POST' ? api('POST', '/api/quota/refresh') : api('GET', '/api/quota'));
      if (!ctx.alive()) return;
      refresh(quotaBox, q.subscriptions.map((s) => quotaCard(s, act(() => drawQuota('POST')))));
      quotaBox.hidden = !q.subscriptions.length;
    } catch {
      if (!ctx.alive()) return;
      quotaBox.hidden = true;
    }
  };
  const drawLive = async () => {
    try {
      const l = await api('GET', '/api/live');
      if (!ctx.alive()) return;
      refresh(liveBox, [liveStrip(l)]);
    } catch {
      if (!ctx.alive()) return;
      refresh(liveBox, [liveStrip({ running: false, items: [] })]);
    }
  };

  const draw = async () => {
    const seq = ++usageSeq;
    const q = `?range=${state.range}&via=${state.via}`;
    try {
      const r = await api('GET', '/api/usage' + q);
      if (!ctx.alive() || seq !== usageSeq) return;
      const single = r.from === r.to;
      const tl = single ? await api('GET', '/api/usage/timeline' + q) : null;
      if (!ctx.alive() || seq !== usageSeq) return;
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
          h('header', null, h('h2', null, '流量去向'), h('button.plain', { type: 'button', onclick: act(async () => { state.table = !state.table; await draw(); }) }, state.table ? '看图' : '看表格')),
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
    } catch (e) {
      if (!ctx.alive() || seq !== usageSeq) return;
      refresh(box, [tabErrorCard('流量分析读取失败', e, () => { draw(); })]);
    }
  };
  if (!ctx.alive()) return;
  body.replaceChildren(quotaBox, liveBox, box);
  await Promise.all([drawQuota(), drawLive(), draw()]);
  if (!ctx.alive()) return;
  const scope = { rt: ctx.rt, sub: ctx.sub };
  live(2000, drawLive, scope);
  live(15000, () => drawQuota(), scope);
  live(20000, async () => { if (state.range === 'today' && !document.querySelector('.tip:not([hidden])')) await draw(); }, scope);
}

const totalBytes = (c) => (Number(c?.up) || 0) + (Number(c?.down) || 0);

async function mountConnections(body, ctx) {
  let latest = { total: 0, connections: [], queried: '' };
  let connError = null;
  let readSeq = 0;
  let hovering = false, focused = false, picking = false, rerouting = false;
  let lane = true, exit = '', selected = null, details = null;
  const expanded = new Set();
  const samples = new Map();
  let previous = [], topKeys = [];
  const seats = h('.seats'), band = h('.band', { 'aria-label': '按出口筛选' });
  const hold = h('span.hold', { 'aria-live': 'polite' });
  const summary = h('section.tf-top', null,
    h('.cap', null, h('h2', null, '活跃大户'), h('span', null, '下载速率 · 近几秒估算'), hold), seats,
    h('.cap', null, h('h2', null, '出口活动占比'), h('span', null, '按当前返回的连接数，点选可筛选')), band);
  const held = () => hovering || focused || picking || rerouting || writes.closingAll || writes.connections.size > 0;
  let pendingSnapshot = null;
  const rows = new Map();
  const stat = h('span.quiet.small');

  const search = h('input.search', {
    type: 'search',
    value: state.connQuery,
    placeholder: '过滤域名、应用、服务或规则…',
    autocomplete: 'off',
    spellcheck: false,
    'aria-label': '过滤实时连接',
    oninput: (e) => { state.connQuery = e.currentTarget.value; load(); },
  });

  const connId = (c) => typeof c?.id === 'string' ? c.id.trim() : '';
  const connKey = (c) => (connId(c)
    ? 'id:' + connId(c)
    : [c?.host || '', c?.app || '', c?.service || '', c?.rule || '', (c?.chain || []).join('>')].join('\x1f'));

  // 持久连接表骨架（只建一次，按 connKey 复用 <tr>）
  const tbody = h('tbody');
  const tableEl = h('table.conn-table', { 'aria-label': '实时连接' },
    h('thead', null, h('tr', null,
      h('th', null, '目标'),
      h('th', null, '命中规则'),
      h('th', null, '去向'),
      h('th.num', null, '流量'),
      h('th.act', null, '操作'))),
    tbody);
  const tableCard = h('section.card.conn-card', { hidden: true }, h('.scroll.conn-scroll', null, tableEl));
  const emptyCard = h('section.card', { hidden: true });
  const errorWrap = h('div', { hidden: true });
  const viewWrap = h('div', null, tableCard, emptyCard, errorWrap);

  const zone = h('.zone', null, summary, viewWrap);
  const wrap = h('.with-ins', null, zone);
  const ins = inspectorHost(wrap, () => { selected = details = null; });
  onSubCleanup(() => ins.destroy());

  function unfreeze() {
    if (held() || !pendingSnapshot || connError || !ctx.alive()) return;
    const snapshot = pendingSnapshot;
    pendingSnapshot = null;
    renderTable(snapshot);
  }
  zone.addEventListener('pointerenter', e => { if (e.pointerType !== 'touch') hovering = true; });
  zone.addEventListener('pointerleave', () => { hovering = false; unfreeze(); });
  zone.addEventListener('focusin', () => { focused = true; });
  zone.addEventListener('focusout', e => { focused = zone.contains(e.relatedTarget); unfreeze(); });

  const target = c => JSON.stringify([c.host, c.chain || [], c.rule]);
  const exitName = code => REGION_NAME[code] ? REGION_NAME[code] + '组' :
    ({ exit: '默认出口', direct: '直连', block: '拦截', auto: '自动选择', unknown: '未知' }[code] || code);
  const rate = n => n == null ? '—' : bytes(n) + '/秒';
  const sampled = c => samples.get(connId(c));
  const measure = list => {
    const known = list.map(sampled).filter(s => s?.rate != null);
    return known.length ? known.reduce((sum, s) => sum + s.rate, 0) : null;
  };
  function sample(list) {
    const time = performance.now(), alive = new Set();
    for (const c of list) {
      const id = connId(c);
      if (!id) continue;
      alive.add(id);
      const s = samples.get(id), down = Number(c.down) || 0;
      if (!s || down < s.down) { samples.set(id, { time, down, rate: null, history: [] }); continue; }
      const dt = (time - s.time) / 1000;
      if (dt < .5) continue;
      const speed = (down - s.down) / dt;
      s.rate = s.rate == null ? speed : .55 * s.rate + .45 * speed;
      s.time = time;
      s.down = down;
      s.history.push(s.rate);
      if (s.history.length > 16) s.history.shift();
    }
    for (const key of samples.keys()) if (!alive.has(key)) samples.delete(key);
  }

  function drawSummary(list, freeze) {
    const units = new Map(), counts = new Map();
    for (const c of list) {
      const key = target(c), to = policy(c.chain);
      if (!units.has(key)) units.set(key, []);
      units.get(key).push(c);
      counts.set(to, (counts.get(to) || 0) + 1);
    }
    if (!freeze) {
      const score = key => (measure(units.get(key)) || 0) * (topKeys.includes(key) ? 1.2 : 1);
      topKeys = [...units.keys()].sort((a, b) => score(b) - score(a)).slice(0, 3);
      reconcile(band, [...counts], ([to]) => to, ([to], refs) => {
        refs.n = h('b');
        return h('button.seg-exit', { title: exitName(to), style: { '--c': exitColor(to) }, onclick: () => {
          exit = exit === to ? '' : to;
          renderTable(latest, true);
        } }, h('span', null, exitName(to)), refs.n);
      }, (el, [to, count], refs) => {
        el.style.flexGrow = count;
        el.setAttribute('aria-label', `${exitName(to)} · ${count} 条 · ${Math.round(100 * count / list.length)}%`);
        el.setAttribute('aria-pressed', String(exit === to));
        refs.n.textContent = String(count);
      });
    }
    reconcile(seats, topKeys, k => k, (key, refs) => {
      refs.host = h('span.seat-host.ell');
      refs.speed = h('b');
      refs.meta = h('small.ell');
      return h('button.seat', { onclick: () => { if (refs.c) inspect(refs.c); } }, refs.host, refs.speed, refs.meta);
    }, (el, key, refs) => {
      const members = units.get(key) || [], c = members[0], speed = measure(members);
      refs.c = c;
      el.disabled = !c;
      refs.speed.textContent = rate(speed);
      if (!c) { refs.meta.textContent = '已结束'; return; }
      el.style.setProperty('--c', exitColor(policy(c.chain)));
      el.style.setProperty('--a', heat(speed));
      refs.host.textContent = c.host || '—';
      refs.meta.textContent = [...new Set([exitName(policy(c.chain)), plain(c.chain?.at(-1)), members.length > 1 && '×' + members.length].filter(Boolean))].join(' · ');
    });
    summary.hidden = !topKeys.length;
  }

  const heat = n => !(n > 0) ? 0 : Math.min(1, Math.log10(1 + n / 2048) / 3);
  function inspect(c) {
    selected = c;
    const id = connId(c);
    const edit = h('button.btn.primary', { onclick: act(async () => {
      if (heldByWrite() || !id) return;
      const r = await api('GET', '/api/routes');
      if (!ctx.alive() || selected !== c || !edit.isConnected) return;
      picking = true;
      const picker = openPicker({ anchor: edit, rt: ctx.rt, title: '第 1 步 · 选择新出口',
        subtitle: c.host + ' 及其子域名', items: destinations(r.choices),
        onClose: () => { picking = false; unfreeze(); },
        onPick: async (name, item) => {
          if (!ctx.alive() || heldByWrite() || !latest.connections.some(row => connId(row) === id)) return;
          if (!confirm(`第 2 步 · 确认修改并重连\n将 ${c.host} 及其子域名分流到${name}，随后断开当前这 1 条连接。已有下载或通话会中断，应用需自行重连。${r.mode === 'rule' ? '' : '切回规则模式后生效。'}`)) return;
          rerouting = true;
          syncCloseAll();
          syncAllRowButtons();
          try {
            const result = await go('/api/routes/site', 'PUT', { match: c.host, to: item.key });
            if (!result) return;
            // cleanMatch 会去掉 www. 并把单个 IP 规范成主机前缀。
            const match = host => host.trim().toLowerCase().replace(/^www\./, '').replace(/\.$|\/(?:32|128)$/, '');
            if (!Array.isArray(result.sites) || !result.sites.some(site =>
              typeof site.match === 'string' && match(site.match) === match(c.host) && site.to === item.key)) {
              throw new Error('写入状态不明确，请核对规则，旧连接未断开');
            }
            try {
              await closeConnection(id);
              toast('分流已写入，旧连接已断开，等待应用重连');
            } catch (err) { toast('分流已写入，但旧连接未断开。' + err.message); }
          } finally {
            rerouting = false;
            if (ctx.alive()) { syncCloseAll(); syncAllRowButtons(); unfreeze(); }
          }
        } });
      if (picker) onSubCleanup(picker.close);
    }) }, '修改分流并重连');
    const cut = h('button.btn.danger', { onclick: () => closeOne(c) }, '断开这条连接');
    const facts = h('dl.facts');
    details = { edit, cut, facts };
    ins.show(c.host || '连接详情', [
      steps([['进程', c.app || '系统'], ['服务', c.service || '—'], ['命中规则', c.rule || '—'],
        ['实际链路', c.chain?.map(plain).join(' → ') || '—'], ['实际落地', plain(c.chain?.at(-1)) || '—']], policy(c.chain)),
      facts, h('p.note', null, '这是建立连接时的路径。更改规则后，已有连接仍可能使用原出口。'),
      h('.ins-acts', null, edit, c.host && h('a.btn', { href: '#/routes?probe=' + encodeURIComponent(c.host) }, icon('route'), '排查此域名'), cut),
    ]);
    paintInspector();
  }

  const heldByWrite = () => rerouting || writes.closingAll || writes.connections.size > 0;
  function paintInspector() {
    if (!selected || !details) return;
    const c = latest.connections.find(row => connId(row) && connId(row) === connId(selected));
    const { edit, cut, facts } = details;
    cut.disabled = !c || heldByWrite();
    edit.disabled = cut.disabled || !c?.host;
    const fact = (key, value) => h('div', null, h('dt', null, key), h('dd', null, value));
    facts.replaceChildren(...(c ? [fact('累计下载', bytes(c.down)), fact('累计上传', bytes(c.up)),
      fact('下载速率', rate(sampled(c)?.rate)), fact('连接 ID', connId(c))] : [fact('状态', '已结束或已移出当前列表')]));
  }

  const createRow = () => {
    let cur = null;
    let routeSig = null;
    let ruleSig = null;
    let isGone = false;

    const badge = h('i.app-badge', { 'aria-hidden': 'true' });
    const hostEl = h('b');
    const subEl = h('small');
    const expand = h('button.times', { hidden: true, onclick: e => {
      e.stopPropagation();
      const key = target(cur);
      if (!expanded.delete(key)) expanded.add(key);
      renderTable(latest, true);
    } });
    const inspectBtn = h('button.conn-id', { onclick: e => { e.stopPropagation(); if (cur && !isGone) inspect(cur); } },
      badge, h('span.conn-host', null, hostEl, subEl));
    const tdTarget = h('td.conn-target', null, inspectBtn, expand);

    const ruleKindEl = h('span.rule-kind');
    const ruleValEl = h('span.rule-val');
    const rulePillEl = h('span.rule-pill', null, ruleKindEl, ruleValEl);
    const tdRule = h('td.conn-rule', { 'data-label': '命中规则' }, rulePillEl);

    const tdRoute = h('td.conn-route', { 'data-label': '去向' });

    const downEl = h('span.conn-down');
    const upEl = h('span.conn-up');
    const barFill = h('i');
    const path = svg('path');
    const graph = svg('svg', { class: 'spark', viewBox: '0 0 72 22', 'aria-hidden': 'true' }, path);
    const speed = h('span.conn-speed');
    const tdFlow = h('td.num.conn-flow', { 'data-label': '流量' },
      graph, speed, h('.flow-nums', null, downEl, upEl),
      h('.flow-bar', { 'aria-hidden': 'true' }, barFill));

    const cutText = h('span', null, '断开');
    const cutBtn = h('button.mini.danger-soft.conn-cut', {
      type: 'button',
      onclick: e => { e.stopPropagation(); if (cur && !isGone) closeOne(cur); },
    }, h('i.ico.close', { 'aria-hidden': 'true' }), cutText);
    const tdAct = h('td.act', null, cutBtn);

    const tr = h('tr', { onclick: () => { if (!isGone && cur) inspect(cur); } }, tdTarget, tdRule, tdRoute, tdFlow, tdAct);

    const syncButton = () => {
      const id = connId(cur);
      const busy = writes.connections.has(id);
      cutBtn.disabled = isGone || !id || busy || writes.closingAll || rerouting;
      inspectBtn.disabled = isGone;
      expand.disabled = isGone;
      cutBtn.className = 'mini danger-soft conn-cut' + (busy ? ' is-busy' : '');
      cutBtn.setAttribute('aria-label', `断开 ${cur?.host || '这条连接'}`);
      cutBtn.setAttribute('title', id ? `断开 ${cur?.host || '这条连接'}` : '缺少连接 ID，无法单独断开');
      cutText.textContent = busy ? '断开中' : '断开';
    };

    const paintFlow = (c, peak, members = [c]) => {
      const history = sampled(c)?.history || [];
      const max = Math.max(1, ...history);
      const value = measure(members);
      speed.textContent = rate(value);
      tr.style.setProperty('--a', heat(value));
      graph.style.opacity = history.length > 1 ? 1 : 0;
      path.setAttribute('d', history.map((v, i) => `${i ? 'L' : 'M'}${1 + i * 70 / Math.max(1, history.length - 1)} ${21 - 19 * v / max}`).join(' '));
      isGone = false;
      tr.className = '';
      downEl.textContent = '↓ ' + bytes(c.down);
      upEl.textContent = '↑ ' + bytes(c.up);
      const pct = Math.max(4, Math.min(100, Math.round(Math.sqrt(totalBytes(c) / Math.max(1, peak)) * 100)));
      barFill.style.setProperty('width', pct + '%');
      syncButton();
    };

    return {
      tr,
      paintFlow,
      paint(c, peak, members, child) {
        tr.style.setProperty('--c', exitColor(policy(c.chain)));
        tr.hidden = child && !expanded.has(target(c));
        expand.hidden = child || members.length < 2;
        expand.textContent = expand.hidden ? '' : '×' + members.length;
        expand.setAttribute('aria-expanded', String(expanded.has(target(c))));
        expand.setAttribute('aria-label', '展开或收起 ' + c.host + ' 的连接');
        cur = c;
        const cat = c.category || 'other';
        const initial = [...(c.service || c.app || c.host || '?')][0] || '?';
        badge.textContent = initial.toUpperCase();
        badge.style.setProperty('--cat', color(cat));
        badge.setAttribute('title', c.app || c.service || '系统');

        hostEl.textContent = c.host || '—';
        hostEl.setAttribute('title', c.host || '');
        const subText = [c.app || '系统', c.service && c.service !== c.app ? c.service : ''].filter(Boolean).join(' · ');
        subEl.textContent = subText;
        subEl.setAttribute('title', subText);

        const rawRule = c.rule || '';
        if (rawRule !== ruleSig) {
          ruleSig = rawRule;
          const [rtype, rval] = splitRule(rawRule);
          rulePillEl.setAttribute('title', rawRule || '—');
          ruleKindEl.textContent = rtype ? ruleLabel(rtype) : '—';
          ruleValEl.textContent = rval;
          ruleValEl.hidden = !rval;
        }

        const chain = c.chain || [];
        const nextRouteSig = chain.join('\x1f');
        if (nextRouteSig !== routeSig) {
          routeSig = nextRouteSig;
          tdRoute.replaceChildren(routePill(chain));
        }

        paintFlow(c, peak, child || expanded.has(target(c)) ? [c] : members);
      },
      gone() {
        isGone = true;
        tr.className = 'is-gone';
        syncButton();
      },
      syncButton,
    };
  };

  function paintRows(list, freeze) {
    const grouped = new Map();
    if (lane && !freeze) {
      for (const c of list) {
        const key = target(c);
        if (!grouped.has(key)) grouped.set(key, []);
        grouped.get(key).push(c);
      }
      list = [...grouped.values()].flat();
    }
    const peak = Math.max(1, ...list.map(totalBytes));
    const seen = new Map();
    const liveKeys = new Set();
    const order = [];
    for (const c of list) {
      const base = connKey(c);
      const n = seen.get(base) || 0;
      seen.set(base, n + 1);
      const key = base + '\x1f' + n;
      let row = rows.get(key);
      liveKeys.add(key);
      if (freeze) {
        row?.paintFlow(c, peak);
        continue;
      }
      if (!row) {
        row = createRow();
        rows.set(key, row);
      }
      const members = grouped.get(target(c)) || [c];
      const child = members[0] !== c;
      row.paint(c, peak, members, child);
      order.push(row.tr);
    }
    for (const [k, row] of rows) {
      if (!liveKeys.has(k)) {
        if (freeze) {
          row.gone();
        } else {
          row.tr.remove();
          rows.delete(k);
        }
      }
    }
    order.forEach((tr, i) => {
      const cur = tbody.children[i] || null;
      if (cur !== tr) tbody.insertBefore(tr, cur);
    });
  }

  const renderError = () => {
    const suffix = state.connPaused ? '（已暂停）' : '';
    stat.textContent = (connError?.code === 'kernel_down' ? '内核未运行' : '读取失败') + suffix;
    tableCard.hidden = true;
    emptyCard.hidden = true;
    errorWrap.hidden = false;
    refresh(errorWrap, [tabErrorCard(
      connError?.code === 'kernel_down' ? '内核未运行，无法获取实时连接' : '实时连接读取失败',
      connError,
      () => { load(); },
    )]);
  };

  const rerender = () => {
    if (!ctx.alive()) return;
    if (connError) renderError();
    else renderTable();
  };

  const closeFailMsg = (e, what) => (e?.code === 'kernel_down'
    ? `内核未运行，无法${what}`
    : `${what}失败：${e?.message || '请稍后重试'}`);

  const syncAllRowButtons = () => {
    for (const row of rows.values()) row.syncButton();
  };

  const closeOne = async (c) => {
    const id = connId(c);
    if (!id || writes.connections.has(id) || writes.closingAll || rerouting || !ctx.alive()) return;
    try {
      await closeConnection(id);
      if (ctx.alive()) toast('已断开 ' + (c.host || '该连接'));
    } catch (e) {
      if (ctx.alive()) toast(closeFailMsg(e, '断开连接'));
    }
  };

  const closeAllBtn = h('button.danger', {
    type: 'button',
    title: '断开当前全部活跃连接，程序会自动重连',
    onclick: async () => {
      if (heldByWrite() || !ctx.alive() || connError) return;
      const scope = latest.queried || exit ? '当前筛选仅影响显示，仍会断开筛选外的连接。' : '';
      if (!confirm(`断开当前全部活跃连接（共 ${latest.total} 条）？${scope}程序需重新连接。`)) return;
      try {
        await closeAllConnections();
        if (ctx.alive()) toast('已断开全部活跃连接，程序会自动重连');
      } catch (e) {
        if (ctx.alive()) toast(closeFailMsg(e, '全部断开'));
      }
    },
  });
  const syncCloseAll = () => {
    closeAllBtn.disabled = heldByWrite() || !!connError;
    closeAllBtn.textContent = writes.closingAll ? '正在断开…' : '全部断开';
  };
  syncCloseAll();

  const pauseBtn = h('button', {
    type: 'button',
    onclick: () => {
      state.connPaused = !state.connPaused;
      syncPause();
      rerender();
    },
  });
  const syncPause = () => {
    pauseBtn.textContent = state.connPaused ? '继续刷新' : '暂停刷新';
    pauseBtn.setAttribute('aria-pressed', String(state.connPaused));
  };
  syncPause();

  const renderTable = (snapshot = latest, force = false) => {
    const { connections: list, queried } = snapshot;
    const total = Number(snapshot.total) || list.length;
    const suffix = state.connPaused ? '（已暂停）' : ' · 每 2 秒更新';
    if (!queried) {
      stat.textContent = list.length < total
        ? `已按流量展示前 ${list.length} 条 / 共 ${total} 条连接（输入关键词可查更多）${suffix}`
        : `共 ${total} 条活跃连接${suffix}`;
    } else if (snapshot.hostTruncated || snapshot.localTruncated) {
      const hostLimit = snapshot.hostTruncated ? '，后端最多返回前 100 条' : '';
      stat.textContent = `匹配「${queried}」当前展示 ${list.length} 条（域名命中 ${snapshot.hostTotal} 条${hostLimit}，应用/服务/规则按流量前 100 条匹配）${suffix}`;
    } else {
      stat.textContent = `匹配「${queried}」共 ${list.length} 条（域名按全部连接检索，应用/服务/规则按流量前 100 条匹配）${suffix}`;
    }
    errorWrap.hidden = true;
    const freeze = !force && held() && rows.size > 0;
    pendingSnapshot = freeze ? snapshot : null;
    const keys = new Set(previous.map(connKey));
    const pending = list.filter(c => !keys.has(connKey(c))).length;
    hold.className = 'hold' + (freeze ? ' show' : '');
    hold.textContent = freeze ? '顺序已冻结 +' + pending : '';
    if (!freeze) previous = list;
    drawSummary(freeze ? list.filter(c => keys.has(connKey(c))) : list, freeze);
    const visible = exit ? list.filter(c => policy(c.chain) === exit) : list;
    paintRows(visible, freeze);
    paintInspector();
    syncCloseAll();
    const showTable = freeze || visible.length > 0;
    tableCard.hidden = !showTable;
    emptyCard.hidden = showTable;
    if (!showTable) {
      emptyCard.replaceChildren(exit ? h('button', { onclick: () => { exit = ''; renderTable(latest, true); } }, '清除出口筛选') : h('p.quiet.small', null, queried ? `没有包含「${queried}」的活跃连接` : '当前没有活跃连接'));
    }
  };

  const load = async () => {
    if (!ctx.alive() || writes.closingAll || writes.connections.size > 0) return;
    const seq = ++readSeq;
    const isCurrent = () => ctx.alive() && seq === readSeq;
    const q = state.connQuery.trim();
    try {
      if (!q) {
        const res = await api('GET', '/api/connections');
        if (!isCurrent()) return;
        connError = null;
        latest = { total: Number(res?.total) || (res?.connections || []).length, connections: res?.connections || [], queried: '' };
      } else {
        const [allRes, hostRes] = await Promise.all([
          api('GET', '/api/connections'),
          api('GET', '/api/connections?host=' + encodeURIComponent(q)),
        ]);
        if (!isCurrent()) return;
        const ql = q.toLowerCase();
        const matchLocal = (c) => [c.host, c.service, c.app, c.rule, ...(c.chain || [])].some((v) => String(v || '').toLowerCase().includes(ql));
        const hostItems = hostRes?.connections || [];
        const hostTotal = Number(hostRes?.total ?? hostItems.length);
        const allItems = allRes?.connections || [];
        const hostCounts = new Map();
        for (const c of hostItems) {
          const k = connKey(c);
          hostCounts.set(k, (hostCounts.get(k) || 0) + 1);
        }
        const merged = [...hostItems];
        for (const c of allItems.filter(matchLocal)) {
          const k = connKey(c);
          const n = hostCounts.get(k) || 0;
          if (n > 0) hostCounts.set(k, n - 1);
          else merged.push(c);
        }
        merged.sort((a, b) => totalBytes(b) - totalBytes(a));
        connError = null;
        latest = { total: Number(allRes?.total ?? allItems.length), connections: merged, queried: q, hostTotal,
          hostTruncated: hostTotal > hostItems.length, localTruncated: Number(allRes?.total) > allItems.length };
      }
      sample(latest.connections);
      renderTable();
    } catch (e) {
      if (!isCurrent()) return;
      connError = e;
      renderError();
    }
  };

  const views = h('div');
  const drawViews = () => views.replaceChildren(seg([['lanes', '航道'], ['flow', '逐条']], lane ? 'lanes' : 'flow', key => {
    lane = key === 'lanes';
    drawViews();
    if (!connError) renderTable(latest, true);
  }, '连接视角'));
  drawViews();
  const toolbar = h('section.card.toolbar.conn-toolbar', null,
    h('.row.tool-main', null,
      h('label.searchbox', null, h('i.ico.search', { 'aria-hidden': 'true' }), search),
      views, h('.row.tool-acts', null,
        pauseBtn,
        h('button.plain', { type: 'button', onclick: act(load) }, '刷新'),
        closeAllBtn)),
    stat);

  if (!ctx.alive()) return;
  ctx.setQuery = q => { search.value = state.connQuery = q; exit = ''; return load(); };
  body.replaceChildren(toolbar, wrap);
  onSubCleanup(onExternalWrite(ctx.alive, (slot, phase) => {
    if (slot !== 'connections') return;
    syncCloseAll();
    syncAllRowButtons();
    paintInspector();
    if (phase === 'start') ++readSeq;
    else load();
  }));
  await load();
  if (!ctx.alive()) return;
  live(2000, async () => { if (!state.connPaused) await load(); }, { rt: ctx.rt, sub: ctx.sub });
}

async function mountLogs(body, ctx) {
  let latest = { file: '', lines: [] };
  let logError = null;
  let logSeq = 0;
  let initialized = false;
  const srcWrap = h('.row');
  const linesWrap = h('.row');
  const lvlWrap = h('.row');
  const stat = h('span.quiet.small');

  // 常驻日志视口：滚动容器只建一次，不重置滚动条位置
  const logTitle = h('h2', null, '内核日志');
  const logList = h('ol.log-list');
  const logScroll = h('.scroll.log-scroll', null, logList);
  const jump = h('button.lg.jump-latest', { hidden: true, onclick: () => {
    logScroll.scrollTop = logScroll.scrollHeight;
    jump.hidden = true;
  } }, '回到最新 ↓');
  logScroll.addEventListener('scroll', () => {
    jump.hidden = logScroll.scrollHeight - logScroll.scrollTop - logScroll.clientHeight <= 24;
  });
  const logEmpty = h('p.quiet.small', { hidden: true });
  const copyBtn = h('button', {
    type: 'button',
    onclick: act(() => {
      const parsed = (latest.lines || []).map((raw) => ({ raw, ...logLine(raw) }));
      const shown = state.logLevel ? parsed.filter((x) => x.level === state.logLevel) : parsed;
      return copyText(shown.map((x) => x.raw).join('\n'), `已复制 ${shown.length} 行日志`);
    }),
  }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '复制日志');
  const logCard = h('section.card.log-card', { hidden: true },
    h('header', null, logTitle, h('.row', null, copyBtn, h('button.plain', { type: 'button', onclick: act(() => load()) }, '刷新'))),
    logScroll, jump,
    logEmpty);
  const errorWrap = h('div', { hidden: true });
  const logBox = h('div', null, logCard, errorWrap);

  const grepInput = h('input.search', {
    type: 'search',
    value: state.logGrep,
    placeholder: '按关键词过滤日志（域名、节点、规则等）…',
    autocomplete: 'off',
    spellcheck: false,
    'aria-label': '关键词过滤日志',
    oninput: (e) => { state.logGrep = e.currentTarget.value; load(); },
  });

  const renderError = () => {
    stat.textContent = (logError?.code === 'kernel_down' ? '内核未运行' : '日志读取失败') + (state.logAuto ? '' : '（自动刷新已关）');
    logCard.hidden = true;
    errorWrap.hidden = false;
    refresh(errorWrap, [tabErrorCard(
      logError?.code === 'kernel_down' ? '内核未运行，无法读取实时日志' : '实时日志读取失败',
      logError,
      () => { load(); },
    )]);
  };

  const autoBtn = h('button', {
    type: 'button',
    onclick: () => {
      state.logAuto = !state.logAuto;
      syncAuto();
      if (logError) renderError();
      else renderLogs();
    },
  });
  const syncAuto = () => {
    autoBtn.textContent = state.logAuto ? '自动刷新：开' : '自动刷新：关';
    autoBtn.setAttribute('aria-pressed', String(state.logAuto));
  };
  syncAuto();

  const renderLogs = () => {
    const parsed = (latest.lines || []).map((raw) => ({ raw, ...logLine(raw) }));
    const shown = state.logLevel ? parsed.filter((x) => x.level === state.logLevel) : parsed;
    stat.textContent = `${latest.file || '日志'} · 显示 ${shown.length} / ${parsed.length} 行` + (state.logAuto ? ' · 自动刷新' : '');
    errorWrap.hidden = true;
    logCard.hidden = false;
    logTitle.textContent = latest.file || (state.logOf === 'helper' ? '助手日志' : '内核日志');

    const sh = Number(logScroll.scrollHeight) || 0;
    const st = Number(logScroll.scrollTop) || 0;
    const ch = Number(logScroll.clientHeight) || 0;
    const atBottom = !initialized || (sh - st - ch <= 24);

    if (shown.length) {
      logEmpty.hidden = true;
      logEmpty.textContent = '';
      logScroll.hidden = false;
      logList.replaceChildren(...shown.map((x) => h('li' + (x.level === 'ERROR' ? '.is-err' : ''), null,
        x.time && h('span.log-time', null, x.time),
        x.level && h('span.log-lv.lv-' + x.level.toLowerCase(), null, x.level),
        h('span.log-msg', null, x.msg || x.raw))));
      if (atBottom && typeof logScroll.scrollHeight === 'number') {
        logScroll.scrollTop = logScroll.scrollHeight;
      }
      jump.hidden = atBottom;
      initialized = true;
    } else {
      jump.hidden = true;
      logScroll.hidden = true;
      logEmpty.hidden = false;
      logEmpty.textContent = '没有符合条件的日志记录';
      logList.replaceChildren();
    }
  };

  const load = async () => {
    const seq = ++logSeq;
    const qs = new URLSearchParams({ of: state.logOf, lines: state.logLines });
    if (state.logGrep.trim()) qs.set('grep', state.logGrep.trim());
    try {
      const res = await api('GET', '/api/log?' + qs.toString());
      if (!ctx.alive() || seq !== logSeq) return;
      logError = null;
      latest = res || { file: '', lines: [] };
      renderLogs();
    } catch (e) {
      if (!ctx.alive() || seq !== logSeq) return;
      logError = e;
      renderError();
    }
  };

  const drawSegs = () => {
    srcWrap.replaceChildren(seg(LOG_SOURCES, state.logOf, (k) => { state.logOf = k; initialized = false; drawSegs(); return load(); }, '日志来源'));
    linesWrap.replaceChildren(seg(LOG_LINES, state.logLines, (k) => { state.logLines = k; drawSegs(); return load(); }, '显示行数'));
    lvlWrap.replaceChildren(seg(LOG_LEVELS, state.logLevel, (k) => { state.logLevel = k; drawSegs(); if (logError) renderError(); else renderLogs(); }, '日志级别'));
  };
  drawSegs();

  const toolbar = h('section.card.toolbar', null,
    h('.row.tool-main', null,
      h('label.searchbox', null, h('i.ico.search', { 'aria-hidden': 'true' }), grepInput),
      autoBtn),
    h('.row.spread.tool-sub', null,
      h('.row', null, srcWrap, linesWrap),
      lvlWrap),
    stat);

  if (!ctx.alive()) return;
  body.replaceChildren(toolbar, logBox);
  await load();
  if (!ctx.alive()) return;
  live(2500, async () => { if (state.logAuto) await load(); }, { rt: ctx.rt, sub: ctx.sub });
}

export async function traffic(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  let activeTab = null, activeCtx;

  const tabBar = h('.row.spread.subtab-bar');
  const body = h('.sections');
  if (!isRoute(rt)) return;
  page.replaceChildren(tabBar, body);

  const switchTab = async (next) => {
    if (!isRoute(rt)) return;
    const st = nextSub();
    const ctx = { rt, sub: st, alive: () => isRoute(rt) && isSub(st) };
    activeCtx = ctx;
    activeTab = state.tab = next;
    hideTip();
    drawBar();
    body.replaceChildren(h('p.quiet', null, '正在读取…'));
    try {
      if (next === 'connections') await mountConnections(body, ctx);
      else if (next === 'logs') await mountLogs(body, ctx);
      else await mountUsage(body, ctx);
    } catch (e) {
      if (!ctx.alive()) return;
      body.replaceChildren(tabErrorCard('监控视图加载失败', e, () => { switchTab(next); }));
    }
  };

  const drawBar = () => tabBar.replaceChildren(
    seg(TABS, state.tab, (k) => switchTab(k), '监控视图'),
    h('span.quiet.small', null, state.tab === 'usage' ? '按时间、分类、应用与出口洞察流量去向' : state.tab === 'connections' ? '实时查看当前活跃连接、命中规则与转发链路' : '实时查看内核与助手运行日志'));

  const showTab = (query) => {
    const requested = query.get('tab');
    const next = TABS.some(([key]) => key === requested) ? requested : 'connections';
    if (next === 'connections' && query.has('q')) {
      state.connQuery = query.get('q');
      if (activeTab === next) return activeCtx.setQuery(state.connQuery);
    }
    if (next !== activeTab) return switchTab(next);
  };
  opts.registerSamePage?.(showTab);
  await showTab(opts.query ?? hashQuery());
}
