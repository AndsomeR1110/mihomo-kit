package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func testApp(t *testing.T) *App {
	t.Helper()
	root := t.TempDir()
	write(t, root, "VERSION", "1.0.0")
	write(t, root, "config/config.template.yaml", "")
	a, err := newApp(Paths{root})
	if err != nil {
		t.Fatal(err)
	}
	return a
}

func TestIdentify(t *testing.T) {
	for host, want := range map[string]string{
		"chatgpt.com": "chatgpt", "cdn.oaistatic.com": "chatgpt", "claude.ai": "claude", "api.anthropic.com": "claude", "gemini.google.com": "gemini",
		"www.google.com": "google", "rr3---sn.googlevideo.com": "youtube", "youtubei.googleapis.com": "youtube", "notgoogle.com": "cat:other",
		"suno.com": "cat:ai", "142.250.1.1": "cat:ip", "2001:db8::1": "cat:ip", "": "cat:other", "GitHub.com.": "github",
	} {
		if got := identify(host); got != want {
			t.Errorf("%q → %s，应为 %s", host, got, want)
		}
	}
	for host, want := range map[string]string{"a.b.example.com": "example.com", "x.y.co.uk": "y.co.uk", "example.com": "example.com", "1.2.3.4": "1.2.3.4", "localhost": "localhost"} {
		if got := mainDomain(host); got != want {
			t.Errorf("mainDomain(%s) = %s", host, got)
		}
	}
	for p, want := range map[string]string{"chrome.exe": "Chrome", "Google Chrome Helper": "Chrome", "Notion Helper (Renderer)": "Notion", "foo.EXE": "foo", "": ""} {
		if got := appName(p, ""); got != want {
			t.Errorf("appName(%q) = %q，应为 %q", p, got, want)
		}
	}
	for _, s := range services {
		if categoryByKey[s.Cat] == nil {
			t.Errorf("%s 的分类 %s 不存在", s.Key, s.Cat)
		}
	}
}

func TestRegionOf(t *testing.T) {
	for name, want := range map[string]string{
		"🇭🇰 香港 01": "HK", "HK-1": "HK", "US-Reality": "US", "🇺🇸 洛杉矶 Hysteria2": "US", "日本 东京 IEPL": "JP", "[SG] Premium": "SG", "Plus 节点": "",
		"香港中转 🇯🇵 01": "JP", "United States 3": "US", "剩余流量：10GB": "", "Russia 1": "RU", "印尼 02": "ID", "印度 01": "IN", "台灣 HiNet": "TW", "家宽落地": "", "AUTO": "", "Indonesia": "ID", "UK London": "GB",
	} {
		if got := regionOf(name); got != want {
			t.Errorf("%q → %q，应为 %q", name, got, want)
		}
	}
}

func conn(id, host, app string, up, down int64, chains ...string) kernelConn {
	var c kernelConn
	c.ID, c.Metadata.Host, c.Metadata.Process, c.Upload, c.Download, c.Chains = id, host, app, up, down, chains
	c.ProviderChains = make([]string, len(chains))
	if len(chains) > 0 && chains[0] != "DIRECT" {
		c.ProviderChains[0] = "nodes"
	}
	return c
}

func TestCollectorAccounting(t *testing.T) {
	a := testApp(t)
	c := a.collector
	at := time.Date(2026, 12, 22, 13, 0, 0, 0, time.Local)
	sum := func(day time.Time, via string) *usageReport { return a.usage.Report(day, day, via) }

	// 助手启动前就有的流量不算
	c.take(at, &kernelConns{UploadTotal: 1000, DownloadTotal: 9000, Connections: []kernelConn{conn("a", "chatgpt.com", "chrome.exe", 100, 5000, "HK-1", "香港组")}})
	if r := sum(at, "all"); r.Bytes != 0 {
		t.Fatalf("启动前的流量不该算进来：%+v", r)
	}
	// 1 秒后：旧连接涨了，新连接冒出来，另有 300 字节来自已经结束的短连接
	c.take(at.Add(time.Second), &kernelConns{UploadTotal: 1200, DownloadTotal: 16100, Connections: []kernelConn{
		conn("a", "chatgpt.com", "chrome.exe", 200, 8000, "HK-1", "香港组"),
		conn("b", "rr1.googlevideo.com", "chrome.exe", 0, 3000, "🇯🇵 日本 1", "全部节点"),
		conn("c", "www.bilibili.com", "msedge.exe", 0, 900, "DIRECT"),
	}})
	r := sum(at, "proxy")
	if r.Proxy != 6100 || r.Direct != 900 || r.Untracked != 300 || r.Bytes != 6100 {
		t.Fatalf("合计不对：%+v", r)
	}
	if len(r.Services) != 2 || r.Services[0].Key != "chatgpt" || r.Services[0].Bytes != 3100 || r.Services[1].Key != "youtube" {
		t.Fatalf("服务不对：%+v", r.Services)
	}
	if r.Hours[13].Bytes != 6100 || r.Hours[13].By["ai"] != 3100 || r.Hours[13].By["video"] != 3000 {
		t.Fatalf("小时不对：%+v", r.Hours[13])
	}
	if len(r.Exits) != 2 || r.Exits[0].Region != "HK" || r.Exits[1].Region != "JP" {
		t.Fatalf("出口不对：%+v", r.Exits)
	}
	if v := c.View(); v.Down != 7100 || v.Up != 200 || len(v.Items) != 3 || v.Items[0].Label != "ChatGPT / GPT" {
		t.Fatalf("实时速度不对：%+v", v)
	}
	if n := c.usedBySub("nodes"); n != 6100 {
		t.Fatalf("经订阅节点的流量是 %d", n)
	}
	// 内核重启：总数变小，不能记成负数，也不能把重启后的累计当成这一秒的
	c.take(at.Add(2*time.Second), &kernelConns{UploadTotal: 10, DownloadTotal: 50000, Connections: []kernelConn{conn("z", "claude.ai", "", 10, 50000, "US-1", "美国组")}})
	if r := sum(at, "all"); r.Bytes != 7000 {
		t.Fatalf("内核重启那一下不该记：%d", r.Bytes)
	}
	c.take(at.Add(3*time.Second), &kernelConns{UploadTotal: 10, DownloadTotal: 50500, Connections: []kernelConn{conn("z", "claude.ai", "", 10, 50500, "US-1", "美国组")}})
	if r := sum(at, "all"); r.Bytes != 7500 {
		t.Fatalf("重启后应该继续记：%d", r.Bytes)
	}
	// 跨零点：各记各的，重新打开还在
	next := at.Add(12 * time.Hour)
	c.take(next, &kernelConns{UploadTotal: 10, DownloadTotal: 51500, Connections: []kernelConn{conn("z", "claude.ai", "", 10, 51500, "US-1", "美国组")}})
	a.usage.Flush()
	b := openUsage(a.paths, a.settings)
	if r := b.Report(at, next, "all"); r.Bytes != 8500 || len(r.Days) != 2 || r.Days[1].Bytes != 1000 {
		t.Fatalf("重新打开后不对：%+v", r)
	}
	if tl := b.Timeline(dayOf(at), "proxy"); len(tl) != 1 || tl[0].Hour != 13 || tl[0].Items[0].Label != "ChatGPT / GPT" || tl[0].Items[0].Apps[0] != "Chrome" {
		t.Fatalf("时间线不对：%+v", tl)
	}
	// 关掉「记到网站」后不再出现域名；关掉记录后不再写
	_ = a.settings.Update(func(s *Settings) { s.UsageHideSites = true })
	c.take(next.Add(time.Second), &kernelConns{UploadTotal: 10, DownloadTotal: 52500, Connections: []kernelConn{conn("n", "secret.example.com", "", 0, 1000, "US-1")}})
	_ = a.settings.Update(func(s *Settings) { s.UsageOff = true })
	c.take(next.Add(2*time.Second), &kernelConns{UploadTotal: 10, DownloadTotal: 99999, Connections: []kernelConn{conn("n", "secret.example.com", "", 0, 48499, "US-1")}})
	a.usage.Flush()
	text, _ := os.ReadFile(a.usage.file(dayOf(next)))
	if strings.Contains(string(text), "example.com") {
		t.Fatal("关掉后不该再记网站")
	}
	if r := a.usage.Report(next, next, "all"); r.Bytes != 2000 {
		t.Fatalf("关掉记录后不该再记：%d", r.Bytes)
	}
}

func TestUsageTidyAndClear(t *testing.T) {
	a := testApp(t)
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.Local)
	u := a.usage
	put := func(daysAgo int) string {
		d := now.AddDate(0, 0, -daysAgo)
		u.Add(d, "chatgpt", "openai.com", "Chrome", "HK-1", 1, 1000)
		u.Add(d, "chatgpt", "chatgpt.com", "Edge", "US-1", 1, 1000)
		u.Add(d, "youtube", "googlevideo.com", "Chrome", "DIRECT", 0, 500)
		u.Flush()
		return dayOf(d)
	}
	ancient, old, recent := put(800), put(100), put(10)
	put(0)
	u.Tidy(now)
	if _, err := os.Stat(u.file(ancient)); err == nil {
		t.Error("两年前的应该删掉")
	}
	d := u.Day(old)
	if len(d.Rows) != 2 || d.Rows[0].Hour != -1 || d.Rows[0].Site != "" || d.Rows[0].App != "" {
		t.Errorf("旧明细应该并成合计：%+v", d.Rows)
	}
	at := now.AddDate(0, 0, -100)
	if r := u.Report(at, at, "proxy"); r.Bytes != 2002 || r.Direct != 500 {
		t.Errorf("并完合计不该变：%+v", r)
	}
	if len(u.Day(recent).Rows) != 3 {
		t.Error("90 天内的明细要留着")
	}
	if err := u.Clear(recent); err != nil || len(u.days()) != 2 {
		t.Errorf("清除某天之前的：%v %v", err, u.days())
	}
	if err := u.Clear(""); err != nil || len(u.days()) != 0 || u.Report(now, now, "all").Bytes != 0 {
		t.Errorf("全部清除：%v %v", err, u.days())
	}
	// 坏掉的文件挪开，不挡继续记
	write(t, u.dir, dayOf(now)+".json", "{坏")
	u.day = ""
	u.Add(now, "claude", "", "", "US-1", 5, 5)
	if u.Report(now, now, "all").Bytes != 10 {
		t.Error("文件坏了也要能继续记")
	}
	if g, _ := filepath.Glob(filepath.Join(u.dir, "*.broken")); len(g) != 1 {
		t.Error("坏文件应该留一份")
	}
}

func TestParseRange(t *testing.T) {
	now := time.Date(2026, 12, 22, 0, 30, 0, 0, time.Local)
	for q, want := range map[string]string{"": "2026-12-22 2026-12-22 proxy", "range=yesterday&via=all": "2026-12-21 2026-12-21 all", "range=7d": "2026-12-16 2026-12-22 proxy",
		"range=month": "2026-12-01 2026-12-22 proxy", "range=2026-12-03..2026-12-05": "2026-12-03 2026-12-05 proxy", "range=2026-12-03": "2026-12-03 2026-12-03 proxy",
		"range=abc": "错", "range=2026-12-05..2026-12-03": "错", "via=x": "错"} {
		r, _ := http.NewRequest("GET", "/?"+q, nil)
		from, to, via, err := parseRange(r, now)
		got := dayOf(from) + " " + dayOf(to) + " " + via
		if err != nil {
			got = "错"
		}
		if got != want {
			t.Errorf("%s → %s，应为 %s", q, got, want)
		}
	}
}

func TestConfigSubscriptions(t *testing.T) {
	text := `mixed-port: 7897
proxy-providers:
  nodes:
    type: http
    url: "https://panel.example.com/sub/tok.yaml"   # 主订阅
    interval: 43200
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
  # >>> imported-providers >>>
  links:
    type: file
    path: ./private/links.txt
    health-check: {enable: true, url: https://www.gstatic.com/generate_204}
  sub-0a1b2c3d:
    type: http
    url: 'http://air.example/api?token=a&flag=clash'
  inline: {type: http, url: "https://b.example/s", health-check: {enable: true, url: "https://www.gstatic.com/generate_204"}}
  # <<< imported-providers <<<
rule-providers:
  ai: {type: http, url: "https://example.org/ai.mrs"}
`
	got := configSubscriptions(text)
	want := map[string]string{"nodes": "https://panel.example.com/sub/tok.yaml", "sub-0a1b2c3d": "http://air.example/api?token=a&flag=clash", "inline": "https://b.example/s"}
	if len(got) != len(want) {
		t.Fatalf("%v", got)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q", k, got[k])
		}
	}
}

func TestQuota(t *testing.T) {
	a := testApp(t)
	write(t, a.paths.Root, "config/config.yaml", "external-controller: 127.0.0.1:1\nproxy-providers:\n  nodes:\n    type: http\n    url: \"https://p.example/sub/tok.yaml\"\n")
	var asked []string
	expire := time.Now().Add(20 * 24 * time.Hour).Unix()
	hdr := func(used string, more ...string) http.Header {
		h := http.Header{}
		h.Set("Subscription-Userinfo", "upload="+used+"; download=0; total=100000000000; expire="+strconv.FormatInt(expire, 10))
		for i := 0; i+1 < len(more); i += 2 {
			h.Set(more[i], more[i+1])
		}
		return h
	}
	reply, fail := hdr("40000000000", "Profile-Usage-Url", "/sub/tok/usage", "Profile-Title", "base64:5a6J54S255qE6IqC54K5", "Profile-Web-Page-Url", "https://p.example/#/u/tok"), error(nil)
	a.quota.fetch = func(_ context.Context, u string) (http.Header, error) {
		asked = append(asked, u)
		return reply, fail
	}
	ctx := context.Background()
	a.quota.round(ctx)
	v := a.quota.View()
	if len(v) != 1 || v[0].Title != "安然的节点" || v[0].Left != 60000000000 || v[0].Level != "ok" || v[0].Estimated || v[0].Page != "https://p.example/#/u/tok" {
		t.Fatalf("%+v", v)
	}
	if b, _ := json.Marshal(v); strings.Contains(string(b), "/sub/tok") {
		t.Fatal("订阅地址不能出现在接口里")
	}
	// 本机又用了 5 GB：马上反映出来，标成估算
	a.collector.bySub["nodes"] += 5000000000
	if v := a.quota.View(); v[0].Left != 55000000000 || !v[0].Estimated {
		t.Fatalf("应该加上本机估算：%+v", v)
	}
	// 不到时间不重复问；到时间改问轻接口，报数后估算清零
	a.quota.round(ctx)
	a.quota.subs["nodes"].tried = time.Now().Add(-time.Minute)
	reply = hdr("96000000000")
	a.quota.round(ctx)
	if len(asked) != 2 || asked[1] != "https://p.example/sub/tok/usage" {
		t.Fatalf("问的地址不对：%v", asked)
	}
	if v := a.quota.View(); v[0].Left != 4000000000 || v[0].Level != "low" || v[0].Estimated || v[0].Title != "安然的节点" {
		t.Fatalf("%+v", v)
	}
	// 轻接口坏了退回整份订阅，数字保留上次的
	a.quota.subs["nodes"].tried = time.Time{}
	fail = errors.New("订阅服务器返回 404")
	a.quota.round(ctx)
	if v := a.quota.View(); v[0].Used != 96000000000 || v[0].Error == "" || a.quota.subs["nodes"].usageURL != "" {
		t.Fatalf("%+v", v)
	}
	// 别的站点报来的轻接口地址不认
	for _, bad := range []string{"https://evil.example/x", "http://p.example/x", "//evil.example/x", "javascript:1"} {
		if got := sameOriginURL("https://p.example/sub/tok.yaml", bad); got != "" {
			t.Errorf("%s 不该收：%s", bad, got)
		}
	}
	if _, _, _, ok := parseUserinfo("nonsense"); ok {
		t.Error("没有用量的头不该当成 0")
	}
	// 换了订阅，旧数字不能留着
	write(t, a.paths.Root, "config/config.yaml", "proxy-providers:\n  nodes:\n    type: http\n    url: https://other.example/s\n")
	fail = errors.New("x")
	a.quota.round(ctx)
	if v := a.quota.View(); v[0].Level != "unknown" || v[0].Used != 0 {
		t.Fatalf("%+v", v)
	}
}
