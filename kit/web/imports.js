import { h, api, act, toast, copyText, refresh, hashQuery, currentRoute, isRoute, nextSub, isSub, onSubCleanup, bytes, providerDate, providerUpdateResult, ApiError } from './core.js';
import { amount, meter, seg } from './charts.js';
import { changesCard } from './switch.js';
import { detectImport, PROTOCOLS, SS_CIPHERS, proxyYaml } from './parse.js';
import { writes, exclusive, importPayload, onExternalWrite } from './ops.js';

const SUB_TABS = [
  ['subs', '订阅源'],
  ['add', '导入'],
  ['config', '配置与历史'],
];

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

// 跨页面重新挂载共享的配置编辑互斥锁（防切页返回后发出并发配置写入）
let configCardSeq = 0;
const configEditLock = {
  busy: false,
  owner: 0,
  listeners: new Set(),
  set(busy, owner = 0) {
    this.busy = busy;
    this.owner = busy ? owner : 0;
    for (const item of [...this.listeners]) {
      if (!item.alive()) {
        this.listeners.delete(item);
        continue;
      }
      try { item.sync(); } catch { /* ignore */ }
    }
  },
  subscribe(alive, sync) {
    const item = { alive, sync };
    for (const old of [...this.listeners]) {
      if (!old.alive()) this.listeners.delete(old);
    }
    this.listeners.add(item);
    return () => this.listeners.delete(item);
  },
};

function describeImportResult(r, { nodeName } = {}) {
  const report = Array.isArray(r?.report) ? r.report.filter(Boolean) : [];
  const reloaded = r?.reloaded === true ? true : r?.reloaded === false ? false : null;
  const replaced = r?.replaced === true;
  let title;
  if (nodeName) {
    title = reloaded === true
      ? `已添加节点「${nodeName}」并热加载`
      : reloaded === false
        ? `已添加节点「${nodeName}」（已写入配置，内核未运行）`
        : `已添加节点「${nodeName}」（已安全写入配置）`;
  } else if (replaced) {
    title = reloaded === true
      ? '已替换主订阅并热加载'
      : reloaded === false
        ? '已替换主订阅（已写入配置，内核未运行）'
        : '已替换主订阅（已安全写入配置）';
  } else {
    title = reloaded === true
      ? '导入已完成并热加载'
      : reloaded === false
        ? '导入已完成（已写入配置，内核未运行）'
        : '导入已完成（已安全写入配置）';
  }
  const lines = report.length ? [...report] : ['已写入配置'];
  if (reloaded === null) {
    lines.push('内核运行中自动热加载，未运行时将在下次启动生效');
  } else if (reloaded === false) {
    lines.push('当前内核未运行，新配置将在下次启动时生效');
  }
  const toastMsg = nodeName
    ? `节点「${nodeName}」已导入`
    : (reloaded === true ? '导入完成并已热加载' : '导入已安全写入配置');
  return { title, lines, toastMsg };
}

function isPureProxiesBlock(text) {
  const lines = String(text || '')
    .replace(/^\uFEFF/, '')
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .filter((l) => l.trim() && !/^\s*#/.test(l));
  if (lines.length < 2) return false;
  if (!/^proxies:(?:[ \t]+(?:#.*)?)?$/.test(lines[0])) return false;
  const rest = lines.slice(1);
  const item = /^  -\s+[A-Za-z0-9_-]+\s*:(?:[ \t]|$)/;
  const property = /^ {4,}[A-Za-z0-9_-]+\s*:(?:[ \t]|$)/;
  return item.test(rest[0]) && rest.every((line) => item.test(line) || property.test(line));
}

export function mergeManualYaml(existing, newYaml) {
  const raw = String(existing || '');
  const trimmed = raw.trim();
  const cleanYaml = String(newYaml || '').trimEnd();
  if (!trimmed) {
    return { action: 'set', text: cleanYaml, msg: '已生成 YAML 并填入上方导入框' };
  }
  if (isPureProxiesBlock(raw)) {
    const item = cleanYaml.replace(/^proxies:\s*\n/, '').trimEnd();
    return { action: 'append', text: raw.trimEnd() + '\n' + item, msg: '已追加节点条目至上方 Clash YAML' };
  }
  return { action: 'conflict', text: cleanYaml };
}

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

function replaceModeHint(isWindows, replaceOn) {
  if (isWindows === false) {
    return '当前为 macOS 端：无论选择哪种模式，导入均按额外订阅追加（仅 Windows 下单条纯订阅链接且无混合节点时替换主订阅）';
  }
  if (isWindows === true) {
    return replaceOn
      ? '提示（Windows）：仅单条订阅链接且无混合节点时替换主订阅，其余情况仍按追加处理；macOS 端始终按额外订阅追加'
      : '追加模式会保留已有主订阅；仅 Windows 下单条订阅链接且无混合节点时可替换主订阅，macOS 端始终按额外订阅追加';
  }
  return replaceOn
    ? '提示：仅 Windows 下单条订阅链接且无混合节点时替换主订阅；macOS 端始终按额外订阅追加'
    : '追加模式会保留已有主订阅；仅 Windows 下单条订阅链接且无混合节点时可替换主订阅，macOS 端始终按额外订阅追加';
}

function pasteImportCard(onImported, alive) {
  const ta = h('textarea.code-input.import-text', {
    id: 'importText',
    rows: 6,
    spellcheck: false,
    autocomplete: 'off',
    'aria-label': '粘贴订阅链接、分享链接或 Clash 节点配置',
    placeholder: '粘贴订阅链接（https://…）、clash://、vless:// / vmess:// / trojan:// / ss:// / hysteria2:// / tuic:// / anytls://、Base64 或 Clash YAML，可一次粘贴多条…',
  });
  ta.value = ui.importText;
  const preview = h('pre.code-view.preview-text');
  const detectBox = h('.detect-bar', { 'aria-live': 'polite' });
  const resultBox = h('.import-result', { hidden: true, 'aria-live': 'polite' });
  const modeBox = h('.mode-wrap');
  const modeHint = h('p.quiet.small');
  let platformWindows = null;

  const syncDetect = () => {
    ui.importText = ta.value;
    renderDetect(detectBox, ta.value);
    const detected = detectImport(ta.value.trim());
    preview.textContent = detected.total
      ? ['# 已识别的导入内容（已隐藏凭据）', ...detected.list.map(([, label, count]) => `- 类型: ${label}\n  数量: ${count}`)].join('\n')
      : '等待粘贴内容，或展开左侧表单生成节点预览。';
  };
  ta.addEventListener('input', syncDetect);

  const drawMode = () => {
    modeBox.replaceChildren(
      seg([['append', '追加导入'], ['replace', '替换主订阅']], ui.replace ? 'replace' : 'append', (k) => {
        ui.replace = k === 'replace';
        drawMode();
      }, '导入模式'));
    modeHint.textContent = replaceModeHint(platformWindows, ui.replace);
  };
  drawMode();
  syncDetect();

  const showResult = (tone, title, lines) => {
    const cls = tone === true ? 'ok' : tone === false ? 'err' : tone;
    resultBox.hidden = false;
    resultBox.className = 'import-result ' + cls;
    resultBox.replaceChildren(
      h('.row.spread', null,
        h('b', null, title),
        cls === 'ok' && h('a.small', { href: '#/proxies' }, '去节点页查看 →')),
      lines?.length ? h('ul.report-list', null, lines.map((l) => h('li', null, l))) : null);
  };

  const clipBtn = h('button', {
    type: 'button',
    onclick: act(async () => {
      if (!navigator.clipboard?.readText) throw new Error('当前浏览器不支持读取剪贴板，请直接 Ctrl+V 粘贴');
      const txt = await navigator.clipboard.readText();
      if (!alive()) return;
      if (!txt) { toast('剪贴板是空的'); return; }
      ta.value = ta.value.trim() ? ta.value.trimEnd() + '\n' + txt : txt;
      syncDetect();
      toast('已从剪贴板读取');
    }),
  }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '读取剪贴板');

  const clearBtn = h('button.plain', {
    type: 'button',
    onclick: () => { ta.value = ''; resultBox.hidden = true; syncDetect(); ta.focus(); },
  }, '清空');

  const submit = act(async () => {
    const text = ta.value.trim();
    if (!text) { ta.focus(); throw new Error('请先粘贴订阅链接、分享链接或 Clash YAML'); }
    ta.disabled = true;
    clipBtn.disabled = true;
    clearBtn.disabled = true;
    let r;
    try {
      r = await importPayload({ text, replace: ui.replace });
    } catch (e) {
      if (!alive()) return;
      if (e?.code === 'reload_failed') {
        showResult('warn', '导入内容可能已写入，但内核热加载失败', [e.message, '请核查日志或配置，勿盲目重复导入']);
      } else {
        showResult(false, '导入未完成', [e?.message || '操作失败']);
      }
      throw e;
    } finally {
      if (alive()) {
        ta.disabled = false;
        clipBtn.disabled = false;
        clearBtn.disabled = false;
      }
    }
    if (!alive()) return;
    if (!r || r.ok !== true) {
      showResult(false, '返回状态不明确', ['返回状态不明确，请先刷新配置或核查改动历史']);
      toast('返回状态不明确，请先刷新配置核实状态');
      return;
    }
    const { title, lines, toastMsg } = describeImportResult(r);
    showResult(true, title, lines);
    toast(toastMsg);
    try {
      await onImported();
    } catch {
      if (!alive()) return;
      showResult(true, title, [...lines, '列表刷新失败，请手动刷新']);
      toast('导入已成功，但列表刷新失败，请手动刷新');
    }
  });

  const card = h('section.card.stack', null,
    h('header', null,
      h('h2', null, '全能粘贴导入'),
      h('span.quiet.small', null, '直连套件导入脚本 · 自动备份原配置 · 热加载异常时请核查日志')),
    ta,
    h('.row.spread.import-actions', null,
      h('.row', null, modeBox, clipBtn, clearBtn),
      h('button.primary', { type: 'button', onclick: submit }, h('i.ico.plus', { 'aria-hidden': 'true' }), '开始导入')),
    modeHint,
    resultBox);

  return {
    card,
    preview: h('section.card.stack.import-preview', null, h('h2', null, '实时解析与预览'), detectBox, preview),
    setPlatform(isWindows) {
      if (typeof isWindows !== 'boolean' || !alive()) return;
      platformWindows = isWindows;
      modeHint.textContent = replaceModeHint(platformWindows, ui.replace);
    },
  };
}

function manualNodeCard(onImported, alive, previewHost) {
  const vals = { type: ui.proto, name: '', server: '', port: '443', secret: '', cipher: SS_CIPHERS[0], sni: '', user: '', dialer: '' };
  const protoWrap = h('.row');
  const fieldsBox = h('.form-grid');
  const previewBox = h('.yaml-preview', { hidden: true });
  previewHost.append(previewBox);
  const feedback = h('.import-result', { hidden: true, 'aria-live': 'polite' });
  let submitting = false;

  const setDisabled = (flag) => {
    submitting = flag;
    for (const el of fieldsBox.querySelectorAll('input, select')) el.disabled = flag;
    for (const btn of protoWrap.querySelectorAll('button')) btn.disabled = flag;
    fillBtn.disabled = flag;
    submitBtn.disabled = flag;
  };

  const field = (label, key, placeholder, opts = {}) => {
    const inp = opts.select
      ? h('select', { disabled: submitting, 'aria-label': label, onchange: (e) => { vals[key] = e.currentTarget.value; syncPreview(); } },
        opts.select.map((v) => h('option', { value: v, selected: vals[key] === v }, v)))
      : h('input', {
        type: 'text',
        disabled: submitting,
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
    seg(PROTOCOLS, vals.type, (k) => { if (submitting) return; ui.proto = vals.type = k; drawProto(); drawFields(); }, '节点协议'));

  const renderNodeResult = (tone, title, lines) => {
    const cls = tone === true ? 'ok' : tone === false ? 'err' : tone;
    feedback.hidden = false;
    feedback.className = 'import-result ' + cls;
    feedback.replaceChildren(
      h('.row.spread', null, h('b', null, title), cls === 'ok' && h('a.small', { href: '#/proxies' }, '去节点页测速 →')),
      lines?.length ? h('ul.report-list', null, lines.map((l) => h('li', null, l))) : null);
  };

  const submitNode = act(async () => {
    if (submitting) return;
    const yaml = proxyYaml(vals);
    const snapName = vals.name;
    const snapSecret = vals.secret;
    const nodeName = snapName.trim();
    setDisabled(true);
    let r;
    try {
      r = await importPayload({ text: yaml, replace: false });
    } catch (e) {
      if (!alive()) return;
      if (e?.code === 'reload_failed') {
        renderNodeResult('warn', '导入内容可能已写入，但内核热加载失败', [e.message, '请核查日志或配置，勿盲目重复导入']);
      } else {
        renderNodeResult(false, '节点导入未完成', [e?.message || '操作失败']);
      }
      throw e;
    } finally {
      if (alive()) setDisabled(false);
    }
    if (!alive()) return;
    if (!r || r.ok !== true) {
      renderNodeResult(false, '返回状态不明确', ['返回状态不明确，请先刷新配置或核查改动历史']);
      toast('返回状态不明确，请先刷新配置核实状态');
      return;
    }
    const { title, lines, toastMsg } = describeImportResult(r, { nodeName });
    renderNodeResult(true, title, lines);
    toast(toastMsg);
    let cleared = false;
    if (vals.name === snapName) { vals.name = ''; cleared = true; }
    if (vals.secret === snapSecret) { vals.secret = ''; cleared = true; }
    if (cleared) drawFields();
    try {
      await onImported();
    } catch {
      if (!alive()) return;
      renderNodeResult(true, title, [...lines, '列表刷新失败，请手动刷新']);
      toast('节点已导入，但列表刷新失败，请手动刷新');
    }
  });

  const fillAbove = () => {
    if (submitting) return;
    try {
      const yaml = proxyYaml(vals);
      const box = document.getElementById('importText');
      if (!box) return;
      const merged = mergeManualYaml(box.value, yaml);
      if (merged.action === 'conflict') {
        feedback.hidden = false;
        feedback.className = 'import-result warn';
        feedback.replaceChildren(
          h('b', null, '上方导入框格式不适合直接追加，未静默拼接'),
          h('p.quiet.small', null, '仅当上方内容为纯 proxies: 缩进节点列表时才会自动追加；包含 proxies: []、完整 Clash 配置（含 rules / proxy-groups / dns 等）或订阅/分享链接时，直接拼接会破坏格式。建议先独立导入上方内容，或替换为单节点 YAML：'),
          h('.row', null,
            h('button.primary', {
              type: 'button',
              onclick: () => {
                box.value = merged.text;
                box.dispatchEvent(new Event('input'));
                box.scrollIntoView?.({ behavior: 'smooth', block: 'center' });
                feedback.hidden = true;
                toast('已替换为单节点 YAML');
              },
            }, '替换为单节点 YAML'),
            h('button.plain', { type: 'button', onclick: () => { feedback.hidden = true; } }, '取消')));
        toast('上方内容不适合直接追加，未修改导入框');
        return;
      }
      feedback.hidden = true;
      box.value = merged.text;
      box.dispatchEvent(new Event('input'));
      box.scrollIntoView?.({ behavior: 'smooth', block: 'center' });
      toast(merged.msg);
    } catch (e) { toast(e.message); }
  };

  const fillBtn = h('button', { type: 'button', onclick: fillAbove }, '填入上方导入框');
  const submitBtn = h('button.primary', { type: 'button', onclick: submitNode }, h('i.ico.plus', { 'aria-hidden': 'true' }), '生成并导入');

  drawProto();
  drawFields();

  return h('details.card.fold', { ontoggle: e => { previewBox.hidden = !e.currentTarget.open; } },
    h('summary.fold-head', null,
      h('div.fold-title', null, h('b', null, '手动添加单节点'), h('small', null, '支持 VLESS / Trojan / SS / Hysteria2 / SOCKS5 · 免手写 YAML')),
      h('i.ico.chevron', { 'aria-hidden': 'true' })),
    h('.fold-body.stack', null,
      protoWrap,
      fieldsBox,
      h('.row.spread', null, fillBtn, submitBtn),
      feedback));
}

function configSectionCard(onApplied, alive) {
  const cardId = ++configCardSeq;
  const segWrap = h('.row');
  const viewWrap = h('div');
  const pre = h('pre.code-view', { tabindex: '0', 'aria-label': '脱敏配置内容' }, '正在读取配置…');
  viewWrap.replaceChildren(h('.scroll.code-scroll', null, pre));
  let currentText = '';
  let cfgSeq = 0;

  const loadConfig = async () => {
    const seq = ++cfgSeq;
    const q = ui.section ? '?section=' + encodeURIComponent(ui.section) : '';
    try {
      const r = await api('GET', '/api/config' + q);
      if (!alive() || seq !== cfgSeq) return true;
      currentText = r.text || '';
      pre.textContent = currentText || '（该段为空）';
      viewWrap.replaceChildren(h('.scroll.code-scroll', null, pre));
      return true;
    } catch (e) {
      if (!alive() || seq !== cfgSeq) return false;
      currentText = '';
      viewWrap.replaceChildren(
        h('.import-result.err', null,
          h('.row.spread', null,
            h('b', null, '配置读取失败'),
            h('button.plain', { type: 'button', onclick: act(loadConfig) }, '重试')),
          h('p.small', null, e?.message || '请稍后重试')));
      return false;
    }
  };

  const drawSeg = () => segWrap.replaceChildren(
    seg(SECTIONS, ui.section, (k) => { ui.section = k; drawSeg(); return loadConfig(); }, '配置段落'));
  drawSeg();

  const oldEl = h('textarea.code-input', { rows: 3, spellcheck: false, placeholder: '粘贴 config.yaml 中要替换的原文片段（必须唯一且不含「〈已隐藏〉」）', 'aria-label': '原配置片段' });
  const newEl = h('textarea.code-input', { rows: 3, spellcheck: false, placeholder: '填写替换后的新配置片段', 'aria-label': '新配置片段' });
  const whatEl = h('input', { type: 'text', placeholder: '一句话说明改了什么（会记入改动历史，如：调整日志级别）', 'aria-label': '改动说明' });
  const editFeedback = h('.import-result', { hidden: true, 'aria-live': 'polite' });

  let verifiedKey = null;
  let sawForeignBusy = false;
  const currentKey = () => JSON.stringify([oldEl.value, newEl.value, whatEl.value.trim()]);
  const isVerified = () => verifiedKey !== null && verifiedKey === currentKey();

  const verifyBtn = h('button', { type: 'button', onclick: () => { runEdit(true); } }, '先校验预览');
  const applyBtn = h('button.primary', { type: 'button', disabled: true, onclick: () => { runEdit(false); } }, '应用配置');

  const syncLockState = () => {
    const locked = configEditLock.busy;
    verifyBtn.disabled = locked;
    applyBtn.disabled = locked || !isVerified();
    oldEl.disabled = locked;
    newEl.disabled = locked;
    whatEl.disabled = locked;
    if (locked && configEditLock.owner !== cardId) {
      sawForeignBusy = true;
      editFeedback.hidden = false;
      editFeedback.className = 'import-result warn';
      editFeedback.replaceChildren(
        h('b', null, '上一次配置操作仍在进行中…'),
        h('p.small', null, '请等待前一次校验或写入完成后再继续操作'));
    } else if (!locked && sawForeignBusy) {
      sawForeignBusy = false;
      verifiedKey = null;
      applyBtn.disabled = true;
      editFeedback.hidden = false;
      editFeedback.className = 'import-result warn';
      editFeedback.replaceChildren(
        h('b', null, '上一次配置操作已结束'),
        h('p.small', null, '请先刷新配置核实最新内容，再重新校验并应用'));
    }
  };

  configEditLock.subscribe(alive, syncLockState);

  const onEditInput = () => {
    const had = verifiedKey !== null;
    verifiedKey = null;
    syncLockState();
    if (had) {
      editFeedback.hidden = false;
      editFeedback.className = 'import-result warn';
      editFeedback.replaceChildren(h('b', null, '内容已变更，请重新校验预览'));
    }
  };
  oldEl.addEventListener('input', onEditInput);
  newEl.addEventListener('input', onEditInput);
  whatEl.addEventListener('input', onEditInput);

  const runEdit = async (dryRun) => {
    if (configEditLock.busy) {
      syncLockState();
      return;
    }
    const oldVal = oldEl.value;
    const newVal = newEl.value;
    const whatVal = whatEl.value.trim();
    if (!oldVal.trim()) {
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, dryRun ? '校验未通过' : '无法应用'), h('p.small', null, '请填写要替换的原文片段（old）'));
      oldEl.focus?.();
      return;
    }
    if (!whatVal) {
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, dryRun ? '校验未通过' : '无法应用'), h('p.small', null, '请填写一句话改动说明（what）'));
      whatEl.focus?.();
      return;
    }
    const sig = JSON.stringify([oldVal, newVal, whatVal]);
    if (!dryRun && (verifiedKey === null || verifiedKey !== sig)) {
      verifiedKey = null;
      syncLockState();
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, '请先完成校验预览'), h('p.small', null, '必须对当前完全一致的内容先执行「先校验预览」并通过后，才能应用修改'));
      toast('请先完成校验预览');
      return;
    }

    configEditLock.set(true, cardId);
    try {
      const res = await api('POST', '/api/config', { old: oldVal, new: newVal, what: whatVal, dry_run: dryRun });
      if (!alive()) return;
      if (dryRun) {
        if (!res || res.ok !== true) {
          verifiedKey = null;
          editFeedback.hidden = false;
          editFeedback.className = 'import-result err';
          editFeedback.replaceChildren(h('b', null, '校验未通过'), h('p.small', null, '返回状态不明确，未能确认配置有效，请稍后重试'));
          toast('返回状态不明确，未能确认校验结果');
        } else if (currentKey() === sig) {
          verifiedKey = sig;
          editFeedback.hidden = false;
          editFeedback.className = 'import-result ok';
          const same = oldVal.replace(/\r\n/g, '\n') === newVal.replace(/\r\n/g, '\n');
          editFeedback.replaceChildren(h('b', null, same
            ? '校验通过（新旧内容完全相同，应用将不会写入更改）'
            : '校验通过：原文匹配唯一且内核语法检查有效，可安全应用'));
        } else {
          verifiedKey = null;
          editFeedback.hidden = false;
          editFeedback.className = 'import-result warn';
          editFeedback.replaceChildren(h('b', null, '内容已变更，请重新校验预览'));
        }
      } else {
        verifiedKey = null;
        if (!res || res.ok !== true) {
          editFeedback.hidden = false;
          editFeedback.className = 'import-result err';
          editFeedback.replaceChildren(h('b', null, '返回状态不明确'), h('p.small', null, '返回状态不明确，请先刷新配置核实状态'));
          toast('返回状态不明确，请先刷新配置核实状态');
        } else if (res.changed === false) {
          editFeedback.hidden = false;
          editFeedback.className = 'import-result warn';
          editFeedback.replaceChildren(h('b', null, '内容无变化，未写入配置'));
          toast('内容无变化，未写入配置');
        } else {
          const okMsg = res.reloaded === true
            ? '配置已安全写入并热加载'
            : res.reloaded === false
              ? '配置已安全写入（内核未运行，下次启动生效）'
              : '配置已安全写入（内核运行中自动热加载，未运行时下次启动生效）';
          editFeedback.hidden = false;
          editFeedback.className = 'import-result ok';
          editFeedback.replaceChildren(h('b', null, okMsg));
          toast(res.reloaded === true ? '配置已写入并热加载' : '配置已安全写入');
          if (oldEl.value === oldVal && newEl.value === newVal && whatEl.value.trim() === whatVal) {
            oldEl.value = '';
            newEl.value = '';
            whatEl.value = '';
          }
          try {
            await onApplied();
          } catch {
            if (!alive()) return;
            editFeedback.replaceChildren(h('b', null, okMsg), h('p.small', null, '视图刷新失败，请手动刷新'));
          }
        }
      }
    } catch (e) {
      if (!alive()) return;
      const isBadResp = e?.code === 'bad_response';
      if (dryRun || isBadResp) verifiedKey = null;
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(
        h('b', null, dryRun ? '校验未通过' : (isBadResp ? '返回状态不明确' : '应用失败')),
        h('p.small', null, isBadResp && !dryRun ? '返回状态不明确，请先刷新配置核实状态' : (e?.message || '操作失败')));
      toast(isBadResp && !dryRun ? '返回状态不明确，请先刷新配置核实状态' : (e?.message || '操作失败'));
    } finally {
      configEditLock.set(false, 0);
    }
  };

  syncLockState();

  const card = h('section.card.stack', null,
    h('header', null,
      h('h2', null, '脱敏配置查看与安全编辑'),
      h('.row', null,
        h('button.plain', { type: 'button', onclick: act(loadConfig) }, '刷新'),
        h('button', { type: 'button', onclick: act(() => copyText(currentText, '已复制脱敏配置')) }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '复制'))),
    segWrap,
    viewWrap,
    h('details.fold-inner', null,
      h('summary.fold-head', null,
        h('div.fold-title', null, h('b', null, '安全片段替换编辑'), h('small', null, '强制先 dry-run 校验语法再应用，密钥受保护不可误改')),
        h('i.ico.chevron', { 'aria-hidden': 'true' })),
      h('.fold-body.stack', null,
        h('label.field', null, h('span.small.quiet', null, '原文片段（old）'), oldEl),
        h('label.field', null, h('span.small.quiet', null, '替换为（new）'), newEl),
        h('label.field', null, h('span.small.quiet', null, '改动说明（what）'), whatEl),
        h('.row.spread', null, verifyBtn, applyBtn),
        editFeedback)));

  return { card, loadConfig };
}

function subscriptionManager(alive, refreshConfig, goAdd) {
  let data = null;
  let stale = false;
  let readSeq = 0;
  let mutatingCount = 0;
  let mutGen = 0;
  let busy = false;
  let editor = null;
  const list = h('.provider-grid');
  const feedback = h('p.small.provider-feedback', { role: 'status', hidden: true });
  const status = h('p.quiet.small', null, '正在读取订阅源…');
  const top = h('.row.provider-actions');
  const card = h('section.stack.subscriptions-card', null,
    h('header.row.spread', null, h('h2', null, '订阅源管理'), top), status, feedback, list);
  let controls = [];

  const action = (label, fn, disabled = () => false, cls = 'mini', props = {}) => {
    const btn = h('button.' + cls, { type: 'button', ...props, onclick: fn }, label);
    controls.push([btn, disabled]);
    return btn;
  };
  const sync = () => {
    for (const [el, disabled] of controls) el.disabled = busy || disabled();
    editor?.fields.forEach((field) => { field.disabled = busy; });
    if (editor) {
      editor.cancel.disabled = busy;
      editor.save.disabled = busy || stale || !data?.subscriptions.some((s) => s.name === editor.name);
    }
  };
  const report = (text, tone = 'good') => {
    feedback.hidden = false;
    feedback.className = 'small provider-feedback ' + tone;
    feedback.textContent = text;
  };

  const mutate = async (label, fn, configChanged = false) => {
    if (busy || writes.subscription || !alive()) return;
    busy = true;
    mutatingCount++;
    mutGen++;
    readSeq++;
    sync();
    report(label + '中…', 'quiet');
    try {
      await exclusive('subscription', fn);
    } catch (e) {
      if (alive()) report(label + '失败：' + (e?.message || '请稍后重试'), 'bad');
    } finally {
      mutatingCount--;
      try {
        if (alive()) await (configChanged ? refreshConfig() : load());
      } finally {
        busy = false;
        if (alive()) sync();
      }
    }
  };

  const update = (name) => !stale && mutate(name ? '更新订阅「' + name + '」' : '更新全部订阅', async () => {
    const r = await api('POST', '/api/subscriptions/update', name ? { name } : {});
    if (alive()) {
      const result = providerUpdateResult(r, name ? '订阅「' + name + '」' : '订阅');
      report(result.text, result.tone);
    }
  });
  const remove = (name) => {
    if (!name.trim() || busy || stale || writes.subscription || !alive()) return;
    if (!confirm(`删除订阅「${name}」？将先检验配置，删除后可随时点撤销恢复。`)) return;
    return mutate('删除订阅', async () => {
      const r = await api('DELETE', '/api/subscriptions?name=' + encodeURIComponent(name));
      if (!alive()) return;
      if (r.ok !== true || r.deleted !== name) throw new ApiError('bad_response', '返回状态不明确，请刷新订阅列表核实');
      if (editor?.name === name) editor = null;
      report(`已删除订阅「${name}」，可在改动历史中撤销`);
    }, true);
  };

  const showEditor = (s) => {
    if (!alive() || busy || (editor && editor.name !== s.name)) return;
    if (editor) {
      editor.expanded = !editor.expanded;
      draw();
      if (editor.expanded) editor.fields[0].focus();
      return;
    }
    const nameField = h('input', { type: 'text', value: s.name, autocomplete: 'off', 'aria-label': '新名称' });
    const intervalField = h('input', { type: 'text', inputmode: 'decimal', value: s.interval > 0 ? String(s.interval) : '', 'aria-label': '更新间隔' });
    const unit = h('select', { 'aria-label': '间隔单位' }, h('option', { value: 'seconds' }, '秒'), h('option', { value: 'minutes' }, '分钟'));
    unit.value = 'seconds';
    const urlField = h('input', { type: 'text', inputmode: 'url', autocomplete: 'off', spellcheck: false, placeholder: 'https://…（留空保留原链接）', 'aria-label': '新订阅链接' });
    const fields = [nameField, intervalField, unit, urlField];
    const values = () => fields.map((el) => el.value);
    const warning = h('p.bad.small', { role: 'status', hidden: true });
    const field = (label, el) => h('label.field', null, h('span.small.quiet', null, label), el);
    const save = h('button.primary', { type: 'submit' }, '保存修改');
    const cancel = h('button.plain', { type: 'button', onclick: () => {
      if (alive() && !busy) { editor = null; draw(); }
    } }, '取消编辑');
    const edit = { name: s.name, fields, save, cancel, expanded: true };
    const form = h('form.provider-edit.stack', { 'aria-label': '编辑订阅', onsubmit: (e) => {
      e.preventDefault();
      if (!alive() || busy || stale || writes.subscription || editor !== edit || !data.subscriptions.some((s) => s.name === edit.name)) return;
      warning.hidden = true;
      const snap = values();
      const [name, amountVal, units, url] = snap;
      const body = { name: edit.name };
      try {
        if (name !== edit.name) {
          if (!name || name.trim() !== name || [...name].length > 64 || /[\p{Cc}'"\u2028\u2029]/u.test(name) || name.includes('://')) {
            throw new Error('新名称限 1 到 64 个字符，不能有首尾空白、控制字符、引号或链接');
          }
          if (data.subscriptions.some((item) => item.name === name)) throw new Error('已有同名订阅，请换一个名称');
          body.new_name = name;
        }
        if (amountVal !== edit.savedInterval || units !== edit.savedUnit) {
          const seconds = Number(amountVal) * (units === 'minutes' ? 60 : 1);
          if (!/^\d+(?:\.\d+)?$/.test(amountVal) || !Number.isInteger(seconds) || seconds < 300 || seconds > 604800) {
            throw new Error('更新间隔须为 300 到 604800 秒（5 分钟到 7 天），并能换算为整数秒');
          }
          body.interval = seconds;
        }
        if (url) {
          if (!validSubscriptionUrl(url)) throw new Error('请输入有效的 http 或 https 订阅链接，地址内不能含空白或控制字符');
          body.url = url;
        }
        if (Object.keys(body).length === 1) throw new Error('请先填写要修改的字段');
      } catch (err) {
        warning.hidden = false;
        warning.textContent = err.message;
        return;
      }
      return mutate('保存订阅', async () => {
        const r = await api('PATCH', '/api/subscriptions', body);
        if (!alive()) return;
        if (r.ok !== true || typeof r.changed !== 'boolean' || r.name !== (body.new_name ?? body.name)) {
          throw new ApiError('bad_response', '返回状态不明确，请刷新订阅列表核实');
        }
        if (r.changed) {
          if (values().every((value, i) => value === snap[i])) editor = null;
          else {
            edit.name = r.name;
            edit.savedInterval = amountVal;
            edit.savedUnit = units;
            if (urlField.value === url) urlField.value = '';
          }
        }
        report(r.changed ? `已保存订阅「${r.name}」` : '订阅内容无变化');
      }, true);
    } },
    h('.provider-edit-fields', null,
      field('新名称', nameField),
      h('.field', null, h('span.small.quiet', null, '更新间隔（5 分钟到 7 天）'), h('.interval-fields', null, intervalField, unit)),
      field('新订阅链接', urlField)),
    warning, h('.row.provider-actions', null, save, cancel));
    editor = Object.assign(edit, { form, savedInterval: intervalField.value, savedUnit: unit.value });
    draw();
    nameField.focus();
  };

  const subscriptionCard = (s) => {
    const editing = editor?.name === s.name;
    const expanded = editing && editor.expanded;
    const tone = s.level === 'out' ? 'bad' : s.total > 0 && s.left < s.total / 10 ? 'warn' : '';
    const hasQuota = s.level !== 'unknown' || s.total > 0 || s.used > 0;
    const title = s.title || s.name;
    const nameOK = typeof s.name === 'string' && s.name.trim() !== '';
    const expDate = s.expire && new Date(s.expire);
    const expDays = expDate && Number.isFinite(expDate.getTime()) ? Math.ceil((expDate - Date.now()) / 864e5) : null;
    const daysTone = expDays != null ? (expDays <= 0 ? 'bad' : expDays <= 3 ? 'warn' : '') : '';
    const menu = h('details.more-actions', null,
      h('summary', { 'aria-label': '管理 ' + title }, '•••'),
      h('.stack.glass-strong', { onclick: () => { menu.open = false; } },
        action(expanded ? '收起编辑' : '编辑', () => showEditor(s), () => !nameOK || !!editor && !editing, 'mini.plain', { 'aria-expanded': String(expanded) }),
        action('删除', () => remove(s.name), () => stale || !nameOK, 'mini.plain.danger-soft')));
    return h('article.provider-item.stack', null,
      h('.row.spread.provider-head', null,
        h('h3.provider-truncate', { title }, title),
        h('.row', null, action('更新', () => nameOK && data.kernel_running && update(s.name), () => stale || !nameOK || !data.kernel_running), menu)),
      h('.provider-meta.small', null,
        h('span.provider-truncate', { title: s.name }, s.name), h('span', null, s.vehicle_type || s.type || '未知类型', ' · ', `${s.count ?? 0} 个节点`),
        s.url_host && h('span.provider-truncate', { title: s.url_host }, s.url_host),
        h('span.provider-truncate', null, '最近更新 ' + providerDate(s.updated_at))),
      h('.provider-usage.stack', null,
        (s.total > 0 || hasQuota) && h('.sub-hero-row', null,
          h('.sub-hero-main', null,
            h('span.quiet.small', null, s.total > 0 ? '剩余流量' : '已用流量'),
            h('b.sub-hero-fig' + (tone ? '.' + tone : ''), null, amount(s.total > 0 ? s.left : s.used))),
          expDays != null && h('span.pill.' + (daysTone === 'bad' ? 'warn-pill bad' : daysTone === 'warn' ? 'warn-pill' : 'soft'), null,
            expDays <= 0 ? '已到期' : `还剩 ${expDays} 天`)),
        s.total > 0 && meter(s.used / s.total, tone),
        h('.provider-facts', null,
          s.total > 0 ? [
            definition('已用', bytes(s.used)), definition('剩余', bytes(s.left)), definition('总量', bytes(s.total)),
          ] : hasQuota && definition('已用流量', bytes(s.used)),
          definition('到期', providerDate(s.expire))),
        s.estimated && h('p.quiet.small', null, '含本机流量估算'),
        s.error ? h('p.warn.small', null, '余量查询失败：' + s.error)
          : !hasQuota && h('p.quiet.small', null, '该订阅未提供流量数据')),
      /^https:\/\//i.test(s.page || '') && h('a.small', { href: s.page, target: '_blank', rel: 'noopener noreferrer' }, '成员页'),
      expanded && editor.form);
  };

  const draw = () => {
    controls = [];
    const subs = data?.subscriptions || [];
    top.replaceChildren(
      action('全部更新', () => update(), () => stale || !data?.kernel_running || !subs.some((s) => /^http$/i.test(s.vehicle_type || s.type)), 'mini'),
      action('刷新余量', () => mutate('刷新余量', async () => {
        const q = await api('POST', '/api/quota/refresh');
        if (!alive()) return;
        if (!Array.isArray(q.subscriptions)) throw new ApiError('bad_response', '余量返回状态不明确');
        report('已刷新订阅余量');
      }), () => !data, 'mini.plain'),
      h('button.mini.primary', { type: 'button', onclick: () => goAdd?.() }, h('i.ico.plus', { 'aria-hidden': 'true' }), '添加订阅'));
    if (data) {
      status.textContent = `共 ${subs.length} 个订阅源` + (data.kernel_running ? '' : ' · 内核未运行，可查看配置与缓存余量');
      list.replaceChildren(...subs.map(subscriptionCard),
        ...(!subs.length ? [h('.empty-sub.stack', null,
          h('p.quiet.small', null, '还没有订阅源。导入订阅链接或节点后，这里会自动展示余量与更新状态。'),
          h('.row', null, h('button.primary', { type: 'button', onclick: () => goAdd?.() }, h('i.ico.plus', { 'aria-hidden': 'true' }), '前往导入')))] : []),
        ...(editor && !subs.some((s) => s.name === editor.name)
          ? [h('div.provider-item.stack', null, h('p.warn.small', null, '列表中找不到此订阅，已保留编辑内容。'), editor.form)] : []));
    }
    sync();
  };

  async function load() {
    if (!alive()) return true;
    const seq = ++readSeq;
    const startMutGen = mutGen;
    if (writes.subscription) await writes.subscription;
    const isCurrent = () => alive() && seq === readSeq && startMutGen === mutGen && mutatingCount === 0;
    if (!isCurrent()) return true;
    try {
      const r = await api('GET', '/api/subscriptions');
      if (!isCurrent()) return true;
      if (!Array.isArray(r.subscriptions) || typeof r.kernel_running !== 'boolean') {
        throw new ApiError('bad_response', '订阅列表返回格式异常');
      }
      data = r;
      stale = false;
      draw();
      return true;
    } catch (e) {
      if (!isCurrent()) return true;
      stale = true;
      draw();
      status.replaceChildren(h('span.bad', null, '订阅列表与余量读取失败：' + (e?.message || '请稍后重试')), ' ',
        h('button.mini', { type: 'button', onclick: act(load) }, '重试'));
      return false;
    }
  }

  const watch = (st) => onSubCleanup(onExternalWrite(() => alive() && isSub(st), (slot) => {
    if (slot === 'subscription' && mutatingCount === 0) load();
  }));

  draw();
  return { card, load, watch };
}

function definition(label, value) {
  return h('dl.provider-fact', null, h('dt.quiet.small', null, label), h('dd', null, value));
}

function validSubscriptionUrl(raw) {
  if (!/^https?:\/\/[^/]/i.test(raw) || /[\p{White_Space}\p{Cc}\\"<>]|%(?![\da-f]{2})/iu.test(raw)) return false;
  try {
    const url = new URL(raw);
    const authority = raw.split(/[/?#]/)[2];
    return !!url.hostname && !authority.endsWith(':') && url.port !== '0';
  } catch {
    return false;
  }
}

export async function imports(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  let activeTab = null;

  const tabBar = h('.row.spread.subtab-bar');
  const changesWrap = h('div');
  let changesSeq = 0;

  let switchTab;
  const subscriptions = subscriptionManager(alive, () => refreshAll(false), () => {
    switchTab('add');
    document.getElementById('importText')?.focus?.();
  });

  const loadChanges = async () => {
    const seq = ++changesSeq;
    try {
      const c = await api('GET', '/api/changes');
      if (!alive() || seq !== changesSeq) return true;
      refresh(changesWrap, [changesCard(c.changes, () => refreshAll(false), '配置改动记录与撤销')]);
      return true;
    } catch (e) {
      if (!alive() || seq !== changesSeq) return false;
      refresh(changesWrap, [h('section.card.stack', null,
        h('header', null,
          h('h2', null, '配置改动记录与撤销'),
          h('button.plain', { type: 'button', onclick: act(() => loadChanges()) }, '重试')),
        h('p.quiet.small', null, '改动历史读取失败：' + (e?.message || '请稍后重试')))]);
      return false;
    }
  };

  let cfgCtrl;
  const refreshAll = async (throwOnFail = false) => {
    const [okQ, okC, okCfg] = await Promise.all([subscriptions.load(), loadChanges(), cfgCtrl ? cfgCtrl.loadConfig() : Promise.resolve(true)]);
    if (throwOnFail && (!okQ || !okC || !okCfg)) {
      throw new Error('部分列表刷新失败');
    }
  };

  const pasteCtrl = pasteImportCard(() => refreshAll(true), alive);
  const manualCard = manualNodeCard(() => refreshAll(true), alive, pasteCtrl.preview);
  cfgCtrl = configSectionCard(() => refreshAll(true), alive);

  // 三个子签容器始终挂载 DOM，仅切换 hidden，保证 #importText 与草稿/校验态不丢失
  const subsPane = h('.sections', { 'data-subpane': 'subs' }, subscriptions.card);
  const addPane = h('.sections', { 'data-subpane': 'add' }, h('.stack', null, pasteCtrl.card, manualCard), pasteCtrl.preview);
  const configPane = h('.sections', { 'data-subpane': 'config' }, cfgCtrl.card, changesWrap);

  const hintFor = (k) => (k === 'subs'
    ? '查看剩余流量、更新节点或管理订阅配置'
    : k === 'add'
      ? '粘贴订阅链接、分享链接或手动添加单节点'
      : '查看脱敏 config.yaml、安全片段替换与改动撤销');

  switchTab = (next) => {
    if (!alive()) return;
    const tab = SUB_TABS.some(([k]) => k === next) ? next : 'subs';
    if (tab === activeTab) return;
    const hadTab = activeTab != null;
    activeTab = tab;
    const st = nextSub();
    if (tab === 'subs') {
      subscriptions.watch(st);
      if (hadTab) subscriptions.load();
    }
    subsPane.hidden = activeTab !== 'subs';
    addPane.hidden = activeTab !== 'add';
    configPane.hidden = activeTab !== 'config';
    tabBar.replaceChildren(
      seg(SUB_TABS, activeTab, switchTab, '订阅视图'),
      h('span.quiet.small', null, hintFor(activeTab)));
  };

  if (!alive()) return;
  page.replaceChildren(tabBar, subsPane, addPane, configPane);
  const showTab = (query) => switchTab(query.get('tab'));
  opts.registerSamePage?.(showTab);
  showTab(opts.query ?? hashQuery());

  const loadPlatform = async () => {
    try {
      const info = await api('GET', '/api/agent');
      if (alive() && typeof info?.windows === 'boolean') pasteCtrl.setPlatform(info.windows);
    } catch { /* 非关键接口，静默使用通用跨平台提示 */ }
  };

  await Promise.all([refreshAll(false), loadPlatform()]);
}
