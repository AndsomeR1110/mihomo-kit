package main

import (
	"errors"
	"net/http"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

func providerTime(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return t.Format(time.RFC3339Nano)
}

type ruleProvider struct {
	Behavior    string    `json:"behavior"`
	VehicleType string    `json:"vehicleType"`
	Format      string    `json:"format"`
	RuleCount   int       `json:"ruleCount"`
	UpdatedAt   time.Time `json:"updatedAt"`
}

func (a *App) apiKernelInfo(*http.Request) (any, error) {
	ver := a.kernel.version()
	var c kernelConfigs
	rules := []map[string]any{}
	if ver == "" {
		text := a.paths.configText()
		c.AllowLAN, _ = strconv.ParseBool(configScalar(text, "allow-lan", "false"))
		c.MixedPort = a.kernel.mixedPort()
		c.Mode = configScalar(text, "mode", "rule")
	} else {
		var err error
		if c, err = a.kernel.configs(); err != nil {
			return nil, err
		}
		var ps struct{ Providers map[string]ruleProvider }
		if err = a.kernel.get("/providers/rules", &ps); err != nil {
			return nil, err
		}
		var names []string
		for name := range ps.Providers {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			p := ps.Providers[name]
			rules = append(rules, map[string]any{"name": hideLinks(name), "behavior": p.Behavior, "vehicle_type": p.VehicleType,
				"format": p.Format, "rule_count": p.RuleCount, "updated_at": providerTime(p.UpdatedAt)})
		}
	}
	return map[string]any{"running": ver != "", "version": ver, "allow_lan": c.AllowLAN, "mixed_port": c.MixedPort,
		"mode": strings.ToLower(c.Mode), "tun": c.Tun.Enable, "rule_providers": rules}, nil
}

// quiet 不走内核预检，因此拒绝可能造成重复键或覆盖复杂值的写法。
var lanKey = regexp.MustCompile(`^(?:allow-lan|"allow-lan"|'allow-lan')[ \t]*:`)

func checkLANConfig(text string) error {
	if text == "" {
		return fail(409, "no_config", "还没有 config.yaml")
	}
	c := parseConf(text)
	seen, started := false, false
	for i, line := range c.lines {
		l := c.content(i)
		if l.raw == "" {
			continue
		}
		if l.raw == "---" && !started {
			continue
		}
		if !started && (l.col != 0 || strings.HasPrefix(l.raw, "{")) || l.col == 0 && l.raw == "---" {
			return l.unsafe()
		}
		started = true
		if !lanKey.MatchString(line) {
			continue
		}
		if seen || !strings.HasPrefix(line, "allow-lan:") {
			return l.unsafe()
		}
		seen = true
		switch strings.ToLower(strings.TrimSpace(strings.TrimPrefix(l.raw, "allow-lan:"))) {
		case "true", "false", "yes", "no", "on", "off":
		default:
			return l.unsafe()
		}
	}
	return nil
}

func (a *App) apiKernelSet(r *http.Request) (any, error) {
	var in struct {
		AllowLAN *bool `json:"allow_lan"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if in.AllowLAN == nil {
		return nil, fail(400, "no_setting", "请指定 allow_lan 为 true 或 false")
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	text := a.paths.configText()
	if err := checkLANConfig(text); err != nil {
		return nil, err
	}
	on := *in.AllowLAN
	patch := func(v bool) error {
		return a.kernel.call(10*time.Second, "PATCH", "/configs", map[string]bool{"allow-lan": v}, nil)
	}
	current, err := a.kernel.configs()
	running := err == nil
	if running {
		if err := patch(on); err != nil {
			return nil, err
		}
	} else if !errors.Is(err, errKernelDown) {
		return nil, err
	}
	saved := false
	err = s.changer.quiet(func(c *confText) {
		if c.String() != text {
			return
		}
		c.setScalar("", "allow-lan", strconv.FormatBool(on))
		saved = true
	})
	if err == nil && !saved {
		err = fail(409, "busy", "配置发生变化，请重试")
	}
	if err != nil {
		if running && patch(current.AllowLAN) != nil {
			return nil, fail(409, "rollback_failed", "配置写入失败，内核也未能恢复，请检查局域网共享状态")
		}
		return nil, err
	}
	return map[string]bool{"ok": true, "allow_lan": on}, nil
}

func (a *App) apiKernelReload(*http.Request) (any, error) {
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.changer
	c.mu.Lock()
	defer c.mu.Unlock()
	ver := a.kernel.version()
	if ver == "" {
		return nil, errKernelDown
	}
	text := a.paths.configText()
	if text == "" {
		return nil, fail(409, "no_config", "还没有 config.yaml")
	}
	if err := c.check(text); err != nil {
		return nil, err
	}
	if text != a.paths.configText() {
		return nil, fail(409, "busy", "检查期间配置发生变化，请重试")
	}
	if err := c.reload(); err != nil {
		return nil, err
	}
	c.saveApplied()
	return map[string]any{"ok": true, "version": ver}, nil
}

func (a *App) apiKernelFlushFakeIP(*http.Request) (any, error) {
	if err := a.kernel.call(10*time.Second, "POST", "/cache/fakeip/flush", nil, nil); err != nil {
		return nil, err
	}
	return map[string]bool{"ok": true}, nil
}

func (a *App) apiRuleProvidersUpdate(r *http.Request) (any, error) {
	return a.updateProviders(r, "rules")
}

// 在批量更新时只解码来源类型，不需要把所有节点也读进内存。
func (a *App) updateProviders(r *http.Request, kind string) (any, error) {
	var in struct {
		Name string `json:"name"`
	}
	if r.ContentLength != 0 {
		if err := readBody(r, &in); err != nil {
			return nil, err
		}
	}
	base := "/providers/" + kind
	names := []string{}
	if in.Name != "" {
		if strings.TrimSpace(in.Name) == "" {
			return nil, fail(400, "bad_name", "名称不能只含空白")
		}
		names = append(names, in.Name)
	} else {
		var list struct {
			Providers map[string]struct {
				VehicleType string `json:"vehicleType"`
			}
		}
		if err := a.kernel.get(base, &list); err != nil {
			return nil, err
		}
		for name, p := range list.Providers {
			if strings.EqualFold(p.VehicleType, "HTTP") {
				names = append(names, name)
			}
		}
		sort.Strings(names)
	}
	updated, failed := []string{}, []map[string]string{}
	for _, name := range names {
		if name == "." || name == ".." || name == "" {
			return nil, fail(400, "bad_name", "请检查来源名称")
		}
		err := a.kernel.call(30*time.Second, "PUT", base+"/"+pathEscape(name), nil, nil)
		if errors.Is(err, errKernelDown) {
			return nil, err
		}
		if err != nil {
			failed = append(failed, map[string]string{"name": hideLinks(name), "error": hideLinks(err.Error())})
		} else {
			updated = append(updated, hideLinks(name))
		}
	}
	if kind == "proxies" {
		a.quota.refresh(in.Name, false)
	}
	return map[string]any{"ok": len(failed) == 0, "updated": updated, "failed": failed}, nil
}
