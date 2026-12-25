import { h, api, live, act, toast, bytes, plain, refresh, copyText, hashQuery, currentRoute, isRoute, nextSub, isSub } from './core.js';
import { amount, bars, categoryBar, color, columns, hideTip, moments, percent, quotaCard, seg, tile } from './charts.js';
import { logLine, splitRule, ruleLabel } from './parse.js';
import { routePill } from './route.js';
import { writes, closeConnection, closeAllConnections, onExternalWrite } from './ops.js';

const TABS = [['usage', '流量分析'], ['connections', '实时连接'], ['logs', '实时日志']];
const RANGES = [['today', '今天'], ['yesterday', '昨天'], ['7d', '近 7 天'], ['30d', '近 30 天'], ['month', '本月']];
const VIAS = [['proxy', '走代理'], ['direct', '直连'], ['all', '全部']];
const LOG_SOURCES = [['kernel', '内核日志'], ['helper', '助手日志']];
const LOG_LINES = [['80', '80 行'], ['200', '200 行'], ['500', '500 行']];
const LOG_LEVELS = [['', '全部'], ['INFO', 'INFO'], ['WARN', 'WARN'], ['ERROR', 'ERROR']];

const state = {
  tab: 'usage',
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
  const quotaBox = h('.cols'), liveBox = h('div'), box = h('.sections');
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
  let mutatingCount = 0;
  let mutGen = 0;
  let closingAll = false;
  let hovering = false;
  const closing = new Set();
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

  tbody.addEventListener('pointerenter', () => { hovering = true; });
  tbody.addEventListener('pointerleave', () => {
    if (!hovering) return;
    hovering = false;
    if (!connError && latest.connections?.length) paintRows(latest.connections);
  });

  const createRow = () => {
    let cur = null;
    let routeSig = '';
    let ruleSig = '';
    let isGone = false;

    const badge = h('i.app-badge', { 'aria-hidden': 'true' });
    const hostEl = h('b');
    const subEl = h('small');
    const tdTarget = h('td.conn-target', null,
      h('.conn-id', null, badge, h('.conn-host', null, hostEl, subEl)));

    const ruleKindEl = h('span.rule-kind');
    const ruleValEl = h('span.rule-val');
    const rulePillEl = h('span.rule-pill', null, ruleKindEl, ruleValEl);
    const tdRule = h('td.conn-rule', { 'data-label': '命中规则' }, rulePillEl);

    const tdRoute = h('td.conn-route', { 'data-label': '去向' });

    const downEl = h('span.conn-down');
    const upEl = h('span.conn-up');
    const barFill = h('i');
    const tdFlow = h('td.num.conn-flow', { 'data-label': '流量' },
      h('.flow-nums', null, downEl, upEl),
      h('.flow-bar', { 'aria-hidden': 'true' }, barFill));

    const cutText = h('span', null, '断开');
    const cutBtn = h('button.mini.danger-soft.conn-cut', {
      type: 'button',
      onclick: () => { if (cur && !isGone) closeOne(cur); },
    }, h('i.ico.close', { 'aria-hidden': 'true' }), cutText);
    const tdAct = h('td.act', null, cutBtn);

    const tr = h('tr', null, tdTarget, tdRule, tdRoute, tdFlow, tdAct);

    const syncButton = () => {
      const id = connId(cur);
      const busy = id !== '' && closing.has(id);
      cutBtn.disabled = isGone || !id || busy || closingAll;
      cutBtn.className = 'mini danger-soft conn-cut' + (busy ? ' is-busy' : '');
      cutBtn.setAttribute('aria-label', `断开 ${cur?.host || '这条连接'}`);
      cutBtn.setAttribute('title', id ? `断开 ${cur?.host || '这条连接'}` : '缺少连接 ID，无法单独断开');
      cutText.textContent = busy ? '断开中' : '断开';
    };

    return {
      tr,
      paint(c, peak) {
        cur = c;
        isGone = false;
        tr.className = '';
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

        downEl.textContent = '↓ ' + bytes(c.down);
        upEl.textContent = '↑ ' + bytes(c.up);
        const pct = Math.max(4, Math.min(100, Math.round(Math.sqrt(totalBytes(c) / Math.max(1, peak)) * 100)));
        barFill.style.setProperty('width', pct + '%');
        syncButton();
      },
      gone() {
        isGone = true;
        tr.className = 'is-gone';
        cutBtn.disabled = true;
      },
      syncButton,
    };
  };

  function paintRows(list) {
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
      if (!row) {
        row = createRow();
        rows.set(key, row);
      }
      row.paint(c, peak);
      liveKeys.add(key);
      order.push(row.tr);
    }
    for (const [k, row] of rows) {
      if (!liveKeys.has(k)) {
        if (hovering) {
          row.gone();
        } else {
          row.tr.remove();
          rows.delete(k);
        }
      }
    }
    const next = hovering
      ? [...tbody.children, ...order.filter((tr) => tr.parentNode !== tbody)]
      : order;
    next.forEach((tr, i) => {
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
    else renderTable(latest.queried);
  };

  const closeFailMsg = (e, what) => (e?.code === 'kernel_down'
    ? `内核未运行，无法${what}`
    : `${what}失败：${e?.message || '请稍后重试'}`);

  const mutate = async (fn) => {
    mutatingCount++;
    mutGen++;
    readSeq++;
    try {
      return await fn();
    } finally {
      if (--mutatingCount === 0 && ctx.alive()) await load();
    }
  };

  const syncAllRowButtons = () => {
    for (const row of rows.values()) row.syncButton();
  };

  const closeOne = async (c) => {
    const id = connId(c);
    if (!id || closing.has(id) || closingAll || !ctx.alive()) return;
    closing.add(id);
    syncCloseAll();
    syncAllRowButtons();
    try {
      await mutate(async () => {
        await closeConnection(id);
        if (!ctx.alive()) return;
        toast(`已断开 ${c.host || '该连接'}`);
      });
    } catch (e) {
      if (ctx.alive()) toast(closeFailMsg(e, '断开连接'));
    } finally {
      closing.delete(id);
      if (ctx.alive()) { syncCloseAll(); syncAllRowButtons(); }
    }
  };

  const closeAllBtn = h('button.danger', {
    type: 'button',
    title: '断开当前全部活跃连接，程序会自动重连',
    onclick: async () => {
      if (closingAll || writes.connections.size || !ctx.alive()) return;
      if (!confirm('断开当前全部活跃连接？程序会自动重连。')) return;
      closingAll = true;
      syncCloseAll();
      syncAllRowButtons();
      try {
        await mutate(async () => {
          await closeAllConnections();
          if (!ctx.alive()) return;
          toast('已断开全部活跃连接，程序会自动重连');
        });
      } catch (e) {
        if (ctx.alive()) toast(closeFailMsg(e, '全部断开'));
      } finally {
        closingAll = false;
        if (ctx.alive()) { syncCloseAll(); syncAllRowButtons(); }
      }
    },
  });
  const syncCloseAll = () => {
    closeAllBtn.disabled = closingAll || closing.size > 0 || writes.connections.size > 0;
    closeAllBtn.textContent = closingAll ? '正在断开…' : '全部断开';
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

  const renderTable = (queried = state.connQuery.trim()) => {
    const list = latest.connections || [];
    const total = Number(latest.total) || list.length;
    const suffix = state.connPaused ? '（已暂停）' : ' · 每 2 秒更新';
    if (!queried) {
      stat.textContent = list.length < total
        ? `已按流量展示前 ${list.length} 条 / 共 ${total} 条连接（输入关键词可查更多）${suffix}`
        : `共 ${total} 条活跃连接${suffix}`;
    } else if (latest.hostTruncated || latest.localTruncated) {
      const hostLimit = latest.hostTruncated ? '，后端最多返回前 100 条' : '';
      stat.textContent = `匹配「${queried}」当前展示 ${list.length} 条（域名命中 ${latest.hostTotal} 条${hostLimit}，应用/服务/规则按流量前 100 条匹配）${suffix}`;
    } else {
      stat.textContent = `匹配「${queried}」共 ${list.length} 条（域名按全部连接检索，应用/服务/规则按流量前 100 条匹配）${suffix}`;
    }
    errorWrap.hidden = true;
    if (list.length) {
      emptyCard.hidden = true;
      tableCard.hidden = false;
      paintRows(list);
    } else {
      hovering = false;
      for (const row of rows.values()) row.tr.remove();
      rows.clear();
      tableCard.hidden = true;
      emptyCard.hidden = false;
      emptyCard.replaceChildren(h('p.quiet.small', null, queried ? `没有包含「${queried}」的活跃连接` : '当前没有活跃连接'));
    }
  };

  const load = async () => {
    if (!ctx.alive() || mutatingCount > 0) return;
    const seq = ++readSeq;
    const startMutGen = mutGen;
    if (writes.connections.size) await Promise.all([...writes.connections]);
    const isCurrent = () => ctx.alive() && seq === readSeq && startMutGen === mutGen && mutatingCount === 0;
    if (!isCurrent()) return;
    syncCloseAll();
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
        latest = { connections: merged, queried: q, hostTotal,
          hostTruncated: hostTotal > hostItems.length, localTruncated: Number(allRes?.total) > allItems.length };
      }
      renderTable(q);
    } catch (e) {
      if (!isCurrent()) return;
      connError = e;
      renderError();
    }
  };

  const toolbar = h('section.card.toolbar.conn-toolbar', null,
    h('.row.tool-main', null,
      h('label.searchbox', null, h('i.ico.search', { 'aria-hidden': 'true' }), search),
      h('.row.tool-acts', null,
        pauseBtn,
        h('button.plain', { type: 'button', onclick: act(load) }, '刷新'),
        closeAllBtn)),
    stat);

  if (!ctx.alive()) return;
  body.replaceChildren(toolbar, viewWrap);
  await load();
  if (!ctx.alive()) return;
  onExternalWrite(ctx.alive, (slot) => {
    if (slot === 'connections' && mutatingCount === 0) load();
  });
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
    logScroll,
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
      initialized = true;
    } else {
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
  const qTab = hashQuery().get('tab');
  if (qTab && TABS.some((t) => t[0] === qTab)) state.tab = qTab;

  const tabBar = h('.row.spread.subtab-bar');
  const body = h('.sections');
  if (!isRoute(rt)) return;
  page.replaceChildren(tabBar, body);

  const switchTab = async (next) => {
    if (!isRoute(rt)) return;
    const st = nextSub();
    const ctx = { rt, sub: st, alive: () => isRoute(rt) && isSub(st) };
    state.tab = next;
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

  drawBar();
  await switchTab(state.tab);
}
