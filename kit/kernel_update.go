package main

import (
	"archive/zip"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

// 换 mihomo 内核。先在旁边把新内核准备好、试过，再动正在用的那个：
//
//	找：① 套件签过名的更新说明里推荐的版本；② 上游 MetaCubeX/mihomo 的最新稳定版（摘要只认 GitHub 官方接口给的，不走镜像）
//	下：旧内核照常上网。直连不通走镜像，对不上 SHA-256 的一律丢弃
//	试：新内核 -v 报的版本要对，再用它检查一遍现在的 config.yaml（-t）。过不了就到此为止，旧内核一下都没碰
//	换：见 kernel_swap.go。备份、停、换、起、看它是不是真的好了，不好就自动换回来
const kernelRepo = "https://github.com/MetaCubeX/mihomo/releases/"

type KernelUpdater struct {
	app *App
	progressState
	latestURL string // 上游最新稳定版（GitHub 官方接口）
	fileURLs  func(version, file string) []string
	launch    func(p Paths, sum string) (wait func() error, err error) // 启动换内核的进程，要权限时系统会弹窗
	service   func(p Paths) kernelService

	upMu     sync.Mutex
	upstream *KernelRelease

	curMu  sync.Mutex
	curKey string
	cur    installedKernel
}

type installedKernel struct {
	Version string // 不带 v；自己换过的可能是 alpha-xxxx；空 = 没有内核或跑不起来
	Sum     string
}

func newKernelUpdater(a *App) *KernelUpdater {
	return &KernelUpdater{app: a, progressState: progressState{state: "idle"},
		latestURL: "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest",
		fileURLs: func(v, file string) []string {
			u := kernelRepo + "download/v" + v + "/" + file
			return []string{u, githubMirror + u}
		},
		launch: launchSwap, service: systemKernel}
}

func kernelPlatform() string { return runtime.GOOS + "-" + runtime.GOARCH }

// kernelAssetName：上游给这台电脑的文件名，和 prepare 脚本装的是同一种
func kernelAssetName(version string) string {
	ext := ".gz"
	if runtime.GOOS == "windows" {
		ext = ".zip"
	}
	return "mihomo-" + kernelPlatform() + "-v" + version + ext
}

var kernelBanner = regexp.MustCompile(`(?m)^Mihomo\s+(?:Meta\s+)?(\S+)`)

// kernelVersionOf 问一个内核程序自己是什么版本
func kernelVersionOf(bin string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "-v")
	hideWindow(cmd)
	out, err := cmd.Output()
	if err != nil {
		return "", err
	}
	m := kernelBanner.FindSubmatch(out)
	if m == nil {
		return "", errors.New("它没有报出版本号")
	}
	return trimV(string(m[1])), nil
}

func trimV(s string) string {
	if t, ok := strings.CutPrefix(s, "v"); ok {
		if _, isVer := parseVersion(t); isVer {
			return t
		}
	}
	return s
}

// installed：现在装的内核。文件没变就用上次的结果，不每次都去跑一遍
func (k *KernelUpdater) installed() installedKernel {
	fi, err := os.Stat(k.app.paths.Kernel())
	if err != nil {
		return installedKernel{}
	}
	key := fmt.Sprintf("%d/%d", fi.Size(), fi.ModTime().UnixNano())
	k.curMu.Lock()
	defer k.curMu.Unlock()
	if key == k.curKey {
		return k.cur
	}
	v, err := kernelVersionOf(k.app.paths.Kernel())
	if err != nil {
		log.Printf("看内核版本：%v", err)
	}
	sum, _, err := hashFile(k.app.paths.Kernel())
	if err != nil {
		return installedKernel{Version: v}
	}
	k.curKey, k.cur = key, installedKernel{v, sum}
	return k.cur
}

// ---------- 有哪些版本 ----------

type githubRelease struct {
	Tag        string    `json:"tag_name"`
	Draft      bool      `json:"draft"`
	Prerelease bool      `json:"prerelease"`
	Published  time.Time `json:"published_at"`
	Body       string    `json:"body"`
	Assets     []struct {
		Name   string `json:"name"`
		Size   int64  `json:"size"`
		Digest string `json:"digest"`
	} `json:"assets"`
}

// asset 找一个文件的大小和官方摘要；官方没给摘要就当没有，不装验不了的东西
func (r *githubRelease) asset(name string) (size int64, sum string, err error) {
	for _, a := range r.Assets {
		if a.Name == name {
			sum, ok := strings.CutPrefix(a.Digest, "sha256:")
			if !ok || !hexSum.MatchString(sum) || a.Size <= 0 {
				return 0, "", fmt.Errorf("GitHub 没有给出 %s 的 SHA-256，没法核对，不装", name)
			}
			return a.Size, strings.ToLower(sum), nil
		}
	}
	return 0, "", fmt.Errorf("%s 里没有给这台电脑的文件（%s）", r.Tag, name)
}

func clip(s string, n int) string {
	if q := []rune(s); len(q) > n {
		return string(q[:n]) + "…"
	}
	return s
}

// githubLatest 只问 GitHub 官方接口：摘要是从这里来的，镜像给的摘要证明不了镜像给的文件
func (a *App) githubLatest(ctx context.Context, url string) (*githubRelease, error) {
	var out githubRelease
	err := a.tryAll(ctx, []string{url}, func(r io.Reader) error {
		out = githubRelease{}
		return json.NewDecoder(io.LimitReader(r, 8<<20)).Decode(&out)
	})
	if err != nil {
		return nil, fmt.Errorf("GitHub 接口打不开（没开代理，或查得太勤被限流）：%w", err)
	}
	if _, ok := parseVersion(out.Tag); !ok || out.Draft || out.Prerelease {
		return nil, fmt.Errorf("上游最新的不是稳定版：%q", clip(out.Tag, 40))
	}
	return &out, nil
}

func (k *KernelUpdater) Check(ctx context.Context) error {
	k.mu.Lock()
	if k.state != "idle" {
		k.mu.Unlock()
		return nil
	}
	k.state = "checking"
	k.mu.Unlock()
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	err := func() error {
		rel, err := k.app.githubLatest(ctx, k.latestURL)
		if err != nil {
			return err
		}
		v := trimV(rel.Tag)
		name := kernelAssetName(v)
		size, sum, err := rel.asset(name)
		if err != nil {
			return err
		}
		k.upMu.Lock()
		k.upstream = &KernelRelease{Version: v, Date: rel.Published.Format("2006-01-02"), Notes: clip(rel.Body, 6000),
			Assets: map[string]KernelAsset{kernelPlatform(): {File: name, Size: size, SHA256: sum}}}
		k.upMu.Unlock()
		return nil
	}()
	k.mu.Lock()
	k.checked = time.Now()
	k.mu.Unlock()
	if err != nil {
		err = fmt.Errorf("没查到上游内核的最新版：%w", err)
	}
	k.set("idle", 0, err)
	return err
}

type kernelChoice struct {
	*KernelRelease
	source string
}

// choices：能装的版本，推荐的排第一。
// 套件推荐的（签过名）比现在新就推荐它；否则看上游
func (k *KernelUpdater) choices(cur string) []kernelChoice {
	var signed, up *KernelRelease
	k.app.updater.mu.Lock()
	if m := k.app.updater.manifest; m != nil && m.Kernel != nil {
		if _, ok := m.Kernel.Assets[kernelPlatform()]; ok {
			signed = m.Kernel
		}
	}
	k.app.updater.mu.Unlock()
	k.upMu.Lock()
	up = k.upstream
	k.upMu.Unlock()

	_, known := parseVersion(cur) // 自己换过的（alpha 之类）比不出新旧：都列出来，但不主动提示
	fresh := func(r *KernelRelease) bool { return r != nil && (!known || newer(r.Version, cur)) }
	var out []kernelChoice
	if fresh(signed) {
		out = append(out, kernelChoice{signed, "signed"})
	}
	if fresh(up) && (signed == nil || trimV(up.Version) != trimV(signed.Version)) {
		out = append(out, kernelChoice{up, "upstream"})
	}
	return out
}

func (k *KernelUpdater) component() componentView {
	cur := k.installed()
	set := k.app.settings.Get()
	v := componentView{ID: compKernel, Name: compName[compKernel], Current: cur.Version, Last: readRecord(kernelRecordFile(k.app.paths))}
	k.mu.Lock()
	v.State, v.Progress, v.Error, v.CheckedAt = k.state, k.progress, k.err, k.checked
	k.mu.Unlock()
	if j := liveSwap(k.app.paths); j != nil && (v.State == "idle" || v.State == "checking" || v.State == "confirming" || v.State == "switching") {
		v.State, v.Phase = "switching", j.Phase
	}
	if v.Current == "" {
		v.Current = "没装"
		v.Blocked = "还没有内核程序，先运行一次安装"
		return v
	}
	_, known := parseVersion(cur.Version)
	for i, c := range k.choices(cur.Version) {
		if i == 0 {
			v.Latest, v.Source, v.Date, v.Notes, v.Size = trimV(c.Version), c.source, c.Date, c.Notes, c.Assets[kernelPlatform()].Size
			v.Available = true
			v.Skipped = set.KernelSkip == v.Latest
			v.Notify = known && !v.Skipped && time.Now().After(set.KernelSnooze)
			continue
		}
		v.Others = append(v.Others, releaseChoice{trimV(c.Version), c.source, c.Date, c.Notes, c.Assets[kernelPlatform()].Size})
	}
	if !v.Available {
		k.upMu.Lock()
		if k.upstream != nil {
			v.Latest = k.upstream.Version
		}
		k.upMu.Unlock()
	}
	if b := k.previous(cur, v.Last); b != nil {
		v.Previous = b.Version
	}
	return v
}

// ---------- 更新 ----------

func (k *KernelUpdater) ready() error {
	if k.app.paths.configText() == "" {
		return fail(http.StatusConflict, "no_config", "还没有 config.yaml，先导入订阅或运行一次安装")
	}
	return k.app.gate.take(compKernel)
}

// Apply 开始换内核；马上返回，进度看 component。version 留空 = 推荐的那一版
func (k *KernelUpdater) Apply(version string) error {
	cur := k.installed()
	if cur.Version == "" {
		return fail(http.StatusConflict, "no_kernel", "还没有内核程序，先运行一次安装")
	}
	var pick *kernelChoice
	for _, c := range k.choices(cur.Version) {
		if version == "" || trimV(version) == trimV(c.Version) {
			pick = &c
			break
		}
	}
	if pick == nil {
		return fail(http.StatusConflict, "no_update", "没有可以装的新内核。先点「检查更新」")
	}
	if err := k.ready(); err != nil {
		return err
	}
	k.set("downloading", 0, nil)
	go k.work(func() error { return k.install(pick.KernelRelease) }, "换内核没成功，现在的内核没有动")
	return nil
}

// Rollback 换回上一版内核（或上次没收好尾的时候，把备份放回去）
func (k *KernelUpdater) Rollback() error {
	cur, last := k.installed(), readRecord(kernelRecordFile(k.app.paths))
	b := k.previous(cur, last)
	if b == nil {
		return fail(http.StatusConflict, "no_backup", "没有留着的上一版内核")
	}
	if err := k.ready(); err != nil {
		return err
	}
	k.set("testing", 0, nil)
	go k.work(func() error {
		dir := kernelUpdateDir(k.app.paths)
		if err := freshDir(dir); err != nil {
			return err
		}
		sum, _, err := hashFile(b.file())
		if err != nil || !strings.EqualFold(sum, b.SHA256) {
			return errors.New("备份的内核和当初存的不一样了，不用它")
		}
		if err := copyFile(b.file(), stagedKernel(k.app.paths), 0o755); err != nil {
			return err
		}
		if err := k.swap("rollback", b.Version, last != nil && last.NeedsRestore); err != nil {
			return err
		}
		if _, ok := parseVersion(cur.Version); ok { // 刚退回来，别马上又提示装那一版
			_ = k.app.settings.Update(func(s *Settings) { s.KernelSkip = cur.Version })
		}
		return nil
	}, "没有退回，现在的内核没有动")
	return nil
}

// errRecorded：结果已经写进更新记录了，不用再报一遍
var errRecorded = errors.New("见更新记录")

func (k *KernelUpdater) work(do func() error, prefix string) {
	defer k.app.gate.free(compKernel)
	err := do()
	_ = os.RemoveAll(kernelUpdateDir(k.app.paths))
	switch {
	case err == nil, errors.Is(err, errRecorded):
		k.set("idle", 0, nil)
	default:
		log.Printf("%s：%v", prefix, err)
		k.set("idle", 0, fmt.Errorf("%s：%w", prefix, err))
	}
}

func freshDir(dir string) error {
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	return os.MkdirAll(dir, 0o700)
}

func (k *KernelUpdater) install(rel *KernelRelease) error {
	p := k.app.paths
	asset := rel.Assets[kernelPlatform()]
	if !asset.valid() {
		return errors.New("更新说明里没有给这台电脑的内核")
	}
	if err := freshDir(kernelUpdateDir(p)); err != nil {
		return err
	}
	pkg := filepath.Join(kernelUpdateDir(p), "package")
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	defer cancel()
	err := k.app.tryAll(ctx, k.fileURLs(trimV(rel.Version), asset.File), func(r io.Reader) error {
		return saveVerified(r, pkg, asset.Size, asset.SHA256, k.step)
	})
	if err != nil {
		return fmt.Errorf("下载没成功：%w", err)
	}
	k.set("testing", 100, nil)
	if err := unpackKernel(pkg, asset.File, stagedKernel(p)); err != nil {
		return fmt.Errorf("内核压缩包解不开：%w", err)
	}
	_ = os.Remove(pkg)
	if asset.BinSHA256 != "" {
		if sum, _, err := hashFile(stagedKernel(p)); err != nil || !strings.EqualFold(sum, asset.BinSHA256) {
			return errors.New("解出来的内核和说明里的摘要对不上，已丢弃")
		}
	}
	return k.swap("update", trimV(rel.Version), false)
}

// unpackKernel：压缩包里只有一个程序，zip 或 gz
func unpackKernel(pkg, name, dst string) error {
	var src io.Reader
	if strings.HasSuffix(name, ".zip") {
		z, err := zip.OpenReader(pkg)
		if err != nil {
			return err
		}
		defer z.Close()
		var exe *zip.File
		for _, f := range z.File {
			if f.Mode().IsRegular() && strings.HasPrefix(filepath.Base(f.Name), "mihomo") {
				if exe != nil {
					return errors.New("里面不止一个程序")
				}
				exe = f
			}
		}
		if exe == nil {
			return errors.New("里面没有内核程序")
		}
		r, err := exe.Open()
		if err != nil {
			return err
		}
		defer r.Close()
		src = r
	} else {
		f, err := os.Open(pkg)
		if err != nil {
			return err
		}
		defer f.Close()
		g, err := gzip.NewReader(f)
		if err != nil {
			return err
		}
		src = g
	}
	w, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o755)
	if err != nil {
		return err
	}
	n, err := io.Copy(w, io.LimitReader(src, maxDownload+1))
	if err == nil && n > maxDownload {
		err = errors.New("解压出来太大")
	}
	return errors.Join(err, w.Close())
}

// preflight：新内核在这台电脑上跑不跑得起来、认不认现在的配置。旧内核此时照常上网
func (k *KernelUpdater) preflight(bin, want string) error {
	v, err := kernelVersionOf(bin)
	if err != nil {
		return fmt.Errorf("新内核在这台电脑上跑不起来（%v）。要是安全软件拦的，把套件目录加进信任区再试", err)
	}
	if v != want {
		return fmt.Errorf("新内核报的版本是 %s，不是 %s", v, want)
	}
	if err := testConfig(bin, k.app.paths.Config(), k.app.paths.ConfigFile()); err != nil {
		return fmt.Errorf("内核 %s 不认现在的 config.yaml：%w", want, err)
	}
	return nil
}

func (k *KernelUpdater) swap(kind, to string, repair bool) error {
	p := k.app.paths
	bin := stagedKernel(p)
	k.set("testing", 100, nil)
	if err := k.preflight(bin, to); err != nil {
		return err
	}
	sum, _, err := hashFile(bin)
	if err != nil {
		return err
	}
	job := kernelJob{Kind: kind, From: k.installed().Version, To: to, Running: repair || k.service(p).Running(), Phase: "ready", At: time.Now()}
	if c, err := k.app.kernel.configs(); err == nil {
		job.Tun = c.Tun.Enable
		if !job.Running {
			job.Note = "内核不是以系统服务的方式在运行，重新启动它以后才用上新版"
		}
	}
	if err := writeJSONFile(kernelJournal(p), job); err != nil {
		return err
	}
	begun := time.Now()
	k.set("confirming", 100, nil)
	wait, err := k.launch(p, sum)
	if err != nil {
		return err
	}
	k.set("switching", 100, nil)
	werr := wait()
	rec := readRecord(kernelRecordFile(p))
	if rec == nil || rec.At.Before(begun) {
		if werr == nil {
			werr = errors.New("没有留下结果")
		}
		return fmt.Errorf("换内核的程序没有跑完（%v）", werr)
	}
	if !rec.OK {
		log.Printf("换内核 %s → %s：%s", rec.From, rec.To, rec.Error)
		return errRecorded
	}
	log.Printf("内核已从 %s 换成 %s", rec.From, rec.To)
	// 留个底：prepare / install 脚本靠它认出「这是更新中心装的」，不会误报被人换过
	_ = writeJSONFile(filepath.Join(p.Data(), "kernel.json"), map[string]string{"version": to, "sha256": sum})
	return nil
}

func readRecord(file string) *ApplyRecord {
	var r ApplyRecord
	if readJSONFile(file, &r) != nil {
		return nil
	}
	return &r
}
