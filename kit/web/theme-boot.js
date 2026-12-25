// 画第一帧之前就把配色和明暗写到 <html> 上，刷新时不会先闪一下默认配色。
// 单独成文件、不写在 index.html 里：助手发的 CSP 是 script-src 'self'，内联脚本会被浏览器直接拦掉。
// 必须是 <head> 里的普通脚本，不能加 defer 或 type="module"，那样会等到画完才跑。
(() => {
  const PALETTES = ['mist-atlas', 'terracotta-pine', 'celadon-bamboo', 'sunset-lotus', 'ginkgo-osmanthus', 'tundra-sand', 'mother-of-pearl', 'transit-classic']; // 和 theme.js 里的一致，第一个是默认
  const root = document.documentElement, query = new URLSearchParams(location.search);
  // 地址里的 ?palette=、?theme= 只管这一次打开，不存；没写或写错了才看上次选的
  const pick = (key, valid) => {
    let saved = null;
    try { saved = localStorage.getItem('mihomo-kit/' + key); } catch { /* 浏览器不让网页存东西 */ }
    return [query.get(key), saved].find((v) => valid.includes(v)) || valid[0];
  };
  root.dataset.palette = pick('palette', PALETTES);
  const theme = pick('theme', ['auto', 'light', 'dark']);
  if (theme === 'auto') delete root.dataset.theme; else root.dataset.theme = theme;
})();
