# AGENT-INSTALL · 给 AI 助手的安装规程

你在帮用户把本仓库（mihomo-kit）装到一台 Windows 10/11 x64 电脑上：mihomo 内核以
Windows 服务方式常驻（TUN 模式接管流量），配本地 zashboard 面板，并按用户意愿在桌面
创建免密面板快捷方式。按本文档执行，不要自由发挥。

## 硬性边界（必须遵守）

1. `config\private\nodes.yaml` 与 `config\private\infra-direct.yaml` 是**凭据**：
   不读取、不修改、不复制到别处、不打印内容。你只确认它们「存在且无 `__XXX__` 占位符」。
2. 不要卸载/修改用户电脑上其他代理软件；检测到 Clash Verge 在运行，让用户自己退出。
3. `install.cmd` 会弹 UAC 并向用户提两个问题——提权和答问由用户本人完成，你负责代跑
   命令、盯输出、验收。
4. 一切结论以 `status.cmd` 的实际输出为准；服务没 Running 就不算装好。

## 步骤

### 1. 获取并部署可信发行版

系统服务只能从 **`%ProgramFiles%\MihomoKit`** 启动。管理员从[官方发行页](https://github.com/AndsomeR1110/mihomo-kit/releases)选择***包含本安全改动***、来源可验证的版本（或自行审阅并固定提交）；不要让普通账户先搭建再递归授权。以管理员身份在 Program Files 新建空目录、**复制**核实过的文件，不要移动用户现有工作树或继承它的 ACL。文件所有者须为 Administrators、SYSTEM 或 TrustedInstaller，普通账户只能读取。无法确认这些条件就不要运行安装器。

1. 从这个受保护的目录运行 `prepare.cmd`，让其创建私有运行文件与 ACL。
2. 用管理员账户把凭据放入 `config\private\`，不要将令牌写在命令行。然后从同一目录运行 `install.cmd`。
3. 升级由管理员核实发行包并部署；`update.cmd -CheckOnly` 可检查版本，系统目录不会从未校验的 main.zip 自更新。

改配置时先在个人目录写草稿；管理员审阅后把**副本**存入受保护的 `config\private\pending.yaml`，运行 `scripts\publish-config.ps1`。发布器只接受这个固定文件，验证成功才替换运行配置；再运行 `apply-config.cmd`。不要把普通用户的目录、链接或分支作为系统服务运行目录。

### 2. 私有节点凭据（二选一）

- **订阅模式（推荐）**：问用户要分享者发的订阅链接（https://…），单独一行存为
  `config\private\subscription.txt`（UTF-8 无所谓，一行链接即可）。此时不需要 `nodes.yaml`，
  但 `config\private\infra-direct.yaml` 仍需在位。
- **文件模式**：把分享者发的 `nodes.yaml` 和 `infra-direct.yaml` 放进 `config\private\`。

两种凭据都是**机密**：不读取内容、不复制、不打印。用户拿不到就**停下**提醒他找分享者；
不要用 example 模板编造内容。

### 3. 安装

运行 `install.cmd`（等价 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1`）。
它是幂等的：已完成的步骤自动跳过，失败重跑即可。首次运行自动下载内核 v1.19.32、
WinSW v2.12.0、zashboard 面板、规则集（GitHub 直连失败自动走 gh-proxy.com 镜像）。

用户要回答的两个问题：

1. 桌面「mihomo 面板」快捷方式（免密自动登录）——默认 Y
2. 关闭网卡 IPv6 与 Teredo——校园网建议 Y（随时可 `system-tweaks-revert.cmd` 恢复）

只想做检查不装服务：`install.cmd -DryRun`。

### 4. 验收（全部满足才算完成）

- `status.cmd`：服务状态 **Running**、启动类型 Automatic
- 面板可打开（桌面快捷方式或 `panel.cmd`），节点延迟非 0
- `status.cmd` 出口实测：默认出口 ip/loc 有值；AI 出口（claude.ai）**loc=US**
- 提醒用户：正常用几天后双击 `mark-good.cmd` 存「已知可用」版本

### 5. 交付给用户的口头说明

日常入口五个：`status.cmd` 看状态（含版本）、`panel.cmd` 开面板、`doctor.cmd` 一键诊断
（报告发分享者）、`update.cmd` 检查/执行升级、`rescue.cmd` 断网急救。
改配置流程：通过上述已审阅草稿发布到 `config\config.yaml` → `test-config.cmd` → `apply-config.cmd`。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| 下载中途失败 | 重跑 `install.cmd`（断点式，不重复下载） |
| 端口 7897/9097 被占用 | 让用户退出其他代理软件后重跑 |
| 服务注册被 360 拦 | 用户在弹窗选「允许」并把目录加信任区，重跑 |
| 安装后断网 | `rescue.cmd` 恢复直连，看 `logs\mihomo-service.out.log` |
| 面板连不上 | 后端端口是 **9097**（zashboard 预填 9090 是坑），密钥在 config.yaml 的 secret |
