# mihomo-kit · 校园网代理套件（Windows）

一套开箱即用的 mihomo 独立内核：Windows 服务开机自启 + TUN 全局接管 + 本地面板（zashboard）。
节点来自分享者的自建 VPS（香港 / 美国双出口）：默认流量走香港，**AI 网站固定走美国**，国内流量直连、不耗 VPS 流量。

> **Mac 用户**：请看 [macos/README.md](macos/README.md)（launchd 守护进程 + 菜单栏图标，配置与节点和 Windows 版通用）。

## 你需要准备

- Windows 10/11（64 位），有管理员权限
- 分享者给你的节点凭据，二选一：
  - **订阅链接**（推荐）：把链接单独一行存为 `config\private\subscription.txt`（记事本新建、粘贴链接、保存即可）
  - 两个文件：`nodes.yaml` 和 `infra-direct.yaml` → 放进 `config\private\`
  - 只有机场订阅或 `vless://`、`trojan://` 这类分享链接：一行一条存为 `config\private\links.txt`（或装好后用 `import-subscription.cmd` 粘贴导入，见下面「导入节点」）
  - 以上都是**凭据，别外传**
- 电脑上已有的代理软件（Clash Verge 等）需先退出——两者不能同时用，安装器会检测

## 安装（三选一）

### 方式 A：下载离线压缩包（最简单，推荐）

到 [Releases 页面](https://github.com/AndsomeR1110/mihomo-kit/releases/latest) 下载 **`mihomo-kit-<版本>-offline.zip`**
（已内置内核、面板和规则集，安装时不用再连 GitHub；GitHub 打不开就在链接前加 `https://gh-proxy.com/`）。
也可以直接向分享者要这个压缩包。

1. 解压到**没有空格的英文路径**，比如 `C:\mihomo` 或 `D:\mihomo`
2. 把订阅链接存为 `config\private\subscription.txt`（或把 `nodes.yaml`、`infra-direct.yaml` 放进 `config\private\`）
3. 双击 `install.cmd`，按提示走（会弹 UAC 提权）
4. 完成——桌面会有「mihomo 面板」快捷方式（安装时选 Y 即可，免密直达）

> - Windows 安全提示：ZIP 解压出的脚本可能触发「Windows 已保护你的电脑」→ 点「更多信息 → 仍要运行」
> - 360 / 火绒拦截时选「允许」，必要时把整个文件夹加入信任区

### 方式 B：让 AI 帮你装

会用 AI 编程助手（ZCode / Cursor / Claude Code 等）的同学：把仓库里
[AGENT-PROMPT.txt](AGENT-PROMPT.txt) 的内容原样发给它，照做即可。详细规程见
[AGENT-INSTALL.md](AGENT-INSTALL.md)。

### 方式 C：手动（Git 用户）

```bat
git clone https://github.com/AndsomeR1110/mihomo-kit C:\mihomo
:: GitHub 连不上就在地址前加镜像前缀：
:: git clone https://gh-proxy.com/https://github.com/AndsomeR1110/mihomo-kit C:\mihomo
:: 然后放好 config\private\ 的两个文件，双击 install.cmd（首次会自动下载内核/面板/规则集）
```

## 首页（本机助手）

双击 `kit.cmd`（或双击托盘图标），浏览器打开套件自己的首页。不用懂分组和规则：

- **一个开关**：开就是走代理，关就是直连
- **一排国家**：点「日本」就从日本出去。订阅里有的国家都会列出来，配置里没有的分组自动补上；整个国家都不通时不会切过去
- **还剩多少流量、几号重置**：开着页面时几分钟内就跟着变。用 node-console 面板的订阅最准；带流量显示的 Clash 订阅也行
- **哪个服务走哪**：ChatGPT、Claude、YouTube……现在各从哪个国家的哪个节点出去，想改就在旁边选

往里一层：

| 页面 | 能做什么 |
| --- | --- |
| 分流 | 每个服务单独选出口；给网址、IP 段、程序（如 `Telegram.exe`）指定出口；查一个网站现在走哪；全局接管 / 系统代理、规则 / 全局 / 直连、防 DNS 泄露；每个分组选节点和测速；改过什么、撤销 |
| 流量 | 流量花在 ChatGPT、Claude、Google、看视频……各多少；每天多少；几点在干什么、是哪个程序、走的哪个出口 |
| Agent | 让 Claude Code、Codex、Cursor 直接帮你调，见下面「让 Agent 帮你调」 |
| 设置 | 自动查新版、用量记不记、记多细、留多久 |

用量只存在这台电脑的 `data/usage/`，不上传；只记主域名，不记具体网页。助手随登录启动，占用很小，停掉它不影响上网。

命令行也能做同样的事：`kit.cmd to 日本`、`kit.cmd where chatgpt.com`、`kit.cmd usage 7d`、`kit.cmd help`。

## 更新

有新版时托盘和首页会提示，写着改了什么。你可以**现在更新**、**三天后再说**或**跳过这一版**；不想被提示就在设置里关掉。更新时上网不断，你的配置、节点、日志、用量都不动；新版起不来会自动退回旧版。想手动来就双击 `update.cmd`（加 `-CheckOnly` 只查不升）。

**还在用 1.1.1 或更早版本的**：双击一次 `update.cmd` 升到新版，再双击一次 `kit.cmd` 装上助手。以后就会自己提示了。

## 让 Agent 帮你调

打开首页的「Agent」页，复制那段话发给你的 Agent，或者按上面的命令接成 MCP。之后直接说「把 ChatGPT 换到日本」「这个网站为什么打不开」「这周流量花哪了」就行。它能做的和网页一样多，看不到你的节点密码和订阅链接，改过的都能撤销。给 Agent 看的说明在 [AGENTS.md](AGENTS.md)。

## 日常使用（双击）

| 文件 | 作用 | 需要管理员 |
| --- | --- | --- |
| `kit.cmd` | **打开首页**：开关、换国家、剩余流量、流量去向。后面带命令就是命令行，`kit.cmd help` 看全部 | 否 |
| `status.cmd` | 套件版本、服务状态、内存、当前出口、节点延迟、出口实测、最近日志 | 否 |
| `panel.cmd` | 打开面板（自动带密钥，免登录） | 否 |
| `doctor.cmd` | **一键诊断**：全部检查汇总成 `doctor-report-*.txt`，发给分享者即可远程排障 | 否 |
| `export-config.cmd` | 显示配置摘要（端口、开关等白名单项），不含订阅、节点和密钥，可以直接复制给别人 | 否 |
| `update.cmd` | **更新套件**（你的配置/节点/日志都不动；也可加 `-CheckOnly` 只查不升），见上面「更新」 | 否 |
| `install-helper.cmd` | 装上或修好本机助手（安装时已自动装好，一般用不到） | 否 |
| `logs.cmd` | 实时看内核日志（Ctrl+C 退出） | 否 |
| `start.cmd` / `stop.cmd` / `restart.cmd` | 启动 / 停止 / 重启服务 | 是 |
| `proxy-mode.cmd -Mode rule\|global\|direct` | **代理模式热切换**：规则分流 / 全部走默认出口 / 全部直连，立即生效，重启后保持（`-Mode get` 查看当前） | 否 |
| `dns-override.cmd -State on\|off` | **DNS 覆写**（防 DNS 泄露）开关，见下面「DNS 覆写」；`-State get` 查看当前 | 是 |
| `import-subscription.cmd` | **导入订阅 / 节点**：弹窗粘贴订阅链接、`clash://` 一键导入链接、各种分享链接、base64 订阅或 Clash 节点配置，可以多条混在一起，见下面「导入节点」。内核在运行时直接热加载，不重启 | 否 |
| `custom-node.cmd` | **自建节点**：把自己的服务器 / 家宽 IP / 落地 IP 填进表单，可选「前置」链式落地，保存即生效，见下面「自建节点」 | 否 |
| `update-panel.cmd` | **更新面板**到 zashboard 最新版并套上套件外观（已是最新就不重下；旧版留在 `backup\ui-previous`，`-Rollback` 换回） | 否 |
| `rescue.cmd` | **断网急救**：停服务、关残留系统代理、刷新 DNS、测直连 | 是 |

## 改配置

| 文件 | 作用 | 需要管理员 |
| --- | --- | --- |
| `test-config.cmd` | 检查占位符、证书指纹格式和配置语法 | 否 |
| `apply-config.cmd` | 检查 → 存档 → 重启 → 健康检查；起不来自动退回 | 是 |
| `mark-good.cmd` | 把当前配置存为「已知可用」版本 | 否 |
| `rollback.cmd` | 退回「已知可用」版本 | 是 |

## 导入节点

双击 `import-subscription.cmd`（或托盘右键「导入订阅 / 节点」），把下面任意内容粘贴进去，可以多条混在一起、一行一条，剪贴板里有链接会自动带上：

| 粘贴的内容 | 怎么处理 |
| --- | --- |
| `https://…` 订阅链接（Clash 订阅、通用 base64 订阅都行） | 只有一条时和以前一样切换为在线订阅；已有订阅时会问「追加」还是「替换」 |
| `clash://install-config?url=…`（也认 `clash-verge://`、`mihomo://`、`stash://`、`sing-box://`、Shadowrocket 的 `sub://` 等） | 取出里面的订阅地址，同上 |
| `vless://` `vmess://` `trojan://` `ss://` `ssr://` `hysteria://` `hysteria2://`/`hy2://` `tuic://` `anytls://` `socks5://` 分享链接 | 存进 `config\private\links.txt`，由内核直接解析 |
| 一整段 base64（「通用订阅」的内容） | 解开后按上面的规则处理 |
| Clash 格式的节点（`proxies:` 开头，或 `- {name: …, type: …}`） | 存成 `config\private\import-xxxxxxxx.yaml`，WireGuard 等分享链接内核不认的节点用这种方式 |

- 改动前整套备份到 `backup\history\import\`，校验不过自动退回；内核在运行时**热加载**新配置（不重启、不弹管理员窗口、已选的节点不变），然后显示每个来源实际加载了多少节点；内核不收时才改为重启
- `import-subscription.cmd -List` 看现在导入了哪些；手动删了 `links.txt` 里的某行后跑 `-Refresh`；`-Clear` 删掉所有导入的链接和额外订阅（主订阅和 `nodes.yaml` 不动）
- 节点按名字自动归组：`HK-` 开头或名字里有「港 / Hong Kong / 🇭🇰」的进**香港组**，美国同理；所有节点都在**全部节点**里，**自动选择**按延迟自动挑。「默认出口」里这几个都能选
- 只用导入的节点、没有自建 VPS 时，`nodes.yaml` / `infra-direct.yaml` 如果还是没填的示例，会换成空文件（原件在备份里）
- 老版本装的 `config.yaml` 第一次导入时会自动升级分组（只改认得出的出厂写法，你改过的保持原样并提示）

### 从面板导入（node-console 等）

用 [node-console](https://github.com/AndsomeR1110/node-console) 这类面板分发订阅的，成员页「订阅」里有现成的入口：

- **Windows**：点「下载一键导入文件」，双击下载的「一键导入订阅.cmd」。新版面板生成的文件会自己找到套件（同目录 → 已注册的 mihomo 服务 → `C:\mihomo` 等常见位置），老版面板的文件要先挪进套件目录（能看到 `panel.cmd` 的那一层）再双击
- **macOS**：点「复制订阅链接」，再双击套件里的 `macos/import.command`（读剪贴板）

面板在订阅的响应头里带着更新间隔、流量、到期和成员页地址，导入时套件会读出来：

- 订阅按面板设的间隔自动更新（面板「订阅设置」里的「更新间隔」，比如 12 小时）；面板没说就是每天一次
- 托盘（macOS 是菜单栏）多一个「**订阅**」菜单：已用 / 总量、剩余、到期日（快用完或快到期时变色），「**立即更新订阅**」（管理员刚给你加了额度或线路时点一下就生效），「**打开成员页**」
- `status.cmd` 也会显示订阅的流量、到期、上次更新时间和自动更新间隔
- 成员页地址存在 `config\private\subscription-meta.json`（macOS：`config/private/sub-xxxxxxxx.meta.json`），和订阅链接一样别外传；流量和到期由内核每次更新订阅时自己读，不靠这个文件
- 机场订阅也带这些响应头的话同样能用

## DNS 覆写（防 DNS 泄露，可选）

出厂时所有域名都用国内公共 DNS（阿里 / DNSPod）解析，最快，但你访问了哪些境外网站，国内 DNS 都看得到。
`dns-override.cmd -State on` 打开后：

- 所有域名（国内、境外、校园网）一律用境外 DoH（1.1.1.1 / 8.8.8.8）解析，查询经「美国组」的代理隧道发出，本地网络看不到你在查什么
- 同时打开 `tun.strict-route`（严格路由），防止多网卡时系统从别的网卡直接发 DNS
- 切换会重启一次内核，流程和 `apply-config.cmd` 一样：新方案检查不过就恢复原文件，内核起不来就自动退回

开之前要知道的代价：

- 只能由校园网内部 DNS 解析的域名会打不开，**包括校园网登录门户**——需要先登录校园网时，先 `-State off`
- 国内网站可能被解析到较远的服务器而变慢
- 美国组两个节点都不可用时，所有域名一起解析失败（按设计不回落到国内 DNS，否则就泄露了）
- 浏览器自带的「使用安全 DNS」走 443 端口，内核拦不住，想彻底不泄露请在浏览器设置里关掉

两种方案分别放在 `config\dns\off.yaml` 和 `config\dns\on.yaml`，想调整就改这两个文件，改完重新运行一次 `dns-override.cmd`。
`status.cmd` 会显示当前是哪种方案，以及运行中的内核是否已经按它生效。

## 自建节点（自己的 IP / 服务器 / 家宽落地）

和面板（node-console）里「新增线路」「中转落地」是一回事，只是在本机。托盘右键「**自建节点…**」或双击 `custom-node.cmd`，打开管理窗口：

- 左边是你的节点（名称、类型、地址、延迟），右边是表单：**名称、类型、地址（IP 或域名）、端口**，再按类型只显示要填的项（密码 / UUID、SNI、Reality 公钥和 Short ID、传输方式等）
- 支持 Shadowsocks（含 SS-2022）、VLESS（含 Reality）、Trojan、Hysteria2、TUIC v5、AnyTLS、VMess、SOCKS5、HTTP、WireGuard
- **前置（先经过谁）**：选一个分组或节点，流量先经过它，再从这台出去（内核的 `dialer-proxy`），窗口顶部会画出「本机 → 前置 → 这台」。家宽 / 落地 IP 一般选同地区的分组（比如香港组），自己的 VPS 选「不用前置，直接连这台」
  - 套件会自动把带前置的节点从「前置分组」（以及从它点得进去的分组）里排除，配置里那行 `exclude-filter` 行尾有说明；否则组里选中它自己时内核会无限绕圈直到崩溃。所以「默认出口」不能当前置（它包含所有分组）
  - 前置选的是另一台自建节点时，套件会生成一个同名的隐藏分组（面板、托盘都不显示）让内核找得到它
- 「**保存并生效**」：先检查填的对不对（缺了什么、端口范围、名字重复都会直接告诉你），再写配置、内核校验、**热加载**（不重启、不要管理员），最后测一次延迟。连不上会提示该查什么
- 「**设为当前出口**」：「全部节点」选它、「默认出口」选「全部节点」，规则模式下大部分流量就走它了（AI 规则仍走美国组）
- 自建节点会出现在「全部节点」最上面；名字里带「香港」「美国」等字样的也会自动归进对应地区组
- 存在 `config\private\custom-nodes.json`（表单内容，含密码）和由它生成的 `custom.yaml`，和订阅一样别外传；备份 / 回滚一起带上；`-List` 列出、`-Remove "<名称>"` 删除
- 已经有分享链接或订阅的，还是用「导入订阅 / 节点」更快

## 面板（zashboard）

- 免密入口：桌面快捷方式 或 `panel.cmd`
- 手动填：后端 `http://127.0.0.1:9097`，密钥是 `config\config.yaml` 里的 `secret`
  （注意 zashboard 设置页默认预填 9090，**实际端口是 9097**，连不上先查这个）
- 常用操作：切默认出口（香港组 / 美国组 / 全部节点 / 自动选择 / 直连）、看节点延迟、看每条连接走了哪个规则
- 面板里的手动选择会被记住，重启不变；**美国组是 AI 专用的，一般不用动**
- 只是切节点的话，托盘右键「节点」更快（见下面「托盘管家」）
- **更新面板**：双击 `update-panel.cmd` 拉取 zashboard 最新版，刷新浏览器即可，不用重启内核；已是最新版就不重复下载（`-Force` 强制）；`-Rollback` 换回上一版。
  zashboard v3.30 起在 `127.0.0.1:9097/ui` 打开会自动连同源后端，不再需要手填端口
- **套件外观**：prepare / 更新面板时会用 zashboard 自带的「自定义主题」预置两套和套件图标同色系的主题（浅色 `mihomo-kit`、深色 `mihomo-kit-dark`，跟系统自动切换），中文系统默认中文界面，页签图标换成套件图标。只在这台浏览器第一次打开时设置，之后在面板「设置 → 外观」里随时换，改过的不会被覆盖

## 系统调整（可选）

| 文件 | 作用 |
| --- | --- |
| `system-tweaks-apply.cmd` | 关闭网卡 IPv6 与 Teredo，防止流量绕过代理（会记录原状态） |
| `system-tweaks-revert.cmd` | 恢复到调整前 |

校园网环境建议开启（安装时问过一次，忘了就现在双击 apply）。另建议手动关闭浏览器的「使用安全 DNS」。

## 托盘管家（可选，推荐）

装完后跑一次，右下角常驻 m 形线路图标，右键即可看当前出口和经过的线路、开关代理、切模式和节点、打开面板，双击图标打开首页；启停**不弹 UAC**（安装时会向系统申请一次该服务的用户启停权限）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <套件目录>\tray\build.ps1
```

- 用 Windows 自带的 csc 现场编译，无需装任何东西；开机随当前用户自启，内存占用约 85 MB
- 运行中=黑底图标带橙色圆点，停止=灰色图标、线路断开；详细说明见 `tray\README.md`
- 高 DPI（125%/150%/175%）下文字锐利；菜单跟随 Windows 深浅色，顶部显示运行状态、当前出口和它的延迟
- **右键直接切节点**：「节点」一节每个分组一行，右边是当前节点；悬停或点击展开节点列表，当前节点打勾、右边是延迟（绿 / 黄 / 红），点一下就切，不弹窗；列表里和菜单里都能一键测速；节点多时滚轮滚动
- 「代理模式」子菜单切换规则 / 全局 / 直连（不弹 UAC），「DNS 覆写」开关（会弹 UAC 并重启内核）
- 「导入订阅 / 节点」打开导入窗口；「**自建节点…**」打开自建节点窗口（见上面「自建节点」）；「更多」里有「更新面板」和「详细状态报告」
- 用订阅时多一个「订阅」菜单：已用 / 总量、到期日、上次更新，「立即更新订阅」，以及面板给了成员页时的「打开成员页」（见上面「从面板导入」）
- 有新版时弹提示，菜单里多一行「有新版」，点开选现在更新 / 三天后再说 / 跳过
- 装了助手后，更新套件时托盘会一起换成新版
- 卸载：托盘右键「退出托盘」→ 删除 `tray\MihomoTray.exe`，再把启动文件夹里的 `mihomo 托盘管家.lnk` 删掉即可

## 卸载

1. 双击 `uninstall-service.cmd`（注销服务，同时停掉助手、取消它的登录自启）
2. 若做过系统调整，双击 `system-tweaks-revert.cmd`
3. 删除整个文件夹（桌面快捷方式一并删掉）

## 故障排查

**第一步永远是双击 `doctor.cmd`**——它把所有检查汇总成 `doctor-report-*.txt`（在套件目录里），把这份文件发给分享者就能远程排障。

| 症状 | 处理 |
| --- | --- |
| 完全断网 | 双击 `rescue.cmd` 恢复直连，再排查 |
| 面板「后端连不上」 | 后端端口应为 **9097**（不是 9090）；确认 `status.cmd` 里服务在 Running |
| 开了 DNS 覆写后校园网登录页打不开 | 登录门户只能用校园网自己的 DNS 解析：`dns-override.cmd -State off`，登录后再打开 |
| AI 网站打不开 | `status.cmd` 看「AI 出口」是否 loc=US；美国组两个节点都挂时会按设计直接断（不回落） |
| AI 网站反复弹人机验证 | 面板里看该分组是否为「自动测速」——自动组会换 IP，把组钉到固定节点即可 |
| 下载失败（首次安装） | 重跑 `install.cmd`，已下载的不会重复；GitHub 不通会自动走 gh-proxy.com 镜像 |
| 日志 | `logs.cmd` 实时；历史在 `logs\mihomo-service.out.log` 与 `logs\scripts\` |

## 安全提醒

`config\private\nodes.yaml` / `infra-direct.yaml` 是节点凭据：不要发群、不要截图、不要提交到任何 git 仓库。
`data\token` 是本机助手的接口钥匙，拿到它的程序能改你的代理设置；怀疑泄露就在首页「Agent」页换一把。
本套件所有脚本都不含凭据，可以放心交给 AI 看；`config.yaml` 里有面板密钥，给别人看用 `export-config.cmd`。
