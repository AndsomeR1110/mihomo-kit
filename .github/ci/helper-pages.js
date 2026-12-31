// CI 专用：用真的 Chrome 打开助手的页面（kit/web + 编出来的演示数据 kit/preview/mock.js），逐页检查并截图。
// 检查：脚本不报错、页面不横着溢出、按钮和表格的字不被切掉、深浅两种外观都有内容。只用 Node 自带的东西。
//   node .github/ci/helper-pages.js 输出文件夹 [Chrome 程序]
const fs = require('fs'), os = require('os'), path = require('path'), http = require('http'), { spawn } = require('child_process');
const out = path.resolve(process.argv[2] || 'shots'), chrome = process.argv[3] || 'google-chrome';
const kit = path.join(__dirname, '../../kit'), web = path.join(kit, 'web');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml' };
const PAGES = fs.readFileSync(path.join(web, 'main.js'), 'utf8').match(/const PAGES = \[([\s\S]*?)\];/)[1].match(/\['([a-z]*)', '/g).map((s) => s.slice(2, -4)).concat('updates', 'rescue', 'welcome');

// 在页面里量：溢出的、被切掉的
const MEASURE = `(() => {
  const bad = [], W = document.documentElement.clientWidth;
  const inScroller = (e) => { for (let p = e.parentElement; p; p = p.parentElement) if (/auto|scroll/.test(getComputedStyle(p).overflowX)) return true; return false; };
  const name = (e) => e.tagName.toLowerCase() + (e.className && e.className.baseVal === undefined ? '.' + e.className : '') + '「' + e.textContent.trim().slice(0, 24) + '」';
  for (const e of document.querySelectorAll('body *')) {
    const s = getComputedStyle(e), r = e.getBoundingClientRect();
    if (!r.width || s.visibility === 'hidden' || e.closest('svg') && e.tagName !== 'svg') continue;
    if ((r.right > W + 1 || r.left < -1) && !inScroller(e)) bad.push('超出屏幕 ' + Math.round(r.right - W) + 'px：' + name(e));
    if (/^(BUTTON|A|TH|SUMMARY|SELECT)$/.test(e.tagName) && s.textOverflow !== 'ellipsis' && e.scrollWidth > e.clientWidth + 1 && s.display !== 'inline') bad.push('字被切掉：' + name(e));
    if (e.tagName === 'BUTTON' && r.height > 60 && e.textContent.trim() && !e.children.length) bad.push('按钮折成多行：' + name(e));
  }
  return { over: document.documentElement.scrollWidth - W, bad: [...new Set(bad)].slice(0, 12), text: document.getElementById('page').innerText.length, h: document.documentElement.scrollHeight };
})()`;

(async () => {
  fs.mkdirSync(out, { recursive: true });
  const server = http.createServer((q, w) => {
    let f = decodeURIComponent(q.url.split('?')[0]);
    if (f === '/') f = '/index.html';
    const file = f === '/mock.js' ? path.join(kit, 'preview/mock.js') : path.join(web, path.normalize(f));
    if (!fs.existsSync(file)) { w.writeHead(404).end(); return; }
    let body = fs.readFileSync(file);
    if (f === '/index.html') body = String(body).replace('<script type="module"', '<script src="mock.js"></script>\n<script type="module"');
    w.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-store' }).end(body);
  }).listen(0, '127.0.0.1');
  await new Promise((r) => server.once('listening', r));
  const base = 'http://127.0.0.1:' + server.address().port + '/', profile = fs.mkdtempSync(path.join(os.tmpdir(), 'kit-chrome-'));
  const browser = spawn(chrome, ['--headless=new', '--no-sandbox', '--hide-scrollbars', '--lang=zh-CN', '--remote-debugging-port=19333', '--user-data-dir=' + profile, 'about:blank'], { stdio: 'ignore' });
  let tab;
  for (let i = 0; i < 40 && !tab; i++) { try { tab = await (await fetch('http://127.0.0.1:19333/json/new?about:blank', { method: 'PUT' })).json(); } catch { await sleep(500); } }
  const ws = new WebSocket(tab.webSocketDebuggerUrl);
  await new Promise((r) => { ws.onopen = r; });
  let id = 0, failed = 0, errors = [];
  const wait = {};
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (wait[m.id]) { wait[m.id](m.result || m.error); delete wait[m.id]; }
    if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text);
    if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push(m.params.args.map((a) => a.value || a.description).join(' '));
  };
  const cdp = (method, params = {}) => new Promise((r) => { wait[++id] = r; ws.send(JSON.stringify({ id, method, params })); });
  const js = async (x) => ((await cdp('Runtime.evaluate', { expression: x, awaitPromise: true, returnByValue: true })).result || {}).value;
  await cdp('Page.enable'); await cdp('Runtime.enable'); await cdp('Emulation.setLocaleOverride', { locale: 'zh-CN' });
  for (const scheme of ['light', 'dark']) {
    await cdp('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }, { name: 'prefers-reduced-motion', value: 'reduce' }] });
    for (const [size, w, h] of [['pc', 1100, 800], ['phone', 390, 844]]) for (const p of PAGES) {
      errors = [];
      await cdp('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1.5, mobile: size === 'phone' });
      await cdp('Page.navigate', { url: base + '?' + scheme + size + p + '#/' + (p === 'welcome' ? '' : p) }); // welcome：没有节点时的首页，演示数据看地址里有没有这个词
      await sleep(1300);
      // 折叠起来的也打开量一遍
      await js("document.querySelectorAll('details').forEach((d) => { d.open = true; })"); await sleep(150);
      const m = await js(MEASURE);
      const shot = await cdp('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width: w, height: Math.min(m.h, 4000), scale: 1 } });
      fs.writeFileSync(path.join(out, `kit-${p || 'home'}-${size}-${scheme}.png`), Buffer.from(shot.data, 'base64'));
      const bad = [...errors.map((e) => '脚本报错：' + e), ...(m.over > 0 ? ['整页横向溢出 ' + m.over + 'px'] : []), ...m.bad, ...(m.text < 60 ? ['页面几乎是空的'] : [])];
      if (bad.length) failed++;
      console.log(`${bad.length ? '✗' : '✓'} ${p || 'home'} ${size} ${scheme}：${m.text} 字，高 ${m.h}`);
      bad.forEach((b) => console.log(`::error::${p || 'home'} ${size} ${scheme}：${b.replace(/\n/g, ' ').slice(0, 300)}`));
    }
  }
  ws.close(); browser.kill(); server.close();
  await sleep(500); fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
