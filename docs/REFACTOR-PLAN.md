# 重构方案（2026-12）

目标：更好用、更轻，但**不能弄坏一键导入和离线安装**（上一次整体重写就是因为这个被放弃的）。
所以这次不推倒重来，而是分几步、每步都能单独审阅和回退。

## 现状里的主要问题

| 问题 | 原因 |
| --- | --- |
| 只能导入一条 `https://` 订阅 | `import-subscription` 只认单行 http(s) 地址；`vless://`、`clash://install-config`、多条混合、base64 都不认。macOS 完全没有导入 |
| 换了机场订阅后香港组 / 美国组经常是空的 | 分组靠 `^HK-` / `^US-` 前缀，机场节点一般叫「🇭🇰 香港 01」；没前缀时只能整组取消过滤，分组就失去意义 |
| 切节点麻烦 | 只能开面板，在 3 个组之间来回点；没有「所有节点」和「自动选最快」 |
| 面板一直是安装那天的版本 | 安装时拉 latest，之后 `update.cmd` 不更新 `config\ui` |
| 托盘只能启停 / 切模式 | 看不到、也换不了节点 |

## 关键决定

1. **分享链接交给内核解析，不自己写转换器。**
   mihomo v1.19.32 的 proxy-provider 读到的内容不是 YAML 时，会自动按「分享链接 / base64 订阅」解析，
   支持 vless、vmess、trojan、ss、ssr、hysteria、hysteria2(hy2)、tuic、anytls、socks5、http(s) 代理等。
   所以套件只负责**识别和归类**粘贴进来的内容，把链接原样存进 `config/private/links.txt`，
   不用在 PowerShell 和 bash 里各维护一份上千行的转换器，内核升级时新协议也自动跟上。
   内核不认的（目前只有 `wireguard://`）提示改为粘贴 Clash 格式的节点。

2. **导入的节点放进单独的「导入源」，不碰原来的 `nodes`。**
   `config.yaml` 的 `proxy-providers` 下有一对标记 `# >>> imported-providers >>>` … `# <<< imported-providers <<<`，
   中间的内容每次由 `config/private/` 里的文件重新生成：
   - `links.txt` → 提供者 `links`（分享链接，一行一条）
   - `subscriptions.txt` → 每条额外订阅一个 `sub-xxxxxxxx`（http 提供者）
   - `import-xxxxxxxx.yaml` → 粘贴的 Clash 节点配置，各一个提供者
   私有文件是唯一的数据来源，标记中间随时可以重算；备份 / 回滚把这些文件一起带上。

3. **分组改成「按地区自动归类 + 所有节点 + 自动选择」。**
   - 香港组 / 美国组改用 `include-all-providers: true`，过滤从 `^HK-` 放宽为
     `(?i)^HK-|港|hong ?kong|🇭🇰|\bHK\b`（美国组同理），自建节点和常见机场命名都能归进去；
     订阅里一个都匹配不上时照旧取消过滤，避免整组变空。
   - 新增「全部节点」（手选，任意节点）和「自动选择」（url-test 选延迟最低）。
   - 「默认出口」= 香港组 / 美国组 / 全部节点 / 自动选择 / 直连，排序不变，老用户已选的不会变。
   - AI 规则仍然固定走美国组。
   老的 `config.yaml` 不会被 `update.cmd` 覆盖，第一次运行导入时自动迁移（只改认得出的出厂写法，改过的保持原样并提示）。

4. **单条订阅链接的行为保持不变。** 只粘贴一条 `https://` 或 `clash://install-config?url=…` 时，
   仍走原来的「切换为在线订阅」流程（面板下载的一键导入文件不受影响）；已有订阅时会问「替换」还是「追加」。

5. **面板跟上上游。** 新增 `update-panel.cmd`（macOS `update-panel.command`）：下载最新 zashboard，
   先解压到临时目录、确认有 `index.html` 再整体替换 `config/ui`，旧版本留在 `backup/ui-previous` 可退回。
   zashboard v3.30 起在 `127.0.0.1:9097/ui` 打开会自动连同源后端，不再预填 9090。

6. **托盘直接切节点。** 托盘菜单新增「节点」一节：每个分组一行，显示当前节点；点开是该组的节点列表
   （延迟、当前打勾），点一下就切，也可以一键测速。另加「导入节点 / 订阅」和「更新面板」入口。

## 分步

| 步骤 | 内容 | 状态 |
| --- | --- | --- |
| 1 | 导入（Windows）：识别 / 归类、导入源、分组迁移、回滚；`update-panel`；测试 | 本 PR |
| 2 | 托盘：节点子菜单、测速、导入与更新面板入口、外观细节 | 本 PR |
| 3a | macOS：`import.command`（核心 `import-lib.js`，node 单元测试 + CI 真机跑）、`update-panel.command` | 本 PR |
| 3b | macOS 菜单栏切节点（MihomoBar.swift） | 下一个 PR |
| 4 | 精简：`common.ps1`（1700+ 行）按「输出 / 配置文本 / 服务 / 订阅导入」拆文件，删掉只为旧版兼容的分支 | 之后单独做，先有测试再拆 |

第 4 步故意放最后：拆大文件本身不增加功能，却最容易引入回归，先把新功能和测试落稳再动。
