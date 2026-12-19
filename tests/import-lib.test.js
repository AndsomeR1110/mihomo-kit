// macOS 导入核心（macos/scripts/import-lib.js）的纯文本函数单元测试：node tests/import-lib.test.js
// 与 tests/Run-Tests.ps1 里 Windows 版的同名测试对照，两边规则必须一致。
const fs=require('fs'), assert=require('assert');
const src=fs.readFileSync(require('path').join(__dirname,'..','macos','scripts','import-lib.js'),'utf8');
const L=new Function(src+'; return {classify,shareLinkName,namesFromContent,updateLayout,setImportedProviders,updateRegionFilters,base64Loose,yamlNodeNames,REGIONS,BEGIN,END,quoteSingle,jsRegex};')();
const tpl=fs.readFileSync(require('path').join(__dirname,'..','config','config.template.yaml'),'utf8');
const b64=s=>Buffer.from(s,'utf8').toString('base64');
let vm='vmess://'+b64('{"ps":"🇭🇰 香港 02","add":"h"}');
let clash='clash://install-config?url='+encodeURIComponent('https://sub.example.com/x?token=a&b=c')+'&name=A';
let r=L.classify(['# c','https://sub.example.com/link/A',clash,'vless://u@1.2.3.4:443?x=y#HK 01','trojan://p@h:1#US-3  hy2://p@h:2#JP%2004',vm,'wireguard://k@h:1#WG','words','https://sub.example.com/link/A'].join('\r\n'));
assert.deepStrictEqual(r.subscriptions,['https://sub.example.com/link/A','https://sub.example.com/x?token=a&b=c']);
assert.strictEqual(r.links.length,4); assert.ok(r.links.includes('vless://u@1.2.3.4:443?x=y#HK%2001'));
assert.strictEqual(r.unsupported.length,1); assert.strictEqual(r.unknown.length,1);
let rb=L.classify(b64('vless://u@h:1#A\ntrojan://p@h:2#B\n')); assert.strictEqual(rb.links.length,2);
let ry=L.classify('proxies:\n  - {name: WG-1, type: wireguard}\n'); assert.strictEqual(ry.yaml.length,1);
assert.deepStrictEqual(L.classify('sub://'+b64('https://s.example.com/x')+'#n\nmihomo://install-config?url=https%3A%2F%2Fm.example.com%2Fy').subscriptions,['https://s.example.com/x','https://m.example.com/y']);
assert.strictEqual(L.shareLinkName('trojan://p@h:1#%F0%9F%87%AD%F0%9F%87%B0%20HK%2001'),'🇭🇰 HK 01');
assert.strictEqual(L.shareLinkName(vm),'🇭🇰 香港 02');
let rem=b64('香港 SSR').replace(/=+$/,'').replace(/\+/g,'-').replace(/\//g,'_');
assert.strictEqual(L.shareLinkName('ssr://'+b64('1.2.3.4:443:origin:aes-256-cfb:plain:cGFzcw/?remarks='+rem)),'香港 SSR');
assert.deepStrictEqual(L.namesFromContent(b64('vless://u@h:1#US%2001\nss://x@h:2#JP\n')),['US 01','JP']);
assert.deepStrictEqual(L.yamlNodeNames('proxies:\n  - name: HK-1\n    type: ss\n  - {name: "US 2", type: ss}\nproxy-groups:\n  - name: X\n'),['HK-1','US 2']);
// region regex parity
const hk=L.jsRegex(L.REGIONS[0].filter), us=L.jsRegex(L.REGIONS[1].filter);
['HK-Reality','hk-1','🇭🇰 香港 01','Hong Kong 02','[HK] 03'].forEach(n=>assert.ok(hk.test(n),n));
['JP-1','HKG-cdn'].forEach(n=>assert.ok(!hk.test(n),n));
['US-1','🇺🇸 美国','USA LA'].forEach(n=>assert.ok(us.test(n),n)); ['Russia','Australia','南美 01'].forEach(n=>assert.ok(!us.test(n),n));
// template filters identical to ps
L.REGIONS.forEach(rg=>assert.ok(tpl.includes('    filter: '+L.quoteSingle(rg.filter)),rg.name));
// layout migration
let legacy=tpl.replace('    proxies: [香港组, 美国组, 全部节点, 自动选择, DIRECT]','    proxies: [香港组, 美国组, DIRECT]').split('    include-all-providers: true').join('    use: [nodes]')
 .replace('    filter: '+L.quoteSingle(L.REGIONS[0].filter),'    filter: "^HK-"').replace('    filter: '+L.quoteSingle(L.REGIONS[1].filter),'    filter: "^US-"');
legacy=legacy.substring(0,legacy.indexOf('  - name: 全部节点')).replace(/\s+$/,'')+'\n\n'+legacy.substring(legacy.indexOf('# ---------- 规则集'));
let m=L.updateLayout(legacy); assert.ok(m.changes.length>=7, m.changes.join('|'));
assert.ok(m.text.includes('    proxies: [香港组, 美国组, 全部节点, 自动选择, DIRECT]'));
assert.strictEqual(L.updateLayout(m.text).changes.length,0); assert.strictEqual(L.updateLayout(tpl).changes.length,0);
// migrated legacy == template (group part)
const grp=t=>t.substring(t.indexOf('proxy-groups:'),t.indexOf('# ---------- 规则集'));
assert.strictEqual(grp(m.text).replace(/\s+/g,' '),grp(tpl).replace(/\s+/g,' '));
// providers
let ents=[{name:'links',kind:'file',path:'./private/links.txt'},{name:'sub-0a1b2c3d',kind:'http',path:'./private/sub-0a1b2c3d.cache',url:'https://s/x?a="b"'}];
let t1=L.setImportedProviders(tpl,ents); assert.ok(t1.includes('\n  links:\n    type: file\n    path: ./private/links.txt\n')); assert.ok(t1.includes('    url: "https://s/x?a=\\"b\\""'));
assert.strictEqual(L.setImportedProviders(t1,ents),t1); assert.strictEqual(L.setImportedProviders(t1,[]),tpl);
let old=tpl.replace(L.BEGIN+'\n','').replace(L.END+'\n',''); let t2=L.setImportedProviders(old,ents);
assert.ok(t2.indexOf('      lazy: false')<t2.indexOf(L.BEGIN) && t2.indexOf(L.BEGIN)<t2.indexOf('# ---------- 出口分组'));
// region filters
const hkLine='    filter: '+L.quoteSingle(L.REGIONS[0].filter);
let u=L.updateRegionFilters(tpl,['US-1']); assert.ok(!u.text.includes(hkLine)); assert.deepStrictEqual(u.removed,['香港组']);
let back=L.updateRegionFilters(u.text,['HK-1','US-1']); assert.ok(back.text.includes('    include-all-providers: true\n'+hkLine+'\n'));
assert.strictEqual(L.updateRegionFilters(tpl,['🇭🇰 香港','🇺🇸 美国']).text,tpl);
let up=L.updateRegionFilters(tpl.replace(hkLine,'    filter: "^HK-"'),['香港 01','US-1']); assert.ok(up.text.includes(hkLine));
console.log('import-lib.js: all assertions passed');
