// 渡光共用的线性图标、键控更新与检视器。SVG 用节点构造，文本只交给 core.h。
import { h, svg, plain } from './core.js';

const icons = {
  home: [["path", {"d": "M4 11.2 12 4.5l8 6.7V19a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 19z"}], ["path", {"d": "M9.5 20.5v-6h5v6"}]],
  node: [["rect", {"x": "4", "y": "4.5", "width": "16", "height": "6", "rx": "2"}], ["rect", {"x": "4", "y": "13.5", "width": "16", "height": "6", "rx": "2"}], ["path", {"d": "M7.5 7.5h.01M7.5 16.5h.01M12 7.5h4.5M12 16.5h4.5"}]],
  sub: [["path", {"d": "M12 4v10m0 0 4-4m-4 4-4-4"}], ["path", {"d": "M4.5 15v3a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2v-3"}]],
  route: [["circle", {"cx": "5.5", "cy": "12", "r": "2"}], ["circle", {"cx": "18.5", "cy": "6", "r": "2"}], ["circle", {"cx": "18.5", "cy": "18", "r": "2"}], ["path", {"d": "M7.5 12h2c4 0 2.500-6 7-6M9.500 12c4 0 2.500 6 7 6"}]],
  pulse: [["path", {"d": "M3.500 12.500h4l2.500-7 4 13 2.500-6h4"}]],
  gear: [["path", {"d": "M4 7h9M17.500 7H20M4 17h2.500M11 17h9"}], ["circle", {"cx": "15.200", "cy": "7", "r": "2.200"}], ["circle", {"cx": "8.800", "cy": "17", "r": "2.200"}]],
  sun: [["circle", {"cx": "12", "cy": "12", "r": "3.800"}], ["path", {"d": "M12 3v1.800M12 19.200V21M3 12h1.800M19.200 12H21M5.600 5.600l1.300 1.300M17.100 17.100l1.300 1.300M18.400 5.600l-1.300 1.300M6.900 17.100l-1.300 1.300"}]],
  moon: [["path", {"d": "M19.500 14.200A8 8 0 0 1 9.800 4.500a8 8 0 1 0 9.700 9.700z"}]],
  palette: [["path", {"d": "M12 3.500a8.500 8.500 0 1 0 0 17c1.400 0 2-1 1.600-2.200-.5-1.600.4-2.800 2-2.800h1.900a3 3 0 0 0 3-3c0-5-3.800-9-8.500-9z"}], ["path", {"d": "M7.800 12.500h.01M9.500 8.300h.01M14.500 8.300h.01"}]],
  search: [["circle", {"cx": "11", "cy": "11", "r": "6"}], ["path", {"d": "m15.500 15.500 4 4"}]],
  close: [["path", {"d": "m6.500 6.500 11 11M17.500 6.500l-11 11"}]],
  check: [["path", {"d": "m5 12.500 4.500 4.500L19 7.500"}]],
  power: [["path", {"d": "M12 3.500v8"}], ["path", {"d": "M7 6.700a7.500 7.500 0 1 0 10 0"}]],
  pause: [["path", {"d": "M8.500 5.500v13M15.500 5.500v13"}]],
  refresh: [["path", {"d": "M19.500 12a7.500 7.500 0 1 1-2.200-5.300L19.500 9"}], ["path", {"d": "M19.500 4.500V9H15"}]],
  arrow: [["path", {"d": "M5 12h14m-5.500-5.500L19 12l-5.500 5.500"}]],
  history: [["path", {"d": "M4.500 12a7.500 7.500 0 1 0 2.200-5.300L4.500 9"}], ["path", {"d": "M4.500 4.500V9H9M12 8v4.300l2.800 1.700"}]],
};
export const icon = (name) => svg('svg', { class: 'i', viewBox: '0 0 24 24', 'aria-hidden': 'true' },
  icons[name].map(([tag, attrs]) => svg(tag, attrs)));

/** 只在变化时写文本，避免无谓重绘 */
export function setText(el, text) {
  const s = String(text);
  if (el.textContent !== s) el.textContent = s;
}

/** 按 key 复用子节点；顺序未变就不移动 DOM */
export function reconcile(parent, items, keyOf, create, update) {
  const old = parent.__keyed || new Map();
  const next = new Map();
  // 先摘掉消失的节点，剩下的才不会被无谓搬动
  const keep = new Set(items.map(keyOf));
  for (const [key, rec] of old) if (!keep.has(key)) rec.el.remove();
  let cursor = parent.firstChild;
  for (const item of items) {
    const key = keyOf(item);
    let rec = old.get(key);
    if (!rec) { rec = { el: null, refs: {} }; rec.el = create(item, rec.refs); }
    update?.(rec.el, item, rec.refs);
    next.set(key, rec);
    if (rec.el === cursor) cursor = cursor.nextSibling;
    else {
      const focused = rec.el.contains(document.activeElement) ? document.activeElement : null;
      parent.insertBefore(rec.el, cursor);
      if (focused) focused.focus({ preventScroll: true });
    }
  }
  parent.__keyed = next;
}

export const reducedMotion = () => globalThis.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches;
export const isPhone = () => globalThis.matchMedia?.('(max-width: 839px)')?.matches;

/** FLIP：记录旧位置 → 执行变更 → 从旧位置平滑过渡到新位置 */
export async function flip(root, selector, mutate, leadKey) {
  const animations = [];
  const first = new Map();
  for (const el of root.querySelectorAll(selector)) first.set(el.dataset.flip, el.getBoundingClientRect());
  mutate();
  if (reducedMotion()) return;
  for (const el of root.querySelectorAll(selector)) {
    const a = first.get(el.dataset.flip);
    if (!a) continue;
    const b = el.getBoundingClientRect();
    const dx = a.left - b.left, dy = a.top - b.top;
    if (Math.abs(dx) < 1 && Math.abs(dy) < 1) continue;
    const lead = el.dataset.flip === leadKey;
    if (lead) el.style.zIndex = '5';
    const from = `translate(${dx}px, ${dy}px)`;
    const frames = lead
      ? [{ transform: from }, { transform: `translate(${dx * .4}px, ${dy * .4 - 10}px) scale(1.05)`, offset: .45 }, { transform: 'none' }]
      : [{ transform: from }, { transform: 'none' }];
    const anim = el.animate(frames, { duration: lead ? 520 : 360, easing: 'cubic-bezier(.2,.8,.2,1)' });
    if (lead) anim.onfinish = anim.oncancel = () => { el.style.zIndex = ''; };
    animations.push(anim.finished);
  }
  await Promise.allSettled(animations);
}

export const sigLevel = (d) => (!(d > 0) ? 0 : d < 80 ? 4 : d < 140 ? 3 : d < 200 ? 2 : 1);
export function signal(d) {
  return h('span', { class: 'sig', 'data-l': sigLevel(d), 'aria-hidden': 'true' }, h('i'), h('i'), h('i'), h('i'));
}

const codes = { 香港: 'HK', 美国: 'US', 日本: 'JP', 新加坡: 'SG', 台湾: 'TW', 直连: 'direct', 拒绝: 'block', 默认出口: 'exit', 自动选择: 'auto' };
export function policy(chain = []) {
  const names = chain.map(plain);
  if (['DIRECT','REJECT'].includes(chain.at(-1))) return codes[names.at(-1)];
  for (const name of names) {
    const code = codes[name.replace(/组$/, '')];
    if (code) return code;
  }
  return names[0] || 'unknown';
}
export function exitColor(to) {
  const key = { exit: 'default', auto: 'auto', HK: 'hk', JP: 'jp', US: 'us', SG: 'sg', TW: 'tw', direct: 'direct', block: 'reject' }[to];
  return key ? `var(--x-${key})` : 'var(--onv)';
}
export const dot = (to) => h('i.dot', { style: { '--c': exitColor(to) } });

export function paintStatus(v) {
  document.documentElement.dataset.proxy = v.on ? 'on' : 'off';
  const label = document.querySelector('#cmdTrigger .cmd-hint');
  if (!label) return;
  const text = v.on ? plain(v.exit?.node || '运行中') : v.running ? '代理已停用' : '内核未运行';
  setText(label, text);
  label.parentNode.setAttribute('aria-label', (v.on ? '运行中，默认出口 ' : '') + text + '，打开命令面板');
}

export function inspectorHost(wrap, onClose) {
  let aside = null, back = null;
  const onKey = (e) => {
    if (e.key === 'Escape' && aside && !document.querySelector('.group-picker, dialog[open], #themePopover:not([hidden])')) close();
  };
  function close(restore = true) {
    if (!aside) return;
    document.removeEventListener('keydown', onKey);
    aside.remove(); aside = null;
    wrap.classList.remove('open');
    if (restore && back?.isConnected) back.focus({ preventScroll: true });
    onClose?.();
  }
  return {
    get el() { return aside; },
    show(title, nodes, { focus = true } = {}) {
      const fresh = !aside;
      if (fresh) {
        document.addEventListener('keydown', onKey);
        back = document.activeElement;
        aside = h('aside', { class: 'inspector', tabindex: '-1' });
      }
      const keepAt = aside.getAttribute('aria-label') === title ? aside.scrollTop : 0;
      aside.setAttribute('aria-label', title);
      aside.replaceChildren(
        h('div', { class: 'ins-head' }, h('h2', null, title),
          h('button', { class: 'icon-btn', type: 'button', 'aria-label': '关闭检视器', onclick: () => close() }, icon('close'))),
        ...nodes.flat().filter(Boolean));
      if (fresh) { wrap.append(aside); wrap.classList.add('open'); }
      aside.scrollTop = keepAt;
      if (focus) aside.focus({ preventScroll: true });
    },
    close,
    destroy() { document.removeEventListener('keydown', onKey); aside?.remove(); aside = null; },
  };
}

/** 链路步骤：[[说明, 值], ...]，末项用出口色点亮 */
export const steps = (rows, to) => h('ol', { class: 'steps', style: { '--c': exitColor(to) } },
  rows.map(([k, v]) => h('li', null, h('span', null, k), h('b', null, v))));

/* —— 选线 —— */
