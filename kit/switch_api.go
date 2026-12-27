package main

import (
	"errors"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"time"
)

func (a *App) apiSwitch(*http.Request) (any, error) { return a.switcher.View(), nil }

func (a *App) apiSwitchSet(r *http.Request) (any, error) {
	var in struct {
		On          *bool  `json:"on"`
		Way         string `json:"way"`
		Mode        string `json:"mode"`
		DNSGuard    *bool  `json:"dns_guard"`
		Tun         *bool  `json:"tun"`
		SystemProxy *bool  `json:"system_proxy"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if in.Way != "" && in.Way != wayTun && in.Way != waySystem {
		return nil, fail(http.StatusBadRequest, "bad_way", "way 可以是 tun（全局接管）或 system（只设系统代理）")
	}
	if in.Mode != "" && in.Mode != "rule" && in.Mode != "global" && in.Mode != "direct" {
		return nil, fail(http.StatusBadRequest, "bad_mode", "mode 可以是 rule、global、direct")
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()

	wasRunning := a.kernel.version() != ""
	origSys, origSysErr := s.sysGet()
	origConfigTun := parseConf(a.paths.configText()).scalarIn("tun", "enable")
	origGuard := s.dnsGuard()
	var origCfg kernelConfigs
	haveOrigCfg := false
	if wasRunning {
		if c, err := a.kernel.configs(); err == nil {
			origCfg, haveOrigCfg = c, true
		}
	}

	// 仅显式开启代理或独立接管（或已开启态切 way）才拉起内核；单独传 mode 且停机时仍返回 kernel_down
	needStart := (in.On != nil && *in.On) ||
		(in.Tun != nil && *in.Tun) ||
		(in.SystemProxy != nil && *in.SystemProxy) ||
		(in.On == nil && in.Way != "" && (origCfg.Tun.Enable || (origSysErr == nil && origSys != "" && origSys == s.proxyAddr())))

	var undo []func() error
	// rollback 逆序执行全部回滚，任一回滚失败都附在返回的错误里
	rollback := func(cause error) error {
		var errs []error
		for i := len(undo) - 1; i >= 0; i-- {
			if e := undo[i](); e != nil {
				errs = append(errs, e)
			}
		}
		return withRollback(cause, errs)
	}

	// 明确要求开启系统代理时先做归属预检：第三方代理正在接管就直接 409，绝不拉起内核（真正写入前仍会二次复核）
	targetWay := in.Way
	if targetWay == "" {
		targetWay = s.way()
	}
	wantSys := (in.SystemProxy != nil && *in.SystemProxy) ||
		(in.On != nil && *in.On && targetWay == waySystem) ||
		(in.On == nil && in.Way == waySystem && origCfg.Tun.Enable)
	if addr := s.proxyAddr(); wantSys && origSysErr == nil && origSys != "" && origSys != addr {
		return nil, fail(http.StatusConflict, "other_proxy", "当前由其他代理接管（%s），未覆盖系统代理设置", origSys)
	}

	if !wasRunning && needStart && in.Tun != nil && !*in.Tun {
		if origConfigTun != "" && origConfigTun != "false" {
			prev := origConfigTun
			undo = append(undo, func() error { return s.keep("tun", "enable", prev) })
		}
		if err := s.keep("tun", "enable", "false"); err != nil {
			return nil, rollback(err)
		}
	}

	if needStart {
		if err := s.ensureKernel(); err != nil {
			return nil, rollback(err)
		}
		if !haveOrigCfg {
			if c, err := a.kernel.configs(); err == nil {
				origCfg, haveOrigCfg = c, true
			}
		}
	}

	pushSettingsUndo := func(prev Settings) {
		undo = append(undo, func() error {
			return a.settings.Update(func(x *Settings) {
				x.Way = prev.Way
				x.SystemProxy = prev.SystemProxy
				x.SystemProxyPaused = prev.SystemProxyPaused
			})
		})
	}
	restoreSysProxy := func(prevSys string, prevErr error) error {
		if prevErr != nil {
			return nil
		}
		cur, err := s.sysGet()
		if err != nil {
			return fmt.Errorf("读不到系统代理，无法恢复（%v）", err)
		}
		if cur == prevSys {
			return nil
		}
		addr := s.proxyAddr()
		if (prevSys == "" && cur == addr) || (prevSys == addr && cur == "") {
			if err := s.sysSet(prevSys); err != nil {
				return fmt.Errorf("系统代理没能恢复（%v）", err)
			}
		}
		return nil
	}
	// restoreKernel 把运行内核的 TUN 与模式退回到 prev
	restoreKernel := func(prev kernelConfigs) error {
		c, e := a.kernel.configs()
		if e != nil {
			return fmt.Errorf("读不到内核设置，无法恢复 TUN / 模式（%v）", e)
		}
		var errs []error
		if c.Tun.Enable != prev.Tun.Enable {
			errs = append(errs, s.setTun(prev.Tun.Enable))
		}
		if prev.Mode != "" && !strings.EqualFold(c.Mode, prev.Mode) {
			errs = append(errs, s.setMode(strings.ToLower(prev.Mode)))
		}
		return errors.Join(errs...)
	}

	if in.Mode != "" {
		if err := s.needKernel(); err != nil {
			return nil, rollback(err)
		}
		prevMode := strings.ToLower(origCfg.Mode)
		origGlobalNow := ""
		if in.Mode == "global" { // 切全局会改 GLOBAL 的选择，先记下原来选的哪个
			if all, err := a.kernel.proxies(); err == nil {
				origGlobalNow = all["GLOBAL"].Now
			}
		}
		if (prevMode != "" && prevMode != in.Mode) || origGlobalNow != "" {
			undo = append(undo, func() error {
				var errs []error
				if prevMode != "" && prevMode != in.Mode {
					if c, err := a.kernel.configs(); err != nil {
						errs = append(errs, fmt.Errorf("读不到内核模式，无法恢复（%v）", err))
					} else if !strings.EqualFold(c.Mode, prevMode) {
						errs = append(errs, s.setMode(prevMode))
					}
				}
				if origGlobalNow != "" {
					if all, err := a.kernel.proxies(); err != nil {
						errs = append(errs, fmt.Errorf("读不到 GLOBAL 分组，无法恢复（%v）", err))
					} else if all["GLOBAL"].Now != origGlobalNow {
						if err := s.choose("GLOBAL", origGlobalNow); err != nil {
							errs = append(errs, fmt.Errorf("GLOBAL 没能恢复成「%s」（%v）", origGlobalNow, err))
						}
					}
				}
				return errors.Join(errs...)
			})
		}
		if err := s.setMode(in.Mode); err != nil {
			return nil, rollback(err)
		}
	}
	if in.DNSGuard != nil {
		origConfText := a.paths.configText()
		wasDNSCfg, wasDNSCfgErr := a.kernel.configs()
		by := byFrom(r)
		// 产生副作用前登记回滚钩子：无论原状态为 on / off 还是 custom 均可完整复原
		undo = append(undo, func() error {
			if a.paths.configText() == origConfText {
				return nil
			}
			if origGuard == "on" || origGuard == "off" {
				return s.setDNSGuard(by, origGuard == "on")
			}
			return s.restoreConfigSnapshot(origConfText, wasDNSCfg, wasDNSCfgErr == nil)
		})
		if err := s.setDNSGuard(by, *in.DNSGuard); err != nil {
			return nil, rollback(err)
		}
	}
	switch {
	case in.On != nil:
		prevSet := a.settings.Get()
		prevSys, prevSysErr := s.sysGet()
		prevCfg, prevCfgErr := a.kernel.configs()
		prevDiskTun := parseConf(a.paths.configText()).scalarIn("tun", "enable")
		undo = append(undo, func() error {
			errs := []error{restoreSysProxy(prevSys, prevSysErr)}
			if prevCfgErr == nil {
				errs = append(errs, restoreKernel(prevCfg))
			} else if prevDiskTun != "" {
				errs = append(errs, s.keep("tun", "enable", prevDiskTun))
			}
			return errors.Join(errs...)
		})
		pushSettingsUndo(prevSet)
		if err := s.turn(*in.On, in.Way); err != nil {
			return nil, rollback(err)
		}
	case in.Way != "":
		// 只换办法：开着就马上换过去，关着就记住下次用
		if v := s.View(); v.Tun || v.SystemProxy {
			prevSet := a.settings.Get()
			prevSys, prevSysErr := s.sysGet()
			prevCfg, prevCfgErr := a.kernel.configs()
			undo = append(undo, func() error {
				errs := []error{restoreSysProxy(prevSys, prevSysErr)}
				if prevCfgErr == nil {
					errs = append(errs, restoreKernel(prevCfg))
				}
				return errors.Join(errs...)
			})
			pushSettingsUndo(prevSet)
			if err := s.turn(true, in.Way); err != nil {
				return nil, rollback(err)
			}
		} else {
			prevSet := a.settings.Get()
			pushSettingsUndo(prevSet)
			if err := a.settings.Update(func(x *Settings) { x.Way = in.Way }); err != nil {
				return nil, rollback(err)
			}
		}
	}
	if in.Tun != nil {
		prevSet := a.settings.Get()
		prevCfg, prevCfgErr := a.kernel.configs()
		prevDiskTun := parseConf(a.paths.configText()).scalarIn("tun", "enable")
		undo = append(undo, func() error {
			var errs []error
			if prevCfgErr == nil {
				if c, e := a.kernel.configs(); e != nil {
					errs = append(errs, fmt.Errorf("读不到内核设置，无法恢复 TUN（%v）", e))
				} else if c.Tun.Enable != prevCfg.Tun.Enable {
					errs = append(errs, s.setTun(prevCfg.Tun.Enable))
				}
			}
			if prevDiskTun != "" && parseConf(a.paths.configText()).scalarIn("tun", "enable") != prevDiskTun {
				errs = append(errs, s.keep("tun", "enable", prevDiskTun))
			}
			return errors.Join(errs...)
		})
		pushSettingsUndo(prevSet)
		if err := s.toggleTun(*in.Tun); err != nil {
			return nil, rollback(err)
		}
	}
	if in.SystemProxy != nil {
		prevSet := a.settings.Get()
		prevSys, prevSysErr := s.sysGet()
		undo = append(undo, func() error { return restoreSysProxy(prevSys, prevSysErr) })
		pushSettingsUndo(prevSet)
		if err := s.toggleSystemProxy(*in.SystemProxy); err != nil {
			return nil, rollback(err)
		}
	}
	return s.View(), nil
}

func (a *App) apiExit(r *http.Request) (any, error) {
	var in struct {
		To    string `json:"to"`
		Force bool   `json:"force"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if in.To == "" {
		return nil, fail(http.StatusBadRequest, "no_to", "to 写去哪：JP、日本、auto、direct，或一个分组 / 节点的名字")
	}
	a.switcher.mu.Lock()
	defer a.switcher.mu.Unlock()
	if err := a.switcher.setExit(byFrom(r), in.To, in.Force); err != nil {
		return nil, err
	}
	return a.switcher.View(), nil
}

type routeRow struct {
	Key      string `json:"key"`
	Label    string `json:"label"`
	Cat      string `json:"category"`
	CatLabel string `json:"category_label"`
	To       string `json:"to"`               // 按钮：exit、US、auto、direct、block、node
	Group    string `json:"group"`            // 规则指向的分组
	Node     string `json:"node"`             // 最后从哪个节点出去
	Region   string `json:"region,omitempty"` // 那个节点在哪
	Delay    int    `json:"delay"`
	Custom   bool   `json:"custom"` // 单独指定过
	Rule     string `json:"rule,omitempty"`
	Unsure   bool   `json:"unsure,omitempty"`
	Bytes    int64  `json:"bytes"` // 最近 7 天用了多少
}

type siteRow struct {
	siteRoute
	To     string `json:"to"`
	Node   string `json:"node"`
	Region string `json:"region,omitempty"`
}

type routesView struct {
	Mode     string       `json:"mode"`
	Exit     string       `json:"exit"`
	Choices  []exitChoice `json:"choices"`
	Services []routeRow   `json:"services"`
	Sites    []siteRow    `json:"sites"`
}

// 没用过也总列出来的：大家最关心的几个
var pinnedServices = []string{"chatgpt", "claude", "gemini", "google", "youtube", "github"}

func (s *Switcher) verdicts(hosts []string) (map[string]verdict, error) {
	key := strings.Join(hosts, ",") + "|" + s.app.paths.configText()
	s.mapMu.Lock()
	defer s.mapMu.Unlock()
	if s.mapKey == key && time.Since(s.mapAt) < time.Minute {
		return s.rules, nil
	}
	v, err := s.explain.Explain(hosts)
	if err == nil {
		s.mapKey, s.rules, s.mapAt = key, v, time.Now()
	}
	return v, err
}

func (a *App) apiRoutes(r *http.Request) (any, error) {
	s := a.switcher
	all, exit, err := s.ready()
	if err != nil {
		return nil, err
	}
	rs := parseConf(a.paths.configText()).routes()
	now := time.Now()
	used := map[string]int64{}
	for _, u := range a.usage.Report(now.AddDate(0, 0, -6), now, "all").Services {
		used[u.Key] = u.Bytes
	}
	show := map[string]bool{}
	for _, k := range pinnedServices {
		show[k] = true
	}
	every := r.URL.Query().Get("all") == "1"
	var hosts []string
	for i := range services {
		k := services[i].Key
		if show[k] = show[k] || every || used[k] > 0 || rs.Services[k] != ""; show[k] {
			hosts = append(hosts, services[i].Suffixes[0])
		}
	}
	vs, err := s.verdicts(hosts)
	if err != nil {
		return nil, err
	}
	sw := s.View()
	out := routesView{Mode: sw.Mode, Exit: exit, Choices: sw.Choices, Services: []routeRow{}, Sites: []siteRow{}}
	for i := range services {
		svc := &services[i]
		if !show[svc.Key] {
			continue
		}
		v := vs[svc.Suffixes[0]]
		row := routeRow{Key: svc.Key, Label: svc.Label, Cat: svc.Cat, CatLabel: categoryByKey[svc.Cat].Label, Group: v.Target, Rule: v.Rule, Unsure: v.Unsure, Bytes: used[svc.Key]}
		now := v.Target
		if g := rs.Services[svc.Key]; g != "" && all[g].isGroup() {
			row.Custom, row.Group, now = true, g, all[g].Now
		}
		row.To = choiceOf(all, exit, now)
		row.Node = chainEnd(all, row.Group)
		row.Region, row.Delay = regionOf(row.Node), all[row.Node].delay()
		out.Services = append(out.Services, row)
	}
	cat := map[string]int{}
	for i := range categories {
		cat[categories[i].Key] = i
	}
	sort.SliceStable(out.Services, func(i, j int) bool {
		x, y := out.Services[i], out.Services[j]
		if cat[x.Cat] != cat[y.Cat] {
			return cat[x.Cat] < cat[y.Cat]
		}
		return x.Bytes > y.Bytes
	})
	for _, x := range rs.Sites {
		n := chainEnd(all, x.Target)
		out.Sites = append(out.Sites, siteRow{x, choiceOf(all, exit, x.Target), n, regionOf(n)})
	}
	return out, nil
}

func (a *App) apiRouteService(r *http.Request) (any, error) {
	var in struct {
		Service string `json:"service"`
		To      string `json:"to"`
		Force   bool   `json:"force"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	a.switcher.mu.Lock()
	defer a.switcher.mu.Unlock()
	if err := a.switcher.setService(byFrom(r), findService(in.Service), in.To, in.Force); err != nil {
		return nil, err
	}
	return a.apiRoutes(r)
}

// findService 认 key，也认名字（ChatGPT、哔哩哔哩）
func findService(name string) string {
	if serviceByKey[name] != nil {
		return name
	}
	for i := range services {
		for _, l := range append(strings.Split(services[i].Label, " / "), services[i].Label, serviceGroupName(services[i].Key)) {
			if strings.EqualFold(l, strings.TrimSpace(name)) {
				return services[i].Key
			}
		}
	}
	return name
}

func (a *App) apiRouteSite(r *http.Request) (any, error) {
	var in struct {
		Match string `json:"match"`
		To    string `json:"to"`
		Force bool   `json:"force"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	a.switcher.mu.Lock()
	defer a.switcher.mu.Unlock()
	if err := a.switcher.setSite(byFrom(r), in.Match, in.To, in.Force); err != nil {
		return nil, err
	}
	return a.apiRoutes(r)
}

type explainView struct {
	Host    string   `json:"host"`
	Service string   `json:"service"`
	Rule    string   `json:"rule"`
	Chain   []string `json:"chain"`
	Region  string   `json:"region,omitempty"`
	Delay   int      `json:"delay"`
	Unsure  bool     `json:"unsure"`
	Note    string   `json:"note,omitempty"`
}

func (a *App) apiExplain(r *http.Request) (any, error) {
	h, err := cleanMatch(r.URL.Query().Get("host"))
	if err != nil || strings.HasPrefix(h, "process:") {
		return nil, fail(http.StatusBadRequest, "bad_host", "host 写成网址，如 example.com")
	}
	h, _, _ = strings.Cut(h, "/")
	all, _, err := a.switcher.ready()
	if err != nil {
		return nil, err
	}
	vs, err := a.switcher.explain.Explain([]string{h})
	if err != nil {
		return nil, err
	}
	v := vs[h]
	out := explainView{Host: h, Rule: v.Rule, Unsure: v.Unsure}
	out.Service, _ = serviceLabel(identify(h))
	start := v.Target
	if c, err := a.kernel.configs(); err == nil {
		switch strings.ToLower(c.Mode) {
		case "global":
			start, out.Rule, out.Note = "GLOBAL", "", "现在是全局模式，规则不起作用"
		case "direct":
			start, out.Rule, out.Note = "DIRECT", "", "现在是直连模式，规则不起作用"
		}
	}
	if start == "" {
		return nil, fail(http.StatusConflict, "no_rule", "没有规则命中")
	}
	out.Chain = chainFrom(all, start)
	n := out.Chain[len(out.Chain)-1]
	out.Region, out.Delay = regionOf(n), all[n].delay()
	if out.Unsure && out.Note == "" {
		out.Note = "前面有按 IP 归属地、按程序写的规则，光看网址算不准，实际可能不同"
	}
	return out, nil
}

type groupView struct {
	Name    string       `json:"name"`
	Type    string       `json:"type"` // select 可以手动选，auto 自动选
	Now     string       `json:"now"`
	Members []memberView `json:"members"`
}

type memberView struct {
	Name   string `json:"name"`
	Region string `json:"region,omitempty"`
	Delay  int    `json:"delay"`
	Group  bool   `json:"group,omitempty"`
}

func (a *App) apiGroups(*http.Request) (any, error) {
	all, err := a.kernel.proxies()
	if err != nil {
		return nil, err
	}
	out := []groupView{}
	for _, n := range all["GLOBAL"].All { // GLOBAL 里的顺序就是配置里的顺序
		p := all[n]
		if !p.isGroup() || p.Hidden {
			continue
		}
		g := groupView{Name: n, Type: "auto", Now: p.Now, Members: []memberView{}}
		if p.Type == "Selector" {
			g.Type = "select"
		}
		for _, m := range p.All {
			q := all[m]
			d := q.delay()
			if q.isGroup() {
				d = all[chainEnd(all, m)].delay()
			}
			g.Members = append(g.Members, memberView{m, regionOf(m), d, q.isGroup()})
		}
		out = append(out, g)
	}
	return map[string]any{"groups": out}, nil
}

func (a *App) apiGroupSelect(r *http.Request) (any, error) {
	var in struct {
		Group string `json:"group"`
		Name  string `json:"name"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	a.switcher.mu.Lock()
	defer a.switcher.mu.Unlock()
	all, err := a.kernel.proxies()
	if err != nil {
		return nil, err
	}
	g := all[in.Group]
	if !g.isGroup() {
		return nil, fail(http.StatusNotFound, "no_group", "没有「%s」这个分组", in.Group)
	}
	if g.Type != "Selector" {
		return nil, fail(http.StatusConflict, "auto_group", "「%s」是自动分组，不能手动选", in.Group)
	}
	if !contains(g.All, in.Name) {
		return nil, fail(http.StatusNotFound, "no_member", "「%s」里没有「%s」", in.Group, in.Name)
	}
	if err := a.switcher.choose(in.Group, in.Name); err != nil {
		return nil, err
	}
	a.switcher.cut(func(c kernelConn) bool { return contains(c.Chains, in.Group) })
	return a.apiGroups(r)
}

func (a *App) apiTest(r *http.Request) (any, error) {
	var in struct {
		Group string `json:"group"`
		Node  string `json:"node"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	all, _, err := a.switcher.ready()
	if err != nil {
		return nil, err
	}
	name := in.Group
	switch {
	case in.Node != "":
		name = in.Node
	case name == "": // 没说测谁：测节点最多的那一组，等于全测一遍
		for n, p := range all {
			if p.isGroup() && n != "GLOBAL" && (name == "" || len(p.All) > len(all[name].All) || (len(p.All) == len(all[name].All) && n < name)) {
				name = n
			}
		}
	}
	if _, ok := all[name]; !ok {
		return nil, fail(http.StatusNotFound, "no_target", "没有「%s」", name)
	}
	got, err := a.switcher.test(all, name)
	if err != nil {
		return nil, err
	}
	return map[string]any{"tested": name, "delays": got}, nil
}

func (a *App) apiChanges(*http.Request) (any, error) {
	return map[string]any{"changes": a.switcher.changer.List()}, nil
}

func (a *App) apiUndo(r *http.Request) (any, error) {
	a.switcher.mu.Lock()
	defer a.switcher.mu.Unlock()
	c, err := a.switcher.changer.Undo(byFrom(r))
	if err != nil {
		return nil, err
	}
	return map[string]any{"undone": c}, nil
}
