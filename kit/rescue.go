package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

// 小白急救与体检：看看哪里不对、一键修好或先恢复直连、导出能发给别人看的报告。
// 体检只看不动。会动的只有 Rescue，而且每一步都是平时开关里就有的动作。

type checkItem struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	State  string `json:"state"` // ok / warn / bad / skip
	Detail string `json:"detail"`
	Fix    string `json:"fix,omitempty"` // 该用哪个动作：repair / direct / import / quota
}

type checkup struct {
	Items   []checkItem `json:"items"`
	State   string      `json:"state"` // 最严重的那个
	Summary string      `json:"summary"`
	Suggest string      `json:"suggest,omitempty"` // 建议点哪个：repair / direct / import
	At      time.Time   `json:"at"`
}

// egress：经代理出去，看到的地区和延迟
type egress struct {
	OK     bool   `json:"ok"`
	Region string `json:"region,omitempty"` // 国家代码
	Label  string `json:"label,omitempty"`
	MS     int    `json:"ms,omitempty"`
	Error  string `json:"error,omitempty"`
}

type rescuer struct {
	app       *App
	mu        sync.Mutex
	directURL string
	traceURL  string
	service   func(Paths) kernelService
	elevate   func(p Paths, what string) error
	rivals    func() []string // 正在运行的别的代理软件
}

func newRescuer(a *App) *rescuer {
	return &rescuer{app: a, directURL: "https://www.baidu.com/", traceURL: "https://www.cloudflare.com/cdn-cgi/trace",
		service: systemKernel, rivals: rivalApps,
		elevate: func(p Paths, what string) error {
			wait, err := runPrivileged(p, map[string]string{"stop": "停下代理服务", "start": "启动代理服务", "restart": "重启代理服务"}[what], "__service", what)
			if err != nil {
				return err
			}
			return wait()
		}}
}

// rivalNames：和本套件抢端口、抢网卡的常见代理软件，进程名（小写，不带 .exe）→ 叫法
var rivalNames = map[string]string{
	"clash-verge": "Clash Verge", "verge-mihomo": "Clash Verge", "verge-mihomo-alpha": "Clash Verge", "clash for windows": "Clash for Windows",
	"flclash": "FlClash", "flclashcore": "FlClash", "mihomo-party": "Mihomo Party", "clash-nyanpasu": "Clash Nyanpasu", "clashx": "ClashX", "clashx pro": "ClashX Pro", "clashx meta": "ClashX Meta",
	"v2rayn": "v2rayN", "hiddify": "Hiddify", "nekoray": "NekoRay", "nekobox": "NekoBox", "surge": "Surge", "stash": "Stash", "karing": "Karing",
}

func rivalApps() []string {
	seen, out := map[string]bool{}, []string{}
	for _, n := range processNames() {
		n = strings.TrimSuffix(strings.ToLower(filepath.Base(strings.TrimSpace(n))), ".exe")
		if r := rivalNames[n]; r != "" && !seen[r] {
			seen[r] = true
			out = append(out, r)
		}
	}
	sort.Strings(out)
	return out
}

// runService：kit __service start|stop|restart，要管理员权限的那一小步
func runService(s kernelService, what string) error {
	if what == "stop" || what == "restart" {
		if err := s.Stop(); err != nil {
			return fmt.Errorf("停不下来：%w", err)
		}
	}
	if what == "start" || what == "restart" {
		if err := s.Start(); err != nil {
			return fmt.Errorf("起不来：%w", err)
		}
	}
	return nil
}

var traceLoc = regexp.MustCompile(`(?m)^loc=([A-Z]{2})\s*$`)

func fetchText(ctx context.Context, proxy, u string) (string, error) {
	t := &http.Transport{DisableKeepAlives: true}
	if proxy != "" {
		t.Proxy = http.ProxyURL(&url.URL{Scheme: "http", Host: proxy})
	}
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return "", err
	}
	res, err := (&http.Client{Transport: t}).Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	b, err := io.ReadAll(io.LimitReader(res.Body, 64<<10))
	if err == nil && res.StatusCode >= 500 {
		err = fmt.Errorf("HTTP %d", res.StatusCode)
	}
	return string(b), err
}

func (r *rescuer) egress(ctx context.Context) egress {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	begun := time.Now()
	body, err := fetchText(ctx, r.app.switcher.proxyAddr(), r.traceURL)
	if err != nil {
		return egress{Error: "经代理打不开外国网站。换个节点或国家再试"}
	}
	e := egress{OK: true, MS: int(time.Since(begun).Milliseconds())}
	if m := traceLoc.FindStringSubmatch(body); m != nil {
		e.Region, e.Label = m[1], regionLabel(m[1])
	}
	return e
}

// sources：配置里写了几个节点来源，nodes 里实际有几个节点（内核没在运行时 -1）
func (a *App) nodeCount() (sources, nodes int) {
	nodes = -1
	if ps, err := parseConf(a.paths.configText()).providers(); err == nil {
		for _, p := range ps {
			if p.name == "nodes" && !hasOwnNodes(a.paths) && p.url == "" {
				continue // 出厂就有的空壳
			}
			sources++
		}
	}
	if all, err := a.kernel.proxies(); err == nil {
		nodes = 0
		for _, p := range all {
			if isNode(p) {
				nodes++
			}
		}
	}
	return
}

var nodeName = regexp.MustCompile(`(?m)^\s*(?:-\s*)?(?:\{\s*)?"?name"?\s*:`)

// hasOwnNodes：config/private/nodes.yaml 里真的填了节点（不是空的，也不是没改过的示例）
func hasOwnNodes(p Paths) bool {
	t := readText(filepath.Join(p.Private(), "nodes.yaml"))
	return nodeName.MatchString(t) && !strings.Contains(t, "__")
}

// Check 从里到外看一遍
func (r *rescuer) Check(ctx context.Context) checkup {
	a := r.app
	var mu sync.Mutex
	found := map[string]checkItem{}
	put := func(id, title, state, fix, format string, args ...any) {
		mu.Lock()
		found[id] = checkItem{ID: id, Title: title, State: state, Fix: fix, Detail: hideLinks(fmt.Sprintf(format, args...))}
		mu.Unlock()
	}
	version := trimV(a.kernel.version())
	running := version != ""
	sources, nodes := a.nodeCount()
	view := a.switcher.View()

	var wg sync.WaitGroup
	wg.Go(func() { // 内核
		switch {
		case !fileExists(a.paths.Kernel()):
			put("kernel", "代理内核", "bad", "", "找不到内核程序，多半被安全软件删了。把套件文件夹加进信任区，再运行一次安装程序")
		case running:
			put("kernel", "代理内核", "ok", "", "正在运行，版本 %s", version)
		case r.service(a.paths).Running():
			put("kernel", "代理内核", "bad", "repair", "服务开着，但内核没有回应")
		default:
			put("kernel", "代理内核", "bad", "repair", "没有在运行")
		}
	})
	wg.Go(func() { // 配置
		if !fileExists(a.paths.Kernel()) {
			put("config", "配置文件", "skip", "", "没有内核，没法检查")
		} else if err := testConfig(a.paths.Kernel(), a.paths.Config(), a.paths.ConfigFile()); err != nil {
			put("config", "配置文件", "bad", "undo", "内核不认现在的配置：%v", err)
		} else {
			put("config", "配置文件", "ok", "", "内核检查通过")
		}
	})
	switch { // 节点
	case sources == 0:
		put("nodes", "节点", "warn", "import", "还没有节点。粘贴订阅或节点就能用")
	case nodes == 0:
		put("nodes", "节点", "bad", "import", "有 %d 个来源，但一个节点都没取到。更新订阅，或换一个订阅链接", sources)
	case nodes > 0:
		put("nodes", "节点", "ok", "", "%d 个节点", nodes)
	default:
		put("nodes", "节点", "ok", "", "%d 个来源", sources)
	}
	for _, q := range a.quota.View() {
		if q.Level == "empty" || q.Level == "expired" {
			put("quota", "订阅", "bad", "quota", "「%s」%s", q.Title, map[string]string{"empty": "流量用完了", "expired": "已经到期"}[q.Level])
			break
		}
	}
	wg.Go(func() { // 系统代理
		cur, err := a.switcher.sysGet()
		switch {
		case err != nil:
			put("system", "系统代理", "skip", "", "这台电脑读不到系统代理设置")
		case cur == "":
			put("system", "系统代理", "ok", "", "没有打开，或由全局接管代替")
		case cur == a.switcher.proxyAddr() && !running:
			put("system", "系统代理", "bad", "direct", "指着没在运行的代理，浏览器会打不开网页")
		case cur == a.switcher.proxyAddr():
			put("system", "系统代理", "ok", "", "指向本套件")
		case strings.HasPrefix(cur, "127.0.0.1:"):
			put("system", "系统代理", "warn", "", "指向另一个代理软件（%s）。那个软件要是没开着，浏览器会打不开网页", cur)
		default:
			put("system", "系统代理", "warn", "", "用的是别的代理")
		}
	})
	wg.Go(func() {
		if l := r.rivals(); len(l) > 0 {
			put("rivals", "别的代理软件", "warn", "", "%s 也开着，会和本套件抢网络。先退出它", strings.Join(l, "、"))
		} else {
			put("rivals", "别的代理软件", "ok", "", "没有发现冲突")
		}
	})
	wg.Go(func() { // 国内网站
		c, cancel := context.WithTimeout(ctx, 8*time.Second)
		defer cancel()
		if _, err := fetchText(c, "", r.directURL); err != nil {
			fix := ""
			if view.On || running {
				fix = "direct"
			}
			put("direct", "国内网站", "bad", fix, "打不开。先看看 Wi-Fi 或网线，校园网、酒店网要重新登录")
		} else {
			put("direct", "国内网站", "ok", "", "打得开")
		}
	})
	wg.Go(func() { // 外国网站
		if !running || sources == 0 {
			put("proxy", "外国网站", "skip", "", "代理没开或还没有节点，先不测")
			return
		}
		if e := r.egress(ctx); e.OK {
			put("proxy", "外国网站", "ok", "", "打得开，出口在%s，%d 毫秒", orElse(e.Label, "国外"), e.MS)
		} else {
			put("proxy", "外国网站", "bad", "repair", "%s", e.Error)
		}
	})
	wg.Wait()

	out := checkup{At: time.Now(), State: "ok", Items: []checkItem{}}
	bad := []string{}
	for _, id := range []string{"kernel", "config", "nodes", "quota", "system", "rivals", "direct", "proxy"} {
		it, ok := found[id]
		if !ok {
			continue
		}
		out.Items = append(out.Items, it)
		if it.State == "bad" || it.State == "warn" {
			bad = append(bad, it.Title)
			if it.State == "bad" || out.State == "ok" {
				out.State = it.State
			}
			if out.Suggest == "" && (it.Fix == "repair" || it.Fix == "direct" || it.Fix == "import") {
				out.Suggest = it.Fix
			}
		}
	}
	out.Summary = "都正常"
	if len(bad) > 0 {
		out.Summary = fmt.Sprintf("%d 处要看看：%s", len(bad), strings.Join(bad, "、"))
	}
	return out
}

func orElse(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

func fileExists(f string) bool { _, err := os.Stat(f); return err == nil }

// Rescue：direct 先恢复直连；repair 把代理修好；restart 重启内核。返回做了哪些事
func (r *rescuer) Rescue(ctx context.Context, action string) ([]string, error) {
	if !r.mu.TryLock() {
		return nil, fail(http.StatusConflict, "busy", "正在处理，等它好了再点")
	}
	defer r.mu.Unlock()
	a, p := r.app, r.app.paths
	if err := a.gate.take(compKernel); err != nil {
		return nil, err
	}
	defer a.gate.free(compKernel)
	did := []string{}
	switch action {
	case "direct":
		// 先关开关：网卡接管和系统代理都收回来，大多数时候这一步就够了，也不用管理员
		a.switcher.mu.Lock()
		err := a.switcher.turn(false, "")
		a.switcher.mu.Unlock()
		if err != nil {
			log.Printf("恢复直连：%v", err)
		} else {
			did = append(did, "代理已关，现在直连")
		}
		// 内核不回应却还占着服务，关开关管不到它，只能整个停掉
		if (err != nil || a.kernel.version() == "") && r.service(p).Running() {
			if err := r.elevate(p, "stop"); err != nil {
				return did, fail(http.StatusInternalServerError, "stop_failed", "代理服务没有停下来：%v", err)
			}
			did = append(did, "没有回应的代理服务已停下")
		} else if err != nil {
			return did, err
		}
		flushDNS()
		did = append(did, "DNS 缓存已清空")
	case "repair", "restart":
		if !fileExists(p.Kernel()) {
			return nil, fail(http.StatusConflict, "no_kernel", "找不到内核程序，多半被安全软件删了。把套件文件夹加进信任区，再运行一次安装程序")
		}
		if err := testConfig(p.Kernel(), p.Config(), p.ConfigFile()); err != nil {
			return nil, fail(http.StatusUnprocessableEntity, "bad_config", "内核不认现在的配置，重启也没用。去「订阅 → 配置与历史」撤销上一次改动：%v", err)
		}
		alive := a.kernel.version() != ""
		what := "restart"
		if !alive && !r.service(p).Running() {
			what = "start"
		}
		if err := r.elevate(p, what); err != nil {
			return nil, fail(http.StatusInternalServerError, "service_failed", "代理服务没有起来：%v", err)
		}
		for i := 0; i < 60 && a.kernel.version() == ""; i++ {
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-time.After(500 * time.Millisecond):
			}
		}
		if a.kernel.version() == "" {
			return nil, fail(http.StatusInternalServerError, "kernel_down", "服务起来了，但内核没有回应。先点「恢复直连」，再导出报告找人看")
		}
		did = append(did, map[string]string{"start": "代理服务已启动", "restart": "代理服务已重启"}[what])
		flushDNS()
	default:
		return nil, fail(http.StatusBadRequest, "bad_action", "action 可以是 direct（恢复直连）、repair（修好代理）、restart（重启内核）")
	}
	return did, nil
}

// ---------- 报告 ----------

var (
	uuidRe   = regexp.MustCompile(`[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}`)
	ipv4Re   = regexp.MustCompile(`\b(?:\d{1,3}\.){3}\d{1,3}\b`)
	ipv6Re   = regexp.MustCompile(`\[?\b(?:[0-9a-fA-F]{1,4}:){2,7}[0-9a-fA-F:]*\]?`)
	hostRe   = regexp.MustCompile(`(?i)\b(?:[a-z0-9_-]+\.)+[a-z][a-z0-9-]+\b`)
	secretRe = regexp.MustCompile(`\b[0-9A-Za-z+/_-]{24,}={0,2}`)
	homeRe   = regexp.MustCompile(`(?i)([a-z]:\\Users\\|/Users/|/home/)[^\\/\s"]+`)
	pairRe   = regexp.MustCompile(`(?i)\b(password|passwd|secret|token|uuid|psk|key)(["']?\s*[:=]\s*["']?)[^\s"',}]+`)
)

// scrub：日志里会有去过的网站、节点地址和密钥，发给别人之前全部盖掉，只留能看出毛病的部分
func scrub(s string) string {
	s = hideLinks(s)
	s = homeRe.ReplaceAllString(s, "${1}〈用户〉")
	s = pairRe.ReplaceAllString(s, "$1$2〈已隐藏〉")
	s = uuidRe.ReplaceAllString(s, "〈编号〉")
	s = ipv4Re.ReplaceAllStringFunc(s, func(ip string) string {
		if strings.HasPrefix(ip, "127.") || ip == "0.0.0.0" {
			return ip
		}
		return "〈地址〉"
	})
	s = ipv6Re.ReplaceAllStringFunc(s, func(m string) string {
		if strings.Count(m, ":") < 3 { // 08:15:30 这样的时间
			return m
		}
		return "〈地址〉"
	})
	s = hostRe.ReplaceAllStringFunc(s, func(d string) string {
		switch strings.ToLower(filepath.Ext(d)) {
		case ".yaml", ".exe", ".log", ".json", ".mrs", ".go", ".db", ".ps1", ".sh", ".dll", ".sys", ".txt":
			return d
		}
		return "〈网站〉"
	})
	return secretRe.ReplaceAllString(s, "〈已隐藏〉")
}

var logTrouble = regexp.MustCompile(`(?i)\b(error|warn|warning|fatal|panic)\b`)

func (r *rescuer) Report(ctx context.Context) string {
	a := r.app
	var b strings.Builder
	say := func(format string, args ...any) { fmt.Fprintf(&b, format+"\n", args...) }
	say("mihomo-kit 体检报告（节点、网站、地址和密钥都已隐藏，可以发给别人看）")
	say("时间：%s", time.Now().Format("2006-01-02 15:04:05 -0700"))
	say("系统：%s %s", runtime.GOOS, runtime.GOARCH)
	say("套件：%s", a.version)
	c := r.Check(ctx)
	say("\n== 体检：%s", c.Summary)
	for _, it := range c.Items {
		say("[%s] %s：%s", map[string]string{"ok": "正常", "warn": "注意", "bad": "有问题", "skip": "没测"}[it.State], it.Title, scrub(it.Detail))
	}
	say("\n== 状态")
	v := a.switcher.View()
	sources, nodes := a.nodeCount()
	say("代理开着：%v　网卡接管：%v　系统代理：%v　模式：%s　DNS 覆写：%s", v.On, v.Tun, v.SystemProxy, orElse(v.Mode, "-"), orElse(v.DNSGuard, "-"))
	say("节点来源：%d　节点：%d　混合端口：%d", sources, nodes, a.kernel.mixedPort())
	for _, x := range a.updatesView().Components {
		line := x.Name + "：" + x.Current
		if x.Last != nil && !x.Last.OK {
			line += "　上次更新没成功：" + scrub(x.Last.Error)
		}
		say("%s", line)
	}
	for _, f := range [][2]string{{"内核日志", "*.out.log"}, {"助手日志", "helper.log"}} {
		say("\n== %s里最近的警告和错误", f[0])
		lines := troubleLines(filepath.Join(a.paths.Logs(), f[1]), f[1] == "helper.log")
		if len(lines) == 0 {
			say("没有")
		}
		for _, l := range lines {
			say("%s", scrub(l))
		}
	}
	return b.String()
}

// troubleLines：最近的 25 条警告和错误。助手日志本来就只记要紧的事，全要
func troubleLines(glob string, all bool) []string {
	files, _ := filepath.Glob(glob)
	newest, at := "", time.Time{}
	for _, f := range files {
		if st, err := os.Stat(f); err == nil && st.ModTime().After(at) {
			newest, at = f, st.ModTime()
		}
	}
	if newest == "" {
		return nil
	}
	text, err := tailFile(newest, 256<<10)
	if err != nil {
		return nil
	}
	var out []string
	for _, l := range strings.Split(strings.TrimSpace(text), "\n") {
		if l = strings.TrimSpace(l); l != "" && (all || logTrouble.MatchString(l)) {
			if r := []rune(l); len(r) > 300 {
				l = string(r[:300]) + "…"
			}
			out = append(out, l)
		}
	}
	return out[max(len(out)-25, 0):]
}

// ---------- 新手引导 ----------

type welcomeView struct {
	Show    bool   `json:"show"`
	Sources int    `json:"sources"`
	Nodes   int    `json:"nodes"` // -1 = 内核没在运行
	On      bool   `json:"on"`
	OS      string `json:"os"`
}

// 图形安装包装完后留下这个文件，第一次打开面板时出现新手引导；看完就删
func welcomeFile(p Paths) string { return p.join(".welcome") }

func (a *App) welcome() welcomeView {
	s, n := a.nodeCount()
	v := welcomeView{Sources: s, Nodes: n, OS: runtime.GOOS}
	v.On = a.switcher.View().On
	v.Show = !a.settings.Get().WelcomeDone && s == 0 || fileExists(welcomeFile(a.paths))
	return v
}

// ---------- 接口 ----------

func (a *App) apiWelcome(*http.Request) (any, error) { return a.welcome(), nil }

func (a *App) apiWelcomeDone(*http.Request) (any, error) {
	if err := os.Remove(welcomeFile(a.paths)); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Printf("删新手引导标记：%v", err)
	}
	return map[string]bool{"ok": true}, a.settings.Update(func(s *Settings) { s.WelcomeDone = true })
}

func (a *App) apiEgress(r *http.Request) (any, error) {
	if a.kernel.version() == "" {
		return nil, errKernelDown
	}
	return a.rescue.egress(r.Context()), nil
}

func (a *App) apiCheckup(r *http.Request) (any, error) { return a.rescue.Check(r.Context()), nil }

func (a *App) apiRescue(r *http.Request) (any, error) {
	var in struct {
		Action string `json:"action"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	did, err := a.rescue.Rescue(r.Context(), in.Action)
	if err != nil {
		return nil, err
	}
	return map[string]any{"did": did, "checkup": a.rescue.Check(r.Context())}, nil
}

func (a *App) apiReport(r *http.Request) (any, error) {
	return map[string]string{"name": "mihomo-kit-report-" + time.Now().Format("20060102-1504") + ".txt", "text": a.rescue.Report(r.Context())}, nil
}
