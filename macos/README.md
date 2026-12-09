# mihomo-kit · 校园网代理套件（macOS）

Windows 版的 Mac 移植：mihomo 独立内核以 **launchd 系统守护进程**开机自启 + TUN 全局接管 + 本地面板（zashboard），
可选**菜单栏图标**（相当于 Windows 的托盘管家）。节点、分流规则、面板与 Windows 版完全一致，共用同一份 `config/`。

## 你需要准备

- macOS 12 Monterey 或更新（Apple 芯片 / Intel 都支持），能输入开机密码的管理员账户
- 分享者给你的两个文件：`nodes.yaml` 和 `infra-direct.yaml`（**这是凭据，别外传**）
- 电脑上已有的代理软件（Clash Verge、ClashX 等）需先退出——两者不能同时用，安装器会检测

## 安装

系统守护进程只能从 **`/Library/MihomoKit`** 启动。管理员核实[官方发行包](https://github.com/AndsomeR1110/mihomo-kit/releases)已包含本安全改动，或自行审阅并固定提交，然后用系统工具把干净的发行文件**复制**到新建的该目录；不要就地接管个人工作树。目录和全部文件必须归 root，组及其他用户不可写，不能包含链接或授予写权限的 ACL。

1. 从系统目录运行 `macos/prepare.command`，让它先创建私有文件和权限，再由管理员将节点材料存入 `config/private/`。
2. 从同一目录运行 `macos/install.command`。不要在个人目录中 sudo 运行下载得到的脚本。
3. 普通用户在个人目录写草稿；管理员审阅并将副本放入 `config/private/pending.yaml`，运行 `macos/scripts/publish-config.sh`，由受保护的程序验证成功后替换运行配置；再运行 `macos/apply-config.command`。升级也须由管理员核实发行包，在受保护位置部署。

## 日常使用（`macos` 文件夹里双击）

| 文件 | 作用 | 要密码 |
| --- | --- | --- |
| `status.command` | 守护进程状态、内存、当前出口、节点延迟、出口实测、最近日志 | 否 |
| `panel.command` | 打开面板（自动带密钥，免登录） | 否 |
| `logs.command` | 实时看内核日志（Ctrl+C 退出） | 否 |
| `start.command` / `stop.command` / `restart.command` | 启动 / 停止 / 重启内核 | 是 |
| `rescue.command` | **断网急救**：停内核并取消自启、关残留系统代理、刷新 DNS、测直连 | 是 |

装了菜单栏图标后，启停直接在菜单栏点，不用输密码。

## 菜单栏图标（可选，推荐）

双击 `macos/menubar/install.command`：用系统的 Swift 编译器现场编译、部署并设为登录自启。菜单栏右上角出现小环图标：

- **点击**展开菜单：状态行（运行中 + 当前出口节点）/ 启动 / 停止 / 重启代理 / 打开面板 / 详细状态报告 / 退出
- **⌥ Option + 点击**直接打开面板
- 运行中 = 完整图标，停止 = 淡色空环；启停后发系统通知
- 启停**免密**：安装时会输入一次开机密码，向系统登记“这个用户可以不输密码启停 mihomo”（只放行三条固定命令）

前提：需要 **Xcode 命令行工具**（几百 MB）。没装的话安装脚本会弹出系统的安装窗口，装完再双击一次即可；
不想装也完全没关系，上面的 `.command` 照常可用。详细说明见 [menubar/README.md](menubar/README.md)。

卸载：双击 `macos/menubar/uninstall.command`（内核不受影响）。

## 改配置

| 文件 | 作用 | 要密码 |
| --- | --- | --- |
| `test-config.command` | 检查占位符、证书指纹格式和配置语法 | 否 |
| `apply-config.command` | 检查 → 存档 → 重启 → 健康检查；起不来自动退回 | 是 |
| `mark-good.command` | 把当前配置存为「已知可用」版本 | 是 |
| `rollback.command` | 退回「已知可用」版本 | 是 |

配置文件就是套件根目录的 `config/config.yaml`，与 Windows 版通用。

## 面板（zashboard）

- 免密入口：桌面「mihomo 面板」、`panel.command`，或菜单栏 ⌥ + 点击
- 手动填：后端 `http://127.0.0.1:9097`，密钥是 `config/config.yaml` 里的 `secret`
  （zashboard 设置页默认预填 9090，**实际端口是 9097**）
- 面板里的手动选择会被记住，重启不变；**美国组是 AI 专用的，一般不用动**

## 系统调整（可选）

| 文件 | 作用 |
| --- | --- |
| `system-tweaks-apply.command` | 关闭物理网卡（Wi-Fi、有线、USB 网卡等）的 IPv6，防止流量绕过代理（会记录原状态；不碰 Shadowrocket 等 VPN 类服务） |
| `system-tweaks-revert.command` | 恢复到调整前 |

校园网环境建议开启（安装时问过一次）。另建议手动关闭浏览器的「使用安全 DNS」。

## 卸载

1. 装过菜单栏图标：双击 `macos/menubar/uninstall.command`
2. 双击 `macos/uninstall-service.command`（注销守护进程，同时撤销免密授权）
3. 做过系统调整：双击 `macos/system-tweaks-revert.command`
4. 删除整个套件文件夹和桌面快捷方式

## 故障排查

| 症状 | 处理 |
| --- | --- |
| 完全断网 | 双击 `rescue.command` 恢复直连，再排查 |
| 内核起不来、日志里有 `operation not permitted` / 读不到配置 | 套件在桌面 / 文稿 / 下载 / iCloud 里：由管理员重新部署到 `/Library/MihomoKit` 后重跑 `install.command` |
| 重启电脑后代理没自动开 | 「系统设置 → 通用 → 登录项 → 允许在后台」里确认 mihomo 是打开的；`rescue` 之后需要 `start.command` 恢复自启 |
| 面板「后端连不上」 | 后端端口应为 **9097**（不是 9090）；`status.command` 里守护进程应为 Running |
| 除 AI 外的境外网站全打不开，`status.command` 显示「默认出口没有可用节点」 | 订阅里没有香港节点（只有美国节点）时香港组是空的。start / restart / apply-config 会自动把「默认出口」切到有节点的组；也可以在面板里手动切 |
| 装过别的代理软件，安装器提示「发现其他代理内核在运行」 | 只是提示：端口没冲突就能继续用。若网络异常，先关掉那个软件的 TUN / 系统代理 |
| AI 网站打不开 | `status.command` 看「AI 出口」是否 loc=US；美国组两个节点都挂时会按设计直接断（不回落） |
| 校园网登录页不弹 | 先 `stop.command` 登录，再 `start.command`；或在浏览器手动打开校园网登录地址 |
| 菜单栏启停仍要密码 | 重新双击 `menubar/install.command`（会重新登记免密授权） |
| 下载失败（首次安装） | 重跑 `install.command`，已下载的不会重复；GitHub 不通会自动走 gh-proxy.com 镜像 |
| 日志 | `logs.command` 实时；历史在 `logs/mihomo.out.log*` 与 `logs/scripts/`；菜单栏程序的错误在 `~/Library/Logs/mihomo-menubar.log` |

## 和 Windows 版的对应关系

| Windows | macOS |
| --- | --- |
| `xxx.cmd`（根目录） | `macos/xxx.command` |
| `scripts/*.ps1` | `macos/scripts/*.sh`（macOS 自带 bash 3.2，无需安装任何东西） |
| WinSW 服务 `mihomo` | launchd 守护进程 `com.mihomo-kit.mihomo`（`/Library/LaunchDaemons/`） |
| UAC 提权 | 终端里输入开机密码（sudo） |
| 托盘管家 `tray/` | 菜单栏图标 `macos/menubar/` |
| 关闭 IPv6 + Teredo | 关闭 IPv6（macOS 没有 Teredo） |
| `mihomo 面板.url` | `mihomo 面板.webloc` |

## 安全提醒

`config/private/nodes.yaml` / `infra-direct.yaml` 是节点凭据：不要发群、不要截图、不要提交到任何 git 仓库。
只有 `config/config.template.yaml` 是公共模板。运行后的 `config/config.yaml` 会含控制器密钥，也可能含完整订阅 URL。不要分享运行配置、`config/private/`、备份、免密面板快捷方式或它指向的 URL。需要协助时使用 **`bash macos/scripts/export-config.sh`**：它只输出经类型检查的端口和布尔值，不复制 URL、注释或节点内容。旧版迁移前请先在私有位置备份本机配置；若曾分享或提交真实值，撤销并轮换对应订阅及面板密钥。

内核以 root 运行套件目录里的 `bin/mihomo`（TUN 需要），所以套件目录请保持只有你自己能写——放在个人文件夹下即可。
