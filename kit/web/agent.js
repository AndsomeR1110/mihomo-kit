import { h, api, act, toast, token, copyText } from './core.js';

const block = (text, label) => h('.copy', null, h('pre', { tabindex: '0', 'aria-label': label }, text), h('button', { type: 'button', onclick: act(() => copyText(text)) }, h('i.ico.sheets', { 'aria-hidden': 'true' }), '复制'));
const way = (name, how, text) => h('.way', null, h('h3', null, name), how && h('p.quiet.small', null, how), block(text, name));

export async function renderAgent(box, isAlive = () => true) {
  const a = await api('GET', '/api/agent');
  if (!isAlive()) return;
  const q = /\s/.test(a.cli) ? `"${a.cli}"` : a.cli;
  const say = `请帮我调整这台电脑上的代理套件 mihomo-kit。先读 ${a.guide}，照里面的规矩来。\n命令行程序是 ${a.cli}，加 --json 输出给程序读的结果；也可以用它的 mcp 命令当 MCP 服务接进来。\n不要读 config/private 里的文件和 data/token 的内容。\n\n我想做的是：`;
  const json = `{\n  "mcpServers": {\n    "mihomo-kit": { "command": ${JSON.stringify(a.cli)}, "args": ["mcp"] }\n  }\n}`;
  box.replaceChildren(
    h('section.card.stack', null,
      h('h2', null, '让 Agent 帮你调'),
      h('p.quiet', null, '换国家、查网站为什么打不开、看流量花在哪、导入订阅或加规则，都可以直接跟 Claude Code、Codex、Cursor 这类 Agent 说。它能做的和这个网页一样多，改动会记录在分流与订阅页历史中，随时可撤销。'),
      way('最省事：把这段话发给它，后面接上你想做的事', '', say)),
    h('section.card.stack', null,
      h('h2', null, '接成 MCP，以后不用再发'),
      way('Claude Code', '在终端里运行一次', `claude mcp add --scope user mihomo-kit -- ${q} mcp`),
      way('Codex', '在终端里运行一次', `codex mcp add mihomo-kit -- ${q} mcp`),
      way('Claude 桌面版、Cursor、其他认 MCP 的', '加进它的 MCP 配置文件，然后重启它', json)),
    h('section.card.stack', null,
      h('h2', null, '本机 HTTP API 与接口钥匙'),
      way('调接口（OpenAPI）', '接口只在本机监听，每个请求带上钥匙：',
        a.windows ? `$t = (Get-Content '${a.token_file}').Trim()\nInvoke-RestMethod ${a.api}/api/openapi.json -Headers @{ Authorization = "Bearer $t" }` : `curl -H "Authorization: Bearer $(cat '${a.token_file}')" ${a.api}/api/openapi.json`),
      h('.setting', null, h('div', null, h('h3', null, '换一把接口钥匙'), h('p.quiet.small', null, '怀疑钥匙被别的程序拿走了就换。命令行、MCP 和托盘会自动用新的，存了旧钥匙的脚本要改')),
        h('button', { type: 'button', onclick: act(async () => { const r = await api('POST', '/api/token/reset'); token.set(r.token); toast('已换新钥匙'); }) }, '换钥匙'))));
}

export async function agent(page, opts = {}) {
  await renderAgent(page, opts.isAlive);
}
