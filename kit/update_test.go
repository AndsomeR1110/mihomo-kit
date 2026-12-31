package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

var testSeed = bytes.Repeat([]byte{7}, 32)

func write(t *testing.T, root, rel, text string) {
	t.Helper()
	f := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(f), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(f, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, root, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(rel)))
	if err != nil {
		return "<" + filepath.Base(rel) + " 不存在>"
	}
	return string(b)
}

func TestManifestSignature(t *testing.T) {
	m := Manifest{Version: "1.2.3", File: "a.zip", Size: 1, SHA256: strings.Repeat("a", 64)}
	pub := publicKeyOf(testSeed)
	env, err := signManifest(testSeed, m)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := openManifest(pub, env); err != nil || got.Version != "1.2.3" {
		t.Fatalf("正常的签名应该通过：%v %v", got, err)
	}
	if _, err := openManifest(pub, bytes.Replace(env, []byte("1.2.3"), []byte("9.9.9"), 1)); err == nil {
		t.Fatal("改过版本号还能通过")
	}
	other, _ := signManifest(bytes.Repeat([]byte{8}, 32), m)
	if _, err := openManifest(pub, other); err == nil {
		t.Fatal("别人的签名也能通过")
	}
	if _, err := openManifest("", env); err == nil {
		t.Fatal("没有公钥时应该一律不收")
	}
	for _, bad := range []string{"../a.zip", "a/b.zip", "a.exe", ""} {
		m2 := m
		m2.File = bad
		env, _ := signManifest(testSeed, m2)
		if _, err := openManifest(pub, env); err == nil {
			t.Fatalf("文件名 %q 不该收", bad)
		}
	}
}

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{{"1.2.0", "1.1.9", true}, {"1.10.0", "1.9.0", true}, {"1.1.1", "1.1.1", false}, {"1.0", "1.0.0", false}, {"v2.0.0", "1.9.9", true}, {"abc", "1.0.0", false}, {"1.0.0", "2.0.0", false}} {
		if got := newer(c.a, c.b); got != c.want {
			t.Errorf("newer(%s, %s) = %v", c.a, c.b, got)
		}
	}
}

func TestPackageRule(t *testing.T) {
	for rel, want := range map[string]fileRule{
		"VERSION": ruleReplace, "status.cmd": ruleReplace, "scripts/common.ps1": ruleReplace, "tray/MihomoTray.cs": ruleReplace,
		"config/config.template.yaml": ruleReplace, "config/dns/on.yaml": ruleMissing, "config/private/nodes.example.yaml": ruleReplace,
		"config/config.yaml": ruleSkip, "config/private/nodes.yaml": ruleSkip, "config/private/subscription.txt": ruleSkip, "config/ui/index.html": ruleSkip,
		"bin/mihomo.exe": ruleSkip, "bin/mihomo-service.xml": ruleSkip, "data/token": ruleSkip, "data/settings.json": ruleSkip,
		"logs/x.log": ruleSkip, "backup/applied/config.yaml": ruleSkip, "tests/Run-Tests.ps1": ruleSkip, "evil.exe": ruleSkip,
	} {
		if _, got := packageRule(rel, "windows", "amd64"); got != want {
			t.Errorf("%s: %v，应为 %v", rel, got, want)
		}
	}
	if d, r := packageRule("bin/kit-darwin-arm64", "darwin", "arm64"); d != "bin/kit" || r != ruleReplace {
		t.Error("macOS 应该装对应架构的程序")
	}
	if _, r := packageRule("bin/kit-darwin-amd64", "darwin", "arm64"); r != ruleSkip {
		t.Error("另一种架构的不该装")
	}
}

func zipOf(t *testing.T, files map[string][]byte) []byte {
	t.Helper()
	var b bytes.Buffer
	z := zip.NewWriter(&b)
	for name, data := range files {
		h := &zip.FileHeader{Name: name, Method: zip.Deflate}
		h.SetMode(0o755)
		w, err := z.CreateHeader(h)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = w.Write(data)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func TestUnpackRejectsEscapes(t *testing.T) {
	for _, bad := range []string{"k/../../evil.cmd", "k//etc/x.cmd", "k/a/../VERSION", `k/..\evil.cmd`, "k/C:/x.cmd", "k/./x.cmd"} {
		pkg := filepath.Join(t.TempDir(), "p.zip")
		_ = os.WriteFile(pkg, zipOf(t, map[string][]byte{bad: []byte("x"), "k/VERSION": []byte("1")}), 0o600)
		if err := unpack(pkg, filepath.Join(t.TempDir(), "s")); err == nil || !strings.Contains(err.Error(), "不该有的路径") {
			t.Errorf("%s 应该被拒绝：%v", bad, err)
		}
	}
}

// 换到一半断电：下次启动整套退回
func TestRecoverInterrupted(t *testing.T) {
	root := t.TempDir()
	p := Paths{root}
	write(t, root, "VERSION", "1.1.0")            // 已经换了
	write(t, root, "scripts/a.ps1", "new")        // 已经换了
	write(t, root, "scripts/added.ps1", "new")    // 新增的
	write(t, root, "scripts/untouched.ps1", "me") // 用户自己的，不在清单里
	b := filepath.Join(root, "backup", "update-1.0.0")
	write(t, b, "VERSION", "1.0.0")
	write(t, b, "scripts/a.ps1", "old")
	_ = os.MkdirAll(p.UpdateDir(), 0o755)
	dead := exec.Command(os.Args[0], "-test.run=^$")
	if err := dead.Run(); err != nil {
		t.Fatal(err)
	}
	job := applyJob{From: "1.0.0", To: "1.1.0", Backup: b, PID: dead.Process.Pid, Files: []string{"VERSION", "scripts/a.ps1", "scripts/added.ps1"}}

	// 旧文件还没备份完就断了：什么都不该动
	_ = writeJSONFile(journalFile(p), job)
	if !recoverUpdate(p) || read(t, root, "scripts/added.ps1") != "new" || read(t, root, "VERSION") != "1.1.0" {
		t.Fatal("还没开始换时不该动文件")
	}
	_ = os.MkdirAll(p.UpdateDir(), 0o755)
	job.Ready = true
	_ = writeJSONFile(journalFile(p), job)
	if !recoverUpdate(p) {
		t.Fatal("应该识别出上次没换完")
	}
	if read(t, root, "VERSION") != "1.0.0" || read(t, root, "scripts/a.ps1") != "old" || read(t, root, "scripts/untouched.ps1") != "me" {
		t.Fatal("没有退回旧文件")
	}
	if _, err := os.Stat(filepath.Join(root, "scripts", "added.ps1")); err == nil {
		t.Fatal("新增的文件应该去掉")
	}
	if r := readApplyRecord(p); r == nil || r.OK || r.Error == "" {
		t.Fatalf("应该留下记录：%+v", r)
	}
	if recoverUpdate(p) {
		t.Fatal("第二次不该再退")
	}
}

// 全程：真的编译三个版本的程序，跑起来，更新一次成功、一次起不来自动退回、一次包被换过
func TestUpdateEndToEnd(t *testing.T) {
	if testing.Short() {
		t.Skip()
	}
	// 默认不碰这台电脑的登录启动项；自动检查里会带着它再跑一遍
	realAutostart := os.Getenv("KIT_TEST_AUTOSTART") == "1"
	if runtime.GOOS == "darwin" && !realAutostart {
		t.Setenv("HOME", t.TempDir())
	}
	files := map[string][]byte{}
	var manifest []byte
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/latest/download/update.json") {
			_, _ = w.Write(manifest)
			return
		}
		b, ok := files[filepath.Base(r.URL.Path)]
		if !ok {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write(b)
	}))
	defer srv.Close()

	limit := "5s"
	if realAutostart {
		limit = "15s"
	}
	build := t.TempDir()
	compile := func(version, broken string) (cli, daemon string) {
		flags := "-X main.buildVersion=" + version + " -X main.updateKey=" + publicKeyOf(testSeed) + " -X main.updateBase=" + srv.URL + "/ -X main.startLimit=" + limit + " -X main.testBreak=" + broken
		cli = filepath.Join(build, "kit-"+version+exeSuffix())
		daemon = cli
		args := [][]string{{cli, flags}}
		if runtime.GOOS == "windows" {
			daemon = filepath.Join(build, "daemon-"+version+".exe")
			args = append(args, []string{daemon, flags + " -H=windowsgui"})
		}
		for _, a := range args {
			if out, err := exec.Command("go", "build", "-ldflags", a[1], "-o", a[0], ".").CombinedOutput(); err != nil {
				t.Fatalf("编译：%v\n%s", err, out)
			}
		}
		return
	}
	publish := func(version, broken string, extra map[string]string) {
		cli, daemon := compile(version, broken)
		pkg := map[string][]byte{}
		for k, v := range extra {
			pkg["mihomo-kit/"+k] = []byte(v)
		}
		for i := range 10 {
			pkg["mihomo-kit/docs/"+string(rune('a'+i))+".md"] = []byte(version)
		}
		pkg["mihomo-kit/VERSION"] = []byte(version + "\n")
		b, _ := os.ReadFile(cli)
		d, _ := os.ReadFile(daemon)
		if runtime.GOOS == "windows" {
			pkg["mihomo-kit/bin/kit.exe"], pkg["mihomo-kit/bin/mihomo-kit.exe"] = b, d
		} else {
			pkg["mihomo-kit/bin/kit-"+runtime.GOOS+"-"+runtime.GOARCH] = b
		}
		z := zipOf(t, pkg)
		name := "mihomo-kit-" + version + "-lite.zip"
		files[name] = z
		sum := sha256.Sum256(z)
		manifest, _ = signManifest(testSeed, Manifest{Version: version, Date: "2026-12-22", Notes: "说明", File: name, Size: int64(len(z)), SHA256: hex.EncodeToString(sum[:])})
	}

	root := t.TempDir()
	p := Paths{root}
	cli, daemon := compile("1.0.0", "")
	_ = copyFile(cli, p.CLIExe(), 0o755)
	_ = copyFile(daemon, p.DaemonExe(), 0o755)
	write(t, root, "VERSION", "1.0.0\n")
	write(t, root, "scripts/a.ps1", "old")
	write(t, root, "config/config.template.yaml", "old template")
	write(t, root, "config/config.yaml", "external-controller: 127.0.0.1:1\nsecret: mine\n")
	write(t, root, "config/dns/on.yaml", "我改过")
	write(t, root, "config/private/nodes.yaml", "我的节点")
	if realAutostart {
		defer func() { _ = setAutostart(p, false) }()
	} else {
		write(t, root, "data/settings.json", `{"autostart_set":true}`)
	}
	defer stopDaemon(p)

	run := func(args ...string) (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		cmd := exec.CommandContext(ctx, p.CLIExe(), append([]string{"--root", root}, args...)...)
		out, err := cmd.CombinedOutput()
		return string(out), err
	}
	log := func() string { return read(t, root, "logs/helper.log") }
	defer func() { t.Log("\n" + log()) }()

	// 1. 正常更新
	publish("1.1.0", "", map[string]string{
		"scripts/a.ps1": "new", "scripts/added.ps1": "added", "config/config.template.yaml": "new template",
		"config/config.yaml": "坏", "config/private/nodes.yaml": "坏", "config/dns/on.yaml": "新的", "config/dns/off.yaml": "补上的", "data/token": "坏",
	})
	if out, err := run("update", "--check"); err != nil || !strings.Contains(out, "有新版 1.1.0") {
		t.Fatalf("应该查到新版：%v\n%s\n%s", err, out, log())
	}
	if read(t, root, "scripts/a.ps1") != "old" {
		t.Fatal("只查不更时不该动文件")
	}
	if out, err := run("update"); err != nil || !strings.Contains(out, "已更新到 1.1.0") {
		t.Fatalf("更新：%v\n%s\n%s", err, out, log())
	}
	want := map[string]string{"VERSION": "1.1.0\n", "scripts/a.ps1": "new", "scripts/added.ps1": "added", "config/config.template.yaml": "new template",
		"config/config.yaml": "external-controller: 127.0.0.1:1\nsecret: mine\n", "config/private/nodes.yaml": "我的节点", "config/dns/on.yaml": "我改过", "config/dns/off.yaml": "补上的"}
	check := func(when string) {
		t.Helper()
		for f, w := range want {
			if got := read(t, root, f); got != w {
				t.Errorf("%s：%s 是 %q，应为 %q", when, f, got, w)
			}
		}
		if e, err := findDaemon(p); err != nil || e.Version != "1.1.0" {
			t.Fatalf("%s：助手没在运行或版本不对：%+v %v\n%s", when, e, err, log())
		}
	}
	check("更新后")
	if tok := read(t, root, "data/token"); len(strings.TrimSpace(tok)) != 48 {
		t.Fatalf("接口钥匙被动过：%q", tok)
	}

	// 手动退回上一版，再更新回来
	if out, err := run("rollback", "kit"); err != nil || !strings.Contains(out, "已退回到 1.0.0") {
		t.Fatalf("退回：%v\n%s\n%s", err, out, log())
	}
	if read(t, root, "VERSION") != "1.0.0\n" || read(t, root, "scripts/a.ps1") != "old" || read(t, root, "config/dns/on.yaml") != "我改过" {
		t.Fatal("没有退回成旧文件")
	}
	if _, err := os.Stat(filepath.Join(root, "scripts", "added.ps1")); err == nil {
		t.Error("那次更新新增的文件应该一起去掉")
	}
	if e, err := findDaemon(p); err != nil || e.Version != "1.0.0" {
		t.Fatalf("%+v %v", e, err)
	}
	if out, err := run("api", "GET", "/api/update"); err != nil || !strings.Contains(out, `"notify":false`) {
		t.Fatalf("刚退回来的那一版不该又提示：%v %s", err, out)
	}
	if out, err := run("update"); err != nil || !strings.Contains(out, "已更新到 1.1.0") {
		t.Fatalf("再更新：%v\n%s\n%s", err, out, log())
	}
	check("再更新后")

	// 2. 装得上但起不来：自动退回
	publish("1.2.0", "故意坏的", map[string]string{"scripts/a.ps1": "broken", "scripts/more.ps1": "x"})
	out, err := run("update")
	if err == nil || !strings.Contains(out, "已退回 1.1.0") {
		t.Fatalf("应该退回：%v\n%s\n%s", err, out, log())
	}
	time.Sleep(time.Second)
	check("退回后")
	if _, err := os.Stat(filepath.Join(root, "scripts", "more.ps1")); err == nil {
		t.Error("退回后不该留下新增的文件")
	}

	// 3. 包被换过：摘要对不上，不动任何文件
	publish("1.3.0", "", nil)
	files["mihomo-kit-1.3.0-lite.zip"][100] ^= 1
	if out, err := run("update"); err == nil || !strings.Contains(out, "摘要对不上") {
		t.Fatalf("被换过的包应该拒绝：%v\n%s", err, out)
	}
	check("拒绝后")

	// 4. 跳过这一版后不再主动提示，出更新的又提示
	var v UpdateView
	get := func(args ...string) {
		t.Helper()
		out, err := run(append([]string{"api"}, args...)...)
		v = UpdateView{}
		if err != nil || json.Unmarshal([]byte(out), &v) != nil {
			t.Fatalf("%v：%v\n%s", args, err, out)
		}
	}
	get("GET", "/api/update")
	if !v.Notify || !v.Available {
		t.Fatalf("应该提示：%+v", v)
	}
	get("POST", "/api/update/skip", `{"version":"1.3.0"}`)
	if v.Notify || !v.Skipped || !v.Available {
		t.Fatalf("跳过后不该提示：%+v", v)
	}
	publish("1.4.0", "", nil)
	get("POST", "/api/update/check")
	if !v.Notify || v.Latest != "1.4.0" {
		t.Fatalf("更新的版本应该提示：%+v", v)
	}
	get("POST", "/api/update/snooze", `{}`)
	if v.Notify {
		t.Fatalf("稍后再说后不该提示：%+v", v)
	}
}

func TestGuard(t *testing.T) {
	root := t.TempDir()
	write(t, root, "VERSION", "1.0.0")
	write(t, root, "config/config.template.yaml", "")
	a, err := newApp(Paths{root})
	if err != nil {
		t.Fatal(err)
	}
	a.port = 9098
	h := a.handler()
	do := func(method, target, host string, hdr map[string]string, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, target, strings.NewReader(body))
		r.Host = host
		for k, v := range hdr {
			r.Header.Set(k, v)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	auth := "Bearer " + a.token
	const local = "127.0.0.1:9098"
	for _, c := range []struct {
		name, method, path, host string
		hdr                      map[string]string
		want                     int
	}{
		{"没带钥匙", "GET", "/api/settings", local, nil, 401},
		{"钥匙不对", "GET", "/api/settings", local, map[string]string{"Authorization": "Bearer x"}, 401},
		{"带钥匙", "GET", "/api/settings", local, map[string]string{"Authorization": auth}, 200},
		{"域名重绑定", "GET", "/api/settings", "evil.example:9098", map[string]string{"Authorization": auth}, 403},
		{"别的网页", "GET", "/api/settings", local, map[string]string{"Authorization": auth, "Origin": "https://evil.example"}, 403},
		{"本机别的端口的网页", "GET", "/api/settings", local, map[string]string{"Authorization": auth, "Origin": "http://127.0.0.1:3000"}, 403},
		{"跨站跳转打接口", "GET", "/api/health", local, map[string]string{"Sec-Fetch-Site": "cross-site"}, 403},
		{"自己的网页", "GET", "/api/settings", local, map[string]string{"Authorization": auth, "Origin": "http://" + local, "Sec-Fetch-Site": "same-origin"}, 200},
		{"没有的接口", "GET", "/api/nope", local, map[string]string{"Authorization": auth}, 404},
		{"网页本身", "GET", "/", local, nil, 200},
	} {
		w := do(c.method, c.path, c.host, c.hdr, "")
		if w.Code != c.want {
			t.Errorf("%s：%d，应为 %d（%s）", c.name, w.Code, c.want, w.Body)
		}
		if w.Header().Get("Access-Control-Allow-Origin") != "" {
			t.Errorf("%s：不该有 CORS 头", c.name)
		}
	}
	// 票据只能用一次
	w := do("POST", "/api/ticket", local, map[string]string{"Authorization": auth}, "")
	var tk struct{ Ticket string }
	_ = json.Unmarshal(w.Body.Bytes(), &tk)
	js := map[string]string{"Content-Type": "application/json"}
	if w := do("POST", "/api/session", local, js, `{"ticket":"`+tk.Ticket+`"}`); w.Code != 200 || !strings.Contains(w.Body.String(), a.token) {
		t.Fatalf("票据应该能换到钥匙：%d %s", w.Code, w.Body)
	}
	if w := do("POST", "/api/session", local, js, `{"ticket":"`+tk.Ticket+`"}`); w.Code != 401 {
		t.Fatal("票据用过一次就该失效")
	}
	// 表单形式的跨站请求（不带 JSON 类型）不收
	if w := do("POST", "/api/session", local, map[string]string{"Content-Type": "text/plain"}, `{"ticket":"x"}`); w.Code != 415 {
		t.Fatalf("应该只收 JSON：%d", w.Code)
	}
}
