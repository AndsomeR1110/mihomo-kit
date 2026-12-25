import { h, api, act, toast, toggle, live, refresh, hashQuery, currentRoute, isRoute, nextSub, isSub } from './core.js';
import { lookPicker } from './theme.js';
import { seg } from './charts.js';
import { updateCard, lastUpdate, checkNow } from './update.js';
import { advanced } from './switch.js';
import { openPanel } from './proxies.js';
import { renderAgent } from './agent.js';

const TABS = [['general', '常规与外观'], ['agent', 'Agent 与 MCP']];
const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

export async function settings(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  let tab = (opts?.alias === 'agent' || hashQuery().get('tab') === 'agent') ? 'agent' : 'general';

  const tabBar = h('.row.spread.subtab-bar');
  const body = h('.sections');
  if (!isRoute(rt)) return;
  page.replaceChildren(tabBar, body);

  const drawGeneral = async (st) => {
    const alive = () => isRoute(rt) && isSub(st);
    const [set, u, v] = await Promise.all([api('GET', '/api/settings'), api('GET', '/api/update'), api('GET', '/api/switch')]);
    if (!alive()) return;
    const patch = (k) => (val) => api('PATCH', '/api/settings', { [k]: val });
    const checked = u.checked_at ? '上次查新版：' + new Date(u.checked_at).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' }) : '还没查过新版';
    const reloadGeneral = () => drawGeneral(st);
    refresh(body, [
      updateCard({ ...u, showAll: true }, reloadGeneral),
      h('section.card', null,
        h('header', null, h('h2', null, '外观与 8 套配色'), h('span.quiet.small', null, '实时切换，仅影响当前浏览器')), lookPicker()),
      advanced(v, reloadGeneral),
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
      h('section.card', null,
        h('header', null, h('h2', null, '助手与进阶面板')),
        setting('随登录启动', '关掉后不影响上网，但不再提示更新、不再记流量', toggle(set.autostart, '随登录启动', patch('autostart'))),
        setting('进阶面板 zashboard', '查看完整规则集、连接详情与原生 mihomo 面板',
          h('button', { type: 'button', onclick: act(openPanel) }, '打开 zashboard'))),
    ]);
  };

  const switchTab = async (next) => {
    if (!isRoute(rt)) return;
    const st = nextSub();
    const alive = () => isRoute(rt) && isSub(st);
    tab = next;
    drawBar();
    body.replaceChildren(h('p.quiet', null, '正在读取…'));
    try {
      if (tab === 'agent') {
        await renderAgent(body, alive);
      } else {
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

  const drawBar = () => tabBar.replaceChildren(
    seg(TABS, tab, (k) => switchTab(k), '设置分组'),
    h('span.quiet.small', null, tab === 'agent' ? '通过自然语言、CLI 或 MCP 协议让 AI Agent 安全接管配置' : '主题外观、代理接管方式、自动更新与用量隐私设置'));

  drawBar();
  await switchTab(tab);
}
