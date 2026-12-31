package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"
)

// 用真的内核跑：设了 MIHOMO_BIN 才跑（自动检查里会设）。
// 一个内核当「VPS」（socks 进、直连出），一个当套件自己的内核；网站是本机起的假服务器，靠 hosts 指过去。
type rig struct {
	t        *testing.T
	a        *App
	mixed    int
	site     string // 假网站的端口
	pulls    int
	userinfo string
	client   *http.Client
	cancel   context.CancelFunc
}

// freePort 给内核挑端口：TCP 和 UDP 都要能用（内核的本机端口两样都听；Windows 会把一段段端口单独留给 UDP 不让用），
// 而且避开系统随手分给连接用的那段，免得内核还没起来就被占走
func freePort(t *testing.T) int {
	t.Helper()
	for range 200 {
		addr := "127.0.0.1:" + strconv.Itoa(20000+rand.IntN(12000))
		l, err := net.Listen("tcp", addr)
		if err != nil {
			continue
		}
		u, err := net.ListenPacket("udp", addr)
		l.Close()
		if err != nil {
			continue
		}
		u.Close()
		return l.Addr().(*net.TCPAddr).Port
	}
	t.Fatal("找不到空闲端口")
	return 0
}

func startCore(t *testing.T, bin, dir string) {
	t.Helper()
	out, _ := os.Create(filepath.Join(dir, "core.log"))
	cmd := exec.Command(bin, "-d", dir)
	cmd.Stdout, cmd.Stderr = out, out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_, _ = cmd.Process.Wait()
		out.Close()
		if t.Failed() {
			b, _ := os.ReadFile(out.Name())
			t.Logf("%s：\n%s", dir, b)
		}
	})
}

func waitUntil(t *testing.T, what string, limit time.Duration, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(limit); time.Now().Before(end); time.Sleep(100 * time.Millisecond) {
		if ok() {
			return
		}
	}
	t.Fatalf("等不到：%s", what)
}

func newRig(t *testing.T, config func(r *rig, socks int, sub string) string, dead ...string) *rig {
	bin := os.Getenv("MIHOMO_BIN")
	if bin == "" {
		t.Skip("没设 MIHOMO_BIN")
	}
	r := &rig{t: t, userinfo: "upload=0; download=40000000000; total=100000000000; expire=" + strconv.FormatInt(time.Now().Add(240*time.Hour).Unix(), 10)}
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		n, _ := strconv.Atoi(strings.Trim(q.URL.Path, "/"))
		buf := make([]byte, 16<<10)
		time.Sleep(5 * time.Millisecond) // 延迟至少 1 毫秒，0 在内核里表示不通
		for n > 0 {
			k, _ := w.Write(buf[:min(n, len(buf))])
			if k == 0 {
				return
			}
			n -= k
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
			time.Sleep(20 * time.Millisecond) // 每秒约 800 KB：每次下载都跨过至少一次采样
		}
	}))
	t.Cleanup(site.Close)
	_, r.site, _ = net.SplitHostPort(site.Listener.Addr().String())
	old := testURL
	testURL = "http://127.0.0.1:" + r.site + "/1"
	t.Cleanup(func() { testURL = old })

	vps := t.TempDir()
	socks := freePort(t)
	write(t, vps, "config.yaml", fmt.Sprintf("mixed-port: %d\nmode: direct\nlog-level: warning\nipv6: false\n", socks))
	startCore(t, bin, vps)

	panel := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		w.Header().Set("Subscription-Userinfo", r.userinfo)
		w.Header().Set("Profile-Title", "base64:56S65L6L6K6i6ZiF")
		if q.URL.Path == "/sub/tok/usage" {
			w.WriteHeader(204) // 和 node-console 一样：只有响应头
			return
		}
		r.pulls++
		w.Header().Set("Profile-Usage-Url", "/sub/tok/usage")
		_, _ = io.WriteString(w, "proxies:\n")
		for _, n := range dead { // 连不上的节点：1 号端口没人听
			fmt.Fprintf(w, "  - {name: %q, type: socks5, server: 127.0.0.1, port: 1}\n", n)
		}
		for _, n := range []string{"🇭🇰 香港 01", "🇭🇰 香港 02", "🇺🇸 美国 01", "🇯🇵 日本 01", "🇯🇵 日本 02", "🇸🇬 新加坡 01"} {
			fmt.Fprintf(w, "  - {name: %q, type: socks5, server: 127.0.0.1, port: %d}\n", n, socks)
		}
	}))
	t.Cleanup(panel.Close)

	r.a = testApp(t)
	r.mixed = freePort(t)
	root := r.a.paths.Root
	write(t, root, "config/config.yaml", config(r, socks, panel.URL+"/sub/tok.yaml"))
	if err := copyFile(bin, r.a.paths.Kernel(), 0o755); err != nil {
		t.Fatal(err)
	}
	_ = r.a.settings.Update(func(s *Settings) { s.AutostartSet = true; s.Port = freePort(t) })
	startCore(t, bin, r.a.paths.Config())
	waitUntil(t, "内核启动", 15*time.Second, func() bool { return r.a.kernel.version() != "" })
	waitUntil(t, "订阅加载", 15*time.Second, func() bool {
		ps, err := r.a.kernel.providers()
		return err == nil && len(ps["nodes"].Proxies) == 6+len(dead)
	})
	ctx, cancel := context.WithCancel(context.Background())
	r.cancel = cancel
	done := make(chan error, 1)
	go func() { done <- r.a.run(ctx) }()
	t.Cleanup(func() { cancel(); <-done })
	waitUntil(t, "助手启动", 10*time.Second, func() bool { _, err := findDaemon(r.a.paths); return err == nil })
	pu, _ := url.Parse("http://127.0.0.1:" + strconv.Itoa(r.mixed))
	r.client = &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(pu), DisableKeepAlives: true}, Timeout: 20 * time.Second}
	return r
}

func (r *rig) fetch(host string, n int) {
	r.t.Helper()
	resp, err := r.client.Get(fmt.Sprintf("http://%s:%s/%d", host, r.site, n))
	if err != nil {
		r.t.Fatal(err)
	}
	defer resp.Body.Close()
	if got, _ := io.Copy(io.Discard, resp.Body); int(got) != n {
		r.t.Fatalf("%s：收到 %d，应为 %d", host, got, n)
	}
}

func (r *rig) api(method, path string, body, out any) error {
	r.t.Helper()
	e, err := findDaemon(r.a.paths)
	if err != nil {
		r.t.Fatal(err)
	}
	raw, err := callDaemon(r.a.paths, e, 30*time.Second, method, path, body)
	if err == nil && out != nil {
		err = json.Unmarshal(raw, out)
	}
	return err
}

func rigConfig(r *rig, _ int, sub string) string {
	return fmt.Sprintf(`mixed-port: %d
allow-lan: false
mode: rule
log-level: info
ipv6: false
external-controller: 127.0.0.1:%d
secret: "testsecret"
profile:
  store-selected: true
hosts:
  chatgpt.com: 127.0.0.1
  claude.ai: 127.0.0.1
  rr1.googlevideo.com: 127.0.0.1
  www.bilibili.com: 127.0.0.1
  www.reuters.com: 127.0.0.1
proxy-providers:
  nodes:
    type: http
    url: "%s"
    path: ./private/nodes.cache
    interval: 43200
    proxy: DIRECT
    health-check: {enable: false, url: "https://www.gstatic.com/generate_204", interval: 600}
  # >>> imported-providers >>>
  # <<< imported-providers <<<
proxy-groups:
  - name: 默认出口
    type: select
    proxies: [香港组, 美国组, 全部节点, 自动选择, DIRECT]

  - name: 香港组
    type: select
    include-all-providers: true
    filter: '(?i)^HK-|港|hong ?kong|🇭🇰|\bHK\b'
    empty-fallback: REJECT

  - name: 美国组
    type: select
    include-all-providers: true
    filter: '(?i)^US-|美国|美國|united ?states|🇺🇸|\bUSA?\b'
    empty-fallback: REJECT

  - name: 全部节点
    type: select
    include-all-providers: true
    empty-fallback: REJECT

  - name: 自动选择
    type: url-test
    include-all-providers: true
    url: https://www.gstatic.com/generate_204
    interval: 300
    lazy: true
    empty-fallback: REJECT

# ---------- 规则（自上而下，命中即停） ----------
rules:
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - DOMAIN-SUFFIX,xjtlu.edu.cn,DIRECT

  # 4. 必须走美国：Claude 及其关联服务、其他境外 AI
  - DOMAIN-SUFFIX,claude.ai,美国组
  - DOMAIN-SUFFIX,chatgpt.com,美国组
  - DOMAIN-SUFFIX,bilibili.com,DIRECT
  - MATCH,默认出口
tun:
  enable: false
`, r.mixed, freePort(r.t), sub)
}

func TestRealKernelTraffic(t *testing.T) {
	r := newRig(t, rigConfig)
	time.Sleep(1500 * time.Millisecond) // 等采样记下起点
	r.fetch("chatgpt.com", 900_000)
	r.fetch("rr1.googlevideo.com", 1_800_000)
	r.fetch("www.bilibili.com", 2_000_000)
	time.Sleep(1200 * time.Millisecond)

	var u usageReport
	if err := r.api("GET", "/api/usage?range=today&via=all", nil, &u); err != nil {
		t.Fatal(err)
	}
	got := map[string]usageItem{}
	for _, s := range u.Services {
		got[s.Key] = s
	}
	// 连接的尾巴（最后一次采样之后到关闭之间）会落到「短连接」，每项允许少一秒的量
	for k, want := range map[string]int64{"chatgpt": 900_000, "youtube": 1_800_000, "bilibili": 2_000_000} {
		if b := got[k].Bytes; b < want/5 || b > want*11/10 {
			t.Errorf("%s 记到 %d，实际 %d", k, b, want)
		}
	}
	if all := u.Bytes + u.Untracked; all < 4_700_000 || all > 4_900_000 {
		t.Errorf("总量 %d，实际约 4700000（分清 %d，分不清 %d）", all, u.Bytes, u.Untracked)
	}
	regions := map[string]bool{}
	for _, e := range u.Exits {
		regions[e.Region+e.Label] = true
	}
	if !regions["US🇺🇸 美国 01"] || !regions["HK🇭🇰 香港 01"] || !regions["直连"] {
		t.Errorf("出口：%+v", u.Exits)
	}

	// 剩余流量：服务器报 60 GB，加上本机刚用掉的
	var q struct{ Subscriptions []QuotaItem }
	waitUntil(t, "剩余流量", 10*time.Second, func() bool {
		return r.api("GET", "/api/quota", nil, &q) == nil && len(q.Subscriptions) == 1 && q.Subscriptions[0].Level == "ok"
	})
	s := q.Subscriptions[0]
	if s.Title != "示例订阅" || s.Total != 100000000000 || s.Left > 60000000000 || s.Left < 59990000000 {
		t.Errorf("剩余流量：%+v", s)
	}
	pulls := r.pulls
	r.userinfo = "upload=0; download=70000000000; total=100000000000"
	time.Sleep(5100 * time.Millisecond)
	if err := r.api("POST", "/api/quota/refresh", nil, &q); err != nil || q.Subscriptions[0].Left > 30000000000 {
		t.Errorf("刷新后应该马上变：%+v %v", q, err)
	}
	if r.pulls != pulls {
		t.Error("有轻接口时不该再整份拉订阅")
	}

	// 关掉助手再打开，记录还在
	r.cancel()
	waitUntil(t, "助手退出", 10*time.Second, func() bool { _, err := findDaemon(r.a.paths); return err != nil })
	time.Sleep(300 * time.Millisecond)
	if again := openUsage(r.a.paths, r.a.settings).Report(time.Now(), time.Now(), "all"); again.Bytes < u.Bytes {
		t.Errorf("重启后少了：%d < %d", again.Bytes, u.Bytes)
	}
}

func switchConfig(r *rig, socks int, sub string) string {
	c := rigConfig(r, socks, sub)
	hosts := ""
	for _, h := range []string{"www.google.com", "gemini.google.com", "openrouter.ai", "a.example.com", "www.youtube.com", "github.com"} {
		hosts += "  " + h + ": 127.0.0.1\n"
	}
	c = strings.Replace(c, "hosts:\n", "hosts:\n"+hosts, 1)
	c = strings.Replace(c, "\n# ---------- 规则（", "\nrule-providers:\n  ai:                         # 二进制规则集\n    type: file\n    behavior: domain\n    format: mrs\n    path: ./ruleset/ai.mrs\n\n# ---------- 规则（", 1)
	return strings.Replace(c, "  - DOMAIN-SUFFIX,chatgpt.com,美国组\n", "  - DOMAIN-SUFFIX,chatgpt.com,美国组\n  - RULE-SET,ai,美国组\n", 1)
}

// chain：真的打开一次这个网站，看内核把它从哪送出去
func (r *rig) chain(host string) []string {
	r.t.Helper()
	done := make(chan struct{})
	go func() { defer close(done); r.fetch(host, 300_000) }()
	defer func() { <-done }()
	var got []string
	waitUntil(r.t, "看到 "+host+" 的连接", 5*time.Second, func() bool {
		var k kernelConns
		if r.a.kernel.get("/connections", &k) != nil {
			return false
		}
		for _, c := range k.Connections {
			if c.host() == host && len(c.Chains) > 0 {
				got = append([]string{}, c.Chains...)
				return true
			}
		}
		return false
	})
	for i, j := 0, len(got)-1; i < j; i, j = i+1, j-1 {
		got[i], got[j] = got[j], got[i]
	}
	return got
}

func TestRealKernelSwitch(t *testing.T) {
	bin := os.Getenv("MIHOMO_BIN")
	r := newRig(t, func(r *rig, socks int, sub string) string {
		// 做一个 mrs 规则集
		dir := filepath.Join(r.a.paths.Config(), "ruleset")
		write(t, r.a.paths.Root, "config/ruleset/ai.yaml", "payload:\n  - '+.openrouter.ai'\n  - '+.gemini.google.com'\n")
		if out, err := exec.Command(bin, "convert-ruleset", "domain", "yaml", filepath.Join(dir, "ai.yaml"), filepath.Join(dir, "ai.mrs")).CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
		return strings.ReplaceAll(switchConfig(r, socks, sub), "https://www.gstatic.com/generate_204", "http://127.0.0.1:"+r.site+"/1")
	}, "🇭🇰 香港 00", "🇰🇷 韩国 01")
	orig := r.a.paths.configText()

	var v switchView
	get := func() switchView {
		t.Helper()
		v = switchView{}
		if err := r.api("GET", "/api/switch", nil, &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	names := func() string {
		s := []string{}
		for _, c := range v.Choices {
			s = append(s, c.Key+strconv.Itoa(c.Nodes))
		}
		return strings.Join(s, " ")
	}
	get()
	if !v.Running || v.Exit == nil || v.Exit.Choice != "HK" || !strings.HasSuffix(names(), "HK3 JP2 KR1 SG1 US1") || !strings.HasPrefix(names(), "auto") {
		t.Fatalf("%+v %s", v.Exit, names())
	}

	// 选日本：订阅里有、配置里还没有这个分组，自动补上
	exit := func(to string) error { return r.api("POST", "/api/exit", map[string]any{"to": to}, &v) }
	if err := exit("JP"); err != nil {
		t.Fatal(err)
	}
	if v.Exit.Choice != "JP" || v.Exit.Region != "JP" {
		t.Fatalf("%+v", v.Exit)
	}
	if c := r.chain("www.reuters.com"); len(c) != 3 || c[0] != "默认出口" || c[1] != "日本组" || regionOf(c[2]) != "JP" {
		t.Fatalf("实际走了 %v", c)
	}
	// 都不通的国家：说清楚，不切
	if err := exit("韩国"); err == nil || !strings.Contains(err.Error(), "连不上") || get().Exit.Choice != "JP" {
		t.Fatalf("%v %+v", err, v.Exit)
	}
	if err := exit("巴西"); err == nil {
		t.Fatal("没有的国家应该报错")
	}
	// 香港组原来选的节点（第一个）是坏的，切过去时自动换成能用的
	if err := exit("香港"); err != nil || v.Exit.Choice != "HK" || v.Exit.Node == "🇭🇰 香港 00" {
		t.Fatalf("%v %+v", err, v.Exit)
	}
	if err := exit("🇯🇵 日本 02"); err != nil || v.Exit.Node != "🇯🇵 日本 02" {
		t.Fatalf("%v %+v", err, v.Exit)
	}
	if err := exit("auto"); err != nil || v.Exit.Choice != "auto" {
		t.Fatalf("%v %+v", err, v.Exit)
	}

	// 单独指定服务和网站
	var rt routesView
	svc := func(key, to string) {
		t.Helper()
		if err := r.api("PUT", "/api/routes/service", map[string]any{"service": key, "to": to}, &rt); err != nil {
			t.Fatal(key, to, err)
		}
	}
	site := func(match, to string) {
		t.Helper()
		if err := r.api("PUT", "/api/routes/site", map[string]any{"match": match, "to": to}, &rt); err != nil {
			t.Fatal(match, to, err)
		}
	}
	svc("chatgpt", "JP")
	svc("Google", "SG")
	svc("youtube", "🇭🇰 香港 02")
	site("https://a.example.com/x?y=1", "US")
	row := func(key string) routeRow {
		for _, s := range rt.Services {
			if s.Key == key {
				return s
			}
		}
		t.Fatalf("没有 %s", key)
		return routeRow{}
	}
	if x := row("chatgpt"); !x.Custom || x.To != "JP" || x.Region != "JP" {
		t.Errorf("%+v", x)
	}
	if x := row("claude"); x.Custom || x.To != "US" || x.Region != "US" {
		t.Errorf("%+v", x)
	}
	// 页面上写的，和内核真的送出去的，一家一家对
	want := map[string]string{"chatgpt.com": "JP", "claude.ai": "US", "www.google.com": "SG", "gemini.google.com": "US", "openrouter.ai": "US", "a.example.com": "US", "www.youtube.com": "HK", "www.bilibili.com": ""}
	for h, reg := range want {
		real := r.chain(h)
		var e explainView
		if err := r.api("GET", "/api/explain?host="+h, nil, &e); err != nil {
			t.Fatal(h, err)
		}
		if h == "www.bilibili.com" {
			e.Host = h // 查的时候去掉了 www.
		}
		if strings.Join(real, "→") != strings.Join(e.Chain, "→") || regionOf(real[len(real)-1]) != reg {
			t.Errorf("%s：内核走 %v，助手说 %v（%s）", h, real, e.Chain, e.Rule)
		}
	}
	if text := r.a.paths.configText(); !strings.Contains(text, "# 4. 必须走美国") || !strings.Contains(text, "path: ./ruleset/ai.mrs") {
		t.Error("用户自己的内容不该动")
	}

	// 恢复：两样都取消以后，只剩地区分组
	svc("chatgpt", "")
	svc("google", "")
	svc("youtube", "")
	site("a.example.com", "")
	text := r.a.paths.configText()
	if strings.Contains(text, "kit-routes") || strings.Contains(text, "kit-rules") || strings.Contains(text, "kit-sites") || strings.Contains(text, "kit-sets") {
		t.Error(text)
	}
	if row("chatgpt").To != "US" {
		t.Errorf("%+v", row("chatgpt"))
	}

	// 内核不认的配置：不写进去、不影响正在跑的
	if _, err := r.a.switcher.changer.Edit("测试", "写坏", func(c *confText) error { c.lines = append(c.lines, "proxy-groups: 坏"); return nil }); err == nil || r.a.paths.configText() != text {
		t.Fatalf("坏配置应该拦下：%v", err)
	}
	// 一路撤销，回到最初
	n := 0
	for ; n < 20; n++ {
		if err := r.api("POST", "/api/undo", nil, nil); err != nil {
			if !strings.Contains(err.Error(), "没有可以撤销") {
				t.Fatal(err)
			}
			break
		}
	}
	if n != 9 || r.a.paths.configText() != orig {
		t.Errorf("撤销了 %d 次，配置没回到原样", n)
	}
	// 模式
	if err := r.api("POST", "/api/switch", map[string]any{"mode": "global"}, &v); err != nil || v.Mode != "global" || configScalar(r.a.paths.configText(), "mode", "") != "global" {
		t.Fatalf("%v %+v", err, v)
	}
	if c := r.chain("www.bilibili.com"); c[0] != "GLOBAL" || c[1] != "默认出口" {
		t.Errorf("全局模式走了 %v", c)
	}
}

// TestRealKernelTun：真的开关一次 TUN 和防 DNS 泄露。要在独立的网络空间里跑（unshare -n），不然会把整台机器的网接管了
func TestRealKernelTun(t *testing.T) {
	if os.Getenv("KIT_TEST_TUN") == "" {
		t.Skip("没设 KIT_TEST_TUN")
	}
	r := newRig(t, func(r *rig, socks int, sub string) string {
		c := rigConfig(r, socks, sub)
		for _, f := range []string{"on.yaml", "off.yaml"} {
			b, err := os.ReadFile("../config/dns/" + f)
			if err != nil {
				t.Fatal(err)
			}
			b = []byte(regexp.MustCompile(`(?m)^.*rule-set:.*\n`).ReplaceAllString(string(b), "")) // 测试里没下载规则集
			write(t, r.a.paths.Root, "config/dns/"+f, string(b))
		}
		tpl := templateConf(t)
		a, b := tpl.section("tun")
		tpl.lines = tpl.lines[a:b]
		tpl.setScalar("tun", "enable", "false")
		return strings.Replace(c, "tun:\n  enable: false\n", "dns:\n  enable: false\n"+tpl.String()+"\n", 1)
	})
	var v switchView
	set := func(body map[string]any) error { v = switchView{}; return r.api("POST", "/api/switch", body, &v) }
	saved := func(key string) string { return parseConf(r.a.paths.configText()).scalarIn("tun", key) }
	if err := set(map[string]any{"on": true}); err != nil || !v.On || !v.Tun || saved("enable") != "true" {
		t.Fatalf("%v %+v", err, v)
	}
	guard := v.DNSGuard
	err := set(map[string]any{"dns_guard": true})
	c, _ := r.a.kernel.configs()
	switch {
	case err == nil:
		if v.DNSGuard != "on" || !v.Tun || !c.Tun.StrictRoute || !c.Tun.Enable {
			t.Fatalf("%+v %+v", v, c)
		}
	case strings.Contains(err.Error(), "已退回原样"): // 有的容器不支持 IPv6，strict-route 建不起来：正好看退得干不干净
		t.Log(err)
		if !c.Tun.Enable || c.Tun.StrictRoute || r.a.switcher.dnsGuard() != guard {
			t.Fatalf("没退干净：%+v", c)
		}
	default:
		t.Fatal(err)
	}
	if err := r.api("POST", "/api/exit", map[string]any{"to": "US"}, &v); err != nil || !v.Tun {
		t.Fatalf("%v %+v", err, v) // 换国家不能把 TUN 弄掉
	}
	if err := set(map[string]any{"dns_guard": false}); err != nil || v.DNSGuard != "off" || !v.Tun {
		t.Fatalf("%v %+v", err, v)
	}
	if err := set(map[string]any{"on": false}); err != nil || v.On || v.Tun || saved("enable") != "false" {
		t.Fatalf("%v %+v", err, v)
	}
	if err := set(map[string]any{"mode": "direct"}); err != nil {
		t.Fatal(err)
	}
	if err := set(map[string]any{"on": true}); err != nil || !v.On || v.Mode != "rule" {
		t.Fatalf("从直连打开应该回到规则模式：%v %+v", err, v)
	}
}

// Agent 能用的几样，接着真内核走一遍
func TestRealKernelAgent(t *testing.T) {
	r := newRig(t, rigConfig)
	orig := r.a.paths.configText()
	var got map[string]any
	if err := r.api("GET", "/api/config?section=proxy-providers", nil, &got); err != nil || strings.Contains(got["text"].(string), "/sub/tok") || !strings.Contains(got["text"].(string), hidden) {
		t.Fatalf("%v %v", err, got)
	}
	edit := func(old, repl string, dry bool) error {
		return r.api("POST", "/api/config", map[string]any{"old": old, "new": repl, "what": "测试改动", "dry_run": dry}, nil)
	}
	for _, x := range [][2]string{{"没有这段", "x"}, {"type: select", "type: x"}, {"external-controller: 127.0.0.1", "external-controller: 0.0.0.0"}, {"  - MATCH,默认出口", "  - MATCH,不存在的组"}} {
		if err := edit(x[0], x[1], false); err == nil || r.a.paths.configText() != orig {
			t.Errorf("该拦下：%s → %s（%v）", x[0], x[1], err)
		}
	}
	add := "  - DOMAIN-SUFFIX,reuters.com,美国组\n  - MATCH,默认出口"
	if err := edit("  - MATCH,默认出口", add, true); err != nil || r.a.paths.configText() != orig {
		t.Fatalf("只检查不该写：%v", err)
	}
	if err := edit("  - MATCH,默认出口", add, false); err != nil {
		t.Fatal(err)
	}
	if c := r.chain("www.reuters.com"); c[0] != "美国组" {
		t.Errorf("改完没生效：%v", c)
	}
	var ch struct{ Changes []changeRecord }
	if err := r.api("GET", "/api/changes", nil, &ch); err != nil || len(ch.Changes) != 1 || ch.Changes[0].What != "测试改动" || ch.Changes[0].By != "命令行" || ch.Changes[0].Before != "" {
		t.Fatalf("%v %+v", err, ch)
	}
	if err := r.api("POST", "/api/undo", nil, nil); err != nil || r.a.paths.configText() != orig {
		t.Fatalf("撤销：%v", err)
	}
}

// 导入走的是套件原来的脚本，只有 Windows 和 macOS 有
func TestRealKernelImport(t *testing.T) {
	if runtime.GOOS == "linux" {
		t.Skip("Linux 上没有导入脚本")
	}
	r := newRig(t, rigConfig)
	root := r.a.paths.Root
	for _, dir := range []string{"scripts", "macos/scripts"} {
		if err := os.CopyFS(filepath.Join(root, dir), os.DirFS(filepath.Join("..", dir))); err != nil {
			t.Fatal(err)
		}
	}
	for _, f := range []string{"panel.cmd", "config/config.template.yaml", "config/dns/on.yaml", "config/dns/off.yaml"} {
		if _, err := os.Stat(filepath.Join(root, f)); err != nil {
			if err := copyFile(filepath.Join("..", f), filepath.Join(root, f), 0o644); err != nil {
				t.Fatal(err)
			}
		}
	}
	var out struct{ Report []string }
	if err := r.api("POST", "/api/import", map[string]any{"text": "ss://YWVzLTEyOC1nY206dGVzdA==@127.0.0.1:9#%F0%9F%87%B9%F0%9F%87%BC%20TW-导入"}, &out); err != nil {
		t.Fatal(err)
	}
	t.Log(out.Report)
	waitUntil(t, "新节点", 10*time.Second, func() bool {
		all, err := r.a.kernel.proxies()
		return err == nil && len(regionNodes(all)["TW"]) == 1
	})
}

// 真的把一个内核换成另一个：真下载、真解压、真 -t、真的由单独的进程停启和探活。
// MIHOMO_BIN 是旧的，MIHOMO_BIN_NEW 是新的；系统服务用一个脚本代替（Windows 上真的服务见 .github/ci/kernel-update-smoke.ps1）
func TestRealKernelSwap(t *testing.T) {
	old, next := os.Getenv("MIHOMO_BIN"), os.Getenv("MIHOMO_BIN_NEW")
	if old == "" || next == "" || runtime.GOOS == "windows" {
		t.Skip("没设 MIHOMO_BIN 和 MIHOMO_BIN_NEW")
	}
	a := testApp(t)
	p := a.paths
	root := p.Root
	write(t, root, "config/config.yaml", fmt.Sprintf("mixed-port: %d\nexternal-controller: 127.0.0.1:%d\nsecret: s\nmode: rule\nproxies: [{name: a, type: socks5, server: 127.0.0.1, port: 1}]\nproxy-groups: [{name: 默认出口, type: select, proxies: [a]}]\nrules: ['MATCH,默认出口']\n", freePort(t), freePort(t)))
	svc := filepath.Join(root, "svc.sh")
	write(t, root, "svc.sh", `#!/bin/sh
cd "$(dirname "$0")" || exit 1
alive() { [ -f svc.pid ] && kill -0 "$(cat svc.pid)" 2>/dev/null; }
case "$1" in
  running) alive ;;
  stop) alive && kill "$(cat svc.pid)"; i=0; while alive && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; ! alive ;;
  start) alive || { nohup ./bin/mihomo -d ./config >core.log 2>&1 & echo $! > svc.pid; } ;;
esac
`)
	_ = os.Chmod(svc, 0o755)
	if out, err := exec.Command("go", "build", "-ldflags", "-X main.testService="+svc+" -X main.kernelSettle=1s", "-o", p.DaemonExe(), ".").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	if err := copyFile(old, p.Kernel(), 0o755); err != nil {
		t.Fatal(err)
	}
	sys := scriptKernel(svc)
	if err := sys.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sys.Stop() })
	waitUntil(t, "旧内核", 20*time.Second, func() bool { return a.kernel.version() != "" })
	from, to := trimV(a.kernel.version()), ""
	if v, err := kernelVersionOf(next); err != nil {
		t.Fatal(err)
	} else {
		to = v
	}
	srv := httptest.NewServer(http.FileServer(http.Dir(filepath.Join(root, "pkg"))))
	t.Cleanup(srv.Close)
	pkg := packCore(t, next)
	write(t, root, "pkg/"+kernelAssetName(to), string(pkg))
	k := a.kernelUp
	k.fileURLs = func(_, f string) []string { return []string{srv.URL + "/" + f} }
	k.service = func(Paths) kernelService { return sys }
	k.upstream = &KernelRelease{Version: to, Assets: map[string]KernelAsset{kernelPlatform(): {File: kernelAssetName(to), Size: int64(len(pkg)), SHA256: sumOf(pkg)}}}
	run := func(do func() error, want string) {
		t.Helper()
		if err := do(); err != nil {
			t.Fatal(err)
		}
		waitUntil(t, "换完", 60*time.Second, func() bool { return k.component().State == "idle" })
		v := k.component()
		if v.Last == nil || !v.Last.OK || v.Current != want || trimV(a.kernel.version()) != want {
			t.Fatalf("应该是 %s：%+v %+v，跑的是 %s\n%s", want, v, v.Last, a.kernel.version(), read(t, root, "logs/helper.log"))
		}
	}
	run(func() error { return k.Apply("") }, to)
	run(k.Rollback, from)
}

// 装着系统服务的真机器上换内核（Windows 服务 / launchd）：换成新的、退回来、换一个起不来的看它自己换回来。
// KIT_TEST_SERVICE = 已经装好服务的套件目录，MIHOMO_BIN_NEW = 新内核。见 .github/ci/kernel-update-smoke.*
func TestInstalledKernelUpdate(t *testing.T) {
	root, next := os.Getenv("KIT_TEST_SERVICE"), os.Getenv("MIHOMO_BIN_NEW")
	if root == "" || next == "" {
		t.Skip("没设 KIT_TEST_SERVICE")
	}
	p := Paths{root}
	to, err := kernelVersionOf(next)
	if err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, ok := files[filepath.Base(r.URL.Path)]
		if !ok {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write(b)
	}))
	defer srv.Close()
	recommend := func(version, bin string) {
		pkg := packCore(t, bin)
		files[kernelAssetName(version)] = pkg
		b, err := signManifest(testSeed, Manifest{Version: "1.0.0", File: "none.zip", Size: 1, SHA256: strings.Repeat("0", 64),
			Kernel: &KernelRelease{Version: version, Assets: map[string]KernelAsset{kernelPlatform(): {File: kernelAssetName(version), Size: int64(len(pkg)), SHA256: sumOf(pkg)}}}})
		if err != nil {
			t.Fatal(err)
		}
		files[manifestName] = b
	}
	flags := "-X main.buildVersion=1.0.0 -X main.updateKey=" + publicKeyOf(testSeed) + " -X main.updateBase=" + srv.URL + "/ -X main.kernelBase=" + srv.URL + "/"
	for f, extra := range map[string]string{p.CLIExe(): "", p.DaemonExe(): map[bool]string{true: " -H=windowsgui"}[runtime.GOOS == "windows"]} {
		if out, err := exec.Command("go", "build", "-ldflags", flags+extra, "-o", f, ".").CombinedOutput(); err != nil {
			t.Fatalf("%v\n%s", err, out)
		}
	}
	run := func(args ...string) (string, error) {
		out, err := exec.Command(p.CLIExe(), append([]string{"--root", root}, args...)...).CombinedOutput()
		t.Logf("kit %s\n%s", strings.Join(args, " "), out)
		return string(out), err
	}
	defer func() {
		_, _ = run("uninstall")
		if t.Failed() {
			b, _ := os.ReadFile(p.join("logs", "helper.log"))
			t.Logf("%s", b)
		}
	}()
	sys := systemKernel(p)
	running := func() string {
		return trimV(newKernel(p).version())
	}
	from := running()
	if from == "" || !sys.Running() {
		t.Fatalf("服务还没跑起来：%q", from)
	}
	expect := func(want string) {
		t.Helper()
		if got := running(); got != want || !sys.Running() {
			t.Fatalf("应该在跑 %s，现在是 %q（服务在跑：%v）", want, got, sys.Running())
		}
	}

	recommend(to, next)
	if out, err := run("update", "kernel"); err != nil {
		t.Fatalf("更新：%v %s", err, out)
	}
	expect(to)
	if out, err := run("rollback", "kernel"); err != nil {
		t.Fatalf("退回：%v %s", err, out)
	}
	expect(from)
	recommend("1.99.0", fakeCore(t, "1.99.0", "crash"))
	if out, err := run("update", "kernel"); err == nil || !strings.Contains(out, "已自动换回") {
		t.Fatalf("起不来的内核应该自动换回来：%v %s", err, out)
	}
	expect(from)
	recommend("1.99.1", fakeCore(t, "1.99.1", "strict"))
	if out, err := run("update", "kernel"); err == nil || !strings.Contains(out, "不认现在的") {
		t.Fatalf("预检没过不该换：%v %s", err, out)
	}
	expect(from)
}
