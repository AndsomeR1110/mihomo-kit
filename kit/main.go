// mihomo-kit 的本机助手：热更新、流量统计、首页和给 Agent 用的接口。
// 一个程序两种用法：serve 在后台常驻；其余是命令行，都通过本机接口交给后台那个去做。
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime/debug"
	"strings"
	"syscall"
	"time"
)

func main() {
	args, root := takeFlag(os.Args[1:], "--root")
	// Windows 上双击 mihomo-kit.exe，或由登录启动项、安装脚本直接打开
	if exe := filepath.Base(os.Args[0]); len(args) == 0 && strings.EqualFold(exe, "mihomo-kit.exe") {
		args = []string{"serve"}
	}
	if len(args) > 0 && args[0] == "__selftest" {
		fmt.Println("ok " + buildVersion)
		return
	}
	if len(args) > 0 && args[0] == "__sign" {
		if err := signCommand(args[1:]); err != nil {
			die(err)
		}
		return
	}
	p, err := findRoot(root)
	if err != nil {
		die(err)
	}
	if len(args) == 2 && args[0] == "__kernel" { // 换内核的进程，见 kernel_swap.go
		logToFile(p)
		if err := runKernelSwap(p, args[1]); err != nil {
			log.Print(err)
			os.Exit(1)
		}
		return
	}
	if len(args) == 2 && args[0] == "__service" { // 启停内核的系统服务，见 rescue.go
		logToFile(p)
		if err := runService(systemKernel(p), args[1]); err != nil {
			log.Print(err)
			os.Exit(1)
		}
		return
	}
	if len(args) > 0 && (args[0] == "serve" || args[0] == "__apply") {
		logToFile(p)
		if args[0] == "serve" {
			err = serve(p)
		} else {
			err = runApply(p)
		}
		if err != nil {
			log.Print(err)
			os.Exit(1)
		}
		return
	}
	if err := runCLI(p, args); err != nil {
		var ae *apiError
		if errors.As(err, &ae) && hasFlag(args, "--json") {
			b, _ := json.Marshal(map[string]any{"error": ae})
			fmt.Println(string(b))
			os.Exit(1)
		}
		die(err)
	}
}

func die(err error) {
	alert(err.Error()) // 从快捷方式打开时没有命令行窗口，出错得让人看得见
	fmt.Fprintln(os.Stderr, "[失败] "+err.Error())
	os.Exit(1)
}

var testBreak string // 只有自动测试用：编一个「装得上但起不来」的版本，看会不会自动退回

func serve(p Paths) error {
	if testBreak != "" {
		return errors.New(testBreak)
	}
	if err := refuseElevated(); err != nil {
		return err
	}
	if err := ensureData(p); err != nil {
		return err
	}
	if recoverUpdate(p) {
		return restartSelf(p) // 文件刚退回过，用退回后的程序重新启动
	}
	if e, err := findDaemon(p); err == nil {
		log.Printf("已经有一个助手在运行（进程 %d），本次退出", e.PID)
		return nil
	}
	a, err := newApp(p)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return a.run(ctx)
}

// logToFile：后台没有窗口，日志写到 logs/helper.log，超过 1 MB 换一份，只留上一份
func logToFile(p Paths) {
	_ = os.MkdirAll(p.Logs(), 0o755)
	name := filepath.Join(p.Logs(), "helper.log")
	if fi, err := os.Stat(name); err == nil && fi.Size() > 1<<20 {
		_ = os.Rename(name, name+".1")
	}
	f, err := os.OpenFile(name, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	log.SetOutput(f)
	_ = debug.SetCrashOutput(f, debug.CrashOptions{}) // 崩溃的原因也写进日志，不然后台没人看得到
}

// signCommand 只在发布流程里用：kit __sign <包.zip> <版本> <日期> <说明.md> <输出> [推荐的内核版本 摘要清单]；私钥从环境变量 KIT_SIGNING_KEY 读
func signCommand(args []string) error {
	seed, err := parseSeed(os.Getenv("KIT_SIGNING_KEY"))
	if err != nil {
		return err
	}
	if len(args) == 1 && args[0] == "pub" {
		fmt.Println(publicKeyOf(seed))
		return nil
	}
	if len(args) != 5 && len(args) != 7 {
		return errors.New("用法：kit __sign pub | kit __sign <包.zip> <版本> <日期> <说明.md> <输出> [<内核版本> <trusted-assets.sha256>]")
	}
	sum, size, err := hashFile(args[0])
	if err != nil {
		return err
	}
	notes, err := os.ReadFile(args[3])
	if err != nil {
		return err
	}
	m := Manifest{Version: args[1], Date: args[2], Notes: strings.TrimSpace(string(notes)),
		File: filepath.Base(args[0]), Size: size, SHA256: sum}
	if len(args) == 7 {
		pins, err := os.ReadFile(args[6])
		if err != nil {
			return err
		}
		if m.Kernel, err = pinnedKernel(args[5], string(pins)); err != nil {
			return err
		}
	}
	out, err := signManifest(seed, m)
	if err != nil {
		return err
	}
	return os.WriteFile(args[4], append(out, '\n'), 0o644)
}

func takeFlag(args []string, name string) (rest []string, value string) {
	for i := 0; i < len(args); i++ {
		if args[i] == name && i+1 < len(args) {
			value = args[i+1]
			i++
			continue
		}
		rest = append(rest, args[i])
	}
	return
}

func hasFlag(args []string, name string) bool {
	for _, a := range args {
		if a == name {
			return true
		}
	}
	return false
}

// ---------- 命令行 ----------

type cli struct {
	p    Paths
	e    Endpoint
	json bool
	out  io.Writer
}

type command struct {
	usage, help string
	run         func(c *cli, args []string) error
}

func commands() []command {
	return []command{
		{"open", "打开首页（不带任何参数也是这个）；kit open updates 直接到更新中心", (*cli).open},
		{"status", "代理开没开、走哪个节点、有没有新版", (*cli).status},
		{"on", "打开代理", (*cli).turnOn},
		{"off", "关掉代理（直连）", (*cli).turnOff},
		{"to [国家|节点|auto]", "换出口：kit to 日本；不带参数列出能去哪", (*cli).to},
		{"where [网址]", "哪个服务走哪；带网址就查这个网站从哪出去", (*cli).where},
		{"route <服务|网址|程序> <去哪>", "单独指定：kit route chatgpt 日本；写 default 恢复", (*cli).route},
		{"test [分组]", "测延迟", (*cli).test},
		{"changes", "配置改过什么", (*cli).changes},
		{"undo", "撤销最近一次改配置", (*cli).undo},
		{"quota", "订阅还剩多少流量、哪天到期", (*cli).quota},
		{"usage [范围] [--all|--direct]", "流量花在哪：today、yesterday、7d、30d、month、2026-12-01、2026-12-01..2026-12-07", (*cli).usage},
		{"timeline [哪天]", "某天每个小时干了什么", (*cli).timeline},
		{"updates [--check]", "更新中心：套件、内核、面板、规则集各是什么版本；--check 先查一遍新版", (*cli).updates},
		{"update [kernel|panel|rules]", "更新；不写哪一样就是更新套件，--check 只查不更", (*cli).update},
		{"rollback <kit|kernel|panel|rules>", "退回上一版", (*cli).rollback},
		{"autostart on|off", "助手要不要随登录启动", (*cli).autostart},
		{"stop", "停掉助手（不影响上网）", (*cli).stopHelper},
		{"ping", "助手在不在运行（退出码 0 = 在）", (*cli).ping},
		{"uninstall", "停掉助手并取消登录自启（用量记录留着）", (*cli).uninstall},
		{"mcp", "给 Agent 用的 MCP 服务（Claude Code、Codex、Cursor 等自己会启动它）", (*cli).mcp},
		{"api <方法> <路径> [JSON]", "直接调助手的接口", (*cli).api},
	}
}

func usage() string {
	var b strings.Builder
	b.WriteString("用法：kit <命令> [--json]\n\n")
	for _, c := range commands() {
		fmt.Fprintf(&b, "  %-32s %s\n", c.usage, c.help)
	}
	b.WriteString("\n加 --json 输出给程序读的结果。\n")
	return b.String()
}

func runCLI(p Paths, args []string) error {
	c := &cli{p: p, out: os.Stdout}
	var rest []string
	for _, a := range args {
		if a == "--json" {
			c.json = true
		} else {
			rest = append(rest, a)
		}
	}
	if len(rest) == 0 {
		rest = []string{"open"}
	}
	switch rest[0] {
	case "help", "-h", "--help", "/?":
		fmt.Fprint(c.out, usage())
		return nil
	case "version", "--version":
		fmt.Fprintln(c.out, appVersion(p))
		return nil
	}
	for _, cmd := range commands() {
		if name, _, _ := strings.Cut(cmd.usage, " "); name == rest[0] {
			if name != "stop" && name != "ping" && name != "uninstall" && name != "mcp" { // 这几个不该顺手把助手叫起来
				e, err := ensureDaemon(p)
				if err != nil {
					return err
				}
				c.e = e
			}
			return cmd.run(c, rest[1:])
		}
	}
	return fmt.Errorf("没有这个命令：%s\n\n%s", rest[0], usage())
}

// call 调接口并把结果解到 out；--json 时直接原样打印，返回 done = true
func (c *cli) call(method, path string, body, out any) (done bool, err error) {
	raw, err := callDaemon(c.p, c.e, 2*time.Minute, method, path, body)
	if err != nil {
		return false, err
	}
	if c.json {
		_, err = fmt.Fprintln(c.out, strings.TrimSpace(string(raw)))
		return true, err
	}
	if out == nil {
		return false, nil
	}
	return false, json.Unmarshal(raw, out)
}

func (c *cli) say(format string, a ...any) { fmt.Fprintf(c.out, format+"\n", a...) }

// open 打开首页；带上页面名字就直接到那一页，如 kit open updates
func (c *cli) open(args []string) error {
	page := ""
	for _, a := range args {
		if !regexp.MustCompile("^[a-z]{1,20}$").MatchString(a) {
			return fmt.Errorf("没有这个页面：%s", a)
		}
		page = "&go=" + a
	}
	var t struct{ URL string }
	if done, err := c.call("POST", "/api/ticket", nil, &t); done || err != nil {
		return err
	}
	return openBrowser(t.URL + page)
}

func (c *cli) status([]string) error {
	var s statusView
	if done, err := c.call("GET", "/api/status", nil, &s); done || err != nil {
		return err
	}
	c.say("套件 %s", s.Version)
	if !s.Kernel.Running {
		c.say("代理没在运行（现在是直连）")
	} else {
		delay := "没测过延迟"
		if s.Kernel.Delay > 0 {
			delay = fmt.Sprintf("%d ms", s.Kernel.Delay)
		} else if s.Kernel.Delay == 0 {
			delay = "超时"
		}
		c.say("代理运行中：%s（%s，内核 %s）", strings.Join(s.Kernel.Chain, " → "), delay, s.Kernel.Version)
	}
	if u := s.Update; u != nil && u.Available {
		c.say("有新版 %s：kit update", u.Latest)
	}
	return nil
}

func humanBytes(n int64) string {
	f, i := float64(n), 0
	for f >= 1000 && i < 4 {
		f /= 1024
		i++
	}
	unit := []string{"B", "KB", "MB", "GB", "TB"}[i]
	if i == 0 || f >= 100 {
		return fmt.Sprintf("%.0f %s", f, unit)
	}
	return fmt.Sprintf("%.1f %s", f, unit)
}

func (c *cli) quota([]string) error {
	var v struct{ Subscriptions []QuotaItem }
	if done, err := c.call("POST", "/api/quota/refresh", nil, &v); done || err != nil {
		return err
	}
	if len(v.Subscriptions) == 0 {
		c.say("没有在线订阅，看不到剩余流量")
	}
	for _, s := range v.Subscriptions {
		if s.Level == "unknown" {
			c.say("%s：订阅没有报用量 %s", s.Title, s.Error)
			continue
		}
		line := s.Title + "：已用 " + humanBytes(s.Used)
		if s.Total > 0 {
			line += "，共 " + humanBytes(s.Total) + "，还剩 " + humanBytes(s.Left)
		}
		if !s.Expire.IsZero() {
			line += "，" + s.Expire.Format("2006-01-02") + " 到期或重置"
		}
		c.say("%s", line)
	}
	return nil
}

func usageQuery(args []string) string {
	q := url.Values{"range": {"today"}}
	for _, a := range args {
		switch a {
		case "--all":
			q.Set("via", "all")
		case "--direct":
			q.Set("via", "direct")
		default:
			q.Set("range", a)
		}
	}
	return "?" + q.Encode()
}

func (c *cli) usage(args []string) error {
	var r usageReport
	if done, err := c.call("GET", "/api/usage"+usageQuery(args), nil, &r); done || err != nil {
		return err
	}
	c.say("%s 到 %s：走代理 %s，直连 %s", r.From, r.To, humanBytes(r.Proxy), humanBytes(r.Direct))
	for i, s := range r.Services {
		if i == 20 {
			break
		}
		c.say("  %5.1f%%  %9s  %s", s.Share*100, humanBytes(s.Bytes), s.Label)
	}
	return nil
}

func (c *cli) timeline(args []string) error {
	var r struct{ Hours []usageMoment }
	if done, err := c.call("GET", "/api/usage/timeline"+usageQuery(args), nil, &r); done || err != nil {
		return err
	}
	for _, h := range r.Hours {
		var parts []string
		for i, it := range h.Items {
			if i == 4 {
				break
			}
			name := it.Label
			if len(it.Apps) > 0 {
				name += "（" + it.Apps[0] + "）"
			}
			parts = append(parts, name+" "+humanBytes(it.Bytes))
		}
		c.say("%02d 点  %9s  %s", h.Hour, humanBytes(h.Bytes), strings.Join(parts, "，"))
	}
	return nil
}

func (c *cli) updates(args []string) error {
	method, path := "GET", "/api/updates"
	if hasFlag(args, "--check") {
		method, path = "POST", "/api/updates/check"
	}
	var v updatesView
	if done, err := c.call(method, path, nil, &v); done || err != nil {
		return err
	}
	for _, x := range v.Components {
		line := x.Name + "：" + x.Current
		switch {
		case x.State == "switching" || x.State == "downloading" || x.State == "testing" || x.State == "confirming" || x.State == "applying":
			line += "，正在更新"
		case x.Last != nil && x.Last.NeedsRestore:
			line += "，上次没换成功，运行 kit rollback " + x.ID + " 恢复"
		case x.Available:
			line += " → 有新版 " + x.Latest + "（kit update" + map[bool]string{true: "", false: " " + x.ID}[x.ID == compKit] + "）"
		case x.Latest != "":
			line += "，已经是最新"
		}
		if x.Previous != "" {
			line += "，可退回 " + x.Previous
		}
		c.say("%s", line)
		if x.Error != "" {
			c.say("    %s", x.Error)
		}
	}
	return nil
}

func componentArg(args []string) string {
	for _, a := range args {
		if compName[a] != "" {
			return a
		}
	}
	return ""
}

// changeComponent 更新或退回内核、面板、规则集，等到有结果
func (c *cli) changeComponent(action, id string) error {
	find := func(v updatesView) componentView {
		for _, x := range v.Components {
			if x.ID == id {
				return x
			}
		}
		return componentView{}
	}
	quiet := c.json
	c.json = false
	defer func() { c.json = quiet }()
	var v updatesView
	if action == "apply" {
		if _, err := c.call("POST", "/api/updates/check", nil, &v); err != nil {
			return err
		}
		if x := find(v); !x.Available && id != compRules {
			if x.Latest == "" && x.Error != "" {
				return errors.New(x.Error)
			}
			if !quiet {
				c.say("%s 已经是最新：%s", x.Name, x.Current)
			}
			return nil
		}
	}
	begun := time.Now()
	if _, err := c.call("POST", "/api/updates/"+action, map[string]string{"component": id}, &v); err != nil {
		return err
	}
	if id == compKernel && !quiet {
		c.say("开始换内核：先检查配置，切换时断网几秒；系统要是弹出确认框，请点「是」")
	}
	for time.Since(begun) < 20*time.Minute {
		time.Sleep(500 * time.Millisecond)
		if _, err := c.call("GET", "/api/updates", nil, &v); err != nil {
			continue // 助手可能在重启
		}
		x := find(v)
		if x.State != "idle" {
			continue
		}
		if x.Last == nil || x.Last.At.Before(begun) {
			if x.Error != "" {
				return errors.New(x.Error)
			}
			continue
		}
		if quiet {
			_ = json.NewEncoder(c.out).Encode(x.Last)
		}
		if !x.Last.OK {
			return errors.New(x.Last.Error + map[bool]string{true: "。已自动换回原来的", false: ""}[x.Last.RolledBack])
		}
		if !quiet {
			c.say("%s：%s → %s %s", x.Name, x.Last.From, x.Last.To, x.Last.Note)
		}
		return nil
	}
	return errors.New("等了很久还没好，日志在 logs/helper.log")
}

func (c *cli) rollback(args []string) error {
	id := componentArg(args)
	if id == "" {
		return errors.New("用法：kit rollback <kit|kernel|panel|rules>")
	}
	if id != compKit {
		return c.changeComponent("rollback", id)
	}
	begun := time.Now()
	if done, err := c.call("POST", "/api/updates/rollback", map[string]string{"component": id}, nil); done || err != nil {
		return err
	}
	return c.waitKit(begun, false, "退回")
}

func (c *cli) update(args []string) error {
	if id := componentArg(args); id != "" && id != compKit {
		return c.changeComponent("apply", id)
	}
	var v UpdateView
	if hasFlag(args, "--check") || hasFlag(args, "-CheckOnly") {
		if done, err := c.call("POST", "/api/update/check", nil, &v); done || err != nil {
			return err
		}
		if v.Available {
			c.say("有新版 %s（现在是 %s）\n\n%s", v.Latest, v.Current, v.Notes)
		} else {
			c.say("已经是最新版 %s", v.Current)
		}
		return nil
	}
	quiet := c.json
	c.json = false
	if _, err := c.call("POST", "/api/update/check", nil, &v); err != nil {
		return err
	}
	if !v.Available {
		if quiet {
			c.json = true
			_, err := c.call("GET", "/api/update", nil, nil)
			return err
		}
		c.say("已经是最新版 %s", v.Current)
		return nil
	}
	if !quiet {
		c.say("更新 %s → %s，上网不会断", v.Current, v.Latest)
	}
	begun := time.Now()
	if _, err := c.call("POST", "/api/update/apply", nil, nil); err != nil {
		return err
	}
	return c.waitKit(begun, quiet, "更新")
}

// waitKit 等套件自己换好（助手中途会重启）
func (c *cli) waitKit(begun time.Time, quiet bool, what string) error {
	for time.Since(begun) < 20*time.Minute {
		time.Sleep(500 * time.Millisecond)
		if r := readApplyRecord(c.p); r != nil && r.At.After(begun) {
			if quiet {
				b, _ := json.Marshal(r)
				fmt.Fprintln(c.out, string(b))
			}
			if !r.OK {
				return fmt.Errorf("%s没成功，已退回 %s：%s", what, r.From, r.Error)
			}
			if !quiet {
				c.say("已%s到 %s", what, r.To)
				if r.Note != "" {
					c.say("%s", r.Note)
				}
			}
			return nil
		}
		if e, err := findDaemon(c.p); err == nil {
			c.e = e
			var now UpdateView
			if _, err := c.call("GET", "/api/update", nil, &now); err == nil && now.State == "idle" && now.Error != "" {
				return errors.New(now.Error)
			}
		}
	}
	return errors.New("等了很久还没好，日志在 logs/helper.log")
}

func (c *cli) autostart(args []string) error {
	if len(args) != 1 || (args[0] != "on" && args[0] != "off") {
		return errors.New("用法：kit autostart on|off")
	}
	done, err := c.call("PATCH", "/api/settings", map[string]bool{"autostart": args[0] == "on"}, nil)
	if !done && err == nil {
		c.say("%s", map[string]string{"on": "助手会随登录启动", "off": "助手不再随登录启动"}[args[0]])
	}
	return err
}

func (c *cli) stopHelper([]string) error {
	stopDaemon(c.p)
	if c.json {
		fmt.Fprintln(c.out, `{"ok":true}`)
	} else {
		c.say("助手已停，上网不受影响")
	}
	return nil
}

func (c *cli) ping([]string) error {
	e, err := findDaemon(c.p)
	if err != nil {
		return err
	}
	if c.json {
		return json.NewEncoder(c.out).Encode(e)
	}
	c.say("助手 %s 在运行：%s", e.Version, e.base())
	return nil
}

func (c *cli) uninstall([]string) error {
	if cur, e := sysProxyGet(); e == nil && cur != "" && cur == newSwitcher(&App{paths: c.p, kernel: newKernel(c.p)}).proxyAddr() {
		_ = sysProxySet("") // 助手不在就没人看着它了，别留着；换回全局接管，不然内核开着却没有流量走它
		if a, err := newApp(c.p); err == nil {
			_ = a.settings.Update(func(s *Settings) { s.SystemProxy, s.Way = false, "" })
			_ = a.switcher.setTun(true)
		}
	}
	err := setAutostart(c.p, false)
	if err == nil {
		err = openSettings(c.p).Update(func(s *Settings) { s.AutostartSet = true })
	}
	return errors.Join(err, c.stopHelper(nil))
}

func (c *cli) api(args []string) error {
	if len(args) < 2 {
		return errors.New(`用法：kit api <GET|POST|PATCH|PUT|DELETE> </api/…> ['{"…":…}']`)
	}
	c.json = true
	var body any
	if len(args) > 2 {
		if !json.Valid([]byte(args[2])) {
			return errors.New("第三个参数不是合法的 JSON")
		}
		body = json.RawMessage(args[2])
	}
	_, err := c.call(strings.ToUpper(args[0]), args[1], body, nil)
	return err
}
