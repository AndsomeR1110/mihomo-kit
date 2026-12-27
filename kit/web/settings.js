import { h, api, act, toast, toggle, live, refresh, hashQuery, currentRoute, isRoute, nextSub, isSub, onSubCleanup, providerDate, providerUpdateResult, ApiError } from './core.js';
import { lookPicker } from './theme.js';
import { seg } from './charts.js';
import { updateCard, lastUpdate, checkNow } from './update.js';
import { advanced } from './switch.js';
import { openPanel } from './proxies.js';
import { renderAgent } from './agent.js';
import { writes, exclusive, onExternalWrite } from './ops.js';

const TABS = [['general', '常规与外观'], ['kernel', '内核与规则集'], ['agent', 'Agent 与 MCP']];
const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

async function drawKernel(body, alive, scope) {
  let state = null;
  let stale = false;
  let readSeq = 0;
  let mutatingCount = 0;
  let mutGen = 0;
  let busy = false;
  const cards = h('.sections.kernel-workbench');
  const feedback = h('p.card.small.provider-feedback', { role: 'status', hidden: true });
  const readError = h('section.card.stack', { hidden: true });
  body.replaceChildren(feedback, cards, readError);

  const report = (text, tone = 'good') => {
    feedback.className = 'card small provider-feedback ' + tone;
    feedback.textContent = text;
    feedback.hidden = false;
  };
  const mutate = async (label, request, result) => {
    if (!alive() || busy || stale || writes.kernel) return;
    busy = true;
    mutatingCount++;
    mutGen++;
    readSeq++;
    draw();
    report(label + '中…', 'quiet');
    try {
      const r = await exclusive('kernel', request);
      if (alive()) {
        const message = result(r);
        report(message.text, message.tone);
      }
    } catch (e) {
      if (alive()) report(label + '失败：' + (e?.message || '请稍后重试'), 'bad');
    } finally {
      mutatingCount--;
      try {
        if (alive()) await load();
      } finally {
        busy = false;
        if (alive()) draw();
      }
    }
  };

  const retry = () => h('button.mini', { type: 'button', onclick: act(load) }, '重试');
  const op = (label, method, path, payload, success, accept = () => true) =>
    mutate(label, () => api(method, path, payload), (r) => {
      if (r.ok !== true || !accept(r)) throw new ApiError('bad_response', '返回状态不明确，请刷新内核状态核实');
      return { text: success };
    });
  const isHttp = (p) => /^http$/i.test(p.vehicle_type);
  const updateRules = (name) => {
    if (!state?.running || (name !== undefined && (!name.trim() || !state.rule_providers.some((p) => p.name === name && isHttp(p))))) return;
    return mutate(name ? '更新规则集「' + name + '」' : '更新全部规则集',
      () => api('POST', '/api/providers/rules/update', name === undefined ? {} : { name }),
      (r) => providerUpdateResult(r, name ? '规则集「' + name + '」' : '规则集'));
  };
  const metric = (label, value) => h('div.tile.kernel-fact', null, h('span.label', null, label), h('b.provider-truncate', { title: value }, value));
  const button = (label, fn, disabled = false, cls = 'mini') =>
    h('button.' + cls, { type: 'button', disabled: busy || stale || disabled, onclick: fn }, label);

  function draw() {
    if (!state) return;
    const { running, version, mode, tun, mixed_port, allow_lan, rule_providers: rules } = state;
    const lan = h('input.switch', {
      type: 'checkbox', role: 'switch', 'aria-label': '允许局域网共享', checked: allow_lan, disabled: busy || stale,
      onchange: (e) => {
        const checked = e.currentTarget.checked;
        if (checked && !confirm('允许局域网内其他设备通过这台电脑使用代理？')) {
          e.currentTarget.checked = false;
          return;
        }
        return op('保存局域网共享设置', 'PATCH', '/api/kernel', { allow_lan: checked },
          checked ? '已开启局域网共享' : '已关闭局域网共享', (r) => r.allow_lan === checked);
      },
    });
    refresh(cards, [
      h('.kernel-facts.face', null,
        metric('运行状态', running ? '运行中' : '内核未运行'), metric('内核版本', version || '—'),
        metric('代理模式', mode || '—'), metric('运行模式', running ? (tun ? 'TUN' : '系统代理') : '—')),
      h('section.card.stack.kernel-card', null,
        h('header', null, h('h2', null, '内核状态与运维'),
          h('span.pill.soft', null, '混合端口 ' + (mixed_port || '—'))),
        !running && h('.row.spread.kernel-offline', null,
          h('p.quiet.small', null, '当前显示已保存的配置。启动内核后可重试读取版本与规则集。'), retry()),
        setting('允许局域网共享', '允许同一局域网内的设备通过此电脑的混合端口使用代理。', lan),
        h('.kernel-ops.stack', null,
          h('.row.provider-actions', null,
            button('重载配置', () => running && op('重载配置', 'POST', '/api/kernel/reload', undefined, '配置校验通过，已热加载', (r) => typeof r.version === 'string'), !running),
            button('清理 Fake-IP 缓存', () => running && op('清理 Fake-IP 缓存', 'POST', '/api/kernel/flush-fakeip', undefined, '已清理 Fake-IP 缓存'), !running),
            h('button.mini.plain', { type: 'button', onclick: act(openPanel) }, '进阶面板 zashboard')),
          h('p.quiet.small', null, '重载会先执行 mihomo -t 校验，校验通过后热加载。'))),
      h('section.card.stack.rules-card', null,
        h('header', null, h('.row', null, h('h2', null, '规则集'), h('span.pill.soft', null, `共 ${rules.length} 个`)),
          button('全部更新规则集', () => updateRules(), !running || !rules.some(isHttp), 'mini.primary')),
        !rules.length && h('p.quiet.small', null, running ? '当前没有规则集。' : '内核运行后会显示规则集。'),
        rules.length > 0 && h('.rule-list', null, rules.map((p) => h('article.provider-item.rule-row', null,
          h('.rule-main', null,
            h('h3.provider-truncate', { title: p.name }, p.name),
            h('span.pill.accent', null, `${p.rule_count ?? 0} 条`),
            h('span.quiet.small.rule-meta', null, [p.behavior || '—', p.vehicle_type || '—'].join(' · '))),
          h('.rule-side', null,
            h('span.quiet.small.rule-time', null, '最近更新 ', providerDate(p.updated_at)),
            button('更新', () => updateRules(p.name), !running || !isHttp(p) || !p.name, 'mini.rule-upd')))))),
    ]);
  }

  async function load() {
    if (!alive() || mutatingCount > 0) return;
    const seq = ++readSeq;
    const startMutGen = mutGen;
    if (writes.kernel) await writes.kernel;
    const isCurrent = () => alive() && seq === readSeq && startMutGen === mutGen && mutatingCount === 0;
    if (!isCurrent()) return;
    try {
      const r = await api('GET', '/api/kernel');
      if (!isCurrent()) return;
      if (typeof r.running !== 'boolean' || typeof r.allow_lan !== 'boolean' || !Array.isArray(r.rule_providers)) {
        throw new ApiError('bad_response', '内核状态返回格式异常');
      }
      state = r;
      stale = false;
      readError.hidden = true;
      draw();
    } catch (e) {
      if (!isCurrent()) return;
      stale = true;
      draw();
      readError.hidden = false;
      readError.replaceChildren(h('h2', null, '内核状态读取失败'), h('p.bad.small', null, e?.message || '请稍后重试'), h('.row', null, retry()));
    }
  }

  onSubCleanup(onExternalWrite(alive, (slot) => {
    if (slot === 'kernel' && mutatingCount === 0) load();
  }));
  await load();
  if (alive()) live(5000, load, scope);
}

export async function settings(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  let tab = null;
  let generalReqSeq = 0;

  const tabBar = h('.row.spread.subtab-bar');
  const body = h('.sections');
  if (!isRoute(rt)) return;
  page.replaceChildren(tabBar, body);

  const drawGeneral = async (st) => {
    if (!isRoute(rt) || !isSub(st)) return;
    const reqSeq = ++generalReqSeq;
    const isCurrent = () => isRoute(rt) && isSub(st) && reqSeq === generalReqSeq;
    const result = await Promise.all([api('GET', '/api/settings'), api('GET', '/api/update'), api('GET', '/api/switch')])
      .catch((err) => { if (isCurrent()) throw err; });
    if (!isCurrent() || !result) return;
    const [set, u, v] = result;
    const patch = (k) => (val) => api('PATCH', '/api/settings', { [k]: val });
    const checked = u.checked_at ? '上次查新版：' + new Date(u.checked_at).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' }) : '还没查过新版';
    const reloadGeneral = () => drawGeneral(st);
    refresh(body, [
      h('section.card.gallery', null,
        h('header', null, h('h2', null, '外观与 8 套配色'), h('span.quiet.small', null, '仅影响当前浏览器')), lookPicker()),
      updateCard({ ...u, showAll: true }, reloadGeneral),
      advanced(v),
      h('section.card', null,
        h('header', null, h('h2', null, '助手与进阶面板')),
        setting('随登录启动', '关掉后不影响上网，但不再提示更新、不再记流量', toggle(set.autostart, '随登录启动', patch('autostart'))),
        setting('进阶面板 zashboard', '查看完整规则集、连接详情与原生 mihomo 面板',
          h('button', { type: 'button', onclick: act(openPanel) }, '打开 zashboard'))),
      h('section.card', null,
        h('header', null, h('h2', null, '更新')),
        setting('套件 ' + u.current, u.supported ? checked : '这是自己编译的开发版，不能自动更新',
          u.supported && h('button', { type: 'button', onclick: act(async () => { await checkNow(); await reloadGeneral(); }) }, '查一下新版')),
        setting('自动查新版', '一天两次，有新版就在托盘和首页提示，不会自己装', toggle(set.update_check, '自动查新版', patch('update_check'))),
        u.error && !u.available && h('p.small.bad', null, u.error),
        lastUpdate(u)),
      h('section.card', null,
        h('header', null, h('h2', null, '用量记录')),
        h('p.lede.quiet.small', null, '只存在这台电脑的 data/usage 里，不上传。记的是主域名（如 youtube.com），不记具体打开了哪个网页。'),
        setting('记录流量去向', '关掉后看板不再更新，已有的记录还在', toggle(set.usage_record, '记录流量去向', patch('usage_record'))),
        setting('记到具体网站', '关掉后只记到服务，如 YouTube、ChatGPT，认不出的都算「其他网站」', toggle(set.usage_sites, '记到具体网站', patch('usage_sites'))),
        setting('明细留多久', '过期后只留每天每个服务的合计，两年后删掉', h('select', { 'aria-label': '明细留多久', onchange: (e) => patch('usage_days')(Number(e.target.value)).catch((x) => toast(x.message)) },
          [...new Set([7, 30, 90, 365, set.usage_days])].sort((a, b) => a - b).map((d) => h('option', { value: String(d), selected: d === set.usage_days }, d + ' 天')))),
        setting('清除记录', '删掉就找不回来了', h('button', { type: 'button', onclick: act(async () => { if (confirm('删掉全部用量记录？删掉就找不回来了。')) { await api('DELETE', '/api/usage'); toast('已清除'); } }) }, '全部清除'))),
    ]);
  };

  const switchTab = async (next) => {
    if (!isRoute(rt)) return;
    const st = nextSub();
    const alive = () => isRoute(rt) && isSub(st);
    tab = next;
    body.dataset.settings = tab;
    drawBar();
    body.replaceChildren(h('p.quiet', null, '正在读取…'));
    try {
      if (tab === 'agent') {
        await renderAgent(body, alive);
      } else if (tab === 'kernel') {
        await drawKernel(body, alive, { rt, sub: st });
      } else {
        onSubCleanup(onExternalWrite(alive, (slot) => {
          if (slot === 'kernel' || slot === 'switch') {
            drawGeneral(st).catch((err) => { if (alive()) toast(err.message); });
          }
        }));
        await drawGeneral(st);
        if (!alive()) return;
        live(4000, async () => {
          const u = await api('GET', '/api/update');
          if (alive() && u.state !== 'idle') await drawGeneral(st);
        }, { rt, sub: st });
      }
    } catch (e) {
      if (!alive()) return;
      body.replaceChildren(h('section.card.stack', null,
        h('h2', null, tab === 'agent' ? 'Agent 接入信息读取失败' : '设置读取失败'),
        h('p.quiet', null, e?.message || '请稍后重试'),
        h('.row', null, h('button.primary', { type: 'button', onclick: () => { switchTab(tab); } }, '重试'))));
    }
  };

  const drawBar = () => {
    tabBar.replaceChildren(seg(TABS, tab, (k) => switchTab(k), '设置分组'));
    if (tab !== 'kernel') {
      tabBar.append(h('span.quiet.small', null, tab === 'agent'
        ? '通过自然语言、CLI 或 MCP 协议让 AI Agent 安全接管配置'
        : '代理接管方式、助手运维、自动更新与外观配色'));
    }
  };

  const showTab = (query, alias) => {
    const requested = alias === 'agent' ? 'agent' : query.get('tab');
    const next = TABS.some(([key]) => key === requested) ? requested : 'general';
    if (next !== tab) return switchTab(next);
  };
  opts.registerSamePage?.(showTab);
  await showTab(opts.query ?? hashQuery(), opts.alias);
}
