// 画第一帧之前就把配色和明暗写到 <html> 上，刷新时不会先闪一下默认配色。
// 单独成文件、不写在 index.html 里：助手发的 CSP 是 script-src 'self'，内联脚本会被浏览器直接拦掉。
// 必须是 <head> 里的普通脚本，不能加 defer 或 type="module"，那样会等到画完才跑。
(() => {
  const PALETTES = ['mist-atlas', 'terracotta-pine', 'wisteria-sakura', 'sunset-lotus', 'ginkgo-osmanthus', 'amber-sand', 'mother-of-pearl', 'transit-classic']; // 和 theme.js 里的一致，第一个是默认
  const legacy = { 'celadon-bamboo': 'wisteria-sakura', 'tundra-sand': 'amber-sand' };
  const root = document.documentElement, query = new URLSearchParams(location.search);
  // 地址里的 ?palette=、?theme= 只管这一次打开，不存；没写或写错了才看上次选的
  const pick = (key, valid) => {
    let saved = null;
    try { saved = localStorage.getItem('mihomo-kit/' + key); } catch { /* 浏览器不让网页存东西 */ }
    return [query.get(key), saved].map(v => legacy[v] || v).find((v) => valid.includes(v)) || valid[0];
  };
  root.dataset.palette = pick('palette', PALETTES);
  const theme = pick('theme', ['auto', 'light', 'dark']);
  if (theme === 'auto') delete root.dataset.theme; else root.dataset.theme = theme;
  root.dataset.transparency = pick('lg', ['auto', 'on', 'off']);
  const scheme = matchMedia('(prefers-color-scheme: dark)');
  const reduced = matchMedia('(prefers-reduced-transparency: reduce)');
  function apply() {
    root.dataset.scheme = root.dataset.theme || (scheme.matches ? 'dark' : 'light');
    const mode = root.dataset.transparency;
    root.dataset.lg = mode === 'auto' ? (reduced.matches ? 'off' : 'on') : mode;
  }
  scheme.addEventListener('change', apply);
  reduced.addEventListener('change', apply);
  document.addEventListener('appearance', apply);
  apply();
})();
