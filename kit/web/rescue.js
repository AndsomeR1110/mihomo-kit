// 急救与体检：看看哪里不对，一键修好，或者先恢复直连；还能导出脱敏报告发给别人看
import { h, api, act, toast, refresh, copyText } from './core.js';
import { notify } from './ops.js';

const MARK = { ok: ['正常', 'good'], warn: ['注意', 'warn'], bad: ['有问题', 'bad'], skip: ['没测', 'quiet'] };
const LINKS = { import: ['去导入', '#/import?tab=add'], undo: ['去撤销改动', '#/import?tab=config'], quota: ['看订阅', '#/import'] };

export async function drawRescue(body, alive) {
  let c = null, busy = '正在体检，最长十几秒…', did = [], error = '', report = null;
  const box = h('.sections.rescue');
  body.replaceChildren(box);

  const doing = (label, fn) => act(async () => {
    if (busy) return;
    busy = label; error = ''; did = [];
    draw();
    try { await fn(); } catch (e) { error = e?.message || '没有成功'; }
    busy = '';
    if (alive()) draw();
  });
  const check = async () => { c = await api('GET', '/api/checkup'); };
  const rescue = (action) => async () => {
    const r = await api('POST', '/api/rescue', { action });
    did = r.did; c = r.checkup;
    notify('kernel'); notify('switch');
    toast(did.join('，'));
  };
  const makeReport = async () => { report = await api('GET', '/api/report'); };
  const save = () => {
    const a = h('a', { href: URL.createObjectURL(new Blob([report.text], { type: 'text/plain;charset=utf-8' })), download: report.name });
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };

  function draw() {
    const b = (label, cls, fn) => h('button' + cls, { type: 'button', disabled: !!busy, onclick: fn }, label);
    const suggest = c?.suggest;
    refresh(box, [
      h('section.card.stack.res-head', { class: 'card stack res-head ' + (c && !busy ? c.state : '') },
        h('header', null, h('div', null, h('h2', null, busy ? '稍等' : c ? (c.state === 'ok' ? '一切正常' : c.summary) : '没查成'),
          h('p.quiet.small', { role: 'status' }, busy || (did.length ? '刚才：' + did.join('，') : c?.state === 'ok' ? '内核、配置、节点、国内外网站都看过了' : '下面标出来的地方可以照着处理'))),
        b('重新体检', '', doing('正在体检，最长十几秒…', check))),
        busy && h('progress', { 'aria-label': busy }),
        error && h('p.bad.small', { role: 'alert' }, error),
        h('.row.res-actions', null,
          b('修好代理', suggest === 'repair' ? '.primary' : '', doing('正在重启代理服务。系统要是弹出确认框，请点「是」', rescue('repair'))),
          b('先恢复直连', suggest === 'direct' ? '.primary' : '', doing('正在关掉代理…', rescue('direct')))),
        h('p.quiet.small', null, '「修好代理」会重启内核，断网几秒。急着上国内网站，就点「先恢复直连」，之后随时能再打开。')),
      c && h('section.card.res-list', null, h('header', null, h('h2', null, '体检结果')),
        c.items.map((i) => h('.res-item', { 'data-state': i.state },
          h('span.res-mark.' + MARK[i.state][1], null, MARK[i.state][0]),
          h('div', null, h('b', null, i.title), h('p.small.quiet', null, i.detail)),
          LINKS[i.fix] && h('a.small', { href: LINKS[i.fix][1] }, LINKS[i.fix][0])))),
      h('section.card.stack', null,
        h('header', null, h('h2', null, '找人帮忙看'), h('.row', null, b(report ? '重新生成' : '生成报告', '', doing('正在写报告…', makeReport)),
          report && b('复制', '', act(() => copyText(report.text, '报告已复制'))), report && b('存成文件', '', act(save)))),
        h('p.quiet.small', null, '报告里有体检结果和最近的报错。节点、订阅、去过的网站、地址和密钥都已隐藏，发出去之前也可以自己看一眼。'),
        report && h('pre.code-view.res-report', { tabindex: '0' }, report.text)),
    ]);
  }
  draw();
  try { await check(); } catch (e) { error = e?.message || '没查成'; }
  busy = '';
  if (alive()) draw();
}
