// 纯函数：不碰页面，Node 里也能直接测。延迟分档、地区短码、导入内容识别、手动节点拼 YAML 都在这里

// 延迟分档：150 ms 内算快（绿），450 ms 内算一般（黄），再慢和不通算差（红）；-1 是没测过（灰）
export const tone = (d) => (d == null || d < 0 ? 'idle' : d > 0 && d < 150 ? 'good' : d > 0 && d < 450 ? 'warn' : 'bad');
export const msText = (d) => (d > 0 ? d + ' ms' : d === 0 ? '超时' : '未测');
export const signalBars = (d) => (d == null || d <= 0 ? 0 : d < 80 ? 4 : d < 150 ? 3 : d < 450 ? 2 : 1);

// 路由终点语义：空 / 直连 / 拒绝 / 代理
export const routeKind = (end) => (!end ? 'none' : end === 'DIRECT' ? 'direct'
  : /^REJECT(-DROP)?$/i.test(end) ? 'block' : 'proxy');

// 只按第一个逗号拆分，兼容 AND / OR 复合规则
export function splitRule(rule) {
  const s = String(rule || ''), i = s.indexOf(',');
  return i < 0 ? [s, ''] : [s.slice(0, i), s.slice(i + 1)];
}

export const RULE_TYPES = {
  ruleset: '规则集',
  'rule-set': '规则集',
  domainsuffix: '域名后缀',
  'domain-suffix': '域名后缀',
  domainkeyword: '域名词',
  'domain-keyword': '域名词',
  domain: '完整域名',
  domainregex: '域名正则',
  'domain-regex': '域名正则',
  process: '进程',
  processname: '进程',
  'process-name': '进程',
  processpath: '程序路径',
  'process-path': '程序路径',
  ipcidr: 'IP 段',
  'ip-cidr': 'IP 段',
  ipcidr6: 'IPv6 段',
  'ip-cidr6': 'IPv6 段',
  geoip: '地区 IP',
  geosite: '站点库',
  srcipcidr: '源 IP',
  'src-ip-cidr': '源 IP',
  dstport: '目标端口',
  'dst-port': '目标端口',
  match: '兜底',
  and: '组合规则',
  or: '任一规则',
  not: '排除规则',
};

export function ruleLabel(type) {
  const raw = String(type || '').trim();
  if (!raw) return '—';
  return RULE_TYPES[raw.toLowerCase()] || raw;
}

const FLAG = /(\p{Regional_Indicator})(\p{Regional_Indicator})/u;
const WORDS = [
  ['HK', /香港|港|hong ?kong|\bHK\b/i], ['TW', /台湾|台灣|taiwan|\bTW\b/i], ['MO', /澳门|macao|\bMO\b/i], ['JP', /日本|东京|大阪|japan|tokyo|osaka|\bJP\b/i],
  ['KR', /韩国|首尔|korea|seoul|\bKR\b/i], ['SG', /新加坡|狮城|singapore|\bSG\b/i], ['US', /美国|美國|洛杉矶|圣何塞|united ?states|\bUSA?\b/i],
  ['CA', /加拿大|canada|\bCA\b/i], ['GB', /英国|伦敦|united ?kingdom|london|\bUK\b|\bGB\b/i], ['DE', /德国|法兰克福|germany|\bDE\b/i],
  ['FR', /法国|巴黎|france|\bFR\b/i], ['NL', /荷兰|netherlands|\bNL\b/i], ['AU', /澳大利亚|悉尼|australia|\bAU\b/i], ['IN', /印度|india/i],
];
// 两位地区代码：先用后端给的，再看国旗，最后按名字里的字认
export function regionCode(name, given) {
  if (/^[A-Z]{2}$/.test(given || '')) return given;
  const s = String(name || '');
  const m = s.match(FLAG);
  if (m) return String.fromCharCode(m[1].codePointAt(0) - 0x1f1e6 + 65, m[2].codePointAt(0) - 0x1f1e6 + 65).replace('UK', 'GB');
  for (const [code, re] of WORDS) if (re.test(s)) return code;
  return '';
}

// 节点上的小标签：线路类型、分组、直连
const LINE_TAGS = [['IEPL', /IEPL/i], ['IPLC', /IPLC/i], ['BGP', /BGP/i], ['家宽', /家宽|住宅|residential/i], ['专线', /专线/], ['中转', /中转|relay/i], ['原生', /原生|native/i]];
export function nodeTags(name, isGroup) {
  if (isGroup) return ['策略组'];
  if (name === 'DIRECT') return ['直连'];
  if (name === 'REJECT') return ['拒绝'];
  return LINE_TAGS.filter(([, re]) => re.test(name)).map(([t]) => t).slice(0, 2);
}

// ---------- 导入内容本地识别（只是给人看的统计，真正认的是助手） ----------
export const KINDS = [
  ['sub', '订阅链接'], ['clash', 'clash://'], ['vless', 'VLESS'], ['vmess', 'VMess'], ['trojan', 'Trojan'], ['ss', 'Shadowsocks'],
  ['hysteria2', 'Hysteria2'], ['tuic', 'TUIC'], ['anytls', 'AnyTLS'], ['socks', 'SOCKS5'], ['base64', 'Base64'], ['yaml', 'Clash YAML'],
];
const SCHEME = { vless: 'vless', vmess: 'vmess', trojan: 'trojan', ss: 'ss', ssr: 'ss', hysteria2: 'hysteria2', hy2: 'hysteria2', tuic: 'tuic', anytls: 'anytls', socks: 'socks', socks5: 'socks' };
const decode64 = (s) => {
  try {
    const t = s.replace(/-/g, '+').replace(/_/g, '/');
    const bin = (globalThis.atob || ((x) => Buffer.from(x, 'base64').toString('binary')))(t + '='.repeat((4 - (t.length % 4)) % 4));
    return bin;
  } catch { return ''; }
};
function kindOf(token) {
  if (/^https?:\/\/\S+$/i.test(token)) return 'sub';
  if (/^clash:\/\//i.test(token)) return 'clash';
  const m = token.match(/^([a-z0-9]+):\/\//i);
  if (m) return SCHEME[m[1].toLowerCase()] || null;
  if (token.length >= 16 && /^[A-Za-z0-9+/=_-]+$/.test(token) && /:\/\//.test(decode64(token))) return 'base64';
  return null;
}
// 返回 { total, counts: { 种类: 条数 }, list: [[种类, 名字, 条数]] }
export function detectImport(text) {
  const counts = {};
  const add = (k, n = 1) => { counts[k] = (counts[k] || 0) + n; };
  const src = String(text || '').replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
  const yaml = /^proxies\s*:/m.test(src) || /^\s*-\s*\{.*\bname\s*:/m.test(src) || /^\s*-\s+name\s*:/m.test(src);
  if (yaml) add('yaml', Math.max(1, (src.match(/^\s*-\s*(?:\{\s*)?name\s*:/gm) || []).length));
  for (const raw of src.split('\n')) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    // YAML 里的 url: https://… 是节点自己的字段，不算订阅
    if (yaml && !/^[a-z0-9]+:\/\//i.test(line)) continue;
    for (const tok of line.split(/\s+/)) { const k = kindOf(tok); if (k) add(k); }
  }
  const list = KINDS.filter(([k]) => counts[k]).map(([k, label]) => [k, label, counts[k]]);
  return { total: list.reduce((a, x) => a + x[2], 0), counts, list };
}

// ---------- 手动节点 → Clash YAML ----------
export const PROTOCOLS = [['vless', 'VLESS'], ['trojan', 'Trojan'], ['ss', 'Shadowsocks'], ['hysteria2', 'Hysteria2'], ['socks5', 'SOCKS5']];
export const SS_CIPHERS = ['2022-blake3-aes-128-gcm', '2022-blake3-aes-256-gcm', 'aes-128-gcm', 'aes-256-gcm', 'chacha20-ietf-poly1305'];
const q = (v) => "'" + String(v).replace(/'/g, "''") + "'";
// 检查并拼成导入脚本认的 proxies: 块；不合格抛出中文原因
export function proxyYaml(n) {
  const type = n.type;
  const name = String(n.name || '').trim(), server = String(n.server || '').trim();
  const rawPort = String(n.port ?? '').trim();
  const port = /^\d+$/.test(rawPort) ? Number.parseInt(rawPort, 10) : NaN;
  const secret = String(n.secret || '').trim();
  if (!PROTOCOLS.some((p) => p[0] === type)) throw new Error('选一种协议');
  if (!name) throw new Error('给节点起个名字');
  const allFields = [n.name, n.server, n.port, n.secret, n.sni, n.user, n.dialer, n.cipher].map((v) => String(v ?? '')).join('');
  if (/[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(allFields)) throw new Error('各项里不能有换行或控制字符');
  if (!server || /\s/.test(server)) throw new Error('服务器写域名或 IP，不带空格');
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('端口是 1 到 65535 的整数');
  if (type !== 'socks5' && !secret) throw new Error(type === 'vless' ? '填上 UUID' : '填上密码');
  if (type === 'vless' && !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(secret)) throw new Error('UUID 格式不对，应形如 xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx');
  const rows = [['name', q(name)], ['type', type], ['server', q(server)], ['port', String(port)]];
  const sni = String(n.sni || '').trim();
  if (type === 'vless') rows.push(['uuid', q(secret)], ['network', 'tcp'], ['tls', 'true'], ['udp', 'true'], ...(sni ? [['servername', q(sni)]] : []));
  if (type === 'trojan') rows.push(['password', q(secret)], ['udp', 'true'], ...(sni ? [['sni', q(sni)]] : []));
  if (type === 'hysteria2') rows.push(['password', q(secret)], ...(sni ? [['sni', q(sni)]] : []));
  if (type === 'ss') rows.push(['cipher', SS_CIPHERS.includes(n.cipher) ? n.cipher : SS_CIPHERS[0]], ['password', q(secret)], ['udp', 'true']);
  if (type === 'socks5') {
    const user = String(n.user || '').trim();
    if (user) rows.push(['username', q(user)], ['password', q(secret)]);
    rows.push(['udp', 'true']);
  }
  const dialer = String(n.dialer || '').trim();
  if (dialer) rows.push(['dialer-proxy', q(dialer)]);
  return 'proxies:\n' + rows.map(([k, v], i) => (i ? '    ' : '  - ') + k + ': ' + v).join('\n') + '\n';
}

// ---------- 日志一行拆成：级别、时间、内容 ----------
export function logLine(l) {
  const s = String(l || '');
  const lvRaw = (s.match(/level=(\w+)/i) || s.match(/\[(INFO|WARN(?:ING)?|ERROR|ERR|DEBUG|FATAL)\]/i) || [])[1] || '';
  const v = lvRaw.toLowerCase();
  const level = /^warn/.test(v) ? 'WARN' : /^(error|err|fatal)$/.test(v) ? 'ERROR' : v === 'debug' ? 'DEBUG' : v === 'info' ? 'INFO' : '';
  const time = (s.match(/time="[^"]*?T(\d{2}:\d{2}:\d{2})/) || s.match(/^\d{4}-\d{2}-\d{2}[ T](\d{2}:\d{2}:\d{2})/) || [])[1] || '';
  let msg = (s.match(/msg="((?:[^"\\]|\\.)*)"/) || [])[1];
  if (msg == null) msg = s.replace(/^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}\S*\s*/, '').replace(/^\[(INFO|WARN(?:ING)?|ERROR|ERR|DEBUG|FATAL)\]\s*/i, '');
  return { level, time, msg: msg.replace(/\\"/g, '"') };
}
