# 发布新版

装好的套件每 12 小时看一次最新的 Release。**一旦发布，用户那边就会弹出「有新版」**，更不更新由他们选。

## 第一次发布前：准备签名私钥（只做一次）

更新包可能经镜像下载，所以装好的套件只认签过名的更新。私钥只有你有，丢了就没法再给老用户推更新。

1. 生成：Windows 运行 `powershell -ExecutionPolicy Bypass -File .github\release\new-signing-key.ps1`（结果在剪贴板里）；macOS / Linux 运行 `bash .github/release/new-signing-key.sh`
2. 先存一份到密码管理器
3. 打开仓库 **Settings → Secrets and variables → Actions → New repository secret**，名字填 `KIT_SIGNING_KEY`，值粘贴进去
4. 发布完第一版后，把运行记录里打印的公钥存成 `kit/release-key.pub` 提交。以后私钥要是填错，发布会直接失败，不会把老用户甩掉

## 每次发布

1. 把 `CHANGELOG.md` 的「未发布」改成 `## 1.2.0 - 日期`，内容会原样显示在用户的「有新版」里
2. 改 `VERSION`（要和标签一致）
3. 合进 `main`，推送标签 `v1.2.0`（或在 Actions 页手动运行 Release）

`release.yml` 会编译助手（Windows、macOS 两种芯片）、打两个 zip、生成 `SHA256SUMS.txt` 和签过名的 `update.json`，一起放进 Release。

注意：1.1.1 及更早版本的 `update.cmd` 看的是 `main` 上的 `VERSION`，所以 **`main` 上的 `VERSION` 一改，老用户就能更新到**，改它和打标签要一起做。这些老版本更新后还没有助手，再双击一次 `update.cmd` 或 `kit.cmd` 就会装上。

## 用户那边会发生什么

1. 托盘 / 菜单栏和首页提示有新版，可以「现在更新」「三天后再说」「跳过这一版」，也能在设置里关掉自动检查
2. 选了更新：下载 → 核对签名和摘要 → 新程序先试跑 → 备份旧文件到 `backup/update-<旧版本>` → 换文件 → 重启助手。内核一直开着，网不断
3. 新助手 40 秒内没起来，或换到一半断电，整套退回旧文件，并在首页说明原因
4. 不会动的：`config.yaml`、`config/private/`、内核、网页面板、日志、备份、用量记录。`config/dns/` 只补缺的文件
