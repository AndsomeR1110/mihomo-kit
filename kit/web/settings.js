import { h, api, act, toggle, live } from './core.js';
import { updateCard, lastUpdate, checkNow } from './update.js';

const setting = (title, text, control) => h('.setting', null, h('div', null, h('h3', null, title), text && h('p.quiet.small', null, text)), control);

export async function settings(page) {
  const draw = async () => {
    const [set, u] = await Promise.all([api('GET', '/api/settings'), api('GET', '/api/update')]);
    const patch = (k) => (v) => api('PATCH', '/api/settings', { [k]: v });
    const checked = u.checked_at ? '上次查新版：' + new Date(u.checked_at).toLocaleString('zh-CN', { dateStyle: 'medium', timeStyle: 'short' }) : '还没查过新版';
    page.replaceChildren(...[
      updateCard({ ...u, showAll: true }, draw),
      h('section.card', null,
        h('header', null, h('h2', null, '更新')),
        setting('套件 ' + u.current, u.supported ? checked : '这是自己编译的开发版，不能自动更新',
          u.supported && h('button', { onclick: act(async () => { await checkNow(); await draw(); }) }, '查一下新版')),
        setting('自动查新版', '一天两次，有新版就在托盘和首页提示，不会自己装', toggle(set.update_check, '自动查新版', patch('update_check'))),
        u.error && !u.available && h('p.small.bad', null, u.error),
        lastUpdate(u)),
      h('section.card', null,
        h('header', null, h('h2', null, '助手')),
        setting('随登录启动', '关掉后不影响上网，但不再提示更新、不再记流量', toggle(set.autostart, '随登录启动', patch('autostart'))),
        setting('进阶面板', 'zashboard：看每条连接、每条规则，手动选节点',
          h('button', { onclick: act(async () => { const w = window.open('', '_blank'); const { url } = await api('GET', '/api/panel'); if (w) { w.opener = null; w.location = url; } else location = url; }) }, '打开'))),
    ].filter(Boolean));
  };
  await draw();
  live(4000, async () => { const u = await api('GET', '/api/update'); if (u.state !== 'idle') await draw(); });
}
