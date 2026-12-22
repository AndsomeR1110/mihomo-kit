// CI 专用：用 Chrome 调试协议打开面板逐页截图（panel-shots.sh 调用）。只用 Node 自带的 fetch / WebSocket
const fs = require('fs'), path = require('path');
const out = process.argv[2];
const sleep = ms => new Promise(r => setTimeout(r, ms));
(async () => {
    let tab;
    for (let i = 0; i < 40 && !tab; i++) {
        try { tab = await (await fetch('http://127.0.0.1:19222/json/new?about:blank', { method: 'PUT' })).json(); } catch { await sleep(500); }
    }
    const ws = new WebSocket(tab.webSocketDebuggerUrl);
    await new Promise(r => { ws.onopen = r; });
    let id = 0; const wait = {};
    ws.onmessage = e => { const m = JSON.parse(e.data); if (wait[m.id]) { wait[m.id](m.result || m.error); delete wait[m.id]; } };
    const cdp = (method, params = {}) => new Promise(r => { wait[++id] = r; ws.send(JSON.stringify({ id, method, params })); });
    const js = async x => ((await cdp('Runtime.evaluate', { expression: x, awaitPromise: true, returnByValue: true })).result || {}).value;
    await cdp('Page.enable');
    await cdp('Emulation.setLocaleOverride', { locale: 'zh-CN' });
    await cdp('Network.setUserAgentOverride', { userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36', acceptLanguage: 'zh-CN' });
    const base = 'http://127.0.0.1:19097/ui/';
    for (const scheme of ['light', 'dark']) {
        await cdp('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
        for (const [name, hash, w, h] of [['proxies', '#/proxies', 1280, 800], ['overview', '#/overview', 1280, 800], ['connections', '#/connections', 1280, 800], ['rules', '#/rules', 1280, 800], ['phone', '#/proxies', 390, 844]]) {
            await cdp('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1.5, mobile: w < 500 });
            await cdp('Page.navigate', { url: base + '?hostname=127.0.0.1&port=19097&secret=shot' });
            await sleep(2500);
            await js(`location.hash = ${JSON.stringify(hash)}`);
            await sleep(name === 'overview' ? 6000 : 3000);
            const r = await cdp('Page.captureScreenshot', { format: 'png' });
            fs.writeFileSync(path.join(out, `panel-${name}-${scheme}.png`), Buffer.from(r.data, 'base64'));
            if (scheme === 'light') fs.writeFileSync(path.join(out, `panel-${name}.html`), String(await js('document.documentElement.outerHTML')));
        }
        // 主题真的生效了：zashboard 用的是我们的主题名，主色也读得到；页面不横向溢出
        const got = await js(`(() => { const r = document.querySelector('[data-theme]'); const c = getComputedStyle(r);
            return [r.dataset.theme, c.getPropertyValue('--color-primary').trim(), document.title, document.documentElement.scrollWidth - innerWidth, document.body.innerText.includes('默认出口')].join(' | '); })()`);
        const ok = got && got.startsWith(scheme === 'dark' ? 'mihomo-kit-dark |' : 'mihomo-kit |') && got.endsWith('| true');
        console.log(`::${ok ? 'notice' : 'error'}::面板 ${scheme}：${got}`);
        if (!ok) process.exit(1);
    }
    process.exit(0);
})().catch(e => { console.error(e); process.exit(1); });
