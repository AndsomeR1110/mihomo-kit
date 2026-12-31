package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// 改配置的唯一入口：改文字 → 内核自己检查一遍（mihomo -t）→ 记下改之前的样子 → 写回 → 热加载。
// 哪一步不对都退回原样；每次改动都能撤销（data/changes 里留最近 40 次）。
type Changer struct {
	paths  Paths
	kernel *Kernel
	mu     sync.Mutex
}

type changeRecord struct {
	ID     string    `json:"id"`
	At     time.Time `json:"at"`
	By     string    `json:"by"` // 页面、命令行、Agent 的名字
	What   string    `json:"what"`
	Undone bool      `json:"undone,omitempty"`
	Before string    `json:"before,omitempty"`
	After  string    `json:"after,omitempty"`
}

const keepChanges = 40

func (c *Changer) dir() string { return c.paths.join("data", "changes") }

var linkRe = regexp.MustCompile(`[A-Za-z][A-Za-z0-9+.-]*://[^\s"<>]+`)

// hideLinks：内核的报错里可能带着订阅链接、节点链接，给人看之前盖掉
func hideLinks(s string) string { return linkRe.ReplaceAllString(s, "〈链接已隐藏〉") }

var testMsg = regexp.MustCompile(`msg="((?:[^"\\]|\\.)*)"`)

// check 让内核检查一份配置，不影响正在运行的
func (c *Changer) check(text string) error {
	if _, err := os.Stat(c.paths.Kernel()); err != nil {
		return fail(http.StatusConflict, "no_kernel", "还没有内核程序，先运行一次安装")
	}
	file := c.paths.join("data", "candidate.yaml")
	if err := writeFileAtomic(file, []byte(text), 0o600); err != nil {
		return err
	}
	defer os.Remove(file)
	if err := testConfig(c.paths.Kernel(), c.paths.Config(), file); err != nil {
		return fail(http.StatusUnprocessableEntity, "bad_config", "内核不认这样改出来的配置，没有生效：%v", err)
	}
	return nil
}

// testConfig 用 bin 这个内核检查一份配置（mihomo -t）；不行就返回它说的原因
func testConfig(bin, dir, file string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "-t", "-d", dir, "-f", file)
	hideWindow(cmd)
	out, err := cmd.CombinedOutput()
	if err == nil && strings.Contains(string(out), "test is successful") {
		return nil
	}
	why := ""
	for _, l := range strings.Split(string(out), "\n") {
		if m := testMsg.FindStringSubmatch(l); m != nil && (strings.Contains(l, "level=error") || strings.Contains(l, "level=fatal")) {
			why = m[1]
		}
	}
	if why == "" {
		why = hideLinks(strings.TrimSpace(string(out)))
		if len(why) > 300 {
			why = why[len(why)-300:]
		}
	}
	if why == "" {
		why = fmt.Sprint(err)
	}
	return errors.New(hideLinks(why))
}

// write 写回 config.yaml，权限和原来一样
func (c *Changer) write(text string) error {
	perm := os.FileMode(0o600)
	if st, err := os.Stat(c.paths.ConfigFile()); err == nil {
		perm = st.Mode().Perm()
	}
	if err := writeConfigFile(c.paths.ConfigFile(), []byte(text), perm); err != nil {
		return fail(http.StatusConflict, "write_failed", "写不了 config.yaml（%v）", err)
	}
	return nil
}

func (c *Changer) reload() error {
	return c.kernel.call(40*time.Second, "PUT", "/configs", map[string]string{"path": "", "payload": ""}, nil)
}

// Edit 改配置。mutate 改文字；返回有没有真的改动
func (c *Changer) Edit(by, what string, mutate func(*confText) error) (bool, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	before := c.paths.configText()
	if before == "" {
		return false, fail(http.StatusConflict, "no_config", "还没有 config.yaml，先导入订阅或运行一次安装")
	}
	conf := parseConf(before)
	if err := mutate(conf); err != nil {
		return false, err
	}
	after := conf.String()
	if after == before {
		return false, nil
	}
	return true, c.swap(by, what, before, after)
}

func (c *Changer) swap(by, what, before, after string) error {
	if err := c.check(after); err != nil {
		return err
	}
	if c.paths.configText() != before {
		return fail(http.StatusConflict, "busy", "config.yaml 刚被别的程序改过，请再试一次")
	}
	if err := c.write(after); err != nil {
		return err
	}
	if c.kernel.version() != "" {
		if err := c.reload(); err != nil {
			back := c.write(before)
			if back == nil {
				back = c.reload()
			}
			if back != nil {
				log.Printf("退回配置：%s", hideLinks(back.Error()))
			}
			return fail(http.StatusUnprocessableEntity, "reload_failed", "内核没有接受新配置，已退回原样：%s", hideLinks(err.Error()))
		}
		c.saveApplied()
	}
	by, what = hideLinks(by), hideLinks(what)
	c.record(by, what, before, after)
	log.Printf("改配置（%s）：%s", by, what)
	return nil
}

// quiet 只改文字、不热加载：模式、TUN 开关这些已经用接口改过了，写回去是为了重启后还一样
func (c *Changer) quiet(mutate func(*confText)) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	before := c.paths.configText()
	if before == "" {
		return nil
	}
	conf := parseConf(before)
	mutate(conf)
	if after := conf.String(); after != before {
		return c.write(after)
	}
	return nil
}

func (c *Changer) record(by, what, before, after string) {
	if err := os.MkdirAll(c.dir(), 0o700); err != nil {
		return
	}
	now := time.Now()
	r := changeRecord{ID: now.Format("20060102-150405.000"), At: now, By: by, What: what, Before: before, After: after}
	if err := writeJSONFile(filepath.Join(c.dir(), r.ID+".json"), r); err != nil {
		log.Printf("记改动：%v", err)
	}
	files := c.files()
	for len(files) > keepChanges {
		os.Remove(files[0])
		files = files[1:]
	}
}

func (c *Changer) files() []string {
	files, _ := filepath.Glob(filepath.Join(c.dir(), "*.json"))
	sort.Strings(files)
	return files
}

// List 最近的改动，新的在前，不带配置内容
func (c *Changer) List() []changeRecord {
	out := []changeRecord{}
	files := c.files()
	for i := len(files) - 1; i >= 0; i-- {
		var r changeRecord
		if readJSONFile(files[i], &r) == nil {
			r.Before, r.After = "", ""
			out = append(out, r)
		}
	}
	return out
}

// Undo 撤销最近一次还没撤销的改动
func (c *Changer) Undo(by string) (*changeRecord, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	files := c.files()
	for i := len(files) - 1; i >= 0; i-- {
		var r changeRecord
		if readJSONFile(files[i], &r) != nil || r.Undone || r.Before == "" {
			continue
		}
		cur := c.paths.configText()
		if cur != r.After && normalConf(cur) != normalConf(r.After) {
			return nil, fail(http.StatusConflict, "changed_since", "「%s」之后 config.yaml 又被别的程序改过，直接撤销会连那次一起丢掉，所以没动。可以用 rollback 退回「已知可用」的版本", r.What)
		}
		// 模式、局域网共享和 TUN 开关不算改动，撤销时保持现在的样子
		back := parseConf(r.Before)
		now := parseConf(cur)
		if mode := configScalar(cur, "mode", ""); mode != "" {
			back.setScalar("", "mode", mode)
		}
		if lan := configScalar(cur, "allow-lan", ""); lan != "" {
			back.setScalar("", "allow-lan", lan)
		}
		if v := now.scalarIn("tun", "enable"); v != "" {
			back.setScalar("tun", "enable", v)
		}
		if err := c.check(back.String()); err != nil {
			return nil, err
		}
		if err := c.write(back.String()); err != nil {
			return nil, err
		}
		if c.kernel.version() != "" {
			if err := c.reload(); err != nil {
				_ = c.write(cur)
				_ = c.reload()
				return nil, fail(http.StatusUnprocessableEntity, "reload_failed", "内核没有接受，保持原样：%s", hideLinks(err.Error()))
			}
			c.saveApplied()
		}
		r.Undone = true
		_ = writeJSONFile(files[i], r)
		log.Printf("撤销（%s）：%s", by, r.What)
		r.Before, r.After = "", ""
		return &r, nil
	}
	return nil, fail(http.StatusNotFound, "nothing", "没有可以撤销的改动")
}

func normalConf(s string) string {
	c := parseConf(s)
	c.setScalar("", "allow-lan", "false")
	c.setScalar("", "mode", "rule")
	if c.scalarIn("tun", "enable") != "" {
		c.setScalar("tun", "enable", "true")
	}
	return c.String()
}

var managedPrivate = regexp.MustCompile(`^(infra-direct\.yaml|nodes\.yaml|subscription\.txt|links\.txt|subscriptions\.txt|import-[0-9a-f]+\.yaml|custom-nodes\.json|custom\.yaml)$`)

// saveApplied：脚本那边靠 backup/applied 在内核起不来时自动退回，这里改成功了也要一起更新，免得退回到老样子
func (c *Changer) saveApplied() {
	dst := filepath.Join(c.paths.Backup(), "applied")
	if _, err := os.Stat(filepath.Join(dst, "config.yaml")); err != nil {
		return // 还没走过一次正式安装 / 应用，不替它建
	}
	err := func() error {
		if err := copyFile(c.paths.ConfigFile(), filepath.Join(dst, "config.yaml"), 0o600); err != nil {
			return err
		}
		want := map[string]bool{}
		es, err := os.ReadDir(c.paths.Private())
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Join(dst, "private"), 0o700); err != nil {
			return err
		}
		_, noSub := os.Stat(filepath.Join(c.paths.Private(), "subscription.txt"))
		for _, e := range es {
			if n := e.Name(); managedPrivate.MatchString(n) && !(n == "nodes.yaml" && noSub == nil) {
				want[n] = true
				if err := copyFile(filepath.Join(c.paths.Private(), n), filepath.Join(dst, "private", n), 0o600); err != nil {
					return err
				}
			}
		}
		old, err := os.ReadDir(filepath.Join(dst, "private"))
		if err != nil {
			return err
		}
		for _, e := range old {
			if managedPrivate.MatchString(e.Name()) && !want[e.Name()] {
				err = errors.Join(err, os.Remove(filepath.Join(dst, "private", e.Name())))
			}
		}
		return err
	}()
	if err != nil {
		log.Printf("更新「上次成功应用」的快照：%v", err)
	}
}

// byFrom：谁改的，记在改动记录里给用户看。Agent 自己报名字（X-Kit-Client，中文要按网址编码）
func byFrom(r *http.Request) string {
	b := r.Header.Get("X-Kit-Client")
	if u, err := url.PathUnescape(b); err == nil {
		b = u
	}
	b = strings.TrimSpace(strings.Map(func(c rune) rune {
		if c < 32 || c == 127 {
			return -1
		}
		return c
	}, b))
	if q := []rune(b); len(q) > 40 {
		b = string(q[:40])
	}
	switch b {
	case "":
		return "本机程序"
	case "page":
		return "网页"
	case "cli":
		return "命令行"
	}
	return hideLinks(b)
}
