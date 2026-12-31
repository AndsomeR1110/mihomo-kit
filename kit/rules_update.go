package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// 更新规则集（config/ruleset）和 geodata。它们没有版本号，用时间代替。
// 下载和检查交给正在运行的内核：它拉回来先解析，坏的不会写进文件。更新前整套备份，规则少了就自动还原，也能手动退回。
type RulesUpdater struct {
	app *App
	progressState
	latestURL string

	upMu     sync.Mutex
	upstream time.Time
}

func newRulesUpdater(a *App) *RulesUpdater {
	return &RulesUpdater{app: a, progressState: progressState{state: "idle"},
		latestURL: "https://api.github.com/repos/MetaCubeX/meta-rules-dat/commits/meta"}
}

func rulesRecordFile(p Paths) string { return filepath.Join(p.Data(), "last-rules-update.json") }
func rulesBackup(p Paths) string     { return p.join("backup", "rules-previous") }

const rulesTime = "2006-01-02 15:04"

// ruleFiles：规则集和 geodata 文件，相对 config/，/ 分隔。配置里没用 geodata 的就没有
func ruleFiles(dir string) []string {
	var out []string
	for _, sub := range []string{"ruleset", "rules"} {
		es, _ := os.ReadDir(filepath.Join(dir, sub))
		for _, e := range es {
			if e.Type().IsRegular() && !strings.HasPrefix(e.Name(), ".") {
				out = append(out, sub+"/"+e.Name())
			}
		}
	}
	return append(out, geoFiles(dir)...)
}

func geoFiles(dir string) []string {
	var out []string
	es, _ := os.ReadDir(dir)
	for _, e := range es {
		switch strings.ToLower(e.Name()) {
		case "geoip.dat", "geosite.dat", "geoip.metadb", "country.mmdb", "asn.mmdb":
			if e.Type().IsRegular() {
				out = append(out, e.Name())
			}
		}
	}
	return out
}

// newestRule：最近一次有规则文件更新是什么时候
func newestRule(dir string) time.Time {
	var at time.Time
	for _, f := range ruleFiles(dir) {
		if fi, err := os.Stat(filepath.Join(dir, filepath.FromSlash(f))); err == nil && fi.ModTime().After(at) {
			at = fi.ModTime()
		}
	}
	return at
}

func (u *RulesUpdater) Check(ctx context.Context) error {
	u.mu.Lock()
	if u.state != "idle" {
		u.mu.Unlock()
		return nil
	}
	u.state = "checking"
	u.mu.Unlock()
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	err := u.app.tryAll(ctx, []string{u.latestURL}, func(r io.Reader) error {
		var v struct {
			Commit struct {
				Committer struct {
					Date time.Time `json:"date"`
				} `json:"committer"`
			} `json:"commit"`
		}
		if err := json.NewDecoder(io.LimitReader(r, 8<<20)).Decode(&v); err != nil {
			return err
		}
		if v.Commit.Committer.Date.IsZero() {
			return errors.New("回包里没有时间")
		}
		u.upMu.Lock()
		u.upstream = v.Commit.Committer.Date
		u.upMu.Unlock()
		return nil
	})
	u.mu.Lock()
	u.checked = time.Now()
	u.mu.Unlock()
	if err != nil {
		err = fmt.Errorf("没查到规则集的最新时间（不影响更新）：%w", err)
	}
	u.set("idle", 0, err)
	return err
}

func (u *RulesUpdater) component() componentView {
	p := u.app.paths
	v := componentView{ID: compRules, Name: compName[compRules], Current: "没下载", Last: readRecord(rulesRecordFile(p))}
	if n := len(geoFiles(p.Config())); n > 0 {
		v.Name = "规则集与 geodata"
	}
	u.mu.Lock()
	v.State, v.Progress, v.Error, v.CheckedAt = u.state, u.progress, u.err, u.checked
	u.mu.Unlock()
	at := newestRule(p.Config())
	if !at.IsZero() {
		v.Current = at.Format(rulesTime)
	}
	u.upMu.Lock()
	up := u.upstream
	u.upMu.Unlock()
	if !up.IsZero() {
		v.Latest = up.Local().Format(rulesTime)
		v.Available = up.After(at)
	}
	if b := newestRule(rulesBackup(p)); !b.IsZero() {
		v.Previous = b.Format(rulesTime)
	}
	return v
}

func (u *RulesUpdater) counts() (map[string]int, error) {
	var ps struct{ Providers map[string]ruleProvider }
	if err := u.app.kernel.get("/providers/rules", &ps); err != nil {
		return nil, err
	}
	out := map[string]int{}
	for n, x := range ps.Providers {
		if strings.EqualFold(x.VehicleType, "http") {
			out[n] = x.RuleCount
		}
	}
	return out, nil
}

func (u *RulesUpdater) start() error {
	if u.app.kernel.version() == "" {
		return fail(http.StatusConflict, "kernel_down", "规则集由内核下载和检查，先启动代理再更新")
	}
	if err := u.app.gate.take(compRules); err != nil {
		return err
	}
	u.set("downloading", 0, nil)
	return nil
}

// Apply 开始更新；马上返回
func (u *RulesUpdater) Apply() error {
	if err := u.start(); err != nil {
		return err
	}
	go func() { _ = u.work("update", u.update) }()
	return nil
}

// auto：开了「规则集自动更新」时，隔一天悄悄更新一次。没在运行、正忙着别的就算了
func (u *RulesUpdater) auto(context.Context) error {
	if time.Since(newestRule(u.app.paths.Config())) < 20*time.Hour || u.start() != nil {
		return nil
	}
	return u.work("update", u.update)
}

func (u *RulesUpdater) Rollback() error {
	if len(ruleFiles(rulesBackup(u.app.paths))) == 0 {
		return fail(http.StatusConflict, "no_backup", "没有留着的上一版规则集")
	}
	if err := u.start(); err != nil {
		return err
	}
	go func() { _ = u.work("rollback", u.rollback) }()
	return nil
}

func (u *RulesUpdater) work(kind string, do func() (note string, err error)) error {
	defer u.app.gate.free(compRules)
	dir := u.app.paths.Config()
	from := newestRule(dir)
	note, err := do()
	rec := ApplyRecord{Kind: kind, From: from.Format(rulesTime), To: newestRule(dir).Format(rulesTime), OK: err == nil, Note: note, At: time.Now()}
	if err != nil {
		rec.Error = hideLinks(err.Error())
		rec.RolledBack = errors.Is(err, errRestored)
		log.Printf("规则集：%v", err)
	}
	_ = writeJSONFile(rulesRecordFile(u.app.paths), rec)
	u.set("idle", 0, nil)
	return err
}

var errRestored = errors.New("已还原成更新前的样子")

func (u *RulesUpdater) update() (string, error) {
	p, k := u.app.paths, u.app.kernel
	before, err := u.counts()
	if err != nil {
		return "", err
	}
	if len(before) == 0 && len(geoFiles(p.Config())) == 0 {
		return "", errors.New("配置里没有要下载的规则集")
	}
	if err := saveRules(p); err != nil {
		return "", fmt.Errorf("备份现在的规则集：%w", err)
	}
	var names, failed []string
	for n := range before {
		names = append(names, n)
	}
	sort.Strings(names)
	done := 0
	for i, n := range names {
		if err := k.call(60*time.Second, "PUT", "/providers/rules/"+pathEscape(n), nil, nil); err != nil {
			if errors.Is(err, errKernelDown) {
				return "", err
			}
			failed = append(failed, n)
			log.Printf("规则集 %s 没更新：%s", n, hideLinks(err.Error()))
		} else {
			done++
		}
		u.step((i + 1) * 100 / len(names))
	}
	geo := len(geoFiles(p.Config())) > 0
	if geo {
		if err := k.call(3*time.Minute, "POST", "/configs/geo", map[string]string{"path": "", "payload": ""}, nil); err != nil {
			failed = append(failed, "geodata")
			log.Printf("geodata 没更新：%s", hideLinks(err.Error()))
		} else {
			done++
		}
	}
	if done == 0 {
		return "", errors.New("一个都没下载成功（网络不通或 GitHub 打不开），规则集没有变")
	}
	// 内核只收能解析的，但也防一手「解析得了、里面却是空的」
	after, err := u.counts()
	if err != nil {
		return "", err
	}
	for n, had := range before {
		if had > 0 && after[n] == 0 {
			if e := u.restore(); e != nil {
				return "", fmt.Errorf("规则集 %s 更新后是空的，还原也没成功：%w", n, e)
			}
			return "", fmt.Errorf("规则集 %s 更新后是空的，%w", n, errRestored)
		}
	}
	note := fmt.Sprintf("更新了 %d 个", done)
	if len(failed) > 0 {
		note += "；没更新成的还是原来的：" + strings.Join(failed, "、")
	}
	return note, nil
}

func (u *RulesUpdater) rollback() (string, error) { return "", u.restore() }

// restore 和备份对调，再让内核重新读一遍
func (u *RulesUpdater) restore() error {
	p := u.app.paths
	keep := p.join("data", "rules-swap")
	if err := freshDir(keep); err != nil {
		return err
	}
	defer os.RemoveAll(keep)
	if err := copyRules(rulesBackup(p), keep); err != nil {
		return err
	}
	if err := saveRules(p); err != nil {
		return err
	}
	now := time.Now()
	for _, f := range ruleFiles(keep) {
		dst := filepath.Join(p.Config(), filepath.FromSlash(f))
		if err := replaceFile(filepath.Join(keep, filepath.FromSlash(f)), dst, 0o644); err != nil {
			return err
		}
		_ = os.Chtimes(dst, now, now) // 标成刚更新过，不然内核一读就嫌旧、马上又去下新的
	}
	c := u.app.switcher.changer
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.reload()
}

func saveRules(p Paths) error {
	next := rulesBackup(p) + ".next"
	if err := os.RemoveAll(next); err != nil {
		return err
	}
	defer os.RemoveAll(next)
	if err := copyRules(p.Config(), next); err != nil {
		return err
	}
	if err := os.RemoveAll(rulesBackup(p)); err != nil {
		return err
	}
	return renameDir(next, rulesBackup(p))
}

// copyRules 复制规则文件，保留时间（界面拿它当版本）
func copyRules(from, to string) error {
	if err := os.MkdirAll(to, 0o755); err != nil {
		return err
	}
	for _, f := range ruleFiles(from) {
		src, dst := filepath.Join(from, filepath.FromSlash(f)), filepath.Join(to, filepath.FromSlash(f))
		fi, err := os.Stat(src)
		if err != nil {
			return err
		}
		if err := copyFile(src, dst, 0o644); err != nil {
			return err
		}
		if err := os.Chtimes(dst, fi.ModTime(), fi.ModTime()); err != nil {
			return err
		}
	}
	return nil
}
