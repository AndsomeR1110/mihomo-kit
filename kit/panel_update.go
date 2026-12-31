package main

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// 更新网页面板 zashboard：下载 → 对过 GitHub 官方摘要 → 解开、套上套件外观 → 整个目录换进去。
// 旧的留在 backup/ui-previous，和 update-panel 脚本用的是同一份，两边可以混着用。内核不用重启。
const panelRepo = "https://github.com/Zephyruso/zashboard/releases/"

type PanelUpdater struct {
	app *App
	progressState
	latestURL string
	fileURLs  func(tag string) []string

	upMu     sync.Mutex
	upstream *panelRelease
}

type panelRelease struct {
	Version, Date, Notes, SHA256 string
	Size                         int64
}

func newPanelUpdater(a *App) *PanelUpdater {
	return &PanelUpdater{app: a, progressState: progressState{state: "idle"},
		latestURL: "https://api.github.com/repos/Zephyruso/zashboard/releases/latest",
		fileURLs: func(v string) []string {
			u := panelRepo + "download/v" + v + "/dist.zip"
			return []string{u, githubMirror + u}
		}}
}

func (p Paths) UI() string           { return p.join("config", "ui") }
func (p Paths) UIPrevious() string   { return p.join("backup", "ui-previous") }
func panelRecordFile(p Paths) string { return filepath.Join(p.Data(), "last-panel-update.json") }
func hasPanel(dir string) bool {
	_, err := os.Stat(filepath.Join(dir, "index.html"))
	return err == nil
}

var panelGuess = regexp.MustCompile(`(?i)zashboard[^0-9<]{0,12}v?(\d+\.\d+\.\d+)`)

// panelVersion：发布包里没有版本文件，下载时记在 .kit-version；没有就从页面里猜，再不行说构建日期
func panelVersion(dir string) string {
	idx := filepath.Join(dir, "index.html")
	fi, err := os.Stat(idx)
	if err != nil {
		return ""
	}
	if v := trimV(strings.TrimSpace(readText(filepath.Join(dir, ".kit-version")))); v != "" {
		if _, ok := parseVersion(v); ok {
			return v
		}
	}
	if m := panelGuess.FindStringSubmatch(readText(idx)); m != nil {
		return m[1]
	}
	return "构建于 " + fi.ModTime().Format("2006-01-02")
}

func (u *PanelUpdater) Check(ctx context.Context) error {
	u.mu.Lock()
	if u.state != "idle" {
		u.mu.Unlock()
		return nil
	}
	u.state = "checking"
	u.mu.Unlock()
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	err := func() error {
		rel, err := u.app.githubLatest(ctx, u.latestURL)
		if err != nil {
			return err
		}
		size, sum, err := rel.asset("dist.zip")
		if err != nil {
			return err
		}
		u.upMu.Lock()
		u.upstream = &panelRelease{Version: trimV(rel.Tag), Date: rel.Published.Format("2006-01-02"), Notes: clip(rel.Body, 6000), SHA256: sum, Size: size}
		u.upMu.Unlock()
		return nil
	}()
	u.mu.Lock()
	u.checked = time.Now()
	u.mu.Unlock()
	if err != nil {
		err = fmt.Errorf("没查到面板的最新版：%w", err)
	}
	u.set("idle", 0, err)
	return err
}

func (u *PanelUpdater) release() *panelRelease {
	u.upMu.Lock()
	defer u.upMu.Unlock()
	return u.upstream
}

func (u *PanelUpdater) component() componentView {
	p := u.app.paths
	set := u.app.settings.Get()
	v := componentView{ID: compPanel, Name: compName[compPanel], Current: panelVersion(p.UI()), Previous: panelVersion(p.UIPrevious()), Last: readRecord(panelRecordFile(p))}
	u.mu.Lock()
	v.State, v.Progress, v.Error, v.CheckedAt = u.state, u.progress, u.err, u.checked
	u.mu.Unlock()
	if r := u.release(); r != nil {
		v.Latest, v.Date, v.Notes, v.Size = r.Version, r.Date, r.Notes, r.Size
		_, known := parseVersion(v.Current)
		v.Available = v.Current != r.Version && (!known || newer(r.Version, v.Current))
		v.Skipped = set.PanelSkip == r.Version
		v.Notify = v.Available && known && !v.Skipped && time.Now().After(set.PanelSnooze)
	}
	if v.Current == "" {
		v.Current = "没装"
	}
	return v
}

func (u *PanelUpdater) Apply() error {
	r := u.release()
	if r == nil || !u.component().Available {
		return fail(http.StatusConflict, "no_update", "面板没有可以装的新版。先点「检查更新」")
	}
	if err := u.app.gate.take(compPanel); err != nil {
		return err
	}
	u.set("downloading", 0, nil)
	from := panelVersion(u.app.paths.UI())
	go u.work("update", from, r.Version, func() error { return u.install(r) })
	return nil
}

// Rollback 和上一版对调，所以再点一次就又换回来
func (u *PanelUpdater) Rollback() error {
	p := u.app.paths
	if !hasPanel(p.UIPrevious()) {
		return fail(http.StatusConflict, "no_backup", "没有留着的上一版面板")
	}
	if err := u.app.gate.take(compPanel); err != nil {
		return err
	}
	u.set("switching", 100, nil)
	from, to := panelVersion(p.UI()), panelVersion(p.UIPrevious())
	go u.work("rollback", from, to, func() error {
		next := p.join("config", ".ui.next")
		if err := os.RemoveAll(next); err != nil {
			return err
		}
		if err := copyTree(p.UIPrevious(), next); err != nil {
			return err
		}
		if err := brandPanel(p, next); err != nil {
			log.Printf("面板外观没套上：%v", err)
		}
		if err := swapPanel(p, next); err != nil {
			return err
		}
		if _, ok := parseVersion(from); ok {
			_ = u.app.settings.Update(func(s *Settings) { s.PanelSkip = from })
		}
		return nil
	})
	return nil
}

func (u *PanelUpdater) work(kind, from, to string, do func() error) {
	defer u.app.gate.free(compPanel)
	err := do()
	rec := ApplyRecord{Kind: kind, From: from, To: to, OK: err == nil, At: time.Now()}
	if err != nil {
		rec.Error = hideLinks(err.Error())
		log.Printf("换面板 %s → %s 没成功：%v", from, to, err)
	}
	_ = writeJSONFile(panelRecordFile(u.app.paths), rec)
	u.set("idle", 0, nil)
}

func (u *PanelUpdater) install(r *panelRelease) error {
	p := u.app.paths
	dir := p.join("data", "panel-update")
	if err := freshDir(dir); err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	pkg := filepath.Join(dir, "dist.zip")
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	err := u.app.tryAll(ctx, u.fileURLs(r.Version), func(b io.Reader) error { return saveVerified(b, pkg, r.Size, r.SHA256, u.step) })
	if err != nil {
		return fmt.Errorf("下载没成功：%w", err)
	}
	u.set("switching", 100, nil)
	next := p.join("config", ".ui.next") // 和 config/ui 在同一个盘，换进去只是改名
	if err := os.RemoveAll(next); err != nil {
		return err
	}
	defer os.RemoveAll(next)
	if err := unpackPanel(pkg, next); err != nil {
		return fmt.Errorf("面板压缩包有问题：%w", err)
	}
	if err := os.WriteFile(filepath.Join(next, ".kit-version"), []byte("v"+r.Version+"\n"), 0o644); err != nil {
		return err
	}
	if err := brandPanel(p, next); err != nil {
		log.Printf("面板外观没套上，不影响使用：%v", err)
	}
	return swapPanel(p, next)
}

// unpackPanel 把 dist/（或根目录）里的文件解到 dst
func unpackPanel(pkg, dst string) error {
	z, err := zip.OpenReader(pkg)
	if err != nil {
		return err
	}
	defer z.Close()
	prefix, found := "", false
	for _, f := range z.File {
		if f.Name == "dist/index.html" {
			prefix, found = "dist/", true
		} else if f.Name == "index.html" {
			found = true
		}
	}
	if !found {
		return errors.New("里面没有 index.html")
	}
	var total uint64
	for _, f := range z.File {
		rel, ok := strings.CutPrefix(f.Name, prefix)
		if !ok || rel == "" || strings.HasSuffix(rel, "/") {
			continue
		}
		if !f.Mode().IsRegular() || strings.ContainsAny(rel, `\:`) || !filepath.IsLocal(filepath.FromSlash(rel)) || path.Clean(rel) != rel {
			return fmt.Errorf("有不该有的路径：%q", f.Name)
		}
		if total += f.UncompressedSize64; total > 200<<20 {
			return errors.New("解压出来太大")
		}
		if err := func() error {
			r, err := f.Open()
			if err != nil {
				return err
			}
			defer r.Close()
			name := filepath.Join(dst, filepath.FromSlash(rel))
			if err := os.MkdirAll(filepath.Dir(name), 0o755); err != nil {
				return err
			}
			w, err := os.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
			if err != nil {
				return err
			}
			_, err = io.Copy(w, io.LimitReader(r, int64(f.UncompressedSize64)))
			return errors.Join(err, w.Close())
		}(); err != nil {
			return err
		}
	}
	return nil
}

// swapPanel：现在的挪开 → 新的挪进来 → 挪开的变成「上一版」。中间哪步不行都挪回去
func swapPanel(p Paths, next string) error {
	old := p.join("config", ".ui.old")
	if err := os.RemoveAll(old); err != nil {
		return err
	}
	had := false
	if _, err := os.Stat(p.UI()); err == nil {
		if err := renameDir(p.UI(), old); err != nil {
			return fmt.Errorf("面板目录正被别的程序占着，没有换：%w", err)
		}
		had = true
	}
	if err := renameDir(next, p.UI()); err != nil {
		if had {
			_ = renameDir(old, p.UI())
		}
		return fmt.Errorf("新面板放不进去，没有换：%w", err)
	}
	if !had {
		return nil
	}
	defer os.RemoveAll(old)
	if !hasPanel(old) {
		return nil
	}
	if err := os.MkdirAll(p.Backup(), 0o755); err != nil {
		return nil
	}
	if err := os.RemoveAll(p.UIPrevious()); err == nil && renameDir(old, p.UIPrevious()) != nil {
		_ = copyTree(old, p.UIPrevious())
	}
	return nil
}

func renameDir(from, to string) error {
	var err error
	for range 20 { // 浏览器正在取文件时会短暂占住
		if err = os.Rename(from, to); err == nil {
			return nil
		}
		time.Sleep(150 * time.Millisecond)
	}
	return err
}

func copyTree(from, to string) error {
	return filepath.WalkDir(from, func(name string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(from, name)
		if err != nil {
			return err
		}
		if d.IsDir() {
			return os.MkdirAll(filepath.Join(to, rel), 0o755)
		}
		fi, err := d.Info()
		if err != nil || !fi.Mode().IsRegular() {
			return err
		}
		return copyFile(name, filepath.Join(to, rel), fi.Mode().Perm())
	})
}

var (
	presetJS   = regexp.MustCompile(`(?s)# >>> kit-preset\.js >>>\r?\n\$PanelPresetJs = @'\r?\n(.*?)\r?\n'@\r?\n# <<< kit-preset\.js <<<`)
	metaUTF8   = regexp.MustCompile(`(?i)<meta\s+charset="?utf-8"?\s*/?>`)
	headTag    = regexp.MustCompile(`(?i)<head[^>]*>`)
	pageTitle  = regexp.MustCompile(`(?i)<title>[^<]*</title>`)
	panelTitle = "<title>mihomo 面板</title>"
)

// brandPanel 套上套件外观：和 scripts/panel-branding.ps1 做的一样，脚本内容也从那里取，只维护一份
func brandPanel(p Paths, dir string) error {
	m := presetJS.FindStringSubmatch(readText(p.join("scripts", "panel-branding.ps1")))
	if m == nil {
		return errors.New("scripts/panel-branding.ps1 里没有外观脚本")
	}
	idx := filepath.Join(dir, "index.html")
	html, err := os.ReadFile(idx)
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "kit-preset.js"), []byte(strings.ReplaceAll(m[1], "\r\n", "\n")+"\n"), 0o644); err != nil {
		return err
	}
	out := string(html)
	if !strings.Contains(out, "kit-preset.js") {
		at := metaUTF8.FindStringIndex(out)
		if at == nil {
			at = headTag.FindStringIndex(out)
		}
		if at == nil {
			return errors.New("面板的 index.html 不是预想的样子")
		}
		out = out[:at[1]] + "\n    <script src=\"./kit-preset.js\"></script>" + out[at[1]:]
	}
	out = pageTitle.ReplaceAllLiteralString(out, panelTitle)
	if err := os.WriteFile(idx, []byte(out), 0o644); err != nil {
		return err
	}
	for from, to := range map[string][]string{"panel-icon.svg": {"favicon.svg", "favicon-dark.svg"}, "panel-icon.ico": {"favicon.ico"}} {
		for _, n := range to {
			if _, err := os.Stat(p.join(from)); err == nil {
				if err := copyFile(p.join(from), filepath.Join(dir, n), 0o644); err != nil {
					return err
				}
			}
		}
	}
	return nil
}
