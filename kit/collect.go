package main

import (
	"context"
	"log"
	"net/http"
	"path"
	"sort"
	"strings"
	"sync"
	"time"
)

// 采样：每秒问一次内核「现在有哪些连接、各用了多少」，和上一次相减，记到用量里。
// 内核停着就 10 秒问一次；没有流量时 2 秒一次。
type Collector struct {
	app *App

	mu     sync.Mutex
	last   map[string][2]int64
	total  [2]int64
	at     time.Time
	primed bool
	rate   [2]int64
	active []liveItem
	conns  int
	bySub  map[string]int64 // 订阅（内核里的 provider 名）→ 本次启动以来经它的节点用掉的字节，估算剩余流量用
}

type liveItem struct {
	Key   string `json:"key"`
	Label string `json:"label"`
	Cat   string `json:"category"`
	App   string `json:"app,omitempty"`
	Site  string `json:"site,omitempty"`
	Node  string `json:"node"`
	Up    int64  `json:"up"`   // 每秒
	Down  int64  `json:"down"` // 每秒
}

type liveView struct {
	Running bool       `json:"running"`
	Up      int64      `json:"up"` // 每秒字节
	Down    int64      `json:"down"`
	Conns   int        `json:"connections"`
	Items   []liveItem `json:"items"`
}

type kernelConns struct {
	DownloadTotal int64        `json:"downloadTotal"`
	UploadTotal   int64        `json:"uploadTotal"`
	Connections   []kernelConn `json:"connections"`
}

type kernelConn struct {
	ID       string `json:"id"`
	Metadata struct {
		Host          string `json:"host"`
		SniffHost     string `json:"sniffHost"`
		DestinationIP string `json:"destinationIP"`
		Process       string `json:"process"`
		ProcessPath   string `json:"processPath"`
	} `json:"metadata"`
	Upload         int64    `json:"upload"`
	Download       int64    `json:"download"`
	Chains         []string `json:"chains"`
	ProviderChains []string `json:"providerChains"`
}

func (c kernelConn) host() string {
	for _, h := range []string{c.Metadata.Host, c.Metadata.SniffHost, c.Metadata.DestinationIP} {
		if h != "" {
			return h
		}
	}
	return ""
}

func (c kernelConn) node() string {
	if len(c.Chains) == 0 {
		return "DIRECT"
	}
	return c.Chains[0]
}

var appNames = map[string]string{
	"chrome": "Chrome", "google chrome": "Chrome", "google chrome helper": "Chrome", "msedge": "Edge", "microsoft edge helper": "Edge", "microsoft edge": "Edge",
	"firefox": "Firefox", "safari": "Safari", "com.apple.webkit.networking": "Safari", "arc": "Arc", "brave": "Brave", "360se": "360 浏览器", "qqbrowser": "QQ 浏览器",
	"code": "VS Code", "code helper": "VS Code", "code helper (plugin)": "VS Code", "cursor": "Cursor", "cursor helper": "Cursor", "cursor helper (plugin)": "Cursor",
	"claude": "Claude", "claude helper": "Claude", "chatgpt": "ChatGPT", "codex": "Codex", "node": "Node.js", "python": "Python", "python3": "Python", "git-remote-https": "Git",
	"telegram": "Telegram", "discord": "Discord", "discord helper": "Discord", "wechat": "微信", "weixin": "微信", "qq": "QQ", "steam": "Steam", "steamwebhelper": "Steam", "spotify": "Spotify",
	"svchost": "Windows 系统服务", "mihomo": "mihomo 内核", "mihomo-kit": "mihomo-kit",
}

// appName 把进程名换成人认得的名字
func appName(process, processPath string) string {
	p := process
	if p == "" {
		p = path.Base(strings.ReplaceAll(processPath, `\`, "/"))
	}
	if p == "" || p == "." || p == "/" {
		return ""
	}
	if len(p) > 4 && strings.EqualFold(p[len(p)-4:], ".exe") {
		p = p[:len(p)-4]
	}
	if n := appNames[strings.ToLower(p)]; n != "" {
		return n
	}
	// 「Foo Helper (Renderer)」→ Foo
	if i := strings.Index(p, " Helper"); i > 0 {
		p = p[:i]
	}
	return p
}

func newCollector(a *App) *Collector {
	return &Collector{app: a, last: map[string][2]int64{}, bySub: map[string]int64{}}
}

func (c *Collector) loop(ctx context.Context) {
	flush := time.Now()
	tidied := ""
	for {
		wait := c.sample(ctx)
		now := time.Now()
		if now.Sub(flush) > 2*time.Minute {
			c.app.usage.Flush()
			flush = now
		}
		if d := dayOf(now); d != tidied {
			c.app.usage.Tidy(now)
			tidied = d
		}
		select {
		case <-ctx.Done():
			c.app.usage.Flush()
			return
		case <-time.After(wait):
		}
	}
}

func (c *Collector) sample(ctx context.Context) time.Duration {
	var k kernelConns
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := c.app.kernel.do(ctx, "GET", "/connections", nil, &k); err != nil {
		c.mu.Lock()
		c.primed, c.rate, c.active, c.conns = false, [2]int64{}, nil, 0
		c.mu.Unlock()
		return 10 * time.Second
	}
	if c.take(time.Now(), &k) {
		return time.Second
	}
	return 2 * time.Second
}

// take 和上一次采样相减并记账；返回这段时间有没有流量
func (c *Collector) take(now time.Time, k *kernelConns) bool {
	set := c.app.settings.Get()
	c.mu.Lock()
	defer c.mu.Unlock()
	total := [2]int64{k.UploadTotal, k.DownloadTotal}
	// 总数变小 = 内核重启过，旧的基准作废。刚启动时也只记基准：之前的流量不知道是什么时候的
	fresh := !c.primed || total[0] < c.total[0] || total[1] < c.total[1]
	next := make(map[string][2]int64, len(k.Connections))
	var seen [2]int64
	type lk struct{ svc, app, node string }
	rates := map[lk]*liveItem{}
	for _, conn := range k.Connections {
		cur := [2]int64{conn.Upload, conn.Download}
		next[conn.ID] = cur
		if fresh {
			continue
		}
		old := c.last[conn.ID]
		up, down := max(cur[0]-old[0], 0), max(cur[1]-old[1], 0)
		if up == 0 && down == 0 {
			continue
		}
		seen[0] += up
		seen[1] += down
		host := conn.host()
		svc, app, node, site := identify(host), appName(conn.Metadata.Process, conn.Metadata.ProcessPath), conn.node(), ""
		if !set.UsageHideSites {
			site = mainDomain(host)
		}
		if !set.UsageOff {
			c.app.usage.Add(now, svc, site, app, node, up, down)
		}
		if len(conn.ProviderChains) > 0 && conn.ProviderChains[0] != "" {
			c.bySub[conn.ProviderChains[0]] += up + down
		}
		it := rates[lk{svc, app, node}]
		if it == nil {
			it = &liveItem{Key: svc, App: app, Node: node, Site: mainDomain(host)}
			it.Label, it.Cat = serviceLabel(svc)
			rates[lk{svc, app, node}] = it
		}
		it.Up += up
		it.Down += down
	}
	busy := false
	if !fresh {
		du, dd := total[0]-c.total[0], total[1]-c.total[1]
		busy = du+dd > 0
		if !set.UsageOff {
			c.app.usage.Add(now, untracked, "", "", "", max(du-seen[0], 0), max(dd-seen[1], 0))
		}
		sec := now.Sub(c.at).Seconds()
		if sec > 0.2 {
			per := func(n int64) int64 { return int64(float64(n) / sec) }
			c.rate = [2]int64{per(du), per(dd)}
			c.active = c.active[:0:0]
			for _, it := range rates {
				it.Up, it.Down = per(it.Up), per(it.Down)
				c.active = append(c.active, *it)
			}
			sort.Slice(c.active, func(i, j int) bool {
				a, b := c.active[i], c.active[j]
				if a.Up+a.Down != b.Up+b.Down {
					return a.Up+a.Down > b.Up+b.Down
				}
				return a.Key+a.App+a.Node < b.Key+b.App+b.Node
			})
			if len(c.active) > 12 {
				c.active = c.active[:12]
			}
		}
	}
	c.last, c.total, c.at, c.primed, c.conns = next, total, now, true, len(k.Connections)
	return busy
}

func (c *Collector) usedBySub(name string) int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.bySub[name]
}

func (c *Collector) View() liveView {
	c.mu.Lock()
	defer c.mu.Unlock()
	return liveView{Running: c.primed, Up: c.rate[0], Down: c.rate[1], Conns: c.conns, Items: append([]liveItem{}, c.active...)}
}

// ---------- 接口 ----------

func (a *App) apiLive(*http.Request) (any, error) { return a.collector.View(), nil }

func parseRange(r *http.Request, now time.Time) (from, to time.Time, via string, err error) {
	q := r.URL.Query()
	from, to = now, now
	switch s := q.Get("range"); s {
	case "", "today":
	case "yesterday":
		from = now.AddDate(0, 0, -1)
		to = from
	case "7d":
		from = now.AddDate(0, 0, -6)
	case "30d":
		from = now.AddDate(0, 0, -29)
	case "month":
		from = time.Date(now.Year(), now.Month(), 1, 12, 0, 0, 0, now.Location())
	default:
		a, b, ok := strings.Cut(s, "..")
		if !ok {
			b = a
		}
		var e1, e2 error
		from, e1 = time.ParseInLocation("2006-01-02", a, now.Location())
		to, e2 = time.ParseInLocation("2006-01-02", b, now.Location())
		if e1 != nil || e2 != nil || to.Before(from) || to.Sub(from) > usageKeepDays*24*time.Hour {
			err = fail(http.StatusBadRequest, "bad_range", "range 可以是 today、yesterday、7d、30d、month、2026-12-01 或 2026-12-01..2026-12-07")
			return
		}
		from, to = from.Add(12*time.Hour), to.Add(12*time.Hour) // 取正午，夏令时切换也不会错一天
	}
	switch via = q.Get("via"); via {
	case "":
		via = "proxy"
	case "proxy", "direct", "all":
	default:
		err = fail(http.StatusBadRequest, "bad_via", "via 可以是 proxy、direct、all")
	}
	return
}

func (a *App) apiUsage(r *http.Request) (any, error) {
	from, to, via, err := parseRange(r, time.Now())
	if err != nil {
		return nil, err
	}
	return a.usage.Report(from, to, via), nil
}

func (a *App) apiTimeline(r *http.Request) (any, error) {
	from, to, via, err := parseRange(r, time.Now())
	if err != nil {
		return nil, err
	}
	if dayOf(from) != dayOf(to) {
		return nil, fail(http.StatusBadRequest, "one_day", "时间线一次只能看一天")
	}
	return map[string]any{"day": dayOf(from), "via": via, "hours": a.usage.Timeline(dayOf(from), via)}, nil
}

func (a *App) apiUsageClear(r *http.Request) (any, error) {
	before := r.URL.Query().Get("before")
	if before != "" && !dayRe.MatchString(before) {
		return nil, fail(http.StatusBadRequest, "bad_day", "before 要写成 2026-12-01")
	}
	if err := a.usage.Clear(before); err != nil {
		return nil, err
	}
	log.Print("用量记录已按要求清除")
	return map[string]bool{"ok": true}, nil
}
