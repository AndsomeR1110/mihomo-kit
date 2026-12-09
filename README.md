# mihomo-kit · 校园网代理套件（Windows）

一套开箱即用的 mihomo 独立内核：Windows 服务开机自启 + TUN 全局接管 + 本地面板（zashboard）。
节点来自分享者的自建 VPS（香港 / 美国双出口）：默认流量走香港，**AI 网站固定走美国**，国内流量直连、不耗 VPS 流量。

> **Mac 用户**：请看 [macos/README.md](macos/README.md)（launchd 守护进程 + 菜单栏图标，配置与节点和 Windows 版通用）。

## 你需要准备

- Windows 10/11（64 位），有管理员权限
- 分享者给你的节点凭据，二选一：
  - **订阅链接**（推荐）：把链接单独一行存为 `config\private\subscription.txt`（记事本新建、粘贴链接、保存即可）
  - 两个文件：`nodes.yaml` 和 `infra-direct.yaml` → 放进 `config\private\`
  - 以上都是**凭据，别外传**
- 电脑上已有的代理软件（Clash Verge 等）需先退出——两者不能同时用，安装器会检测

## 安装

系统服务只能从 **`%ProgramFiles%\MihomoKit`** 启动。管理员从[官方发行页](https://github.com/AndsomeR1110/mihomo-kit/releases)选择***包含本安全改动***、来源可验证的版本（或自行审阅并固定提交）；不要让普通账户先搭建再递归授权。以管理员身份在 Program Files 新建空目录、**复制**核实过的文件，不要移动用户现有工作树或继承它的 ACL。文件所有者须为 Administrators、SYSTEM 或 TrustedInstaller，普通账户只能读取。无法确认这些条件就不要运行安装器。

1. 从这个受保护的目录运行 `prepare.cmd`，让其创建私有运行文件与 ACL。
2. 用管理员账户把凭据放入 `config\private\`，不要将令牌写在命令行。然后从同一目录运行 `install.cmd`。
3. 升级由管理员核实发行包并部署；`update.cmd -CheckOnly` 可检查版本，系统目录不会从未校验的 main.zip 自更新。

改配置时先在个人目录写草稿；管理员审阅后把**副本**存入受保护的 `config\private\pending.yaml`，运行 `scripts\publish-config.ps1`。发布器只接受这个固定文件，验证成功才替换运行配置；再运行 `apply-config.cmd`。不要把普通用户的目录、链接或分支作为系统服务运行目录。

## 日常使用（双击）

| 文件 | 作用 | 需要管理员 |
| --- | --- | --- |
| `status.cmd` | 套件版本、服务状态、内存、当前出口、节点延迟、出口实测、最近日志 | 否 |
| `panel.cmd` | 打开面板（自动带密钥，免登录） | 否 |
| `doctor.cmd` | **一键诊断**：全部检查汇总成 `doctor-report-*.txt`，发给分享者即可远程排障 | 否 |
| `update.cmd` | 用 `-CheckOnly` 检查版本；系统安装需管理员部署经验证的发行包 | 否 |
| `logs.cmd` | 实时看内核日志（Ctrl+C 退出） | 否 |
| `start.cmd` / `stop.cmd` / `restart.cmd` | 启动 / 停止 / 重启服务 | 是 |
| `import-subscription.cmd` | **一键导入订阅**：粘贴订阅链接（或运行面板下载的导入文件），自动切换为在线订阅并生效 | 重启时是 |
| `rescue.cmd` | **断网急救**：停服务、关残留系统代理、刷新 DNS、测直连 | 是 |

## 改配置

| 文件 | 作用 | 需要管理员 |
| --- | --- | --- |
| `test-config.cmd` | 检查占位符、证书指纹格式和配置语法 | 否 |
| `apply-config.cmd` | 检查 → 存档 → 重启 → 健康检查；起不来自动退回 | 是 |
| `mark-good.cmd` | 把当前配置存为「已知可用」版本 | 是 |
| `rollback.cmd` | 退回「已知可用」版本 | 是 |

**Windows 快照说明。** 修改受管理的配置文件后，先运行 `apply-config.cmd`，再用 `mark-good.cmd` 标记；仅有一个正在运行的服务不证明它已加载新文件。重新执行 `install-service.cmd` 不会用正在编辑的文件覆盖运行中的服务快照。已应用和已知可用的快照仍在 `backup/applied`、`backup/last-good`；上一次标记保留在 `backup/history`。所有这些目录都包含私有配置，不要上传分享。

保存时先在同一受保护卷整理完整文件，再切换目录。保存中断后，通过套件再次读取该快照即可恢复；写入冲突时请稍后重试。恢复配置时会逐个原子替换文件，普通错误会撤销已完成的步骤。若还原期间进程被强制结束或机器断电，系统**不能**保证跨文件同时生效：请停止服务、从同一已知可用快照重新恢复并验证后，再继续使用。

## 面板（zashboard）

- 免密入口：桌面快捷方式 或 `panel.cmd`
- 手动填：后端 `http://127.0.0.1:9097`，密钥是 `config\config.yaml` 里的 `secret`
  （注意 zashboard 设置页默认预填 9090，**实际端口是 9097**，连不上先查这个）
- 常用操作：切默认出口（香港组/美国组/直连）、看节点延迟、看每条连接走了哪个规则
- 面板里的手动选择会被记住，重启不变；**美国组是 AI 专用的，一般不用动**

## 系统调整（可选）

| 文件 | 作用 |
| --- | --- |
| `system-tweaks-apply.cmd` | 关闭网卡 IPv6 与 Teredo，防止流量绕过代理（会记录原状态） |
| `system-tweaks-revert.cmd` | 恢复到调整前 |

校园网环境建议开启（安装时问过一次，忘了就现在双击 apply）。另建议手动关闭浏览器的「使用安全 DNS」。

## 托盘管家（可选，推荐）

装完后跑一次，右下角常驻小环图标，右键即可 启动/停止/重启代理、打开面板、看状态，双击图标直开面板；启停**不弹 UAC**（安装时会向系统申请一次该服务的用户启停权限）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <套件目录>\tray\build.ps1
```

- 用 Windows 自带的 csc 现场编译，无需装任何东西；开机随当前用户自启，内存占用约 85 MB
- 运行中=彩色环，停止=灰色环；详细说明见 `tray\README.md`
- 高 DPI（125%/150%/175%）下文字锐利，暗色菜单
- 卸载：托盘右键「退出托盘」→ 删除 `tray\MihomoTray.exe`，再把启动文件夹里的 `mihomo 托盘管家.lnk` 删掉即可

## 卸载

1. 双击 `uninstall-service.cmd`（注销服务）
2. 若做过系统调整，双击 `system-tweaks-revert.cmd`
3. 删除整个文件夹（桌面快捷方式一并删掉）

## 故障排查

**第一步永远是双击 `doctor.cmd`**——它把所有检查汇总成 `doctor-report-*.txt`（系统安装位于 `%LOCALAPPDATA%\MihomoKit`），把这份文件发给分享者就能远程排障。

| 症状 | 处理 |
| --- | --- |
| 完全断网 | 双击 `rescue.cmd` 恢复直连，再排查 |
| 面板「后端连不上」 | 后端端口应为 **9097**（不是 9090）；确认 `status.cmd` 里服务在 Running |
| AI 网站打不开 | `status.cmd` 看「AI 出口」是否 loc=US；美国组两个节点都挂时会按设计直接断（不回落） |
| AI 网站反复弹人机验证 | 面板里看该分组是否为「自动测速」——自动组会换 IP，把组钉到固定节点即可 |
| 下载失败（首次安装） | 重跑 `install.cmd`，已下载的不会重复；GitHub 不通会自动走 gh-proxy.com 镜像 |
| 日志 | `logs.cmd` 实时；历史在 `logs\mihomo-service.out.log` 与 `logs\scripts\` |

## 安全提醒

`config\private\nodes.yaml` / `infra-direct.yaml` 是节点凭据：不要发群、不要截图、不要提交到任何 git 仓库。
只有 `config/config.template.yaml` 是公共模板。运行后的 `config/config.yaml` 会含控制器密钥，也可能含完整订阅 URL。不要分享运行配置、`config/private/`、备份、免密面板快捷方式或它指向的 URL。需要协助时使用 **`scripts\export-config.ps1`**：它只输出经类型检查的端口和布尔值，不复制 URL、注释或节点内容。旧版迁移前请先在私有位置备份本机配置；若曾分享或提交真实值，撤销并轮换对应订阅及面板密钥。
