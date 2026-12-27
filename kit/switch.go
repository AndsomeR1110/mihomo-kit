package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 切换：开 / 关代理、选国家和地区、单独给某个服务或网站指定出口。
// 能用内核接口马上改的就马上改；要改分组和规则的走 Changer（先检查、能撤销）。
type Switcher struct {
	app        *App
	changer    *Changer
	explain    *Explainer
	mu         sync.Mutex // 一次只做一个切换
	sysGet     func() (string, error)
	sysSet     func(string) error
	startSvc   func(Paths) error
	flush      func()
	keepFn     func(section, key, value string) error
	settingsFn func(func(*Settings)) error

	mapMu  sync.Mutex
	mapKey string
	mapAt  time.Time
	rules  map[string]verdict
}

func newSwitcher(a *App) *Switcher {
	return &Switcher{
		app: a, changer: &Changer{paths: a.paths, kernel: a.kernel}, explain: &Explainer{paths: a.paths, kernel: a.kernel},
		sysGet: sysProxyGet, sysSet: sysProxySet, startSvc: startKernel, flush: flushDNS,
	}
}

const (
	wayTun    = "tun"         // 内核接管整台电脑的流量（出厂默认）
	waySystem = "system"      // 只设系统代理：浏览器这类听话的程序才走
	blkGroups = "kit-regions" // 助手生成的国家 / 地区分组
	blkRoutes = "kit-routes"  // 单独指定出口的服务：分组
	blkSets   = "kit-sets"    // 　　　　　　　　　　规则集（有哪些域名）
	blkRules  = "kit-rules"   // 　　　　　　　　　　规则
	blkSites  = "kit-sites"   // 单独指定出口的网站、程序
)

// 测延迟用的地址（测试里换成本机的）
var testURL = "https://www.gstatic.com/generate_204"

var noExit = map[string]bool{"DIRECT": true, "REJECT": true, "REJECT-DROP": true, "PASS": true, "COMPATIBLE": true, "GLOBAL": true, "PASS-RULE": true}

// ---------- 现状 ----------

type switchView struct {
	Running     bool         `json:"running"`
	On          bool         `json:"on"`  // 现在上网走不走代理
	Way         string       `json:"way"` // 打开时用哪种办法：tun / system
	Tun         bool         `json:"tun"`
	SystemProxy bool         `json:"system_proxy"` // 系统代理正指着套件
	OtherProxy  string       `json:"other_proxy,omitempty"`
	CanSystem   bool         `json:"can_system_proxy"`
	Mode        string       `json:"mode,omitempty"`
	DNSGuard    string       `json:"dns_guard,omitempty"` // on / off / custom
	Exit        *exitView    `json:"exit,omitempty"`
	Choices     []exitChoice `json:"choices"`
}

type exitView struct {
	Group  string   `json:"group"`  // 默认出口
	Choice string   `json:"choice"` // 现在选的是哪个按钮：HK、auto、direct、node
	Node   string   `json:"node"`
	Region string   `json:"region,omitempty"`
	Delay  int      `json:"delay"`
	Chain  []string `json:"chain"`
}

type exitChoice struct {
	Key   string `json:"key"` // 地区代码，或 auto
	Label string `json:"label"`
	Nodes int    `json:"nodes"`
	Delay int    `json:"delay"` // 这个地区里最快的，-1 没测过，0 都不通
	Now   bool   `json:"now"`
}

func isNode(p kernelProxy) bool {
	return !p.isGroup() && !noExit[p.Name] && !strings.EqualFold(p.Type, "Compatible") && !strings.EqualFold(p.Type, "Direct") && !strings.EqualFold(p.Type, "Dns") && !strings.HasPrefix(p.Type, "Reject")
}

// 机场常把公告写成假节点（剩余流量、到期、官网），不算数
var noticeNode = regexp.MustCompile(`(?i)剩余|到期|过期|流量[:：]|官网|公告|续费|重置|expire|traffic`)

func regionNodes(all map[string]kernelProxy) map[string][]string {
	out := map[string][]string{}
	for n, p := range all {
		if isNode(p) && !noticeNode.MatchString(n) {
			if c := regionOf(n); c != "" {
				out[c] = append(out[c], n)
			}
		}
	}
	for _, l := range out {
		sort.Strings(l)
	}
	return out
}

func bestDelay(all map[string]kernelProxy, names []string) int {
	best, tested := 0, false
	for _, n := range names {
		if d := all[n].delay(); d >= 0 {
			tested = true
			if d > 0 && (best == 0 || d < best) {
				best = d
			}
		}
	}
	if !tested {
		return -1
	}
	return best
}

// regionGroup：默认出口下面代表某个地区的那一组（出厂的「香港组」，或助手生成的「日本组」）
func regionGroup(all map[string]kernelProxy, exit, code string) string {
	found := ""
	for _, n := range all[exit].All {
		if p := all[n]; p.isGroup() && regionOf(n) == code {
			if n == regionLabel(code)+"组" {
				return n
			}
			if found == "" {
				found = n
			}
		}
	}
	return found
}

func autoGroup(all map[string]kernelProxy, exit string) string {
	for _, n := range all[exit].All {
		if p := all[n]; (p.Type == "URLTest" || p.Type == "Fallback") && regionOf(n) == "" {
			return n
		}
	}
	return ""
}

// choiceOf：分组现在选的是哪个「按钮」
func choiceOf(all map[string]kernelProxy, exit, now string) string {
	switch {
	case now == "DIRECT":
		return "direct"
	case now == "REJECT":
		return "block"
	case now == exit:
		return "exit"
	case all[now].isGroup():
		if now == autoGroup(all, exit) {
			return "auto"
		}
		if c := regionOf(now); c != "" && regionGroup(all, exit, c) == now {
			return c
		}
	}
	return "node"
}

func (s *Switcher) exitGroup(all map[string]kernelProxy) (string, error) {
	g := s.app.kernel.matchGroup()
	if g == "" || !all[g].isGroup() {
		return "", fail(http.StatusConflict, "no_exit_group", "配置最后一条 MATCH 规则没有指向分组，助手不知道该切哪一个")
	}
	if all[g].Type != "Selector" {
		return "", fail(http.StatusConflict, "exit_not_select", "「%s」是自动分组，不能手动选", g)
	}
	return g, nil
}

func (s *Switcher) proxyAddr() string { return "127.0.0.1:" + strconv.Itoa(s.app.kernel.mixedPort()) }

func (s *Switcher) way() string {
	if s.app.settings.Get().Way == waySystem {
		return waySystem
	}
	return wayTun
}

func (s *Switcher) View() switchView {
	k := s.app.kernel
	v := switchView{Way: s.way(), Choices: []exitChoice{}, DNSGuard: s.dnsGuard()}
	cur, err := s.sysGet()
	v.CanSystem = err == nil
	v.SystemProxy = cur != "" && cur == s.proxyAddr()
	if !v.SystemProxy {
		v.OtherProxy = cur
	}
	c, err := k.configs()
	if err != nil {
		return v
	}
	v.Running, v.Tun, v.Mode = true, c.Tun.Enable, strings.ToLower(c.Mode)
	v.On = v.Mode != "direct" && (v.Tun || v.SystemProxy)
	all, err := k.proxies()
	if err != nil {
		return v
	}
	exit, err := s.exitGroup(all)
	if err != nil {
		return v
	}
	start := exit
	if v.Mode == "global" && all["GLOBAL"].Now != "" {
		start = "GLOBAL"
	}
	chain := chainFrom(all, start)
	node := chain[len(chain)-1]
	now := all[exit].Now
	if start == "GLOBAL" && all["GLOBAL"].Now != exit {
		now = all["GLOBAL"].Now
	}
	v.Exit = &exitView{Group: exit, Choice: choiceOf(all, exit, now), Node: node, Region: regionOf(node), Delay: all[node].delay(), Chain: chain}
	if g := autoGroup(all, exit); g != "" {
		v.Choices = append(v.Choices, exitChoice{Key: "auto", Label: "自动选最快", Nodes: len(all[g].All), Delay: all[chainEnd(all, g)].delay(), Now: v.Exit.Choice == "auto"})
	}
	nodes := regionNodes(all)
	for _, r := range regions {
		if l := nodes[r.Code]; len(l) > 0 {
			v.Choices = append(v.Choices, exitChoice{Key: r.Code, Label: r.Label, Nodes: len(l), Delay: bestDelay(all, l), Now: v.Exit.Choice == r.Code || (v.Exit.Choice == "node" && v.Exit.Region == r.Code)})
		}
	}
	return v
}

func chainEnd(all map[string]kernelProxy, name string) string {
	c := chainFrom(all, name)
	return c[len(c)-1]
}

// ---------- 开关 ----------

func (s *Switcher) needKernel() error {
	if s.app.kernel.version() == "" {
		return errKernelDown
	}
	return nil
}

func (s *Switcher) updateSettings(f func(*Settings)) error {
	if s.settingsFn != nil {
		return s.settingsFn(f)
	}
	return s.app.settings.Update(f)
}

// withRollback 把回滚失败的原因附在原错误后面（保留原错误的状态码与 code），绝不静默吞掉
func withRollback(err error, rb []error) error {
	var msgs []string
	for _, e := range rb {
		if e != nil {
			msgs = append(msgs, e.Error())
		}
	}
	if err == nil || len(msgs) == 0 {
		return err
	}
	note := "；回滚未完成：" + strings.Join(msgs, "；")
	var ae *apiError
	if errors.As(err, &ae) {
		return &apiError{ae.Status, ae.Code, ae.Msg + note}
	}
	if errors.Is(err, errKernelDown) {
		return &apiError{http.StatusServiceUnavailable, "kernel_down", "内核没在运行。先启动代理再试" + note}
	}
	return fmt.Errorf("%w%s", err, note)
}

func (s *Switcher) setTun(on bool) error {
	k := s.app.kernel
	c, err := k.configs()
	if err != nil {
		return err
	}
	was := c.Tun.Enable
	if was == on {
		return s.keep("tun", "enable", strconv.FormatBool(on))
	}
	if err := k.call(20*time.Second, "PATCH", "/configs", map[string]any{"tun": map[string]bool{"enable": on}}, nil); err != nil {
		return err
	}
	c, err = k.configs()
	if err != nil {
		return withRollback(err, []error{k.call(20*time.Second, "PATCH", "/configs", map[string]any{"tun": map[string]bool{"enable": was}}, nil)})
	}
	if c.Tun.Enable != on {
		return fail(http.StatusConflict, "tun_failed", "内核没能%s全局接管，多半是没有以系统服务的方式运行", map[bool]string{true: "打开", false: "关掉"}[on])
	}
	s.flush()
	if err := s.keep("tun", "enable", strconv.FormatBool(on)); err != nil {
		rb := k.call(20*time.Second, "PATCH", "/configs", map[string]any{"tun": map[string]bool{"enable": was}}, nil)
		s.flush()
		return withRollback(err, []error{rb})
	}
	return nil
}

func (s *Switcher) keep(section, key, value string) error {
	if s.keepFn != nil {
		return s.keepFn(section, key, value)
	}
	return s.changer.quiet(func(c *confText) { c.setScalar(section, key, value) })
}

func (s *Switcher) setMode(mode string) error {
	k := s.app.kernel
	var prevMode string
	if c, err := k.configs(); err == nil {
		prevMode = strings.ToLower(c.Mode)
	}
	if err := k.call(10*time.Second, "PATCH", "/configs", map[string]string{"mode": mode}, nil); err != nil {
		return err
	}
	// 改 GLOBAL 之前先记下原来选的是哪个，落盘失败时一并恢复
	origGlobalNow, globalChanged := "", false
	if mode == "global" { // 全局模式走的是内核自带的 GLOBAL 分组，让它跟着「默认出口」
		if all, err := k.proxies(); err == nil {
			origGlobalNow = all["GLOBAL"].Now
			if exit, err := s.exitGroup(all); err == nil && origGlobalNow != exit {
				if s.choose("GLOBAL", exit) == nil {
					globalChanged = origGlobalNow != ""
				} else {
					log.Printf("全局模式没能让 GLOBAL 跟上默认出口「%s」", exit)
				}
			}
		}
	}
	if err := s.keep("", "mode", mode); err != nil {
		var rb []error
		if globalChanged {
			rb = append(rb, s.choose("GLOBAL", origGlobalNow))
		}
		if prevMode != "" && prevMode != mode {
			rb = append(rb, k.call(10*time.Second, "PATCH", "/configs", map[string]string{"mode": prevMode}, nil))
		}
		return withRollback(err, rb)
	}
	return nil
}

func (s *Switcher) clearSystemProxyIntent() error {
	st := s.app.settings.Get()
	if !st.SystemProxy && !st.SystemProxyPaused {
		return nil
	}
	return s.updateSettings(func(x *Settings) { x.SystemProxy, x.SystemProxyPaused = false, false })
}

func (s *Switcher) setSystemProxy(on bool) error {
	addr := s.proxyAddr()
	cur, err := s.sysGet()
	if err != nil {
		if !on {
			_ = s.clearSystemProxyIntent()
		}
		return err
	}
	changed := false
	switch {
	case on && cur != "" && cur != addr:
		// 第三方代理正在接管：绝不静默覆盖
		return fail(http.StatusConflict, "other_proxy", "当前由其他代理接管（%s），未覆盖系统代理设置", cur)
	case on && cur != addr:
		err = s.sysSet(addr)
		changed = err == nil
	case !on && cur == addr: // 指着别的代理软件的，不动
		err = s.sysSet("")
		changed = err == nil
	}
	if err != nil {
		return err
	}
	if err := s.updateSettings(func(x *Settings) { x.SystemProxy, x.SystemProxyPaused = on, false }); err != nil {
		if !changed {
			return err
		}
		// 带归属复核的回滚：只有系统代理仍是本次写入的值才写回原值，中途被第三方接管的绝不触碰
		wrote := ""
		if on {
			wrote = addr
		}
		now, rerr := s.sysGet()
		switch {
		case rerr != nil:
			return withRollback(err, []error{fmt.Errorf("读不到系统代理，无法确认归属，未回滚（%v）", rerr)})
		case now == wrote:
			if werr := s.sysSet(cur); werr != nil {
				return withRollback(err, []error{fmt.Errorf("系统代理没能恢复成原来的设置（%v）", werr)})
			}
		}
		return err
	}
	return nil
}

func (s *Switcher) ensureKernel() error {
	if s.app.kernel.version() != "" {
		return nil
	}
	if s.startSvc(s.app.paths) == nil {
		for i := 0; i < 20 && s.app.kernel.version() == ""; i++ {
			time.Sleep(500 * time.Millisecond)
		}
	}
	return s.needKernel()
}

// toggleTun 单独开关 TUN，不影响系统代理状态
func (s *Switcher) toggleTun(on bool) error {
	if !on {
		if s.app.kernel.version() == "" {
			return s.keep("tun", "enable", "false")
		}
		return s.setTun(false)
	}
	if err := s.ensureKernel(); err != nil {
		return err
	}
	prevTun := false
	if c, err := s.app.kernel.configs(); err == nil {
		prevTun = c.Tun.Enable
	}
	prevWay := s.app.settings.Get().Way
	if err := s.setTun(true); err != nil {
		return err
	}
	if err := s.updateSettings(func(x *Settings) { x.Way = wayTun }); err != nil {
		var rb []error
		if !prevTun {
			rb = append(rb, s.setTun(false))
		}
		rb = append(rb, s.app.settings.Update(func(x *Settings) { x.Way = prevWay }))
		return withRollback(err, rb)
	}
	return nil
}

func (s *Switcher) restoreConfigSnapshot(origText string, prevCfg kernelConfigs, hadRunning bool) error {
	if origText == "" || s.app.paths.configText() == origText {
		return nil
	}
	s.changer.mu.Lock()
	err := s.changer.write(origText)
	var reloadErr error
	if err == nil && s.app.kernel.version() != "" {
		if reloadErr = s.changer.reload(); reloadErr != nil {
			reloadErr = fmt.Errorf("原配置已写回，但内核没能重新加载（%v）", reloadErr)
		}
	}
	s.changer.mu.Unlock()
	if err != nil {
		return err
	}
	var errs []error
	if reloadErr != nil {
		errs = append(errs, reloadErr)
	}
	if s.app.paths.configText() != origText {
		errs = append(errs, errors.New("config.yaml 写回后内容与原配置不一致"))
	}
	if hadRunning && s.app.kernel.version() != "" {
		if perr := s.app.kernel.call(20*time.Second, "PATCH", "/configs", map[string]any{
			"tun": map[string]bool{"enable": prevCfg.Tun.Enable, "strict-route": prevCfg.Tun.StrictRoute},
		}, nil); perr != nil {
			errs = append(errs, fmt.Errorf("没能恢复网卡接管的 strict-route（%v）", perr))
		}
		s.flush()
		// 恢复后核对：运行内核的 TUN 与 strict-route 必须回到原样
		if now, cerr := s.app.kernel.configs(); cerr != nil {
			errs = append(errs, fmt.Errorf("恢复后读不到内核设置，无法核对（%v）", cerr))
		} else if now.Tun.Enable != prevCfg.Tun.Enable || now.Tun.StrictRoute != prevCfg.Tun.StrictRoute {
			errs = append(errs, fmt.Errorf("恢复后内核 TUN=%v strict-route=%v，与原来 TUN=%v strict-route=%v 不一致", now.Tun.Enable, now.Tun.StrictRoute, prevCfg.Tun.Enable, prevCfg.Tun.StrictRoute))
		}
	}
	return errors.Join(errs...)
}

// toggleSystemProxy 单独开关系统代理，不影响 TUN 状态
func (s *Switcher) toggleSystemProxy(on bool) error {
	if !on {
		return s.setSystemProxy(false)
	}
	if err := s.ensureKernel(); err != nil {
		return err
	}
	return s.setSystemProxy(true)
}

// turn 开 / 关代理，或换一种接管办法
func (s *Switcher) turn(on bool, way string) error {
	if s.app.kernel.version() == "" {
		if !on {
			if cur, err := s.sysGet(); err == nil && cur != "" && cur == s.proxyAddr() {
				if err := s.setSystemProxy(false); err != nil {
					return err
				}
			} else if err := s.clearSystemProxyIntent(); err != nil {
				return err
			}
			return s.keep("tun", "enable", "false")
		}
		if err := s.ensureKernel(); err != nil {
			return err
		}
	}
	if way != "" {
		if err := s.app.settings.Update(func(x *Settings) { x.Way = way }); err != nil {
			return err
		}
	}
	way = s.way()
	cur, sysErr := s.sysGet()
	ours := sysErr == nil && cur == s.proxyAddr()
	if !on {
		if ours {
			if err := s.setSystemProxy(false); err != nil {
				return err
			}
		} else if err := s.clearSystemProxyIntent(); err != nil {
			return err
		}
		return s.setTun(false)
	}
	if c, err := s.app.kernel.configs(); err == nil && strings.EqualFold(c.Mode, "direct") {
		if err := s.setMode("rule"); err != nil {
			return err
		}
	}
	if way == waySystem {
		if err := s.setSystemProxy(true); err != nil {
			return err
		}
		return s.setTun(false)
	}
	if err := s.setTun(true); err != nil {
		return err
	}
	if ours {
		return s.setSystemProxy(false)
	}
	return nil
}

// loop 看着系统代理：内核停了还指着它就上不了网，先关掉；内核回来再打开
func (s *Switcher) loop(ctx context.Context) {
	down := 0
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(4 * time.Second):
		}
		s.loopStep(&down)
	}
}

func (s *Switcher) loopStep(down *int) {
	if !s.app.settings.Get().SystemProxy {
		*down = 0
		return
	}
	up := s.app.kernel.version() != ""
	if up {
		*down = 0
	} else {
		*down++
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// 拿到锁后重新读取设置，避免并发显式关闭系统代理后仍被旧快照恢复
	set := s.app.settings.Get()
	if !set.SystemProxy {
		*down = 0
		return
	}
	cur, err := s.sysGet()
	addr := s.proxyAddr()
	switch {
	case err != nil:
	case *down >= 2 && cur == addr:
		if s.app.kernel.version() == "" && s.sysSet("") == nil {
			log.Print("内核停了，先关掉系统代理，免得上不了网")
			_ = s.app.settings.Update(func(x *Settings) { x.SystemProxyPaused = true })
		}
	case up && set.SystemProxyPaused && cur == "":
		if s.app.kernel.version() != "" && s.sysSet(addr) == nil {
			log.Print("内核回来了，重新打开系统代理")
			_ = s.app.settings.Update(func(x *Settings) { x.SystemProxyPaused = false })
		}
	case up && !set.SystemProxyPaused && cur != addr:
		// 用户或别的软件自己改掉了，听他们的
		_ = s.app.settings.Update(func(x *Settings) { x.SystemProxy = false })
	}
}

// ---------- 防 DNS 泄露 ----------

func dnsSignature(lines []string) string {
	var out []string
	for _, l := range lines {
		if l = strings.TrimRight(stripComment(l), " \t"); strings.TrimSpace(l) != "" {
			out = append(out, l)
		}
	}
	return strings.Join(out, "\n")
}

func (s *Switcher) dnsScheme(state string) []string {
	c := parseConf(readText(s.app.paths.join("config", "dns", state+".yaml")))
	a, b := c.section("dns")
	if a < 0 {
		return nil
	}
	return c.lines[a:b]
}

func (s *Switcher) dnsGuard() string {
	c := parseConf(s.app.paths.configText())
	a, b := c.section("dns")
	if a < 0 {
		return ""
	}
	sig, strict := dnsSignature(c.lines[a:b]), c.scalarIn("tun", "strict-route") == "true"
	for state, want := range map[string]bool{"on": true, "off": false} {
		if l := s.dnsScheme(state); l != nil && sig == dnsSignature(l) && strict == want {
			return state
		}
	}
	return "custom"
}

func (c *confText) setDNS(scheme []string, on bool) error {
	a, b := c.section("dns")
	if a < 0 {
		return fail(http.StatusConflict, "no_dns", "config.yaml 里没有 dns 段")
	}
	c.lines = append(append(append([]string{}, c.lines[:a]...), scheme...), c.lines[b:]...)
	c.setScalar("tun", "strict-route", strconv.FormatBool(on))
	return nil
}

func (s *Switcher) setDNSGuard(by string, on bool) error {
	state := map[bool]string{true: "on", false: "off"}[on]
	lines := s.dnsScheme(state)
	if lines == nil {
		return fail(http.StatusConflict, "no_scheme", "找不到 config/dns/%s.yaml", state)
	}
	was, runErr := s.app.kernel.configs()
	changed, err := s.changer.Edit(by, map[bool]string{true: "打开防 DNS 泄露", false: "关闭防 DNS 泄露"}[on], func(c *confText) error {
		return c.setDNS(lines, on)
	})
	if err != nil || !changed || runErr != nil {
		return err
	}
	// 热加载不会重建 TUN，strict-route 要单独告诉内核；建不起来就全部退回，不能留下一个断网的状态
	strict := func(x bool) error {
		return s.app.kernel.call(20*time.Second, "PATCH", "/configs", map[string]any{"tun": map[string]bool{"enable": was.Tun.Enable, "strict-route": x}}, nil)
	}
	err = strict(on)
	if now, e := s.app.kernel.configs(); err != nil || e != nil || now.Tun.Enable != was.Tun.Enable {
		_, undo := s.changer.Undo(by)
		if e := strict(was.Tun.StrictRoute); undo == nil {
			undo = e
		}
		if undo != nil {
			log.Printf("退回 DNS 设置：%v", undo)
		}
		return fail(http.StatusConflict, "tun_failed", "这台电脑的网卡接管换不到「%s」的设置，已退回原样", map[bool]string{true: "防 DNS 泄露", false: "出厂"}[on])
	}
	s.flush()
	return nil
}

// ---------- 选国家 / 节点 ----------

func (s *Switcher) choose(group, name string) error {
	return s.app.kernel.call(10*time.Second, "PUT", "/proxies/"+pathEscape(group), map[string]string{"name": name}, nil)
}

// test 给一组（或一个节点）测延迟，返回 节点 → ms（不通的不在里面）
func (s *Switcher) test(all map[string]kernelProxy, name string) (map[string]int, error) {
	q := "/delay?timeout=5000&url=" + url.QueryEscape(testURL)
	if all[name].isGroup() {
		out := map[string]int{}
		err := s.app.kernel.call(25*time.Second, "GET", "/group/"+pathEscape(name)+q, nil, &out)
		if e, ok := err.(*kernelError); ok && e.Code == http.StatusGatewayTimeout {
			return map[string]int{}, nil // 整组都不通
		}
		for n, d := range out { // 在结果里就是通的；不到 1 毫秒会写成 0
			out[n] = max(d, 1)
		}
		return out, err
	}
	var one struct{ Delay int }
	path := "/proxies/" + pathEscape(name) + q
	if src := all[name].Provider; src != "" { // 订阅里的节点，内核只认经来源去测
		path = "/providers/proxies/" + pathEscape(src) + "/" + pathEscape(name) + strings.Replace(q, "/delay", "/healthcheck", 1)
	}
	err := s.app.kernel.call(12*time.Second, "GET", path, nil, &one)
	if _, ok := err.(*kernelError); ok {
		return map[string]int{}, nil
	}
	return map[string]int{name: max(one.Delay, 1)}, err
}

// ensureRegions：订阅里有、但还没有分组的国家，一次补齐（之后再切就不用改配置了）
func (s *Switcher) ensureRegions(by string, all map[string]kernelProxy, exit string) (map[string]kernelProxy, error) {
	var add []string
	nodes := regionNodes(all)
	for _, r := range regions {
		if len(nodes[r.Code]) > 0 && regionGroup(all, exit, r.Code) == "" {
			add = append(add, r.Code)
		}
	}
	if len(add) == 0 {
		return all, nil
	}
	var names []string
	_, err := s.changer.Edit(by, "加上国家 / 地区分组："+strings.Join(mapStr(add, regionLabel), "、"), func(c *confText) error {
		names = names[:0]
		taken := map[string]bool{}
		for n := range all {
			taken[n] = true
		}
		have := c.managedRegions()
		for _, code := range add {
			n := regionLabel(code) + "组"
			if taken[n] && have[code] == "" {
				n = regionLabel(code) + "自动组"
			}
			have[code] = n
			names = append(names, n)
		}
		if err := c.putRegions(have, exit); err != nil {
			return err
		}
		if err := c.addToGroup(exit, names); err != nil {
			return err
		}
		return c.putRoutes(c.routes(), exit)
	})
	if err != nil {
		return nil, err
	}
	return s.waitGroups(names)
}

func mapStr(in []string, f func(string) string) []string {
	out := make([]string, len(in))
	for i, x := range in {
		out[i] = f(x)
	}
	return out
}

func (s *Switcher) waitGroups(names []string) (map[string]kernelProxy, error) {
	for i := 0; ; i++ {
		all, err := s.app.kernel.proxies()
		if err != nil {
			return nil, err
		}
		ok := true
		for _, n := range names {
			ok = ok && all[n].isGroup()
		}
		if ok {
			return all, nil
		}
		if i > 40 {
			return nil, fail(http.StatusConflict, "reload_slow", "配置写好了，但内核还没换上新分组，请过一会儿再试")
		}
		time.Sleep(150 * time.Millisecond)
	}
}

// resolve 把「去哪」翻译成分组里的一项：地区代码、auto、direct、exit、或分组 / 节点的名字
func (s *Switcher) resolve(by, want string, all map[string]kernelProxy, exit string) (string, map[string]kernelProxy, error) {
	switch strings.ToLower(want) {
	case "direct":
		return "DIRECT", all, nil
	case "block":
		return "REJECT", all, nil
	case "exit":
		return exit, all, nil
	case "auto":
		if g := autoGroup(all, exit); g != "" {
			return g, all, nil
		}
		return "", all, fail(http.StatusConflict, "no_auto", "配置里没有自动测速的分组")
	}
	code := strings.ToUpper(want)
	if regionLabel(code) == "" {
		code = ""
		if _, isName := all[want]; !isName {
			for _, r := range regions {
				if r.Label == strings.TrimSuffix(want, "组") {
					code = r.Code
				}
			}
		}
	}
	if code != "" {
		if len(regionNodes(all)[code]) == 0 && regionGroup(all, exit, code) == "" {
			return "", all, fail(http.StatusNotFound, "no_region", "现在的订阅里没有%s的节点", regionLabel(code))
		}
		if regionGroup(all, exit, code) == "" {
			var err error
			if all, err = s.ensureRegions(by, all, exit); err != nil {
				return "", all, err
			}
		}
		return regionGroup(all, exit, code), all, nil
	}
	if _, ok := all[want]; ok {
		return want, all, nil
	}
	return "", all, fail(http.StatusNotFound, "no_target", "没有叫「%s」的地区、分组或节点", want)
}

// wake 确认一组里有能用的节点：手选组现在选的那个不通，就换成最快的
func (s *Switcher) wake(all map[string]kernelProxy, g string, force bool) (map[string]int, error) {
	if !all[g].isGroup() || g == "GLOBAL" {
		return nil, nil
	}
	got, err := s.test(all, g)
	if err != nil {
		return nil, err
	}
	if len(got) == 0 {
		if force {
			return got, nil
		}
		return nil, fail(http.StatusConflict, "region_down", "「%s」的节点现在都连不上，没有切过去", strings.TrimSuffix(g, "组"))
	}
	if p := all[g]; p.Type == "Selector" && got[p.Now] == 0 {
		best := ""
		for n, d := range got {
			if d > 0 && (best == "" || d < got[best] || (d == got[best] && n < best)) {
				best = n
			}
		}
		if best != "" {
			if err := s.choose(g, best); err != nil {
				return nil, err
			}
			log.Printf("「%s」原来选的 %s 不通，换成最快的 %s", g, p.Now, best)
		}
	}
	return got, nil
}

// setExit 换默认出口
func (s *Switcher) setExit(by, want string, force bool) error {
	if err := s.needKernel(); err != nil {
		return err
	}
	all, err := s.app.kernel.proxies()
	if err != nil {
		return err
	}
	exit, err := s.exitGroup(all)
	if err != nil {
		return err
	}
	target, all, err := s.resolve(by, want, all, exit)
	if err != nil {
		return err
	}
	if target == exit || target == "GLOBAL" || target == "REJECT" {
		return fail(http.StatusBadRequest, "bad_target", "默认出口不能设成它")
	}
	if !contains(all[exit].All, target) {
		// 具体节点：经「全部节点」这样的分组去选
		via := ""
		for _, g := range all[exit].All {
			if p := all[g]; p.Type == "Selector" && contains(p.All, target) && (via == "" || len(p.All) > len(all[via].All)) {
				via = g
			}
		}
		if via == "" {
			return fail(http.StatusConflict, "unreachable", "「%s」下面选不到「%s」", exit, target)
		}
		if got, err := s.test(all, target); err != nil {
			return err
		} else if len(got) == 0 && !force {
			return fail(http.StatusConflict, "region_down", "「%s」现在连不上，没有切过去", target)
		}
		if err := s.choose(via, target); err != nil {
			return err
		}
		target = via
	} else if target != "DIRECT" {
		if _, err := s.wake(all, target, force); err != nil {
			return err
		}
	}
	if err := s.choose(exit, target); err != nil {
		return err
	}
	if c, err := s.app.kernel.configs(); err == nil && strings.EqualFold(c.Mode, "global") {
		_ = s.choose("GLOBAL", exit)
	}
	s.cut(func(c kernelConn) bool { return contains(c.Chains, exit) || contains(c.Chains, "GLOBAL") })
	return nil
}

func contains(l []string, x string) bool {
	for _, y := range l {
		if x == y {
			return true
		}
	}
	return false
}

// cut 断开还挂在旧出口上的连接，程序会自己重连到新出口，不然浏览器要过很久才换过去
func (s *Switcher) cut(match func(kernelConn) bool) {
	var k kernelConns
	if s.app.kernel.get("/connections", &k) != nil {
		return
	}
	for _, c := range k.Connections {
		if match(c) {
			_ = s.app.kernel.call(2*time.Second, "DELETE", "/connections/"+pathEscape(c.ID), nil, nil)
		}
	}
}

// ---------- 单独指定出口 ----------

type siteRoute struct {
	Match  string `json:"match"`  // example.com、1.2.3.0/24、或 process:foo.exe
	Target string `json:"target"` // 分组名
}

type routeSet struct {
	Services map[string]string // 服务 → 它的分组名
	Sites    []siteRoute
}

// managedRegions：助手生成过的地区分组 代码 → 组名
func (c *confText) managedRegions() map[string]string {
	out := map[string]string{}
	a, b, ok := c.block(blkGroups)
	if !ok {
		return out
	}
	for _, l := range c.lines[a:b] {
		if m := nameField.FindStringSubmatch(l); m != nil && strings.HasPrefix(strings.TrimSpace(l), "- ") {
			n := unquoteYAML(m[1])
			if code := regionOf(n); code != "" {
				out[code] = n
			}
		}
	}
	return out
}

func (c *confText) putRegions(have map[string]string, exit string) error {
	var body []string
	guards, fresh := c.guards(), c.guardFor(exit)
	for _, r := range regions {
		if n := have[r.Code]; n != "" {
			body = append(body, "- name: "+quoteYAML(n), "  type: url-test", "  include-all: true",
				// 公告假节点用「不含」写在 filter 里：exclude-filter 留给导入脚本防绕圈用
				"  filter: '^(?!.*(?:"+strings.TrimPrefix(noticeNode.String(), "(?i)")+")).*(?:"+strings.ReplaceAll(r.regionPattern(), "'", "''")+")'",
				"  url: "+testURL, "  interval: 300", "  tolerance: 80", "  lazy: true", "  empty-fallback: REJECT")
			if g := guards[n]; g != "" {
				body = append(body, "  "+g)
			} else if c.group(n) == nil && fresh != "" {
				body = append(body, "  "+fresh)
			}
		}
	}
	return c.putItems("proxy-groups", "rules", blkGroups, "助手按订阅里有的国家 / 地区生成，自动用最快的节点", body, true)
}

func serviceGroupName(key string) string {
	n, _, _ := strings.Cut(serviceByKey[key].Label, " / ")
	if i := strings.Index(n, " ("); i > 0 {
		n = n[:i]
	}
	return n
}

// routes 从配置里读回「哪个服务单独走哪」
func (c *confText) routes() routeSet {
	rs := routeSet{Services: map[string]string{}}
	if a, b, ok := c.block(blkRules); ok {
		for i := a; i < b; i++ {
			r := c.ruleAt(i)
			if m := kitSet.FindStringSubmatch(r); m != nil && serviceByKey[m[1]] != nil {
				rs.Services[m[1]] = ruleTarget(r)
			}
		}
	}
	if a, b, ok := c.block(blkSites); ok {
		for i := a; i < b; i++ {
			p := strings.Split(c.ruleAt(i), ",")
			if len(p) < 3 {
				continue
			}
			m := p[1]
			if p[0] == "PROCESS-NAME" {
				m = "process:" + m
			}
			rs.Sites = append(rs.Sites, siteRoute{m, p[2]})
		}
	}
	return rs
}

// inside：别的服务里，域名落在这个服务域名下面的（gemini.google.com 在 google.com 下面），要排除掉
func inside(key string) []string {
	var out []string
	for _, h := range serviceHits {
		if h.key == key {
			continue
		}
		for _, x := range serviceByKey[key].Suffixes {
			if strings.HasSuffix(h.suffix, "."+x) {
				out = append(out, h.suffix)
				break
			}
		}
	}
	sort.Strings(out)
	return out
}

// putRoutes 整段重新生成三处：规则集（服务有哪些域名）、分组（可以选去哪）、规则
func (c *confText) putRoutes(rs routeSet, exit string) error {
	g := c.group(exit)
	if g == nil {
		return fail(http.StatusConflict, "no_exit_group", "config.yaml 里没有「%s」这个分组", exit)
	}
	var sets, groups, rules, sites []string
	guards := c.guards()
	targets := append([]string{exit}, g.Proxies...)
	for i := range targets {
		targets[i] = quoteYAML(targets[i])
	}
	addSet := func(name string, suffixes []string) {
		sets = append(sets, name+":", "  type: inline", "  behavior: domain", "  payload:")
		for _, x := range suffixes {
			sets = append(sets, `    - "+.`+x+`"`)
		}
	}
	for i := range services {
		key := services[i].Key
		name := rs.Services[key]
		if name == "" {
			continue
		}
		addSet("kit-"+key, services[i].Suffixes)
		rule := "RULE-SET,kit-" + key + "," + name
		if out := inside(key); len(out) > 0 {
			addSet("kit-"+key+"-not", out)
			rule = "AND,((RULE-SET,kit-" + key + "),(NOT,((RULE-SET,kit-" + key + "-not))))," + name
		}
		rules = append(rules, rule)
		groups = append(groups, "- name: "+quoteYAML(name), "  type: select", "  include-all: true", "  proxies: ["+strings.Join(targets, ", ")+"]")
		if g := guards[name]; g != "" {
			groups = append(groups, "  "+g)
		}
	}
	for _, x := range rs.Sites {
		switch p, isProc := strings.CutPrefix(x.Match, "process:"); {
		case isProc:
			sites = append(sites, "PROCESS-NAME,"+p+","+x.Target)
		case strings.Contains(x.Match, "/"):
			sites = append(sites, "IP-CIDR,"+x.Match+","+x.Target+",no-resolve")
		default:
			sites = append(sites, "DOMAIN-SUFFIX,"+x.Match+","+x.Target)
		}
	}
	const note = "助手按「哪个服务走哪」生成，在助手页面里改；手改会被覆盖"
	if err := c.putItems("proxy-groups", "rules", blkRoutes, note, groups, true); err != nil {
		return err
	}
	if err := c.putItems("rule-providers", "rules", blkSets, note, sets, false); err != nil {
		return err
	}
	if err := c.putRules(blkRules, note, rules, false); err != nil {
		return err
	}
	return c.putRules(blkSites, "助手按「指定网站走哪」生成，在助手页面里改；手改会被覆盖", sites, true)
}

// setService 让某个服务单独走 want；want 为空 = 恢复跟着规则走
func (s *Switcher) setService(by, key, want string, force bool) error {
	if serviceByKey[key] == nil {
		return fail(http.StatusNotFound, "no_service", "不认识服务「%s」", key)
	}
	all, exit, err := s.ready()
	if err != nil {
		return err
	}
	label := serviceGroupName(key)
	if want == "" || want == "default" {
		_, err := s.changer.Edit(by, label+" 恢复跟着规则走", func(c *confText) error {
			rs := c.routes()
			delete(rs.Services, key)
			return c.putRoutes(rs, exit)
		})
		if err == nil {
			s.cut(func(c kernelConn) bool { return identify(c.host()) == key })
		}
		return err
	}
	target, all, err := s.resolve(by, want, all, exit)
	if err != nil {
		return err
	}
	if target != "DIRECT" && target != "REJECT" && target != exit {
		if _, err := s.wake(all, target, force); err != nil {
			return err
		}
	}
	name := parseConf(s.app.paths.configText()).routes().Services[key]
	if name == "" {
		name = label
		if _, taken := all[name]; taken {
			name += "·单独"
		}
		_, err = s.changer.Edit(by, label+" 单独走 "+target, func(c *confText) error {
			rs := c.routes()
			rs.Services[key] = name
			return c.putRoutes(rs, exit)
		})
		if err != nil {
			return err
		}
		if all, err = s.waitGroups([]string{name}); err != nil {
			return err
		}
	}
	if !contains(all[name].All, target) {
		return fail(http.StatusConflict, "unreachable", "「%s」下面选不到「%s」", name, target)
	}
	if err := s.choose(name, target); err != nil {
		return err
	}
	s.cut(func(c kernelConn) bool { return identify(c.host()) == key })
	return nil
}

func (s *Switcher) ready() (map[string]kernelProxy, string, error) {
	if err := s.needKernel(); err != nil {
		return nil, "", err
	}
	all, err := s.app.kernel.proxies()
	if err != nil {
		return nil, "", err
	}
	exit, err := s.exitGroup(all)
	return all, exit, err
}

var domainRe = regexp.MustCompile(`^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$`)
var processRe = regexp.MustCompile(`^[^\\/:*?"<>|,#'\x00-\x1f]{1,80}$`)

// cleanMatch 把用户随手粘的网址、域名、IP、程序名整理成规则能用的写法
func cleanMatch(in string) (string, error) {
	x := strings.TrimSpace(in)
	for _, p := range []string{"process:", "程序:", "程序："} {
		if v, ok := strings.CutPrefix(x, p); ok {
			if v = strings.TrimSpace(v); processRe.MatchString(v) {
				return "process:" + v, nil
			}
			return "", fail(http.StatusBadRequest, "bad_process", "程序名写成 chrome.exe 这样，不带路径")
		}
	}
	if strings.HasSuffix(strings.ToLower(x), ".exe") && processRe.MatchString(x) {
		return "process:" + x, nil
	}
	x = strings.ToLower(x)
	if p, err := netip.ParsePrefix(x); err == nil {
		return p.Masked().String(), nil
	}
	if a, err := netip.ParseAddr(x); err == nil {
		return netip.PrefixFrom(a, a.BitLen()).String(), nil
	}
	if _, rest, ok := strings.Cut(x, "://"); ok {
		x = rest
	}
	x, _, _ = strings.Cut(x, "/")
	if h, _, err := net.SplitHostPort(x); err == nil {
		x = h
	}
	x = strings.Trim(strings.TrimPrefix(strings.TrimPrefix(x, "+."), "*."), ".")
	x = strings.TrimPrefix(x, "www.")
	if !domainRe.MatchString(x) {
		return "", fail(http.StatusBadRequest, "bad_match", "写成网址（example.com）、IP 段（1.2.3.0/24）或程序名（chrome.exe）")
	}
	return x, nil
}

func (s *Switcher) setSite(by, match, want string, force bool) error {
	m, err := cleanMatch(match)
	if err != nil {
		return err
	}
	all, exit, err := s.ready()
	if err != nil {
		return err
	}
	target := ""
	if want != "" && want != "default" {
		if target, all, err = s.resolve(by, want, all, exit); err != nil {
			return err
		}
		if target != "DIRECT" && target != "REJECT" && !all[target].isGroup() {
			return fail(http.StatusBadRequest, "need_group", "单个网站只能指定到国家 / 地区或分组，不能指定到一个节点")
		}
		if strings.ContainsAny(target, ",") {
			return fail(http.StatusBadRequest, "bad_group", "分组名里有逗号，规则里写不了")
		}
		if target != "DIRECT" && target != "REJECT" && target != exit {
			if _, err := s.wake(all, target, force); err != nil {
				return err
			}
		}
	}
	what := m + " 走 " + target
	if target == "" {
		what = m + " 不再单独指定"
	}
	changed, err := s.changer.Edit(by, what, func(c *confText) error {
		rs := c.routes()
		var keep []siteRoute
		for _, x := range rs.Sites {
			if x.Match != m {
				keep = append(keep, x)
			}
		}
		if target != "" { // 越具体的越先命中：a.example.com 排在 example.com 前面
			keep = append([]siteRoute{{m, target}}, keep...)
			sort.SliceStable(keep, func(i, j int) bool { return strings.Count(keep[i].Match, ".") > strings.Count(keep[j].Match, ".") })
		}
		rs.Sites = keep
		return c.putRoutes(rs, exit)
	})
	if err == nil && target == "" && !changed {
		return fail(http.StatusNotFound, "no_site", "没有给 %s 单独指定过", m)
	}
	if err == nil {
		s.cut(func(c kernelConn) bool {
			h := strings.ToLower(c.host())
			return h == m || strings.HasSuffix(h, "."+m) || strings.EqualFold("process:"+c.Metadata.Process, m)
		})
	}
	return err
}
