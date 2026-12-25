package main

import (
	"context"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"
)

// 给 Agent 用的几样：读配置（密钥盖掉）、改配置（先检查、能撤销）、导入节点、看连接、看日志。
// 和网页用的是同一套接口；说明写在 apidoc.go，AGENTS.md、OpenAPI、MCP 都从那里来。

const hidden = "〈已隐藏〉"

var secretKey = regexp.MustCompile(`(?i)^(\s*(?:- )?["']?(?:secret|password|uuid|private-key|pre-shared-key|psk|obfs-password|auth|auth-str|token|username|short-id|authentication)["']?\s*:\s*)(\S.*)$`)
var secretFlow = regexp.MustCompile(`(?i)((?:^|[\s{,])["']?(?:secret|password|uuid|private-key|pre-shared-key|psk|obfs-password|auth|auth-str|token|username|short-id)["']?\s*:\s*)("[^"]*"|'[^']*'|[^,}\s]+)`)

// maskConfig 盖掉密钥、节点凭据和订阅链接，其余原样
func maskConfig(text string) string {
	c := parseConf(text)
	a, b := c.section("proxy-providers")
	if ps, err := c.providers(); err == nil {
		for i := len(ps) - 1; i >= 0; i-- {
			for _, f := range ps[i].fields {
				if f.name == "url" {
					f.value.replace(c, hidden)
				}
			}
		}
	} else if a >= 0 {
		// 别名可能指向段外的链接，解析失败时不能只遮住第一处 url。
		for i, l := range c.lines {
			c.lines[i] = hideLinks(l)
		}
		for i := a; i < b; i++ {
			c.lines[i] = hidden
		}
		c.lines[a] = "proxy-providers: " + hidden
	}
	x, y := c.section("authentication")
	for i, l := range c.lines {
		if i >= a && i < b && a >= 0 {
			// 同时遮住注释和嵌套配置中的链接，保留公开的测速地址。
			l = linkRe.ReplaceAllStringFunc(l, func(link string) string {
				if strings.HasSuffix(strings.TrimRight(link, "',}"), "/generate_204") {
					return link
				}
				return hidden
			})
			c.lines[i] = l
		}
		if t := strings.TrimSpace(l); t == "" || t[0] == '#' {
			continue
		}
		if i > x && i < y && x >= 0 {
			c.lines[i] = "  - " + hidden
			continue
		}
		if m := secretKey.FindStringSubmatch(l); m != nil && !strings.HasPrefix(m[2], "#") {
			l = m[1] + hidden
		}
		l = secretFlow.ReplaceAllString(l, "${1}"+hidden)
		c.lines[i] = l
	}
	return c.String()
}

func (a *App) apiConfig(r *http.Request) (any, error) {
	text := a.paths.configText()
	if text == "" {
		return nil, fail(http.StatusConflict, "no_config", "还没有 config.yaml，先导入订阅或运行一次安装")
	}
	masked := parseConf(maskConfig(text))
	if s := r.URL.Query().Get("section"); s != "" {
		x, y := masked.section(s)
		if x < 0 {
			return nil, fail(http.StatusNotFound, "no_section", "config.yaml 里没有顶层的 %s 段", s)
		}
		masked.lines = masked.lines[x:y]
	}
	return map[string]string{"text": strings.Join(masked.lines, "\n")}, nil
}

func (a *App) apiConfigEdit(r *http.Request) (any, error) {
	var in struct {
		Old    string `json:"old"`
		New    string `json:"new"`
		What   string `json:"what"`
		DryRun bool   `json:"dry_run"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	old, repl := strings.ReplaceAll(in.Old, "\r\n", "\n"), strings.ReplaceAll(in.New, "\r\n", "\n")
	if strings.TrimSpace(old) == "" {
		return nil, fail(http.StatusBadRequest, "no_old", "old 写要换掉的原文，要和 config.yaml 里一字不差，而且只出现一次")
	}
	if strings.Contains(old+repl, hidden) {
		return nil, fail(http.StatusBadRequest, "hidden", "「%s」是盖掉的密钥，不能拿来替换；换成不含它的几行", hidden)
	}
	what := strings.TrimSpace(strings.ReplaceAll(in.What, "\n", " "))
	if what == "" {
		return nil, fail(http.StatusBadRequest, "no_what", "what 用一句话写改了什么，用户会在改动记录里看到")
	}
	if q := []rune(what); len(q) > 80 {
		what = string(q[:80])
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	mutate := func(c *confText) error {
		text := strings.Join(c.lines, "\n")
		switch n := strings.Count(text, old); {
		case n == 0:
			return fail(http.StatusConflict, "not_found", "config.yaml 里没有这段原文")
		case n > 1:
			return fail(http.StatusConflict, "not_unique", "这段原文出现了 %d 次，多带几行上下文", n)
		}
		c.lines = strings.Split(strings.Replace(text, old, repl, 1), "\n")
		host, _, _ := strings.Cut(configScalar(c.String(), "external-controller", "127.0.0.1:9097"), ":")
		if host != "127.0.0.1" && host != "localhost" {
			return fail(http.StatusForbidden, "controller_open", "内核接口不能从这里改成对外开放，这一项要用户自己改")
		}
		return nil
	}
	if in.DryRun {
		c := parseConf(a.paths.configText())
		if err := mutate(c); err != nil {
			return nil, err
		}
		if err := s.changer.check(c.String()); err != nil {
			return nil, err
		}
		return map[string]bool{"ok": true, "changed": false}, nil
	}
	changed, err := s.changer.Edit(byFrom(r), what, mutate)
	if err != nil {
		return nil, err
	}
	return map[string]bool{"ok": true, "changed": changed}, nil
}

var ansiRe = regexp.MustCompile("\x1b\\[[0-9;]*[A-Za-z]")
var reportLine = regexp.MustCompile(`^\s*\[(OK|注意|失败|!)\]\s*(.+)$`)

// apiImport 导入订阅 / 节点：交给套件原来的导入脚本（认得各种链接、有备份、失败自动退回），然后热加载
func (a *App) apiImport(r *http.Request) (any, error) {
	var in struct {
		Text    string `json:"text"`
		Replace bool   `json:"replace"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if strings.TrimSpace(in.Text) == "" {
		return nil, fail(http.StatusBadRequest, "no_text", "text 写订阅链接、分享链接或 Clash 节点配置，可以多条")
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	s.changer.mu.Lock()
	defer s.changer.mu.Unlock()
	file := a.paths.join("data", "import-"+randomHex(6)+".txt")
	if err := os.WriteFile(file, []byte(in.Text+"\n"), 0o600); err != nil {
		return nil, err
	}
	defer os.Remove(file)
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Second)
	defer cancel()
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		mode := "-Append"
		if in.Replace {
			mode = "-Replace"
		}
		cmd = exec.CommandContext(ctx, system32(`WindowsPowerShell\v1.0\powershell.exe`), "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
			"[Console]::OutputEncoding=[Text.Encoding]::UTF8; & $env:KIT_IMPORT_SCRIPT -File $env:KIT_IMPORT_FILE "+mode+" -Yes -NoRestart -NoPause; exit $LASTEXITCODE")
	} else {
		cmd = exec.CommandContext(ctx, "/bin/bash", a.paths.join("macos", "scripts", "import.sh"), "--file", file, "--yes", "--no-apply", "--no-pause")
	}
	cmd.Env = append(os.Environ(), "KIT_IMPORT_SCRIPT="+a.paths.join("scripts", "import-subscription.ps1"), "KIT_IMPORT_FILE="+file)
	hideWindow(cmd)
	out, runErr := cmd.CombinedOutput()
	report, last := []string{}, ""
	for _, l := range strings.Split(ansiRe.ReplaceAllString(string(out), ""), "\n") {
		if m := reportLine.FindStringSubmatch(strings.TrimRight(l, "\r ")); m != nil {
			last = hideLinks(m[2])
			if !strings.Contains(last, "NoRestart") && !strings.Contains(last, "no-apply") {
				report = append(report, last)
			}
		}
	}
	if runErr != nil {
		if last == "" {
			last = "导入脚本没有跑完"
		}
		return nil, fail(http.StatusUnprocessableEntity, "import_failed", "没有导入：%s", last)
	}
	if a.kernel.version() != "" {
		if err := s.changer.reload(); err != nil {
			return nil, fail(http.StatusConflict, "reload_failed", "已写进配置，但内核没有加载：%s", hideLinks(err.Error()))
		}
		s.changer.saveApplied()
	}
	s.changer.record(byFrom(r), "导入订阅 / 节点", "", "")
	return map[string]any{"ok": true, "report": report}, nil
}

type connView struct {
	ID      string   `json:"id"`
	Host    string   `json:"host"`
	Service string   `json:"service"`
	App     string   `json:"app,omitempty"`
	Chain   []string `json:"chain"`
	Rule    string   `json:"rule"`
	Up      int64    `json:"up"`
	Down    int64    `json:"down"`

	Category string `json:"category,omitempty"` // 服务所属分类（ai、video…），网页按它上色
}

func (a *App) apiConnections(r *http.Request) (any, error) {
	var k struct {
		Connections []struct {
			kernelConn
			Rule        string `json:"rule"`
			RulePayload string `json:"rulePayload"`
		} `json:"connections"`
	}
	if err := a.kernel.get("/connections", &k); err != nil {
		return nil, err
	}
	want := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("host")))
	out := []connView{}
	for _, c := range k.Connections {
		if h := c.host(); want == "" || strings.Contains(strings.ToLower(h), want) {
			v := connView{ID: c.ID, Host: h, App: appName(c.Metadata.Process, c.Metadata.ProcessPath), Rule: strings.TrimSuffix(c.Rule+","+c.RulePayload, ","), Up: c.Upload, Down: c.Download, Chain: []string{}}
			v.Service, v.Category = serviceLabel(identify(h))
			for i := len(c.Chains) - 1; i >= 0; i-- {
				v.Chain = append(v.Chain, c.Chains[i])
			}
			out = append(out, v)
		}
	}
	total := len(out)
	sort.SliceStable(out, func(i, j int) bool { return out[i].Up+out[i].Down > out[j].Up+out[j].Down })
	if len(out) > 100 {
		out = out[:100]
	}
	return map[string]any{"total": total, "connections": out}, nil
}

func (a *App) apiConnectionsClose(r *http.Request) (any, error) {
	q, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil || len(q["id"]) > 1 || q.Has("id") && strings.TrimSpace(q.Get("id")) == "" {
		return nil, fail(400, "bad_id", "请检查连接 ID")
	}
	id := strings.TrimSpace(q.Get("id"))
	path := "/connections"
	out := map[string]any{"ok": true, "closed": "all"}
	if id != "" {
		if id == "." || id == ".." {
			return nil, fail(400, "bad_id", "请检查连接 ID")
		}
		path += "/" + pathEscape(id)
		out["closed"], out["id"] = "one", id
	}
	if err := a.kernel.call(10*time.Second, "DELETE", path, nil, nil); err != nil {
		return nil, err
	}
	return out, nil
}

// apiLog 内核日志的最后若干行；里面的链接盖掉
func (a *App) apiLog(r *http.Request) (any, error) {
	n := 80
	if q := r.URL.Query().Get("lines"); q != "" {
		var err error
		if n, err = strconv.Atoi(q); err != nil || n < 1 || n > 1000 {
			return nil, fail(http.StatusBadRequest, "bad_lines", "lines 是 1 到 1000 的数")
		}
	}
	files, _ := filepath.Glob(filepath.Join(a.paths.Logs(), "*.out.log"))
	newest, at := "", time.Time{}
	for _, f := range files {
		if st, err := os.Stat(f); err == nil && st.ModTime().After(at) {
			newest, at = f, st.ModTime()
		}
	}
	if r.URL.Query().Get("of") == "helper" {
		newest = filepath.Join(a.paths.Logs(), "helper.log")
	}
	if newest == "" {
		return map[string]any{"file": "", "lines": []string{}}, nil
	}
	tail, err := tailFile(newest, 512<<10)
	if err != nil {
		return nil, fail(http.StatusNotFound, "no_log", "读不到日志")
	}
	grep := strings.ToLower(r.URL.Query().Get("grep"))
	out := []string{}
	for _, l := range strings.Split(strings.TrimSpace(tail), "\n") {
		if grep == "" || strings.Contains(strings.ToLower(l), grep) {
			out = append(out, hideLinks(strings.TrimRight(l, "\r")))
		}
	}
	if len(out) > n {
		out = out[len(out)-n:]
	}
	return map[string]any{"file": filepath.Base(newest), "lines": out}, nil
}

func tailFile(name string, limit int64) (string, error) {
	f, err := os.Open(name)
	if err != nil {
		return "", err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return "", err
	}
	skip := max(st.Size()-limit, 0)
	b := make([]byte, st.Size()-skip)
	n, _ := f.ReadAt(b, skip)
	s := string(b[:n])
	if skip > 0 { // 第一行多半是半截
		_, s, _ = strings.Cut(s, "\n")
	}
	return s, nil
}

// apiAgent：网页「Agent」页要展示的接入方法
func (a *App) apiAgent(*http.Request) (any, error) {
	return map[string]any{"cli": a.paths.CLIExe(), "root": a.paths.Root, "api": Endpoint{Port: a.port}.base(), "token_file": a.paths.TokenFile(),
		"guide": a.paths.join("AGENTS.md"), "windows": runtime.GOOS == "windows"}, nil
}

func (a *App) apiOpenAPI(*http.Request) (any, error) { return openAPI(a.version, a.port), nil }
