package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestScrubHidesEverythingPersonal(t *testing.T) {
	in := `time="2026-12-31T08:15:30+08:00" level=warning msg="[TCP] dial 默认出口 (match GeoSite/youtube) 127.0.0.1:51234(chrome.exe) --> www.youtube.com:443 error: 203.0.113.7:8443 connect error: i/o timeout"
pull https://sub.example.com/api?token=abcdef0123456789 fail
uuid: 00000000-0000-4000-8000-000000000001 password: hunter2 secret="0123456789abcdef0123456789abcdef"
C:\Users\zhangsan\mihomo\config.yaml [2001:db8::1]:443 /home/lisi/x`
	out := scrub(in)
	for _, leak := range []string{"youtube.com", "203.0.113.7", "sub.example", "abcdef0123", "00000000-0000", "hunter2", "0123456789abcdef", "zhangsan", "2001:db8", "lisi"} {
		if strings.Contains(out, leak) {
			t.Errorf("漏了 %s：\n%s", leak, out)
		}
	}
	for _, keep := range []string{"08:15:30", "i/o timeout", "127.0.0.1:51234", "chrome.exe", "config.yaml", "level=warning"} {
		if !strings.Contains(out, keep) {
			t.Errorf("%s 该留着：\n%s", keep, out)
		}
	}
}

func rescueApp(t *testing.T) (*App, *kernelRig, *[]string) {
	r := newKernelRig(t)
	a := r.App
	asked := []string{}
	a.rescue.service = func(Paths) kernelService { return r.svc }
	a.rescue.elevate = func(_ Paths, what string) error { asked = append(asked, what); return runService(r.svc, what) }
	a.rescue.rivals = func() []string { return nil }
	sys := ""
	a.switcher.sysGet = func() (string, error) { return sys, nil }
	a.switcher.sysSet = func(s string) error { sys = s; return nil }
	web := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ip=192.0.2.1\nloc=JP\n")) }))
	t.Cleanup(web.Close)
	a.rescue.directURL, a.rescue.traceURL = web.URL, web.URL
	return a, r, &asked
}

func item(c checkup, id string) checkItem {
	for _, it := range c.Items {
		if it.ID == id {
			return it
		}
	}
	return checkItem{}
}

func TestCheckupAndRescue(t *testing.T) {
	a, r, asked := rescueApp(t)
	ctx := context.Background()
	c := a.rescue.Check(ctx)
	if item(c, "kernel").State != "ok" || item(c, "config").State != "ok" || item(c, "direct").State != "ok" || item(c, "system").State != "ok" {
		t.Fatalf("%+v", c)
	}
	if n := item(c, "nodes"); n.Fix != "import" || c.Suggest != "import" {
		t.Errorf("没有节点应该建议去导入：%+v %s", n, c.Suggest)
	}
	a.rescue.rivals = func() []string { return []string{"Clash Verge"} }
	if it := item(a.rescue.Check(ctx), "rivals"); it.State != "warn" || !strings.Contains(it.Detail, "Clash Verge") {
		t.Errorf("%+v", it)
	}

	// 内核死了、系统代理还指着它：最常见的「网页全打不开」
	if err := r.svc.Stop(); err != nil {
		t.Fatal(err)
	}
	_ = a.switcher.sysSet(a.switcher.proxyAddr())
	c = a.rescue.Check(ctx)
	if item(c, "kernel").State != "bad" || item(c, "system").Fix != "direct" || c.State != "bad" || c.Suggest != "repair" {
		t.Fatalf("%+v", c)
	}
	did, err := a.rescue.Rescue(ctx, "direct")
	if err != nil || len(did) == 0 {
		t.Fatal(did, err)
	}
	if s, _ := a.switcher.sysGet(); s != "" || len(*asked) != 0 {
		t.Errorf("系统代理该关掉，也不该要管理员：%q %v", s, *asked)
	}
	did, err = a.rescue.Rescue(ctx, "repair")
	if err != nil || a.kernel.version() == "" || (*asked)[0] != "start" {
		t.Fatal(did, err, *asked)
	}
	if _, err = a.rescue.Rescue(ctx, "restart"); err != nil || (*asked)[1] != "restart" {
		t.Fatal(err, *asked)
	}
	if _, err = a.rescue.Rescue(ctx, "format"); err == nil {
		t.Error("不认识的动作该报错")
	}
	a.rescue.elevate = func(Paths, string) error { return errors.New("你在系统确认框里点了「否」") }
	if _, err = a.rescue.Rescue(ctx, "restart"); err == nil || !strings.Contains(err.Error(), "点了「否」") {
		t.Error(err)
	}

	write(t, a.paths.Root, "logs/helper.log", "2026-12-31 坏了 https://sub.example/SECRET\n")
	write(t, a.paths.Root, "logs/core.out.log", "level=info msg=\"www.private.example fine\"\nlevel=error msg=\"dial www.private.example:443\"\n")
	rep := a.rescue.Report(ctx)
	if strings.Contains(rep, "private.example") || strings.Contains(rep, "SECRET") || !strings.Contains(rep, "level=error") || strings.Contains(rep, "level=info") {
		t.Error(rep)
	}
}

func TestWelcomeShowsOnceForNewcomers(t *testing.T) {
	a := testApp(t)
	root := a.paths.Root
	write(t, root, "config/config.yaml", "proxy-providers:\n  nodes:\n    type: file\n    path: ./private/nodes.yaml\nrules: ['MATCH,DIRECT']\n")
	write(t, root, "config/private/nodes.yaml", "proxies: []\n")
	if v := a.welcome(); !v.Show || v.Sources != 0 || v.Nodes != -1 {
		t.Fatalf("没有节点时该出现：%+v", v)
	}
	write(t, root, "config/private/nodes.yaml", "proxies:\n  - {name: HK, type: ss, server: __HK_IP__}\n")
	if v := a.welcome(); !v.Show {
		t.Errorf("没改过的示例不算节点：%+v", v)
	}
	write(t, root, "config/private/nodes.yaml", "proxies:\n  - {name: HK, type: ss, server: 192.0.2.1}\n")
	if v := a.welcome(); v.Show || v.Sources != 1 {
		t.Errorf("老用户有节点，不该打扰：%+v", v)
	}
	write(t, root, ".welcome", "")
	if v := a.welcome(); !v.Show {
		t.Error("安装包刚装完，该出现一次")
	}
	if _, err := a.apiWelcomeDone(nil); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, ".welcome")); err == nil || a.welcome().Show {
		t.Error("看完就不再出现")
	}
	write(t, root, "config/private/nodes.yaml", "proxies: []\n")
	if a.welcome().Show {
		t.Error("说过知道了，就算删光节点也不再出现")
	}
}
