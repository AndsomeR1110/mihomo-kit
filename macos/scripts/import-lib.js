// macOS 版「导入节点」的核心：识别粘贴的内容、维护 config/private 里的导入文件、
// 把它们渲染成 config.yaml 里 proxy-providers 下标记之间的导入源、升级老分组、按节点名维护地区 filter。
// 与 Windows 版 scripts/import-lib.ps1 同一套规则；分享链接不在这里转换，交给内核自己解析。
// 用系统自带的 JavaScript for Automation 运行：
//   osascript -l JavaScript import-lib.js import <套件根目录> <输入文件> <新 config 输出路径>
//   osascript -l JavaScript import-lib.js sync   <套件根目录> <新 config 输出路径>
//   osascript -l JavaScript import-lib.js list   <套件根目录>
// 上半部分是纯文本函数（不依赖 ObjC，CI 里也用 node 跑单元测试），下半部分 run() 负责读写文件。

var SHARE_SCHEMES = ['vless', 'vmess', 'trojan', 'ss', 'ssr', 'hysteria', 'hysteria2', 'hy2', 'tuic', 'anytls',
                     'socks', 'socks5', 'socks5h', 'mierus'];
var CLIENT_SCHEMES = ['clash', 'clash-verge', 'clashx', 'clashmeta', 'clash-meta', 'mihomo', 'mihomo-party',
                      'flclash', 'stash', 'sing-box', 'hiddify', 'nekobox', 'karing'];
var UNSUPPORTED_SCHEMES = ['wireguard', 'wg', 'juicity', 'naive+https', 'naive+quic', 'brook', 'snell'];
var BEGIN = '  # >>> imported-providers >>>';
var END = '  # <<< imported-providers <<<';
var HEALTH = '{ enable: true, url: https://www.gstatic.com/generate_204, interval: 600, timeout: 5000, lazy: false }';
var REGIONS = [
    { name: '香港组', legacy: '^HK-', filter: '(?i)^HK-|港|hong ?kong|🇭🇰|\\bHK\\b' },
    { name: '美国组', legacy: '^US-', filter: '(?i)^US-|美国|美國|united ?states|🇺🇸|\\bUSA?\\b' }
];
var NEW_GROUPS = [
    ['全部节点', ['  - name: 全部节点            # 想用哪个点哪个（日本、新加坡等也在这里）',
                 '    type: select',
                 '    include-all-providers: true',
                 '    empty-fallback: REJECT']],
    ['自动选择', ['  - name: 自动选择            # 定时测速，自动用延迟最低的节点',
                 '    type: url-test',
                 '    include-all-providers: true',
                 '    url: https://www.gstatic.com/generate_204',
                 '    interval: 300',
                 '    tolerance: 50',
                 '    lazy: true',
                 '    empty-fallback: REJECT']]
];

// ---------- 小工具 ----------
function utf8Decode(bytes) {
    var out = '', i = 0;
    while (i < bytes.length) {
        var b = bytes[i++], cp, need;
        if (b < 0x80) { out += String.fromCharCode(b); continue; }
        if (b >= 0xC2 && b < 0xE0) { cp = b & 0x1F; need = 1; }
        else if (b >= 0xE0 && b < 0xF0) { cp = b & 0x0F; need = 2; }
        else if (b >= 0xF0 && b < 0xF5) { cp = b & 0x07; need = 3; }
        else return null;
        while (need-- > 0) {
            if (i >= bytes.length || (bytes[i] & 0xC0) !== 0x80) return null;
            cp = (cp << 6) | (bytes[i++] & 0x3F);
        }
        out += String.fromCodePoint(cp);
    }
    return out;
}

function base64Loose(text) {
    if (!text) return null;
    var s = String(text).replace(/\s+/g, '');
    if (s.length < 4 || !/^[A-Za-z0-9+/_=-]+$/.test(s)) return null;
    s = s.replace(/=+$/, '').replace(/-/g, '+').replace(/_/g, '/');
    if (s.length % 4 === 1) return null;
    var alpha = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    var bytes = [], buf = 0, bits = 0;
    for (var i = 0; i < s.length; i++) {
        buf = (buf << 6) | alpha.indexOf(s[i]);
        bits += 6;
        if (bits >= 8) { bits -= 8; bytes.push((buf >> bits) & 0xFF); }
    }
    return utf8Decode(bytes);
}

function schemeOf(t) {
    var m = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//.exec(t);
    return m ? m[1].toLowerCase() : '';
}

function queryParam(url, name) {
    var q = url.split('#')[0], qi = q.indexOf('?');
    if (qi < 0) return null;
    var pairs = q.substring(qi + 1).split('&');
    for (var i = 0; i < pairs.length; i++) {
        var eq = pairs[i].indexOf('=');
        if (eq > 0 && pairs[i].substring(0, eq).toLowerCase() === name.toLowerCase()) {
            var v = pairs[i].substring(eq + 1).replace(/\+/g, '%20');
            try { return decodeURIComponent(v); } catch (e) { return v; }
        }
    }
    return null;
}

function cleanSubscriptionUrl(u) {
    if (!u) return null;
    u = String(u).trim();
    if (!/^https?:\/\/[^\s\x00-\x1F\x7F]+$/.test(u)) return null;
    var host = /^https?:\/\/(?:[^@/?#]*@)?([^/?#:]+|\[[^\]]+\])/.exec(u);
    return host && host[1] ? u : null;
}

function shortHash(s) {           // FNV-1a 32 位，只用来给导入源起个稳定的名字
    var h = 0x811c9dc5;
    for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193) >>> 0; }
    return ('0000000' + h.toString(16)).slice(-8);
}

// ---------- 订阅响应头：更新间隔 / 流量 / 到期 / 成员页（与 common.ps1 的 Get-SubscriptionHeaderInfo 同一套规则） ----------
function parseHeaders(text) {         // curl -D 的输出；跟随跳转时有多段，只取最后一段
    var h = {};
    String(text || '').replace(/\r/g, '').split('\n').forEach(function (l) {
        if (/^HTTP\/\S+\s+\d{3}/.test(l)) { h = {}; return; }
        var i = l.indexOf(':');
        if (i <= 0) return;
        var k = l.substring(0, i).trim().toLowerCase();
        if (k) h[k] = l.substring(i + 1).trim();
    });
    return h;
}

function parseUserinfo(v) {
    if (!v) return null;
    var r = {}, n = 0;
    String(v).split(';').forEach(function (p) {
        var m = /^\s*(upload|download|total|expire)\s*=\s*(\d{1,19})\s*$/i.exec(p);
        if (m) { r[m[1].toLowerCase()] = Number(m[2]); n++; }
    });
    if (!n) return null;
    return { upload: r.upload || 0, download: r.download || 0, total: r.total || 0, expire: r.expire || 0 };
}

function safeWebPage(u) {
    u = String(u || '').trim();
    if (!u || u.length > 512 || !/^https:\/\/[^\s\x00-\x1F\x7F"'<>`\\]+$/.test(u)) return '';
    var m = /^https:\/\/([^/?#]*)/.exec(u);
    if (!m || !m[1] || m[1].indexOf('@') >= 0) return '';
    return u;
}

function profileTitle(v) {
    var t = String(v || '').trim();
    var m = /^base64:(.+)$/.exec(t);
    if (m) { t = base64Loose(m[1]); if (t === null) return ''; }
    t = t.replace(/[\x00-\x1F\x7F]/g, '').trim();
    return t.length > 60 ? t.substring(0, 60) : t;
}

function headerInfo(h) {
    h = h || {};
    var hours = /^\s*\d+\s*$/.test(h['profile-update-interval'] || '') ? parseInt(h['profile-update-interval'], 10) : 0;
    return {
        interval: hours >= 1 && hours <= 168 ? hours * 3600 : 0,
        webPage: safeWebPage(h['profile-web-page-url']),
        title: profileTitle(h['profile-title']),
        usage: parseUserinfo(h['subscription-userinfo'])
    };
}

function formatBytes(b) {             // 和面板一致：1 GB = 10^9 字节
    b = Math.max(0, Number(b) || 0);
    if (b >= 1e12) return (b / 1e12).toFixed(2) + ' TB';
    if (b >= 1e9) return (b / 1e9).toFixed(1) + ' GB';
    if (b >= 1e6) return (b / 1e6).toFixed(1) + ' MB';
    if (b >= 1e3) return Math.round(b / 1e3) + ' KB';
    return Math.round(b) + ' B';
}

function pad2(n) { return (n < 10 ? '0' : '') + n; }
function ymd(d) { return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()); }

// 一行流量 / 到期说明；u 的字段大小写都认（响应头是小写，内核 subscriptionInfo 是 Upload / Download / Total / Expire）
function formatUsage(u, now) {
    if (!u) return '';
    var g = function (k) { return Number(u[k] !== undefined ? u[k] : u[k.charAt(0).toUpperCase() + k.slice(1)]) || 0; };
    var used = g('upload') + g('download'), total = g('total'), exp = g('expire'), parts = [];
    if (total > 0) {
        var head = '已用 ' + formatBytes(used) + ' / 共 ' + formatBytes(total);
        parts.push(used >= total ? head + '，已用完' : head + '，剩 ' + formatBytes(total - used));
    } else {
        parts.push('已用 ' + formatBytes(used));
    }
    if (exp > 0) {
        now = now || new Date();
        var at = new Date(exp * 1000);
        var days = Math.round((new Date(at.getFullYear(), at.getMonth(), at.getDate()) - new Date(now.getFullYear(), now.getMonth(), now.getDate())) / 86400000);
        if (days < 0) parts.push('已于 ' + ymd(at) + ' 到期');
        else if (days === 0) parts.push('今天到期');
        else parts.push(ymd(at) + ' 到期（还有 ' + days + ' 天）');
    }
    return parts.join('，');
}

function intervalText(sec) {
    if (sec % 86400 === 0) return (sec / 86400) + ' 天';
    if (sec % 3600 === 0) return (sec / 3600) + ' 小时';
    return Math.max(1, Math.floor(sec / 60)) + ' 分钟';
}

function splitLines(text) {
    var out = [];
    String(text || '').replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split('\n').forEach(function (line) {
        line.split(/\s+(?=[A-Za-z][A-Za-z0-9+.-]*:\/\/)/).forEach(function (p) { p = p.trim(); if (p) out.push(p); });
    });
    return out;
}

function formatShareLink(l) {
    l = l.trim();
    var h = l.indexOf('#');
    return h < 0 ? l : l.substring(0, h) + '#' + l.substring(h + 1).replace(/ /g, '%20');
}

function yamlScalar(raw) {
    var s = String(raw).replace(/^\s+/, '');
    if (s[0] === '"') { var m = /^"((?:[^"\\]|\\.)*)"/.exec(s); return m ? m[1].replace(/\\(.)/g, '$1') : s; }
    if (s[0] === "'") { var n = /^'((?:[^']|'')*)'/.exec(s); return n ? n[1].replace(/''/g, "'") : s; }
    return s.replace(/\s+#.*$/, '').trim();
}

// Clash YAML 里 proxies 下的节点名（够判断地区就行，不是完整的 YAML 解析）
function yamlNodeNames(text) {
    var names = [], lines = String(text || '').replace(/\r\n?/g, '\n').split('\n'), inProxies = !/^proxies\s*:/m.test(text);
    for (var i = 0; i < lines.length; i++) {
        var l = lines[i];
        if (/^proxies\s*:/.test(l)) { inProxies = true; continue; }
        if (inProxies && /^[A-Za-z0-9_-]+\s*:/.test(l)) { if (/^proxies/.test(l)) continue; break; }
        if (!inProxies) continue;
        var f = /^\s*-\s*\{(.*)\}\s*(?:#.*)?$/.exec(l);
        if (f) { var fm = /(?:^|,)\s*["']?name["']?\s*:\s*("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[^,}]+)/.exec(f[1]); if (fm) names.push(yamlScalar(fm[1])); continue; }
        var b = /^\s*-\s+["']?name["']?\s*:\s*(.+)$/.exec(l);
        if (b) { names.push(yamlScalar(b[1])); continue; }
        var c = /^\s+["']?name["']?\s*:\s*(.+)$/.exec(l);
        if (c && i > 0 && /^\s*-\s*(?:[A-Za-z"']|$)/.test(lines[i - 1])) names.push(yamlScalar(c[1]));
    }
    return names.filter(function (n) { return n; });
}

function isClashYaml(text) {
    if (/^proxies\s*:/m.test(text)) return true;
    if (/^\s*-\s*\{.*\bname\s*:/m.test(text) || /^\s*-\s+name\s*:/m.test(text)) return yamlNodeNames(text).length > 0;
    return false;
}

// ---------- 识别 ----------
function classify(text, depth) {
    var r = { subscriptions: [], links: [], yaml: [], unsupported: [], unknown: [] };
    text = String(text || '').replace(/^\uFEFF/, '');
    if (!text.trim()) return r;
    if (isClashYaml(text)) { r.yaml.push(text.replace(/\r\n?/g, '\n')); return r; }
    if (!depth && text.indexOf('://') < 0) {
        var dec = base64Loose(text);
        if (dec && dec.indexOf('://') >= 0) return classify(dec, 1);
    }
    function addSub(u) { if (u && r.subscriptions.indexOf(u) < 0) r.subscriptions.push(u); }
    splitLines(text).forEach(function (line) {
        if (line[0] === '#' || line.indexOf('//') === 0) return;
        var sc = schemeOf(line), u;
        if (sc === 'http' || sc === 'https') {
            u = cleanSubscriptionUrl(line);
            if (u) addSub(u); else r.unknown.push(line);
        } else if (CLIENT_SCHEMES.indexOf(sc) >= 0) {
            u = cleanSubscriptionUrl(queryParam(line, 'url'));
            if (u) addSub(u); else r.unknown.push(line);
        } else if (sc === 'sub') {
            u = cleanSubscriptionUrl(base64Loose(line.substring(6).split('#')[0]));
            if (u) addSub(u); else r.unknown.push(line);
        } else if (SHARE_SCHEMES.indexOf(sc) >= 0) {
            var l = formatShareLink(line);
            if (/^\S+$/.test(l)) { if (r.links.indexOf(l) < 0) r.links.push(l); }
            else r.unknown.push(line);
        } else if (UNSUPPORTED_SCHEMES.indexOf(sc) >= 0) {
            r.unsupported.push(line);
        } else {
            r.unknown.push(line);
        }
    });
    return r;
}

function shareLinkName(link) {
    var sc = schemeOf(link);
    if (!sc) return null;
    var body = link.substring(sc.length + 3);
    try {
        if (sc === 'vmess') {
            var j = base64Loose(body.split('#')[0]);
            if (j) { var o = JSON.parse(j); if (o.ps) return String(o.ps); }
        } else if (sc === 'ssr') {
            var plain = base64Loose(body);
            if (plain) {
                var rm = queryParam('x://h/' + plain.substring(Math.max(0, plain.indexOf('/'))), 'remarks');
                if (rm) { var n = base64Loose(rm); if (n) return n; }
            }
        }
    } catch (e) { /* 名字解不出来不影响导入 */ }
    var h = link.indexOf('#');
    if (h >= 0 && h < link.length - 1) { try { return decodeURIComponent(link.substring(h + 1)); } catch (e2) { return link.substring(h + 1); } }
    return null;
}

function namesFromContent(text) {
    var y = yamlNodeNames(text);
    if (y.length) return y;
    var p = classify(text);
    return p.links.map(shareLinkName).filter(function (n) { return n; })
        .concat(p.yaml.reduce(function (a, t) { return a.concat(yamlNodeNames(t)); }, []));
}

// ---------- config.yaml 文本处理 ----------
function splitCfg(text) { return String(text).replace(/\r\n?/g, '\n').split('\n'); }
function joinCfg(lines, original) { return lines.join(/\r\n/.test(original) ? '\r\n' : '\n'); }
function quoteSingle(v) { return "'" + v.replace(/'/g, "''") + "'"; }
function jsRegex(filter) {
    var flags = '';
    if (filter.indexOf('(?i)') === 0) { filter = filter.substring(4); flags = 'i'; }
    return new RegExp(filter, flags);
}

function findGroup(lines, name) {
    var pg = -1, i;
    for (i = 0; i < lines.length; i++) if (/^proxy-groups\s*:\s*(?:#.*)?$/.test(lines[i])) { pg = i; break; }
    if (pg < 0) return null;
    var pgEnd = lines.length;
    for (i = pg + 1; i < lines.length; i++) if (/^\S/.test(lines[i]) && lines[i][0] !== '#') { pgEnd = i; break; }
    var g = { sectionStart: pg, sectionEnd: pgEnd, start: -1, end: -1 };
    for (i = pg + 1; i < pgEnd; i++) {
        var m = /^  -\s+name\s*:\s*(.+)$/.exec(lines[i]);
        if (m && yamlScalar(m[1]) === name) { g.start = i; break; }
    }
    if (g.start < 0) return g;
    g.end = pgEnd;
    for (i = g.start + 1; i < pgEnd; i++) if (/^  -\s+/.test(lines[i]) || /^\S/.test(lines[i])) { g.end = i; break; }
    while (g.end > g.start + 1 && lines[g.end - 1].trim() === '') g.end--;
    return g;
}

function renderProviders(entries) {
    var out = [];
    entries.forEach(function (e) {
        out.push('  ' + e.name + ':', '    type: ' + e.kind);
        if (e.kind === 'http') out.push('    url: "' + e.url.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"', '    interval: ' + (e.interval > 0 ? e.interval : 86400));
        out.push('    path: ' + e.path, '    health-check: ' + HEALTH);
    });
    return out;
}

function setImportedProviders(text, entries) {
    var lines = splitCfg(text), b = lines.indexOf(BEGIN), e = lines.indexOf(END), i;
    if (b < 0 || e <= b) {
        lines = lines.filter(function (l) { return l !== BEGIN && l !== END; });
        var pp = -1;
        for (i = 0; i < lines.length; i++) if (/^proxy-providers\s*:\s*(?:#.*)?$/.test(lines[i])) { pp = i; break; }
        if (pp < 0) throw new Error('config.yaml 缺少 proxy-providers 段，无法添加导入的节点');
        var last = pp;
        for (i = pp + 1; i < lines.length; i++) { if (/^\S/.test(lines[i])) break; if (lines[i].trim()) last = i; }
        lines.splice(last + 1, 0, BEGIN, END);
        b = last + 1; e = last + 2;
    }
    lines.splice.apply(lines, [b + 1, e - b - 1].concat(renderProviders(entries)));
    return joinCfg(lines, text);
}

function updateLayout(text) {
    var lines = splitCfg(text), changes = [], skipped = [], i, g;
    REGIONS.forEach(function (rg) {
        g = findGroup(lines, rg.name);
        if (!g || g.start < 0) { skipped.push('找不到「' + rg.name + '」'); return; }
        var useIdx = -1, useOk = false, hasAll = false;
        for (i = g.start + 1; i < g.end; i++) {
            if (/^    use\s*:\s*\[\s*nodes\s*\]\s*(?:#.*)?$/.test(lines[i])) { useIdx = i; useOk = true; }
            else if (/^    use\s*:/.test(lines[i])) useIdx = i;
            else if (/^    include-all-providers\s*:\s*true/.test(lines[i])) hasAll = true;
            else { var f = /^    filter\s*:\s*(.+)$/.exec(lines[i]); if (f && yamlScalar(f[1]) === rg.legacy) { lines[i] = '    filter: ' + quoteSingle(rg.filter); changes.push(rg.name + ' 按名字自动归类'); } }
        }
        if (!hasAll) {
            if (useOk) { lines[useIdx] = '    include-all-providers: true'; changes.push(rg.name + ' 改为包含所有节点来源'); }
            else skipped.push(rg.name + ' 的 use: 改过，没有动');
        }
    });
    NEW_GROUPS.forEach(function (ng) {
        g = findGroup(lines, ng[0]);
        if (!g) return;
        if (g.start >= 0) return;
        var last = g.sectionStart;
        for (i = g.sectionStart + 1; i < g.sectionEnd; i++) if (lines[i].trim() && lines[i][0] !== '#') last = i;
        lines.splice.apply(lines, [last + 1, 0, ''].concat(ng[1]));
        changes.push('新增分组「' + ng[0] + '」');
    });
    g = findGroup(lines, '默认出口');
    if (g && g.start >= 0) {
        for (i = g.start + 1; i < g.end; i++) {
            var m = /^(    proxies\s*:\s*)\[(.*)\](\s*(?:#.*)?)$/.exec(lines[i]);
            if (!m) continue;
            var items = m[2].split(',').map(function (x) { return x.trim(); }).filter(function (x) { return x; });
            var want = ['全部节点', '自动选择'].filter(function (x) { return items.indexOf(x) < 0; });
            if (want.length) {
                var pos = items.indexOf('DIRECT'); if (pos < 0) pos = items.length;
                items.splice.apply(items, [pos, 0].concat(want));
                lines[i] = m[1] + '[' + items.join(', ') + ']' + m[3];
                changes.push('「默认出口」可以选「全部节点」「自动选择」');
            }
            break;
        }
    }
    return { text: joinCfg(lines, text), changes: changes, skipped: skipped };
}

function updateRegionFilters(text, names) {
    names = (names || []).filter(function (n) { return n; });
    var res = { text: text, removed: [], restored: [] };
    if (!names.length) return res;
    var lines = splitCfg(text);
    REGIONS.forEach(function (rg) {
        var g = findGroup(lines, rg.name), i;
        if (!g || g.start < 0) return;
        var fIdx = -1, fVal = null, anchor = g.start;
        for (i = g.start + 1; i < g.end; i++) {
            var f = /^    filter\s*:\s*(.+)$/.exec(lines[i]);
            if (f) { fIdx = i; fVal = yamlScalar(f[1]); }
            else if (/^    (?:use|include-all-providers|include-all|type|proxies)\s*:/.test(lines[i])) {
                anchor = i;
                while (anchor + 1 < g.end && /^\s{5,}\S|^\s{4,}-\s/.test(lines[anchor + 1])) anchor++;
            }
        }
        var re = jsRegex(rg.filter);
        var matchNew = names.some(function (n) { return re.test(n); });
        var line = '    filter: ' + quoteSingle(rg.filter);
        if (fIdx >= 0) {
            if (fVal !== rg.legacy && fVal !== rg.filter) return;
            var cur = jsRegex(fVal);
            if (names.some(function (n) { return cur.test(n); })) return;
            if (matchNew) { lines[fIdx] = line; res.restored.push(rg.name); }
            else { lines.splice(fIdx, 1); res.removed.push(rg.name); }
        } else if (matchNew) {
            lines.splice(anchor + 1, 0, line);
            res.restored.push(rg.name);
        }
    });
    if (res.removed.length || res.restored.length) res.text = joinCfg(lines, text);
    return res;
}

function isPlaceholderText(t) { return /__[A-Z0-9_]+__/.test(String(t).replace(/^\s*#.*$/mg, '')); }

// ---------- 读写文件（JXA） ----------
function readFile(p) {
    var s = $.NSString.stringWithContentsOfFileEncodingError(p, $.NSUTF8StringEncoding, null);
    return s.isNil() ? null : s.js;
}
function writeFile(p, text) {
    $(text).writeToFileAtomicallyEncodingError(p, true, $.NSUTF8StringEncoding, null);
}
function exists(p) { return $.NSFileManager.defaultManager.fileExistsAtPath(p); }
function listDir(p) {
    var a = $.NSFileManager.defaultManager.contentsOfDirectoryAtPathError(p, null);
    return a.isNil() ? [] : ObjC.deepUnwrap(a);
}
function readLines(p) {
    var t = readFile(p);
    return t === null ? [] : splitLines(t).filter(function (l) { return l[0] !== '#'; });
}
function shell(cmd) {
    var app = Application.currentApplication();
    app.includeStandardAdditions = true;
    return app.doShellScript(cmd);
}
function sq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

function entriesFor(priv) {
    var e = [];
    var links = readLines(priv + '/links.txt').filter(function (l) { return SHARE_SCHEMES.indexOf(schemeOf(l)) >= 0; });
    if (links.length) e.push({ name: 'links', kind: 'file', path: './private/links.txt', count: links.length });
    readLines(priv + '/subscriptions.txt').forEach(function (u) {
        u = cleanSubscriptionUrl(u);
        if (!u) return;
        var id = 'sub-' + shortHash(u);
        if (!e.some(function (x) { return x.name === id; })) e.push({ name: id, kind: 'http', path: './private/' + id + '.cache', url: u });
    });
    listDir(priv).filter(function (f) { return /^import-[0-9a-f]{8}\.yaml$/.test(f); }).sort().forEach(function (f) {
        e.push({ name: f.replace(/\.yaml$/, ''), kind: 'file', path: './private/' + f });
    });
    return e;
}

// 拉一次订阅：内容 + 响应头。拉不到返回 null
function fetchSub(url) {
    var out;
    try {
        out = shell('T=$(mktemp -d) && trap \'rm -rf "$T"\' EXIT && curl -sSL --fail -A mihomo/1.19.32 --max-time 20 -D "$T/h" -o "$T/b" ' + sq(url) +
                    ' && cat "$T/h" && printf "\\n@@BODY@@\\n" && cat "$T/b"');
    } catch (x) { return null; }
    out = String(out).replace(/\r\n?/g, '\n');   // do shell script 默认把换行换成 \r
    var i = out.indexOf('\n@@BODY@@\n');
    if (i < 0) return null;
    return { headers: parseHeaders(out.substring(0, i)), body: out.substring(i + 10) };
}

// 每个订阅一份 <名字>.meta.json：成员页、名称、更新间隔（菜单栏「订阅」和 status 用；拉不到订阅时沿用上次的间隔）
function metaPath(priv, name) { return priv + '/' + name + '.meta.json'; }
function readMeta(priv, name) {
    try { var m = JSON.parse(readFile(metaPath(priv, name)) || 'null'); return m && typeof m === 'object' ? m : null; } catch (x) { return null; }
}

function allNames(priv, entries, report) {
    var names = [];
    var nodes = readFile(priv + '/nodes.yaml');
    if (nodes) names = names.concat(yamlNodeNames(nodes));
    readLines(priv + '/links.txt').forEach(function (l) { var n = shareLinkName(l); if (n) names.push(n); });
    entries.forEach(function (e) {
        if (e.kind === 'http') {
            var f = fetchSub(e.url);
            if (f) {
                names = names.concat(namesFromContent(f.body));
                var info = headerInfo(f.headers);
                var host = (/^https?:\/\/(?:[^@/?#]*@)?([^/?#:]+)/.exec(e.url) || [])[1] || '';
                writeFile(metaPath(priv, e.name), JSON.stringify({ host: host, title: info.title, web_page_url: info.webPage,
                    interval_sec: info.interval, saved_at: new Date().toISOString() }, null, 2) + '\n');
                if (report) {
                    var label = info.title || host;
                    if (info.usage) report.push('订阅 ' + label + '：' + formatUsage(info.usage));
                    if (info.interval > 0) report.push('订阅 ' + label + '：按服务端设置每 ' + intervalText(info.interval) + '自动更新');
                }
            }
            var m = readMeta(priv, e.name);
            if (m && m.interval_sec > 0 && m.interval_sec <= 168 * 3600) e.interval = m.interval_sec;
        } else if (e.name !== 'links') {
            names = names.concat(yamlNodeNames(readFile(priv + '/' + e.path.replace('./private/', '')) || ''));
        }
    });
    return names;
}

function resetUnfilled(priv, report) {
    [['infra-direct.yaml', '# 没有自建 VPS 时为空；有的话按 infra-direct.example.yaml 填写\npayload: []\n'],
     ['nodes.yaml', '# 节点来自导入（links.txt / subscriptions.txt / import-*.yaml）；有自建节点时按 nodes.example.yaml 填写\nproxies: []\n']]
        .forEach(function (t) {
            var p = priv + '/' + t[0], cur = readFile(p);
            if (cur === null || isPlaceholderText(cur)) {
                if (cur !== null) writeFile(p + '.unfilled', cur);
                writeFile(p, t[1]);
                report.push('config/private/' + t[0] + ' 还是未填写的示例，已换成空文件（原文件另存为 .unfilled）');
            }
        });
}

function sync(root, outPath, report) {
    var priv = root + '/config/private';
    var entries = entriesFor(priv);
    if (entries.length) resetUnfilled(priv, report);
    var cfg = readFile(root + '/config/config.yaml');
    var lay = updateLayout(cfg);
    lay.changes.forEach(function (c) { report.push('分组升级：' + c); });
    lay.skipped.forEach(function (c) { report.push('分组升级跳过：' + c); });
    var names = allNames(priv, entries, report);   // 先拉订阅：响应头里的更新间隔要写进 provider
    listDir(priv).filter(function (f) { return /^sub-[0-9a-f]{8}\.meta\.json$/.test(f); }).forEach(function (f) {
        if (!entries.some(function (e) { return e.name + '.meta.json' === f; })) shell('rm -f ' + sq(priv + '/' + f));
    });
    var t = setImportedProviders(lay.text, entries);
    var rf = updateRegionFilters(t, names);
    if (rf.removed.length) report.push('没有这些地区的节点，已取消分组过滤（组里是全部节点）：' + rf.removed.join('、'));
    if (rf.restored.length) report.push('已按节点名自动归类：' + rf.restored.join('、'));
    report.push('导入源：' + entries.length + ' 个');
    writeFile(outPath, rf.text);
}

function run(argv) {
    var cmd = argv[0], root = argv[1], priv = root + '/config/private', report = [];
    if (cmd === 'list') {
        entriesFor(priv).forEach(function (e) {
            report.push(e.name === 'links' ? '分享链接：' + e.count + ' 条（config/private/links.txt）'
                       : e.kind === 'http' ? '额外订阅 ' + e.name + '：' + e.url.replace(/^(https?:\/\/[^/?#]+).*/, '$1/…')
                       : 'Clash 节点配置：config/private/' + e.name + '.yaml');
        });
        return report.length ? report.join('\n') : '还没有导入任何节点';
    }
    if (cmd === 'import') {
        var p = classify(readFile(argv[2]) || '');
        if (p.unsupported.length) report.push('!' + p.unsupported.length + ' 条链接内核不支持直接导入（如 wireguard://），请改为粘贴 Clash 格式的节点配置');
        if (p.unknown.length) report.push('!' + p.unknown.length + ' 行认不出来，已跳过');
        if (!p.subscriptions.length && !p.links.length && !p.yaml.length) throw new Error('NOTHING');
        var added = [0, 0, 0];
        if (p.links.length) {
            var cur = readLines(priv + '/links.txt');
            p.links.forEach(function (l) { if (cur.indexOf(l) < 0) { cur.push(l); added[0]++; } });
            writeFile(priv + '/links.txt', ['# 导入的分享链接，一行一条（删掉某行后运行 import.command --refresh 生效）'].concat(cur).join('\n') + '\n');
        }
        if (p.subscriptions.length) {
            var subs = readLines(priv + '/subscriptions.txt');
            p.subscriptions.forEach(function (u) { if (subs.indexOf(u) < 0) { subs.push(u); added[1]++; } });
            writeFile(priv + '/subscriptions.txt', ['# 额外订阅，一行一条'].concat(subs).join('\n') + '\n');
        }
        p.yaml.forEach(function (y) {
            var body = y.replace(/\s+$/, '') + '\n';
            if (!/^proxies\s*:/m.test(body)) body = 'proxies:\n' + body;
            var f = priv + '/import-' + shortHash(body) + '.yaml';
            if (!exists(f)) { writeFile(f, body); added[2]++; }
        });
        report.push('新增：分享链接 ' + added[0] + ' 条，订阅 ' + added[1] + ' 个，Clash 节点配置 ' + added[2] + ' 份（重复的自动跳过）');
        sync(root, argv[3], report);
        return report.join('\n');
    }
    if (cmd === 'sync') { sync(root, argv[2], report); return report.join('\n'); }
    if (cmd === 'names') return entriesFor(priv).map(function (e) { return e.name; }).join('\n');
    // status.sh 用：每个订阅一行「名称<TAB>流量 / 到期<TAB>成员页」；argv[2] 是存着内核 GET /providers/proxies 回答的文件
    if (cmd === 'usage') {
        var provs = {};
        try { provs = (JSON.parse(readFile(argv[2]) || '{}').providers) || {}; } catch (x) { provs = {}; }
        return entriesFor(priv).filter(function (e) { return e.kind === 'http'; }).map(function (e) {
            var m = readMeta(priv, e.name) || {}, p = provs[e.name] || {};
            var name = profileTitle(m.title) || m.host || e.name;
            var u = p.subscriptionInfo ? formatUsage(p.subscriptionInfo) : '没有提供用量信息（或内核还没拉到）';
            return [name, u, safeWebPage(m.web_page_url)].join('\t');
        }).join('\n');
    }
    throw new Error('未知命令：' + cmd);
}
