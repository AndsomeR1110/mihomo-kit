package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 剩余流量。三个来源拼起来，尽量接近实时：
//  1. 订阅服务器在响应头里报的用量（Subscription-Userinfo）。机场和面板都有，直接问，不等内核半天一次的更新
//  2. node-console 面板另外有个轻接口（响应头 profile-usage-url 告诉我们地址），不用整份拉订阅，可以问得勤一些
//  3. 两次询问之间，加上本机采样到的、经这个订阅的节点用掉的流量，标成「约」
const (
	quotaIdleFull  = 30 * time.Minute // 没人看时，整份订阅多久问一次
	quotaIdleLight = 10 * time.Minute // 没人看时，轻接口多久问一次
	quotaSeenFull  = 5 * time.Minute  // 有人正看着页面
	quotaSeenLight = 30 * time.Second
	subUserAgent   = "mihomo/1.19.32" // 很多机场按客户端名决定给什么格式、报不报用量
)

type QuotaItem struct {
	ID        string    `json:"id"` // 内核里的名字
	Title     string    `json:"title"`
	Used      int64     `json:"used"`
	Total     int64     `json:"total"` // 0 = 不限量或没说
	Left      int64     `json:"left"`
	Expire    time.Time `json:"expire,omitzero"`
	Estimated bool      `json:"estimated"`       // 含本机估算的部分
	At        time.Time `json:"at,omitzero"`     // 服务器上次报数的时间
	Page      string    `json:"page,omitempty"`  // 成员页
	Level     string    `json:"level"`           // ok / low（剩不到 10% 或 3 天内到期）/ out（用完或过期）/ unknown（订阅不报用量）
	Error     string    `json:"error,omitempty"` // 上次没问到的原因
}

type subState struct {
	id, url  string
	title    string
	page     string
	usageURL string
	used     int64
	total    int64
	expire   int64
	at       time.Time // 服务器报数时间
	tried    time.Time
	base     int64 // 报数那一刻，本机已经记到的用量
	known    bool
	err      string
}

type Quota struct {
	app *App

	mu    sync.Mutex
	subs  map[string]*subState
	seen  time.Time // 上次有人看
	wake  chan struct{}
	fetch func(ctx context.Context, url string) (http.Header, error) // 测试时替换
}

func newQuota(a *App) *Quota {
	q := &Quota{app: a, subs: map[string]*subState{}, wake: make(chan struct{}, 1)}
	q.fetch = q.get
	return q
}

// configSubscriptions 从 config.yaml 的 proxy-providers 里找在线订阅：名字 → 地址
func configSubscriptions(text string) map[string]string {
	out := map[string]string{}
	in, name := false, ""
	nameRe := regexp.MustCompile(`^  (["']?)([^\s"':#][^"':]*)(["']?):\s*(\{.*\})?\s*(#.*)?$`)
	urlRe := regexp.MustCompile(`(?:^\s+|[{,]\s*)url:\s*(?:"([^"]+)"|'([^']+)'|([^\s,}#]+))`)
	for _, l := range strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n") {
		if l != "" && l[0] != ' ' && l[0] != '#' {
			in = strings.HasPrefix(l, "proxy-providers:")
			continue
		}
		if !in || strings.HasPrefix(strings.TrimSpace(l), "#") {
			continue
		}
		body := l
		if m := nameRe.FindStringSubmatch(l); m != nil {
			name, body = m[2], m[4]
		} else if !strings.HasPrefix(l, "    ") || strings.HasPrefix(l, "      ") {
			continue // 更深一层的 url 是测速地址
		}
		body = regexp.MustCompile(`health-check:\s*\{[^}]*\}`).ReplaceAllString(body, "")
		if m := urlRe.FindStringSubmatch(body); m != nil && name != "" && out[name] == "" {
			u := m[1] + m[2] + m[3]
			if strings.HasPrefix(u, "http://") || strings.HasPrefix(u, "https://") {
				out[name] = u
			}
		}
	}
	return out
}

func (q *Quota) get(ctx context.Context, u string) (http.Header, error) {
	var hdr http.Header
	err := fmt.Errorf("连不上订阅服务器")
	for _, c := range q.app.updater.clients() {
		// 订阅常见的域名跳转要跟，但不能从 https 掉到 http
		c.CheckRedirect = func(req *http.Request, via []*http.Request) error {
			if len(via) > 5 || (via[0].URL.Scheme == "https" && req.URL.Scheme != "https") {
				return http.ErrUseLastResponse
			}
			return nil
		}
		err = func() error {
			req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
			if err != nil {
				return fmt.Errorf("订阅地址不对")
			}
			req.Header.Set("User-Agent", subUserAgent)
			resp, err := c.Do(req)
			if err != nil {
				return fmt.Errorf("连不上订阅服务器")
			}
			defer resp.Body.Close()
			if resp.StatusCode != 200 && resp.StatusCode != 204 {
				return fmt.Errorf("订阅服务器返回 %d", resp.StatusCode)
			}
			hdr = resp.Header
			_, _ = io.CopyN(io.Discard, resp.Body, 4096) // 只要响应头，正文不用收完
			return nil
		}()
		c.CloseIdleConnections()
		if err == nil {
			return hdr, nil
		}
	}
	return nil, err
}

func parseUserinfo(s string) (used, total, expire int64, ok bool) {
	for _, part := range strings.Split(s, ";") {
		k, v, found := strings.Cut(part, "=")
		if !found {
			continue
		}
		f, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
		if err != nil || f < 0 || f > 1e18 {
			continue
		}
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "upload", "download":
			used += int64(f)
			ok = true
		case "total":
			total = int64(f)
			ok = true
		case "expire":
			expire = int64(f)
		}
	}
	return
}

// sameOriginURL：面板报的轻接口地址只认和订阅同一个站点的 https（或本机测试地址），免得把令牌带到别处
func sameOriginURL(base, ref string) string {
	if ref == "" {
		return ""
	}
	b, err := url.Parse(base)
	if err != nil {
		return ""
	}
	r, err := b.Parse(ref)
	if err != nil || r.Scheme != b.Scheme || r.Host != b.Host {
		return ""
	}
	return r.String()
}

func decodeTitle(s string) string {
	if b, ok := strings.CutPrefix(s, "base64:"); ok {
		if d, err := base64.StdEncoding.DecodeString(b); err == nil {
			s = string(d)
		}
	} else if d, err := url.PathUnescape(s); err == nil {
		s = d
	}
	s = strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return -1
		}
		return r
	}, s)
	if r := []rune(s); len(r) > 60 {
		s = string(r[:60])
	}
	return strings.TrimSpace(s)
}

func (s *subState) absorb(h http.Header, now time.Time, base int64) bool {
	if t := h.Get("Profile-Title"); t != "" {
		s.title = decodeTitle(t)
	}
	if p := h.Get("Profile-Web-Page-Url"); strings.HasPrefix(p, "https://") {
		s.page = p
	}
	if u := sameOriginURL(s.url, h.Get("Profile-Usage-Url")); u != "" {
		s.usageURL = u
	}
	used, total, expire, ok := parseUserinfo(h.Get("Subscription-Userinfo"))
	if !ok {
		return false
	}
	s.used, s.total, s.expire, s.at, s.base, s.known = used, total, expire, now, base, true
	return true
}

func (q *Quota) loop(ctx context.Context) {
	for {
		q.round(ctx)
		select {
		case <-ctx.Done():
			return
		case <-q.wake:
		case <-time.After(15 * time.Second):
		}
	}
}

// round 看看哪些订阅该问了
func (q *Quota) round(ctx context.Context) {
	urls := configSubscriptions(q.app.paths.configText())
	now := time.Now()
	q.mu.Lock()
	for id := range q.subs {
		if urls[id] != q.subs[id].url {
			delete(q.subs, id)
		}
	}
	watching := now.Sub(q.seen) < time.Minute
	var due []*subState
	for id, u := range urls {
		s := q.subs[id]
		if s == nil {
			s = &subState{id: id, url: u}
			q.subs[id] = s
		}
		full, light := quotaIdleFull, quotaIdleLight
		if watching {
			full, light = quotaSeenFull, quotaSeenLight
		}
		every := full
		if s.usageURL != "" {
			every = light
		}
		if now.Sub(s.tried) >= every {
			s.tried = now
			due = append(due, s)
		}
	}
	q.mu.Unlock()
	if len(due) == 0 {
		return
	}
	if q.app.kernel.version() != "" {
		q.fromKernel()
	}
	for _, s := range due {
		q.ask(ctx, s)
	}
}

func (q *Quota) ask(ctx context.Context, s *subState) {
	ctx, cancel := context.WithTimeout(ctx, 40*time.Second)
	defer cancel()
	q.mu.Lock()
	addr, light := s.url, false
	if s.usageURL != "" {
		addr, light = s.usageURL, true
	}
	q.mu.Unlock()
	h, err := q.fetch(ctx, addr)
	base := q.app.collector.usedBySub(s.id)
	q.mu.Lock()
	defer q.mu.Unlock()
	if err != nil {
		s.err = err.Error()
		if light {
			s.usageURL = "" // 轻接口不好使了，下次回到整份订阅
		}
		log.Printf("问剩余流量（%s）：%v", s.id, err)
		return
	}
	s.err = ""
	s.absorb(h, time.Now(), base)
}

// fromKernel：还没自己问到之前，先用内核上次更新订阅时读到的数
func (q *Quota) fromKernel() {
	ps, err := q.app.kernel.providers()
	if err != nil {
		return
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	for id, p := range ps {
		s := q.subs[id]
		if s == nil || s.known || p.Subscription == nil {
			continue
		}
		i := p.Subscription
		s.used, s.total, s.expire, s.at, s.known = i.Upload+i.Download, i.Total, i.Expire, p.UpdatedAt, true
	}
}

func (q *Quota) View() []QuotaItem {
	q.mu.Lock()
	defer q.mu.Unlock()
	now := time.Now()
	if now.Sub(q.seen) > time.Minute {
		select {
		case q.wake <- struct{}{}:
		default:
		}
	}
	q.seen = now
	out := []QuotaItem{}
	for _, s := range q.subs {
		it := QuotaItem{ID: s.id, Title: s.title, Page: s.page, At: s.at, Error: s.err, Level: "unknown"}
		if it.Title == "" {
			it.Title = q.fallbackTitle(s.id)
		}
		if s.known {
			extra := max(q.app.collector.usedBySub(s.id)-s.base, 0)
			it.Used, it.Total, it.Estimated = s.used+extra, s.total, extra > 1<<20
			it.Level = "ok"
			if s.expire > 0 {
				it.Expire = time.Unix(s.expire, 0)
				if left := it.Expire.Sub(now); left <= 0 {
					it.Level = "out"
				} else if left < 72*time.Hour {
					it.Level = "low"
				}
			}
			if s.total > 0 {
				it.Left = max(s.total-it.Used, 0)
				if it.Left == 0 {
					it.Level = "out"
				} else if it.Level == "ok" && it.Left < s.total/10 {
					it.Level = "low"
				}
			}
		}
		out = append(out, it)
	}
	sort.Slice(out, func(i, j int) bool { // 主订阅排第一
		if a, b := out[i].ID == "nodes", out[j].ID == "nodes"; a != b {
			return a
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// fallbackTitle：导入时脚本存过订阅的名字（subscription-meta.json / sub-xxxxxxxx.meta.json）
func (q *Quota) fallbackTitle(id string) string {
	name := id + ".meta.json"
	if id == "nodes" {
		name = "subscription-meta.json"
	}
	b, err := os.ReadFile(filepath.Join(q.app.paths.Private(), name))
	if err == nil {
		if m := regexp.MustCompile(`"title"\s*:\s*"([^"\\]{1,80})"`).FindSubmatch(b); m != nil {
			return string(m[1])
		}
	}
	if id == "nodes" {
		return "主订阅"
	}
	return "订阅 " + strings.TrimPrefix(id, "sub-")
}

func (a *App) apiQuota(*http.Request) (any, error) {
	return map[string]any{"subscriptions": a.quota.View()}, nil
}

// apiQuotaRefresh 马上问一遍（管理员刚加了额度时用）
func (a *App) apiQuotaRefresh(r *http.Request) (any, error) {
	q := a.quota
	q.mu.Lock()
	var list []*subState
	for _, s := range q.subs {
		if time.Since(s.tried) > 5*time.Second { // 连点不会连着打订阅服务器
			s.tried = time.Now()
			list = append(list, s)
		}
	}
	q.mu.Unlock()
	for _, s := range list {
		q.ask(r.Context(), s)
	}
	return a.apiQuota(r)
}
