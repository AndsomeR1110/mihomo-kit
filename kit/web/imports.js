import { h, api, act, toast, copyText, refresh } from './core.js';
import { quotaCard, seg } from './charts.js';
import { changesCard } from './switch.js';
import { detectImport, PROTOCOLS, SS_CIPHERS, proxyYaml } from './parse.js';

const SECTIONS = [
  ['', '全部配置'],
  ['proxy-providers', '订阅源'],
  ['proxy-groups', '策略组'],
  ['rules', '规则'],
  ['dns', 'DNS'],
  ['tun', 'TUN'],
];

const ui = {
  importText: '',
  replace: false,
  proto: 'vless',
  section: '',
};

function renderDetect(box, text) {
  const src = String(text || '').trim();
  if (!src) {
    box.replaceChildren(h('span.quiet.small', null, '粘贴订阅地址、分享链接、Base64 或 Clash YAML，将实时识别类型与条数'));
    return;
  }
  const d = detectImport(src);
  if (!d.total) {
    box.replaceChildren(h('span.pill.warn-pill', null, '未识别出常见格式，仍可尝试导入'));
    return;
  }
  box.replaceChildren(
    h('span.pill.accent', null, `已识别 ${d.total} 项`),
    ...d.list.map(([, label, count]) => h('span.pill.soft', null, `${label} × ${count}`)));
}

function pasteImportCard(onImported) {
  const ta = h('textarea.code-input.import-text', {
    id: 'importText',
    rows: 6,
    spellcheck: false,
    autocomplete: 'off',
    'aria-label': '粘贴订阅链接、分享链接或 Clash 节点配置',
    placeholder: '粘贴订阅链接（https://…）、clash://、vless:// / vmess:// / trojan:// / ss:// / hysteria2:// / tuic:// / anytls://、Base64 或 Clash YAML，可一次粘贴多条…',
  });
  ta.value = ui.importText;
  const detectBox = h('.detect-bar', { 'aria-live': 'polite' });
  const resultBox = h('.import-result', { hidden: true, 'aria-live': 'polite' });
  const modeBox = h('.mode-wrap');

  const syncDetect = () => {
    ui.importText = ta.value;
    renderDetect(detectBox, ta.value);
  };
  ta.addEventListener('input', syncDetect);

  const drawMode = () => modeBox.replaceChildren(
    seg([['append', '追加导入'], ['replace', '替换主订阅']], ui.replace ? 'replace' : 'append', (k) => {
      ui.replace = k === 'replace';
      drawMode();
    }, '导入模式'));
  drawMode();
  renderDetect(detectBox, ta.value);

  const showResult = (ok, title, lines) => {
    resultBox.hidden = false;
    resultBox.className = 'import-result ' + (ok ? 'ok' : 'err');
    resultBox.replaceChildren(
      h('.row.spread', null,
        h('b', null, title),
        ok && h('a.small', { href: '#/proxies' }, '去节点页查看 →')),
      lines?.length ? h('ul.report-list', null, lines.map((l) => h('li', null, l))) : null);
  };

  const readClip = act(async () => {
    if (!navigator.clipboard?.readText) throw new Error('当前浏览器不支持读取剪贴板，请直接 Ctrl+V 粘贴');
    const txt = await navigator.clipboard.readText();
    if (!txt) { toast('剪贴板是空的'); return; }
    ta.value = ta.value.trim() ? ta.value.trimEnd() + '\n' + txt : txt;
    syncDetect();
    toast('已从剪贴板读取');
  });

  const submit = act(async () => {
    const text = ta.value.trim();
    if (!text) { ta.focus(); throw new Error('请先粘贴订阅链接、分享链接或 Clash YAML'); }
    try {
      const r = await api('POST', '/api/import', { text, replace: ui.replace });
      showResult(true, ui.replace ? '已替换主订阅并热加载' : '已追加导入并热加载', r.report || ['导入完成']);
      toast('导入成功，配置已热加载');
      await onImported();
    } catch (e) {
      showResult(false, '导入未完成', [e.message]);
      throw e;
    }
  });

  return h('section.card.stack', null,
    h('header', null,
      h('h2', null, '全能粘贴导入'),
      h('span.quiet.small', null, '直连套件导入脚本 · 自动备份 · 失败自动回滚')),
    ta,
    detectBox,
    h('.row.spread.import-actions', null,
      h('.row', null,
        modeBox,
        h('button', { type: 'button', onclick: readClip }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '读取剪贴板'),
        h('button.plain', { type: 'button', onclick: () => { ta.value = ''; resultBox.hidden = true; syncDetect(); ta.focus(); } }, '清空')),
      h('button.primary', { type: 'button', onclick: submit }, h('i.ico.plus', { 'aria-hidden': 'true' }), '导入并热加载')),
    resultBox);
}

function manualNodeCard(onImported) {
  const vals = { type: ui.proto, name: '', server: '', port: '443', secret: '', cipher: SS_CIPHERS[0], sni: '', user: '', dialer: '' };
  const protoWrap = h('.row');
  const fieldsBox = h('.form-grid');
  const previewBox = h('.yaml-preview');
  const feedback = h('.import-result', { hidden: true, 'aria-live': 'polite' });

  const field = (label, key, placeholder, opts = {}) => {
    const inp = opts.select
      ? h('select', { 'aria-label': label, onchange: (e) => { vals[key] = e.currentTarget.value; syncPreview(); } },
        opts.select.map((v) => h('option', { value: v, selected: vals[key] === v }, v)))
      : h('input', {
        type: 'text',
        inputmode: opts.numeric ? 'numeric' : undefined,
        value: vals[key],
        placeholder,
        autocomplete: 'off',
        spellcheck: false,
        'aria-label': label,
        oninput: (e) => { vals[key] = e.currentTarget.value; syncPreview(); },
      });
    return h('label.field', null, h('span.small.quiet', null, label), inp);
  };

  const syncPreview = () => {
    try {
      const y = proxyYaml(vals);
      previewBox.replaceChildren(
        h('span.small.quiet', null, '将生成标准 Clash YAML 节点片段（已自动转义）'),
        h('.scroll', null, h('pre.code-view.compact', null, y.trimEnd())));
    } catch (e) {
      previewBox.replaceChildren(h('p.quiet.small', null, '填写提示：' + e.message));
    }
  };

  const drawFields = () => {
    const p = vals.type;
    const list = [
      field('节点名称', 'name', '如：香港自建 01'),
      field('服务器地址', 'server', '域名或 IP，如 hk.example.com'),
      field('端口', 'port', '1 ~ 65535', { numeric: true }),
    ];
    if (p === 'vless') {
      list.push(field('UUID', 'secret', 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'));
      list.push(field('SNI / Servername（可选）', 'sni', '留空默认用服务器地址'));
    } else if (p === 'trojan' || p === 'hysteria2') {
      list.push(field('密码', 'secret', '输入连接密码'));
      list.push(field('SNI（可选）', 'sni', '留空默认用服务器地址'));
    } else if (p === 'ss') {
      list.push(field('加密方式', 'cipher', '', { select: SS_CIPHERS }));
      list.push(field('密码', 'secret', '输入连接密码'));
    } else if (p === 'socks5') {
      list.push(field('用户名（可选）', 'user', '无鉴权可留空'));
      list.push(field('密码（可选）', 'secret', '无鉴权可留空'));
    }
    list.push(field('前置代理 dialer-proxy（可选）', 'dialer', '中转链式代理时填前置分组或节点名'));
    fieldsBox.replaceChildren(...list);
    syncPreview();
  };

  const drawProto = () => protoWrap.replaceChildren(
    seg(PROTOCOLS, vals.type, (k) => { ui.proto = vals.type = k; drawProto(); drawFields(); }, '节点协议'));
  drawProto();
  drawFields();

  const submitNode = act(async () => {
    const yaml = proxyYaml(vals);
    const r = await api('POST', '/api/import', { text: yaml, replace: false });
    feedback.hidden = false;
    feedback.className = 'import-result ok';
    feedback.replaceChildren(
      h('.row.spread', null, h('b', null, `已添加节点「${vals.name.trim()}」并热加载`), h('a.small', { href: '#/proxies' }, '去节点页测速 →')),
      r.report?.length ? h('ul.report-list', null, r.report.map((l) => h('li', null, l))) : null);
    toast(`节点「${vals.name.trim()}」已导入`);
    vals.name = '';
    vals.secret = '';
    drawFields();
    await onImported();
  });

  const fillAbove = () => {
    try {
      const yaml = proxyYaml(vals);
      const box = document.getElementById('importText');
      if (box) {
        box.value = box.value.trim() ? box.value.trimEnd() + '\n\n' + yaml.trimEnd() : yaml.trimEnd();
        box.dispatchEvent(new Event('input'));
        box.scrollIntoView({ behavior: 'smooth', block: 'center' });
        toast('已生成 YAML 并填入上方导入框');
      }
    } catch (e) { toast(e.message); }
  };

  return h('details.card.fold', null,
    h('summary.fold-head', null,
      h('div.fold-title', null, h('b', null, '手动添加单节点'), h('small', null, '支持 VLESS / Trojan / SS / Hysteria2 / SOCKS5 · 免手写 YAML')),
      h('i.ico.chevron', { 'aria-hidden': 'true' })),
    h('.fold-body.stack', null,
      protoWrap,
      fieldsBox,
      previewBox,
      h('.row.spread', null,
        h('button', { type: 'button', onclick: fillAbove }, '填入上方导入框'),
        h('button.primary', { type: 'button', onclick: submitNode }, h('i.ico.plus', { 'aria-hidden': 'true' }), '生成并热加载')),
      feedback));
}

function configSectionCard(onApplied) {
  const segWrap = h('.row');
  const pre = h('pre.code-view', { tabindex: '0', 'aria-label': '脱敏配置内容' }, '正在读取配置…');
  let currentText = '';

  const loadConfig = async () => {
    const q = ui.section ? '?section=' + encodeURIComponent(ui.section) : '';
    try {
      const r = await api('GET', '/api/config' + q);
      currentText = r.text || '';
      pre.textContent = currentText || '（该段为空）';
    } catch (e) {
      currentText = '';
      pre.textContent = '读取失败：' + e.message;
    }
  };

  const drawSeg = () => segWrap.replaceChildren(
    seg(SECTIONS, ui.section, (k) => { ui.section = k; drawSeg(); loadConfig(); }, '配置段落'));
  drawSeg();

  const oldEl = h('textarea.code-input', { rows: 3, spellcheck: false, placeholder: '粘贴 config.yaml 中要替换的原文片段（必须唯一且不含「〈已隐藏〉」）', 'aria-label': '原配置片段' });
  const newEl = h('textarea.code-input', { rows: 3, spellcheck: false, placeholder: '填写替换后的新配置片段', 'aria-label': '新配置片段' });
  const whatEl = h('input', { type: 'text', placeholder: '一句话说明改了什么（会记入改动历史，如：调整日志级别）', 'aria-label': '改动说明' });
  const editFeedback = h('.import-result', { hidden: true, 'aria-live': 'polite' });

  const runEdit = (dryRun) => act(async () => {
    const body = { old: oldEl.value, new: newEl.value, what: whatEl.value.trim() || (dryRun ? '校验配置修改' : ''), dry_run: dryRun };
    try {
      await api('POST', '/api/config', body);
      editFeedback.hidden = false;
      editFeedback.className = 'import-result ok';
      editFeedback.replaceChildren(h('b', null, dryRun ? '校验通过：原文匹配唯一且内核语法检查有效，可安全应用' : '配置已安全更新并热加载'));
      if (!dryRun) {
        toast('配置已更新并热加载');
        oldEl.value = '';
        newEl.value = '';
        whatEl.value = '';
        await Promise.all([loadConfig(), onApplied()]);
      }
    } catch (e) {
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, dryRun ? '校验未通过' : '应用失败'), h('p.small', null, e.message));
      throw e;
    }
  });

  const card = h('section.card.stack', null,
    h('header', null,
      h('h2', null, '脱敏配置查看与安全编辑'),
      h('.row', null,
        h('button.plain', { type: 'button', onclick: act(loadConfig) }, '刷新'),
        h('button', { type: 'button', onclick: act(() => copyText(currentText, '已复制脱敏配置')) }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '复制'))),
    segWrap,
    h('.scroll.code-scroll', null, pre),
    h('details.fold-inner', null,
      h('summary.fold-head', null,
        h('div.fold-title', null, h('b', null, '安全片段替换编辑'), h('small', null, '支持先 dry-run 校验语法再应用，密钥受保护不可误改')),
        h('i.ico.chevron', { 'aria-hidden': 'true' })),
      h('.fold-body.stack', null,
        h('label.field', null, h('span.small.quiet', null, '原文片段（old）'), oldEl),
        h('label.field', null, h('span.small.quiet', null, '替换为（new）'), newEl),
        h('label.field', null, h('span.small.quiet', null, '改动说明（what）'), whatEl),
        h('.row.spread', null,
          h('button', { type: 'button', onclick: runEdit(true) }, '先校验预览'),
          h('button.primary', { type: 'button', onclick: runEdit(false) }, '应用并热加载')),
        editFeedback)));

  return { card, loadConfig };
}

export async function imports(page) {
  const quotaWrap = h('.cols');
  const changesWrap = h('div');

  const loadQuota = async (force = false) => {
    const q = await api(force ? 'POST' : 'GET', force ? '/api/quota/refresh' : '/api/quota');
    refresh(quotaWrap, q.subscriptions.length
      ? q.subscriptions.map((s) => quotaCard(s, act(() => loadQuota(true))))
      : [h('section.card', null, h('header', null, h('h2', null, '订阅余量')), h('p.quiet.small', null, '还没有可统计的订阅余量。在上方导入机场订阅链接后，会自动显示剩余流量与到期时间'))]);
  };

  const loadChanges = async () => {
    const c = await api('GET', '/api/changes');
    refresh(changesWrap, [changesCard(c.changes, loadAll, '配置改动记录与撤销')]);
  };

  let cfgCtrl;
  const loadAll = async () => {
    await Promise.all([loadQuota(false), loadChanges(), cfgCtrl?.loadConfig()]);
  };

  cfgCtrl = configSectionCard(loadAll);
  page.replaceChildren(
    pasteImportCard(loadAll),
    manualNodeCard(loadAll),
    quotaWrap,
    cfgCtrl.card,
    changesWrap);

  await loadAll();
}
