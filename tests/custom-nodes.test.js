// 自建节点（macos/scripts/import-lib.js 里的 validateCustomNode / customProxy）与 Windows 版跑同一份用例：
// node tests/custom-nodes.test.js
const fs = require('fs'), path = require('path'), assert = require('assert');
const src = fs.readFileSync(path.join(__dirname, '..', 'macos', 'scripts', 'import-lib.js'), 'utf8');
const L = new Function(src + '; return {validateCustomNode, validateCustomList, customProxy, cleanCustomNode, customYaml, customLine, groupNames, yamlNodeNames, CUSTOM_TYPES, CUSTOM_FIELDS};')();
const cases = JSON.parse(fs.readFileSync(path.join(__dirname, 'custom-nodes-cases.json'), 'utf8'));

for (const c of cases.render) {
    assert.deepStrictEqual(L.validateCustomNode(c.in, []), [], 'valid case ' + c.in.name);
    // 键的顺序也要和 Windows 一致（两边生成的 custom.yaml 一样）
    assert.strictEqual(JSON.stringify(L.customProxy(c.in)), JSON.stringify(c.out), 'render ' + c.in.name);
}
for (const c of cases.invalid) {
    const errs = L.validateCustomNode(c.in, c.others || []).join('; ');
    assert.ok(errs.includes(c.error), `expected "${c.error}", got "${errs}"`);
}

// 生成的 YAML：每台一行 JSON，名字照样认得出（引号、# 都不怕）
const list = [{ name: '家宽 "落地" #1', type: 'socks5', server: '198.51.100.9', port: '1080', dialer: '香港组', uuid: 'dropped' },
              { name: "it's me", type: 'ss', server: 'a.example.com', port: 8388, password: 'p:w', cipher: 'aes-128-gcm' }];
const clean = list.map(L.cleanCustomNode);
assert.strictEqual(clean[0].uuid, undefined, 'fields of other types are dropped');
assert.deepStrictEqual(L.yamlNodeNames(L.customYaml(clean)), ['家宽 "落地" #1', "it's me"]);
assert.strictEqual(L.customLine(clean[0]), '家宽 "落地" #1 · socks5 · 198.51.100.9:1080 · 经「香港组」');
assert.strictEqual(L.validateCustomList([clean[1], clean[1]]).length, 2, 'duplicate names are reported');

// 「前置」下拉框的分组名
const t = "proxies: []\nproxy-groups:\n  - name: 默认出口\n    type: select\n  - name: '香港组'   # c\n  - {name: 自定, type: select, proxies: [DIRECT]}\nrules:\n  - MATCH,默认出口\n";
assert.deepStrictEqual(L.groupNames(t), ['默认出口', '香港组', '自定']);

// 每种类型都有字段表（和 Windows 的 $CustomNodeFields 对得上）
const ps = fs.readFileSync(path.join(__dirname, '..', 'scripts', 'custom-nodes.ps1'), 'utf8');
for (const [type] of L.CUSTOM_TYPES) {
    const m = new RegExp(`'${type}'\\s*=\\s*@\\(([^)]*)\\)`).exec(ps);
    assert.ok(m, 'PowerShell field list for ' + type);
    const psFields = m[1].split(',').map(x => x.trim().replace(/'/g, ''));
    assert.deepStrictEqual(psFields, L.CUSTOM_FIELDS[type], 'field list for ' + type);
}
console.log('custom-nodes tests passed: ' + cases.render.length + ' render, ' + cases.invalid.length + ' invalid');

// 带前置的节点：被当作前置（及点得进去）的分组加 exclude-filter，绕圈的前置报错
const G = new Function(src + '; return {relayGuard};')();
const MARK = '# 自建节点：带前置的不放这组，防止绕圈';
function excludedGroups(text) {
    const out = []; let cur = null;
    text.split('\n').forEach(l => { const m = /^  -\s+name\s*:\s*(.+)$/.exec(l); if (m) cur = m[1].trim(); else if (l.includes(MARK)) out.push(cur); });
    return out;
}
for (const c of cases.guard.cases) {
    const r = G.relayGuard(cases.guard.config, c.nodes);
    if (c.error) { assert.ok(r.errors.join('; ').includes(c.error), `guard: expected "${c.error}", got "${r.errors.join('; ')}"`); continue; }
    assert.deepStrictEqual(r.errors, [], 'guard no errors for ' + c.nodes[0].name);
    assert.deepStrictEqual(excludedGroups(r.text), c.excluded, 'guard groups for ' + c.nodes[0].name);
    if (c.line) assert.ok(r.text.split('\n').includes(c.line), 'guard line ' + r.text);
    const fronts = r.text.split('\n').filter(l => l.includes('# 自建节点：前置用')).map(l => /^  - name: '(.*)'/.exec(l)[1]);
    assert.deepStrictEqual(fronts, c.fronts || [], 'front groups for ' + c.nodes[0].name);
    if (c.fronts) assert.ok(r.text.includes("    hidden: true\n\n# ---------- 规则 ----------"), 'front group stays inside proxy-groups: ' + r.text);
    // 再跑一遍结果不变（旧的那行先删再加）；节点清空后那行也删掉
    assert.strictEqual(G.relayGuard(r.text, c.nodes).text, r.text, 'guard idempotent');
    assert.strictEqual(G.relayGuard(r.text, []).text, cases.guard.config, 'guard removed when no relays');
}
