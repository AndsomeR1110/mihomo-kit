// 全站统一的语义路由胶囊：直连（克制透明描边）、代理（最终节点置前高亮 + 中间跳副行）、拒绝（柔红屏蔽）
import { h, plain } from './core.js';
import { routeKind, regionCode } from './parse.js';
import { cc } from './proxies.js';

export function routePill(chain, { region, via = true, large = false } = {}) {
  const list = Array.isArray(chain) ? chain.filter(Boolean) : [];
  const end = list.at(-1) || '';
  const kind = routeKind(end);
  const hops = list.slice(0, -1).map(plain);
  const label = { none: '—', direct: '直连', block: '拒绝' }[kind] || plain(end);
  const code = kind === 'proxy' ? regionCode(end, region) : '';
  return h('span.route-cell' + (large ? '.large' : ''), { title: list.map(plain).join(' → ') || label },
    h('span.route.' + kind, null,
      kind === 'proxy' ? cc(code)
        : kind !== 'none' && h('i.ico.' + kind, { 'aria-hidden': 'true' }),
      h('b', null, label)),
    via && hops.length > 0 && h('small.route-via', null, '经 ' + hops.join(' › ')));
}
