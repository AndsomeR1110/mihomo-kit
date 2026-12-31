package main

import (
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

var fakeCores sync.Map // 版本/毛病 → 编好的程序

var fakeBuild sync.Mutex

func fakeCore(t *testing.T, version, mode string) string {
	t.Helper()
	fakeBuild.Lock()
	defer fakeBuild.Unlock()
	key := version + "-" + mode
	if v, ok := fakeCores.Load(key); ok {
		return v.(string)
	}
	dir, err := os.MkdirTemp("", "fakecore")
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "mihomo"+exeSuffix())
	if b, err := exec.Command("go", "build", "-ldflags", "-X main.version="+version+" -X main.mode="+mode, "-o", out, "./testdata/fakecore").CombinedOutput(); err != nil {
		t.Fatalf("编译假内核：%v\n%s", err, b)
	}
	fakeCores.Store(key, out)
	return out
}

// procService 用普通进程代替系统服务
type procService struct {
	p          Paths
	mu         sync.Mutex
	cmd        *exec.Cmd
	stops      int
	stopErr    error
	startFails int // 前几次启动不成功
}

func (s *procService) Running() bool { s.mu.Lock(); defer s.mu.Unlock(); return s.cmd != nil }
func (s *procService) Start() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.startFails > 0 {
		s.startFails--
		return errors.New("服务起不来")
	}
	if s.cmd != nil {
		return nil
	}
	var c *exec.Cmd
	for i := 0; ; i++ { // 并行的别的测试正好在这一刻启动程序时，Linux 会短暂地说文件忙
		c = exec.Command(s.p.Kernel(), "-d", s.p.Config())
		err := c.Start()
		if err == nil {
			break
		}
		if i == 20 || !strings.Contains(err.Error(), "text file busy") {
			return err
		}
		time.Sleep(50 * time.Millisecond)
	}
	s.cmd = c
	return nil
}
func (s *procService) Stop() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stops++
	if s.stopErr != nil {
		return s.stopErr
	}
	if s.cmd != nil {
		_ = s.cmd.Process.Kill()
		_ = s.cmd.Wait()
		s.cmd = nil
	}
	return nil
}

type kernelRig struct {
	*App
	t       *testing.T
	svc     *procService
	files   map[string][]byte
	latest  any // 上游接口回什么
	config  string
	corrupt bool
	deny    error // 用户在权限弹窗里点了否
}

func packCore(t *testing.T, bin string) []byte {
	t.Helper()
	b, err := os.ReadFile(bin)
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	if runtime.GOOS == "windows" {
		z := zip.NewWriter(&out)
		w, _ := z.Create("mihomo-windows-amd64.exe")
		_, _ = w.Write(b)
		_ = z.Close()
	} else {
		g := gzip.NewWriter(&out)
		_, _ = g.Write(b)
		_ = g.Close()
	}
	return out.Bytes()
}

func sumOf(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }

func newKernelRig(t *testing.T) *kernelRig {
	t.Helper()
	r := &kernelRig{App: testApp(t), t: t, files: map[string][]byte{}}
	port := freePort(t)
	r.config = fmt.Sprintf("mixed-port: 1\nexternal-controller: 127.0.0.1:%d\nsecret: s\ntun:\n  enable: true\n", port)
	write(t, r.paths.Root, "config/config.yaml", r.config)
	write(t, r.paths.Root, "config/private/nodes.yaml", "我的节点")
	if err := copyFile(fakeCore(t, "1.19.32", ""), r.paths.Kernel(), 0o755); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if q.URL.Path == "/latest" {
			_ = json.NewEncoder(w).Encode(r.latest)
			return
		}
		b, ok := r.files[filepath.Base(q.URL.Path)]
		if !ok {
			http.NotFound(w, q)
			return
		}
		if r.corrupt {
			b = append([]byte{}, b...)
			b[len(b)/2] ^= 1
		}
		_, _ = w.Write(b)
	}))
	t.Cleanup(srv.Close)
	r.svc = &procService{p: r.paths}
	t.Cleanup(func() { r.svc.stopErr = nil; _ = r.svc.Stop() })
	k := r.kernelUp
	k.latestURL = srv.URL + "/latest"
	k.fileURLs = func(_, file string) []string { return []string{srv.URL + "/gone/x", srv.URL + "/" + file} }
	k.service = func(Paths) kernelService { return r.svc }
	k.launch = func(p Paths, sum string) (func() error, error) {
		if r.deny != nil {
			return nil, r.deny
		}
		done := make(chan error, 1)
		go func() {
			done <- (&swapper{p, r.svc, 4 * time.Second, 1200 * time.Millisecond}).run(sum)
		}()
		return func() error { return <-done }, nil
	}
	if err := r.svc.Start(); err != nil {
		t.Fatal(err)
	}
	waitUntil(t, "旧内核起来", 10*time.Second, func() bool { return r.kernel.version() == "v1.19.32" })
	return r
}

// publish 让上游发一个版本
func (r *kernelRig) publish(version, mode string) {
	b := packCore(r.t, fakeCore(r.t, version, mode))
	name := kernelAssetName(version)
	r.files[name] = b
	r.latest = map[string]any{"tag_name": "v" + version, "published_at": "2026-12-24T00:00:00Z", "body": "修了些东西",
		"assets": []any{map[string]any{"name": name, "size": len(b), "digest": "sha256:" + sumOf(b)}}}
	if err := r.kernelUp.Check(context.Background()); err != nil {
		r.t.Fatal(err)
	}
}

func (r *kernelRig) wait() componentView {
	r.t.Helper()
	waitUntil(r.t, "换内核结束", 40*time.Second, func() bool { return r.kernelUp.component().State == "idle" })
	return r.kernelUp.component()
}

// intact：什么都没变，旧内核没停过
func (r *kernelRig) intact(when string) {
	r.t.Helper()
	if v := r.kernel.version(); v != "v1.19.32" {
		r.t.Errorf("%s：现在跑的是 %q", when, v)
	}
	r.unchanged(when)
	if _, err := os.Stat(kernelUpdateDir(r.paths)); err == nil {
		r.t.Errorf("%s：留下了没清理的文件", when)
	}
	left, _ := filepath.Glob(r.paths.Kernel() + ".*")
	for _, f := range left {
		if !strings.Contains(f, ".old-") {
			r.t.Errorf("%s：bin 里留下了 %s", when, f)
		}
	}
}

func (r *kernelRig) unchanged(when string) {
	r.t.Helper()
	if read(r.t, r.paths.Root, "config/config.yaml") != r.config || read(r.t, r.paths.Root, "config/private/nodes.yaml") != "我的节点" {
		r.t.Errorf("%s：动了用户的配置", when)
	}
}

func TestKernelUpdateAndRollback(t *testing.T) {
	r := newKernelRig(t)
	if v := r.kernelUp.component(); v.Current != "1.19.32" || v.Available || v.Previous != "" {
		t.Fatalf("还没查过：%+v", v)
	}
	r.publish("1.19.36", "")
	v := r.kernelUp.component()
	if !v.Available || !v.Notify || v.Latest != "1.19.36" || v.Source != "upstream" || v.Notes == "" {
		t.Fatalf("应该提示有新内核：%+v", v)
	}
	if err := r.kernelUp.Apply(""); err != nil {
		t.Fatal(err)
	}
	if err := r.panelUp.Rollback(); err == nil {
		t.Error("正在换内核时不该能动别的")
	}
	v = r.wait()
	if v.Last == nil || !v.Last.OK || v.Last.From != "1.19.32" || v.Last.To != "1.19.36" || v.Current != "1.19.36" || v.Available || v.Previous != "1.19.32" || v.Error != "" {
		t.Fatalf("更新后：%+v %+v", v, v.Last)
	}
	if got := r.kernel.version(); got != "v1.19.36" {
		t.Fatalf("跑的是 %s", got)
	}
	if b := kernelBackups(r.paths); len(b) != 1 || b[0].Version != "1.19.32" || filepath.Base(b[0].dir) != "kernel-1.19.32" {
		t.Fatalf("备份：%+v", b)
	}
	r.unchanged("更新后")

	if err := r.kernelUp.Rollback(); err != nil {
		t.Fatal(err)
	}
	v = r.wait()
	if !v.Last.OK || v.Last.Kind != "rollback" || v.Current != "1.19.32" || v.Previous != "1.19.36" {
		t.Fatalf("退回后：%+v %+v", v, v.Last)
	}
	if !v.Available || !v.Skipped || v.Notify {
		t.Fatalf("刚退回来的那一版不该马上又提示：%+v", v)
	}
	r.intact("退回后")
}

func TestKernelUpdateRefusals(t *testing.T) {
	r := newKernelRig(t)
	fails := func(name, want string) {
		t.Helper()
		if err := r.kernelUp.Apply(""); err != nil {
			t.Fatalf("%s：%v", name, err)
		}
		v := r.wait()
		if !strings.Contains(v.Error, want) || strings.Contains(v.Error, "SECRET") {
			t.Errorf("%s：原因是 %q", name, v.Error)
		}
		if r.svc.stops != 0 {
			t.Errorf("%s：旧内核被停过", name)
		}
		if len(kernelBackups(r.paths)) != 0 {
			t.Errorf("%s：不该走到备份", name)
		}
		r.intact(name)
	}
	r.publish("1.19.33", "strict")
	fails("配置预检不过", "不认现在的 config.yaml")
	r.publish("1.19.34", "norun")
	fails("新内核跑不起来", "跑不起来")

	r.publish("1.19.36", "")
	r.corrupt = true
	fails("包被换过", "摘要对不上")
	r.corrupt = false
	r.deny = errors.New("你在系统确认框里点了「否」")
	fails("用户不给权限", "点了「否」")
	r.deny = nil

	// 版本号对不上：说明写 1.19.40，里面其实是 1.19.36
	r.publish("1.19.36", "")
	r.kernelUp.upstream.Version = "1.19.40"
	fails("版本名不副实", "不是 1.19.40")

	// 官方没给摘要：不装
	r.latest = map[string]any{"tag_name": "v1.19.50", "assets": []any{map[string]any{"name": kernelAssetName("1.19.50"), "size": 5}}}
	if err := r.kernelUp.Check(context.Background()); err == nil || !strings.Contains(err.Error(), "没有给出") {
		t.Errorf("没有摘要应该报错：%v", err)
	}
	for _, bad := range []map[string]any{{"tag_name": "v1.20.0", "prerelease": true}, {"tag_name": "Prerelease-Alpha"}, {}} {
		r.latest = bad
		if r.kernelUp.Check(context.Background()) == nil {
			t.Errorf("不该当成稳定版：%v", bad)
		}
	}
	// 一个字节都不对的命令行摘要：换内核的进程自己也会拒绝
	if err := os.MkdirAll(kernelUpdateDir(r.paths), 0o755); err != nil {
		t.Fatal(err)
	}
	_ = copyFile(fakeCore(t, "1.19.36", ""), stagedKernel(r.paths), 0o755)
	_ = writeJSONFile(kernelJournal(r.paths), kernelJob{From: "1.19.32", To: "1.19.36", Running: true})
	if err := (&swapper{r.paths, r.svc, time.Second, 0}).run(strings.Repeat("0", 64)); err == nil || !strings.Contains(err.Error(), "被改过") {
		t.Errorf("摘要不对还换：%v", err)
	}
	_ = os.RemoveAll(kernelUpdateDir(r.paths))
	r.intact("摘要不对")
}

func TestKernelUpdateRollsBackByItself(t *testing.T) {
	for i, mode := range []string{"crash", "hang", "flap", "notun"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			r := newKernelRig(t)
			ver := fmt.Sprintf("1.19.4%d", i)
			r.publish(ver, mode)
			if err := r.kernelUp.Apply(ver); err != nil {
				t.Fatal(err)
			}
			v := r.wait()
			l := v.Last
			if l == nil || l.OK || !l.RolledBack || l.NeedsRestore || l.To != ver || l.Error == "" || v.Current != "1.19.32" {
				t.Fatalf("应该自动换回来：%+v %+v", v, l)
			}
			r.intact("自动换回后")
		})
	}
	t.Run("服务起不来", func(t *testing.T) {
		t.Parallel()
		r := newKernelRig(t)
		r.publish("1.19.36", "")
		r.svc.startFails = 1
		_ = r.kernelUp.Apply("")
		if l := r.wait().Last; l == nil || l.OK || !l.RolledBack {
			t.Fatalf("%+v", l)
		}
		r.intact("服务起不来")
	})
	t.Run("旧内核停不下来", func(t *testing.T) {
		t.Parallel()
		r := newKernelRig(t)
		r.publish("1.19.36", "")
		r.svc.stopErr = errors.New("拒绝访问")
		_ = r.kernelUp.Apply("")
		if l := r.wait().Last; l == nil || l.OK || !strings.Contains(l.Error, "停不下来") {
			t.Fatalf("%+v", l)
		}
		r.intact("停不下来")
	})
	t.Run("换回来也没成功，再手动恢复", func(t *testing.T) {
		t.Parallel()
		r := newKernelRig(t)
		r.publish("1.19.36", "")
		r.svc.startFails = 2
		_ = r.kernelUp.Apply("")
		v := r.wait()
		if v.Last == nil || !v.Last.NeedsRestore || v.Previous != "1.19.32" {
			t.Fatalf("%+v %+v", v, v.Last)
		}
		if err := r.kernelUp.Rollback(); err != nil {
			t.Fatal(err)
		}
		if v = r.wait(); v.Last == nil || !v.Last.OK || v.Last.NeedsRestore {
			t.Fatalf("%+v %+v", v, v.Last)
		}
		r.intact("手动恢复后")
	})
	t.Run("内核本来就没开", func(t *testing.T) {
		t.Parallel()
		r := newKernelRig(t)
		r.publish("1.19.36", "")
		_ = r.svc.Stop()
		if err := r.kernelUp.Apply(""); err != nil {
			t.Fatal(err)
		}
		v := r.wait()
		if !v.Last.OK || v.Last.Note == "" || v.Current != "1.19.36" || r.svc.Running() {
			t.Fatalf("应该只换文件、不替用户打开：%+v %+v", v, v.Last)
		}
	})
}

// 签过名的推荐版本排在前面；老版更新说明没有这一项也照常
func TestKernelChoices(t *testing.T) {
	r := newKernelRig(t)
	r.publish("1.19.36", "")
	asset := KernelAsset{File: "mihomo-x-v1.19.34.gz", SHA256: strings.Repeat("a", 64)}
	set := func(k *KernelRelease) {
		r.updater.mu.Lock()
		r.updater.manifest = &Manifest{Version: "1.2.0", Kernel: k}
		r.updater.mu.Unlock()
	}
	set(&KernelRelease{Version: "1.19.34", Assets: map[string]KernelAsset{kernelPlatform(): asset}})
	v := r.kernelUp.component()
	if v.Latest != "1.19.34" || v.Source != "signed" || len(v.Others) != 1 || v.Others[0].Version != "1.19.36" || v.Others[0].Source != "upstream" {
		t.Fatalf("应该先推荐签过名的：%+v", v)
	}
	set(&KernelRelease{Version: "1.19.32", Assets: map[string]KernelAsset{kernelPlatform(): asset}})
	if v = r.kernelUp.component(); v.Latest != "1.19.36" || v.Source != "upstream" || len(v.Others) != 0 {
		t.Fatalf("推荐的就是现在这版，应该提示上游的：%+v", v)
	}
	set(&KernelRelease{Version: "1.19.40", Assets: map[string]KernelAsset{"plan9-mips": asset}})
	if v = r.kernelUp.component(); v.Latest != "1.19.36" {
		t.Fatalf("推荐里没有给这台电脑的，应该忽略：%+v", v)
	}
	set(nil)
	if err := r.kernelUp.Apply("9.9.9"); err == nil {
		t.Fatal("没有的版本不该能装")
	}

	// 自己换过的内核：能换成官方版，但不主动提示
	if err := copyFile(fakeCore(t, "alpha-abc1234", ""), r.paths.Kernel()+"2", 0o755); err != nil {
		t.Fatal(err)
	}
	_ = r.svc.Stop()
	if err := os.Rename(r.paths.Kernel()+"2", r.paths.Kernel()); err != nil {
		t.Fatal(err)
	}
	if v = r.kernelUp.component(); v.Current != "valpha-abc1234" || !v.Available || v.Notify {
		t.Fatalf("自己换过的：%+v", v)
	}
}

// 1.2.0 助手读更新说明的方式：只认得这几项。新加的 kernel 不能让它读不了
func TestManifestStaysReadableForOldHelpers(t *testing.T) {
	m := Manifest{Version: "1.3.0", File: "a.zip", Size: 1, SHA256: strings.Repeat("a", 64), Kernel: &KernelRelease{Version: "1.19.36",
		Assets: map[string]KernelAsset{"windows-amd64": {File: "mihomo-windows-amd64-v1.19.36.zip", Size: 5, SHA256: strings.Repeat("b", 64)}}}}
	env, err := signManifest(testSeed, m)
	if err != nil {
		t.Fatal(err)
	}
	var e envelope
	if err := json.Unmarshal(env, &e); err != nil {
		t.Fatal(err)
	}
	var old struct {
		Version string `json:"version"`
		Date    string `json:"date"`
		Notes   string `json:"notes"`
		File    string `json:"file"`
		Size    int64  `json:"size"`
		SHA256  string `json:"sha256"`
	}
	if err := json.Unmarshal([]byte(e.Manifest), &old); err != nil || old.Version != "1.3.0" || old.File != "a.zip" {
		t.Fatalf("老助手读不了：%v %+v", err, old)
	}
	got, err := openManifest(publicKeyOf(testSeed), env)
	if err != nil || got.Kernel == nil || got.Kernel.Assets["windows-amd64"].Size != 5 {
		t.Fatalf("新助手：%v %+v", err, got)
	}
	// 没有 kernel 的老说明
	m.Kernel = nil
	env, _ = signManifest(testSeed, m)
	if strings.Contains(string(env), "kernel") {
		t.Error("没有推荐内核时不该写这一项")
	}
	if got, err = openManifest(publicKeyOf(testSeed), env); err != nil || got.Kernel != nil {
		t.Fatalf("%v %+v", err, got)
	}
	// kernel 写坏了：忽略它，套件照常能更新
	for _, bad := range []KernelRelease{{Version: "x"}, {Version: "1.0.0"}, {Version: "1.0.0", Assets: map[string]KernelAsset{"a": {File: "../mihomo.zip", SHA256: strings.Repeat("b", 64)}}},
		{Version: "1.0.0", Assets: map[string]KernelAsset{"a": {File: "mihomo-a.zip", SHA256: "短"}}}} {
		m.Kernel = &bad
		env, _ = signManifest(testSeed, m)
		if got, err = openManifest(publicKeyOf(testSeed), env); err != nil || got.Kernel != nil {
			t.Errorf("%+v：%v %+v", bad, err, got)
		}
	}
}

// 换到一半断电 / 进程被杀
func TestKernelRecover(t *testing.T) {
	dead := exec.Command(os.Args[0], "-test.run=^$")
	if err := dead.Run(); err != nil {
		t.Fatal(err)
	}
	r := newKernelRig(t)
	begin := func(j kernelJob) *ApplyRecord {
		t.Helper()
		_ = os.Remove(kernelRecordFile(r.paths))
		_ = os.MkdirAll(kernelUpdateDir(r.paths), 0o755)
		j.From, j.To, j.Kind, j.At = "1.19.32", "1.19.36", "update", time.Now()
		_ = writeJSONFile(kernelJournal(r.paths), j)
		r.kernelUp.recoverLoop(context.Background())
		if _, err := os.Stat(kernelUpdateDir(r.paths)); err == nil {
			t.Error("没收拾干净")
		}
		return readRecord(kernelRecordFile(r.paths))
	}
	if l := begin(kernelJob{Phase: "ready"}); l != nil {
		t.Fatalf("还没动手，不该留记录：%+v", l)
	}
	if l := begin(kernelJob{Phase: "backup", PID: dead.Process.Pid, Running: true}); l == nil || l.OK || !l.RolledBack {
		t.Fatalf("旧内核还在跑：%+v", l)
	}
	name, err := saveKernelBackup(r.paths, "1.19.32", r.kernelUp.installed().Sum)
	if err != nil {
		t.Fatal(err)
	}
	// 文件换上去了，服务还没起来就断了：点「恢复」换回来
	_ = r.svc.Stop()
	if err := copyFile(fakeCore(t, "1.19.36", "crash"), r.paths.Kernel(), 0o755); err != nil {
		t.Fatal(err)
	}
	_ = os.MkdirAll(kernelUpdateDir(r.paths), 0o755)
	_ = writeJSONFile(kernelJournal(r.paths), kernelJob{Kind: "update", From: "1.19.32", To: "1.19.36", Phase: "swap", PID: dead.Process.Pid, Running: true, Backup: name, At: time.Now()})
	r.kernelUp.recover(context.Background(), time.Second)
	v := r.kernelUp.component()
	if v.Last == nil || !v.Last.NeedsRestore || v.Previous != "1.19.32" {
		t.Fatalf("应该提示恢复：%+v %+v", v, v.Last)
	}
	if err := r.kernelUp.Rollback(); err != nil {
		t.Fatal(err)
	}
	if v = r.wait(); !v.Last.OK {
		t.Fatalf("%+v", v.Last)
	}
	r.intact("恢复后")

	// 进程还活着（助手自己重启了一下）：显示进度，不插手
	_ = os.MkdirAll(kernelUpdateDir(r.paths), 0o755)
	_ = writeJSONFile(kernelJournal(r.paths), kernelJob{Phase: "verify", PID: os.Getpid(), At: time.Now()})
	if v = r.kernelUp.component(); v.State != "switching" || v.Phase != "verify" {
		t.Fatalf("%+v", v)
	}
	if err := r.kernelUp.ready(); err == nil {
		t.Fatal("这时不该能再开一次")
	}
	// 过了很久，进程号被别的程序用了：不当真
	_ = writeJSONFile(kernelJournal(r.paths), kernelJob{Phase: "verify", PID: os.Getpid(), At: time.Now().Add(-time.Hour)})
	if liveSwap(r.paths) != nil {
		t.Fatal("一小时前的不该还算在跑")
	}
}

func TestUnpackKernel(t *testing.T) {
	dir := t.TempDir()
	z := filepath.Join(dir, "a.zip")
	for name, files := range map[string]map[string][]byte{"没有程序": {"readme.txt": []byte("x")}, "不止一个": {"mihomo-a.exe": []byte("x"), "mihomo-b.exe": []byte("y")}} {
		_ = os.WriteFile(z, zipOf(t, files), 0o600)
		if err := unpackKernel(z, "mihomo-a.zip", filepath.Join(dir, "out-"+name)); err == nil {
			t.Errorf("%s 应该拒绝", name)
		}
	}
	_ = os.WriteFile(z, zipOf(t, map[string][]byte{"mihomo-windows-amd64.exe": []byte("程序")}), 0o600)
	if err := unpackKernel(z, "mihomo-a.zip", filepath.Join(dir, "ok")); err != nil || read(t, dir, "ok") != "程序" {
		t.Errorf("%v", err)
	}
}

// 发布流程写进更新说明的推荐内核，和安装脚本装的是同一版
func TestPinnedKernelMatchesScripts(t *testing.T) {
	pins := read(t, "..", "scripts/trusted-assets.sha256")
	m := regexp.MustCompile(`mihomo/releases/download/v([0-9.]+)/`).FindStringSubmatch(read(t, "..", "scripts/prepare.ps1"))
	r, err := pinnedKernel(m[1], pins)
	if err != nil || len(r.Assets) != 3 || r.Assets["windows-amd64"].File != "mihomo-windows-amd64-v"+m[1]+".zip" {
		t.Fatalf("%v %+v", err, r)
	}
	if _, err := pinnedKernel("9.9.9", pins); err == nil {
		t.Fatal("清单里没有的版本应该报错，不能发出去")
	}
}
