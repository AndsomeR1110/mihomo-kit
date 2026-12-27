// 外观：八套配色和明暗。当前选的是哪套就写在 <html> 的 data-palette、data-theme 上（没有 data-theme 是跟随系统），
// 颜色都在 themes.css，打开页面时由 theme-boot.js 先读一遍
import { h, api } from './core.js';

import { icon } from './ferry.js';
const legacy = { 'celadon-bamboo': 'wisteria-sakura', 'tundra-sand': 'amber-sand' };
export const PALETTES = [ // id、名字、气质；id 要和 theme-boot.js 里的一致
  ['mist-atlas', '雾紫晴图', '晴空雾紫'], ['terracotta-pine', '赤陶松烟', '窑火余温'], ['wisteria-sakura', '紫藤樱雾', '暮藤春樱'], ['sunset-lotus', '晚照藕荷', '落日淡金'],
  ['ginkgo-osmanthus', '银杏桂月', '满地明金'], ['amber-sand', '晨沙暖岩', '琥珀褐金'], ['mother-of-pearl', '螺钿微霞', '漆器虹彩'], ['transit-classic', '炭黑线路', '线路橙标'],
];
export const MODES = [['auto', '跟随系统'], ['light', '浅色'], ['dark', '深色']];
const root = document.documentElement;
const now = () => ({ palette: root.dataset.palette, theme: root.dataset.theme || 'auto', lg: root.dataset.transparency || 'auto' });

// 页面上可能同时有两份选择器（顶栏浮层、设置页），一起标出现在选的
function mark(box) {
  const cur = now();
  for (const b of box.querySelectorAll('[data-look]')) b.setAttribute('aria-pressed', String(cur[b.dataset.look] === b.value));
}

export function choose(key, value) {
  if (key === 'palette') {
    value = legacy[value] || value;
    if (!PALETTES.some(([id]) => id === value)) return;
  } else if (key === 'theme' && !MODES.some(([id]) => id === value)) {
    return;
  }
  if (key === 'lg') root.dataset.transparency = value;
  else if (key === 'theme' && value === 'auto') delete root.dataset.theme; else root.dataset[key] = value;
  try { localStorage.setItem('mihomo-kit/' + key, value); } catch { /* 只在这次打开里生效 */ }
  // 地址里带着 ?palette= 预览时自己又选了：以选的为准，不然一刷新又变回预览的那套
  const u = new URL(location.href);
  if (u.searchParams.has(key)) { u.searchParams.delete(key); history.replaceState(null, '', u); }
  document.dispatchEvent(new Event('appearance'));
  mark(document);
  if ((key === 'palette' || key === 'theme') && typeof fetch === 'function') {
    api('PATCH', '/api/settings', { [key]: value }).catch(() => {});
  }
}

export function lookPicker() {
  const option = (tag, key, value, ...kids) => h(tag, { type: 'button', value, 'data-look': key, onclick: () => choose(key, value) }, ...kids);
  const half = (id, scheme) => h('span.sw-half', { 'data-palette': id, 'data-scheme': scheme }, h('span.sw-face'));
  const control = (label, key, modes) => h('.look-mode', null, h('h3', null, label),
    h('.seg', { role: 'group', 'aria-label': label }, modes.map(([k, name]) => option('button', key, k, name))));
  const box = h('.look', null,
    h('.palettes', { role: 'group', 'aria-label': '配色' }, PALETTES.map(([id, name, mood]) =>
      option('button.palette.swatch', 'palette', id,
        h('span.sw-art', { 'aria-hidden': 'true' }, half(id, 'light'), half(id, 'dark'), h('span.sw-glass.lg')),
        h('span.about', null, h('b', null, name), h('small', null, mood))))),
    control('明暗', 'theme', MODES),
    control('玻璃效果', 'lg', [['auto', '自动'], ['on', '完整'], ['off', '降低透明度']]));
  mark(box);
  return box;
}

export function mountLook(bar) {
  const trigger = (cls) => h('button.icon-btn' + cls, { type: 'button', 'aria-label': '外观', title: '外观',
    'aria-haspopup': 'dialog', 'aria-expanded': 'false', 'aria-controls': 'themePopover' }, icon('palette'));
  const desktop = trigger(''), mobile = trigger('.look-btn.lg');
  desktop.id = 'themeTrigger';
  const quick = h('button.icon-btn', { type: 'button', onclick: () => choose('theme', root.dataset.scheme === 'dark' ? 'light' : 'dark') });
  function update() {
    const dark = root.dataset.scheme === 'dark';
    quick.replaceChildren(icon(dark ? 'sun' : 'moon'));
    quick.title = dark ? '切到浅色' : '切到深色';
    quick.setAttribute('aria-label', quick.title);
  }
  update();
  new MutationObserver(update).observe(root, { attributes: true, attributeFilter: ['data-scheme'] });
  const panel = h('.lg.lg-thick', { id: 'themePopover', role: 'dialog', 'aria-label': '外观与配色', hidden: true },
    h('.row.spread', null, h('h2', null, '外观与配色'), h('button.icon-btn', { 'aria-label': '关闭外观', onclick: () => open(false) }, icon('close'))), lookPicker());
  function open(on) {
    panel.hidden = !on;
    for (const b of [desktop, mobile]) b.setAttribute('aria-expanded', String(on));
    if (on) panel.querySelector('[aria-pressed="true"]').focus({ preventScroll: true });
  }
  for (const b of [desktop, mobile]) b.addEventListener('click', () => open(panel.hidden));
  document.addEventListener('pointerdown', (e) => {
    if (![panel, desktop, mobile].some(el => el.contains(e.target))) open(false);
  });
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && !panel.hidden) { open(false); (desktop.offsetWidth ? desktop : mobile).focus(); }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') open(false);
  });
  document.querySelector('.rail-foot').append(quick, desktop);
  bar.append(mobile);
  document.body.append(panel);
}
