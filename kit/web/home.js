import { h, api, act, live, bytes } from './core.js';
import { bars, categoryBar, quotaCard } from './charts.js';
import { liveStrip } from './traffic.js';
import { switchCard, servicesCard } from './switch.js';
import { updateCard } from './update.js';

export async function home(page) {
  const top = h('.stack', { style: { gap: '18px' } }), usage = h('.cols');
  const where = h('div');
  const draw = async () => {
    const [u, v] = await Promise.all([api('GET', '/api/update'), api('GET', '/api/switch')]);
    top.replaceChildren(...[updateCard(u, draw), switchCard(v, both)].filter(Boolean));
  };
  const drawRoutes = async () => {
    if (where.contains(document.activeElement)) return; // 正在选
    const r = await api('GET', '/api/routes').catch(() => null);
    where.replaceChildren(...(r ? [servicesCard(r, both, { limit: 8, more: h('a.small', { href: '#/routes' }, '全部和进阶') })] : []));
  };
  const both = async () => { document.activeElement?.blur(); await Promise.all([draw(), drawRoutes()]); };
  const drawUsage = async (refresh) => {
    const [q, l, u] = await Promise.all([refresh ? api('POST', '/api/quota/refresh') : api('GET', '/api/quota'), api('GET', '/api/live'), api('GET', '/api/usage?range=today')]);
    usage.replaceChildren(...[...q.subscriptions.map((s) => quotaCard(s, act(() => drawUsage(true)))), liveStrip(l),
      h('section.card', null, h('header', null, h('h2', null, '今天的流量去了哪'), h('a.small', { href: '#/traffic' }, '看全部')),
        u.bytes ? [h('p.figure', null, h('small', null, '走代理 '), bytes(u.bytes)), h('div', { style: { height: '10px' } }), categoryBar(u.categories), h('div', { style: { height: '16px' } }), bars(u.services, { tight: true, limit: 5 })]
          : h('p.quiet', null, '今天还没有走代理的流量'))].filter(Boolean));
  };
  page.replaceChildren(top, where, usage);
  await Promise.all([draw(), drawRoutes(), drawUsage()]);
  live(7000, drawRoutes);
  live(5000, draw);
  live(4000, () => drawUsage());
}
