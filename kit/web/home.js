import { h, svg, api, act, toast, toggle, live, bytes, plain, refresh, currentRoute, isRoute, onRouteCleanup } from './core.js';
import { amount, bars, categoryBar, seg, ago } from './charts.js';
import { go, signal } from './switch.js';
import { cc, latency, delayOf, groupKind, testAll } from './proxies.js';
import { updateBanner } from './update.js';
import { regionCode } from './parse.js';
import { routePill } from './route.js';
import { setProxySwitch, selectGroup, testNodes, updateSubscriptions, onExternalWrite } from './ops.js';
import { openCommand, openPicker } from './command.js';

const MODES = [['rule', '规则'], ['global', '全局'], ['direct', '直连']];
const SPARK_N = 24;
const speedHistory = [];

export function pushSpeed(down, up) {
  const d = Math.max(0, Number(down) || 0);
  const u = Math.max(0, Number(up) || 0);
  speedHistory.push({ down: d, up: u });
  while (speedHistory.length > SPARK_N) speedHistory.shift();
  return speedHistory.length;
}

export function resetSpeedHistory() {
  speedHistory.length = 0;
}

export function getSpeedHistory() {
  return speedHistory.slice();
}

export function sparkline(list) {
  const W = 280, H = 74, pad = 6;
  const samples = Array.isArray(list) ? list : [];
  const realPeak = samples.reduce((m, p) => Math.max(m, Math.max(0, Number(p?.down) || 0), Math.max(0, Number(p?.up) || 0)), 0);
  const scaleMax = Math.max(1024, realPeak);
  const yAt = (v) => H - pad - (Math.max(0, Number(v) || 0) / scaleMax) * (H - pad * 2);
  let downPath, upPath, areaPath, dots = [];
  if (samples.length >= 2) {
    const xAt = (i) => pad + (i / (samples.length - 1)) * (W - pad * 2);
    const line = (key) => samples.map((p, i) => `${i ? 'L' : 'M'}${xAt(i).toFixed(1)} ${yAt(p[key]).toFixed(1)}`).join(' ');
    downPath = line('down');
    upPath = line('up');
    areaPath = `${downPath} L${xAt(samples.length - 1).toFixed(1)} ${(H - pad).toFixed(1)} L${xAt(0).toFixed(1)} ${(H - pad).toFixed(1)} Z`;
  } else if (samples.length === 1) {
    const yd = yAt(samples[0].down).toFixed(1);
    const yu = yAt(samples[0].up).toFixed(1);
    downPath = `M${pad} ${yd} L${W - pad} ${yd}`;
    upPath = `M${pad} ${yu} L${W - pad} ${yu}`;
    areaPath = `${downPath} L${W - pad} ${(H - pad).toFixed(1)} L${pad} ${(H - pad).toFixed(1)} Z`;
    dots = [
      svg('circle', { cx: W - pad, cy: yu, r: 2.5, fill: 'var(--terminus)' }),
      svg('circle', { cx: W - pad, cy: yd, r: 3, fill: 'var(--primary)' }),
    ];
  } else {
    const y0 = (H - pad).toFixed(1);
    downPath = `M${pad} ${y0} L${W - pad} ${y0}`;
    upPath = downPath;
    areaPath = '';
  }
  return h('.spark', null,
    svg('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none', role: 'img', 'aria-label': '实时下载与上传速率曲线' },
      svg('line', { x1: pad, y1: H / 2, x2: W - pad, y2: H / 2, class: 'spark-grid' }),
      areaPath && svg('path', { d: areaPath, class: 'spark-area' }),
      svg('path', { d: upPath, class: 'spark-up' }),
      svg('path', { d: downPath, class: 'spark-down' }),
      ...dots),
    h('.spark-legend', null,
      h('span', null, h('i.dot', { style: { '--c': 'var(--primary)' } }), '下载'),
      h('span', null, h('i.dot', { style: { '--c': 'var(--terminus)' } }), '上传'),
      h('span.quiet.small', null, '峰值 ' + bytes(realPeak) + '/秒')));
}

function heroCard(v, mutate) {
  const on = v.on;
  const chain = v.exit?.chain || [];
  const end = v.exit?.node || '';
  const code = regionCode(end, v.exit?.region);
  const wayLabel = v.way === 'system' ? '系统代理' : 'TUN 全局';
  const stateText = !v.running ? '内核未运行' : v.mode === 'direct' ? '直连模式' : on ? '代理运行中' : '代理已关闭';

  const setSwitch = (body) => mutate(() => setProxySwitch(body));

  const stops = [
    h('li', null, h('span', null, '本机'), h('small', null, wayLabel)),
    ...chain.slice(0, -1).map((g) => h('li', null, h('span', { title: g }, plain(g)), h('small', null, '策略组'))),
    end && h('li', null, h('span', { title: end }, plain(end)), h('small', null, code ? `${code} · 出口` : '最终出口')),
  ].filter(Boolean);

  return h('section.hero.liquid-glass' + (on ? '' : '.off'), null,
    h('.now', null,
      h('div', null,
        h('.lead', null,
          h('span.state', null, h('i', { 'aria-hidden': 'true' }), stateText)),
        h('b', null, on ? plain(end || '已开启') : (!v.running ? '等待内核启动' : v.mode === 'direct' ? '全部直连' : '已暂停代理')),
        (on && v.exit && v.exit.delay >= 0 || v.other_proxy) && h('.note', null,
          on && v.exit && signal(v.exit.delay),
          v.other_proxy && h('small.warn', null, '系统代理正指向：' + v.other_proxy))),
      h('.power', null,
        toggle(on, '代理总开关', (checked) => mutate(async () => {
          await setProxySwitch({ on: checked });
          toast(checked ? '已开启代理' : '已关闭代理');
        }), { class: 'switch big' }))),

    stops.length > 1 && h('ol.stops', null, stops),

    h('.hero-controls', null,
      h('.ctrl-group', null,
        seg(MODES, v.mode || 'rule', (mode) => setSwitch({ mode }), '代理模式'),
        seg([['tun', 'TUN 全局'], ...(v.can_system_proxy || v.way === 'system' ? [['system', '系统代理']] : [])], v.way, (way) => setSwitch({ way }), '接管方式'),
        h('label.dns-pill', { title: '开启后域名改走境外 DNS，可防 DNS 泄露' },
          h('span', null, '防 DNS 泄露'),
          toggle(v.dns_guard === 'on', '防 DNS 泄露', (checked) => mutate(async () => {
            await setProxySwitch({ dns_guard: checked });
            toast(checked ? '已开启防 DNS 泄露' : '已关闭防 DNS 泄露');
          })))),
      h('.ctrl-actions', null,
        h('button', { type: 'button', onclick: act(() => mutate(testAll)) }, h('i.ico.bolt', { 'aria-hidden': 'true' }), '测速'),
        h('button', {
          type: 'button',
          onclick: act(() => mutate(async () => {
            const r = await updateSubscriptions();
            toast(r.text);
          })),
        }, '更新订阅'),
        h('button.plain', { type: 'button', onclick: () => openCommand({ group: 'ops' }) }, '更多'))),

    v.choices?.length > 0 && h('.places', { role: 'group', 'aria-label': '快捷切线' },
      v.choices.map((c) => h('button', {
        type: 'button',
        'aria-pressed': String(!!c.now),
        onclick: act(() => mutate(async () => {
          const r = await go('/api/exit', 'POST', { to: c.key });
          if (r) toast('已切到 ' + c.label);
        })),
      },
      c.key !== 'auto' && cc(c.key),
      h('span', null, c.label),
      c.delay >= 0 && signal(c.delay)))));
}

function quickGroupsCard(groups, exitGroup, mutate, beginPicker, rt) {
  const shown = (groups || []).filter((g) => g.name !== exitGroup).slice(0, 6);
  return h('section.card.quick-groups', null,
    h('header', null,
      h('h2', null, '策略组快捷选线'),
      h('a.small', { href: '#/proxies' }, '全部节点 →')),
    !shown.length ? h('p.quiet.small', null, '暂无可在首页单独切换的策略组。')
      : h('.qg-grid', null, shown.map((g) => {
      const d = delayOf(g);
      const now = g.members.find((m) => m.name === g.now);
      const ok = g.members.filter((m) => m.delay > 0).length;
      const isAuto = g.type !== 'select';

      const cardBtn = h('button.qg-card', {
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
      h('span.qg-head', null,
        h('span.qg-name', { title: g.name }, plain(g.name)),
        isAuto && h('span.kind.auto', null, groupKind(g))),
      h('span.qg-now', null,
        routePill([g.now], { region: now?.region, via: false }),
        h('span.qg-tail', null, latency(d), h('i.ico.chevron', { 'aria-hidden': 'true' }))));

      const pingBtn = h('button.ping.qg-ping', {
        type: 'button',
        'aria-label': '测速 ' + plain(g.name),
        title: '测这一组延迟',
        onclick: act(() => mutate(async () => {
          const r = await testNodes({ group: g.name });
          toast(`${plain(g.name)}：${Object.keys(r.delays).length} 个可用`);
        })),
      }, h('i.ico.bolt', { 'aria-hidden': 'true' }));

      return h('.qg-item' + (isAuto ? '.is-auto' : ''), null, cardBtn, pingBtn);
    })));
}

function bentoLiveCard(l) {
  return h('section.card.bento-card', null,
    h('header', null,
      h('h2', null, '实时速率'),
      h('a.small', { href: '#/traffic?tab=connections' }, l.running ? `${l.connections} 条连接 →` : '连接监控 →')),
    l.running
      ? [
        h('.speed-pair', null,
          h('.tile', null, h('span.label', null, h('i.ico.down', { 'aria-hidden': 'true' }), '下载'), h('b.figure', null, amount(l.down, '/秒'))),
          h('.tile', null, h('span.label', null, h('i.ico.up', { 'aria-hidden': 'true' }), '上传'), h('b.figure', null, amount(l.up, '/秒')))),
        sparkline(speedHistory),
      ]
      : h('p.quiet.small', null, '代理未运行，开启后将展示实时下载与上传速率曲线'));
}

function bentoQuotaCard(q, onRefresh) {
  const subs = q?.subscriptions || [];
  if (!subs.length) {
    return h('section.card.bento-card', null,
      h('header', null, h('h2', null, '订阅余量'), h('a.small', { href: '#/import?tab=add' }, '导入订阅 →')),
      h('p.quiet.small', null, '还没有订阅信息。前往订阅页粘贴链接后，可在这里随时查看余量与到期天数'));
  }
  const s = subs[0];
  const day = s.expire && new Date(s.expire);
  const days = day && Math.ceil((day - Date.now()) / 864e5);
  const tone = s.level === 'out' ? 'bad' : s.total > 0 && s.left < s.total / 10 ? 'warn' : '';
  const share = s.total > 0 ? Math.max(0, Math.min(1, s.used / s.total)) : 0;
  return h('section.card.bento-card', null,
    h('header', null,
      h('h2', null, '订阅余量'),
      h('.row', null,
        h('button.plain', { type: 'button', onclick: onRefresh }, '刷新'),
        subs.length > 1 && h('a.small', { href: '#/import' }, `共 ${subs.length} 个`))),
    h('p.sub-name', { title: s.title }, h('b', null, s.title)),
    s.level === 'unknown'
      ? h('p.quiet.small', null, s.error ? '未读到余量：' + s.error : '该订阅未上报剩余流量')
      : [
        h('.speed-pair', null,
          h('.tile', null, h('span.label', null, s.total > 0 ? '还剩流量' : '已用流量'), h('b.figure' + (tone ? '.' + tone : ''), null, s.total > 0 ? amount(s.left) : amount(s.used))),
          day && h('.tile', null, h('span.label', null, '还剩天数'), h('b.figure' + (days <= 0 ? '.bad' : days <= 3 ? '.warn' : ''), null, days <= 0 ? '已到期' : [String(days), h('small', null, ' 天')]))),
        s.total > 0 && h('.meter' + (tone ? '.' + tone : ''), { role: 'img', 'aria-label': '已用 ' + Math.round(share * 100) + '%' },
          Array.from({ length: 10 }, (_, i) => h('i', { style: { '--f': Math.max(0, Math.min(1, share * 10 - i)) * 100 + '%' } }))),
        h('p.quiet.small', null, [s.total > 0 && `已用 ${bytes(s.used)} / ${bytes(s.total)}`, s.at && ago(s.at) + '更新'].filter(Boolean).join(' · ')),
      ]);
}

function bentoTodayCard(u) {
  return h('section.card.bento-card', null,
    h('header', null,
      h('h2', null, '今日流量'),
      h('a.small', { href: '#/traffic' }, '详细分析 →')),
    u?.bytes
      ? [
        h('.today-head', null,
          h('b.figure', null, amount(u.bytes)),
          h('span.quiet.small', null, `走代理 · 直连 ${bytes(u.direct)}`)),
        categoryBar(u.categories),
        bars(u.services, { tight: true, limit: 3 }),
      ]
      : h('p.quiet.small', null, '今天还没有走代理的流量记录'));
}

export async function home(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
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
  const bannerBox = h('div');
  const heroBox = h('div');
  const qgBox = h('div');
  const bentoBox = h('.bento');
  const liveSlot = h('div');
  const quotaSlot = h('div');
  const todaySlot = h('div');
  bentoBox.replaceChildren(liveSlot, quotaSlot, todaySlot);
  if (!alive()) return;
  page.replaceChildren(bannerBox, heroBox, qgBox, bentoBox);

  const drawHeroAndGroups = async (isCurrent) => {
    const [u, v, g] = await Promise.all([
      api('GET', '/api/update'),
      api('GET', '/api/switch'),
      api('GET', '/api/groups').catch(() => null),
    ]);
    if (!isCurrent()) return;
    refresh(bannerBox, [updateBanner(u, drawAll)]);
    refresh(heroBox, [heroCard(v, mutate)]);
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
      refresh(liveSlot, [bentoLiveCard(l)]);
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
    refresh(todaySlot, [bentoTodayCard(u)]);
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
