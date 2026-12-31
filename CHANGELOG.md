# 更新日志

版本号写在套件根目录 `VERSION` 文件里（单行，如 `1.1.0`）。
`status.cmd` 会显示当前版本；`update.cmd` 会对比 GitHub 上的最新版本并升级。

## 未发布

- 新增：**内核热更新**——在助手里点一下就能把 mihomo 内核换成新版。下载和预检时旧内核照常上网：先对 SHA-256，再用新内核检查一遍你现在的配置，不兼容就到此为止、旧内核一下都不碰；最后换的几秒会断一下网。新内核起不来、崩了或版本不对，会自动换回旧的并恢复上网
- 新增：**更新中心**——套件、内核、面板、规则集的当前版本、最新版本、更新说明、更新和退回放在一页，托盘和菜单栏「更多」里也能直达。不用再跑 `update.cmd`、`update-panel.cmd`（这些命令照旧能用）
- 新增：规则集可以选每天自动更新（默认关着）；更新后某个规则集变空时自动用回旧的
- 新增：命令行 `kit updates`、`kit update kernel|panel|rules`、`kit rollback kit|kernel|panel|rules`，Agent 也有对应的工具
- 改进：`update.json` 里带上推荐的内核版本和摘要；老助手不认识这一项，会忽略它，照常更新

## 1.2.0 - 2026-12-28

- 新增：**渡光 · Ferrylight V5 面板**（`kit.cmd`；macOS：`macos/kit.command`；双击托盘图标直达）——六页完整工作台（概览 / 节点 / 订阅 / 分流 / 监控 / 设置），支持桌面单屏铺满零滚动、8 套无绿自然日夜配色（默认雾紫晴图，可随时切换并与托盘联动）、液态玻璃三档透明度、`Ctrl+K` 全局命令面板、多订阅管理与在线脱敏配置编辑
- 改版：**托盘管家 V5 单窗操控舱**（Windows）——紧凑单窗（272×263px），彻底取消窗口外二级飘窗：「更多」改为原地内联展开（低高度屏幕支持抽屉内滚轮），「切节点」改为同窗内翻页与测速；主屏一步直达代理主开关、`规则 / 全局 / 直连` 分段、独立 `TUN 模式` 与 `系统代理` 双开关、`渡光面板` 与 `进阶面板（zashboard）` 双直达，自动同步网页所选 8 套配色
- 新增：**本机助手和首页**（`kit.cmd`；macOS：`macos/kit.command`；双击托盘图标 / ⌥ 点菜单栏图标也能开）——一个开关、一排国家，点「日本」就从日本出去；订阅里有的国家自动列出、自动补分组，整个国家都不通时不切过去
- 新增：**热更新**——有新版时托盘、菜单栏和首页提示，可以现在更新、三天后再说或跳过这一版，也能关掉。更新时上网不断；新版起不来自动退回；更新包有签名，经镜像下载也不怕被换
- 新增：**剩余流量**——首页写着还剩多少、几号重置，开着页面时几分钟内跟着变。node-console 面板的订阅和带流量显示的 Clash 订阅都行
- 新增：**流量去向和本机用量统计**——ChatGPT、Claude、Google、YouTube 等各用了多少，每天多少，几点在干什么、哪个程序、走的哪个出口。只存在本机，可以关、可以清
- 新增：**哪个服务走哪**——每个服务现在从哪个节点出去一目了然，可以单独指定；网址、IP 段、程序也能指定出口；能查一个网站现在走哪
- 新增：**系统代理**接管办法（默认仍是全局接管）；内核停了会自动先关掉系统代理，免得断网
- 新增：**改动记录和撤销**——网页、命令行、Agent 每次改配置都先让内核检查，记下来，能一步步退回
- 新增：**对 Agent 全面开放**——MCP（`kit mcp`）、命令行（`kit help`）、本机接口（OpenAPI），说明在 `AGENTS.md`；首页「Agent」页有现成的接入命令。节点密码和订阅链接不会给出去
- 改进：`update.cmd` / `update.command` 改为下载签过名的安装包，不再直接下 `main` 的源码
- 从 1.1.1 或更早版本升级：Windows 双击一次 `update.cmd`，再双击一次 `kit.cmd` 装上助手；macOS 用 `git pull` 或下载新包覆盖，再双击 `kit.command`。以后就会自己提示
- 改版：**界面重做「线路图」**——图标、托盘、窗口、面板、macOS 菜单栏换成同一套：石墨黑底、白线、橙色终点站，一眼看出流量从哪出去、经过哪几站
  - 图标：一条线路画出 m，右边走到终点站；停止时变灰、线路断开。源文件和生成脚本在 `assets/icon/`
  - 托盘 v4.0：顶部色块写当前出口、延迟和「本机 → 分组 → 出口」，启停是一个开关，代理模式是一排分段（点了菜单不收起），打开面板 / 导入 / 自建节点 / 更多是一排方格，重启、更新面板、状态报告、退出收进「更多」；订阅显示用量条；图标全部自绘，Win10 / Win11 一样；国旗显示成 HK / US 小标（Windows 字体没有国旗）。需要重跑一次 `tray\build.ps1`
  - 自建节点窗口、导入窗口（Windows）：重画，跟随 Windows 深浅色，高缩放下不再发糊；填「前置」时顶部实时画出线路；导入窗口粘贴时当场告诉你认出了几个订阅、几条链接。新外观编译不出来时导入自动退回系统默认样式的窗口
  - 菜单栏（macOS）：和托盘同一套，新增代理模式分段；「自建节点…」「导入订阅 / 节点…」改成原生窗口（原来要点十几个弹窗 / 在终端里粘贴），终端版 `custom-node.command`、`import.command` 照旧能用。需要重跑一次 `macos/menubar/build.sh`
  - 面板：浅 / 深两套主题换成同一套配色（预置版本 2）。更新面板后已有的 `mihomo-kit` / `mihomo-kit-dark` 主题会换成新颜色，你自己选的主题、语言不变
  - 开发：`.github/workflows/ui-shots.yml` 在真实的 Windows、macOS 上打开这些界面截图，存成运行附件
- 新增：**自建节点**（`custom-node.cmd`、托盘「自建节点…」；macOS：`custom-node.command`、菜单栏「自建节点…」）——把自己的服务器 / 家宽 IP / 落地 IP 填进表单，10 种类型，可选「前置」（链式落地，内核的 `dialer-proxy`），保存后检查、校验、热加载并测延迟，「设为当前出口」一键切过去。存在 `config/private/custom-nodes.json`，生成导入源 `custom`（「全部节点」里排最前）。和 node-console 面板的「新增线路 / 中转落地」对应
  - 前置可以选分组，也可以选另一台自建节点（自动生成同名隐藏分组，托盘、菜单栏不列）；带前置的节点自动从前置分组里排除，免得组里选中它自己时内核无限绕圈崩溃，「默认出口」这种会绕回来的前置直接报错
- 改进：**导入和自建节点不再重启内核**——内核在运行时直接热加载新配置（`PUT /configs`），Windows 不弹管理员窗口、macOS 不要开机密码，已选的节点保持不变；内核不接受时才改为重启
- 新增：**新图标**（圆角方块里的「M 形线路」，运行彩色、停止灰色，16–32 像素单独绘制），`panel-icon.ico` / `panel-icon-off.ico` / `panel-icon.svg` 随 `update.cmd` 更新，源文件在 `assets/icon/`
- 新增：托盘 v3.4——新配色，默认跟随 Windows 深浅色；顶部彩色徽标、运行状态、当前出口和延迟；悬停行左侧主色指示条、行距加大；「自建节点…」入口。需要重跑一次 `tray\build.ps1`
- 新增（macOS）：菜单栏**切节点**（每个分组一行，展开是节点列表，当前打勾、延迟着色，点一下就切）、单组 / 全部测速；「导入订阅 / 节点…」「自建节点…」「更新面板」入口；新模板图标。需要重跑一次 `macos/menubar/build.sh`
- 新增：**面板套件外观**——prepare / 更新面板时用 zashboard 官方「自定义主题」预置浅 / 深两套同色系主题、中文系统默认中文界面、页签图标换成套件图标、标题改成「mihomo 面板」；只在浏览器第一次打开时写，之后在面板里改的都保留。不改 zashboard 的程序文件
- 改进：`update-panel.cmd` 记下 zashboard 版本号并显示上游最新版，已是最新就不重复下载（`-Force` 强制）；两个平台退回旧版时同样套上外观
- 新增：**和 node-console 面板对接**——导入主订阅时读面板的响应头：按面板设的更新间隔自动更新（`profile-update-interval`，原来固定每天一次）；托盘 / 菜单栏新增「订阅」菜单，显示已用 / 总量 / 剩余 / 到期（`subscription-userinfo`，快用完或快到期时变色），「立即更新订阅」让内核马上重新拉，「打开成员页」直达面板的个人页（`profile-web-page-url`，只认 https）；`status` 显示订阅流量、到期、上次更新和自动更新间隔。成员页地址等存在 `config\private\subscription-meta.json`（macOS 每个订阅一份 `sub-xxxxxxxx.meta.json`），备份 / 回滚一起带上。托盘需要重跑一次 `tray\build.ps1`，菜单栏需要重跑一次 `macos/menubar/build.sh`
- 新增：**导入节点**——`import-subscription.cmd` 改为弹窗粘贴，认得 `https://` 订阅、`clash://install-config?url=…` 等各家客户端的一键导入链接、`vless/vmess/trojan/ss/ssr/hysteria/hysteria2/tuic/anytls/socks5` 分享链接、base64 订阅内容和 Clash 节点配置，多条可以混在一起。分享链接交给内核自己解析（不再维护一份转换器），存在 `config\private\links.txt`；额外订阅在 `subscriptions.txt`；Clash 节点配置存成 `import-*.yaml`。都在 `config.yaml` 的 `proxy-providers` 下一对标记之间自动生成，备份 / 回滚一起带上；重启后报告每个来源加载了多少节点。只粘一条订阅时行为和以前一样（面板的一键导入文件不受影响）
- 新增：分组「**全部节点**」（任意节点手选）与「**自动选择**」（按延迟自动挑），都加进「默认出口」；香港组 / 美国组改为包含所有节点来源，并按名字自动归类（`HK-` 前缀，或名字里有港 / Hong Kong / 🇭🇰，美国同理）。老的 `config.yaml` 第一次导入时自动升级（只改出厂写法）
- 新增：`update-panel.cmd` 把面板更新到 zashboard 最新版（之前装好后就一直是安装那天的版本），旧版留在 `backup\ui-previous`，`-Rollback` 换回；zashboard v3.30 起会自动连同源后端
- 新增：托盘 v3.2——右键直接切节点（每个分组一行，展开是节点列表 + 延迟，点一下就切）、一键测速、子菜单与长列表滚动；「导入订阅 / 节点」「更新面板」入口；代理模式收进子菜单。需要重跑一次 `tray\build.ps1`
- 改进：安装时 `config\private\links.txt` 也算节点来源，只有分享链接 / 机场订阅、没有自建 VPS 的也能一键装好
- 新增（macOS）：`import.command`（读剪贴板或粘贴，规则与 Windows 版相同，核心用系统自带的 JavaScript for Automation 实现）、`update-panel.command`；安装时 `links.txt` / `subscriptions.txt` 也算节点来源；备份 / 回滚带上导入文件
- 修复（macOS）：`prepare.command` 出错时退出码被收尾的清理命令盖成 0
- 文档：`docs/REFACTOR-PLAN.md` 写明这轮重构的思路和后续步骤
- 新增：**DNS 覆写**开关 `dns-override.cmd -State on|off`（macOS：`dns-override.command on|off`）——打开后所有域名都用境外 DoH 解析、查询经「美国组」隧道发出，并打开 `tun.strict-route`；关闭即回到出厂 DNS。两种方案在 `config/dns/on.yaml` / `off.yaml`，切换时检查不过就恢复原文件，内核起不来自动退回。老的 `config.yaml` 第一次切换时会自动补上管理标记。`update.cmd` 会补上缺少的方案文件
- 新增：**代理模式热切换** `proxy-mode.cmd -Mode rule|global|direct`（macOS：`proxy-mode.command`），调内核接口立即生效，不需要管理员，并写回 `config.yaml` 重启后保持
- 新增：托盘管家右键菜单可以切换代理模式、开关 DNS 覆写；`status` 显示当前 DNS 方案、运行中的模式与严格路由
- 这两项功能移植自社区贡献的 PR #1（hlulu123），按当前版本的配置模板、自动退回和 macOS 版重写
- 安全：下载内核与 WinSW（Windows）、内核（macOS）时校验固定的 SHA-256（`scripts/trusted-assets.sha256`），摘要不对的下载会被丢弃、换下一个来源；已有的 `mihomo.exe` 摘要不对只提示，不删除
- 变更：仓库里只放 `config/config.template.yaml`，`config.yaml` 由 prepare / 导入订阅在第一次运行时生成，之后升级不会再覆盖你的配置。**用 git 安装的老用户**升级前先把 `config\config.yaml` 复制到别处，`git checkout -- config/config.yaml` 后再 `git pull`，最后把自己的文件复制回来；用 `update.cmd` 或离线包的用户不受影响
- 安全：`config.yaml`、`config\private\`、`backup\` 只允许系统、管理员和你本人读写（macOS 为 600/700），不跟随链接
- 改进：`apply-config` 停服务、启服务、等就绪任何一步出错或超时，都会自动退回上一次成功应用的配置，并先校验退回的配置；切换前服务是停着的就保持停止
- 新增：`export-config.cmd` / `export-config.command` 显示脱敏的配置摘要，只含端口和开关类白名单项，可以直接发给别人排查问题

## 1.1.1 - 2026-10-30

- 新增：**一键导入订阅** `import-subscription.cmd`——双击弹出输入框粘贴订阅链接（或直接运行面板下载的「一键导入订阅.cmd」），自动完成：备份当前配置 → 写入订阅 → 切换为在线订阅 → 校验 → 可选重启生效。再也不用手动改任何文件

## 1.1.0 - 2026-10-30

- 修复：`status.cmd`「详细状态」中文乱码（控制台代码页统一 UTF-8 + PowerShell 5.1 JSON 响应按 UTF-8 解码）
- 新增：**订阅安装模式**——`config\private\subscription.txt` 里放一行订阅链接，安装器自动改为在线订阅拉取节点，不再需要 `nodes.yaml`（面板分发的 token 订阅即用此模式）
- 新增：`update.cmd` 一键升级脚本/文档（保留你的 config、节点与日志；支持 git 安装与离线包安装两种来源）
- 新增：`doctor.cmd` 一键诊断——把版本/服务/端口/分组选择/节点延迟/三条出口实测/系统代理/最近错误汇总成一份文本报告，发给分享者即可远程排障
- 新增：版本体系（`VERSION` / `CHANGELOG.md` / status 显示版本）

## 1.0.1 - 2026-10-19

- 托盘管家升级包配套：`tray\install.cmd` 校验套件根目录后调 build.ps1

## 1.0.0 - 2026-10-18

- 首个分享版：Windows 服务 + TUN + zashboard 面板 + 断网急救 + 配置回滚体系
