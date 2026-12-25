import { h, api, act, live, refresh } from './core.js';
import { amount, bars, categoryBar, quotaCard, tile } from './charts.js';
import { liveStrip } from './traffic.js';
import { switchCard, servicesCard } from './switch.js';
import { updateCard } from './update.js';

export async function home(page) {
  const top = h('.sections'), usage = h('.cols');
  const where = h('div');
  const draw = async () => {
    const [u, v] = await Promise.all([api('GET', '/api/update'), api('GET', '/api/switch')]);
    refresh(top, [updateCard(u, draw), switchCard(v, both)]);
  };
  const drawRoutes = async () => {
    if (where.contains(document.activeElement)) return; // 正在选
    const r = await api('GET', '/api/routes').catch(() => null);
    refresh(where, [r && servicesCard(r, both, { limit: 8, more: h('a.small', { href: '#/routes' }, '全部和进阶') })]);
  };
  const both = async () => { document.activeElement?.blur(); await Promise.all([draw(), drawRoutes()]); };
  const drawUsage = async (again) => {
    const [q, l, u] = await Promise.all([again ? api('POST', '/api/quota/refresh') : api('GET', '/api/quota'), api('GET', '/api/live'), api('GET', '/api/usage?range=today')]);
    refresh(usage, [...q.subscriptions.map((s) => quotaCard(s, act(() => drawUsage(true)))), liveStrip(l),
      h('section.card', null, h('header', null, h('h2', null, '今天的流量去了哪'), h('a.small', { href: '#/traffic' }, '看全部')),
        u.bytes ? [h('.tiles', null, tile('走代理', amount(u.bytes))), categoryBar(u.categories), bars(u.services, { tight: true, limit: 5 })]
          : h('p.quiet', null, '今天还没有走代理的流量'))]);
  };
  page.replaceChildren(top, where, usage);
  await Promise.all([draw(), drawRoutes(), drawUsage()]);
  live(7000, drawRoutes);
  live(5000, draw);
  live(4000, () => drawUsage());
}
