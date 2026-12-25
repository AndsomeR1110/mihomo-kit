// 外观：八套配色和明暗。当前选的是哪套就写在 <html> 的 data-palette、data-theme 上（没有 data-theme 是跟随系统），
// 颜色都在 themes.css，打开页面时由 theme-boot.js 先读一遍
import { h } from './core.js';

export const PALETTES = [ // id、名字、气质；id 要和 theme-boot.js 里的一致
  ['mist-atlas', '雾紫晴图', '晴空雾紫'], ['terracotta-pine', '赤陶松烟', '窑火余温'], ['celadon-bamboo', '青瓷竹露', '东方清雅'], ['sunset-lotus', '晚照藕荷', '落日淡金'],
  ['ginkgo-osmanthus', '银杏桂月', '满地明金'], ['tundra-sand', '苔原晨沙', '橄榄苔藓'], ['mother-of-pearl', '螺钿微霞', '漆器虹彩'], ['transit-classic', '炭黑线路', '线路橙标'],
];
export const MODES = [['auto', '跟随系统'], ['light', '浅色'], ['dark', '深色']];
const root = document.documentElement;
const now = () => ({ palette: root.dataset.palette, theme: root.dataset.theme || 'auto' });

// 页面上可能同时有两份选择器（顶栏浮层、设置页），一起标出现在选的
function mark(box) {
  const cur = now();
  for (const b of box.querySelectorAll('[data-look]')) b.setAttribute('aria-pressed', String(cur[b.dataset.look] === b.value));
}

export function choose(key, value) {
  if (key === 'theme' && value === 'auto') delete root.dataset.theme; else root.dataset[key] = value;
  try { localStorage.setItem('mihomo-kit/' + key, value); } catch { /* 只在这次打开里生效 */ }
  // 地址里带着 ?palette= 预览时自己又选了：以选的为准，不然一刷新又变回预览的那套
  const u = new URL(location.href);
  if (u.searchParams.has(key)) { u.searchParams.delete(key); history.replaceState(null, '', u); }
  mark(document);
}

const beads = () => [h('i'), h('i'), h('i')];

export function lookPicker() {
  const option = (tag, key, value, ...kids) => h(tag, { type: 'button', value, 'data-look': key, onclick: () => choose(key, value) }, ...kids);
  const box = h('.look', null,
    h('.seg', { role: 'group', 'aria-label': '外观模式' }, MODES.map(([k, name]) => option('button', 'theme', k, name))),
    h('.palettes', { role: 'group', 'aria-label': '配色' }, PALETTES.map(([id, name, mood]) => option('button.palette', 'palette', id,
      h('span.scene', { 'data-palette': id, 'aria-hidden': 'true' }, beads()),
      h('span.about', null, h('b', null, name), h('small', null, mood)), h('i.ico.check', { 'aria-hidden': 'true' })))));
  mark(box);
  return box;
}

// 顶栏右边的「外观」按钮和它的浮层
export function mountLook(bar) {
  const button = h('button', { id: 'themeTrigger', type: 'button', 'aria-haspopup': 'dialog', 'aria-expanded': 'false', 'aria-controls': 'themePopover' },
    h('span.beads', { 'aria-hidden': 'true' }, beads()), h('span', null, '外观'));
  const panel = h('.glass-strong', { id: 'themePopover', role: 'dialog', 'aria-label': '外观与配色', hidden: true }, h('h2', null, '外观与配色'), lookPicker());
  // 浮层放在顶栏外面：顶栏自己有 backdrop-filter，放里面就糊不到页面内容。右边对齐按钮，窄屏上两边至少留 12px
  const place = () => {
    const r = button.getBoundingClientRect(), w = root.clientWidth;
    panel.style.top = r.bottom + 10 + 'px';
    panel.style.right = Math.max(12, Math.min(w - r.right, w - panel.offsetWidth - 12)) + 'px';
    panel.style.maxHeight = innerHeight - r.bottom - 22 + 'px';
  };
  const open = (on) => {
    panel.hidden = !on;
    button.setAttribute('aria-expanded', String(on));
    if (on) place();
  };
  button.addEventListener('click', () => open(panel.hidden));
  document.addEventListener('pointerdown', (e) => { if (!panel.contains(e.target) && !button.contains(e.target)) open(false); });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !panel.hidden) { open(false); button.focus(); } });
  addEventListener('resize', () => { if (!panel.hidden) place(); });
  bar.append(button);
  bar.after(panel);
}
