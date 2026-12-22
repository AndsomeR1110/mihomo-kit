package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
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

func freePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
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

func newRig(t *testing.T, config func(r *rig, socks int, sub string) string) *rig {
	bin := os.Getenv("MIHOMO_BIN")
	if bin == "" {
		t.Skip("没设 MIHOMO_BIN")
	}
	r := &rig{t: t, userinfo: "upload=0; download=40000000000; total=100000000000; expire=" + strconv.FormatInt(time.Now().Add(240*time.Hour).Unix(), 10)}
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		n, _ := strconv.Atoi(strings.Trim(q.URL.Path, "/"))
		buf := make([]byte, 16<<10)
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

	vps := t.TempDir()
	socks := freePort(t)
	write(t, vps, "config.yaml", fmt.Sprintf("mixed-port: %d\nmode: direct\nlog-level: warning\nipv6: false\n", socks))
	startCore(t, bin, vps)

	panel := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		w.Header().Set("Subscription-Userinfo", r.userinfo)
		w.Header().Set("Profile-Title", "base64:5a6J54S255qE6IqC54K5")
		if q.URL.Path == "/sub/tok/usage" {
			w.WriteHeader(204) // 和 node-console 一样：只有响应头
			return
		}
		r.pulls++
		w.Header().Set("Profile-Usage-Url", "/sub/tok/usage")
		_, _ = io.WriteString(w, "proxies:\n")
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
		return err == nil && len(ps["nodes"].Proxies) == 6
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
	if s.Title != "安然的节点" || s.Total != 100000000000 || s.Left > 60000000000 || s.Left < 59990000000 {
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
