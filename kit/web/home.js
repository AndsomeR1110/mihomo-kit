import { h, api, live, plain } from './core.js';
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
  const draw = async () => {
    const s = await api('GET', '/api/status');
    page.replaceChildren(...[updateCard(s.update, draw), route(s.kernel)].filter(Boolean));
  };
  await draw();
  live(5000, draw);
}
