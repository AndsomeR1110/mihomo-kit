// CI 专用：接在 MihomoBar.swift 后面编译（去掉它最后的启动代码），把菜单和窗口按给定状态画成 PNG，
// 并真的走一遍「填表 → 保存 → 热加载」。假节点（RFC 5737），由 menubar-shots.sh 调用。
let outDir = CommandLine.arguments[1]

func snap(_ v: NSView, _ name: String, dark: Bool) {
    v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    v.layoutSubtreeIfNeeded()
    v.display()
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { fatalError("bitmap " + name) }
    v.cacheDisplay(in: v.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outDir + "/" + name + (dark ? "-dark" : "-light") + ".png"))
}
func spin(_ sec: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(sec)) }
func check(_ ok: Bool, _ what: String) { print((ok ? "::notice::ok " : "::error::") + what); if !ok { exit(1) } }

let sample: [String: Any] = ["proxies": [
    "GLOBAL": ["type": "Selector", "now": "默认出口", "all": ["默认出口", "香港组", "美国组", "全部节点"]],
    "默认出口": ["type": "Selector", "now": "香港组", "all": ["香港组", "美国组", "全部节点"]],
    "香港组": ["type": "Selector", "now": "🇭🇰 香港 01", "all": ["🇭🇰 香港 01", "🇭🇰 香港 02"]],
    "美国组": ["type": "Selector", "now": "🇺🇸 美国 02", "all": ["🇺🇸 美国 02"]],
    "全部节点": ["type": "Selector", "now": "家宽落地", "all": ["家宽落地", "🇭🇰 香港 01", "🇺🇸 美国 02"]],
    "🇭🇰 香港 01": ["type": "Vless", "history": [["delay": 86]]], "🇭🇰 香港 02": ["type": "Vless", "history": [["delay": 0]]],
    "🇺🇸 美国 02": ["type": "Vless", "history": [["delay": 388]]], "家宽落地": ["type": "Socks5", "history": [["delay": 142]]],
]]

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let d = AppDelegate()
d.buildMenu()
d.state = .running
d.proxies = ProxySnapshot.parse(sample)
d.exitInfo = MihomoApi.Exit(name: "🇭🇰 香港 01", mode: "rule", chain: ["默认出口", "香港组", "🇭🇰 香港 01"])
d.exitName = "🇭🇰 香港 01"
d.updateUi()
check(d.routeStops(true) == ["本机", "默认出口", "香港组", "86 ms"], "route stops")
check(d.modeItem.isHidden == false && d.header.toggle == true, "running menu state")

print("::notice::tabs " + [(false, false), (true, false), (false, true), (true, true)].map { "\(Layout.hintTab(icon: $0.0, submenu: $0.1))" }.joined(separator: " "))
for it in d.menu.items where !it.isHidden && it.view == nil && !it.isSeparatorItem {
    d.menu.items.forEach { if $0 !== it && $0.view == nil && !$0.isSeparatorItem && $0.tag == 0 { $0.tag = $0.isHidden ? 2 : 1; $0.isHidden = true } }
    if d.menu.size.width > Layout.menuWidth { print("::warning::太宽 \(it.title) \(d.menu.size.width)") }
    d.menu.items.forEach { if $0.tag > 0 { $0.isHidden = $0.tag == 2; $0.tag = 0 } }
}
check(d.menu.size.width <= Layout.menuWidth + 1, "menu width \(d.menu.size.width)")
for dark in [false, true] {
    snap(d.header, "mac-header", dark: dark)
    snap(d.modeView, "mac-mode", dark: dark)
    let w = KitWindow("p", "自建节点", NSSize(width: 900, height: 620), NSHostingView(rootView: NodeWindow(m: {
        let m = NodeModel()
        m.nodes = [["name": "🇭🇰 香港家宽", "type": "socks5", "server": "198.51.100.9", "port": "1080", "username": "home", "password": "sample-pass", "dialer": "香港组"],
                   ["name": "自己的 VPS", "type": "vless", "server": "203.0.113.20", "port": "443"]]
        m.delays = ["🇭🇰 香港家宽": 142, "自己的 VPS": 0]
        m.groups = ["香港组", "美国组"]
        m.pick(0)
        return m
    }())))
    w.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.window.orderFrontRegardless()
    spin(1)
    snap(w.window.contentView!, "mac-node", dark: dark)
    w.window.orderOut(nil)
    let im = ImportModel()
    im.text = "https://sub.example.com/api/v1/client/subscribe?token=0123456789\nvless://00000000-0000-4000-8000-000000000001@192.0.2.1:443#香港"
    check(im.found == "看到 1 个订阅、1 条分享链接", "import preview: " + im.found)
    let iw = KitWindow("i", "导入", NSSize(width: 640, height: 480), NSHostingView(rootView: ImportWindow(m: im)))
    iw.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    iw.window.orderFrontRegardless()
    spin(1)
    snap(iw.window.contentView!, "mac-import", dark: dark)
    iw.window.orderOut(nil)
}
d.state = .stopped
d.onStateChanged()
check(d.modeItem.isHidden && d.header.toggle == false && d.nodesLabel.isHidden, "stopped menu state")
snap(d.header, "mac-header-stopped", dark: false)

// 填表 → 保存：和点「保存并生效」走同一条路（custom-node.sh --json-file）
let m = NodeModel()
m.form = ["type": "socks5", "name": "窗口测试", "server": "192.0.2.77", "port": "1080", "username": "u", "password": "p", "uuid": "不该写进去"]
m.save()
let until = Date().addingTimeInterval(60)
while m.busy && Date() < until { spin(0.2) }
check(m.tone == "ok" && m.nodes.count == 1, "save from window: " + m.status)
let saved = NodeModel.parse(KitScript.js(["custom-json", Config.kitRoot]).out)
check(saved.first?["name"] == "窗口测试" && saved.first?["uuid"] == nil, "saved node, unused fields dropped")
m.form["port"] = "99999"
m.save()
while m.busy && Date() < until { spin(0.2) }
check(m.tone == "bad" && m.status.contains("端口") && !m.status.contains("(-"), "bad port refused: " + m.status)
let im2 = ImportModel()
im2.text = "trojan://pw@192.0.2.2:443?sni=b.example.com#US-01"
im2.run()
let until2 = Date().addingTimeInterval(90)
while im2.busy && Date() < until2 { spin(0.2) }
check(im2.result.contains { $0.tone == "ok" && $0.text.contains("导入完成") }, "import from window: " + im2.result.map { $0.text }.joined(separator: " | "))
exit(0)
