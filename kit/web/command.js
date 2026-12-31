// 全局命令面板（⌘K / Ctrl+K）与锚定式策略组选线弹层
import { h, api, toast, plain, currentRoute, isRoute, onRouteCleanup } from './core.js';
import { PALETTES, MODES, choose } from './theme.js';
import { cc, latency, testAll, openPanel } from './proxies.js';
import { regionCode } from './parse.js';
import { go } from './switch.js';
import { checkAll } from './update.js';
import {
  setProxySwitch,
  selectGroup,
  reloadKernel,
  flushFakeIp,
  setAllowLan,
  updateSubscriptions,
  updateRuleProviders,
  closeAllConnections,
} from './ops.js';

const GROUP_LABELS = {
  route: '线路',
  toggle: '开关',
  ops: '运维',
  nav: '前往',
  look: '外观',
};
const GROUP_ORDER = ['route', 'toggle', 'ops', 'nav', 'look'];

const NAV_COMMANDS = [
  ['#/', '概览', '首页主控与快捷选线', 'gailan gl shouye sy home overview'],
  ['#/proxies', '节点', '策略组与全部节点测速', 'jiedian jd proxies nodes'],
  ['#/import', '订阅源', '查看余量、更新与编辑订阅', 'dingyue dy subscriptions providers'],
  ['#/import?tab=add', '导入订阅与节点', '全能粘贴导入与手动单节点', 'daoru dr import add paste'],
  ['#/import?tab=config', '配置与改动历史', '脱敏配置查看、安全编辑与撤销', 'peizhi pz config yaml history undo'],
  ['#/routes', '分流', '域名去向排查、服务分流与自定义规则', 'fenliu fl routes rules explain'],
  ['#/traffic?tab=usage', '流量分析', '按时间、分类、应用与出口统计', 'liuliang ll usage traffic stats'],
  ['#/traffic?tab=connections', '实时连接', '查看活跃连接与一键断开', 'lianjie lj connections active'],
  ['#/traffic?tab=logs', '实时日志', '内核与助手运行日志', 'rizhi rz logs kernel helper'],
  ['#/settings?tab=general', '常规与外观', '代理方式、助手与配色', 'shezhi sz settings general'],
  ['#/updates', '更新中心', '套件、内核、面板与规则集的更新和退回', 'gengxin gx updates upgrade kernel rollback'],
  ['#/rescue', '急救与体检', '一键诊断、修好代理、恢复直连、导出脱敏报告', 'jijiu jj tijian tj zhenduan xiufu rescue doctor checkup report help'],
  ['#/settings?tab=kernel', '内核与规则集', '局域网共享、重载、Fake-IP 与规则集', 'neihe nh kernel rule providers'],
  ['#/settings?tab=agent', 'Agent 与 MCP', 'AI 助手与 CLI 接入指南', 'agent mcp cli'],
];

const PALETTE_ALIAS = {
  'mist-atlas': 'wuzi qingtu wz mist atlas 雾紫',
  'terracotta-pine': 'chitao songyan ct terracotta pine 赤陶',
  'wisteria-sakura': 'ziteng yingwu zt wisteria sakura 紫藤',
  'sunset-lotus': 'wanzhao ouhe wz sunset lotus 晚照',
  'ginkgo-osmanthus': 'yinxing guiyue yx ginkgo 银杏',
  'amber-sand': 'chensha nuanyan cs amber sand 晨沙',
  'mother-of-pearl': 'luodian weixia ld pearl 螺钿',
  'transit-classic': 'tanhei xianlu th transit 炭黑',
};

const isMac = () => typeof navigator !== 'undefined' && /mac|iphone|ipad/i.test(navigator.platform || navigator.userAgent || '');

function matchesQuery(item, q) {
  if (!q) return true;
  const tokens = q.trim().toLowerCase().split(/\s+/).filter(Boolean);
  if (!tokens.length) return true;
  const hay = [item.title, item.sub, item.alias, GROUP_LABELS[item.group]].filter(Boolean).join(' ').toLowerCase();
  return tokens.every((t) => hay.includes(t));
}

let dialogEl = null;
let openCmdImpl = null;

export function openCommand(opts = {}) {
  if (openCmdImpl) return openCmdImpl(opts);
  return Promise.resolve();
}

export function mountCommand(bar, { show } = {}) {
  if (!bar) return null;
  const existing = document.getElementById('cmdTrigger');
  if (existing) return existing;

  const shortcut = isMac() ? '⌘K' : 'Ctrl K';
  const trigger = h('button.capsule.lg', {
    id: 'cmdTrigger',
    type: 'button',
    'aria-haspopup': 'dialog',
    'aria-controls': 'cmdDialog',
    'aria-label': `搜索或执行命令（${shortcut}）`,
    title: `搜索或执行命令（${shortcut}）`,
    onclick: () => openCommand(),
  },
  h('i.run-dot', { 'aria-hidden': 'true' }),
  h('span.cmd-hint.ell', null, '搜索或执行'),
  h('kbd.cmd-kbd', null, shortcut));

  const themeBtn = document.getElementById('themeTrigger');
  if (themeBtn && themeBtn.parentNode === bar) bar.insertBefore(trigger, themeBtn);
  else bar.insertBefore(trigger, bar.firstChild || null);

  const input = h('input.cmd-input', {
    type: 'search',
    autocomplete: 'off',
    spellcheck: false,
    placeholder: '搜索线路、开关、运维、页面或配色…',
    'aria-label': '搜索命令',
  });
  const filterRow = h('.cmd-chips');
  const listEl = h('.cmd-list', { role: 'listbox', 'aria-label': '命令列表' });
  const statusEl = h('.cmd-foot', null,
    h('span.quiet.small', null, '↑↓ 选择 · Enter 执行 · Esc 关闭'),
    h('span.quiet.small.cmd-count'));
  const countEl = statusEl.querySelector('.cmd-count');

  const dialog = h('dialog.cmd-dialog.glass-strong', { id: 'cmdDialog', 'aria-label': '全局命令面板' },
    h('.cmd-head', null,
      h('i.ico.search', { 'aria-hidden': 'true' }),
      input,
      h('button.plain.mini.cmd-esc', { type: 'button', onclick: () => closeDialog() }, '关闭')),
    filterRow,
    listEl,
    statusEl);
  dialogEl = dialog;
  document.body.append(dialog);

  let items = [];
  let renderedItems = [];
  let renderedButtons = [];
  let activeIdx = 0;
  let openGen = 0;
  let groupFilter = '';
  let running = false;

  const isOpen = () => Boolean(dialog.open);

  const closeDialog = () => {
    if (!dialog.open) return;
    ++openGen;
    if (typeof dialog.close === 'function') dialog.close();
    else dialog.open = false;
  };

  const navigate = (hash) => {
    closeDialog();
    if (location.hash === hash) {
      show?.();
    } else {
      location.hash = hash;
    }
  };

  const buildStaticItems = () => {
    const out = [];
    for (const [hash, title, sub, alias] of NAV_COMMANDS) {
      out.push({
        id: 'nav:' + hash,
        group: 'nav',
        title,
        sub,
        alias: 'qianwang go open ' + alias,
        run: () => navigate(hash),
      });
    }
    for (const [id, name, mood] of PALETTES) {
      out.push({
        id: 'pal:' + id,
        group: 'look',
        title: `配色：${name}`,
        sub: mood,
        alias: 'waiguan wg peise ps theme palette ' + (PALETTE_ALIAS[id] || id),
        run: () => { choose('palette', id); toast('已切换配色：' + name); },
      });
    }
    for (const [id, name] of MODES) {
      out.push({
        id: 'mode:' + id,
        group: 'look',
        title: `外观：${name}`,
        sub: '明暗显示模式',
        alias: 'waiguan wg mingan theme dark light auto ' + id,
        run: () => { choose('theme', id); toast('外观已设为：' + name); },
      });
    }
    return out;
  };

  const buildOpsItems = (kernelState) => {
    const lanOn = kernelState?.allow_lan === true;
    return [
      {
        id: 'op:test',
        group: 'ops',
        title: '全部节点测速',
        sub: '测试所有可用节点延迟',
        alias: 'cesu cs ping latency test all',
        run: testAll,
      },
      {
        id: 'op:subs',
        group: 'ops',
        title: '更新全部订阅',
        sub: '拉取所有 HTTP 订阅源最新节点',
        alias: 'gengxin gx dingyue dy update subscriptions',
        run: async () => { const r = await updateSubscriptions(); toast(r.text); },
      },
      {
        id: 'op:rules',
        group: 'ops',
        title: '更新全部规则集',
        sub: '刷新全部远程 HTTP 规则集',
        alias: 'gengxin gx guizeji gzj update rules providers',
        run: async () => { const r = await updateRuleProviders(); toast(r.text); },
      },
      {
        id: 'op:updates',
        group: 'ops',
        title: '检查更新',
        sub: '套件、内核、面板和规则集，打开更新中心',
        alias: 'gengxin gx jiancha jc shengji sj update upgrade kernel neihe center',
        run: async () => { location.hash = '#/updates'; await checkAll(); },
      },
      {
        id: 'op:reload',
        group: 'ops',
        title: '重载配置',
        sub: '先 mihomo -t 校验语法再热加载',
        alias: 'chongzai cz reload config kernel',
        run: async () => { await reloadKernel(); toast('配置校验通过，已热加载'); },
      },
      {
        id: 'op:fakeip',
        group: 'ops',
        title: '清理 Fake-IP 缓存',
        sub: '清除 DNS Fake-IP 映射缓存',
        alias: 'qingli ql fakeip dns flush cache',
        run: async () => { await flushFakeIp(); toast('已清理 Fake-IP 缓存'); },
      },
      {
        id: 'op:closeall',
        group: 'ops',
        title: '断开全部活跃连接',
        sub: '断开当前全部连接，程序会自动重连',
        alias: 'duankai dk quanbu close all connections',
        danger: true,
        run: async () => {
          if (!confirm('断开当前全部活跃连接？程序会自动重连。')) return;
          await closeAllConnections();
          toast('已断开全部活跃连接，程序会自动重连');
        },
      },
      {
        id: 'op:zashboard',
        group: 'ops',
        title: '打开进阶面板 zashboard',
        sub: '在新标签页打开原生 mihomo 控制台',
        alias: 'jinjie jj zashboard panel dashboard',
        run: async () => { await openPanel(); },
      },
      {
        id: 'toggle:lan',
        group: 'toggle',
        title: lanOn ? '关闭局域网共享' : '开启局域网共享',
        sub: lanOn ? '当前已开启：允许同局域网设备走混合端口' : '当前已关闭：开启后同局域网设备可使用代理',
        alias: 'juyuwang jyw lan allow_lan share',
        run: async () => {
          const next = !lanOn;
          if (next && !confirm('开启局域网共享？同一局域网内的设备将可通过混合端口使用代理。')) return;
          await setAllowLan(next);
          toast(next ? '已开启局域网共享' : '已关闭局域网共享');
        },
      },
    ];
  };

  const buildDynamicItems = (sw, groupsRes, kernelState) => {
    const out = [];
    if (sw) {
      for (const c of sw.choices || []) {
        out.push({
          id: 'exit:' + c.key,
          group: 'route',
          title: `切换默认出口：${c.label}`,
          sub: c.now ? '当前默认出口' : '切换全局默认国家 / 地区线路',
          code: c.key !== 'auto' ? c.key : '',
          delay: c.delay,
          active: !!c.now,
          alias: `xianlu xl qiehuan qh exit ${c.key} ${c.label}`,
          run: async () => {
            const r = await go('/api/exit', 'POST', { to: c.key });
            if (r) toast('已切到 ' + c.label);
          },
        });
      }
      out.push(
        {
          id: 'sw:on',
          group: 'toggle',
          title: sw.on ? '关闭代理总开关' : '开启代理总开关',
          sub: sw.on ? '当前代理运行中' : '当前已暂停代理',
          alias: 'daili dl kaiguan kg proxy toggle on off',
          run: async () => {
            await setProxySwitch({ on: !sw.on });
            toast(!sw.on ? '已开启代理' : '已关闭代理');
          },
        },
        {
          id: 'sw:mode:rule',
          group: 'toggle',
          title: '切到规则模式',
          sub: sw.mode === 'rule' ? '当前模式' : '按规则智能分流',
          active: sw.mode === 'rule',
          alias: 'guize gz rule mode moshi',
          run: async () => { await setProxySwitch({ mode: 'rule' }); toast('已切到规则模式'); },
        },
        {
          id: 'sw:mode:global',
          group: 'toggle',
          title: '切到全局模式',
          sub: sw.mode === 'global' ? '当前模式' : '所有流量走同一出口',
          active: sw.mode === 'global',
          alias: 'quanju qj global mode moshi',
          run: async () => { await setProxySwitch({ mode: 'global' }); toast('已切到全局模式'); },
        },
        {
          id: 'sw:mode:direct',
          group: 'toggle',
          title: '切到直连模式',
          sub: sw.mode === 'direct' ? '当前模式' : '全部网站直连',
          active: sw.mode === 'direct',
          alias: 'zhilian zl direct mode moshi',
          run: async () => { await setProxySwitch({ mode: 'direct' }); toast('已切到直连模式'); },
        },
        {
          id: 'sw:way:tun',
          group: 'toggle',
          title: '接管方式：TUN 全局',
          sub: sw.way === 'tun' ? '当前方式' : '所有程序统一接管',
          active: sw.way === 'tun',
          alias: 'tun quanju jieguan way',
          run: async () => { await setProxySwitch({ way: 'tun' }); toast('已切到 TUN 全局'); },
        },
        ...(sw.can_system_proxy || sw.way === 'system' ? [{
          id: 'sw:way:system',
          group: 'toggle',
          title: '接管方式：系统代理',
          sub: sw.way === 'system' ? '当前方式' : '仅浏览器与支持系统代理的应用走代理',
          active: sw.way === 'system',
          alias: 'xitong xt system proxy way',
          run: async () => { await setProxySwitch({ way: 'system' }); toast('已切到系统代理'); },
        }] : []),
        {
          id: 'sw:dns',
          group: 'toggle',
          title: sw.dns_guard === 'on' ? '关闭防 DNS 泄露' : '开启防 DNS 泄露',
          sub: sw.dns_guard === 'on' ? '当前已开启境外 DNS' : '开启后域名改走境外 DNS',
          alias: 'dns fangxielou fxl guard',
          run: async () => {
            const next = sw.dns_guard !== 'on';
            await setProxySwitch({ dns_guard: next });
            toast(next ? '已开启防 DNS 泄露' : '已关闭防 DNS 泄露');
          },
        },
      );
    }

    for (const g of groupsRes?.groups || []) {
      if (g.type !== 'select') continue;
      for (const m of g.members || []) {
        out.push({
          id: `grp:${g.name}:${m.name}`,
          group: 'route',
          title: plain(m.name),
          sub: `在 ${plain(g.name)} 里选用`,
          code: regionCode(m.name, m.region),
          delay: m.delay,
          active: m.name === g.now,
          alias: `jiedian jd xuanxian xx ${plain(g.name)} ${plain(m.name)} ${m.region || ''}`,
          run: async () => {
            await selectGroup(g.name, m.name);
            toast(`${plain(g.name)} → ${plain(m.name)}`);
          },
        });
      }
    }

    out.push(...buildOpsItems(kernelState));
    return out;
  };

  const renderChips = () => {
    const chips = [['', '全部'], ...GROUP_ORDER.map((k) => [k, GROUP_LABELS[k]])];
    filterRow.replaceChildren(...chips.map(([k, label]) =>
      h('button.chip', {
        type: 'button',
        'aria-pressed': String(groupFilter === k),
        onclick: () => { groupFilter = k; activeIdx = 0; renderChips(); renderList(); input.focus(); },
      }, label)));
  };

  const runItem = async (index, button) => {
    if (running || !isOpen() || index < 0 || index >= renderedItems.length
        || !button || renderedButtons[index] !== button || button.parentNode !== listEl) return;
    const item = renderedItems[index];
    running = true;
    closeDialog();
    try {
      await item.run();
    } catch (e) {
      toast(e?.message || '操作失败');
    } finally {
      running = false;
    }
  };

  const renderList = () => {
    const q = input.value;
    const matched = items.filter((it) => (!groupFilter || it.group === groupFilter) && matchesQuery(it, q));
    const limit = q.trim() || groupFilter ? 60 : 32;
    renderedItems = matched.slice(0, limit);
    renderedButtons = [];
    activeIdx = Math.min(Math.max(0, activeIdx), renderedItems.length - 1);
    const count = matched.length + ' 项命令';
    countEl.textContent = renderedItems.length < matched.length ? '显示 ' + renderedItems.length + ' / ' + count : count;

    if (!renderedItems.length) {
      listEl.replaceChildren(h('p.quiet.small.cmd-empty', null, `没有匹配「${q.trim()}」的命令`));
      return;
    }
    const nodes = [];
    let lastGroup = '';
    renderedItems.forEach((it, idx) => {
      if (it.group !== lastGroup) {
        lastGroup = it.group;
        nodes.push(h('div.cmd-group', { 'aria-hidden': 'true' }, GROUP_LABELS[it.group] || it.group));
      }
      const button = h('button.cmd-item' + (idx === activeIdx ? '.is-active' : '') + (it.danger ? '.is-danger' : ''), {
        type: 'button',
        role: 'option',
        'aria-selected': String(idx === activeIdx),
        onpointerenter: () => {
          if (activeIdx === idx || renderedButtons[idx] !== button) return;
          activeIdx = idx;
          syncActive();
        },
        onclick: () => runItem(idx, button),
      },
      it.code ? cc(it.code) : null,
      h('span.cmd-main', null,
        h('b', null, it.title),
        it.sub && h('small', null, it.sub)),
      h('span.cmd-tail', null,
        it.delay != null && it.delay >= 0 ? latency(it.delay) : null,
        it.active ? h('i.ico.check', { 'aria-hidden': 'true' }) : null));
      renderedButtons.push(button);
      nodes.push(button);
    });
    listEl.replaceChildren(...nodes);
    syncActive();
  };

  const syncActive = () => {
    renderedButtons.forEach((b, i) => {
      const on = i === activeIdx;
      b.className = 'cmd-item' + (on ? ' is-active' : '') + (renderedItems[i].danger ? ' is-danger' : '');
      b.setAttribute('aria-selected', String(on));
      if (on) b.scrollIntoView?.({ block: 'nearest' });
    });
  };

  input.addEventListener('input', () => { activeIdx = 0; renderList(); });
  input.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      if (renderedItems.length) { activeIdx = (activeIdx + 1) % renderedItems.length; syncActive(); }
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      if (renderedItems.length) { const n = renderedItems.length; activeIdx = (activeIdx - 1 + n) % n; syncActive(); }
    } else if (e.key === 'Enter') {
      e.preventDefault();
      runItem(activeIdx, renderedButtons[activeIdx]);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      closeDialog();
    }
  });

  dialog.addEventListener('click', (e) => {
    if (e.target === dialog) closeDialog();
  });

  dialog.addEventListener('cancel', (e) => {
    e.preventDefault();
    closeDialog();
  });

  openCmdImpl = async (opts = {}) => {
    const gen = ++openGen;
    groupFilter = opts.group && GROUP_LABELS[opts.group] ? opts.group : '';
    input.value = opts.query || '';
    activeIdx = 0;
    items = buildStaticItems();
    renderChips();
    renderList();

    if (!isOpen()) {
      if (typeof dialog.showModal === 'function') dialog.showModal();
      else dialog.open = true;
      if (dialog.animate && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
        const a = trigger.getBoundingClientRect(), b = dialog.getBoundingClientRect();
        dialog.animate([
          { transform: `translate(${a.left - b.left}px, ${a.top - b.top}px) scale(${a.width / b.width}, ${a.height / b.height})`, borderRadius: '60px' },
          { transform: 'none', borderRadius: '28px' },
        ], { duration: 340, easing: 'cubic-bezier(.2,.9,.25,1.05)' });
      }
    }
    input.focus?.();

    const [sw, groupsRes, kernelState] = await Promise.all([
      api('GET', '/api/switch').catch(() => null),
      api('GET', '/api/groups').catch(() => null),
      api('GET', '/api/kernel').catch(() => null),
    ]);
    if (gen !== openGen || !isOpen()) return;
    const dynamic = buildDynamicItems(sw, groupsRes, kernelState);
    const merged = [...dynamic, ...buildStaticItems()];
    const order = (g) => GROUP_ORDER.indexOf(g);
    merged.sort((a, b) => order(a.group) - order(b.group));
    items = merged;
    renderList();
  };

  document.addEventListener('keydown', (e) => {
    if (e.isComposing || e.keyCode === 229) return;
    if ((e.metaKey || e.ctrlKey) && !e.altKey && String(e.key || '').toLowerCase() === 'k') {
      e.preventDefault();
      if (isOpen()) closeDialog();
      else openCommand();
    }
  });

  return trigger;
}

// 首页策略组卡片复用的锚定式轻量搜索选线弹层
let activePickerCleanup = null;

export function closeActivePicker() {
  if (activePickerCleanup) {
    const fn = activePickerCleanup;
    activePickerCleanup = null;
    fn();
  }
}

export function openPicker({ anchor, rt = currentRoute(), title, subtitle, items = [], current = '', readonlyNote = '', onPick, footerActions = [], onClose } = {}) {
  if (!isRoute(rt)) return;
  closeActivePicker();

  const search = items.length > 8
    ? h('input.cmd-input.picker-search', {
      type: 'search',
      placeholder: `搜索 ${title || '节点'}（共 ${items.length} 项）…`,
      autocomplete: 'off',
      spellcheck: false,
      'aria-label': '搜索策略组成员',
    })
    : null;

  const list = h('.picker-list', { role: 'listbox', 'aria-label': (title || '策略组') + ' 成员' });
  let busy = false;
  let query = '';
  let closed = false;

  const close = () => {
    if (closed) return;
    closed = true;
    if (activePickerCleanup === close) activePickerCleanup = null;
    unregisterCleanup();
    document.removeEventListener('pointerdown', onOutside);
    document.removeEventListener('keydown', onKey);
    window.removeEventListener?.('resize', place);
    panel.remove();
    onClose?.();
  };

  const render = () => {
    const q = query.trim().toLowerCase();
    const filtered = q ? items.filter((m) => plain(m.name).toLowerCase().includes(q) || String(m.name || '').toLowerCase().includes(q)) : items;
    if (!filtered.length) {
      list.replaceChildren(h('p.quiet.small.cmd-empty', null, `未找到「${query.trim()}」`));
      return;
    }
    list.replaceChildren(...filtered.map((m) => {
      const on = (m.key ?? m.name) === current;
      const code = regionCode(m.name, m.region);
      return h('button.picker-item' + (on ? '.is-current' : ''), {
        type: 'button',
        role: 'option',
        'aria-selected': String(on),
        disabled: busy || Boolean(readonlyNote),
        onclick: async () => {
          if (closed || !isRoute(rt)) return;
          if (busy || readonlyNote || on) { if (on) close(); return; }
          busy = true;
          render();
          try {
            await onPick?.(m.name, m);
            close();
          } catch (err) {
            if (closed || !isRoute(rt)) return;
            busy = false;
            render();
            toast(err?.message || '切换失败');
          }
        },
      },
      cc(code),
      h('span.picker-name', { title: m.name }, plain(m.name)),
      h('span.cmd-tail', null,
        m.delay != null && m.delay >= 0 ? latency(m.delay) : null,
        on ? h('i.ico.check', { 'aria-hidden': 'true' }) : null));
    }));
  };

  if (search) {
    search.addEventListener('input', () => { query = search.value; render(); });
  }

  const footer = footerActions.length
    ? h('.picker-foot', null, footerActions.map(({ label, icon, onClick }) =>
      h('button.mini.plain', {
        type: 'button',
        onclick: async () => {
          if (closed || !isRoute(rt)) return;
          close();
          try { await onClick?.(); } catch (err) { toast(err?.message || '操作失败'); }
        },
      }, icon ? h('i.ico.' + icon, { 'aria-hidden': 'true' }) : null, label)))
    : null;

  const panel = h('.group-picker.glass-strong', { role: 'dialog', 'aria-label': `${title || '策略组'} 选线` },
    h('.picker-head', null,
      h('div', null, h('b', null, title || ''), subtitle && h('small', null, subtitle)),
      h('button.plain.mini', { type: 'button', 'aria-label': '关闭选线面板', onclick: close }, '关闭')),
    readonlyNote && h('p.picker-note.small', null, readonlyNote),
    search && h('.picker-search-wrap', null, h('i.ico.search', { 'aria-hidden': 'true' }), search),
    list,
    footer);

  render();
  document.body.append(panel);

  const place = () => {
    const vw = document.documentElement?.clientWidth || window.innerWidth || 1100;
    const vh = window.innerHeight || 800;
    const w = Math.min(340, vw - 24);
    panel.style.width = w + 'px';
    if (anchor && typeof anchor.getBoundingClientRect === 'function') {
      const r = anchor.getBoundingClientRect();
      const left = Math.max(12, Math.min(r.left, vw - w - 12));
      const below = Math.max(12, Math.min(vh - 12, r.bottom + 8));
      const above = Math.max(12, Math.min(vh - 12, r.top - 8));
      const openBelow = vh - 12 - below >= 220 || vh - below >= above;
      panel.style.left = left + 'px';
      panel.style.maxHeight = Math.min(380, openBelow ? vh - 12 - below : above - 12) + 'px';
      panel.style.top = (openBelow ? below : above - panel.getBoundingClientRect().height) + 'px';
    }
  };
  place();

  const onOutside = (e) => {
    if (!panel.contains(e.target) && (!anchor || !anchor.contains(e.target))) close();
  };
  const onKey = (e) => {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      close();
      if (isRoute(rt)) anchor?.focus();
    }
  };

  document.addEventListener('pointerdown', onOutside);
  document.addEventListener('keydown', onKey);
  window.addEventListener?.('resize', place);
  activePickerCleanup = close;
  const unregisterCleanup = onRouteCleanup(close);

  if (search) search.focus?.();
  return { panel, close };
}

export function isCommandOpen() {
  return Boolean(dialogEl?.open);
}
