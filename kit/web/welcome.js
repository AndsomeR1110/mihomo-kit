// 30 秒新手引导：贴订阅 → 开代理看看从哪出去 → 告诉人以后点哪里。没有节点时出现在首页，走完就不再来
import { h, api, act, toast, refresh } from './core.js';
import { detectImport } from './parse.js';
import { importPayload, setProxySwitch, testNodes, updateSubscriptions } from './ops.js';

const pasted = { text: '' }; // 切走再回来，没提交的内容还在
let step = 0;                // 这次打开走到哪一步；刷新页面后从实际情况重新判断

export function welcome(page, first, { alive, done }) {
  if (first.sources > 0 && step < 1) step = first.on ? 2 : 1;
  let egress = null, busy = '', error = '';
  const tray = first.os === 'darwin' ? '右上角菜单栏' : '右下角托盘';
  const box = h('.welcome');
  page.replaceChildren(box);

  const run = (label, fn) => act(async () => {
    if (busy) return;
    busy = label; error = '';
    draw();
    try { await fn(); } catch (e) { error = e?.message || '没有成功，再试一次'; }
    busy = '';
    if (alive()) draw();
  });

  const input = h('textarea', {
    rows: 5, spellcheck: false, autocomplete: 'off', 'aria-label': '粘贴订阅或节点',
    placeholder: 'https://…  或  clash://…  vless://…  trojan://…  可以一次贴好几条',
    oninput: (e) => { pasted.text = e.target.value; hint(); },
  });
  input.value = pasted.text;
  const found = h('p.small.quiet', { 'aria-live': 'polite' });
  const next = h('button.primary', { type: 'button', onclick: run('正在导入…', async () => {
    const text = input.value.trim();
    if (!text) throw new Error('先把订阅链接或节点贴进来');
    await importPayload({ text });
    pasted.text = input.value = '';
    step = 1;
  }) }, '导入');
  const hint = () => {
    const d = detectImport(input.value.trim());
    found.textContent = !input.value.trim() ? '机场或朋友给你的链接，整段复制过来就行' : d.total ? '认出 ' + d.list.map(([, label, n]) => `${label} × ${n}`).join('、') : '还没认出来，点「导入」再试着识别';
  };
  hint();

  const connect = run('正在打开代理、测速…', async () => {
    await setProxySwitch({ on: true });
    await updateSubscriptions().catch(() => {}); // 刚导入的订阅可能还没拉下来
    await testNodes().catch(() => {});
    egress = await api('GET', '/api/egress');
    if (!egress.ok) throw new Error(egress.error || '经代理打不开外国网站，换个节点再试');
    step = 2;
  });
  const finish = act(async () => { await api('POST', '/api/welcome/done'); step = 0; await done(); });

  const panel = (n, title, body) => h('section.card.stack.wel-step', { class: 'card stack wel-step' + (step === n ? ' now' : step > n ? ' done' : ''), 'aria-current': step === n && 'step' },
    h('header', null, h('span.wel-num', { 'aria-hidden': 'true' }, step > n ? '✓' : String(n + 1)), h('h2', null, title)),
    step === n && body, step === n && busy && h('p.small', { role: 'status' }, busy), step === n && error && h('p.small.bad', { role: 'alert' }, error));

  function draw() {
    next.disabled = !!busy;
    refresh(box, [
      h('section.wel-head', null, h('h1', null, '三步就能用'), h('p.quiet', null, '大约 30 秒。中途关掉也没关系，下次打开接着来')),
      h('.wel-grid', null,
        panel(0, '贴上订阅或节点', h('.stack', null, input, found, h('.row', null, next))),
        panel(1, '打开代理，看看通不通', h('.stack', null,
          h('p.small.quiet', null, '会自动测速、挑一个能用的，再告诉你从哪个国家出去'),
          h('.row', null, h('button.primary', { type: 'button', disabled: !!busy, onclick: connect }, error ? '再试一次' : '打开代理'),
            error && h('a.btn', { href: '#/rescue' }, '体检看看'),
            h('button.plain', { type: 'button', disabled: !!busy, onclick: () => { step = 0; error = ''; draw(); } }, '再贴一条')))),
        panel(2, '以后点' + tray + '就行', h('.stack', null,
          egress?.ok && h('p.wel-ok', null, h('b', null, `已经连上，从${egress.label || '国外'}出去`), h('span.quiet.small', null, `${egress.ms} 毫秒`)),
          h('ul.wel-tips', null,
            h('li', null, h('b', null, tray + '的 m 形图标：'), first.os === 'darwin' ? '点开就能开关代理、换节点' : '点一下就能开关代理、换节点；图标不见了，点任务栏的 ^ 找'),
            h('li', null, h('b', null, '换国家：'), '首页那排国家，点一下就换'),
            h('li', null, h('b', null, '上不了网：'), '图标菜单里点「急救与体检」')),
          h('.row', null, h('button.primary', { type: 'button', onclick: finish }, '知道了，开始用'))))),
      step < 2 && h('p.small.wel-skip', null, h('button.plain', { type: 'button', onclick: finish }, '跳过，自己看看')),
    ]);
    if (step === 0 && !busy) hint();
  }
  draw();
  if (error) toast(error);
}
