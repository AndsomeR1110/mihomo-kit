package main

import (
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// 解析失败时不向外传递 url.Parse 的错误，其中包含原始链接。
func subscriptionURL(raw string) (*url.URL, bool) {
	if raw == "" || strings.IndexFunc(raw, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 || strings.ContainsAny(raw, "\\\"<>") {
		return nil, false
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") {
		return nil, false
	}
	if _, err := url.QueryUnescape(u.RawQuery); err != nil {
		return nil, false
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return nil, false
		}
	}
	return u, true
}

// 成员页来自远端响应头，不能把订阅链接本身当作成员页送回去。
func memberPage(raw, sub string) string {
	u, ok := subscriptionURL(raw)
	if !ok || u.Scheme != "https" || u.User != nil || u.RawQuery != "" || raw == sub {
		return ""
	}
	if src, ok := subscriptionURL(sub); ok {
		if src.Path != "" && src.Path != "/" && (strings.Contains(u.Path, src.Path) || strings.Contains(u.Fragment, src.Path)) {
			return ""
		}
		for _, values := range src.Query() {
			for _, v := range values {
				if v != "" && (strings.Contains(u.Path, v) || strings.Contains(u.Fragment, v) || strings.Contains(u.Host, v)) {
					return ""
				}
			}
		}
	}
	return raw
}

func (a *App) apiSubscriptions(*http.Request) (any, error) {
	ps, err := parseConf(a.paths.configText()).providers()
	if err != nil {
		return nil, err
	}
	live, err := a.kernel.providers()
	if err != nil {
		live = nil
	}
	quota := map[string]QuotaItem{}
	for _, it := range a.quota.View() {
		quota[it.ID] = it
	}
	rows := make([]map[string]any, 0, len(ps))
	for _, p := range ps {
		k, q := live[p.name], quota[p.name]
		if q.Title == "" {
			q.Title = hideLinks(p.name)
		}
		if q.Level == "" {
			q.Level = "unknown"
		}
		host := ""
		if u, ok := subscriptionURL(p.url); ok {
			host = u.Scheme + "://" + u.Host + "/•••"
		}
		rows = append(rows, map[string]any{
			"name": hideLinks(p.name), "title": q.Title, "type": hideLinks(p.kind), "vehicle_type": k.VehicleType,
			"url_host": host, "interval": p.interval, "count": len(k.Proxies), "updated_at": providerTime(k.UpdatedAt),
			"used": q.Used, "total": q.Total, "left": q.Left, "expire": providerTime(q.Expire), "estimated": q.Estimated,
			"page": memberPage(q.Page, p.url), "level": q.Level, "error": q.Error, "at": providerTime(q.At),
		})
	}
	return map[string]any{"kernel_running": err == nil, "subscriptions": rows}, nil
}

// 由余量循环异步拉取，避免在配置锁内访问订阅服务器。改名/换地址时丢弃旧缓存。
func (q *Quota) refresh(name string, discard bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	for id, s := range q.subs {
		if name != "" && name != id {
			continue
		}
		if discard {
			delete(q.subs, id)
		} else {
			s.tried = time.Time{}
		}
	}
	select {
	case q.wake <- struct{}{}:
	default:
	}
}

func (a *App) apiSubscriptionsUpdate(r *http.Request) (any, error) {
	return a.updateProviders(r, "proxies")
}

type subscriptionEdit struct {
	Name     string  `json:"name"`
	NewName  *string `json:"new_name"`
	URL      string  `json:"url"`
	Interval *int    `json:"interval"`
}

func (a *App) apiSubscriptionsEdit(r *http.Request) (any, error) {
	var in subscriptionEdit
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if strings.TrimSpace(in.Name) == "" {
		return nil, fail(400, "no_name", "请填写订阅名称")
	}
	name := in.Name
	if in.NewName != nil && *in.NewName != name {
		name = *in.NewName
		if name == "" || name != strings.TrimSpace(name) || utf8.RuneCountInString(name) > 64 ||
			strings.IndexFunc(name, unicode.IsControl) >= 0 || strings.ContainsAny(name, "'\"\u2028\u2029") || strings.Contains(name, "://") {
			return nil, fail(400, "bad_name", "新名称限 1 到 64 个字符，不能有首尾空白、控制字符、引号或链接")
		}
	}
	if _, ok := subscriptionURL(in.URL); in.URL != "" && !ok {
		return nil, fail(400, "bad_url", "订阅链接须为有效的 http 或 https 地址，不能有空白或控制字符")
	}
	if in.Interval != nil && (*in.Interval < 300 || *in.Interval > 604800) {
		return nil, fail(400, "bad_interval", "更新间隔须为 300 到 604800 秒")
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	urlChanged := false
	changed, err := s.changer.Edit(byFrom(r), "修改订阅 "+in.Name, func(c *confText) error {
		ps, i, err := c.findProvider(in.Name)
		if err != nil {
			return err
		}
		for j, p := range ps {
			if i != j && p.name == name {
				return fail(409, "duplicate_name", "已有同名订阅，请换一个名称")
			}
		}
		urlChanged = in.URL != "" && in.URL != ps[i].url
		return c.editProvider(ps[i], name, in.URL, in.Interval)
	})
	if err != nil {
		return nil, err
	}
	if changed && (urlChanged || name != in.Name) {
		a.quota.refresh(in.Name, true)
	}
	return map[string]any{"ok": true, "changed": changed, "name": hideLinks(name)}, nil
}

func (c *confText) findProvider(name string) ([]confProvider, int, error) {
	ps, err := c.providers()
	if err != nil {
		return nil, 0, err
	}
	for i, p := range ps {
		if p.name == name {
			return ps, i, nil
		}
	}
	return nil, 0, fail(404, "no_provider", "配置中没有这个订阅")
}

func (a *App) apiSubscriptionsDelete(r *http.Request) (any, error) {
	name := r.URL.Query().Get("name")
	if strings.TrimSpace(name) == "" {
		return nil, fail(400, "no_name", "请指定要删除的订阅")
	}
	s := a.switcher
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.changer.Edit(byFrom(r), "删除订阅 "+name, func(c *confText) error {
		ps, i, err := c.findProvider(name)
		if err != nil {
			return err
		}
		return c.deleteProvider(ps, i)
	})
	if err != nil {
		return nil, err
	}
	a.quota.refresh(name, true)
	return map[string]any{"ok": true, "deleted": hideLinks(name)}, nil
}
