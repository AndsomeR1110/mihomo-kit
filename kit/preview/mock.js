// 预览和截图用的假助手：接管 fetch，用编出来的数据回答，不连内核、不连网络。正式页面里没有它。
(() => {
  const day = (n) => { const d = new Date(); d.setDate(d.getDate() - n); return new Date(d - d.getTimezoneOffset() * 6e4).toISOString().slice(0, 10); };
  let seed = 7;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const S = {
    chatgpt: ['ChatGPT / GPT', 'ai', ['chatgpt.com', 'oaiusercontent.com'], 'Chrome', '🇺🇸 美国 02'],
    claude: ['Claude', 'ai', ['claude.ai', 'anthropic.com'], 'Claude', '🇺🇸 美国 02'],
    gemini: ['Gemini / Google AI', 'ai', ['gemini.google.com'], 'Chrome', '🇺🇸 美国 02'],
    cursor: ['Cursor', 'ai', ['cursor.sh', 'api2.cursor.sh'], 'Cursor', '🇺🇸 美国 02'],
    youtube: ['YouTube', 'video', ['googlevideo.com', 'ytimg.com'], 'Chrome', '🇭🇰 香港 01'],
    netflix: ['Netflix', 'video', ['nflxvideo.net'], 'Edge', '🇸🇬 新加坡 01'],
    google: ['Google', 'web', ['google.com', 'gstatic.com'], 'Chrome', '🇭🇰 香港 01'],
    github: ['GitHub', 'dev', ['github.com', 'githubusercontent.com'], 'Git', '🇭🇰 香港 01'],
    x: ['X / Twitter', 'social', ['x.com', 'twimg.com'], 'Chrome', '🇯🇵 日本 01'],
    telegram: ['Telegram', 'social', ['t.me'], 'Telegram', '🇭🇰 香港 01'],
    steam: ['Steam', 'game', ['steamcontent.com'], 'Steam', 'DIRECT'],
    bilibili: ['哔哩哔哩', 'video', ['bilivideo.com'], 'Edge', 'DIRECT'],
    'cat:other': ['其他网站', 'other', ['reuters.com', 'zlibrary.example'], 'Chrome', '🇭🇰 香港 01'],
    microsoft: ['Microsoft / VS Code', 'web', ['microsoft.com'], 'VS Code', '🇭🇰 香港 01'],
  };
  const W = { chatgpt: 90, claude: 160, gemini: 30, cursor: 60, youtube: 900, netflix: 260, google: 70, github: 120, x: 80, telegram: 45, steam: 700, bilibili: 500, 'cat:other': 60, microsoft: 25 };
  const BUSY = [0.5, 0.2, 0, 0, 0, 0, 0, 0.1, 0.4, 0.9, 1, 0.8, 0.5, 0.7, 1, 1, 0.9, 0.8, 0.6, 1, 1.6, 2, 1.8, 1.1];
  const rows = [];
  const nowH = new Date().getHours();
  for (let d = 0; d < 30; d++) for (let hr = 0; hr < 24; hr++) for (const k in S) {
    if (d === 0 && hr > Math.max(nowH, 21)) continue;
    const video = S[k][1] === 'video' || k === 'steam';
    if (rnd() > (video ? 0.32 : 0.7)) continue;
    const b = Math.round(W[k] * BUSY[hr] * rnd() * 0.55 * 1048576);
    if (b) rows.push({ day: day(d), h: hr, k, up: Math.round(b * 0.06), down: b, node: S[k][4], app: S[k][3] });
  }
  const CAT = { ai: 'AI', video: '视频', web: '搜索与常用网站', social: '社交', dev: '开发', game: '游戏', update: '下载与更新', ip: 'IP 直连', other: '其他' };
  const REG = [['HK', /香港/], ['US', /美国/], ['SG', /新加坡/], ['JP', /日本/], ['TW', /台湾/]];
  const group = (list, key, extra) => {
    const m = new Map();
    for (const r of list) { const k = key(r), t = m.get(k) || { key: k, up: 0, down: 0, bytes: 0 }; t.up += r.up; t.down += r.down; t.bytes += r.up + r.down; m.set(k, t); }
    const all = [...m.values()].reduce((a, t) => a + t.bytes, 0) || 1;
    return [...m.values()].map((t) => ({ ...t, share: t.bytes / all, ...extra(t.key) })).sort((a, b) => b.bytes - a.bytes);
  };
  const svc = (k) => ({ label: S[k][0], category: S[k][1], category_label: CAT[S[k][1]], sites: S[k][2], apps: [S[k][3]] });
  const via = (q) => { const v = q.get('via') || 'proxy'; return (r) => v === 'all' || (r.node === 'DIRECT') === (v === 'direct'); };
  const span = (q) => { const r = q.get('range') || 'today'; return { today: [day(0), day(0)], yesterday: [day(1), day(1)], '7d': [day(6), day(0)], '30d': [day(29), day(0)], month: [day(new Date().getDate() - 1), day(0)] }[r] || r.split('..').concat(r).slice(0, 2); };
  const bar = (key, list) => { const by = {}; for (const r of list) { const c = S[r.k][1]; by[c] = (by[c] || 0) + r.up + r.down; } return { key, bytes: Object.values(by).reduce((a, b) => a + b, 0), by }; };
  function usage(q) {
    const [from, to] = span(q);
    const inR = rows.filter((r) => r.day >= from && r.day <= to), list = inR.filter(via(q));
    const sum = (f) => inR.filter(f).reduce((a, r) => a + r.up + r.down, 0);
    const out = { from, to, via: q.get('via') || 'proxy', bytes: list.reduce((a, r) => a + r.up + r.down, 0), proxy: sum((r) => r.node !== 'DIRECT'), direct: sum((r) => r.node === 'DIRECT'), untracked: 0,
      services: group(list, (r) => r.k, svc), categories: group(list, (r) => S[r.k][1], (k) => ({ label: CAT[k] })), apps: group(list, (r) => r.app, (k) => ({ label: k })),
      exits: group(list, (r) => r.node, (k) => ({ label: k === 'DIRECT' ? '直连' : k, region: (REG.find((x) => x[1].test(k)) || [''])[0] })) };
    if (from === to) out.hours = [...Array(24)].map((_, h) => bar(String(h).padStart(2, '0'), list.filter((r) => r.h === h)));
    else out.days = [...new Set(rows.map((r) => r.day))].filter((d) => d >= from && d <= to).sort().map((d) => bar(d, list.filter((r) => r.day === d)));
    return out;
  }
  function timeline(q) {
    const [d] = span(q), list = rows.filter((r) => r.day === d).filter(via(q));
    return { day: d, hours: [...Array(24)].map((_, i) => 23 - i).map((h) => { const l = list.filter((r) => r.h === h); return { hour: h, bytes: l.reduce((a, r) => a + r.up + r.down, 0), items: group(l, (r) => r.k, svc) }; }).filter((m) => m.bytes) };
  }

  const GB = 1024 ** 3;
  const st = window.kitMock = {
    kernel: { running: true, version: 'v1.19.32', mode: 'rule', tun: true, mixed_port: 7897, chain: ['默认出口', '香港组', '🇭🇰 香港 01'], delay: 86 },
    update: { current: '1.2.0', latest: '1.3.0', available: true, notify: true, date: '2026-12-22', size: 14e6, state: 'idle', supported: true, checked_at: new Date(), notes: '- 新增：节点网格专页、一键测速与订阅导入\n- 改进：首页内置代理模式、接管方式与策略组快捷选线\n- 修复：换网后偶尔要等半分钟才能上网' },
    parts: [
      { id: 'kernel', name: 'mihomo 内核', current: '1.19.32', latest: '1.19.36', available: true, notify: true, source: 'signed', date: '2026-12-24', size: 16e6, state: 'idle', checked_at: new Date(), notes: '- 修复：Windows 上换网络后偶尔要等很久\n- 改进：DNS 缓存', previous: '1.19.30',
        last: { ok: false, from: '1.19.32', to: '1.19.35', rolled_back: true, error: '新内核 30 秒内没有就绪', at: new Date(Date.now() - 2 * 864e5) } },
      { id: 'panel', name: '网页面板 zashboard', current: '3.2.0', latest: '3.2.0', available: false, notify: false, state: 'idle', checked_at: new Date(), previous: '3.1.0', last: { ok: true, from: '3.1.0', to: '3.2.0', at: new Date(Date.now() - 5 * 864e5) } },
      { id: 'rules', name: '规则集', current: '2026-12-29 06:10', latest: '2026-12-31 06:12', available: true, notify: false, state: 'idle', checked_at: new Date() },
    ],
    settings: { update_check: true, autostart: true, usage_record: true, usage_sites: true, usage_days: 90, port: 9098 },
    quota: { subscriptions: [
      { id: 'nodes', title: '星云专线 · 主订阅', used: 37.6 * GB, total: 100 * GB, left: 62.4 * GB, expire: new Date(Date.now() + 14 * 864e5), estimated: true, at: new Date(Date.now() - 2e4), page: 'https://panel.example.com/', level: 'ok' },
      { id: 'backup', title: '自建落地节点池', used: 4.2 * GB, total: 50 * GB, left: 45.8 * GB, expire: new Date(Date.now() + 26 * 864e5), estimated: false, at: new Date(Date.now() - 8e5), level: 'ok' },
    ] },
    routes: {},
  };
  st.usage = usage; st.day = day; st.S = S;
  const R = st.routes;

  const earlier = (minutes) => new Date(Date.now() - minutes * 6e4).toISOString();
  let subscriptions = st.quota.subscriptions.map((s, i) => ({
    ...s, name: s.id, type: 'http', vehicle_type: 'HTTP', count: i ? 24 : 86,
    url_host: i ? 'https://relay.example.net/•••' : 'https://sub.example.com/•••',
    interval: i ? 7200 : 3600, updated_at: earlier(i ? 42 : 12),
  }));
  const ruleProviders = [
    { name: 'ai', behavior: 'domain', vehicle_type: 'HTTP', format: 'mrs', rule_count: 184, updated_at: earlier(16) },
    { name: 'cn', behavior: 'domain', vehicle_type: 'HTTP', format: 'mrs', rule_count: 64312, updated_at: earlier(23) },
    { name: 'cn-ip', behavior: 'ipcidr', vehicle_type: 'HTTP', format: 'mrs', rule_count: 9156, updated_at: earlier(23) },
    { name: 'dev', behavior: 'classical', vehicle_type: 'HTTP', format: 'yaml', rule_count: 308, updated_at: earlier(35) },
    { name: 'lan', behavior: 'ipcidr', vehicle_type: 'File', format: 'yaml', rule_count: 34, updated_at: earlier(135) },
    { name: 'youtube', behavior: 'domain', vehicle_type: 'HTTP', format: 'text', rule_count: 521, updated_at: earlier(46) },
  ];
  st.fakeIpCache = new Map([['claude.ai', '198.18.0.42']]);
  const mockError = (code, message, status = 400) => Object.assign(new Error(message), { code, status });
  const requireKernel = () => {
    if (!st.kernel.running) throw mockError('kernel_down', '内核未运行', 503);
  };
  const quotaView = () => ({ subscriptions: subscriptions.map(({ name, title, used, total, left, expire, estimated, at, page, level, error }) =>
    ({ id: name, title, used, total, left, expire, estimated, at, page, level, error })) });

  // ---- 策略组与节点 ----
  const NODES = {
    HK: ['🇭🇰 香港 01 · IEPL', '🇭🇰 香港 02 · BGP', '🇭🇰 香港 03 · 轻量', '🇭🇰 香港 04 · 备用'],
    JP: ['🇯🇵 日本 01 · 东京', '🇯🇵 日本 02 · 大阪', '🇯🇵 日本 03 · IIJ'],
    SG: ['🇸🇬 新加坡 01 · 狮城', '🇸🇬 新加坡 02 · 微软'],
    US: ['🇺🇸 美国 01 · 圣何塞', '🇺🇸 美国 02 · 洛杉矶', '🇺🇸 美国 03 · 家宽'],
    TW: ['🇹🇼 台湾 01 · 台北', '🇹🇼 台湾 02 · 彰化'],
  };
  const LABEL = { auto: '自动选最快', HK: '香港', TW: '台湾', JP: '日本', SG: '新加坡', US: '美国' };
  const DELAY = {
    '🇭🇰 香港 01 · IEPL': 48, '🇭🇰 香港 02 · BGP': 86, '🇭🇰 香港 03 · 轻量': 176, '🇭🇰 香港 04 · 备用': 512,
    '🇯🇵 日本 01 · 东京': 71, '🇯🇵 日本 02 · 大阪': 94, '🇯🇵 日本 03 · IIJ': 138,
    '🇸🇬 新加坡 01 · 狮城': 112, '🇸🇬 新加坡 02 · 微软': 224,
    '🇺🇸 美国 01 · 圣何塞': 188, '🇺🇸 美国 02 · 洛杉矶': 164, '🇺🇸 美国 03 · 家宽': 486,
    '🇹🇼 台湾 01 · 台北': 0, '🇹🇼 台湾 02 · 彰化': 0,
    DIRECT: -1,
  };
  const ALL_NODES = Object.values(NODES).flat();
  const groupDefs = [
    { name: '默认出口', type: 'select', now: '香港组', members: ['香港组', '日本组', '新加坡组', '美国组', '自动选择', '台湾组', 'DIRECT'] },
    { name: '香港组', type: 'select', now: '🇭🇰 香港 01 · IEPL', members: NODES.HK },
    { name: '美国组', type: 'select', now: '🇺🇸 美国 02 · 洛杉矶', members: NODES.US },
    { name: '日本组', type: 'auto', now: '🇯🇵 日本 01 · 东京', members: NODES.JP },
    { name: '新加坡组', type: 'select', now: '🇸🇬 新加坡 01 · 狮城', members: NODES.SG },
    { name: 'Claude', type: 'select', now: '美国组', members: ['美国组', '日本组', '新加坡组', '默认出口', ...NODES.US, ...NODES.JP] },
    { name: '台湾组', type: 'select', now: '🇹🇼 台湾 01 · 台北', members: NODES.TW },
  ];
  const groupMap = () => Object.fromEntries(groupDefs.map((g) => [g.name, g]));
  const isGroup = (n) => groupDefs.some((g) => g.name === n);
  const resolveNode = (name, depth = 0) => {
    if (depth > 6) return name;
    const g = groupMap()[name];
    return g ? resolveNode(g.now, depth + 1) : name;
  };
  const resolveChain = (start) => {
    const chain = [start];
    let cur = start;
    for (let i = 0; i < 6; i++) {
      const g = groupMap()[cur];
      if (!g) break;
      chain.push(g.now);
      cur = g.now;
    }
    return chain;
  };
  const reg = (n) => Object.keys(NODES).find((k) => NODES[k].includes(n)) || (REG.find((x) => x[1].test(n)) || [''])[0];
  const delayOf = (name) => {
    const end = resolveNode(name);
    return end in DELAY ? DELAY[end] : -1;
  };

  let changeSeq = 10;
  let importSeq = 0;
  const makeChange = (what, by, snap = null, at = new Date()) => ({
    id: String(++changeSeq),
    at,
    by,
    what,
    undone: false,
    before: snap?.before ?? null,
    after: snap?.after ?? null,
    routeSnap: snap?.routeSnap ?? null,
    subsSnap: snap?.subsSnap ?? (snap?.before == null ? null : subscriptions.map((s) => ({ ...s }))),
  });

  const sw = st.sw = {
    on: true, way: 'tun', tun: true, system_proxy: false, mode: 'rule', guard: 'off', to: 'HK',
    custom: { claude: 'US' },
    sites: [['example-school.edu', 'direct'], ['process:Telegram.exe', 'SG']],
    changes: [],
  };
  const toGroupName = (k) => k === 'auto' ? '自动选择' : (LABEL[k] ? LABEL[k] + '组' : k);
  const best = (k) => {
    if (k === 'auto') return '🇭🇰 香港 01 · IEPL';
    const g = groupMap()[toGroupName(k)];
    if (g) return resolveNode(g.name);
    return (NODES[k] || [])[0] || '🇭🇰 香港 01 · IEPL';
  };
  const choices = () => ['auto', 'HK', 'JP', 'SG', 'US', 'TW'].map((k) => ({ key: k, label: LABEL[k], nodes: k === 'auto' ? ALL_NODES.length : NODES[k].length, delay: delayOf(best(k)), now: sw.to === k }));
  const view = () => {
    const chain = sw.to === 'auto' ? ['默认出口', '自动选择', best('auto')] : resolveChain('默认出口');
    const end = chain[chain.length - 1];
    const tun = 'tun' in sw ? !!sw.tun : (sw.on && sw.way === 'tun');
    const sys = 'system_proxy' in sw ? !!sw.system_proxy : (sw.on && sw.way === 'system');
    return {
      running: st.kernel.running, on: (tun || sys) && sw.mode !== 'direct', way: sw.way, tun,
      system_proxy: sys, can_system_proxy: true, mode: sw.mode, dns_guard: sw.guard, choices: choices(),
      exit: { group: '默认出口', choice: sw.to, node: end, region: reg(end), delay: delayOf(end), chain },
    };
  };
  const down = (b) => { if (b.to === 'TW' && !b.force) { const e = new Error('「台湾」的节点现在都连不上，没有切过去'); e.code = 'region_down'; throw e; } };

  // ---- 脱敏示例 config.yaml ----
  let configText = `mixed-port: 7897
allow-lan: false
mode: rule
log-level: info
external-controller: 127.0.0.1:9097
secret: 〈已隐藏〉

tun:
  enable: true
  stack: mixed
  auto-route: true
  auto-detect-interface: true
  dns-hijack:
    - any:53

dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query

proxy-providers:
  nodes:
    type: http
    url: 〈已隐藏〉
    interval: 3600
    path: ./providers/nodes.yaml
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
      interval: 300

proxy-groups:
  - name: 默认出口
    type: select
    proxies: [香港组, 日本组, 新加坡组, 美国组, 自动选择, 台湾组, DIRECT]
  - name: 香港组
    type: select
    use: [nodes]
    filter: "香港|HK"
  - name: 美国组
    type: select
    use: [nodes]
    filter: "美国|US"
  - name: 日本组
    type: url-test
    use: [nodes]
    filter: "日本|JP"
    interval: 300
  - name: Claude
    type: select
    proxies: [美国组, 日本组, 新加坡组, 默认出口]

rules:
  - DOMAIN-SUFFIX,example-school.edu,DIRECT
  - PROCESS-NAME,Telegram.exe,新加坡组
  - DOMAIN-SUFFIX,claude.ai,Claude
  - DOMAIN-SUFFIX,anthropic.com,Claude
  - RULE-SET,ai,美国组
  - RULE-SET,cn,DIRECT
  - MATCH,默认出口`;

  function renderProviders(text, providers) {
    const entries = providers.map((s) => {
      const key = /^[a-zA-Z0-9_-]+$/.test(s.name) ? s.name : JSON.stringify(s.name);
      return `  ${key}:\n    type: ${s.type}\n    url: 〈已隐藏〉\n    interval: ${s.interval}`;
    });
    const block = entries.length ? 'proxy-providers:\n' + entries.join('\n') : 'proxy-providers: {}';
    return text.replace(/^proxy-providers:[^\n]*(?:\n +[^\n]*)*/m, block);
  }
  configText = renderProviders(configText, subscriptions);

  sw.changes = [
    makeChange('Claude 单独走 美国组', '网页', { before: configText, after: configText, routeSnap: { custom: {}, sites: [['example-school.edu', 'direct'], ['process:Telegram.exe', 'SG']] } }, new Date(Date.now() - 12 * 6e4)),
    makeChange('导入 1 条订阅链接，新增 14 个节点', '网页', null, new Date(Date.now() - 49 * 6e4)),
    makeChange('加上国家 / 地区分组：日本、新加坡、台湾', 'Claude Code', { before: configText, after: configText }, new Date(Date.now() - 86 * 6e4)),
  ];

  function sliceSection(text, sec) {
    if (!sec) return text;
    const lines = text.split('\n');
    const start = lines.findIndex((l) => l.startsWith(sec + ':'));
    if (start < 0) throw Object.assign(new Error(`config.yaml 里没有顶层的 ${sec} 段`), { code: 'no_section' });
    let end = lines.length;
    for (let i = start + 1; i < lines.length; i++) {
      if (/^[a-zA-Z0-9_-]+:/.test(lines[i])) { end = i; break; }
    }
    return lines.slice(start, end).join('\n').trimEnd();
  }

  // ---- 实时连接与日志 ----
  let connTick = 0;
  let connections = [
    { host: 'rr4---sn-ogueln7z.googlevideo.com', service: 'YouTube', category: 'video', app: 'Chrome', chain: ['默认出口', '香港组', '🇭🇰 香港 01 · IEPL'], rule: 'RuleSet,youtube', up: 412000, down: 48200000 },
    { host: 'claude.ai', service: 'Claude', category: 'ai', app: 'Claude', chain: ['Claude', '美国组', '🇺🇸 美国 02 · 洛杉矶'], rule: 'DomainSuffix,claude.ai', up: 184000, down: 3420000 },
    { host: 'api2.cursor.sh', service: 'Cursor', category: 'ai', app: 'Cursor', chain: ['默认出口', '美国组', '🇺🇸 美国 02 · 洛杉矶'], rule: 'RuleSet,ai', up: 520000, down: 2150000 },
    { host: 'github.com', service: 'GitHub', category: 'dev', app: 'Git', chain: ['默认出口', '香港组', '🇭🇰 香港 01 · IEPL'], rule: 'RuleSet,dev', up: 680000, down: 9840000 },
    { host: 'api.telegram.org', service: 'Telegram', category: 'social', app: 'Telegram', chain: ['新加坡组', '🇸🇬 新加坡 01 · 狮城'], rule: 'Process,Telegram.exe', up: 94000, down: 1290000 },
    { host: 'chatgpt.com', service: 'ChatGPT / GPT', category: 'ai', app: 'Chrome', chain: ['默认出口', '美国组', '🇺🇸 美国 02 · 洛杉矶'], rule: 'RuleSet,ai', up: 142000, down: 1860000 },
    { host: 'ipv4-c018-sin001-ix.1.oca.nflxvideo.net', service: 'Netflix', category: 'video', app: 'Edge', chain: ['默认出口', '新加坡组', '🇸🇬 新加坡 01 · 狮城'], rule: 'RuleSet,netflix', up: 86000, down: 19400000 },
    { host: 'x.com', service: 'X / Twitter', category: 'social', app: 'Chrome', chain: ['默认出口', '日本组', '🇯🇵 日本 01 · 东京'], rule: 'RuleSet,social', up: 62000, down: 780000 },
    { host: 'steamcontent.com', service: 'Steam', category: 'game', app: 'Steam', chain: ['DIRECT'], rule: 'RuleSet,steam-cn', up: 210000, down: 64200000 },
    { host: 'upos-sz-mirrorcos.bilivideo.com', service: '哔哩哔哩', category: 'video', app: 'Edge', chain: ['DIRECT'], rule: 'RuleSet,cn', up: 118000, down: 28900000 },
  ].map((connection, i) => ({ id: 'demo/连接+' + (i + 1), ...connection }));

  const KERNEL_LOGS = [
    'time="2026-12-25T17:58:02+08:00" level=info msg="Start initial configuration in progress"',
    'time="2026-12-25T17:58:02+08:00" level=info msg="Geodata Loader mode: memconservative"',
    'time="2026-12-25T17:58:03+08:00" level=info msg="Mixed(http+socks) proxy listening at: 127.0.0.1:7897"',
    'time="2026-12-25T17:58:03+08:00" level=info msg="RESTful API listening at: 127.0.0.1:9097"',
    'time="2026-12-25T17:58:03+08:00" level=info msg="Tun adapter listening at: Meta(198.18.0.1)"',
    'time="2026-12-25T17:58:04+08:00" level=info msg="Initial configuration complete, total time: 1420ms"',
    'time="2026-12-25T17:58:11+08:00" level=info msg="[TCP] 198.18.0.1:53120 --> claude.ai:443 match DomainSuffix(claude.ai) using Claude[🇺🇸 美国 02 · 洛杉矶]"',
    'time="2026-12-25T17:58:14+08:00" level=info msg="[TCP] 198.18.0.1:53128 --> api2.cursor.sh:443 match RuleSet(ai) using 美国组[🇺🇸 美国 02 · 洛杉矶]"',
    'time="2026-12-25T17:58:18+08:00" level=debug msg="[DNS] fake-ip lookup claude.ai -> 198.18.0.42"',
    'time="2026-12-25T17:58:22+08:00" level=info msg="[TCP] 198.18.0.1:53144 --> github.com:443 match RuleSet(dev) using 默认出口[🇭🇰 香港 01 · IEPL]"',
    'time="2026-12-25T17:58:29+08:00" level=warning msg="[HealthCheck] 🇹🇼 台湾 01 · 台北 timeout after 5000ms (context deadline exceeded)"',
    'time="2026-12-25T17:58:31+08:00" level=warning msg="[HealthCheck] 🇹🇼 台湾 02 · 彰化 dial tcp i/o timeout"',
    'time="2026-12-25T17:58:35+08:00" level=info msg="[TCP] 198.18.0.1:53162 --> rr4---sn-ogueln7z.googlevideo.com:443 match RuleSet(youtube) using 香港组[🇭🇰 香港 01 · IEPL]"',
    'time="2026-12-25T17:58:42+08:00" level=info msg="[UDP] 198.18.0.1:61004 --> api.telegram.org:443 match Process(Telegram.exe) using 新加坡组[🇸🇬 新加坡 01 · 狮城]"',
    'time="2026-12-25T17:58:49+08:00" level=info msg="[TCP] 198.18.0.1:53190 --> steamcontent.com:443 match RuleSet(steam-cn) using DIRECT"',
    'time="2026-12-25T17:58:55+08:00" level=debug msg="[URLTest] 日本组 selected 🇯🇵 日本 01 · 东京 (71ms)"',
    'time="2026-12-25T17:59:04+08:00" level=error msg="[TCP] dial 🇭🇰 香港 04 · 备用 failed: remote reset by peer, fallback retry succeeded"',
    'time="2026-12-25T17:59:12+08:00" level=info msg="[TCP] 198.18.0.1:53214 --> chatgpt.com:443 match RuleSet(ai) using 美国组[🇺🇸 美国 02 · 洛杉矶]"',
    'time="2026-12-25T17:59:19+08:00" level=info msg="[TCP] 198.18.0.1:53226 --> upos-sz-mirrorcos.bilivideo.com:443 match RuleSet(cn) using DIRECT"',
    'time="2026-12-25T17:59:28+08:00" level=info msg="[Provider] nodes refreshed: 14 proxies active, 2 timed out"',
  ];

  const HELPER_LOGS = [
    '2026-12-25 17:58:01 [INFO] kit helper v1.2.0 listening on http://127.0.0.1:9098',
    '2026-12-25 17:58:03 [INFO] connected to mihomo kernel v1.19.32 (TUN mode)',
    '2026-12-25 17:58:05 [INFO] usage collector attached to /connections stream',
    '2026-12-25 17:58:12 [INFO] quota sync ok: 星云专线 · 主订阅 (62.4 GB left, 14 days)',
    '2026-12-25 17:58:40 [INFO] route change recorded by 网页: Claude 单独走 美国组',
    '2026-12-25 17:59:02 [WARNING] update check found v1.3.0 (notify enabled)',
    '2026-12-25 17:59:15 [INFO] latency test completed: 12/14 nodes reachable',
    '2026-12-25 17:59:24 [INFO] config snapshot saved to data/applied.yaml',
  ];

  // ---- 路由注册 ----
  R['GET /api/health'] = () => ({ app: 'mihomo-kit', version: st.update.current });
  R['GET /api/status'] = () => ({ version: st.update.current, kernel: { ...st.kernel, mode: sw.mode, tun: view().tun, chain: view().exit.chain, delay: view().exit.delay }, update: st.update });
  R['GET /api/update'] = R['POST /api/update/check'] = () => st.update;
  R['POST /api/update/apply'] = () => { const u = st.update; u.state = 'downloading'; u.progress = 0; const t = setInterval(() => { u.progress += 9; if (u.progress >= 100) { clearInterval(t); u.state = 'applying'; setTimeout(() => { Object.assign(u, { state: 'idle', available: false, notify: false, last: { ok: true, from: '1.2.0', to: '1.3.0', at: new Date() } }); }, 2500); } }, 300); return u; };
  R['POST /api/update/skip'] = (q, b) => { st.update.skipped = !!b.version; st.update.notify = !b.version; return st.update; };
  R['POST /api/update/snooze'] = () => { st.update.notify = false; return st.update; };
  const parts = () => {
    const kit = { id: 'kit', name: '套件', previous: '1.1.2', ...st.update };
    const list = [kit, ...st.parts], notify = list.filter((c) => c.notify).map((c) => c.id);
    return { components: list, notify, auto_check: st.settings.update_check, auto_rules: !!st.settings.rules_auto, busy: list.some((c) => c.state !== 'idle'),
      summary: notify.length ? '有新版：' + list.filter((c) => c.notify).map((c) => ({ kit: '套件', kernel: '内核', panel: '面板', rules: '规则集' })[c.id] + ' ' + c.latest).join('、') : '' };
  };
  const part = (id) => st.parts.find((c) => c.id === id);
  // 演示换内核的每一步：下载 → 预检 → 等授权 → 停、换、起、确认
  const walk = (c, to, kind) => {
    const from = c.current, path = c.id === 'kernel' ? [['testing'], ['confirming'], ['switching', 'stop'], ['switching', 'start'], ['switching', 'verify']] : [['switching']];
    const next = () => {
      const s = path.shift();
      if (s) { Object.assign(c, { state: s[0], phase: s[1] }); setTimeout(next, 900); return; }
      Object.assign(c, { state: 'idle', phase: '', current: to, previous: from, available: false, notify: false, last: { ok: true, kind, from, to, at: new Date() } });
      if (c.id === 'kernel') st.kernel.version = 'v' + to;
    };
    if (kind === 'rollback') return next();
    Object.assign(c, { state: 'downloading', progress: 0 });
    const t = setInterval(() => { c.progress += 12; if (c.progress >= 100) { clearInterval(t); next(); } }, 250);
  };
  // 地址里带 welcome：演示刚装好、还没有节点的样子
  const fresh = { show: /welcome/.test(location.search), sources: 0, nodes: 0, on: false, os: 'windows' };
  const checkup = () => ({ state: 'bad', summary: '2 处要看看：系统代理、外国网站', suggest: 'repair', at: new Date(), items: [
    { id: 'kernel', title: '代理内核', state: 'ok', detail: '正在运行，版本 1.19.32' }, { id: 'config', title: '配置文件', state: 'ok', detail: '内核检查通过' },
    { id: 'nodes', title: '节点', state: 'ok', detail: '14 个节点' }, { id: 'system', title: '系统代理', state: 'warn', detail: '指向另一个代理软件（127.0.0.1:7890）。那个软件要是没开着，浏览器会打不开网页' },
    { id: 'rivals', title: '别的代理软件', state: 'ok', detail: '没有发现冲突' }, { id: 'direct', title: '国内网站', state: 'ok', detail: '打得开' },
    { id: 'proxy', title: '外国网站', state: 'bad', fix: 'repair', detail: '经代理打不开外国网站。换个节点或国家再试' }] });
  R['GET /api/welcome'] = () => fresh;
  R['POST /api/welcome/done'] = () => { fresh.show = false; return { ok: true }; };
  R['GET /api/egress'] = () => ({ ok: true, region: 'JP', label: '日本', ms: 312 });
  R['GET /api/checkup'] = checkup;
  R['POST /api/rescue'] = (q, b) => ({ did: b.action === 'direct' ? ['代理已关，现在直连', 'DNS 缓存已清空'] : ['代理服务已重启'], checkup: { ...checkup(), state: 'ok', summary: '都正常', suggest: '', items: checkup().items.map((i) => ({ ...i, state: 'ok', detail: '正常' })) } });
  R['GET /api/report'] = () => ({ name: 'mihomo-kit-report.txt', text: 'mihomo-kit 体检报告（节点、网站、地址和密钥都已隐藏，可以发给别人看）\n系统：windows amd64\n套件：1.2.0\n\n== 体检：2 处要看看\n[正常] 代理内核：正在运行，版本 1.19.32\n[有问题] 外国网站：打不开' });
  R['GET /api/updates'] = R['POST /api/updates/check'] = () => parts();
  R['POST /api/updates/apply'] = (q, b) => { if (b.component === 'kit') R['POST /api/update/apply'](); else { const c = part(b.component); walk(c, b.version || c.latest, 'update'); } return parts(); };
  R['POST /api/updates/rollback'] = (q, b) => { const c = part(b.component); if (c) walk(c, c.previous, 'rollback'); return parts(); };
  R['POST /api/updates/skip'] = (q, b) => { const c = part(b.component) || st.update; c.skipped = !!b.version; c.notify = !b.version; return parts(); };
  R['POST /api/updates/snooze'] = (q, b) => { (part(b.component) || st.update).notify = false; return parts(); };
  const LEGACY_PALETTES = { 'celadon-bamboo': 'wisteria-sakura', 'tundra-sand': 'amber-sand' };
  const VALID_PALETTES = new Set(['mist-atlas', 'terracotta-pine', 'wisteria-sakura', 'sunset-lotus', 'ginkgo-osmanthus', 'amber-sand', 'mother-of-pearl', 'transit-classic']);
  const VALID_THEMES = new Set(['auto', 'light', 'dark']);
  R['GET /api/settings'] = () => st.settings;
  R['PATCH /api/settings'] = (q, b = {}) => {
    const next = { ...b };
    if ('palette' in next) {
      if (typeof next.palette !== 'string') throw mockError('bad_palette', '不支持的配色方案');
      const raw = next.palette.trim().toLowerCase();
      const p = LEGACY_PALETTES[raw] || raw;
      if (!VALID_PALETTES.has(p)) throw mockError('bad_palette', '不支持的配色方案');
      next.palette = p;
    }
    if ('theme' in next) {
      if (typeof next.theme !== 'string') throw mockError('bad_theme', '外观明暗可以是 auto、light 或 dark');
      const t = next.theme.trim().toLowerCase();
      if (!VALID_THEMES.has(t)) throw mockError('bad_theme', '外观明暗可以是 auto、light 或 dark');
      next.theme = t;
    }
    return Object.assign(st.settings, next);
  };
  R['GET /api/quota'] = quotaView;
  R['POST /api/quota/refresh'] = () => { subscriptions.forEach((s) => { s.at = new Date().toISOString(); }); return quotaView(); };
  R['GET /api/subscriptions'] = () => ({
    kernel_running: st.kernel.running,
    subscriptions: subscriptions.map(({ id, ...s }) => ({
      ...s, vehicle_type: st.kernel.running ? s.vehicle_type : '', count: st.kernel.running ? s.count : 0,
      updated_at: st.kernel.running ? s.updated_at : '', page: s.page || '', error: s.error || '', expire: s.expire || '',
    })),
  });

  const updateProviders = (items, name, quota = false) => {
    requireKernel();
    if (name && (!name.trim() || name === '.' || name === '..')) throw mockError('bad_name', '请检查来源名称');
    const targets = name ? items.filter((it) => it.name === name) : items.filter((it) => it.vehicle_type === 'HTTP');
    const updated = [];
    const failed = [];
    if (name && !targets.length) failed.push({ name, error: '找不到此来源' });
    for (const it of targets) {
      if (it.vehicle_type !== 'HTTP') {
        failed.push({ name: it.name, error: '本地文件来源不能远程更新' });
        continue;
      }
      it.updated_at = new Date().toISOString();
      if (quota) it.at = it.updated_at;
      updated.push(it.name);
    }
    return { ok: failed.length === 0, updated, failed };
  };
  R['POST /api/subscriptions/update'] = (q, { name } = {}) => updateProviders(subscriptions, name, true);

  const findSubscription = (name) => {
    if (!name?.trim()) throw mockError('no_name', '请指定订阅名称');
    const index = subscriptions.findIndex((s) => s.name === name);
    if (index < 0) throw mockError('no_provider', '配置中没有这个订阅', 404);
    return index;
  };
  const writeSubscriptions = (what, next, oldName, newName) => {
    const before = configText;
    const subsSnap = subscriptions.map((s) => ({ ...s }));
    configText = renderProviders(configText, next);
    if (oldName !== newName) {
      configText = configText.replace(/^(    use: )\[([^\n]*)\]$/gm, (line, prefix, names) => {
        const refs = names.split(',').map((n) => n.trim()).filter(Boolean);
        const old = refs.findIndex((n) => n === oldName || n === JSON.stringify(oldName));
        if (old < 0) return line;
        refs.splice(old, 1, ...(newName ? [JSON.stringify(newName)] : []));
        return prefix + '[' + refs.join(', ') + ']';
      });
    }
    subscriptions = next;
    note(what, { before, after: configText, subsSnap });
  };
  R['PATCH /api/subscriptions'] = (q, { name, new_name = name, url = '', interval } = {}) => {
    const index = findSubscription(name);
    if (new_name !== name) {
      if (!new_name || new_name.trim() !== new_name || [...new_name].length > 64 || /[\p{Cc}'"\u2028\u2029]/u.test(new_name) || new_name.includes('://')) {
        throw mockError('bad_name', '新名称限 1 到 64 个字符，不能有首尾空白、控制字符、引号或链接');
      }
      if (subscriptions.some((s) => s.name === new_name)) throw mockError('duplicate_name', '已有同名订阅，请换一个名称', 409);
    }
    if (interval !== undefined && (!Number.isInteger(interval) || interval < 300 || interval > 604800)) {
      throw mockError('bad_interval', '更新间隔须为 300 到 604800 秒');
    }
    const current = subscriptions[index];
    let urlHost = current.url_host;
    if (url) {
      try {
        if (!/^https?:\/\/[^/]/i.test(url) || /[\p{White_Space}\p{Cc}\\"<>]|%(?![\da-f]{2})/iu.test(url)) throw new Error();
        const u = new URL(url);
        if (!u.hostname || u.port === '0' || url.split(/[/?#]/)[2].endsWith(':')) throw new Error();
        urlHost = u.protocol + '//' + u.host + '/•••';
      } catch {
        throw mockError('bad_url', '订阅链接须为有效的 http 或 https 地址');
      }
    }
    const changed = name !== new_name || !!url || (interval !== undefined && interval !== current.interval);
    if (changed) {
      const next = subscriptions.slice();
      next[index] = { ...current, name: new_name, interval: interval ?? current.interval, url_host: urlHost, page: url ? '' : current.page };
      writeSubscriptions('修改订阅 ' + name, next, name, new_name);
    }
    return { ok: true, changed, name: new_name };
  };
  R['DELETE /api/subscriptions'] = (q) => {
    const name = q.get('name');
    const index = findSubscription(name);
    writeSubscriptions('删除订阅 ' + name, subscriptions.filter((_, i) => i !== index), name);
    return { ok: true, deleted: name };
  };

  const allowLan = () => /^allow-lan:\s*true\s*$/m.test(configText);
  R['GET /api/kernel'] = () => ({
    running: st.kernel.running, version: st.kernel.running ? st.kernel.version : '', allow_lan: allowLan(),
    mixed_port: st.kernel.mixed_port, mode: sw.mode, tun: st.kernel.running && view().tun,
    rule_providers: st.kernel.running ? ruleProviders : [],
  });
  R['PATCH /api/kernel'] = (q, { allow_lan } = {}) => {
    if (typeof allow_lan !== 'boolean') throw mockError('no_setting', '请指定 allow_lan 为 true 或 false');
    const line = 'allow-lan: ' + allow_lan;
    configText = /^allow-lan:.*$/m.test(configText)
      ? configText.replace(/^allow-lan:.*$/m, line) : line + '\n' + configText;
    return { ok: true, allow_lan };
  };
  R['POST /api/kernel/reload'] = () => {
    requireKernel();
    if (!configText.trim()) throw mockError('no_config', '还没有 config.yaml', 409);
    KERNEL_LOGS.push('time="' + new Date().toISOString() + '" level=info msg="Configuration checked and reloaded"');
    return { ok: true, version: st.kernel.version };
  };
  R['POST /api/kernel/flush-fakeip'] = () => {
    requireKernel();
    st.fakeIpCache.clear();
    KERNEL_LOGS.push('time="' + new Date().toISOString() + '" level=info msg="Fake-IP cache flushed"');
    return { ok: true };
  };
  R['POST /api/providers/rules/update'] = (q, { name } = {}) => updateProviders(ruleProviders, name);


  R['GET /api/usage'] = usage;
  R['GET /api/usage/timeline'] = timeline;
  R['DELETE /api/usage'] = () => { rows.length = 0; return { ok: true }; };
  R['GET /api/live'] = () => ({
    running: st.kernel.running && sw.on,
    connections: connections.length,
    up: Math.round(9e4 + 1.1e5 * Math.random()),
    down: Math.round(2.1e6 + 1.8e6 * Math.random()),
    items: [['youtube', 2.4e6], ['claude', 1.4e5], ['github', 8.5e4], ['cursor', 6.2e4]].map(([k, n]) => ({
      key: k, label: S[k][0], category: S[k][1], app: S[k][3], node: S[k][4], up: n * 0.04, down: n * (0.7 + 0.6 * Math.random()),
    })),
  });

  R['GET /api/switch'] = view;
  R['POST /api/switch'] = (q, b = {}) => {
    if (b.mode) sw.mode = b.mode;
    if ('dns_guard' in b) sw.guard = b.dns_guard ? 'on' : 'off';
    if ('on' in b) {
      sw.on = !!b.on;
      if (b.way) sw.way = b.way;
      if (sw.on) {
        if (sw.mode === 'direct') sw.mode = 'rule';
        sw.tun = sw.way === 'tun';
        sw.system_proxy = sw.way === 'system';
      } else {
        sw.tun = false;
        sw.system_proxy = false;
      }
    } else if (b.way) {
      sw.way = b.way;
      if (sw.tun || sw.system_proxy) {
        sw.tun = sw.way === 'tun';
        sw.system_proxy = sw.way === 'system';
      }
    }
    if (typeof b.tun === 'boolean') {
      sw.tun = b.tun;
      if (b.tun) { st.kernel.running = true; sw.way = 'tun'; }
    }
    if (typeof b.system_proxy === 'boolean') {
      sw.system_proxy = b.system_proxy;
      if (b.system_proxy) st.kernel.running = true;
    }
    sw.on = sw.tun || sw.system_proxy;
    return view();
  };
  R['POST /api/exit'] = (q, b) => {
    down(b);
    sw.to = b.to;
    const def = groupMap()['默认出口'];
    const target = toGroupName(b.to);
    if (def && def.members.includes(target)) def.now = target;
    return view();
  };

  const resolve = (to) => to === 'direct' ? ['direct', 'DIRECT'] : to === 'block' ? ['block', 'REJECT'] : to === 'exit' ? ['exit', best(sw.to)] : [to, best(to)];
  const routesView = (q) => {
    const list = Object.keys(S).filter((k) => !k.startsWith('cat:') && (q.get('all') || !['netflix', 'microsoft'].includes(k)));
    return {
      mode: sw.mode, exit: '默认出口', choices: choices(),
      services: list.map((k) => {
        const byRule = S[k][1] === 'ai' ? 'US' : S[k][4] === 'DIRECT' ? 'direct' : 'exit';
        const [to, node] = resolve(sw.custom[k] || byRule);
        return { key: k, label: S[k][0], category: S[k][1], category_label: CAT[S[k][1]], to, group: '', node, region: reg(node), delay: delayOf(node), custom: !!sw.custom[k], rule: 'RuleSet,' + S[k][1], bytes: 0 };
      }),
      sites: sw.sites.map(([match, t]) => { const [to, node] = resolve(t); return { match, target: LABEL[t] ? LABEL[t] + '组' : t, to, node, region: reg(node) }; }),
    };
  };
  R['GET /api/routes'] = routesView;
  const cloneRouteSnap = () => ({ custom: { ...sw.custom }, sites: sw.sites.map((x) => [...x]) });
  const note = (what, snap = null) => sw.changes.unshift(makeChange(what, '网页', snap));
  R['PUT /api/routes/service'] = (q, b) => {
    down(b);
    const snap = cloneRouteSnap();
    if (b.to) sw.custom[b.service] = b.to; else delete sw.custom[b.service];
    note(S[b.service][0].split(' / ')[0] + (b.to ? ' 单独走 ' + (LABEL[b.to] || b.to) : ' 恢复跟着规则走'), { before: configText, after: configText, routeSnap: snap });
    return routesView(q);
  };
  R['PUT /api/routes/site'] = (q, b) => {
    down(b);
    if (!b.match) throw new Error('写成网址（example.com）、IP 段（1.2.3.0/24）或程序名（chrome.exe）');
    const snap = cloneRouteSnap();
    sw.sites = sw.sites.filter((x) => x[0] !== b.match);
    if (b.to) sw.sites.unshift([b.match, b.to]);
    note(b.match + (b.to ? ' 走 ' + (LABEL[b.to] || b.to) : ' 不再单独指定'), { before: configText, after: configText, routeSnap: snap });
    return routesView(q);
  };
  R['GET /api/explain'] = (q) => {
    const host = (q.get('host') || 'claude.ai').trim();
    if (/claude|anthropic/i.test(host)) return { host, service: 'Claude', rule: 'DomainSuffix,claude.ai', chain: resolveChain('Claude'), region: 'US', delay: delayOf('Claude'), unsure: false };
    if (/github/i.test(host)) return { host, service: 'GitHub', rule: 'RuleSet,dev', chain: resolveChain('默认出口'), region: reg(resolveNode('默认出口')), delay: delayOf('默认出口'), unsure: false };
    if (/bilibili|baidu|qq\.com/i.test(host)) return { host, service: '哔哩哔哩', rule: 'RuleSet,cn', chain: ['DIRECT'], region: '', delay: -1, unsure: false };
    return { host, service: '其他网站', rule: 'Match', chain: view().exit.chain, region: view().exit.region, delay: view().exit.delay, unsure: false };
  };

  const groupsResponse = () => ({
    groups: groupDefs.map((g) => ({
      name: g.name, type: g.type, now: g.now,
      members: g.members.map((m) => ({ name: m, region: reg(m), delay: delayOf(m), group: isGroup(m) })),
    })),
  });
  R['GET /api/groups'] = groupsResponse;
  R['POST /api/groups/select'] = (q, b) => {
    const g = groupMap()[b.group];
    if (!g) throw Object.assign(new Error(`没有「${b.group}」这个分组`), { code: 'no_group' });
    if (g.type === 'auto') throw Object.assign(new Error(`「${b.group}」是自动分组，不能手动选`), { code: 'auto_group' });
    if (!g.members.includes(b.name)) throw Object.assign(new Error(`「${b.group}」里没有「${b.name}」`), { code: 'no_member' });
    g.now = b.name;
    if (b.group === '默认出口') {
      const hit = Object.entries(LABEL).find(([, v]) => b.name === v + '组' || (b.name === '自动选择' && v === '自动选最快'));
      if (hit) sw.to = hit[0];
    }
    return groupsResponse();
  };
  R['POST /api/test'] = (q, b = {}) => {
    const jitter = (n) => {
      const cur = DELAY[n];
      if (cur == null || cur < 0) return -1;
      if (cur === 0) return 0;
      const next = Math.max(24, cur + Math.round((Math.random() - 0.5) * 18));
      DELAY[n] = next;
      return next;
    };
    const delays = {};
    if (b.node) {
      const target = resolveNode(b.node);
      const d = jitter(target);
      if (d > 0) delays[b.node] = d;
      return { tested: b.node, delays };
    }
    const targets = b.group && groupMap()[b.group] ? groupMap()[b.group].members.map((m) => resolveNode(m)) : ALL_NODES;
    for (const n of new Set(targets)) {
      const d = jitter(n);
      if (d > 0) delays[n] = d;
    }
    return { tested: b.group || '全部节点', delays };
  };

  const extractImportedNodeNames = (text) => {
    const names = [];
    for (const m of text.matchAll(/^\s*-\s*(?:\{\s*)?name:\s*['"]?([^'",}\r\n]+)['"]?/gm)) {
      const n = m[1].trim();
      if (n && !names.includes(n)) names.push(n);
    }
    for (const m of text.matchAll(/(?:vless|vmess|trojan|ss|ssr|hysteria2|hy2|tuic|anytls|socks5):\/\/[^\s#]+#([^\s]+)/gi)) {
      let n = m[1];
      try { n = decodeURIComponent(n); } catch { /* keep raw */ }
      n = n.trim();
      if (n && !names.includes(n)) names.push(n);
    }
    if (!names.length) names.push(`🇭🇰 演示导入节点 ${++importSeq}`);
    return names;
  };

  R['POST /api/import'] = (q, b = {}) => {
    const text = String(b.text || '').trim();
    if (!text) throw Object.assign(new Error('请粘贴订阅链接、分享链接或 Clash 节点配置'), { code: 'no_text' });
    const subscriptionLinks = text.match(/https?:\/\/\S+/gi) || [];
    const subs = subscriptionLinks.length;
    const links = (text.match(/(?:vless|vmess|trojan|ss|ssr|hysteria2|hy2|tuic|anytls|socks5):\/\/\S+/gi) || []).length;
    const yaml = /^\s*proxies:\s*$/m.test(text) || /^\s*-\s*name:\s*/m.test(text);
    const addedNames = extractImportedNodeNames(text);
    const addedActual = [];
    for (const name of addedNames) {
      if (!ALL_NODES.includes(name)) {
        ALL_NODES.push(name);
        DELAY[name] = 62 + ((ALL_NODES.length * 17) % 68);
        const rCode = reg(name) || 'HK';
        if (NODES[rCode] && !NODES[rCode].includes(name)) NODES[rCode].push(name);
        const targetGroup = groupMap()[LABEL[rCode] ? LABEL[rCode] + '组' : '香港组'] || groupMap()['香港组'];
        if (targetGroup && !targetGroup.members.includes(name)) targetGroup.members.push(name);
        addedActual.push(name);
      }
    }
    const pureSingleSub = subs === 1 && links === 0 && !yaml;
    const replacedMain = Boolean(b.replace && pureSingleSub);
    for (const [i, raw] of subscriptionLinks.entries()) {
      let url;
      try { url = new URL(raw); } catch { continue; }
      const now = new Date().toISOString();
      const name = replacedMain ? 'nodes' : 'sub-' + (++importSeq);
      const row = {
        id: name, name, title: replacedMain ? '主订阅' : '订阅 ' + name.slice(4), type: 'http', vehicle_type: 'HTTP',
        url_host: url.protocol + '//' + url.host + '/•••', interval: 3600, count: 12 + i,
        updated_at: now, at: now, level: 'unknown', total: 0, used: 0, left: 0, estimated: false,
      };
      const existing = subscriptions.findIndex((s) => s.name === name);
      if (existing >= 0) subscriptions[existing] = row;
      else subscriptions.push(row);
    }
    if (subs) configText = renderProviders(configText, subscriptions);
    const report = [];
    if (subs) report.push(`已拉取 ${subs} 条订阅链接（${replacedMain ? '替换主订阅' : '追加模式'}）`);
    if (links) report.push(`已解析 ${links} 条节点分享链接并合并至节点池`);
    if (yaml) report.push('已校验并合并 Clash YAML 节点片段');
    if (!report.length) report.push('已按 Base64 / 通用节点文本解析并写入配置');
    if (addedActual.length) report.push(`已新增演示节点：${addedActual.join('、')}`);
    if (st.kernel.running) report.push('内核热加载成功，策略组与测速数据已就绪');
    note('导入订阅 / 节点（' + (replacedMain ? '替换' : '追加') + '）', null);
    return { ok: true, reloaded: st.kernel.running, replaced: replacedMain, added: addedActual, report };
  };

  R['GET /api/connections'] = (q) => {
    requireKernel();
    connTick++;
    const want = (q.get('host') || '').trim().toLowerCase();
    const list = connections.map((c, i) => ({
      ...c,
      up: c.up + connTick * (1200 + i * 310),
      down: c.down + connTick * (28000 + i * 4200),
    })).filter((c) => !want || c.host.toLowerCase().includes(want))
      .sort((a, b) => b.up + b.down - a.up - a.down);
    return { total: list.length, connections: list.slice(0, 100) };
  };

  R['DELETE /api/connections'] = (q) => {
    const id = (q.get('id') || '').trim();
    if (q.getAll('id').length > 1 || (q.has('id') && (!id || id === '.' || id === '..'))) {
      throw mockError('bad_id', '请检查连接 ID');
    }
    requireKernel();
    connections = id ? connections.filter((c) => c.id !== id) : [];
    return id ? { ok: true, closed: 'one', id } : { ok: true, closed: 'all' };
  };

  R['GET /api/log'] = (q) => {
    const of = q.get('of') === 'helper' ? 'helper' : 'kernel';
    const limit = Math.max(1, Math.min(1000, Number(q.get('lines')) || 80));
    const grep = (q.get('grep') || '').trim().toLowerCase();
    const src = of === 'helper' ? HELPER_LOGS : KERNEL_LOGS;
    const lines = src.filter((l) => !grep || l.toLowerCase().includes(grep)).slice(-limit);
    return { file: of === 'helper' ? 'helper.log' : 'mihomo.out.log', lines };
  };

  R['GET /api/config'] = (q) => ({ text: sliceSection(configText, q.get('section') || '') });
  R['POST /api/config'] = (q, b = {}) => {
    const old = String(b.old || '').replace(/\r\n/g, '\n');
    const repl = String(b.new || '').replace(/\r\n/g, '\n');
    const what = String(b.what || '').trim();
    if (!old.trim()) throw Object.assign(new Error('old 写要换掉的原文，要和 config.yaml 里一字不差'), { code: 'no_old' });
    if ((old + repl).includes('〈已隐藏〉')) throw Object.assign(new Error('「〈已隐藏〉」是盖掉的密钥，不能拿来替换'), { code: 'hidden' });
    if (!what) throw Object.assign(new Error('请填写一句改动说明'), { code: 'no_what' });
    const hits = configText.split(old).length - 1;
    if (hits === 0) throw Object.assign(new Error('config.yaml 里没有这段原文'), { code: 'not_found' });
    if (hits > 1) throw Object.assign(new Error(`这段原文出现了 ${hits} 次，请多带几行上下文`), { code: 'not_unique' });
    if (b.dry_run) return { ok: true, changed: false };
    const next = configText.replace(old, repl);
    if (next === configText) return { ok: true, changed: false };
    const before = configText;
    configText = next;
    note(what, { before, after: next });
    return { ok: true, changed: true };
  };

  R['GET /api/changes'] = () => ({ changes: sw.changes.map(({ id, at, by, what, undone }) => ({ id, at, by, what, undone: !!undone })) });
  R['POST /api/undo'] = () => {
    const entry = sw.changes.find((c) => !c.undone && c.before !== null && c.before !== undefined);
    if (!entry) throw Object.assign(new Error('没有可以撤销的改动'), { code: 'nothing' });
    configText = entry.before;
    if (entry.subsSnap) subscriptions = entry.subsSnap.map((s) => ({ ...s }));
    if (entry.routeSnap) {
      sw.custom = { ...entry.routeSnap.custom };
      sw.sites = entry.routeSnap.sites.map((x) => [...x]);
    }
    entry.undone = true;
    return { undone: { id: entry.id, at: entry.at, by: entry.by, what: entry.what, undone: true } };
  };
  R['GET /api/agent'] = () => ({ cli: 'C:\\mihomo\\bin\\kit.exe', root: 'C:\\mihomo', api: 'http://127.0.0.1:9098', token_file: 'C:\\mihomo\\data\\token', guide: 'C:\\mihomo\\AGENTS.md', windows: true });
  R['POST /api/token/reset'] = () => ({ token: 'demo' });
  R['GET /api/panel'] = () => ({ url: 'about:blank' });

  window.fetch = async (url, o = {}) => {
    const u = new URL(url, 'http://x'), f = R[(o.method || 'GET') + ' ' + u.pathname];
    let status = 200, body;
    try { body = f ? f(u.searchParams, o.body ? JSON.parse(o.body) : undefined) : (status = 404, { error: { code: 'not_found', message: '预览里没有这个功能' } }); }
    catch (e) { status = e.status || 400; body = { error: { code: e.code || 'demo', message: e.message } }; }
    const text = JSON.stringify(body);
    return { ok: status < 300, status, text: async () => text, json: async () => JSON.parse(text) };
  };
})();
