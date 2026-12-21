// 面板外观预置（scripts/panel-branding.ps1 里的 kit-preset.js）：node tests/panel-branding.test.js
// 用假的 localStorage 跑一遍：第一次写主题 / 语言，之后不覆盖你在面板里改过的设置
const fs = require('fs'), path = require('path'), assert = require('assert');
const ps = fs.readFileSync(path.join(__dirname, '..', 'scripts', 'panel-branding.ps1'), 'utf8');
const m = /# >>> kit-preset\.js >>>\r?\n\$PanelPresetJs = @'\r?\n([\s\S]*?)\r?\n'@\r?\n# <<< kit-preset\.js <<</.exec(ps);
assert.ok(m, 'kit-preset.js block between markers');
const js = m[1];

function run(store, lang) {
    const ls = { getItem: k => (k in store ? store[k] : null), setItem: (k, v) => { store[k] = String(v); } };
    new Function('window', 'navigator', js)({ localStorage: ls }, { language: lang });
    return store;
}

// 第一次：两套主题、默认浅 / 深、中文
let s = run({}, 'zh');
const themes = JSON.parse(s['config/custom-themes']);
assert.deepStrictEqual(themes.map(t => t.name), ['mihomo-kit', 'mihomo-kit-dark']);
for (const t of themes) {
    for (const k of ['--color-base-100', '--color-primary', '--color-primary-content', '--color-error-content', '--radius-box', 'color-scheme'])
        assert.ok(t[k], t.name + ' has ' + k);
    for (const [k, v] of Object.entries(t)) if (k.startsWith('--color-')) assert.match(v, /^#[0-9a-f]{6}$/, k);
}
assert.strictEqual(s['config/default-theme'], 'mihomo-kit');
assert.strictEqual(s['config/dark-theme'], 'mihomo-kit-dark');
assert.strictEqual(s['config/language'], 'zh-CN');
assert.strictEqual(run({}, 'zh-HK')['config/language'], 'zh-TW');
assert.strictEqual(run({}, 'en-US')['config/language'], undefined, '非中文系统不改语言');

// 你自己设过的主题、语言、别的自定义主题都保留；已经预置过就不再动
s = run({ 'config/default-theme': 'nord', 'config/language': 'en-US', 'config/custom-themes': JSON.stringify([{ name: 'mine' }]) }, 'zh-CN');
assert.strictEqual(s['config/default-theme'], 'nord');
assert.strictEqual(s['config/language'], 'en-US');
assert.deepStrictEqual(JSON.parse(s['config/custom-themes']).map(t => t.name), ['mine', 'mihomo-kit', 'mihomo-kit-dark']);
s['config/default-theme'] = 'dracula';
s['config/custom-themes'] = '[]';
run(s, 'zh-CN');
assert.strictEqual(s['config/default-theme'], 'dracula');
assert.strictEqual(s['config/custom-themes'], '[]', '同一版本的预置只做一次');

// 预置版本号升级：补回主题，但不改默认主题和语言
s['mihomo-kit/preset'] = '0';
run(s, 'zh-CN');
assert.strictEqual(s['config/default-theme'], 'dracula');
assert.strictEqual(JSON.parse(s['config/custom-themes']).length, 2);

// localStorage 不可用（隐私模式）时不抛错
new Function('window', 'navigator', js)({ get localStorage() { throw new Error('denied'); } }, { language: 'zh' });
console.log('panel-branding tests passed');
