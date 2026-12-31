package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPanelUpdateAndRollback(t *testing.T) {
	a := testApp(t)
	root := a.paths.Root
	write(t, root, "scripts/panel-branding.ps1", read(t, "..", "scripts/panel-branding.ps1"))
	write(t, root, "panel-icon.svg", "<svg/>")
	write(t, root, "config/ui/index.html", "<html><head></head><title>zashboard</title></html>")
	write(t, root, "config/ui/.kit-version", "v3.30.0\n")
	write(t, root, "config/ui/assets/old.js", "旧")
	pkg := zipOf(t, map[string][]byte{"dist/index.html": []byte(`<html><head><meta charset="UTF-8"><title>zashboard</title></head></html>`), "dist/assets/new.js": []byte("新")})
	digest := "sha256:" + sumOf(pkg)
	tag := "v3.31.0"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/latest" {
			_ = json.NewEncoder(w).Encode(map[string]any{"tag_name": tag, "body": "x", "assets": []any{map[string]any{"name": "dist.zip", "size": len(pkg), "digest": digest}}})
			return
		}
		_, _ = w.Write(pkg)
	}))
	defer srv.Close()
	u := a.panelUp
	u.latestURL, u.fileURLs = srv.URL+"/latest", func(string) []string { return []string{srv.URL + "/dist.zip"} }
	run := func(do func() error) componentView {
		t.Helper()
		if err := do(); err != nil {
			t.Fatal(err)
		}
		waitUntil(t, "换面板", 20*time.Second, func() bool { return u.component().State == "idle" })
		return u.component()
	}
	check := func() {
		t.Helper()
		if err := u.Check(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if err := u.Apply(); err == nil {
		t.Fatal("还没查过不该能更新")
	}
	check()
	if v := u.component(); !v.Available || !v.Notify || v.Current != "3.30.0" || v.Latest != "3.31.0" || v.Previous != "" {
		t.Fatalf("%+v", v)
	}
	v := run(u.Apply)
	if !v.Last.OK || v.Current != "3.31.0" || v.Previous != "3.30.0" || v.Available {
		t.Fatalf("%+v %+v", v, v.Last)
	}
	html := read(t, root, "config/ui/index.html")
	if !strings.Contains(html, `<meta charset="UTF-8">`+"\n    "+`<script src="./kit-preset.js"></script>`) || !strings.Contains(html, "<title>mihomo 面板</title>") {
		t.Errorf("外观没套上：%s", html)
	}
	if js := read(t, root, "config/ui/kit-preset.js"); !strings.HasPrefix(js, "// mihomo-kit") || !strings.HasSuffix(js, "})();\n") {
		t.Errorf("外观脚本不对：%.60s", js)
	}
	if read(t, root, "config/ui/favicon.svg") != "<svg/>" || read(t, root, "config/ui/assets/new.js") != "新" || read(t, root, "backup/ui-previous/assets/old.js") != "旧" {
		t.Error("文件没换对")
	}
	if _, err := os.Stat(filepath.Join(root, "config/ui/assets/old.js")); err == nil {
		t.Error("旧文件还在")
	}
	v = run(u.Rollback)
	if !v.Last.OK || v.Last.Kind != "rollback" || v.Current != "3.30.0" || v.Previous != "3.31.0" || v.Notify || !v.Skipped {
		t.Fatalf("退回：%+v %+v", v, v.Last)
	}
	if n := strings.Count(read(t, root, "config/ui/index.html"), "kit-preset.js"); n != 1 {
		t.Errorf("外观脚本加了 %d 遍", n)
	}

	// 摘要对不上、包里没有页面：一律不动
	want := read(t, root, "config/ui/index.html")
	for name, bad := range map[string]func(){
		"摘要不对": func() { digest = "sha256:" + strings.Repeat("0", 64) },
		"没有页面": func() { pkg = zipOf(t, map[string][]byte{"x.txt": []byte("x")}); digest = "sha256:" + sumOf(pkg) },
		"路径越界": func() {
			pkg = zipOf(t, map[string][]byte{"index.html": []byte("x"), "../evil": []byte("x")})
			digest = "sha256:" + sumOf(pkg)
		},
	} {
		bad()
		check()
		if v = run(u.Apply); v.Last.OK || read(t, root, "config/ui/index.html") != want {
			t.Errorf("%s：%+v", name, v.Last)
		}
	}
	for _, d := range []string{".ui.next", ".ui.old"} {
		if _, err := os.Stat(filepath.Join(root, "config", d)); err == nil {
			t.Errorf("留下了 %s", d)
		}
	}
}

func TestRulesUpdateAndRollback(t *testing.T) {
	a := testApp(t)
	root := a.paths.Root
	write(t, root, "config/config.yaml", v3Config)
	old := time.Now().Add(-48 * time.Hour)
	put := func(f, text string, at time.Time) {
		t.Helper()
		write(t, root, f, text)
		_ = os.Chtimes(filepath.Join(root, filepath.FromSlash(f)), at, at)
	}
	put("config/ruleset/cn.mrs", "旧cn", old)
	put("config/ruleset/ai.mrs", "旧ai", old)
	put("config/GeoSite.dat", "旧geo", old)
	counts := map[string]int{"cn": 10, "ai": 5}
	failing := ""
	empty := ""
	reloads, geo := 0, 0
	a.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		ok := func(v any) (*http.Response, error) {
			b, _ := json.Marshal(v)
			return resp(200, string(b)), nil
		}
		switch {
		case r.URL.Path == "/version":
			return ok(map[string]string{"version": "v1.19.32"})
		case r.Method == "GET" && r.URL.Path == "/providers/rules":
			ps := map[string]any{"本地": map[string]any{"vehicleType": "File", "ruleCount": 1}}
			for n, c := range counts {
				ps[n] = map[string]any{"vehicleType": "HTTP", "ruleCount": c}
			}
			return ok(map[string]any{"providers": ps})
		case r.Method == "PUT" && strings.HasPrefix(r.URL.Path, "/providers/rules/"):
			n := strings.TrimPrefix(r.URL.Path, "/providers/rules/")
			if n == failing || failing == "*" {
				return resp(503, `{"message":"下载不了"}`), nil
			}
			write(t, root, "config/ruleset/"+n+".mrs", "新"+n)
			if n == empty {
				counts[n] = 0
			}
			return resp(204, ""), nil
		case r.Method == "POST" && r.URL.Path == "/configs/geo":
			geo++
			write(t, root, "config/GeoSite.dat", "新geo")
			return resp(204, ""), nil
		case r.Method == "PUT" && r.URL.Path == "/configs":
			reloads++
			return resp(204, ""), nil
		}
		return resp(404, ""), nil
	})
	u := a.rulesUp
	run := func(do func() error) componentView {
		t.Helper()
		if err := do(); err != nil {
			t.Fatal(err)
		}
		waitUntil(t, "更新规则集", 20*time.Second, func() bool { return u.component().State == "idle" })
		return u.component()
	}
	files := func() string {
		return read(t, root, "config/ruleset/cn.mrs") + read(t, root, "config/ruleset/ai.mrs") + read(t, root, "config/GeoSite.dat")
	}
	u.upstream = time.Now().Add(-time.Hour)
	v := u.component()
	if !v.Available || v.Notify || v.Current != old.Format(rulesTime) || v.Previous != "" || v.Name != "规则集与 geodata" {
		t.Fatalf("%+v", v)
	}
	failing = "ai"
	v = run(u.Apply)
	if !v.Last.OK || files() != "新cn旧ai新geo" || geo != 1 || !strings.Contains(v.Last.Note, "ai") || v.Available || v.Previous != old.Format(rulesTime) {
		t.Fatalf("一个没下来，别的照常：%s %+v %+v", files(), v, v.Last)
	}
	v = run(u.Rollback)
	if !v.Last.OK || files() != "旧cn旧ai旧geo" || reloads != 1 {
		t.Fatalf("退回：%s %+v", files(), v.Last)
	}
	if fi, _ := os.Stat(filepath.Join(root, "config/ruleset/cn.mrs")); time.Since(fi.ModTime()) > time.Minute {
		t.Error("退回后要标成刚更新过，不然内核马上又去下")
	}
	// 解析得了、里面却是空的：自动还原
	failing, empty = "", "cn"
	v = run(u.Apply)
	if v.Last.OK || !v.Last.RolledBack || files() != "旧cn旧ai旧geo" || reloads != 2 {
		t.Fatalf("应该自动还原：%s %+v", files(), v.Last)
	}
	counts["cn"], empty, failing = 10, "", "*"
	_ = os.Remove(filepath.Join(root, "config/GeoSite.dat"))
	if v = run(u.Apply); v.Last.OK || !strings.Contains(v.Last.Error, "一个都没下载成功") {
		t.Fatalf("%+v", v.Last)
	}

	// 自动更新：刚更新过就不再动
	failing = ""
	if err := u.auto(context.Background()); err != nil || read(t, root, "config/ruleset/cn.mrs") != "旧cn" {
		t.Fatalf("刚更新过不该又更新：%v", err)
	}
	put("config/ruleset/cn.mrs", "旧cn", old)
	put("config/ruleset/ai.mrs", "旧ai", old)
	if err := u.auto(context.Background()); err != nil || read(t, root, "config/ruleset/cn.mrs") != "新cn" {
		t.Fatalf("隔了一天该更新：%v", err)
	}
}

func TestUpdatesAPI(t *testing.T) {
	a := testApp(t)
	a.kernelUp.launch = nil
	do := func(method, path, body string) (int, updatesView, string) {
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.Host = "127.0.0.1:9098"
		r.Header.Set("Authorization", "Bearer "+a.token)
		r.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		a.handler().ServeHTTP(w, r)
		var v updatesView
		_ = json.Unmarshal(w.Body.Bytes(), &v)
		return w.Code, v, w.Body.String()
	}
	code, v, body := do("GET", "/api/updates", "")
	if code != 200 || len(v.Components) != 4 || !v.AutoCheck || v.AutoRules || v.Busy || v.Notify == nil {
		t.Fatalf("%d %s", code, body)
	}
	for i, id := range []string{"kit", "kernel", "panel", "rules"} {
		if v.Components[i].ID != id || v.Components[i].Name == "" || v.Components[i].State != "idle" {
			t.Errorf("%+v", v.Components[i])
		}
	}
	for _, c := range []struct {
		path, body string
		want       int
	}{
		{"/api/updates/apply", `{"component":"x"}`, 400}, {"/api/updates/apply", `{}`, 400}, {"/api/updates/apply", `{"component":"kernel"}`, 409},
		{"/api/updates/apply", `{"component":"panel"}`, 409}, {"/api/updates/apply", `{"component":"rules"}`, 409}, {"/api/updates/apply", `{"component":"kit"}`, 409},
		{"/api/updates/rollback", `{"component":"kernel"}`, 409}, {"/api/updates/rollback", `{"component":"panel"}`, 409}, {"/api/updates/rollback", `{"component":"rules"}`, 409},
		{"/api/updates/rollback", `{"component":"kit"}`, 409}, {"/api/updates/skip", `{"component":"kernel","version":"x"}`, 400},
		{"/api/updates/skip", `{"component":"kernel","version":"1.19.36"}`, 200}, {"/api/updates/snooze", `{"component":"panel"}`, 200},
	} {
		if code, _, body := do("POST", c.path, c.body); code != c.want {
			t.Errorf("%s %s：%d，应为 %d %s", c.path, c.body, code, c.want, body)
		}
	}
	if s := a.settings.Get(); s.KernelSkip != "1.19.36" || s.PanelSnooze.IsZero() || !s.KernelSnooze.IsZero() || s.UpdateSkip != "" {
		t.Errorf("%+v", s)
	}
	if code, _, _ := do("PATCH", "/api/settings", `{"rules_auto":true}`); code != 200 || !a.updatesView().AutoRules {
		t.Error("规则集自动更新没存上")
	}
}
