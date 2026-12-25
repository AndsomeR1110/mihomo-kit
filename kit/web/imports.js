import { h, api, act, toast, copyText, refresh, currentRoute, isRoute } from './core.js';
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

function describeImportResult(r, { nodeName } = {}) {
  const report = Array.isArray(r?.report) ? r.report.filter(Boolean) : [];
  const reloaded = r?.reloaded === true || report.some((l) => /热加载/.test(l));
  const replaced = r?.replaced === true || report.some((l) => /subscription\.txt|替换主订阅|切换为在线订阅/.test(l));
  let title;
  if (nodeName) {
    title = reloaded ? `已添加节点「${nodeName}」并热加载` : `已添加节点「${nodeName}」（已写入配置）`;
  } else if (replaced) {
    title = reloaded ? '已替换主订阅并热加载' : '已替换主订阅（已写入配置）';
  } else {
    title = reloaded ? '导入已完成并热加载' : '导入已完成（已写入配置）';
  }
  const lines = report.length ? [...report] : ['已写入配置'];
  if (!reloaded && !lines.some((l) => /下次启动|热加载/.test(l))) {
    lines.push('内核正在运行时已自动热加载，未运行时将在下次启动生效');
  }
  const toastMsg = nodeName
    ? `节点「${nodeName}」已导入`
    : (reloaded ? '导入完成并已热加载' : '导入已完成');
  return { title, lines, toastMsg };
}

export function mergeManualYaml(existing, newYaml) {
  const trimmed = String(existing || '').trim();
  const cleanYaml = String(newYaml || '').trimEnd();
  if (!trimmed) {
    return { action: 'set', text: cleanYaml, msg: '已生成 YAML 并填入上方导入框' };
  }
  const detected = detectImport(trimmed);
  const kinds = Object.keys(detected.counts);
  const pureYaml = detected.counts.yaml > 0 && kinds.length === 1;
  if (pureYaml) {
    const item = cleanYaml.replace(/^proxies:\s*\n/, '').trimEnd();
    const base = /^proxies\s*:/m.test(trimmed) ? trimmed : 'proxies:\n' + trimmed;
    return { action: 'append', text: base + '\n' + item, msg: '已追加节点条目至上方 Clash YAML' };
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
  const detectBox = h('.detect-bar', { 'aria-live': 'polite' });
  const resultBox = h('.import-result', { hidden: true, 'aria-live': 'polite' });
  const modeBox = h('.mode-wrap');
  const modeHint = h('p.quiet.small');

  const syncDetect = () => {
    ui.importText = ta.value;
    renderDetect(detectBox, ta.value);
  };
  ta.addEventListener('input', syncDetect);

  const drawMode = () => {
    modeBox.replaceChildren(
      seg([['append', '追加导入'], ['replace', '替换主订阅']], ui.replace ? 'replace' : 'append', (k) => {
        ui.replace = k === 'replace';
        drawMode();
      }, '导入模式'));
    modeHint.textContent = ui.replace
      ? '提示：替换主订阅仅在输入为单条订阅链接且无混合节点时生效，其余情况仍按追加处理'
      : '追加模式会保留已有主订阅，也可切换为「替换主订阅」（仅单条纯订阅链接生效）';
  };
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
    if (!alive()) return;
    if (!txt) { toast('剪贴板是空的'); return; }
    ta.value = ta.value.trim() ? ta.value.trimEnd() + '\n' + txt : txt;
    syncDetect();
    toast('已从剪贴板读取');
  });

  const submit = act(async () => {
    const text = ta.value.trim();
    if (!text) { ta.focus(); throw new Error('请先粘贴订阅链接、分享链接或 Clash YAML'); }
    let r;
    try {
      r = await api('POST', '/api/import', { text, replace: ui.replace });
    } catch (e) {
      if (!alive()) return;
      showResult(false, '导入未完成', [e.message]);
      throw e;
    }
    if (!alive()) return;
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
      h('button.primary', { type: 'button', onclick: submit }, h('i.ico.plus', { 'aria-hidden': 'true' }), '开始导入')),
    modeHint,
    resultBox);
}

function manualNodeCard(onImported, alive) {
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

  const renderNodeResult = (ok, title, lines) => {
    feedback.hidden = false;
    feedback.className = 'import-result ' + (ok ? 'ok' : 'err');
    feedback.replaceChildren(
      h('.row.spread', null, h('b', null, title), ok && h('a.small', { href: '#/proxies' }, '去节点页测速 →')),
      lines?.length ? h('ul.report-list', null, lines.map((l) => h('li', null, l))) : null);
  };

  const submitNode = act(async () => {
    const yaml = proxyYaml(vals);
    const nodeName = vals.name.trim();
    let r;
    try {
      r = await api('POST', '/api/import', { text: yaml, replace: false });
    } catch (e) {
      if (!alive()) return;
      renderNodeResult(false, '节点导入未完成', [e.message]);
      throw e;
    }
    if (!alive()) return;
    const { title, lines, toastMsg } = describeImportResult(r, { nodeName });
    renderNodeResult(true, title, lines);
    toast(toastMsg);
    vals.name = '';
    vals.secret = '';
    drawFields();
    try {
      await onImported();
    } catch {
      if (!alive()) return;
      renderNodeResult(true, title, [...lines, '列表刷新失败，请手动刷新']);
      toast('节点已导入，但列表刷新失败，请手动刷新');
    }
  });

  const fillAbove = () => {
    try {
      const yaml = proxyYaml(vals);
      const box = document.getElementById('importText');
      if (!box) return;
      const merged = mergeManualYaml(box.value, yaml);
      if (merged.action === 'conflict') {
        feedback.hidden = false;
        feedback.className = 'import-result warn';
        feedback.replaceChildren(
          h('b', null, '上方导入框已有订阅或分享链接，未直接混入 YAML'),
          h('p.quiet.small', null, '订阅/分享链接与 Clash YAML 混在同一文本框会让导入脚本按纯 YAML 解析并忽略原有链接。建议先导入上方链接，或选择替换为纯 YAML：'),
          h('.row', null,
            h('button.primary', {
              type: 'button',
              onclick: () => {
                box.value = merged.text;
                box.dispatchEvent(new Event('input'));
                box.scrollIntoView?.({ behavior: 'smooth', block: 'center' });
                feedback.hidden = true;
                toast('已用纯 YAML 替换上方导入框');
              },
            }, '用此节点 YAML 覆盖上方导入框'),
            h('button.plain', { type: 'button', onclick: () => { feedback.hidden = true; } }, '取消')));
        toast('上方已有链接，为避免丢失未直接混入 YAML');
        return;
      }
      feedback.hidden = true;
      box.value = merged.text;
      box.dispatchEvent(new Event('input'));
      box.scrollIntoView?.({ behavior: 'smooth', block: 'center' });
      toast(merged.msg);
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
        h('button.primary', { type: 'button', onclick: submitNode }, h('i.ico.plus', { 'aria-hidden': 'true' }), '生成并导入')),
      feedback));
}

function configSectionCard(onApplied, alive) {
  const segWrap = h('.row');
  const pre = h('pre.code-view', { tabindex: '0', 'aria-label': '脱敏配置内容' }, '正在读取配置…');
  let currentText = '';
  let cfgSeq = 0;

  const loadConfig = async () => {
    const seq = ++cfgSeq;
    const q = ui.section ? '?section=' + encodeURIComponent(ui.section) : '';
    try {
      const r = await api('GET', '/api/config' + q);
      if (!alive() || seq !== cfgSeq) return;
      currentText = r.text || '';
      pre.textContent = currentText || '（该段为空）';
    } catch (e) {
      if (!alive() || seq !== cfgSeq) return;
      currentText = '';
      pre.textContent = '读取失败：' + e.message;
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
  let busy = false;
  const currentKey = () => JSON.stringify([oldEl.value, newEl.value, whatEl.value.trim()]);
  const isVerified = () => verifiedKey !== null && verifiedKey === currentKey();

  const verifyBtn = h('button', { type: 'button', onclick: () => { runEdit(true); } }, '先校验预览');
  const applyBtn = h('button.primary', { type: 'button', disabled: true, onclick: () => { runEdit(false); } }, '应用并热加载');

  const syncButtons = () => {
    verifyBtn.disabled = busy;
    applyBtn.disabled = busy || !isVerified();
  };

  const onEditInput = () => {
    const had = verifiedKey !== null;
    verifiedKey = null;
    syncButtons();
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
    if (busy) return;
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
      syncButtons();
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, '请先完成校验预览'), h('p.small', null, '必须对当前完全一致的内容先执行「先校验预览」并通过后，才能应用修改'));
      toast('请先完成校验预览');
      return;
    }

    busy = true;
    syncButtons();
    try {
      const res = await api('POST', '/api/config', { old: oldVal, new: newVal, what: whatVal, dry_run: dryRun });
      if (!alive()) return;
      if (dryRun) {
        if (currentKey() === sig) {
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
        if (res && res.changed === false) {
          editFeedback.hidden = false;
          editFeedback.className = 'import-result warn';
          editFeedback.replaceChildren(h('b', null, '内容无变化，未写入配置'));
          toast('内容无变化，未写入配置');
        } else {
          editFeedback.hidden = false;
          editFeedback.className = 'import-result ok';
          editFeedback.replaceChildren(h('b', null, '配置已安全更新并热加载'));
          toast('配置已更新并热加载');
          oldEl.value = '';
          newEl.value = '';
          whatEl.value = '';
          try {
            await Promise.all([loadConfig(), onApplied()]);
          } catch {
            if (!alive()) return;
            editFeedback.replaceChildren(h('b', null, '配置已安全更新并热加载'), h('p.small', null, '视图刷新失败，请手动刷新'));
          }
        }
      }
    } catch (e) {
      if (!alive()) return;
      if (dryRun) verifiedKey = null;
      editFeedback.hidden = false;
      editFeedback.className = 'import-result err';
      editFeedback.replaceChildren(h('b', null, dryRun ? '校验未通过' : '应用失败'), h('p.small', null, e?.message || '操作失败'));
      toast(e?.message || '操作失败');
    } finally {
      busy = false;
      if (alive()) syncButtons();
    }
  };

  syncButtons();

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

export async function imports(page, opts = {}) {
  const rt = opts.rt ?? currentRoute();
  const alive = () => isRoute(rt);
  const quotaWrap = h('.cols');
  const changesWrap = h('div');

  const loadQuota = async (force = false) => {
    const q = await api(force ? 'POST' : 'GET', force ? '/api/quota/refresh' : '/api/quota');
    if (!alive()) return;
    refresh(quotaWrap, q.subscriptions.length
      ? q.subscriptions.map((s) => quotaCard(s, act(() => loadQuota(true))))
      : [h('section.card', null, h('header', null, h('h2', null, '订阅余量')), h('p.quiet.small', null, '还没有可统计的订阅余量。在上方导入机场订阅链接后，会自动显示剩余流量与到期时间'))]);
  };

  const loadChanges = async () => {
    const c = await api('GET', '/api/changes');
    if (!alive()) return;
    refresh(changesWrap, [changesCard(c.changes, loadAll, '配置改动记录与撤销')]);
  };

  let cfgCtrl;
  const loadAll = async () => {
    const results = await Promise.allSettled([loadQuota(false), loadChanges(), cfgCtrl?.loadConfig()]);
    const failed = results.find((r) => r.status === 'rejected');
    if (failed) throw failed.reason;
  };

  cfgCtrl = configSectionCard(loadAll, alive);
  if (!alive()) return;
  page.replaceChildren(
    pasteImportCard(loadAll, alive),
    manualNodeCard(loadAll, alive),
    quotaWrap,
    cfgCtrl.card,
    changesWrap);

  await loadAll();
}
