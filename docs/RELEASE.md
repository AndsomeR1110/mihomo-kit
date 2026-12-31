# 发布新版

装好的套件每 12 小时看一次最新的 Release。**一旦发布，用户那边就会弹出「有新版」**，更不更新由他们选。

## 第一次发布前：准备签名私钥（只做一次）

更新包可能经镜像下载，所以装好的套件只认签过名的更新。私钥只有你有，丢了就没法再给老用户推更新。

1. 生成：Windows 运行 `powershell -ExecutionPolicy Bypass -File .github\release\new-signing-key.ps1`（结果在剪贴板里）；macOS / Linux 运行 `bash .github/release/new-signing-key.sh`
2. 先存一份到密码管理器
3. 打开仓库 **Settings → Secrets and variables → Actions → New repository secret**，名字填 `KIT_SIGNING_KEY`，值粘贴进去
4. 发布完第一版后，把运行记录里打印的公钥存成 `kit/release-key.pub` 提交。以后私钥要是填错，发布会直接失败，不会把老用户甩掉

## 推荐哪个内核

`update.json` 里除了套件自己，还会带上推荐的 mihomo 内核版本和三个平台的摘要，来源是 `scripts/prepare.ps1` 里的版本号和 `scripts/trusted-assets.sha256`。想让用户换到更新的内核：改这两处（加上 `macos/scripts/prepare.sh`、`scripts/common.ps1`，测试会比对四处一致），随下一版一起发。

助手也会看上游 `MetaCubeX/mihomo` 的最新稳定版，摘要只认 GitHub 官方接口给的 `digest`，文件可以走镜像。两个来源都有新版时，先推荐签过名的那个，上游的列在旁边。

1.2.0 及更早的助手不认识 `kernel` 这一项，会忽略它，套件照常更新。

## 每次发布

1. 把 `CHANGELOG.md` 的「未发布」改成 `## 1.2.0 - 日期`，内容会原样显示在用户的「有新版」里
2. 改 `VERSION`（要和标签一致）
3. 合进 `main`，推送标签 `v1.2.0`（或在 Actions 页手动运行 Release）

`release.yml` 会编译助手（Windows、macOS 两种芯片）、打两个 zip、签 `update.json`，再在 Windows 上编译托盘和两个图形安装包（装一遍、卸一遍没问题才继续），连同 `SHA256SUMS.txt` 一起放进 Release。

图形安装包的向导在 `setup/`，用 Inno Setup 编译，版本和摘要固定在 `.github/release/build-setup.ps1`；放好文件以后的活（补齐、写节点、装服务、卸载）由 `scripts/setup.ps1` 做，和命令行安装共用同一套脚本。拉取请求里的 Installer 检查会存一份能下载试装的安装包，留 30 天。已经装好的套件更新时用的还是 lite 包，不用安装包。

注意：1.1.1 及更早版本的 `update.cmd` 看的是 `main` 上的 `VERSION`，所以 **`main` 上的 `VERSION` 一改，老用户就能更新到**，改它和打标签要一起做。这些老版本更新后还没有助手，再双击一次 `update.cmd` 或 `kit.cmd` 就会装上。

## 用户那边会发生什么

1. 托盘 / 菜单栏和首页提示有新版，可以「现在更新」「三天后再说」「跳过这一版」，也能在设置里关掉自动检查
2. 选了更新：下载 → 核对签名和摘要 → 新程序先试跑 → 备份旧文件到 `backup/update-<旧版本>` → 换文件 → 重启助手。内核一直开着，网不断
3. 新助手 40 秒内没起来，或换到一半断电，整套退回旧文件，并在首页说明原因
4. 更新套件不会动的：`config.yaml`、`config/private/`、内核、网页面板、日志、备份、用量记录。`config/dns/` 只补缺的文件

## 内核是怎么换的

内核、面板、规则集各自单独更新，都在「更新中心」里点。内核这一步最要紧，分两段：

| 阶段 | 做什么 | 旧内核 |
| --- | --- | --- |
| 下载 | 直连不通走镜像，SHA-256 对不上就丢弃 | 照常上网 |
| 预检 | 新内核 `-v` 报的版本要对，再 `-t` 检查一遍现在的配置 | 照常上网 |
| 授权 | Windows 弹一次管理员确认，macOS 没给过免密授权时弹一次密码框；点了取消就什么都不变 | 照常上网 |
| 备份 | 旧内核复制到 `backup/kernel-<旧版本>/`，写下进度 `data/kernel-update/journal.json` | 照常上网 |
| 切换 | 停服务 → 改名换文件 → 起服务 | 断网几秒 |
| 确认 | 30 秒内 `/version`、`/configs` 要答得上来，版本要对，原来开着网卡接管的要还开着，再稳 3 秒 | 已换新 |
| 换回 | 上一步没过：停掉新的，换回旧的，起来，记下原因 | 恢复 |

换的过程由单独的进程做，助手自己退出、网页关掉都不影响。换到一半断电，下次助手起来会看到没做完的进度，接着换回旧内核。结果记在 `data/last-kernel-update.json`，最近两份旧内核留着，可以手动退回。
