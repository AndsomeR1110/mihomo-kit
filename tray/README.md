# mihomo 托盘管家 v4.0 · 部署说明

## 文件（全部放进 `D:\mihomo\tray\`，与 tray.ps1 并存）

| 文件 | 作用 |
|---|---|
| `MihomoTray.cs` | 托盘程序源码（C# 5，单文件，UTF-8 with BOM） |
| `MihomoTray.manifest` | PerMonitorV2 DPI 感知 + 通用控件 v6，编译时嵌入 exe |
| `build.ps1` | 编译 → 结束旧托盘 → 替换 exe → 更新两个 .lnk → 启动；`-Commit` 提交 git，`-Rollback` 回滚 |
| `.gitignore` | 忽略编译产物 `MihomoTray.exe` |

`tray.ps1` 保留不动，作为回滚兜底。

## 部署（一条命令）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File D:\mihomo\tray\build.ps1 -Commit
```

脚本会：用系统自带的 `csc.exe` 编译（先出临时文件，编译失败不影响正在运行的旧托盘）→ 通过 CIM 找到并结束 `tray.ps1` 的 PowerShell 进程 → 把「启动」文件夹和桌面的 `mihomo 托盘管家.lnk` 都改指向 `MihomoTray.exe` → 启动新托盘 → 提交本地 git。

旧托盘被强制结束后，任务栏可能残留一个空图标，鼠标划过即消失（Windows 机制，与新程序无关）。

## 验收自查

1. 175% 缩放下右键托盘图标：文字和图标都锐利（行高 32px × 1.75 = 56 物理像素）；托盘图标运行时黑底带橙色圆点，停止时灰色、线路断开。
2. 菜单跟随 Windows 深浅色、Win11 圆角。顶部色块：运行中是黑色，写着当前出口（大字）、「本机 → 分组 → 延迟」的线路条和一个打开的开关；停止时是灰色，写「直连」，线路是虚线；启停过程中有一个橙色圆点。
3. 点开关启停不弹 UAC，菜单不收起，状态就地变化；停止后气泡提示「已切换为完全直连」，图标变灰。
4. 双击图标打开首页（没装助手时打开面板）；最下面一排是 打开面板 / 导入 / 自建节点 / 更多，「更多」里有 重启代理 / 更新中心 / 急救与体检 / 详细状态报告 / 退出托盘（内核仍在运行）。
5. 运行中时有「规则 / 全局 / 直连」一排分段；点另一段不弹 UAC、菜单不收起，气泡提示「已切换为…」，重启内核后模式保持。
6. 「DNS 覆写（防泄露）」右侧是开关；点它会打开一个窗口、弹一次 UAC 并重启内核，窗口里有每一步的结果。
7. 注销重登后托盘自动出现（开机自启 .lnk 生效）。
8. 运行中右键：「节点」一节列出每个可手选的分组（默认出口、香港组、美国组、全部节点），右边是当前节点；悬停或点击展开节点列表，当前节点打勾，右边是延迟（绿 < 300ms、黄 < 800ms、红 = 慢或超时）。点一个节点即切换，顶部的出口随之变化。节点名开头的国旗显示成 HK / US 这样的小标。
9. 「节点」右边的「全部测速」测所有分组；节点列表右上角的「测速」只测这个组，都不收菜单。节点超过一屏时滚轮滚动；键盘 ↑ ↓ 换行，← → 在分段和方格里换格、展开子菜单，Esc 收起。
10. 「导入」打开导入窗口（剪贴板里有链接会自动带上）；「更多 › 更新中心」打开助手的更新中心（没装助手时打开面板更新窗口）。
11. 用订阅（`config\private\subscription.txt`）时出现「订阅」一行，右边是剩余流量，下面一条是已用比例（剩不到 10% 或 3 天内到期变黄，用完或过期变红）；展开有已用 / 总量、到期日、上次更新、自动更新间隔；「立即更新订阅」后气泡显示最新用量；面板给了成员页时「打开成员页」用浏览器打开（只认 https）。
12. 「自建节点」只弹出自建节点窗口（没有黑色控制台）；保存一台后几秒内「全部节点」里就能看到它，期间内核不重启、不弹 UAC。

## 可调参数（`MihomoTray.cs` 顶部 `Config`，改完重跑 build.ps1）

- `Theme`：`auto`（默认，跟随任务栏深浅色）/ `dark` / `light`
- `ExitGroup`：出口显示从哪个策略组开始解析；留空 = 自动取 MATCH 规则指向的组
- `PollMs`、`ExitRefreshSec`、`ServiceTimeoutSec`：轮询与超时
- 尺寸：`PopupMenu` 顶部的 96dpi 基准常量
- 配色、图标、线路条：`>>> kit-art >>>` 之间。颜色只改 `assets/palette.json`，再运行 `python3 assets/palette.py` 写进各处。脚本窗口 `scripts\kit-ui.ps1` 里有一份一字不差的，改了一边要同步另一边

## 回滚

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File D:\mihomo\tray\build.ps1 -Rollback
```

## 排错

- 运行时异常记录在 `%TEMP%\mihomo-tray.log`。
- 状态行没有出口名：检查桌面 `mihomo 面板.url` 的 URL 是否含 `secret=`，以及 `http://127.0.0.1:9097/configs` 是否可访问。
- 「详细状态报告」以 `powershell -NoExit -File status.ps1 -NoPause` 打开新窗口；若想换展示方式，改 `OpenReport()` 一处即可。
