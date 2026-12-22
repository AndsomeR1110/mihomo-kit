import { h, api, act, live, plain, bytes } from './core.js';
import { bars, categoryBar, quotaCard } from './charts.js';
import { liveStrip } from './traffic.js';
import { updateCard } from './update.js';

function route(k) {
  const chain = k.chain || [];
  const exit = plain(chain.at(-1));
  const delay = k.delay > 0 ? k.delay + ' ms' : k.delay === 0 ? '超时' : '没测过延迟';
  if (!k.running) {
    return h('section.line-card.off', null,
      h('.now', null, h('div', null, h('small', null, '代理没在运行'), h('b', null, '直连'))),
      h('ol.stops', null, h('li', null, h('span', null, '本机')), h('li', null, h('span', null, '不经过代理'))));
  }
  const mode = { global: '全局模式', direct: '直连模式' }[k.mode] || '规则模式';
  return h('section.line-card', null,
    h('.now', null, h('div', null, h('small', null, '现在从这里出去'), h('b', null, exit || '还没读到'), h('small', null, `${delay}，${mode}`))),
    h('ol.stops', null, ['本机', ...chain.slice(0, -1).map(plain), exit].map((s) => h('li', null, h('span', { title: s }, s)))));
}

export async function home(page) {
  const top = h('.stack', { style: { gap: '18px' } }), usage = h('.cols');
  const draw = async () => {
    const s = await api('GET', '/api/status');
    top.replaceChildren(...[updateCard(s.update, draw), route(s.kernel)].filter(Boolean));
  };
  const drawUsage = async (refresh) => {
    const [q, l, u] = await Promise.all([refresh ? api('POST', '/api/quota/refresh') : api('GET', '/api/quota'), api('GET', '/api/live'), api('GET', '/api/usage?range=today')]);
    usage.replaceChildren(...[...q.subscriptions.map((s) => quotaCard(s, act(() => drawUsage(true)))), liveStrip(l),
      h('section.card', null, h('header', null, h('h2', null, '今天的流量去了哪'), h('a.small', { href: '#/traffic' }, '看全部')),
        u.bytes ? [h('p.figure', null, h('small', null, '走代理 '), bytes(u.bytes)), h('div', { style: { height: '10px' } }), categoryBar(u.categories), h('div', { style: { height: '16px' } }), bars(u.services, { tight: true, limit: 5 })]
          : h('p.quiet', null, '今天还没有走代理的流量'))].filter(Boolean));
  };
  page.replaceChildren(top, usage);
  await Promise.all([draw(), drawUsage()]);
  live(5000, draw);
  live(4000, () => drawUsage());
}
