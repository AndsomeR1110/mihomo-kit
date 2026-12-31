import { h, signIn, nextRoute, isRoute, scheduleRouteRetry, hashQuery } from './core.js';
import { api, live } from './core.js';
import { icon, paintStatus } from './ferry.js';
import { mountLook } from './theme.js';
import { mountCommand } from './command.js';
import { home } from './home.js';
import { proxies } from './proxies.js';
import { imports } from './imports.js';
import { routes } from './switch.js';
import { traffic } from './traffic.js';
import { settings } from './settings.js';

const PAGES = [['', '概览', home], ['proxies', '节点', proxies], ['import', '订阅', imports], ['routes', '分流', routes], ['traffic', '监控', traffic], ['settings', '设置', settings]];
const page = document.getElementById('page');
const navs = ['nav', 'dock'].map(id => document.getElementById(id));
const icons = ['home', 'node', 'sub', 'route', 'pulse', 'gear'];
for (const nav of navs) nav.append(h('span.nav-ind'), ...PAGES.map(([p, t], i) =>
  h('a', { href: '#/' + p }, icon(icons[i]), h('span', null, t))));

let activePath = null;
let samePageHandler = null;

export async function show() {
  const raw = location.hash.replace(/^#\/?/, '').split('?')[0];
  const key = ['agent', 'updates', 'rescue'].includes(raw) ? 'settings' : raw;
  const [path, title, draw] = PAGES.find((p) => p[0] === key) || PAGES[0];
  const query = hashQuery();
  if (path === activePath && samePageHandler) return samePageHandler(query, raw);
  const rt = nextRoute();
  activePath = path;
  samePageHandler = null;
  const registerSamePage = (handler) => { if (isRoute(rt)) samePageHandler = handler; };
  document.title = title + ' · mihomo-kit';
  for (const nav of navs) {
    const i = PAGES.findIndex(([p]) => p === path);
    nav.style.setProperty('--i', i);
    nav.querySelectorAll('a').forEach((a, j) => {
      if (i === j) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
    });
  }
  page.dataset.page = path || 'home';
  window.scrollTo(0, 0);
  if (path) {
    const status = async () => {
      const sw = await api('GET', '/api/switch');
      if (isRoute(rt)) paintStatus(sw);
    };
    status().catch(() => {});
    live(6000, status, rt);
  }
  page.replaceChildren(h('p.quiet', null, '正在读取…'));
  try {
    await draw(page, { alias: raw, rt, query, registerSamePage });
  } catch (e) {
    if (!isRoute(rt)) return;
    samePageHandler = null;
    page.replaceChildren(h('section.card.stack', null, h('h2', null, e.code === 'unauthorized' ? '请重新打开这个页面' : '没读到'),
      h('p', null, e.code === 'unauthorized' ? '这个页面只认从本机打开的链接。Windows：双击套件里的 kit.cmd，或双击托盘图标；macOS：双击 macos/kit.command，或按住 ⌥ 点菜单栏图标。' : e.message),
      e.code !== 'unauthorized' && h('.row', null, h('button.primary', { onclick: () => { if (isRoute(rt)) show(); } }, '再试一次'))));
    if (e.code === 'offline') scheduleRouteRetry(rt, show, 3000);
  }
}

const topBar = document.querySelector('.top');
mountLook(topBar);
mountCommand(topBar, { show });
await signIn().catch(() => {});
addEventListener('hashchange', show);
// 助手更新后版本变了，整页重新加载一次，拿到新版页面
let version;
setInterval(async () => {
  if (document.hidden) return;
  try {
    const v = (await (await fetch('/api/health')).json()).version;
    if (version && v !== version) location.reload();
    version = v;
  } catch { /* 正在重启 */ }
}, 5000);
show();
