// MihomoBar.swift — mihomo 菜单栏管家（Windows 托盘管家 v3 的 macOS 版）
// 单文件 Swift + AppKit 菜单栏程序，由 Xcode 命令行工具自带的 swiftc 编译（Swift 5.5 语法，macOS 12+，无外部依赖）。
// 编译与部署见同目录 build.sh / README.md。
//
// 功能契约与 Windows 托盘一致：
//   · 顶部色块：当前出口、延迟和经过的线路（从 external-controller API 读取，密钥取自 config.yaml），右边是启停开关
//   · 代理模式：一排分段（规则 / 全局 / 直连），调 proxy-mode.sh 热切换并写回配置
//   · 启停 / 重启代理：免密（build.sh 写入的 sudoers 白名单），未授权时退回系统密码框
//   · 打开面板（⌥ 点击图标直达）、详细状态报告（终端里跑 status.command）、退出（内核不受影响）
//   · 状态变化发系统通知；图标为模板图，自动适配深浅色菜单栏：运行中=完整图标，停止=淡色、中间断开
//   · 节点：每个可手选的分组一行，点开是节点列表（当前打勾、右侧延迟），点一下就切；可测速（与 Windows 托盘 v3.2 一致）
//   · 导入订阅 / 节点、自建节点（自己的 IP / 落地，可选前置）：原生窗口，保存走 import.sh / custom-node.sh 同一套规则
//   · 更新面板、状态报告：在终端里跑对应的 .command

import AppKit
import SwiftUI
import UserNotifications

// ═══════════════════════════ 配置 ═══════════════════════════
enum Config {
    static let label = "com.mihomo-kit.mihomo"
    static let daemonPlist = "/Library/LaunchDaemons/com.mihomo-kit.mihomo.plist"
    static let apiFallback = "127.0.0.1:9097"

    // 出口显示从哪个策略组开始解析；留空 = 自动（rule 模式取 MATCH 规则指向的组，global 模式取 GLOBAL）
    static let exitGroup = ""

    static let pollInterval: TimeInterval = 3        // 服务状态轮询间隔
    static let exitRefreshSec: TimeInterval = 15     // 出口节点刷新间隔
    static let serviceTimeoutSec: TimeInterval = 20  // 启停等待上限

    // 套件根目录：build.sh 写进 Info.plist 的 MihomoKitRoot；没有则按 <根>/macos/menubar/MihomoBar.app 推算
    static let kitRoot: String = {
        if let s = Bundle.main.object(forInfoDictionaryKey: "MihomoKitRoot") as? String, !s.isEmpty, !s.hasPrefix("__") {
            return s
        }
        return Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().path
    }()
    static var configFile: String { return kitRoot + "/config/config.yaml" }
    static var privDir: String { return kitRoot + "/config/private" }
    static var statusCommand: String { return kitRoot + "/macos/status.command" }
    static var importCommand: String { return kitRoot + "/macos/import.command" }
    static var customNodeCommand: String { return kitRoot + "/macos/custom-node.command" }
    static var updatePanelCommand: String { return kitRoot + "/macos/update-panel.command" }
    static var scriptsDir: String { return kitRoot + "/macos/scripts" }
    static var helperBin: String { return kitRoot + "/bin/kit" }
    static let helperRefreshSec: TimeInterval = 60
    static let delayTestUrl = "https://www.gstatic.com/generate_204"
}

// 菜单尺寸（pt）：顶部色块的宽度就是菜单宽度；提示文字用右对齐制表位贴到右边。
// 图标、子菜单箭头各占多宽随 macOS 版本变，所以启动时量一次：每种行取「不把菜单撑宽」的最大制表位
enum Layout {
    static let menuWidth: CGFloat = 316

    static func hintTab(icon: Bool, submenu: Bool) -> CGFloat { return tabs[(icon ? 1 : 0) + (submenu ? 2 : 0)] }

    private static let tabs: [CGFloat] = (0..<4).map { k in
        var lo = 150, hi = 320
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if width(CGFloat(mid), icon: k & 1 == 1, submenu: k & 2 == 2) <= menuWidth { lo = mid } else { hi = mid - 1 }
        }
        return CGFloat(lo)
    }

    private static func width(_ tab: CGFloat, icon: Bool, submenu: Bool) -> CGFloat {
        let m = NSMenu()
        let frame = NSMenuItem()
        frame.view = NSView(frame: NSRect(x: 0, y: 0, width: menuWidth, height: 4))
        m.addItem(frame)
        // 真实菜单里总有带图标、带子菜单的行，会影响别的行的缩进，量的时候也放上
        let other = NSMenuItem(title: "x", action: nil, keyEquivalent: "")
        other.image = Icons.symbol("cloud")
        other.submenu = NSMenu()
        m.addItem(other)
        let it = NSMenuItem(title: "x", action: nil, keyEquivalent: "")
        if icon { it.image = Icons.symbol("cloud") }
        if submenu { it.submenu = NSMenu() }
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .right, location: tab)]
        let s = NSMutableAttributedString(string: "节点", attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: p])
        s.append(NSAttributedString(string: "\t香港", attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .paragraphStyle: p]))
        it.attributedTitle = s
        m.addItem(it)
        return m.size.width
    }
}

// ═══════════════════════════ 日志 ═══════════════════════════
enum Log {
    static let path = NSHomeDirectory() + "/Library/Logs/mihomo-menubar.log"

    static func write(_ msg: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            h.write(data)
            h.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

// ═══════════════════════════ 外部命令 ═══════════════════════════
struct ProcResult {
    let status: Int32
    let out: String
    let err: String
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> ProcResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o
        p.standardError = e
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            return ProcResult(status: -1, out: "", err: error.localizedDescription)
        }
        // stderr 另起线程读，避免某一路写满管道互相卡死
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = e.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = o.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return ProcResult(status: p.terminationStatus,
                          out: String(decoding: outData, as: UTF8.self),
                          err: String(decoding: errData, as: UTF8.self))
    }
}

// ═══════════════════════════ 守护进程启停 ═══════════════════════════
enum ServiceState { case unknown, missing, stopped, starting, running, stopping }

enum ServiceOps {
    static let target = "system/" + Config.label

    enum Op { case enable, bootout, bootstrap }

    static func args(_ op: Op) -> [String] {
        switch op {
        case .enable: return ["enable", target]
        case .bootout: return ["bootout", target]
        case .bootstrap: return ["bootstrap", "system", Config.daemonPlist]
        }
    }

    static func query() -> ServiceState {
        if !FileManager.default.fileExists(atPath: Config.daemonPlist) { return .missing }
        let r = Shell.run("/bin/launchctl", ["print", target])
        if r.status != 0 {
            // 113 = 没加载（已停止）；其他错误（个别系统上普通用户读不到 system 域）再用 API 兜底
            if r.status == 113 || r.err.contains("Could not find service") { return .stopped }
            return MihomoApi.alive() ? .running : .unknown
        }
        switch jobState(r.out) {
        case "running": return .running
        case "spawn scheduled": return .starting
        default: return .stopped
        }
    }

    // launchctl print 第一层缩进（一个制表符）的 state = xxx
    static func jobState(_ text: String) -> String {
        let prefix = "\tstate = "
        for line in text.components(separatedBy: "\n") where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    static func isLoaded() -> Bool {
        return Shell.run("/bin/launchctl", ["print", target]).status == 0
    }

    // 返回 nil = 成功，否则为错误说明
    static func start() -> String? {
        if query() == .running { return nil }
        var ops: [Op] = [.enable]
        if isLoaded() { ops.append(.bootout) }   // 已加载但没在跑（崩溃退避中）：卸了重载
        ops.append(.bootstrap)
        if let err = perform(ops) { return "启动失败：" + err }
        return waitFor { query() == .running } ? nil : "等待服务启动超时，可查看「详细状态报告」。"
    }

    static func stop() -> String? {
        if !isLoaded() { return nil }
        if let err = perform([.bootout]) { return "停止失败：" + err }
        return waitFor { !isLoaded() } ? nil : "等待服务停止超时，可查看「详细状态报告」。"
    }

    static func restart() -> String? {
        var ops: [Op] = []
        if isLoaded() { ops.append(.bootout) }
        ops += [.enable, .bootstrap]
        if let err = perform(ops) { return "重启失败：" + err }
        return waitFor { query() == .running } ? nil : "等待服务重启超时，可查看「详细状态报告」。"
    }

    static func waitFor(_ cond: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(Config.serviceTimeoutSec)
        while Date() < deadline {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return cond()
    }

    // 先走 sudo -n（sudoers 白名单，免密）；没有授权时整批交给系统密码框，只问一次
    static func perform(_ ops: [Op]) -> String? {
        for (i, op) in ops.enumerated() {
            let r = Shell.run("/usr/bin/sudo", ["-n", "/bin/launchctl"] + args(op))
            if r.status != 0 && i == 0 && r.err.contains("password") {
                return performWithPrompt(ops)
            }
            switch op {
            case .bootout:
                // bootout 的返回码不可靠（有时报 5 但其实已卸载），以实际是否卸载为准
                if !waitFor({ !isLoaded() }) { return firstLine(r.err, "无法卸载守护进程") }
            case .bootstrap:
                if r.status != 0 && !isLoaded() { return firstLine(r.err, "无法加载守护进程") }
            case .enable:
                if r.status != 0 { return firstLine(r.err, "无法恢复开机自启") }
            }
        }
        return nil
    }

    static func performWithPrompt(_ ops: [Op]) -> String? {
        var parts: [String] = []
        for op in ops {
            let cmd = (["/bin/launchctl"] + args(op)).map { "'" + $0 + "'" }.joined(separator: " ")
            switch op {
            case .bootout:
                parts.append(cmd + " 2>/dev/null; i=0; while /bin/launchctl print '\(target)' >/dev/null 2>&1"
                             + " && [ $i -lt 40 ]; do sleep 0.5; i=$((i+1)); done")
            default:
                parts.append(cmd)
            }
        }
        let shell = parts.joined(separator: "; ")
        let script = "do shell script \"\(appleScriptEscape(shell))\" with administrator privileges"
            + " with prompt \"mihomo 菜单栏需要管理员权限来启停代理。\""
        let r = Shell.run("/usr/bin/osascript", ["-e", script])
        if r.status == 0 { return nil }
        if r.err.contains("-128") { return "已取消。" }
        return firstLine(r.err, "授权失败")
    }

    static func appleScriptEscape(_ s: String) -> String {
        return s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func firstLine(_ s: String, _ fallback: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? fallback : line
    }
}

// ═══════════════════════════ mihomo API ═══════════════════════════
struct ApiEndpoint {
    let base: String
    let port: String
    let secret: String
}

enum ApiError: Error { case bad }

enum MihomoApi {
    static var matchGroup: String?
    static var matchAt = Date.distantPast

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]   // 本机 API 绝不走系统代理
        c.timeoutIntervalForRequest = 2.5
        c.timeoutIntervalForResource = 2.5
        return URLSession(configuration: c)
    }()

    static let pathAllowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func endpoint() -> ApiEndpoint {
        let text = (try? String(contentsOfFile: Config.configFile, encoding: .utf8)) ?? ""
        var hostPort = configValue(text, "external-controller") ?? Config.apiFallback
        if hostPort.hasPrefix(":") { hostPort = "127.0.0.1" + hostPort }
        hostPort = hostPort.replacingOccurrences(of: "0.0.0.0", with: "127.0.0.1")
        let port = hostPort.components(separatedBy: ":").last ?? "9097"
        return ApiEndpoint(base: "http://" + hostPort, port: port, secret: configValue(text, "secret") ?? "")
    }

    // 与 common.ps1 的 Get-ConfigValue 同一条规则：顶格 key: 值（可带引号和行尾注释）
    static func configValue(_ text: String, _ key: String) -> String? {
        let pattern = "(?m)^" + NSRegularExpression.escapedPattern(for: key)
            + ":[ \\t]*\"?([^\"\\r\\n#]+?)\"?[ \\t]*(#.*)?$"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let v = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }

    static func panelURL() -> URL? {
        let ep = endpoint()
        if ep.secret.isEmpty || ep.secret.hasPrefix("__") { return nil }
        var c = URLComponents(string: ep.base + "/ui/")
        c?.queryItems = [URLQueryItem(name: "hostname", value: "127.0.0.1"),
                         URLQueryItem(name: "port", value: ep.port),
                         URLQueryItem(name: "secret", value: ep.secret)]
        return c?.url
    }

    static func alive() -> Bool {
        return (try? get(endpoint(), "/version")) != nil
    }

    // tunOff：首页里把代理关了，或改成了「系统代理」。内核还在跑，但不再接管全部流量，得让人看得出来
    struct Exit { var name: String?; var mode = ""; var chain: [String] = []; var tunOff = false }

    // 解析当前“默认出口”：MATCH 规则指向的组 → 沿 now 一路展开到具体节点
    static func resolveExit() throws -> Exit {
        let ep = endpoint()
        let configs = try get(ep, "/configs")
        let mode = str(configs, "mode").lowercased()
        let tunOff = (configs["tun"] as? [String: Any])?["enable"] as? Bool == false
        if mode == "direct" { return Exit(name: "DIRECT", mode: mode, chain: ["DIRECT"], tunOff: tunOff) }

        var start = Config.exitGroup
        if start.isEmpty {
            if mode == "global" { start = "GLOBAL" } else { start = try matchGroupName(ep) ?? "" }
        }
        if start.isEmpty { return Exit(name: nil, mode: mode, tunOff: tunOff) }

        var name = start
        var chain = [start]
        for _ in 0..<8 {
            let enc = name.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? name
            let group = try get(ep, "/proxies/" + enc)
            let now = str(group, "now")
            if now.isEmpty || now == name { break }
            name = now
            chain.append(name)
        }
        return Exit(name: name, mode: mode, chain: chain, tunOff: tunOff)
    }

    static func friendly(_ name: String?) -> String? {
        guard let n = name, !n.isEmpty else { return nil }
        if n == "DIRECT" { return "直连" }
        if n == "REJECT" { return "拒绝" }
        return n
    }

    static func matchGroupName(_ ep: ApiEndpoint) throws -> String? {
        if let g = matchGroup, Date().timeIntervalSince(matchAt) < 300 { return g }
        var found: String?
        let r = try get(ep, "/rules")
        if let rules = r["rules"] as? [[String: Any]] {
            for rule in rules where str(rule, "type").lowercased() == "match" {
                found = str(rule, "proxy")
            }
        }
        matchGroup = found
        matchAt = Date()
        return found
    }

    // 同步请求，只在后台线程调用
    static func get(_ ep: ApiEndpoint, _ path: String) throws -> [String: Any] {
        guard let url = URL(string: ep.base + path) else { throw ApiError.bad }
        var req = URLRequest(url: url)
        if !ep.secret.isEmpty { req.setValue("Bearer " + ep.secret, forHTTPHeaderField: "Authorization") }
        let sem = DispatchSemaphore(value: 0)
        var body: Data?
        var failure: Error?
        var code = 0
        session.dataTask(with: req) { d, r, e in
            body = d
            failure = e
            code = (r as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        sem.wait()
        if let e = failure { throw e }
        guard code == 200, let d = body,
              let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw ApiError.bad }
        return obj
    }

    static func str(_ d: [String: Any], _ key: String) -> String {
        if let v = d[key] { return "\(v)" }
        return ""
    }

    static func enc(_ name: String) -> String {
        return name.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? name
    }

    // 测速要等节点回话，单独一个超时长的会话
    static let slowSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 12
        return URLSession(configuration: c)
    }()

    // PUT / GET（不要回答内容）；内核回 2xx 返回 nil，否则返回给人看的原因。只在后台线程调用
    static func send(_ method: String, _ path: String, json: [String: Any]? = nil, slow: Bool = false) -> String? {
        let ep = endpoint()
        guard let url = URL(string: ep.base + path) else { return "地址不对" }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !ep.secret.isEmpty { req.setValue("Bearer " + ep.secret, forHTTPHeaderField: "Authorization") }
        if let j = json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: j)
        }
        let sem = DispatchSemaphore(value: 0)
        var failure: Error?
        var code = 0
        var body: Data?
        (slow ? slowSession : session).dataTask(with: req) { d, r, e in
            body = d
            failure = e
            code = (r as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        sem.wait()
        if let e = failure { return e.localizedDescription }
        if code >= 200 && code < 300 { return nil }
        if let d = body, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let m = o["message"] as? String { return m }
        return "内核返回 \(code)"
    }

    static func snapshot() throws -> ProxySnapshot {
        return ProxySnapshot.parse(try get(endpoint(), "/proxies"))
    }

    static func select(_ group: String, _ node: String) -> String? {
        return send("PUT", "/proxies/" + enc(group), json: ["name": node])
    }

    // 一台节点的延迟：>0 毫秒，0 = 连不上，-1 = 内核没在运行
    static func nodeDelay(_ name: String) -> Int {
        let u = Config.delayTestUrl.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? Config.delayTestUrl
        let err = send("GET", "/proxies/" + enc(name) + "/delay?timeout=5000&url=" + u, slow: true)
        if err == nil, let s = try? snapshot() { return max(0, s.delay(name)) }
        return alive() ? 0 : -1
    }

    static func testGroup(_ group: String) {
        let u = Config.delayTestUrl.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? Config.delayTestUrl
        _ = send("GET", "/group/" + enc(group) + "/delay?timeout=5000&url=" + u, slow: true)
    }
}

// ═══════════════════════════ 分组与节点快照（GET /proxies） ═══════════════════════════
struct ProxyGroupInfo {
    let name: String
    let type: String   // Selector / URLTest / Fallback / LoadBalance
    let now: String
    let all: [String]
    var hidden = false   // 配置里 hidden: true（比如自建节点的前置分组），菜单不列
}

struct ProxySnapshot {
    var groups: [String: ProxyGroupInfo] = [:]
    var delays: [String: Int] = [:]
    var order: [String] = []   // GLOBAL.all = 配置里的分组顺序

    static func parse(_ root: [String: Any]) -> ProxySnapshot {
        var s = ProxySnapshot()
        guard let map = root["proxies"] as? [String: Any] else { return s }
        for (k, v) in map {
            guard let p = v as? [String: Any] else { continue }
            if let all = p["all"] as? [Any] {
                s.groups[k] = ProxyGroupInfo(name: k, type: MihomoApi.str(p, "type"), now: MihomoApi.str(p, "now"),
                                             all: all.map { "\($0)" }, hidden: (p["hidden"] as? Bool) ?? false)
            }
            var d = -1
            if let h = p["history"] as? [[String: Any]], let last = h.last, let v = last["delay"] as? NSNumber { d = v.intValue }
            s.delays[k] = d
        }
        if let g = s.groups["GLOBAL"] { s.order = g.all }
        for k in s.groups.keys.sorted() where !s.order.contains(k) { s.order.append(k) }
        return s
    }

    // 菜单里列出的分组：可以手选的 select 组，按配置顺序，不含 GLOBAL
    func selectable() -> [String] {
        return order.filter { n in
            guard n != "GLOBAL", let g = groups[n] else { return false }
            return !g.hidden && g.type.lowercased() == "selector"
        }
    }

    // 最近一次测速：>0 毫秒，0 = 超时 / 失败，-1 = 还没测过
    func delay(_ name: String) -> Int { return delays[name] ?? -1 }
}

// ═══════════════════════════ 订阅：流量 / 到期 / 成员页 ═══════════════════════════
// 流量和到期是内核每次拉订阅时从响应头 subscription-userinfo 读的（GET /providers/proxies 里各订阅的 subscriptionInfo）；
// 订阅名称、成员页、更新间隔由 import.command 存在 config/private/<订阅名>.meta.json（import-lib.js）。
// ═══════════════════════════ 本机助手（bin/kit）的接口 ═══════════════════════════
// GET /api/updates：套件、内核、面板、规则集。菜单栏只关心：该提示哪几样、正在更新哪一样、上次成没成
struct KitUpdate {
    var items: [(id: String, latest: String)] = []   // 要提示的
    var working = ""        // 正在更新的那一样
    var doing = ""          // 它走到哪一步
    var needsRestore = false
    var parts: [String: [String: Any]] = [:]
    var busy: Bool { return !working.isEmpty }
    var text: String { return items.map { KitUpdate.short($0.id) + " " + $0.latest }.joined(separator: "、") }

    static func short(_ id: String) -> String {
        switch id { case "kernel": return "内核"; case "panel": return "面板"; case "rules": return "规则集"; default: return "套件" }
    }

    init(_ j: [String: Any]) {
        for c in j["components"] as? [[String: Any]] ?? [] {
            guard let id = c["id"] as? String else { continue }
            parts[id] = c
            let state = c["state"] as? String ?? "idle", latest = c["latest"] as? String ?? ""
            if working.isEmpty && state != "idle" && state != "checking" {
                working = id
                switch state {
                case "downloading": doing = "正在下载" + KitUpdate.short(id) + " \(c["progress"] as? Int ?? 0)%"
                case "testing": doing = "正在预检新内核…"
                case "confirming": doing = "等你在系统窗口里输密码"
                default: doing = (c["phase"] as? String) == "back" ? "正在换回旧内核…" : "正在换上新" + KitUpdate.short(id) + "…"
                }
            }
            if (c["last"] as? [String: Any])?["needs_restore"] as? Bool ?? false { needsRestore = true }
            if (c["notify"] as? Bool ?? false) && !latest.isEmpty { items.append((id, latest)) }
        }
    }

    // 刚更新完的那一样结果怎样，给通知用
    func result(_ id: String) -> (String, String)? {
        guard let c = parts[id] else { return nil }
        let n = KitUpdate.short(id)
        if let e = c["error"] as? String, !e.isEmpty { return (n + "没有更新", e) }
        guard let l = c["last"] as? [String: Any] else { return nil }
        if l["ok"] as? Bool ?? false {
            return (n + ((l["kind"] as? String) == "rollback" ? "已退回" : "已更新"), "现在是 " + (l["to"] as? String ?? ""))
        }
        return (n + ((l["rolled_back"] as? Bool ?? false) ? "没更新成，已自动换回原来的" : "没更新成"), l["error"] as? String ?? "")
    }
}

enum KitHelper {
    static var installed: Bool { return FileManager.default.isExecutableFile(atPath: Config.helperBin) }

    static func endpoint() -> ApiEndpoint? {
        guard let d = FileManager.default.contents(atPath: Config.kitRoot + "/data/endpoint.json"),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let port = j["port"] as? Int,
              let tok = try? String(contentsOfFile: Config.kitRoot + "/data/token", encoding: .utf8) else { return nil }
        return ApiEndpoint(base: "http://127.0.0.1:\(port)", port: "\(port)",
                           secret: tok.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // 只在后台线程调用。成功返回 (回包, nil)，否则 (nil, 给人看的原因)
    static func call(_ method: String, _ path: String, _ json: [String: Any]? = nil) -> ([String: Any]?, String?) {
        guard let ep = endpoint(), let url = URL(string: ep.base + path) else { return (nil, "助手没在运行") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer " + ep.secret, forHTTPHeaderField: "Authorization")
        if let j = json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: j)
        }
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any]?, err: String?
        MihomoApi.slowSession.dataTask(with: req) { d, r, e in
            let j = d.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            if let e = e { err = e.localizedDescription }
            else if (r as? HTTPURLResponse)?.statusCode == 200 { out = j ?? [:] }
            else { err = (j?["error"] as? [String: Any])?["message"] as? String ?? "助手没有接受" }
            sem.signal()
        }.resume()
        sem.wait()
        return (out, err)
    }

    static func update() -> KitUpdate? { return call("GET", "/api/updates").0.map { KitUpdate($0) } }
}

struct SubInfo {
    let name: String          // proxy-provider 名（sub-xxxxxxxx）
    let title: String
    let hasUsage: Bool
    let used: Int64
    let total: Int64
    let expire: Int64         // Unix 秒，0 = 不过期
    let webPage: URL?
}

enum Subs {
    static let slowSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 30   // 订阅服务器慢时拉取要一会儿
        c.timeoutIntervalForResource = 30
        return URLSession(configuration: c)
    }()

    // subscriptions.txt 里有 http(s) 链接才显示「订阅」菜单
    static func hasAny() -> Bool {
        guard let t = try? String(contentsOfFile: Config.privDir + "/subscriptions.txt", encoding: .utf8) else { return false }
        return t.components(separatedBy: .newlines).contains { l in
            let s = l.trimmingCharacters(in: .whitespaces).lowercased()
            return s.hasPrefix("https://") || s.hasPrefix("http://")
        }
    }

    static func num(_ d: [String: Any], _ key: String) -> Int64 {
        let v = d[key] ?? d[key.prefix(1).lowercased() + key.dropFirst()]
        if let n = v as? NSNumber { return max(0, n.int64Value) }
        if let s = v as? String, let n = Int64(s) { return max(0, n) }
        return 0
    }

    static func meta(_ name: String) -> [String: Any] {
        let path = Config.privDir + "/" + name + ".meta.json"
        guard let d = FileManager.default.contents(atPath: path), d.count < 64 * 1024,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    // 成员页只认 https、没有账号密码、没有空白和引号
    static func safeWebPage(_ raw: String) -> URL? {
        if raw.isEmpty || raw.count > 512 || !raw.hasPrefix("https://") { return nil }
        let bad = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "\"'<>`\\"))
        if raw.rangeOfCharacter(from: bad) != nil { return nil }
        guard let u = URL(string: raw), u.scheme == "https", let h = u.host, !h.isEmpty, u.user == nil, u.password == nil else { return nil }
        return u
    }

    static func fetch() -> [SubInfo] {
        guard let all = try? MihomoApi.get(MihomoApi.endpoint(), "/providers/proxies"),
              let provs = all["providers"] as? [String: Any] else { return [] }
        var out: [SubInfo] = []
        for name in provs.keys.sorted() where name.hasPrefix("sub-") {
            guard let p = provs[name] as? [String: Any] else { continue }
            let m = meta(name)
            var title = (m["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = m["host"] as? String ?? name }
            let info = p["subscriptionInfo"] as? [String: Any]
            out.append(SubInfo(name: name, title: String(title.prefix(40)), hasUsage: info != nil,
                               used: info.map { num($0, "Upload") + num($0, "Download") } ?? 0,
                               total: info.map { num($0, "Total") } ?? 0,
                               expire: info.map { num($0, "Expire") } ?? 0,
                               webPage: safeWebPage(m["web_page_url"] as? String ?? "")))
        }
        return out
    }

    // PUT /providers/proxies/{name}：内核马上重新拉订阅（节点、流量、到期都会更新）。返回出错说明
    static func update(_ names: [String]) -> String? {
        let ep = MihomoApi.endpoint()
        for n in names {
            let enc = n.addingPercentEncoding(withAllowedCharacters: MihomoApi.pathAllowed) ?? n
            guard let url = URL(string: ep.base + "/providers/proxies/" + enc) else { return "地址不对" }
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            if !ep.secret.isEmpty { req.setValue("Bearer " + ep.secret, forHTTPHeaderField: "Authorization") }
            let sem = DispatchSemaphore(value: 0)
            var err: String?
            slowSession.dataTask(with: req) { d, r, e in
                if let e = e { err = e.localizedDescription }
                else if let code = (r as? HTTPURLResponse)?.statusCode, code >= 300 {
                    let msg = d.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    err = "内核返回 \(code)" + (msg.isEmpty ? "" : "：" + msg.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                sem.signal()
            }.resume()
            sem.wait()
            if let e = err { return e }
        }
        return nil
    }

    // 和面板一致：1 GB = 10^9 字节
    static func bytes(_ v: Int64) -> String {
        let b = Double(max(0, v))
        if b >= 1e12 { return String(format: "%.2f TB", b / 1e12) }
        if b >= 1e9 { return String(format: "%.1f GB", b / 1e9) }
        if b >= 1e6 { return String(format: "%.1f MB", b / 1e6) }
        if b >= 1e3 { return String(format: "%.0f KB", b / 1e3) }
        return String(format: "%.0f B", b)
    }

    static func usedLine(_ s: SubInfo) -> String {
        return s.total > 0 ? "已用 " + bytes(s.used) + " / 共 " + bytes(s.total) : "已用 " + bytes(s.used)
    }

    static func leftHint(_ s: SubInfo) -> String? {
        if s.total <= 0 { return nil }
        return s.used >= s.total ? "已用完" : "剩 " + bytes(s.total - s.used)
    }

    static func expireLine(_ s: SubInfo) -> String? {
        if s.expire <= 0 { return nil }
        let at = Date(timeIntervalSince1970: TimeInterval(s.expire))
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: at)).day ?? 0
        if days < 0 { return f.string(from: at) + " 已到期" }
        if days == 0 { return f.string(from: at) + " 到期\t今天" }
        return f.string(from: at) + " 到期\t还有 \(days) 天"
    }
}

// ═══════════════════════════ 通知 ═══════════════════════════
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var authorized = false

    func setup() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert]) { granted, err in
            DispatchQueue.main.async { self.authorized = granted }
            if let e = err { Log.write("通知授权失败：\(e.localizedDescription)") }
        }
    }

    func post(_ title: String, _ body: String) {
        if authorized {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req) { err in
                if err != nil { self.fallback(title, body) }
            }
        } else {
            fallback(title, body)
        }
    }

    // 未授权通知时退回 AppleScript 通知（显示为“脚本编辑器”）
    func fallback(_ title: String, _ body: String) {
        let esc = ServiceOps.appleScriptEscape
        let script = "display notification \"\(esc(body))\" with title \"\(esc(title))\""
        DispatchQueue.global(qos: .utility).async { Shell.run("/usr/bin/osascript", ["-e", script]) }
    }

    // 菜单栏程序常处于“前台”，默认不弹横幅；这里要求照常显示
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

// ═══════════════════════════ 外观：「线路图」═══════════════════════════
// 和 Windows 托盘（tray/MihomoTray.cs 的 KitArt）同一套；颜色来自 assets/palette.json
extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

enum Brand {
    static let on = NSColor(rgb: 0x1F2126)
    static let ink = NSColor(rgb: 0xFFFFFF)          // 压在 on 上面的字和线
    static let off = NSColor(name: nil) { a in
        return NSColor(rgb: a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0x44474F : 0x5F646E)
    }
    static let terminus = NSColor(rgb: 0xFF7A1A)
    static let fill = dynamic(light: 0x1F2126, dark: 0xFF7A1A)     // 按钮、开关
    static let onFill = dynamic(light: 0xFFFFFF, dark: 0x231000)
    static let accent = dynamic(light: 0xB8430A, dark: 0xFF9A52)   // 强调文字

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        return NSColor(name: nil) { a in NSColor(rgb: a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) }
    }
}

enum Icons {
    // 菜单栏模板图：和 assets/icon/app.svg 同一条「m 形线路」（512 网格）。运行中连到终点站；停止时右边断开、终点空心、变淡
    static func make(running: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let s = rect.width / 512.0
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { return NSPoint(x: x * s, y: y * s) }
            NSColor.black.withAlphaComponent(running ? 1 : 0.55).set()
            let m = NSBezierPath()
            m.lineWidth = 62 * s
            m.lineCapStyle = .round
            m.lineJoinStyle = .round
            m.move(to: p(62, 424))
            m.line(to: p(62, 184))
            m.appendArc(withCenter: p(150, 184), radius: 88 * s, startAngle: 180, endAngle: 0)
            m.line(to: p(238, 424))
            m.move(to: p(238, 184))
            m.appendArc(withCenter: p(326, 184), radius: 88 * s, startAngle: 180, endAngle: 0)
            m.line(to: p(414, running ? 400 : 230))
            m.stroke()
            let r: CGFloat = running ? 76 : 54
            let dot = NSBezierPath(ovalIn: NSRect(x: (414 - r) * s, y: (400 - r) * s, width: 2 * r * s, height: 2 * r * s))
            if running { dot.fill() } else { dot.lineWidth = 44 * s; dot.stroke() }
            return true
        }
        img.isTemplate = true
        return img
    }

    static func symbol(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        img?.isTemplate = true
        return img
    }
}

// 顶部色块：小字状态、出口名、线路条，可选右边一个开关。菜单里是一张圆角卡片，窗口里铺满
final class HeaderView: NSView {
    var onToggle: (() -> Void)?
    var toggle: Bool? { didSet { needsDisplay = true } }   // nil = 不画开关
    var enabled = true { didSet { needsDisplay = true } }
    let card: Bool
    private var small = "", title = "", stops: [String] = [], live = false, pending = false
    private var hot = false

    init(card: Bool = true) {
        self.card = card
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.menuWidth, height: card ? 112 : 104))
        autoresizingMask = [.width]
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { return true }

    func set(small: String, title: String, stops: [String], live: Bool, pending: Bool = false) {
        self.small = small; self.title = title; self.stops = stops; self.live = live; self.pending = pending
        setAccessibilityLabel(small + "，" + title)
        needsDisplay = true
    }

    private var plate: NSRect { return card ? NSRect(x: 6, y: 2, width: bounds.width - 12, height: 104) : bounds }
    private var switchRect: NSRect { let b = plate; return NSRect(x: b.maxX - 16 - 40, y: b.minY + 20, width: 40, height: 23) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    }
    private func hover(_ on: Bool) { if on != hot { hot = on; needsDisplay = true } }
    private func hits(_ e: NSEvent) -> Bool { return toggle != nil && enabled && switchRect.insetBy(dx: -8, dy: -8).contains(convert(e.locationInWindow, from: nil)) }
    override func mouseMoved(with e: NSEvent) { hover(hits(e)) }
    override func mouseExited(with e: NSEvent) { hover(false) }
    override func mouseUp(with e: NSEvent) { if hits(e) { onToggle?() } }

    private func text(_ s: String, _ font: NSFont, _ color: NSColor, _ r: NSRect, _ align: NSTextAlignment = .left) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        p.alignment = align
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }

    override func draw(_ dirty: NSRect) {
        let b = plate
        let back = live ? Brand.on : Brand.off
        back.setFill()
        NSBezierPath(roundedRect: b, xRadius: card ? 9 : 0, yRadius: card ? 9 : 0).fill()
        let ink = live ? Brand.ink : NSColor.white
        let soft = ink.withAlphaComponent(0.8), left = b.minX + 16
        var right = b.maxX - 16

        if let on = toggle {
            let r = switchRect
            right = r.minX - 12
            if hot { ink.withAlphaComponent(0.22).setFill(); NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: -4), xRadius: 16, yRadius: 16).fill() }
            ink.withAlphaComponent(on ? (enabled ? 1 : 0.6) : 0.18).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            if !on {
                ink.withAlphaComponent(0.55).setStroke()
                let o = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: r.height / 2, yRadius: r.height / 2)
                o.lineWidth = 1.5
                o.stroke()
            }
            (on ? back : soft).setFill()
            let d = r.height - 9
            NSBezierPath(ovalIn: NSRect(x: on ? r.maxX - 4.5 - d : r.minX + 4.5, y: r.minY + 4.5, width: d, height: d)).fill()
        }

        var sx = left
        if pending {
            Brand.terminus.setFill()
            NSBezierPath(ovalIn: NSRect(x: left, y: b.minY + 16, width: 7, height: 7)).fill()
            sx += 12
        }
        text(small, .systemFont(ofSize: 11), soft, NSRect(x: sx, y: b.minY + 12, width: right - sx, height: 16))
        text(title, .systemFont(ofSize: 18, weight: .semibold), ink, NSRect(x: left, y: b.minY + 28, width: right - left, height: 26))
        if stops.count >= 2 { route(NSRect(x: left, y: b.minY + 66, width: b.width - 32, height: 34)) }
    }

    // 线路条：一条线，每站一个点，站名在线下面；最后一站是出口（实心）。没接通时画虚线、终点空心
    private func route(_ r: NSRect) {
        let n = stops.count, rr: CGFloat = 4, end: CGFloat = 5.5, y = r.minY + end + 1
        let x0 = r.minX + rr, x1 = r.maxX - end, step = (x1 - x0) / CGFloat(n - 1)
        let ink = live ? Brand.ink : NSColor.white
        let line = ink.withAlphaComponent(live ? 0.92 : 0.55), back = live ? Brand.on : Brand.off
        let l = NSBezierPath()
        l.lineWidth = 2.5
        if !live { l.setLineDash([4, 4], count: 2, phase: 0) }
        l.move(to: NSPoint(x: x0, y: y))
        l.line(to: NSPoint(x: x1, y: y))
        line.setStroke()
        l.stroke()
        for i in 0..<n {
            let last = i == n - 1, x = x0 + step * CGFloat(i), c = last ? end : rr
            back.setFill()
            NSBezierPath(ovalIn: NSRect(x: x - c - 2, y: y - c - 2, width: (c + 2) * 2, height: (c + 2) * 2)).fill()
            let o = NSRect(x: x - c, y: y - c, width: c * 2, height: c * 2)
            if last && live { Brand.terminus.setFill(); NSBezierPath(ovalIn: o).fill() }
            else {
                let ring = NSBezierPath(ovalIn: o.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                line.setStroke()
                ring.stroke()
            }
            let w = n == 2 ? step * 0.5 : i == 0 || last ? step * 0.62 : step * 0.94
            let lr = NSRect(x: i == 0 ? r.minX : last ? r.maxX - w : x - w / 2, y: y + end + 4, width: w, height: 16)
            text(stops[i], .systemFont(ofSize: 11, weight: last ? .medium : .regular), last ? ink : ink.withAlphaComponent(0.8), lr,
                 i == 0 ? .left : last ? .right : .center)
        }
    }
}

// 菜单里的「规则 / 全局 / 直连」分段
final class ModeView: NSView {
    var onPick: ((String) -> Void)?
    private let keys = ["rule", "global", "direct"]
    private let seg = NSSegmentedControl(labels: ["规则", "全局", "直连"], trackingMode: .selectOne, target: nil, action: nil)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.menuWidth, height: 38))
        autoresizingMask = [.width]
        seg.target = self
        seg.action = #selector(pick)
        seg.segmentDistribution = .fillEqually
        seg.setAccessibilityLabel("代理模式")
        seg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(seg)
        NSLayoutConstraint.activate([
            seg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            seg.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            seg.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ mode: String, enabled: Bool) {
        seg.isEnabled = enabled
        seg.selectedSegment = keys.firstIndex(of: mode) ?? -1
    }

    @objc private func pick() { if seg.selectedSegment >= 0 { onPick?(keys[seg.selectedSegment]) } }
}

// ═══════════════════════════ 跑套件脚本 ═══════════════════════════
enum KitScript {
    // 脚本输出里的一行：去掉颜色码，拆出 [OK] / [注意] / [失败]
    static func lines(_ r: ProcResult) -> [(tone: String, text: String)] {
        var out: [(tone: String, text: String)] = []
        for raw in (r.out + "\n" + r.err).components(separatedBy: "\n") {
            let l = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("==") { continue }
            for (tag, tone) in [("[OK]", "ok"), ("[注意]", "warn"), ("[失败]", "bad")] where l.hasPrefix(tag) {
                out.append((tone, String(l.dropFirst(tag.count)).trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    static func failure(_ r: ProcResult) -> String {
        let bad = lines(r).filter { $0.tone == "bad" }.map { $0.text }
        return bad.isEmpty ? ServiceOps.firstLine(r.err, "没有成功，详见 logs/scripts 里的记录") : bad.joined(separator: "\n")
    }

    // 内容里可能有密码：写进只有自己能读的临时文件，用完就删
    static func withFile(_ data: Data, _ run: (String) -> ProcResult) -> ProcResult {
        let path = NSTemporaryDirectory() + "mihomo-kit-" + UUID().uuidString
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            return ProcResult(status: -1, out: "", err: "写不了临时文件")
        }
        defer { try? FileManager.default.removeItem(atPath: path) }
        return run(path)
    }

    static func js(_ args: [String]) -> ProcResult {
        return Shell.run("/usr/bin/osascript", ["-l", "JavaScript", Config.scriptsDir + "/import-lib.js"] + args)
    }
}

struct HeaderBox: NSViewRepresentable {
    let small: String, title: String, stops: [String], live: Bool
    func makeNSView(context: Context) -> HeaderView { return HeaderView(card: false) }
    func updateNSView(_ v: HeaderView, context: Context) { v.set(small: small, title: title, stops: stops, live: live) }
}

// 菜单栏程序没有程序坞图标：开窗口时临时变成普通程序（能切换、能粘贴），全关了再变回去
final class KitWindow: NSObject, NSWindowDelegate {
    static var open: [String: KitWindow] = [:]
    let window: NSWindow
    let key: String

    static func show<V: View>(_ key: String, _ title: String, _ size: NSSize, _ view: () -> V) {
        if let w = open[key] { w.window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let w = KitWindow(key, title, size, NSHostingView(rootView: view()))
        open[key] = w
        NSApp.setActivationPolicy(.regular)
        installEditMenu()
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    init(_ key: String, _ title: String, _ size: NSSize, _ content: NSView) {
        self.key = key
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: size.width * 0.8, height: size.height * 0.7)
        window.contentView = content
        window.delegate = self
    }

    static func close(_ key: String) { open[key]?.window.close() }

    func windowWillClose(_ n: Notification) {
        let k = key
        DispatchQueue.main.async {
            KitWindow.open[k] = nil
            if KitWindow.open.isEmpty { NSApp.setActivationPolicy(.accessory) }
        }
    }

    // 没有主菜单的程序里 ⌘C / ⌘V / ⌘W 不起作用，补一份最小的
    static func installEditMenu() {
        if NSApp.mainMenu != nil { return }
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        let appMenu = NSMenu(), edit = NSMenu(title: "编辑")
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        appItem.submenu = appMenu
        editItem.submenu = edit
        main.addItem(appItem)
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

// ═══════════════════════════ 自建节点窗口 ═══════════════════════════
// 字段和规则与 Windows 版、custom-node.sh 相同；这里只管界面，检查、写配置、热加载都交给 custom-node.sh --json-file
struct NodeField {
    let key: String, label: String
    var kind = "text"            // text / secret / list / combo / check
    var items: [String] = []
    var cue = ""
}

enum NodeSchema {
    static let types: [(key: String, label: String, fields: [String])] = [
        ("ss", "Shadowsocks（含 SS-2022）", ["password", "cipher"]),
        ("vless", "VLESS（含 Reality）", ["uuid", "sni", "flow", "realityKey", "realityShortId", "fingerprint", "network", "path", "hostHeader", "tls", "insecure"]),
        ("trojan", "Trojan", ["password", "sni", "fingerprint", "network", "path", "hostHeader", "insecure"]),
        ("hysteria2", "Hysteria2", ["password", "sni", "obfsPassword", "insecure"]),
        ("tuic", "TUIC v5", ["uuid", "password", "sni", "insecure"]),
        ("anytls", "AnyTLS", ["password", "sni", "fingerprint", "insecure"]),
        ("vmess", "VMess", ["uuid", "sni", "network", "path", "hostHeader", "tls", "insecure"]),
        ("socks5", "SOCKS5（家宽 / 落地常用）", ["username", "password", "tls", "insecure"]),
        ("http", "HTTP 代理", ["username", "password", "sni", "tls", "insecure"]),
        ("wireguard", "WireGuard", ["wgPrivateKey", "wgPublicKey", "wgPresharedKey", "wgIp", "wgIpv6", "mtu"]),
    ]
    static let fields: [NodeField] = [
        NodeField(key: "uuid", label: "UUID", kind: "secret"),
        NodeField(key: "username", label: "用户名"),
        NodeField(key: "password", label: "密码", kind: "secret"),
        NodeField(key: "cipher", label: "加密方式", kind: "list", items: ["2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm",
            "2022-blake3-chacha20-poly1305", "aes-128-gcm", "aes-256-gcm", "chacha20-ietf-poly1305"]),
        NodeField(key: "sni", label: "SNI（伪装域名）"),
        NodeField(key: "flow", label: "流控 flow", kind: "list", items: ["", "xtls-rprx-vision"]),
        NodeField(key: "realityKey", label: "Reality 公钥"),
        NodeField(key: "realityShortId", label: "Reality Short ID"),
        NodeField(key: "fingerprint", label: "TLS 指纹", kind: "list", items: ["", "chrome", "firefox", "safari", "edge", "ios", "random"]),
        NodeField(key: "network", label: "传输方式", kind: "list", items: ["tcp", "ws", "grpc"]),
        NodeField(key: "path", label: "路径 / gRPC 服务名"),
        NodeField(key: "hostHeader", label: "WS Host"),
        NodeField(key: "obfsPassword", label: "混淆密码（可空）", kind: "secret"),
        NodeField(key: "wgPrivateKey", label: "本机私钥", kind: "secret"),
        NodeField(key: "wgPublicKey", label: "对端公钥"),
        NodeField(key: "wgPresharedKey", label: "预共享密钥（可空）", kind: "secret"),
        NodeField(key: "wgIp", label: "本机地址", cue: "10.0.0.2"),
        NodeField(key: "wgIpv6", label: "本机 IPv6（可空）"),
        NodeField(key: "mtu", label: "MTU（可空）"),
        NodeField(key: "tls", label: "启用 TLS", kind: "check"),
        NodeField(key: "insecure", label: "跳过证书校验（自签证书才开）", kind: "check"),
    ]
    static func typeLabel(_ k: String) -> String { return types.first { $0.key == k }?.label ?? k }
    static func shown(_ type: String) -> [NodeField] {
        let want = types.first { $0.key == type }?.fields ?? []
        return fields.filter { want.contains($0.key) }
    }
}

final class NodeModel: ObservableObject {
    @Published var nodes: [[String: String]] = []
    @Published var delays: [String: Int] = [:]
    @Published var form: [String: String] = ["type": "ss"]
    @Published var editing: Int?
    @Published var groups: [String] = []
    @Published var status = "填好后点「保存并生效」。"
    @Published var tone = "dim"
    @Published var busy = false

    func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = KitScript.js(["custom-json", Config.kitRoot]), g = KitScript.js(["groups", Config.kitRoot])
            let list = NodeModel.parse(r.out)
            let snap = try? MihomoApi.snapshot()
            DispatchQueue.main.async {
                self.groups = g.out.components(separatedBy: "\n").filter { !$0.isEmpty && $0 != "默认出口" }
                self.nodes = list
                for n in list { if let name = n["name"], let d = snap?.delay(name), d >= 0 { self.delays[name] = d } }
                if r.status != 0 { self.say("读不了 config/private/custom-nodes.json", "bad") }
                if !list.isEmpty { self.pick(0) }
            }
        }
    }

    static func parse(_ text: String) -> [[String: String]] {
        guard let d = text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let list = o["nodes"] as? [[String: Any]] else { return [] }
        return list.map { n in
            n.mapValues { v in
                if let b = v as? NSNumber, CFGetTypeID(b) == CFBooleanGetTypeID() { return b.boolValue ? "true" : "" }
                return "\(v)"
            }
        }
    }

    func say(_ s: String, _ t: String) { status = s; tone = t }
    func pick(_ i: Int) { editing = i; form = nodes[i]; say("改好后点「保存并生效」。", "dim") }
    func startNew() { editing = nil; form = ["type": "ss"]; say("填好后点「保存并生效」。", "dim") }
    var dialers: [String] {
        let me = editing.map { nodes[$0]["name"] ?? "" } ?? ""
        return groups + nodes.filter { ($0["dialer"] ?? "").isEmpty && $0["name"] != me }.compactMap { $0["name"] }
    }

    // 只留当前类型用得上的字段；下拉没动过的取第一项
    func cleaned() -> [String: String] {
        let type = form["type"] ?? "ss"
        var n: [String: String] = ["type": type]
        for k in ["name", "server", "port", "dialer"] { n[k] = (form[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        for f in NodeSchema.shown(type) {
            var v = (form[f.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty && f.kind == "list" { v = f.items.first ?? "" }
            if !v.isEmpty { n[f.key] = v }
        }
        if n["dialer"] == "" { n["dialer"] = nil }
        return n
    }

    func save() {
        let n = cleaned()
        var next = nodes
        if let i = editing { next[i] = n } else { next.append(n) }
        apply(next, focus: n["name"])
    }

    func remove() {
        guard let i = editing else { return }
        let a = NSAlert()
        a.messageText = "删掉「\(nodes[i]["name"] ?? "")」？"
        a.informativeText = "正在用它的分组会换回别的节点。"
        a.addButton(withTitle: "删除")
        a.addButton(withTitle: "取消")
        if a.runModal() != .alertFirstButtonReturn { return }
        var next = nodes
        next.remove(at: i)
        apply(next, focus: nil)
    }

    private func apply(_ next: [[String: String]], focus: String?) {
        guard !busy, let data = try? JSONSerialization.data(withJSONObject: ["nodes": next]) else { return }
        busy = true
        say("正在保存、校验并让内核加载…", "dim")
        DispatchQueue.global(qos: .userInitiated).async {
            let r = KitScript.withFile(data) { Shell.run("/bin/bash", [Config.scriptsDir + "/custom-node.sh", "--json-file", $0, "--no-pause"]) }
            let snap = r.status == 0 ? try? MihomoApi.snapshot() : nil
            DispatchQueue.main.async {
                self.busy = false
                if r.status != 0 { self.say("没有保存：" + KitScript.failure(r), "bad"); return }
                self.nodes = next
                for n in next { if let name = n["name"], let d = snap?.delay(name), d >= 0 { self.delays[name] = d } }
                if let f = focus, let i = next.firstIndex(where: { $0["name"] == f }) {
                    self.pick(i)
                    let d = self.delays[f] ?? -1
                    if d > 0 { self.say("已生效，没有重启。「\(f)」延迟 \(d) ms，想让它当出口就点上面「设为当前出口」。", "ok") }
                    else if d == 0 { self.say("已保存，不过「\(f)」现在连不上：检查地址、端口、密码，以及服务器防火墙有没有放行。", "bad") }
                    else { self.say("已保存。代理现在没在运行，下次启动自动用上。", "ok") }
                } else { self.startNew(); self.say("已删除。", "ok") }
            }
        }
    }

    func test() {
        guard !busy, let i = editing, let name = nodes[i]["name"] else { return }
        busy = true
        say("正在测「\(name)」…", "dim")
        DispatchQueue.global(qos: .userInitiated).async {
            let d = MihomoApi.nodeDelay(name)
            DispatchQueue.main.async {
                self.busy = false
                if d >= 0 { self.delays[name] = d }
                if d > 0 { self.say("「\(name)」延迟 \(d) ms。", "ok") }
                else if d == 0 { self.say("「\(name)」连不上：检查地址、端口、密码，以及服务器防火墙；用了前置的话，先确认前置能用。", "bad") }
                else { self.say("代理没在运行，没法测速。先在菜单栏里打开代理。", "bad") }
            }
        }
    }

    // 「全部节点」选中它，「默认出口」选「全部节点」（规则模式下大部分流量就走它了）
    func use() {
        guard !busy, let i = editing, let name = nodes[i]["name"] else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let err = MihomoApi.select("全部节点", name)
            if err == nil { _ = MihomoApi.select("默认出口", "全部节点") }
            DispatchQueue.main.async {
                if let e = err { self.say("没切成：" + e + "（代理在运行吗？）", "bad") }
                else { self.say("已切到「\(name)」：默认出口 → 全部节点 → \(name)。AI 规则仍走美国组。", "ok") }
            }
        }
    }
}

private func toneColor(_ t: String) -> Color {
    return t == "ok" ? Color(NSColor.systemGreen) : t == "warn" ? Color(NSColor.systemOrange) : t == "bad" ? Color(NSColor.systemRed) : .secondary
}

private func delayTone(_ d: Int) -> String { return d == 0 ? "bad" : d < 300 ? "ok" : d < 800 ? "warn" : "bad" }

struct NodeWindow: View {
    @StateObject var m: NodeModel
    static func show() { KitWindow.show("node", "自建节点", NSSize(width: 900, height: 620)) { NodeWindow(m: { let m = NodeModel(); m.load(); return m }()) } }

    private func bind(_ k: String) -> Binding<String> { return Binding(get: { m.form[k] ?? "" }, set: { m.form[k] = $0 }) }

    private var stops: [String] {
        var s = ["本机"]
        if let d = m.form["dialer"], !d.isEmpty { s.append(d) }
        s.append(ready ? "从 " + (m.form["server"] ?? "") + " 出去" : "填上地址和端口")
        return s
    }
    private var headInk: NSColor { return ready ? Brand.ink : .white }
    private var ready: Bool { return !(m.form["server"] ?? "").isEmpty && !(m.form["port"] ?? "").isEmpty }
    private var small: String {
        guard let i = m.editing, let n = m.nodes[i]["name"] else { return "新建节点" }
        guard let d = m.delays[n] else { return "正在编辑" }
        return "正在编辑 · " + (d > 0 ? "\(d) ms" : "连不上")
    }

    var body: some View {
        HStack(spacing: 0) {
            side.frame(width: 250).background(Color(NSColor.windowBackgroundColor))
            Divider()
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    HeaderBox(small: small, title: title, stops: stops, live: ready)
                    if m.editing != nil {
                        HStack(spacing: 6) {
                            headButton("测速", "bolt") { m.test() }
                            headButton("设为当前出口", "checkmark") { m.use() }
                            headButton("删除", "trash") { m.remove() }
                        }.padding(16)
                    }
                }.frame(height: 104)
                ScrollView { form.padding(20) }
                Divider()
                bottom
            }.background(Color(NSColor.controlBackgroundColor))
        }
    }

    private var title: String { let n = m.form["name"] ?? ""; return n.isEmpty ? "给它起个名字" : n }

    private var bottom: some View {
        HStack(spacing: 14) {
            Text(m.status).font(.system(size: 12)).foregroundColor(toneColor(m.tone))
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if m.busy { ProgressView().controlSize(.small) }
            Button(action: { m.save() }) { Text("保存并生效").foregroundColor(Color(Brand.onFill)) }.keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent).tint(Color(Brand.fill)).controlSize(.large).disabled(m.busy)
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func headButton(_ t: String, _ s: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(t, systemImage: s).font(.system(size: 12)).foregroundColor(Color(headInk)).padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(headInk).opacity(0.18)))
        }.buttonStyle(.plain).disabled(m.busy)
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自建节点").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button(action: { m.startNew() }) { Label("新建", systemImage: "plus") }
            }.padding(.horizontal, 6)
            if m.nodes.isEmpty {
                Text("还没有自建节点。\n\n把自己的服务器、家宽 IP 或落地 IP 填在右边，保存后马上生效，不用重启，也不用输密码。")
                    .font(.system(size: 12)).foregroundColor(.secondary).padding(6)
            }
            ScrollView {
                VStack(spacing: 2) { ForEach(m.nodes.indices, id: \.self) { i in row(i) } }
            }
            Button(action: { ImportWindow.show() }) { Label("导入分享链接或订阅…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
        }.padding(12)
    }

    private func row(_ i: Int) -> some View {
        let n = m.nodes[i]
        let name: String = n["name"] ?? ""
        let sel = m.editing == i
        let type: String = NodeSchema.typeLabel(n["type"] ?? "").components(separatedBy: "（")[0]
        let via: String = n["dialer"] ?? ""
        let address: String = (n["server"] ?? "") + ":" + (n["port"] ?? "")
        let sub: String = type + " · " + address + (via.isEmpty ? "" : " · 经 " + via)
        let plate: Color = sel ? Color(NSColor.controlBackgroundColor) : Color.clear
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundColor(sel ? Color(Brand.accent) : .primary).lineLimit(1)
                Spacer()
                if let d = m.delays[name] { delayText(d) }
            }
            Text(sub).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(plate))
        .contentShape(Rectangle())
        .onTapGesture { if !m.busy { m.pick(i) } }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    private func delayText(_ d: Int) -> some View {
        Text(d > 0 ? "\(d) ms" : "连不上").font(.system(size: 12)).foregroundColor(toneColor(delayTone(d)))
    }

    private func labeled<V: View>(_ label: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundColor(.secondary)
            v()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func listRow(_ f: NodeField) -> some View {
        let sel = Binding<String>(get: { let v = m.form[f.key] ?? ""; return v.isEmpty ? f.items[0] : v }, set: { m.form[f.key] = $0 })
        return labeled(f.label) {
            Picker("", selection: sel) { ForEach(f.items, id: \.self) { v in Text(v.isEmpty ? "（不填）" : v).tag(v) } }.labelsHidden()
        }
    }

    private func checkRow(_ f: NodeField) -> some View {
        let on = Binding<Bool>(get: { m.form[f.key] == "true" }, set: { m.form[f.key] = $0 ? "true" : "" })
        return Toggle(f.label, isOn: on).toggleStyle(.switch).tint(Color(Brand.fill)).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func control(_ f: NodeField) -> some View {
        switch f.kind {
        case "secret": labeled(f.label) { SecretField(text: bind(f.key)) }
        case "list": listRow(f)
        case "check": checkRow(f)
        default: textRow(f.label, f.cue, f.key)
        }
    }

    private func textRow(_ label: String, _ cue: String, _ key: String) -> some View {
        labeled(label) { TextField(cue, text: bind(key)).textFieldStyle(.roundedBorder) }
    }

    private var typePicker: some View {
        let sel = Binding<String>(get: { m.form["type"] ?? "ss" }, set: { m.form["type"] = $0 })
        let keys: [String] = NodeSchema.types.map { $0.key }
        return labeled("类型") {
            Picker("", selection: sel) { ForEach(keys, id: \.self) { k in Text(NodeSchema.typeLabel(k)).tag(k) } }.labelsHidden()
        }
    }

    private var dialerPicker: some View {
        let sel = bind("dialer")
        let names: [String] = m.dialers
        return labeled("前置（先经过谁）") {
            Picker("", selection: sel) {
                Text("不用前置，直接连这台").tag("")
                ForEach(names, id: \.self) { n in Text(n).tag(n) }
            }.labelsHidden()
        }
    }

    private func pair(_ list: [NodeField], _ i: Int) -> some View {
        HStack(alignment: .top, spacing: 18) {
            control(list[i])
            if i + 1 < list.count { control(list[i + 1]) } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
    }

    private var form: some View {
        let all = NodeSchema.shown(m.form["type"] ?? "ss")
        let inputs = all.filter { $0.kind != "check" }
        let checks = all.filter { $0.kind == "check" }
        let rows: [Int] = Array(stride(from: 0, to: inputs.count, by: 2))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) { textRow("名称", "比如：香港家宽", "name"); typePicker }
            HStack(alignment: .top, spacing: 18) { textRow("地址（IP 或域名）", "198.51.100.9", "server"); textRow("端口", "443", "port") }
            ForEach(rows, id: \.self) { i in pair(inputs, i) }
            if !checks.isEmpty { HStack(spacing: 18) { ForEach(checks, id: \.key) { f in control(f) } } }
            dialerPicker
            Text("想让流量先走某个节点、再从这台出去时选。家宽落地一般选同地区的分组；普通服务器不用选。")
                .font(.system(size: 11)).foregroundColor(.secondary)
        }
    }
}

struct SecretField: View {
    @Binding var text: String
    @State private var reveal = false
    var body: some View {
        HStack(spacing: 6) {
            Group { if reveal { TextField("", text: $text) } else { SecureField("", text: $text) } }.textFieldStyle(.roundedBorder)
            Button(reveal ? "隐藏" : "显示") { reveal.toggle() }.buttonStyle(.link).font(.system(size: 11))
        }
    }
}

// ═══════════════════════════ 导入窗口 ═══════════════════════════
final class ImportModel: ObservableObject {
    @Published var text = ""
    @Published var busy = false
    @Published var result: [(tone: String, text: String)] = []

    init() {
        let clip = NSPasteboard.general.string(forType: .string) ?? ""
        if clip.count < 200_000 && ImportModel.looksRight(clip) { text = clip }
    }

    static func looksRight(_ s: String) -> Bool { return s.contains("://") || s.range(of: "(?m)^proxies\\s*:", options: .regularExpression) != nil }

    // 粘贴时大致数一数；真正的识别在 import-lib.js
    var found: String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "一行一条，可以多条混在一起。" }
        var subs = 0, links = 0
        for w in text.components(separatedBy: .whitespacesAndNewlines) {
            let l = w.lowercased()
            if l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("clash://") { subs += 1 }
            else if l.range(of: "^[a-z][a-z0-9+.-]*://", options: .regularExpression) != nil { links += 1 }
        }
        var parts: [String] = []
        if subs > 0 { parts.append("\(subs) 个订阅") }
        if links > 0 { parts.append("\(links) 条分享链接") }
        if parts.isEmpty { parts.append(ImportModel.looksRight(text) ? "Clash 节点配置" : "一段内容，导入时再识别") }
        return "看到 " + parts.joined(separator: "、")
    }

    func run() {
        guard !busy, let data = text.data(using: .utf8) else { return }
        busy = true
        result = []
        DispatchQueue.global(qos: .userInitiated).async {
            let r = KitScript.withFile(data) { Shell.run("/bin/bash", [Config.scriptsDir + "/import.sh", "--file", $0, "--yes", "--no-pause"]) }
            var lines = KitScript.lines(r)
            if lines.isEmpty { lines = [("bad", KitScript.failure(r))] }
            DispatchQueue.main.async { self.busy = false; self.result = lines }
        }
    }
}

struct ImportWindow: View {
    @StateObject var m: ImportModel
    static func show() { KitWindow.show("import", "导入订阅 / 节点", NSSize(width: 640, height: 480)) { ImportWindow(m: ImportModel()) } }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBox(small: "订阅链接、分享链接、base64、Clash 节点配置，混在一起也行", title: "把链接粘贴到这里", stops: [], live: true).frame(height: 66)
            VStack(alignment: .leading, spacing: 12) {
                if m.result.isEmpty { editor } else { report }
            }.padding(20)
        }
    }

    @ViewBuilder private var editor: some View {
        TextEditor(text: $m.text).font(.system(size: 12, design: .monospaced))
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(NSColor.separatorColor)))
            .disabled(m.busy)
        Text(m.busy ? "正在识别、校验并让内核加载…" : m.found).font(.system(size: 12)).foregroundColor(.secondary)
        HStack {
            Button("从剪贴板粘贴") { m.text = NSPasteboard.general.string(forType: .string) ?? m.text }.disabled(m.busy)
            Spacer()
            if m.busy { ProgressView().controlSize(.small) }
            Button("取消") { KitWindow.close("import") }.disabled(m.busy)
            Button(action: { m.run() }) { Text("导入").foregroundColor(Color(Brand.onFill)) }.keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent).tint(Color(Brand.fill)).disabled(m.busy || empty)
        }.controlSize(.large)
    }

    private var empty: Bool { return m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    @ViewBuilder private var report: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) { ForEach(m.result.indices, id: \.self) { i in line(m.result[i].tone, m.result[i].text) } }
        }
        HStack {
            Button("再导入一次") { m.result = [] }
            Spacer()
            Button(action: { KitWindow.close("import") }) { Text("完成").foregroundColor(Color(Brand.onFill)) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(Color(Brand.fill))
        }.controlSize(.large)
    }

    private func line(_ tone: String, _ text: String) -> some View {
        let symbol = tone == "ok" ? "checkmark.circle" : tone == "warn" ? "exclamationmark.triangle" : "xmark.octagon"
        return Label(text, systemImage: symbol).font(.system(size: 12))
            .foregroundColor(tone == "ok" ? .primary : toneColor(tone)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// ═══════════════════════════ 主程序 ═══════════════════════════
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let header = HeaderView()
    let modeView = ModeView()
    var modeItem = NSMenuItem(), moreItem = NSMenuItem(), restartItem = NSMenuItem()
    var panelItem = NSMenuItem(), reportItem = NSMenuItem(), quitItem = NSMenuItem()
    var subItem = NSMenuItem()
    var nodesLabel = NSMenuItem(), testAllItem = NSMenuItem(), nodesSep = NSMenuItem.separator()
    var rescueItem = NSMenuItem()
    var importItem = NSMenuItem(), customItem = NSMenuItem(), updatePanelItem = NSMenuItem()
    var homeItem = NSMenuItem(), newVersionItem = NSMenuItem()
    var kitUpdate: KitUpdate?       // 助手查到的新版；助手没在运行为 nil
    var helperAt = Date.distantPast
    var toldVersion = ""            // 已经发过通知的版本，每次启动菜单栏只提醒一次
    var groupItems: [NSMenuItem] = []
    var groupKey = "\u{0}"
    var proxies: ProxySnapshot?
    var testing = false
    var subs: [SubInfo] = []
    var refreshingSub = false
    let iconOn = Icons.make(running: true)
    let iconOff = Icons.make(running: false)

    var timer: Timer?
    var state = ServiceState.unknown
    var stable = ServiceState.unknown   // 最近一次稳定态（运行/停止），用于判断是否发通知
    var busy = false
    var busyText = ""
    var exitInfo = MihomoApi.Exit()
    var exitName: String?
    var exitAt = Date.distantPast
    var fetching = false
    var polling = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)   // 已经有一个在运行
            return
        }
        Notifier.shared.setup()
        buildMenu()
        if let b = statusItem.button {
            b.image = iconOff
            b.target = self
            b.action = #selector(onClick(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        timer = Timer.scheduledTimer(withTimeInterval: Config.pollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        apply(ServiceOps.query())
        updateUi()
    }

    func buildMenu() {
        let headerItem = NSMenuItem()
        headerItem.view = header
        header.onToggle = { [weak self] in self?.toggleService() }
        modeItem.view = modeView
        modeView.onPick = { [weak self] m in self?.setMode(m) }
        let helper = KitHelper.installed   // 有助手时先看首页，zashboard 面板收进「更多」
        homeItem = item("首页", "⌥ 点击图标", #selector(openHome), "gauge")
        homeItem.isHidden = !helper
        newVersionItem = item("有新版", nil, nil, "arrow.up.circle.fill")
        newVersionItem.isHidden = true
        newVersionItem.submenu = NSMenu()
        newVersionItem.submenu?.autoenablesItems = false
        panelItem = helper ? item("进阶面板", "zashboard", #selector(openPanel), "macwindow")
                           : item("打开面板", "⌥ 点击图标", #selector(openPanel), "macwindow")
        importItem = item("导入订阅 / 节点…", nil, #selector(openImport), "square.and.arrow.down")
        customItem = item("自建节点…", nil, #selector(openCustomNodes), "server.rack")
        restartItem = item("重启代理", nil, #selector(doRestart), "arrow.clockwise")
        updatePanelItem = helper ? item("更新中心", "套件、内核等", #selector(openUpdates), "arrow.up.circle")
                                 : item("更新面板", "zashboard 最新版", #selector(openUpdatePanel), "arrow.up.circle")
        rescueItem = item("急救与体检", "一键修复", #selector(openRescue), "cross.case")
        rescueItem.isHidden = !helper
        reportItem = item("详细状态报告", nil, #selector(openReport), "doc.text")
        quitItem = item("退出菜单栏图标", "内核不受影响", #selector(quit), "power")
        moreItem = NSMenuItem(title: "更多", action: nil, keyEquivalent: "")
        moreItem.image = Icons.symbol("ellipsis.circle")
        let more = NSMenu()
        more.autoenablesItems = false
        for it in (helper ? [panelItem] : []) + [restartItem, updatePanelItem, rescueItem, reportItem] { more.addItem(it) }
        moreItem.submenu = more
        subItem = NSMenuItem(title: "订阅", action: nil, keyEquivalent: "")
        subItem.image = Icons.symbol("cloud")
        subItem.submenu = NSMenu()
        subItem.submenu?.autoenablesItems = false
        nodesLabel = NSMenuItem(title: "节点", action: nil, keyEquivalent: "")
        nodesLabel.isEnabled = false
        testAllItem = item("全部测速", nil, #selector(testAll), "bolt")

        menu.autoenablesItems = false
        menu.delegate = self
        let items: [NSMenuItem] = [headerItem, modeItem, newVersionItem, nodesLabel, testAllItem, nodesSep, subItem,
                                   helper ? homeItem : panelItem, importItem, customItem, moreItem,
                                   NSMenuItem.separator(), quitItem]
        for it in items { menu.addItem(it) }
        rebuildGroupItems()
    }

    // ── 节点：每个 select 分组一行，子菜单是节点列表 ─────────────────────
    func rebuildGroupItems() {
        let names = proxies?.selectable() ?? []
        let key = names.joined(separator: "\n")
        if key != groupKey {
            groupKey = key
            for it in groupItems { menu.removeItem(it) }
            groupItems = []
            var at = menu.index(of: nodesLabel) + 1
            for n in names {
                let it = NSMenuItem(title: n, action: nil, keyEquivalent: "")
                it.submenu = NSMenu()
                it.submenu?.autoenablesItems = false
                it.representedObject = n
                menu.insertItem(it, at: at)
                at += 1
                groupItems.append(it)
            }
        }
        let show = !names.isEmpty
        nodesLabel.isHidden = !show
        testAllItem.isHidden = !show
        nodesSep.isHidden = !show
        let canPick = !busy && state == .running && proxies != nil
        testAllItem.isEnabled = canPick && !testing
        setHint(testAllItem, testing ? "测速中…" : "全部测速", nil)
        for it in groupItems {
            guard let g = it.representedObject as? String else { continue }
            it.isEnabled = canPick
            let now = proxies?.groups[g]?.now
            setHint(it, g, MihomoApi.friendly(now))
            fillNodeMenu(it.submenu, g)
        }
    }

    func fillNodeMenu(_ m: NSMenu?, _ group: String) {
        guard let m = m else { return }
        m.removeAllItems()
        guard let p = proxies, let g = p.groups[group] else {
            m.addItem(item("读不到「" + group + "」，稍后再试", nil, nil))
            return
        }
        let test = item(testing ? "测速中…" : "测速", group, #selector(testGroup(_:)))
        test.representedObject = group
        test.isEnabled = !testing && state == .running
        m.addItem(test)
        m.addItem(NSMenuItem.separator())
        for n in g.all {
            var hint: String?
            let d = p.delay(n)
            if d > 0 { hint = "\(d) ms" } else if d == 0 { hint = "超时" }
            if let sub = p.groups[n] { hint = "分组 · " + (MihomoApi.friendly(sub.now) ?? "") }
            let it = item(MihomoApi.friendly(n) ?? n, hint, #selector(selectNode(_:)))
            it.representedObject = [group, n]
            it.state = n == g.now ? .on : .off
            it.isEnabled = !busy && state == .running
            if d >= 0 && p.groups[n] == nil, let a = it.attributedTitle?.mutableCopy() as? NSMutableAttributedString {
                let color: NSColor = d == 0 ? .systemRed : d < 300 ? .systemGreen : d < 800 ? .systemOrange : .systemRed
                let r = (a.string as NSString).range(of: "\t")
                if r.location != NSNotFound {
                    a.addAttribute(.foregroundColor, value: color, range: NSRange(location: r.location, length: a.length - r.location))
                    it.attributedTitle = a
                }
            }
            m.addItem(it)
        }
    }

    @objc func selectNode(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2, state == .running else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let err = MihomoApi.select(pair[0], pair[1])
            DispatchQueue.main.async {
                if let e = err { Notifier.shared.post("没有切换成功", e) }
                self.exitAt = Date.distantPast
                self.refreshExit()
            }
        }
    }

    @objc func testGroup(_ sender: NSMenuItem) {
        guard let g = sender.representedObject as? String else { return }
        runDelayTest([g])
    }

    @objc func testAll() { runDelayTest(proxies?.selectable() ?? []) }

    // 测速：内核 /group/{name}/delay 并发测组里所有节点，测完刷新延迟
    func runDelayTest(_ groups: [String]) {
        if testing || state != .running || groups.isEmpty { return }
        testing = true
        rebuildGroupItems()
        DispatchQueue.global(qos: .userInitiated).async {
            for g in groups { MihomoApi.testGroup(g) }
            DispatchQueue.main.async {
                self.testing = false
                self.exitAt = Date.distantPast
                self.refreshExit()
            }
        }
    }

    func runInTerminal(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else {
            Notifier.shared.post("找不到脚本", path + "（用 update.command 升级套件）")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Shell.run("/usr/bin/open", ["-a", "Terminal", path])
            if r.status != 0 { Log.write("打开 " + path + " 失败：" + r.err) }
        }
    }

    // 先开原生窗口；脚本缺了（只升级了一半）就退回终端版
    @objc func openImport() {
        if FileManager.default.fileExists(atPath: Config.scriptsDir + "/import.sh") { ImportWindow.show() }
        else { runInTerminal(Config.importCommand) }
    }
    @objc func openCustomNodes() {
        if FileManager.default.fileExists(atPath: Config.scriptsDir + "/custom-node.sh") { NodeWindow.show() }
        else { runInTerminal(Config.customNodeCommand) }
    }
    @objc func openUpdatePanel() { runInTerminal(Config.updatePanelCommand) }

    func item(_ title: String, _ hint: String?, _ action: Selector?, _ symbol: String? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        if let s = symbol { it.image = Icons.symbol(s) }
        setHint(it, title, hint)
        return it
    }

    func setHint(_ it: NSMenuItem, _ title: String, _ hint: String?) {
        it.title = title
        it.attributedTitle = nil
        if let h = hint {
            let p = NSMutableParagraphStyle()
            p.tabStops = [NSTextTab(textAlignment: .right, location: Layout.hintTab(icon: it.image != nil, submenu: it.submenu != nil))]
            let s = NSMutableAttributedString(string: title, attributes: [
                .font: NSFont.menuFont(ofSize: 0), .paragraphStyle: p])
            s.append(NSAttributedString(string: "\t" + h, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]))
            it.attributedTitle = s
        }
    }

    // ── 订阅 ──────────────────────────────────────────
    func rebuildSubMenu() {
        guard let m = subItem.submenu else { return }
        m.removeAllItems()
        let running = state == .running
        if subs.isEmpty {
            let it = item(running ? "订阅还没拉下来" : "代理没在运行，读不到流量", nil, nil)
            m.addItem(it)
        }
        for s in subs {
            if subs.count > 1 || !s.title.isEmpty {
                let head = NSMenuItem(title: s.title, action: nil, keyEquivalent: "")
                head.isEnabled = false
                m.addItem(head)
            }
            if s.hasUsage {
                m.addItem(item(Subs.usedLine(s), Subs.leftHint(s), nil))
                if let e = Subs.expireLine(s) {
                    let parts = e.components(separatedBy: "\t")
                    m.addItem(item(parts[0], parts.count > 1 ? parts[1] : nil, nil))
                }
            } else {
                m.addItem(item("订阅没有提供流量信息", nil, nil))
            }
        }
        m.addItem(NSMenuItem.separator())
        let upd = item(refreshingSub ? "更新中…" : "立即更新订阅", "重新拉节点和流量", #selector(refreshSubscriptions))
        upd.isEnabled = running && !busy && !refreshingSub && !subs.isEmpty
        m.addItem(upd)
        for s in subs {
            guard let u = s.webPage else { continue }
            let open = item(subs.count > 1 ? "打开成员页（" + s.title + "）" : "打开成员页", u.host, #selector(openMemberPage(_:)))
            open.representedObject = u
            m.addItem(open)
        }
        let first = subs.first { $0.hasUsage }
        setHint(subItem, "订阅", first.map { Subs.leftHint($0) ?? "已用 " + Subs.bytes($0.used) })
    }

    @objc func refreshSubscriptions() {
        if refreshingSub || busy || state != .running { return }
        refreshingSub = true
        rebuildSubMenu()
        let names = subs.map { $0.name }
        DispatchQueue.global(qos: .userInitiated).async {
            let err = Subs.update(names)
            let fresh = Subs.fetch()
            DispatchQueue.main.async {
                self.refreshingSub = false
                self.subs = fresh
                self.rebuildSubMenu()
                if let e = err { Notifier.shared.post("订阅没有更新成功", e) }
                else {
                    let first = fresh.first { $0.hasUsage }
                    Notifier.shared.post("订阅已更新", first.map { Subs.usedLine($0) } ?? "节点已重新拉取")
                }
            }
        }
    }

    @objc func openMemberPage(_ sender: NSMenuItem) {
        guard let u = sender.representedObject as? URL, Subs.safeWebPage(u.absoluteString) != nil else { return }
        NSWorkspace.shared.open(u)
    }

    // ── 状态 ──────────────────────────────────────────
    // ── 本机助手：有没有新版 ─────────────────────────────
    func refreshHelper() {
        helperAt = Date()
        if !KitHelper.installed { return }
        DispatchQueue.global(qos: .utility).async {
            let u = KitHelper.update()
            DispatchQueue.main.async { self.showUpdate(u) }
        }
    }

    func showUpdate(_ u: KitUpdate?) {
        let was = kitUpdate
        kitUpdate = u
        guard let u = u else { newVersionItem.isHidden = true; return }
        if let w = was, w.busy, !u.busy, let (t, d) = u.result(w.working) { Notifier.shared.post(t, d) }
        if u.items.isEmpty && !u.busy && !u.needsRestore { newVersionItem.isHidden = true; return }
        newVersionItem.isHidden = false
        setHint(newVersionItem, u.busy ? u.doing : u.needsRestore ? "上次更新没换好" : "有新版：" + u.text, nil)
        if let m = newVersionItem.submenu {
            m.removeAllItems()
            let one = u.items.count == 1 && !u.needsRestore
            let go = one ? item("现在更新", u.items[0].id == "kernel" ? "会断网几秒" : "上网不会断", #selector(updateNow), "arrow.up.circle")
                         : item(u.needsRestore ? "去恢复…" : "去更新中心逐个更新…", nil, #selector(openUpdates), "arrow.up.circle")
            let see = item("看看改了什么", nil, #selector(openUpdates), "doc.text")
            let later = item("三天后再提醒", nil, #selector(updateLater), "clock")
            let skip = item("跳过这一版", nil, #selector(updateSkip), "forward.end")
            go.isEnabled = !u.busy
            for it in [later, skip] { it.isEnabled = !u.busy && !u.items.isEmpty }
            for it in [go, see, NSMenuItem.separator(), later, skip] { m.addItem(it) }
        }
        if !u.items.isEmpty && toldVersion != u.text {
            toldVersion = u.text
            Notifier.shared.post("mihomo-kit 有新版", u.text + "。点菜单栏图标看改了什么，更不更新由你选")
        }
    }

    func helperPost(_ path: String, _ json: [String: Any]? = nil, done: String? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let err = KitHelper.call("POST", path, json).1
            DispatchQueue.main.async {
                if let e = err { Notifier.shared.post("没有成功", e) }
                else if let d = done { Notifier.shared.post("正在更新", d) }
                self.refreshHelper()
            }
        }
    }

    @objc func updateNow() {
        guard let it = kitUpdate?.items.first else { return }
        let kernel = it.id == "kernel"
        helperPost("/api/updates/apply", kernel ? ["component": it.id, "version": it.latest] : ["component": it.id],
                   done: kernel ? "下载和预检时照常上网，换的几秒会断一下；起不来会自动换回旧内核" : "一般一两分钟，上网不受影响")
    }
    @objc func updateLater() { for it in kitUpdate?.items ?? [] { helperPost("/api/updates/snooze", ["component": it.id]) } }
    @objc func updateSkip() { for it in kitUpdate?.items ?? [] { helperPost("/api/updates/skip", ["component": it.id, "version": it.latest]) } }

    // 首页由助手提供；kit open 会先把助手叫起来，再用一次性的链接打开浏览器
    @objc func openHome() { openHelperPage(["open"]) }
    @objc func openRescue() { openHelperPage(["open", "rescue"]) }
    @objc func openUpdates() { openHelperPage(["open", "updates"]) }
    func openHelperPage(_ args: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Shell.run(Config.helperBin, args)
            if r.status != 0 { DispatchQueue.main.async { Notifier.shared.post("打不开首页", r.err) } }
        }
    }

    func poll() {
        // 正在更新时勤看一眼，换好了马上告诉用户
        if Date().timeIntervalSince(helperAt) >= (kitUpdate?.busy ?? false ? 3 : Config.helperRefreshSec) { refreshHelper() }
        if polling { return }
        polling = true
        DispatchQueue.global(qos: .utility).async {
            let s = ServiceOps.query()
            DispatchQueue.main.async {
                self.polling = false
                self.apply(s)
            }
        }
    }

    func apply(_ s: ServiceState) {
        if s != state {
            state = s
            onStateChanged()
        }
        if state == .running && Date().timeIntervalSince(exitAt) >= Config.exitRefreshSec { refreshExit() }
    }

    func onStateChanged() {
        if !busy && (state == .running || state == .stopped) {
            if stable != .unknown && stable != state { notifyStable(state) }
            stable = state
        }
        if state != .running { exitName = nil; exitInfo = MihomoApi.Exit(); subs = []; proxies = nil }
        exitAt = Date.distantPast   // 状态一变就尽快刷新出口
        updateUi()
    }

    func notifyStable(_ s: ServiceState) {
        if s == .running { Notifier.shared.post("mihomo 已启动", "代理内核运行中") }
        else { Notifier.shared.post("mihomo 已停止", "已切换为完全直连") }
    }

    func updateUi() {
        let running = state == .running
        let starting = state == .starting
        var small: String
        var title: String
        var pending = false

        if busy {
            small = "请稍候"
            title = busyText
            pending = true
        } else {
            switch state {
            case .running: small = exitInfo.tunOff ? "运行中，全局接管关着" : "运行中"; title = exitName ?? "正在读取出口"
            case .stopped: small = "代理没在运行"; title = "直连"
            case .starting: small = "请稍候"; title = "启动中…"; pending = true
            case .stopping: small = "请稍候"; title = "停止中…"; pending = true
            case .missing: small = "先运行 install.command"; title = "还没安装"; pending = true
            case .unknown: small = "读不到服务状态"; title = "状态未知"
            }
        }

        let live = running && !busy
        header.set(small: small, title: title, stops: routeStops(live), live: live, pending: pending)
        header.toggle = state == .missing ? nil : (running || starting)
        header.enabled = !busy
        modeItem.isHidden = !running
        modeView.set(exitInfo.mode, enabled: live)
        restartItem.isEnabled = state != .missing && !busy && running

        subItem.isHidden = !Subs.hasAny()
        rebuildSubMenu()
        importItem.isEnabled = !busy
        customItem.isEnabled = !busy
        rebuildGroupItems()

        statusItem.button?.image = running ? iconOn : iconOff
        var tip = "mihomo · " + (live ? small : title)
        if running && !busy, let e = exitName, !e.isEmpty { tip += " · " + e }
        statusItem.button?.toolTip = tip
    }

    // 线路条的站名：本机 → 分组 → … → 出口（最后一站写延迟，出口名已经是大标题了）
    func routeStops(_ live: Bool) -> [String] {
        if !live { return ["本机", "不经过代理"] }
        var groups = exitInfo.chain.dropLast().map { MihomoApi.friendly($0) ?? $0 }
        if groups.count > 2 { groups = [groups[0], groups[groups.count - 1]] }
        let d = exitInfo.name.flatMap { proxies?.delay($0) } ?? -1
        return ["本机"] + groups + [d > 0 ? "\(d) ms" : d == 0 ? "超时" : "出口"]
    }

    // ── 出口节点 ──────────────────────────────────────────
    func refreshExit() {
        if fetching { return }
        fetching = true
        exitAt = Date()
        let wantSubs = Subs.hasAny()
        DispatchQueue.global(qos: .utility).async {
            var found = MihomoApi.Exit()
            var ok = true
            do { found = try MihomoApi.resolveExit() } catch { ok = false }
            let snap = ok ? (try? MihomoApi.snapshot()) : nil
            let fresh = ok && wantSubs ? Subs.fetch() : []
            DispatchQueue.main.async {
                self.fetching = false
                if !ok {   // 3 秒后重试
                    self.exitAt = Date().addingTimeInterval(3 - Config.exitRefreshSec)
                    return
                }
                if self.state != .running { return }
                self.subs = fresh
                if let sn = snap { self.proxies = sn }
                self.exitInfo = found
                self.exitName = MihomoApi.friendly(found.name)
                self.updateUi()
            }
        }
    }

    // ── 菜单栏交互 ──────────────────────────────────────────
    @objc func onClick(_ sender: Any?) {
        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp, ev.modifierFlags.contains(.option) {
            if KitHelper.installed { openHome() } else { openPanel() }
            return
        }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func menuWillOpen(_ m: NSMenu) {
        apply(ServiceOps.query())   // 打开前同步一次，所见即所得
        updateUi()
        if state == .running && Date().timeIntervalSince(exitAt) > 3 { refreshExit() }
    }

    func menuDidClose(_ m: NSMenu) {
        statusItem.menu = nil   // 不常驻，下次点击仍走 onClick（才能识别 ⌥）
    }

    // 开关：先收起菜单再启停（没有免密授权时会弹系统密码框，菜单开着会挡住）
    func toggleService() {
        menu.cancelTracking()
        if state == .running || state == .starting { doStop() } else { doStart() }
    }

    // 代理模式：proxy-mode.sh 调内核接口立即生效并写回 config.yaml，不需要管理员
    func setMode(_ m: String) {
        if busy || state != .running || m == exitInfo.mode { return }
        exitInfo.mode = m
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Shell.run("/bin/bash", [Config.scriptsDir + "/proxy-mode.sh", m, "--no-pause"])
            DispatchQueue.main.async {
                if r.status != 0 { Notifier.shared.post("模式没有切换", KitScript.failure(r)) }
                self.exitAt = Date.distantPast
                self.refreshExit()
            }
        }
    }

    // ── 菜单动作 ──────────────────────────────────────────
    @objc func doStart() { runService("启动中…", ServiceOps.start, isRestart: false) }
    @objc func doStop() { runService("停止中…", ServiceOps.stop, isRestart: false) }
    @objc func doRestart() { runService("重启中…", ServiceOps.restart, isRestart: true) }

    func runService(_ text: String, _ op: @escaping () -> String?, isRestart: Bool) {
        if busy { return }
        busy = true
        busyText = text
        updateUi()

        DispatchQueue.global(qos: .userInitiated).async {
            let err = op()
            let now = ServiceOps.query()
            DispatchQueue.main.async {
                self.busy = false
                self.busyText = ""
                let before = self.stable
                self.state = now
                if now == .running || now == .stopped {
                    if err == nil {
                        if isRestart && now == .running { Notifier.shared.post("mihomo 已重启", "代理内核运行中") }
                        else if now != before { self.notifyStable(now) }
                    }
                    self.stable = now
                }
                if let e = err {
                    Log.write(e)
                    Notifier.shared.post("操作未完成", e)
                }
                if now != .running { self.exitName = nil; self.exitInfo = MihomoApi.Exit(); self.proxies = nil }
                self.exitAt = Date.distantPast
                self.updateUi()
                self.poll()
            }
        }
    }

    @objc func openPanel() {
        guard let url = MihomoApi.panelURL() else {
            Notifier.shared.post("找不到面板地址", "config.yaml 里没有 secret，请先运行 install.command")
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc func openReport() {
        let path = Config.statusCommand
        guard FileManager.default.fileExists(atPath: path) else {
            Notifier.shared.post("找不到状态脚本", path)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Shell.run("/usr/bin/open", ["-a", "Terminal", path])
            if r.status != 0 { Log.write("打开状态报告失败：" + r.err) }
        }
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
