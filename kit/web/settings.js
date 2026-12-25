import { h, api, act, toast, toggle, live, refresh } from './core.js';
import { lookPicker } from './theme.js';
import { updateCard, lastUpdate, checkNow } from './update.js';

const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

export async function settings(page) {
  const draw = async () => {
    const [set, u] = await Promise.all([api('GET', '/api/settings'), api('GET', '/api/update')]);
    const patch = (k) => (v) => api('PATCH', '/api/settings', { [k]: v });
    const checked = u.checked_at ? '上次查新版：' + new Date(u.checked_at).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' }) : '还没查过新版';
    refresh(page, [
      updateCard({ ...u, showAll: true }, draw),
      h('section.card', null,
        h('header', null, h('h2', null, '外观与配色'), h('span.quiet.small', null, '只管这个浏览器里的网页，托盘和面板不变')), lookPicker()),
      h('section.card', null,
        h('header', null, h('h2', null, '更新')),
        setting('套件 ' + u.current, u.supported ? checked : '这是自己编译的开发版，不能自动更新',
          u.supported && h('button', { onclick: act(async () => { await checkNow(); await draw(); }) }, '查一下新版')),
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
        setting('清除记录', '删掉就找不回来了', h('button', { onclick: act(async () => { if (confirm('删掉全部用量记录？删掉就找不回来了。')) { await api('DELETE', '/api/usage'); toast('已清除'); } }) }, '全部清除'))),
      h('section.card', null,
        h('header', null, h('h2', null, '助手')),
        setting('随登录启动', '关掉后不影响上网，但不再提示更新、不再记流量', toggle(set.autostart, '随登录启动', patch('autostart'))),
        setting('进阶面板', 'zashboard：看每条连接、每条规则，手动选节点',
          h('button', { onclick: act(async () => { const w = window.open('', '_blank'); const { url } = await api('GET', '/api/panel'); if (w) { w.opener = null; w.location = url; } else location = url; }) }, '打开'))),
    ]);
  };
  await draw();
  live(4000, async () => { const u = await api('GET', '/api/update'); if (u.state !== 'idle') await draw(); });
}
