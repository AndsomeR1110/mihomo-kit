// 预览和截图用的假助手：接管 fetch，用编出来的数据回答，不连内核、不连网络。正式页面里没有它。
(() => {
  const day = (n) => { const d = new Date(); d.setDate(d.getDate() - n); return new Date(d - d.getTimezoneOffset() * 6e4).toISOString().slice(0, 10); };
  let seed = 7;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const S = {
    chatgpt: ['ChatGPT / GPT', 'ai', ['chatgpt.com', 'oaiusercontent.com'], 'Chrome', '🇺🇸 美国 02'], claude: ['Claude', 'ai', ['claude.ai', 'anthropic.com'], 'Claude', '🇺🇸 美国 02'],
    gemini: ['Gemini / Google AI', 'ai', ['gemini.google.com'], 'Chrome', '🇺🇸 美国 02'], cursor: ['Cursor', 'ai', ['cursor.sh'], 'Cursor', '🇺🇸 美国 02'],
    youtube: ['YouTube', 'video', ['googlevideo.com', 'ytimg.com'], 'Chrome', '🇭🇰 香港 01'], netflix: ['Netflix', 'video', ['nflxvideo.net'], 'Edge', '🇸🇬 新加坡 01'],
    google: ['Google', 'web', ['google.com', 'gstatic.com'], 'Chrome', '🇭🇰 香港 01'], github: ['GitHub', 'dev', ['github.com', 'githubusercontent.com'], 'Git', '🇭🇰 香港 01'],
    x: ['X / Twitter', 'social', ['x.com', 'twimg.com'], 'Chrome', '🇯🇵 日本 01'], telegram: ['Telegram', 'social', ['t.me'], 'Telegram', '🇭🇰 香港 01'],
    steam: ['Steam', 'game', ['steamcontent.com'], 'Steam', 'DIRECT'], bilibili: ['哔哩哔哩', 'video', ['bilivideo.com'], 'Edge', 'DIRECT'],
    'cat:other': ['其他网站', 'other', ['reuters.com', 'zlibrary.example'], 'Chrome', '🇭🇰 香港 01'], microsoft: ['Microsoft / VS Code', 'web', ['microsoft.com'], 'VS Code', '🇭🇰 香港 01'],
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
  const REG = [['HK', /香港/], ['US', /美国/], ['SG', /新加坡/], ['JP', /日本/]];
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
    update: { current: '1.2.0', latest: '1.3.0', available: true, notify: true, date: '2026-12-22', size: 14e6, state: 'idle', supported: true, checked_at: new Date(), notes: '- 新增：首页可以直接点国家切换\n- 改进：流量看板按应用分开看\n- 修复：换网后偶尔要等半分钟才能上网' },
    settings: { update_check: true, autostart: true, usage_record: true, usage_sites: true, usage_days: 90, port: 9098 },
    quota: { subscriptions: [{ id: 'nodes', title: '安然的节点', used: 37.6 * GB, total: 100 * GB, left: 62.4 * GB, expire: new Date(Date.now() + 9 * 864e5), estimated: true, at: new Date(Date.now() - 2e4), page: 'https://panel.example.com/', level: 'ok' }] },
    routes: {},
  };
  st.usage = usage; st.day = day; st.S = S;
  const R = st.routes;
  R['GET /api/health'] = () => ({ app: 'mihomo-kit', version: st.update.current });
  R['GET /api/status'] = () => ({ version: st.update.current, kernel: st.kernel, update: st.update });
  R['GET /api/update'] = R['POST /api/update/check'] = () => st.update;
  R['POST /api/update/apply'] = () => { const u = st.update; u.state = 'downloading'; u.progress = 0; const t = setInterval(() => { u.progress += 9; if (u.progress >= 100) { clearInterval(t); u.state = 'applying'; setTimeout(() => { Object.assign(u, { state: 'idle', available: false, notify: false, last: { ok: true, from: '1.2.0', to: '1.3.0', at: new Date() } }); }, 2500); } }, 300); return u; };
  R['POST /api/update/skip'] = (q, b) => { st.update.skipped = !!b.version; st.update.notify = !b.version; return st.update; };
  R['POST /api/update/snooze'] = () => { st.update.notify = false; return st.update; };
  R['GET /api/settings'] = () => st.settings;
  R['PATCH /api/settings'] = (q, b) => Object.assign(st.settings, b);
  R['GET /api/quota'] = R['POST /api/quota/refresh'] = () => st.quota;
  R['GET /api/usage'] = usage;
  R['GET /api/usage/timeline'] = timeline;
  R['DELETE /api/usage'] = () => { rows.length = 0; return { ok: true }; };
  R['GET /api/live'] = () => ({ running: st.kernel.running, connections: 48, up: Math.round(8e4 + 9e4 * Math.random()), down: Math.round(2.1e6 + 1.5e6 * Math.random()), items: [['youtube', 2.4e6], ['claude', 9.1e4], ['github', 3.3e4]].map(([k, n]) => ({ key: k, label: S[k][0], category: S[k][1], app: S[k][3], node: S[k][4], up: n * 0.03, down: n * (0.7 + 0.6 * Math.random()) })) });
  // ---- 切换 ----
  const NODES = { HK: ['🇭🇰 香港 01', '🇭🇰 香港 02', '🇭🇰 香港 03'], JP: ['🇯🇵 日本 01', '🇯🇵 日本 02'], SG: ['🇸🇬 新加坡 01'], US: ['🇺🇸 美国 01', '🇺🇸 美国 02'], TW: ['🇹🇼 台湾 01'] };
  const LABEL = { auto: '自动选最快', HK: '香港', TW: '台湾', JP: '日本', SG: '新加坡', US: '美国' };
  const DELAY = { '🇭🇰 香港 01': 86, '🇭🇰 香港 02': 92, '🇭🇰 香港 03': 140, '🇯🇵 日本 01': 71, '🇯🇵 日本 02': 78, '🇸🇬 新加坡 01': 118, '🇺🇸 美国 01': 188, '🇺🇸 美国 02': 164, '🇹🇼 台湾 01': 0 };
  const sw = st.sw = { on: true, way: 'tun', mode: 'rule', guard: 'off', to: 'HK', custom: { claude: 'US' }, sites: [['example-school.edu', 'direct'], ['process:Telegram.exe', 'SG']], changes: [['单独走 美国组', 'Claude', '网页'], ['加上国家 / 地区分组：日本、新加坡、台湾', '', 'Claude Code']] };
  const best = (k) => k === 'auto' ? '🇯🇵 日本 01' : (NODES[k] || [])[k === 'US' ? 1 : 0];
  const reg = (n) => Object.keys(NODES).find((k) => NODES[k].includes(n)) || '';
  const choices = () => ['auto', 'HK', 'TW', 'JP', 'SG', 'US'].map((k) => ({ key: k, label: LABEL[k], nodes: k === 'auto' ? 9 : NODES[k].length, delay: DELAY[best(k)], now: sw.to === k }));
  const view = () => ({ running: st.kernel.running, on: sw.on && sw.mode !== 'direct', way: sw.way, tun: sw.on, system_proxy: false, can_system_proxy: true, mode: sw.mode, dns_guard: sw.guard, choices: choices(),
    exit: { group: '默认出口', choice: sw.to, node: best(sw.to), region: reg(best(sw.to)), delay: DELAY[best(sw.to)], chain: ['默认出口', sw.to === 'auto' ? '自动选择' : LABEL[sw.to] + '组', best(sw.to)] } });
  const down = (b) => { if (b.to === 'TW' && !b.force) { const e = new Error('「台湾」的节点现在都连不上，没有切过去'); e.code = 'region_down'; throw e; } };
  R['GET /api/switch'] = view;
  R['POST /api/switch'] = (q, b) => { if ('on' in b) { sw.on = b.on; if (b.on && sw.mode === 'direct') sw.mode = 'rule'; } if (b.way) sw.way = b.way; if (b.mode) sw.mode = b.mode; if ('dns_guard' in b) sw.guard = b.dns_guard ? 'on' : 'off'; return view(); };
  R['POST /api/exit'] = (q, b) => { down(b); sw.to = b.to; return view(); };
  const resolve = (to) => to === 'direct' ? ['direct', 'DIRECT'] : to === 'block' ? ['block', 'REJECT'] : to === 'exit' ? ['exit', best(sw.to)] : [to, best(to)];
  const routesView = (q) => { const list = Object.keys(S).filter((k) => !k.startsWith('cat:') && (q.get('all') || !['netflix', 'microsoft'].includes(k)));
    return { mode: sw.mode, exit: '默认出口', choices: choices(), services: list.map((k) => { const byRule = S[k][1] === 'ai' ? 'US' : S[k][4] === 'DIRECT' ? 'direct' : 'exit'; const [to, node] = resolve(sw.custom[k] || byRule);
      return { key: k, label: S[k][0], category: S[k][1], category_label: CAT[S[k][1]], to, group: '', node, region: reg(node), delay: DELAY[node] ?? -1, custom: !!sw.custom[k], rule: 'RuleSet,ai', bytes: 0 }; }),
      sites: sw.sites.map(([match, t]) => { const [to, node] = resolve(t); return { match, target: LABEL[t] ? LABEL[t] + '组' : t, to, node, region: reg(node) }; }) }; };
  R['GET /api/routes'] = routesView;
  const note = (what) => sw.changes.unshift([what, '', '网页']);
  R['PUT /api/routes/service'] = (q, b) => { down(b); if (b.to) sw.custom[b.service] = b.to; else delete sw.custom[b.service]; note(S[b.service][0].split(' / ')[0] + (b.to ? ' 单独走 ' + (LABEL[b.to] || b.to) : ' 恢复跟着规则走')); return routesView(q); };
  R['PUT /api/routes/site'] = (q, b) => { down(b); if (!b.match) throw new Error('写成网址（example.com）、IP 段（1.2.3.0/24）或程序名（chrome.exe）'); sw.sites = sw.sites.filter((x) => x[0] !== b.match); if (b.to) sw.sites.unshift([b.match, b.to]); note(b.match + (b.to ? ' 走 ' + (LABEL[b.to] || b.to) : ' 不再单独指定')); return routesView(q); };
  R['GET /api/explain'] = (q) => ({ host: q.get('host') || 'example.com', service: '其他网站', rule: 'Match', chain: view().exit.chain, region: 'HK', delay: 86, unsure: false });
  R['GET /api/groups'] = () => ({ groups: [['默认出口', 'select', ['香港组', '美国组', '日本组', '全部节点', '自动选择', 'DIRECT']], ['香港组', 'select', NODES.HK], ['美国组', 'select', NODES.US], ['日本组', 'auto', NODES.JP], ['Claude', 'select', ['默认出口', '美国组', ...Object.values(NODES).flat()]]].map(([name, type, m]) => ({ name, type, now: m[0], members: m.map((n) => ({ name: n, region: reg(n), delay: DELAY[n] ?? 86, group: !DELAY[n] })) })) });
  R['POST /api/groups/select'] = () => R['GET /api/groups']();
  R['POST /api/test'] = () => ({ tested: '全部节点', delays: DELAY });
  R['GET /api/changes'] = () => ({ changes: sw.changes.map(([w, s, by], i) => ({ id: String(i), at: new Date(Date.now() - i * 37 * 6e4), by, what: s ? s + ' ' + w : w })) });
  R['POST /api/undo'] = () => { const c = sw.changes.shift(); if (!c) throw new Error('没有可以撤销的改动'); return { undone: { what: c[0] } }; };
  R['GET /api/agent'] = () => ({ cli: 'C:\\mihomo\\bin\\kit.exe', root: 'C:\\mihomo', api: 'http://127.0.0.1:9098', token_file: 'C:\\mihomo\\data\\token', guide: 'C:\\mihomo\\AGENTS.md', windows: true });
  R['POST /api/token/reset'] = () => ({ token: 'demo' });
  R['GET /api/panel'] = () => ({ url: 'about:blank' });
  window.fetch = async (url, o = {}) => {
    const u = new URL(url, 'http://x'), f = R[(o.method || 'GET') + ' ' + u.pathname];
    let status = 200, body;
    try { body = f ? f(u.searchParams, o.body ? JSON.parse(o.body) : undefined) : (status = 404, { error: { code: 'not_found', message: '预览里没有这个功能' } }); } catch (e) { status = 400; body = { error: { code: e.code || 'demo', message: e.message } }; }
    const text = JSON.stringify(body);
    return { ok: status < 300, status, json: async () => JSON.parse(text) };
  };
})();
