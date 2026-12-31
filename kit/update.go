package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 热更新：内核不停、网不断。
//
//	查：每 12 小时拿一次签过名的更新说明（四个组件一起查，见 updates.go），比现在新就记下来，由托盘 / 网页提示，用户自己选更不更新
//	换：下载 → 核对摘要 → 解压到 data/update → 试跑新程序 → 由单独的换装进程（apply.go）停助手、换文件、启新助手
//	退：新助手 40 秒内没正常起来，或换到一半断电，都整套换回旧文件
const (
	updateEvery  = 12 * time.Hour
	githubMirror = "https://gh-proxy.com/"
)

type UpdateView struct {
	Current   string       `json:"current"`
	Latest    string       `json:"latest,omitempty"`
	Available bool         `json:"available"` // 有比现在新的版本
	Notify    bool         `json:"notify"`    // 该不该主动提示（没被跳过、没说稍后）
	Date      string       `json:"date,omitempty"`
	Notes     string       `json:"notes,omitempty"`
	Size      int64        `json:"size,omitempty"`
	Skipped   bool         `json:"skipped,omitempty"`
	State     string       `json:"state"` // idle / checking / downloading / applying
	Progress  int          `json:"progress,omitempty"`
	Error     string       `json:"error,omitempty"`
	CheckedAt time.Time    `json:"checked_at,omitzero"`
	Last      *ApplyRecord `json:"last,omitempty"` // 上一次更新的结果
	Supported bool         `json:"supported"`      // 开发版没有公钥，不能自动更新
}

type Updater struct {
	app          *App
	key          string
	manifestURLs func() []string
	fileURLs     func(m *Manifest) []string

	mu       sync.Mutex
	manifest *Manifest
	state    string
	progress int
	err      string
	checked  time.Time
}

// withMirror：先直连，不通再走镜像
func withMirror(u string) []string {
	if !strings.HasPrefix(u, "https://github.com/") { // 自动测试用的本机地址
		return []string{u}
	}
	return []string{u, githubMirror + u}
}

func newUpdater(a *App) *Updater {
	rel := updateBase
	return &Updater{app: a, key: updateKey, state: "idle",
		manifestURLs: func() []string { return withMirror(rel + "latest/download/" + manifestName) },
		fileURLs:     func(m *Manifest) []string { return withMirror(rel + "download/v" + m.Version + "/" + m.File) }}
}

func (u *Updater) View() *UpdateView {
	set := u.app.settings.Get()
	u.mu.Lock()
	defer u.mu.Unlock()
	v := &UpdateView{Current: u.app.version, State: u.state, Progress: u.progress, Error: u.err, CheckedAt: u.checked,
		Supported: u.key != "", Last: readApplyRecord(u.app.paths)}
	if m := u.manifest; m != nil {
		v.Latest, v.Date, v.Notes, v.Size = m.Version, m.Date, m.Notes, m.Size
		v.Available = newer(m.Version, u.app.version)
		v.Skipped = set.UpdateSkip == m.Version
		v.Notify = v.Available && !v.Skipped && time.Now().After(set.UpdateSnooze)
	}
	return v
}

func (u *Updater) set(state string, progress int, err error) {
	u.mu.Lock()
	u.state, u.progress = state, progress
	u.err = ""
	if err != nil {
		u.err = err.Error()
	}
	u.mu.Unlock()
}

// clients：先经内核的本机端口（用户多半就靠它上 GitHub），再按系统路由直接连
func (a *App) clients() []*http.Client {
	mk := func(proxy *url.URL) *http.Client {
		t := &http.Transport{TLSHandshakeTimeout: 15 * time.Second, ResponseHeaderTimeout: 30 * time.Second}
		if proxy != nil {
			t.Proxy = http.ProxyURL(proxy)
		}
		return &http.Client{Transport: t}
	}
	out := []*http.Client{}
	if a.kernel.version() != "" {
		out = append(out, mk(&url.URL{Scheme: "http", Host: "127.0.0.1:" + strconv.Itoa(a.kernel.mixedPort())}))
	}
	return append(out, mk(nil))
}

var stallLimit = 30 * time.Second

type readerFunc func([]byte) (int, error)

func (f readerFunc) Read(b []byte) (int, error) { return f(b) }

// tryAll 按「线路 × 地址」挨个试，use 返回 nil 才算成功
func (a *App) tryAll(ctx context.Context, urls []string, use func(io.Reader) error) error {
	var last error
	for _, addr := range urls {
		for _, c := range a.clients() {
			err := func() error {
				// 连上了却一直不来数据的，30 秒就换下一条线路
				one, cancel := context.WithCancel(ctx)
				defer cancel()
				idle := time.AfterFunc(stallLimit, cancel)
				defer idle.Stop()
				req, err := http.NewRequestWithContext(one, "GET", addr, nil)
				if err != nil {
					return err
				}
				req.Header.Set("User-Agent", "mihomo-kit")
				resp, err := c.Do(req)
				if err != nil {
					return err
				}
				defer resp.Body.Close()
				if resp.StatusCode != 200 {
					return fmt.Errorf("%s 返回 %d", req.URL.Host, resp.StatusCode)
				}
				err = use(readerFunc(func(b []byte) (int, error) {
					idle.Reset(stallLimit)
					return resp.Body.Read(b)
				}))
				if err != nil && one.Err() != nil && ctx.Err() == nil {
					return fmt.Errorf("%s 半天没有数据", req.URL.Host)
				}
				return err
			}()
			c.CloseIdleConnections()
			if err == nil {
				return nil
			}
			if ctx.Err() != nil {
				return ctx.Err()
			}
			last = err
		}
	}
	return last
}

func (u *Updater) Check(ctx context.Context) error {
	if u.key == "" {
		return fail(http.StatusConflict, "dev_build", "这是自己编译的开发版，没有内置更新公钥，不能自动更新")
	}
	u.mu.Lock()
	if u.state != "idle" {
		u.mu.Unlock()
		return nil
	}
	u.state = "checking"
	u.mu.Unlock()
	defer func() { // 出错也别卡在「正在查」
		u.mu.Lock()
		if u.state == "checking" {
			u.state = "idle"
		}
		u.mu.Unlock()
	}()
	ctx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	err := u.app.tryAll(ctx, u.manifestURLs(), func(r io.Reader) error {
		b, err := io.ReadAll(io.LimitReader(r, 1<<20))
		if err != nil {
			return err
		}
		m, err := openManifest(u.key, b)
		if err != nil {
			return err
		}
		u.mu.Lock()
		// 签过名的旧说明也可能被重放：只往新的方向走
		if u.manifest == nil || !newer(u.manifest.Version, m.Version) {
			u.manifest = m
		}
		u.checked = time.Now()
		u.mu.Unlock()
		return nil
	})
	if err != nil {
		err = fmt.Errorf("查新版没成功（网络不通或 GitHub 打不开）：%w", err)
	}
	u.set("idle", 0, err)
	return err
}

// Apply 开始更新；马上返回，进度看 View。真正换文件由单独的进程做，助手自己会被它重启
func (u *Updater) Apply() error {
	if v := u.View(); !v.Available {
		return fail(http.StatusConflict, "no_update", "已经是最新版")
	}
	u.mu.Lock()
	if u.state != "idle" {
		u.mu.Unlock()
		return fail(http.StatusConflict, "busy", "正在更新或正在查新版，稍等")
	}
	u.mu.Unlock()
	if err := u.app.gate.take(compKit); err != nil {
		return err
	}
	u.mu.Lock()
	u.state, u.err, u.progress = "downloading", "", 0
	m := *u.manifest
	u.mu.Unlock()
	go func() {
		defer u.app.gate.free(compKit)
		if err := u.prepareAndSwap(&m); err != nil {
			log.Printf("更新到 %s 没成功：%v", m.Version, err)
			u.set("idle", 0, fmt.Errorf("更新没成功，现在的版本没动：%w", err))
		}
	}()
	return nil
}

func (u *Updater) prepareAndSwap(m *Manifest) error {
	p := u.app.paths
	dir := p.UpdateDir()
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	pkg := filepath.Join(dir, "package.zip")
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Minute)
	defer cancel()
	err := u.app.tryAll(ctx, u.fileURLs(m), func(r io.Reader) error { return u.save(r, pkg, m) })
	if err != nil {
		return fmt.Errorf("下载没成功：%w", err)
	}
	u.set("applying", 100, nil)
	stage := filepath.Join(dir, "stage")
	if err := unpack(pkg, stage); err != nil {
		return fmt.Errorf("安装包解不开：%w", err)
	}
	_ = os.Remove(pkg)
	if err := startApply(p, stage, u.app.version, m.Version); err != nil {
		return err
	}
	// 换装进程一上来就会让本助手退出；一分钟后还在，说明它没跑起来
	time.Sleep(time.Minute)
	return errors.New("换装程序没有启动")
}

func (u *Updater) save(r io.Reader, dst string, m *Manifest) error {
	return saveVerified(r, dst, m.Size, m.SHA256, func(p int) {
		u.mu.Lock()
		u.progress = p
		u.mu.Unlock()
	})
}

const maxDownload = 300 << 20 // 没写大小时的上限

// saveVerified 边下边算摘要，对得上才算数。size = 0 表示说明里没写大小（那就不报进度）
func saveVerified(r io.Reader, dst string, size int64, sum string, progress func(int)) error {
	f, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer f.Close()
	limit := size
	if limit <= 0 {
		limit = maxDownload
	}
	h := sha256.New()
	var got int64
	buf := make([]byte, 64<<10)
	for {
		n, rerr := r.Read(buf)
		if n > 0 {
			got += int64(n)
			if got > limit {
				return errors.New("下载到的文件比说明里的大，已丢弃")
			}
			h.Write(buf[:n])
			if _, err := f.Write(buf[:n]); err != nil {
				return err
			}
			if size > 0 {
				progress(int(got * 100 / size))
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			return rerr
		}
	}
	if size > 0 && got != size || !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), sum) {
		return errors.New("下载到的文件和说明里的摘要对不上，已丢弃")
	}
	return f.Close()
}

// ---------- 安装包 ----------

type fileRule int

const (
	ruleSkip    fileRule = iota // 不碰
	ruleReplace                 // 换成新的
	ruleMissing                 // 只补缺的，你改过的不动
)

// packageRule：安装包里的一个文件（相对路径，/ 分隔）装到哪、怎么装。
// 你的配置、节点、内核、面板、日志、备份、用量记录都不在能碰的范围里。
func packageRule(rel, goos, goarch string) (dst string, rule fileRule) {
	switch rel {
	case "bin/kit.exe", "bin/mihomo-kit.exe":
		if goos == "windows" {
			return rel, ruleReplace
		}
		return "", ruleSkip
	case "config/config.template.yaml":
		return rel, ruleReplace
	}
	if strings.HasPrefix(rel, "bin/") {
		if goos == "darwin" && rel == "bin/kit-darwin-"+goarch {
			return "bin/kit", ruleReplace
		}
		if goos == "linux" && rel == "bin/kit-linux-"+goarch { // 只有自动测试会用到
			return "bin/kit", ruleReplace
		}
		return "", ruleSkip
	}
	if strings.HasPrefix(rel, "config/dns/") && strings.HasSuffix(rel, ".yaml") {
		return rel, ruleMissing
	}
	if strings.HasPrefix(rel, "config/private/") && strings.HasSuffix(rel, ".example.yaml") {
		return rel, ruleReplace
	}
	dir, file := path.Split(rel)
	if dir == "" {
		switch strings.ToLower(path.Ext(file)) {
		case ".cmd", ".md", ".txt", ".ico", ".svg":
			return rel, ruleReplace
		}
		if file == "VERSION" {
			return rel, ruleReplace
		}
		return "", ruleSkip
	}
	switch strings.SplitN(rel, "/", 2)[0] {
	case "scripts", "macos", "tray", "assets", "docs":
		return rel, ruleReplace
	}
	return "", ruleSkip
}

// unpack 解压安装包（最外层目录去掉）。只收普通文件，路径跳出目录的、过大的一律拒绝
func unpack(pkg, stage string) error {
	z, err := zip.OpenReader(pkg)
	if err != nil {
		return err
	}
	defer z.Close()
	var total uint64
	n := 0
	for _, f := range z.File {
		_, rel, ok := strings.Cut(f.Name, "/")
		if !ok || rel == "" || strings.HasSuffix(rel, "/") {
			continue
		}
		if !f.Mode().IsRegular() || strings.Contains(rel, `\`) || strings.Contains(rel, ":") || !filepath.IsLocal(filepath.FromSlash(rel)) || path.Clean(rel) != rel {
			return fmt.Errorf("包里有不该有的路径：%q", f.Name)
		}
		if total += f.UncompressedSize64; total > 300<<20 {
			return errors.New("解压出来太大")
		}
		if _, rule := packageRule(rel, runtime.GOOS, runtime.GOARCH); rule == ruleSkip {
			continue
		}
		dst := filepath.Join(stage, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		if err := func() error {
			r, err := f.Open()
			if err != nil {
				return err
			}
			defer r.Close()
			w, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, f.Mode().Perm()|0o600)
			if err != nil {
				return err
			}
			if _, err := io.Copy(w, io.LimitReader(r, int64(f.UncompressedSize64))); err != nil {
				w.Close()
				return err
			}
			return w.Close()
		}(); err != nil {
			return err
		}
		n++
	}
	if _, err := os.Stat(filepath.Join(stage, "VERSION")); err != nil || n < 10 {
		return errors.New("包里缺文件")
	}
	return nil
}

// ---------- 接口 ----------

func (a *App) apiUpdate(*http.Request) (any, error) { return a.updater.View(), nil }

func (a *App) apiUpdateCheck(r *http.Request) (any, error) {
	if err := a.updater.Check(r.Context()); err != nil {
		return nil, err
	}
	return a.updater.View(), nil
}

func (a *App) apiUpdateApply(*http.Request) (any, error) {
	if err := a.updater.Apply(); err != nil {
		return nil, err
	}
	return a.updater.View(), nil
}

// apiUpdateSkip：跳过这一版（再出更新的还会提示）；version 留空 = 取消跳过
func (a *App) apiUpdateSkip(r *http.Request) (any, error) {
	var in struct {
		Version string `json:"version"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if _, ok := parseVersion(in.Version); in.Version != "" && !ok {
		return nil, fail(http.StatusBadRequest, "bad_version", "版本号不对：%s", in.Version)
	}
	err := a.settings.Update(func(s *Settings) { s.UpdateSkip = in.Version })
	return a.updater.View(), err
}

// apiUpdateSnooze：过几天再提示，默认 3 天
func (a *App) apiUpdateSnooze(r *http.Request) (any, error) {
	in := struct {
		Days int `json:"days"`
	}{3}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	in.Days = min(max(in.Days, 0), 90)
	err := a.settings.Update(func(s *Settings) { s.UpdateSnooze = time.Now().AddDate(0, 0, in.Days) })
	return a.updater.View(), err
}
