package main

import (
	"errors"
	"fmt"
	"net/url"
	"sort"
	"strings"
)

func delayText(d int) string {
	switch {
	case d > 0:
		return fmt.Sprintf("%d ms", d)
	case d == 0:
		return "不通"
	}
	return "没测过"
}

func (c *cli) showSwitch(v switchView) {
	switch {
	case !v.Running:
		c.say("内核没在运行（现在是直连）")
	case v.Exit == nil:
		c.say("内核在运行，但读不出「默认出口」")
	default:
		state := "代理关着，现在是直连。打开后走"
		if v.On {
			state = map[string]string{wayTun: "代理开着（全局接管）", waySystem: "代理开着（系统代理）"}[v.Way] + "，从"
		}
		c.say("%s %s（%s）出去", state, v.Exit.Node, delayText(v.Exit.Delay))
	}
	if v.Running && len(v.Choices) > 0 {
		c.say("可以切到：")
		for _, x := range v.Choices {
			mark := " "
			if x.Now {
				mark = "*"
			}
			c.say("  %s %-5s %s（%d 个节点，%s）", mark, x.Key, x.Label, x.Nodes, delayText(x.Delay))
		}
	}
}

func (c *cli) post(method, path string, body any, after func(switchView)) error {
	var v switchView
	done, err := c.call(method, path, body, &v)
	if done || err != nil {
		return err
	}
	after(v)
	return nil
}

func (c *cli) turnOn([]string) error {
	return c.post("POST", "/api/switch", map[string]bool{"on": true}, func(v switchView) { c.showSwitch(switchView{Running: v.Running, On: v.On, Way: v.Way, Exit: v.Exit}) })
}

func (c *cli) turnOff([]string) error {
	return c.post("POST", "/api/switch", map[string]bool{"on": false}, func(switchView) { c.say("代理已关，现在是直连") })
}

// to：kit to 不带参数列出能去哪；kit to 日本 / JP / auto / 节点名
func (c *cli) to(args []string) error {
	args, force := dropFlag(args, "--force")
	if len(args) == 0 {
		return c.post("GET", "/api/switch", nil, c.showSwitch)
	}
	return c.post("POST", "/api/exit", map[string]any{"to": strings.Join(args, " "), "force": force}, func(v switchView) {
		c.say("已切到 %s（%s）", v.Exit.Node, delayText(v.Exit.Delay))
	})
}

func dropFlag(args []string, name string) (rest []string, had bool) {
	for _, a := range args {
		if a == name {
			had = true
		} else {
			rest = append(rest, a)
		}
	}
	return
}

func (c *cli) where(args []string) error {
	if len(args) == 1 {
		var e explainView
		if done, err := c.call("GET", "/api/explain?host="+url.QueryEscape(args[0]), nil, &e); done || err != nil {
			return err
		}
		c.say("%s（%s）：%s", e.Host, e.Service, strings.Join(e.Chain, " → "))
		if e.Rule != "" {
			c.say("命中规则：%s", e.Rule)
		}
		if e.Note != "" {
			c.say("%s", e.Note)
		}
		return nil
	}
	var r routesView
	if done, err := c.call("GET", "/api/routes", nil, &r); done || err != nil {
		return err
	}
	for _, s := range r.Services {
		tag := ""
		if s.Custom {
			tag = "（单独指定）"
		}
		c.say("  %-12s %s → %s%s", s.Key, s.Label, s.Node, tag)
	}
	for _, s := range r.Sites {
		c.say("  %s → %s", s.Match, s.Target)
	}
	return nil
}

func (c *cli) route(args []string) error {
	args, force := dropFlag(args, "--force")
	if len(args) != 2 {
		return errors.New("用法：kit route <服务|网址|程序> <去哪>，如 kit route chatgpt 日本、kit route example.com direct；去哪写 default 就是恢复按规则走")
	}
	what, to := args[0], args[1]
	if to == "default" {
		to = ""
	}
	path, body := "/api/routes/service", map[string]any{"service": what, "to": to, "force": force}
	if serviceByKey[findService(what)] == nil {
		path, body = "/api/routes/site", map[string]any{"match": what, "to": to, "force": force}
	}
	done, err := c.call("PUT", path, body, nil)
	if done || err != nil {
		return err
	}
	if to == "" {
		c.say("%s 恢复按规则走", what)
	} else {
		c.say("%s 现在走 %s", what, to)
	}
	return nil
}

func (c *cli) test(args []string) error {
	var r struct {
		Tested string
		Delays map[string]int
	}
	if done, err := c.call("POST", "/api/test", map[string]string{"group": strings.Join(args, " ")}, &r); done || err != nil {
		return err
	}
	if len(r.Delays) == 0 {
		return fmt.Errorf("「%s」全都不通", r.Tested)
	}
	for _, n := range byDelay(r.Delays) {
		c.say("  %5d ms  %s", r.Delays[n], n)
	}
	return nil
}

func (c *cli) changes([]string) error {
	var r struct{ Changes []changeRecord }
	if done, err := c.call("GET", "/api/changes", nil, &r); done || err != nil {
		return err
	}
	if len(r.Changes) == 0 {
		c.say("还没改过配置")
	}
	for _, x := range r.Changes {
		tail := x.By
		if x.Undone {
			tail = "已撤销"
		}
		c.say("  %s  %s（%s）", x.At.Format("01-02 15:04"), x.What, tail)
	}
	return nil
}

func (c *cli) undo([]string) error {
	var r struct{ Undone changeRecord }
	if done, err := c.call("POST", "/api/undo", nil, &r); done || err != nil {
		return err
	}
	c.say("已撤销：%s", r.Undone.What)
	return nil
}

func byDelay(m map[string]int) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Slice(out, func(i, j int) bool {
		if m[out[i]] != m[out[j]] {
			return m[out[i]] < m[out[j]]
		}
		return out[i] < out[j]
	})
	return out
}
