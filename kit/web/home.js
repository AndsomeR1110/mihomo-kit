import { h, svg, api, act, toast, toggle, live, bytes, plain, refresh, currentRoute, isRoute, onRouteCleanup } from './core.js';
import { seg } from './charts.js';
import { icon, signal, setText, exitColor, paintStatus } from './ferry.js';
import { go } from './switch.js';
import { latency, delayOf, groupKind, testAll } from './proxies.js';
import { updateBanner } from './update.js';
import { welcome } from './welcome.js';
import { msText } from './parse.js';
import { setProxySwitch, selectGroup, testNodes, updateSubscriptions, onExternalWrite } from './ops.js';
import { openCommand, openPicker } from './command.js';

const MODES = [['rule', '规则'], ['global', '全局'], ['direct', '直连']];
const SPARK_N = 24;
const speedHistory = [];

export function pushSpeed(down, up) {
  const d = Math.max(0, Number(down) || 0);
  const u = Math.max(0, Number(up) || 0);
  speedHistory.push({ down: d, up: u, time: Date.now() });
  while (speedHistory.length > SPARK_N) speedHistory.shift();
  return speedHistory.length;
}

export function resetSpeedHistory() {
  speedHistory.length = 0;
}

export function getSpeedHistory() {
  return speedHistory.slice();
}

export function sparkline(samples) {
  const W = 640, H = 200;
  const S = (tag, props, ...kids) => svg(tag, props, ...kids);
  const area = S('path', { fill: 'url(#speed-g)' });
  const down = S('path', { class: 'curve down' });
  const up = S('path', { class: 'curve up' });
  const graph = S('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none', 'aria-hidden': 'true' },
    S('defs', null, S('linearGradient', { id: 'speed-g', x1: 0, y1: 0, x2: 0, y2: 1 },
      S('stop', { offset: 0, style: 'stop-color:var(--primary);stop-opacity:.38' }),
      S('stop', { offset: 1, style: 'stop-color:var(--primary);stop-opacity:.04' }))),
    area, down, up);
  const downNum = h('b', { class: 'num' }), upNum = h('b', { class: 'num' });
  const when = h('span', { class: 'muted num' });
  const cursor = h('i', { class: 'speed-cursor', hidden: true });
  const plot = h('div', { class: 'speed-plot' }, graph, cursor);
  const el = h('article', { class: 'face speed', 'aria-label': '实时速率' },
    h('div', { class: 'speed-head' }, h('h2', null, '实时速率'), when),
    h('div', { class: 'speed-nums' },
      h('p', null, h('span', { class: 'key down' }, '下载'), downNum),
      h('p', null, h('span', { class: 'key up' }, '上传'), upNum)),
    plot);

  let scale = 0, hover = null;
  const curve = (pts) => pts.reduce((d, [x, y], i) => {
    if (!i) return `M${x} ${y}`;
    const [px, py] = pts[i - 1], mid = (px + x) / 2;
    return `${d} C${mid} ${py} ${mid} ${y} ${x} ${y}`;
  }, '');
  const rate = n => bytes(n) + '/秒';
  function numbers() {
    const n = samples.length;
    if (!n) return;
    const i = hover == null ? n - 1 : Math.max(0, Math.min(n - 1, Math.round(hover * (n - 1))));
    setText(downNum, rate(samples[i].down));
    setText(upNum, rate(samples[i].up));
    const ago = Math.round((samples.at(-1).time - samples[i].time) / 1000);
    setText(when, hover == null ? `${n === 1 ? "首次采样" : "近 " + Math.round((samples.at(-1).time - samples[0].time) / 1000) + " 秒"}，峰值 ${rate(Math.max(...samples.flatMap(s => [s.down, s.up])))}`
      : ago ? `${ago} 秒前` : '刚刚');
  }
  plot.addEventListener('pointermove', (e) => {
    const r = plot.getBoundingClientRect();
    hover = Math.max(0, Math.min(1, (e.clientX - r.left) / r.width));
    cursor.hidden = false;
    cursor.style.left = `${hover * 100}%`;
    numbers();
  });
  for (const type of ['pointerleave', 'pointercancel']) {
    plot.addEventListener(type, () => { hover = null; cursor.hidden = true; numbers(); });
  }

  function update() {
      const n = samples.length;
      if (!n) return;
      numbers();
      const top = Math.max(64 * 1024, ...samples.flatMap(s => [s.down, s.up])) * 1.12;
      scale = scale ? Math.max(top, scale + (top - scale) * .3) : top; // 冲高立即跟上，回落慢慢收
      const line = (k) => curve(samples.map((s, i) => [+(i / Math.max(1, n - 1) * W).toFixed(1), +(H - 2 - s[k] / scale * (H - 10)).toFixed(1)]));
      const d = line('down') + (n === 1 ? ' h640' : '');
      down.setAttribute('d', d);
      area.setAttribute('d', `${d} L${W} ${H} L0 ${H} Z`);
      up.setAttribute('d', line('up') + (n === 1 ? ' h640' : ''));
  }
  el.update = next => { samples = next; update(); };
  update();
  return el;
}


function chainView(v) {
  const path = v.exit?.chain || [];
  const group = path.slice(1, -1).map(plain).join(' › ') || plain(v.exit?.choice) || '—';
  const labels = ['本机', plain(v.exit?.group || path[0] || '默认出口'), group, plain(v.exit?.node || '—')];
  const d = 'M125 30 C250 30 250 14 375 14 S500 34 625 34 S750 18 875 18';
  return h('.chain', { style: { '--c': exitColor(v.exit?.choice || 'exit') } },
    svg('svg', { viewBox: '0 0 1000 48', width: '100%', height: 48, preserveAspectRatio: 'none', 'aria-hidden': 'true' },
      svg('defs', null, svg('linearGradient', { id: 'chain-g' },
        svg('stop', { offset: '0', 'stop-color': 'var(--primary)', 'stop-opacity': .45 }),
        svg('stop', { offset: '1', 'stop-color': 'var(--c)' }))),
      svg('path', { class: 'chain-line', stroke: 'url(#chain-g)', d }),
      svg('path', { class: 'chain-flow', pathLength: 100, d })),
    h('ol', { 'aria-label': '默认出口链路' }, labels.map((name, i) =>
      h('li', null, h('i', { style: { top: [30, 14, 34, 18][i] - 57 + 'px' } }), h('span.ell', { title: name }, name)))));
}

function heroCard(v, mutate, beginPicker, rt) {
  const on = v.on;
  const end = plain(v.exit?.node);
  const group = plain(v.exit?.chain?.at(-2) || v.exit?.group);
  const swap = h('button.btn', { type: 'button', 'aria-haspopup': 'dialog', onclick: () => {
    const done = beginPicker();
    openPicker({ anchor: swap, rt, title: '换线路', subtitle: '默认出口',
      items: v.choices.map(c => ({ ...c, name: c.label })), current: v.choices.find(c => c.now)?.key,
      onPick: (_, item) => mutate(async () => {
        if (await go('/api/exit', 'POST', { to: item.key })) toast('已切到 ' + item.name);
      }), onClose: done });
  } }, '换线路');
  const tun = v.way === 'tun';
  const way = toggle(tun, 'TUN 全局', checked => mutate(() => setProxySwitch({ way: checked ? 'tun' : 'system' })),
    { disabled: tun && !v.can_system_proxy });
  const control = (text, input) => h('label.pill.lg', null, text, input);
  return h('section.hero', null,
    h('.hero-copy.now', null,
      h('p.hero-state.lead', null, !v.running ? '内核未运行' : on ? '代理运行中 · 默认出口' : '代理已关闭',
        v.other_proxy && h('span.warn', null, ' · 系统代理指向 ' + v.other_proxy)),
      h('b.hero-exit.ell', { title: end }, !v.running ? '等待内核启动' : v.mode === 'direct' ? '全部直连' : on ? end || '已开启' : '已暂停代理'),
      h('.hero-line', null, signal(v.exit?.delay), h('span', null, msText(v.exit?.delay)), h('span', null, group), v.choices?.length > 0 && swap)),
    h('label.power.lg', { 'aria-checked': String(!!on) },
      toggle(on, '代理总开关', checked => mutate(async () => {
        await setProxySwitch({ on: checked });
        toast(checked ? '已开启代理' : '已关闭代理');
      })),
      h('span.power-text', null, on ? '已开启' : '已停用'), h('span.power-knob', null, icon('power'))),
    chainView(v),
    h('.hero-ctrl', null,
      seg(MODES, v.mode || 'rule', mode => mutate(() => setProxySwitch({ mode })), '代理模式'),
      control('TUN', way),
      control('防 DNS 泄露', toggle(v.dns_guard === 'on', '防 DNS 泄露', checked => mutate(() => setProxySwitch({ dns_guard: checked })))),
      h('.row.ctrl-actions', null,
        h('button.btn', { onclick: act(() => mutate(testAll)) }, h('i.ico.bolt'), '测速'),
        h('button.btn', { onclick: act(() => mutate(async () => toast((await updateSubscriptions()).text))) }, '更新订阅'),
        h('button.btn.ghost', { onclick: () => openCommand({ group: 'ops' }) }, '更多'))));
}

function quickGroupsCard(groups, exitGroup, mutate, beginPicker, rt) {
  const shown = (groups || []).filter((g) => g.name !== exitGroup);
  return h('section.groups.quick-groups', null,
    h('header', null,
      h('h2', null, '策略组'),
      h('a.small', { href: '#/proxies' }, '全部节点 →')),
    !shown.length ? h('p.quiet.small', null, '暂无可在首页单独切换的策略组。')
      : h('.qg-grid.strip', null, shown.map((g) => {
      const d = delayOf(g);
      const ok = g.members.filter((m) => m.delay > 0).length;
      const isAuto = g.type !== 'select';

      const cardBtn = h('button.qg-card.g-chip', {
        type: 'button',
        'aria-haspopup': 'dialog',
        'aria-expanded': 'false',
        'aria-label': `${plain(g.name)}，当前 ${plain(g.now)}`,
        onclick: () => {
          if (!isRoute(rt)) return;
          const endPicker = beginPicker();
          openPicker({
            anchor: cardBtn,
            rt,
            title: plain(g.name),
            subtitle: `${groupKind(g)} · 可用 ${ok}/${g.members.length}`,
            items: g.members,
            current: g.now,
            readonlyNote: isAuto ? `「${plain(g.name)}」由内核自动测速择优（可用 ${ok}/${g.members.length}），无需手动切换。` : '',
            onPick: async (name) => {
              await mutate(async () => {
                await selectGroup(g.name, name);
                toast(`${plain(g.name)} → ${plain(name)}`);
              });
            },
            footerActions: [
              {
                label: '测速本组',
                icon: 'bolt',
                onClick: () => mutate(async () => {
                  const r = await testNodes({ group: g.name });
                  toast(`${plain(g.name)}：${Object.keys(r.delays).length} 个可用`);
                }),
              },
              {
                label: '在节点页查看',
                onClick: () => { location.hash = '#/proxies'; },
              },
            ],
            onClose: () => {
              cardBtn.setAttribute('aria-expanded', 'false');
              endPicker();
            },
          });
          cardBtn.setAttribute('aria-expanded', 'true');
        },
      },
      h('span.g-name', null, h('span.qg-name.ell', { title: g.name }, plain(g.name)), isAuto && h('span.g-def', null, '自动')),
      h('span.qg-now', null, h('span.g-node.ell', { title: g.now }, plain(g.now)), latency(d)));
      return cardBtn;
    })));
}

function bentoQuotaCard(q, onRefresh) {
  const s = q?.subscriptions?.[0];
  const known = s && s.level !== 'unknown';
  const days = s?.expire && Math.ceil((new Date(s.expire) - Date.now()) / 864e5);
  const rest = known && s.total > 0 ? Math.max(0, Math.min(1, s.left / s.total)) : 0;
  return h('article.face.quota', null,
    rest > 0 && h('.water', { 'aria-hidden': 'true', style: { height: rest * 100 + '%' } },
      svg('svg', { viewBox: '0 0 100 10', preserveAspectRatio: 'none' }, svg('path', { d: 'M0 7C22 0 40 0 58 5S88 9 100 3V10H0Z' }))),
    h('.quota-in', null,
      h('.row.spread', null, h('h2', null, known && !s.total ? '已用流量' : '订阅余量'),
        h('button.plain.mini', { onclick: onRefresh }, '刷新')),
      known && h('b.big', null, bytes(s.total > 0 ? s.left : s.used)),
      h('p.muted', null, !s ? '暂无订阅信息' : !known ? s.error || '未上报剩余流量' :
        [s.title, s.total > 0 && '共 ' + bytes(s.total), days != null && (days > 0 ? days + ' 天后到期' : '已到期')].filter(Boolean).join(' · ')),
      !s && h('a.small', { href: '#/import?tab=add' }, '导入订阅 →')));
}

function bentoTodayCard(u, link) {
  const proxy = u?.bytes || 0, direct = u?.direct || 0;
  return h('article.face.today', null, h('.row.spread', null, h('h2', null, '今日流量'),
    h('a.small', { href: '#/traffic?tab=usage' }, '详细分析 →')),
    h('b.big', null, bytes(proxy + direct)),
    h('span.today-bar', null, h('i', { style: { width: 100 * proxy / (proxy + direct || 1) + '%' } })),
    h('p.today-split', null, '代理 ' + bytes(proxy) + ' · 直连 ' + bytes(direct)), link);
}

export async function home(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  const first = await api('GET', '/api/welcome').catch(() => null);
  if (!alive()) return;
  if (first?.show) return welcome(page, first, { alive, done: () => home(page, opts) });
  let readSeq = 0;
  let mutatingCount = 0;
  let mutGen = 0;
  let liveReadSeq = 0;
  let pickerSeq = 0;
  let activePickerId = null;
  let pickerNeedsRefresh = false;
  const canApply = (startMutGen) => alive() && startMutGen === mutGen && mutatingCount === 0;
  const redrawAfterWrite = async () => {
    if (!alive() || mutatingCount > 0) return;
    if (activePickerId != null) {
      pickerNeedsRefresh = true;
      return;
    }
    await drawAll().catch((err) => { if (alive()) toast(err.message); });
  };
  const beginPicker = () => {
    const id = activePickerId = ++pickerSeq;
    ++readSeq;
    return () => {
      if (activePickerId !== id) return;
      activePickerId = null;
      if (pickerNeedsRefresh) {
        pickerNeedsRefresh = false;
        redrawAfterWrite();
      }
    };
  };
  const mutate = async (fn) => {
    if (!alive()) return;
    mutatingCount++;
    mutGen++;
    readSeq++;
    try {
      await fn();
    } finally {
      --mutatingCount;
      await redrawAfterWrite();
    }
  };
  const bannerBox = h('.update-slot');
  const heroBox = h('.hero-slot');
  const qgBox = h('.groups-slot');
  const liveSlot = h('.live-slot');
  const plot = sparkline([]);
  const quotaSlot = h('.quota-slot');
  const todaySlot = h('.today-slot');
  const link = h('a.btn.sm', { href: '#/traffic?tab=connections' }, '实时连接 →');
  if (!alive()) return;
  page.replaceChildren(h('.ov', null, bannerBox, heroBox, h('.bento', null, liveSlot, quotaSlot, todaySlot, qgBox)));

  const drawHeroAndGroups = async (isCurrent) => {
    const [u, v, g] = await Promise.all([
      api('GET', '/api/updates').catch(() => null),
      api('GET', '/api/switch'),
      api('GET', '/api/groups').catch(() => null),
    ]);
    if (!isCurrent()) return;
    refresh(bannerBox, [updateBanner(u, drawAll)]);
    paintStatus(v);
    refresh(heroBox, [heroCard(v, mutate, beginPicker, rt)]);
    if (activePickerId == null) {
      refresh(qgBox, [g && quickGroupsCard(g.groups, v?.exit?.group || '', mutate, beginPicker, rt)]);
    }
  };

  const drawLive = async () => {
    if (!alive() || mutatingCount > 0) return;
    const seq = ++liveReadSeq, startMutGen = mutGen;
    const isCurrent = () => seq === liveReadSeq && canApply(startMutGen);
    try {
      const l = await api('GET', '/api/live');
      if (!isCurrent()) return;
      if (l.running) pushSpeed(l.down, l.up);
      link.textContent = l.running ? `实时连接 · ${l.connections ?? '—'} →` : '实时连接 →';
      if (l.running) plot.update(getSpeedHistory());
      if (!l.running || !liveSlot.contains(plot)) liveSlot.replaceChildren(l.running ? plot :
        h('article.face.speed.empty', null, '开启代理后显示实时下载与上传速率'));
      if (l.running && l.down > 0 && !globalThis.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches) {
        heroBox.querySelector('.chain-flow')?.animate?.([
          { strokeDashoffset: 14, opacity: 0 }, { opacity: .72 }, { strokeDashoffset: -100, opacity: 0 },
        ], { duration: 1200 });
      }
    } catch (err) {
      if (isCurrent()) throw err;
    }
  };

  const drawQuota = async (force = false) => {
    const q = await api(force ? 'POST' : 'GET', force ? '/api/quota/refresh' : '/api/quota');
    if (!alive()) return;
    refresh(quotaSlot, [bentoQuotaCard(q, act(() => drawQuota(true)))]);
  };

  const drawToday = async () => {
    const u = await api('GET', '/api/usage?range=today');
    if (!alive()) return;
    todaySlot.replaceChildren(bentoTodayCard(u, link));
  };

  const drawAll = async () => {
    if (!alive() || mutatingCount > 0) return;
    const seq = ++readSeq, startMutGen = mutGen;
    const isCurrent = () => seq === readSeq && canApply(startMutGen);
    try {
      await drawHeroAndGroups(isCurrent);
    } catch (err) {
      if (isCurrent()) throw err;
    }
  };

  onRouteCleanup(onExternalWrite(alive, (slot) => {
    if (slot === 'kernel' || slot === 'switch' || slot === 'subscription') {
      ++readSeq;
      redrawAfterWrite();
      if (slot === 'subscription') drawQuota(false).catch(() => {});
    }
  }));
  await Promise.all([drawAll(), drawLive(), drawQuota(), drawToday()]);
  if (!alive()) return;
  live(2000, drawLive, rt);
  live(6000, async () => {
    const focus = document.activeElement;
    const editing = page.contains(focus) && focus.closest('input, select, textarea, [contenteditable="true"]');
    if (activePickerId == null && !editing) await drawAll();
  }, rt);
  live(15000, () => Promise.all([drawQuota(false), drawToday()]), rt);
}
