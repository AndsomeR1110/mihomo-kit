package main

import (
	"context"
	"crypto/subtle"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"mime"
	"net"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"
)

//go:embed web
var webFS embed.FS

const defaultPort = 9098

// Endpoint 写在 data/endpoint.json，命令行和托盘靠它找到正在运行的助手
type Endpoint struct {
	Port    int    `json:"port"`
	PID     int    `json:"pid"`
	Version string `json:"version"`
}

func (e Endpoint) base() string { return "http://127.0.0.1:" + strconv.Itoa(e.Port) }

type App struct {
	paths     Paths
	kernel    *Kernel
	settings  *SettingsStore
	updater   *Updater
	kernelUp  *KernelUpdater
	panelUp   *PanelUpdater
	rulesUp   *RulesUpdater
	rescue    *rescuer
	gate      *updateGate
	usage     *UsageStore
	collector *Collector
	quota     *Quota
	switcher  *Switcher
	version   string
	port      int
	started   time.Time
	stop      context.CancelFunc

	tokenMu sync.Mutex
	token   string
	tickets map[string]time.Time
}

func newApp(p Paths) (*App, error) {
	if err := ensureData(p); err != nil {
		return nil, err
	}
	tok, err := loadToken(p)
	if err != nil {
		return nil, err
	}
	a := &App{paths: p, kernel: newKernel(p), settings: openSettings(p), version: appVersion(p), started: time.Now(),
		token: tok, tickets: map[string]time.Time{}, stop: func() {}}
	a.gate = &updateGate{extra: func() string {
		if j := liveSwap(p); j != nil {
			return compKernel
		}
		return ""
	}}
	a.updater = newUpdater(a)
	a.kernelUp = newKernelUpdater(a)
	a.panelUp = newPanelUpdater(a)
	a.rulesUp = newRulesUpdater(a)
	a.usage = openUsage(p, a.settings)
	a.collector = newCollector(a)
	a.quota = newQuota(a)
	a.switcher = newSwitcher(a)
	a.rescue = newRescuer(a)
	return a, nil
}

// apiError：给人看的中文说明 + 给程序看的 code
type apiError struct {
	Status int    `json:"-"`
	Code   string `json:"code"`
	Msg    string `json:"message"`
}

func (e *apiError) Error() string { return e.Msg }

func fail(status int, code, format string, args ...any) error {
	return &apiError{status, code, fmt.Sprintf(format, args...)}
}

type handler func(*http.Request) (any, error)

func (a *App) routes() map[string]handler {
	return map[string]handler{
		"GET /api/status":            a.apiStatus,
		"GET /api/settings":          a.apiSettings,
		"PATCH /api/settings":        a.apiSettingsPatch,
		"GET /api/update":            a.apiUpdate,
		"POST /api/update/check":     a.apiUpdateCheck,
		"POST /api/update/apply":     a.apiUpdateApply,
		"POST /api/update/skip":      a.apiUpdateSkip,
		"POST /api/update/snooze":    a.apiUpdateSnooze,
		"GET /api/updates":           a.apiUpdates,
		"POST /api/updates/check":    a.apiUpdatesCheck,
		"POST /api/updates/apply":    a.apiUpdatesApply,
		"POST /api/updates/rollback": a.apiUpdatesRollback,
		"POST /api/updates/skip":     a.apiUpdatesSkip,
		"POST /api/updates/snooze":   a.apiUpdatesSnooze,

		"GET /api/welcome":       a.apiWelcome,
		"POST /api/welcome/done": a.apiWelcomeDone,
		"GET /api/egress":        a.apiEgress,
		"GET /api/checkup":       a.apiCheckup,
		"POST /api/rescue":       a.apiRescue,
		"GET /api/report":        a.apiReport,

		"GET /api/live":           a.apiLive,
		"GET /api/quota":          a.apiQuota,
		"POST /api/quota/refresh": a.apiQuotaRefresh,
		"GET /api/usage":          a.apiUsage,
		"GET /api/usage/timeline": a.apiTimeline,
		"DELETE /api/usage":       a.apiUsageClear,
		"GET /api/switch":         a.apiSwitch,
		"POST /api/switch":        a.apiSwitchSet,
		"POST /api/exit":          a.apiExit,
		"GET /api/routes":         a.apiRoutes,
		"PUT /api/routes/service": a.apiRouteService,
		"PUT /api/routes/site":    a.apiRouteSite,
		"GET /api/explain":        a.apiExplain,
		"GET /api/groups":         a.apiGroups,
		"POST /api/groups/select": a.apiGroupSelect,
		"POST /api/test":          a.apiTest,
		"GET /api/changes":        a.apiChanges,
		"POST /api/undo":          a.apiUndo,
		"GET /api/config":         a.apiConfig,
		"POST /api/config":        a.apiConfigEdit,
		"POST /api/import":        a.apiImport,
		"GET /api/connections":    a.apiConnections,

		"DELETE /api/connections":          a.apiConnectionsClose,
		"GET /api/subscriptions":           a.apiSubscriptions,
		"POST /api/subscriptions/update":   a.apiSubscriptionsUpdate,
		"PATCH /api/subscriptions":         a.apiSubscriptionsEdit,
		"DELETE /api/subscriptions":        a.apiSubscriptionsDelete,
		"GET /api/kernel":                  a.apiKernelInfo,
		"PATCH /api/kernel":                a.apiKernelSet,
		"POST /api/kernel/reload":          a.apiKernelReload,
		"POST /api/kernel/flush-fakeip":    a.apiKernelFlushFakeIP,
		"POST /api/providers/rules/update": a.apiRuleProvidersUpdate,

		"GET /api/log":          a.apiLog,
		"GET /api/agent":        a.apiAgent,
		"GET /api/openapi.json": a.apiOpenAPI,
		"GET /api/panel":        a.apiPanel,
		"POST /api/ticket":      a.apiTicket,
		"POST /api/token/reset": a.apiTokenReset,
		"POST /api/shutdown":    a.apiShutdown,
	}
}

func writeAPI(w http.ResponseWriter, v any, err error) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if err != nil {
		var ae *apiError
		if !errors.As(err, &ae) {
			ae = &apiError{http.StatusInternalServerError, "error", err.Error()}
			if errors.Is(err, errKernelDown) {
				ae.Status, ae.Code = http.StatusServiceUnavailable, "kernel_down"
				ae.Msg = "内核没在运行。先启动代理再试"
			}
		}
		clean := *ae
		clean.Msg = hideLinks(ae.Msg)
		w.WriteHeader(clean.Status)
		v = map[string]any{"error": clean}
	}
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}

// guard：这个接口能改上网方式，所以除了钥匙，还要挡住用户浏览器里打开的任意网页：
//   - Host 必须是本机地址（防 DNS 重绑定：恶意域名解析到 127.0.0.1）
//   - 带 Origin / Sec-Fetch-Site 的请求必须来自本页面自己
//   - 钥匙放在 Authorization 头里，不用 Cookie，跨站表单带不上；也从不回 CORS 头
func (a *App) guard(r *http.Request) error {
	host, _, err := net.SplitHostPort(r.Host)
	if err != nil {
		host = r.Host
	}
	if host != "127.0.0.1" && !strings.EqualFold(host, "localhost") {
		return fail(http.StatusForbidden, "bad_host", "只接受从本机地址访问")
	}
	if o := r.Header.Get("Origin"); o != "" && o != "http://"+r.Host {
		return fail(http.StatusForbidden, "bad_origin", "不接受其他网页发来的请求")
	}
	switch r.Header.Get("Sec-Fetch-Site") {
	case "", "same-origin", "none":
	default:
		if strings.HasPrefix(r.URL.Path, "/api/") {
			return fail(http.StatusForbidden, "bad_origin", "不接受其他网页发来的请求")
		}
	}
	return nil
}

func (a *App) authorized(r *http.Request) bool {
	got, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		return false
	}
	a.tokenMu.Lock()
	want := a.token
	a.tokenMu.Unlock()
	return subtle.ConstantTimeCompare([]byte(got), []byte(want)) == 1
}

func (a *App) ServeHTTP(mux *http.ServeMux) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cross-Origin-Resource-Policy", "same-origin")
		h.Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
		h.Set("Cache-Control", "no-store")
		if err := a.guard(r); err != nil {
			writeAPI(w, nil, err)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4<<20)
		mux.ServeHTTP(w, r)
	})
}

func (a *App) handler() http.Handler {
	mux := http.NewServeMux()
	// 这三个不要钥匙：健康检查只回版本号；换票据本身就是拿一次性票据来换钥匙；其余是网页文件
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		writeAPI(w, map[string]any{"app": "mihomo-kit", "version": a.version, "pid": os.Getpid()}, nil)
	})
	mux.HandleFunc("POST /api/session", func(w http.ResponseWriter, r *http.Request) {
		v, err := a.apiSession(r)
		writeAPI(w, v, err)
	})
	for pattern, fn := range a.routes() {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			if !a.authorized(r) {
				writeAPI(w, nil, fail(http.StatusUnauthorized, "unauthorized", "缺少或用错了接口钥匙。网页请从托盘或 kit 命令重新打开；程序请读 data/token"))
				return
			}
			v, err := fn(r)
			if raw, ok := v.(rawText); ok && err == nil {
				w.Header().Set("Content-Type", raw.Type)
				_, _ = io.WriteString(w, raw.Body)
				return
			}
			writeAPI(w, v, err)
		})
	}
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		writeAPI(w, nil, fail(http.StatusNotFound, "not_found", "没有这个接口：%s %s", r.Method, r.URL.Path))
	})
	sub, _ := fs.Sub(webFS, "web")
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" && r.Method != "HEAD" {
			http.Error(w, "", http.StatusMethodNotAllowed)
			return
		}
		name := strings.TrimPrefix(path.Clean(r.URL.Path), "/")
		if name == "" {
			name = "index.html"
		}
		b, err := fs.ReadFile(sub, name)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		ct := mime.TypeByExtension(path.Ext(name))
		switch path.Ext(name) { // Windows 上注册表可能把 .js 改成别的类型，常用的写死
		case ".js":
			ct = "text/javascript; charset=utf-8"
		case ".css":
			ct = "text/css; charset=utf-8"
		case ".svg":
			ct = "image/svg+xml"
		case ".html":
			ct = "text/html; charset=utf-8"
		}
		w.Header().Set("Content-Type", ct)
		_, _ = w.Write(b)
	})
	return a.ServeHTTP(mux)
}

type rawText struct{ Type, Body string }

func readBody(r *http.Request, v any) error {
	if ct, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); ct != "application/json" {
		return fail(http.StatusUnsupportedMediaType, "bad_type", "请求体要用 Content-Type: application/json")
	}
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		if errors.Is(err, io.EOF) {
			return nil
		}
		return fail(http.StatusBadRequest, "bad_json", "请求体不对：%v", err)
	}
	return nil
}

// ---------- 会话 ----------

// apiTicket：命令行 / 托盘拿钥匙换一张 60 秒、只能用一次的票据，放进网页地址里。
// 这样钥匙本身不会出现在浏览器历史和进程命令行里。
func (a *App) apiTicket(*http.Request) (any, error) {
	t := randomHex(16)
	a.tokenMu.Lock()
	defer a.tokenMu.Unlock()
	now := time.Now()
	for k, exp := range a.tickets {
		if now.After(exp) {
			delete(a.tickets, k)
		}
	}
	a.tickets[t] = now.Add(time.Minute)
	return map[string]string{"ticket": t, "url": Endpoint{Port: a.port}.base() + "/#t=" + t}, nil
}

func (a *App) apiSession(r *http.Request) (any, error) {
	var in struct {
		Ticket string `json:"ticket"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	a.tokenMu.Lock()
	defer a.tokenMu.Unlock()
	exp, ok := a.tickets[in.Ticket]
	delete(a.tickets, in.Ticket)
	if !ok || time.Now().After(exp) {
		return nil, fail(http.StatusUnauthorized, "bad_ticket", "这个打开链接用过了或过期了，请从托盘或 kit 命令重新打开")
	}
	return map[string]string{"token": a.token}, nil
}

func (a *App) apiTokenReset(*http.Request) (any, error) {
	t, err := newToken(a.paths)
	if err != nil {
		return nil, err
	}
	a.tokenMu.Lock()
	a.token = t
	a.tickets = map[string]time.Time{}
	a.tokenMu.Unlock()
	return map[string]string{"token": t}, nil
}

func (a *App) apiShutdown(*http.Request) (any, error) {
	time.AfterFunc(200*time.Millisecond, a.stop)
	return map[string]bool{"ok": true}, nil
}

// ---------- 设置 ----------

type settingsView struct {
	UpdateCheck bool   `json:"update_check"`
	RulesAuto   bool   `json:"rules_auto"` // 规则集自动静默更新
	Autostart   bool   `json:"autostart"`
	UsageRecord bool   `json:"usage_record"` // 记用量
	UsageSites  bool   `json:"usage_sites"`  // 记到主域名；关掉只记到服务
	UsageDays   int    `json:"usage_days"`   // 明细留多少天
	Port        int    `json:"port"`
	Palette     string `json:"palette,omitempty"`
	Theme       string `json:"theme,omitempty"`
}

func (a *App) settingsView() settingsView {
	s := a.settings.Get()
	days := s.UsageDays
	if days == 0 {
		days = usageDetailDays
	}
	pal, ok := normalizePalette(s.Palette)
	if !ok {
		pal = ""
	}
	thm, ok := normalizeTheme(s.Theme)
	if !ok {
		thm = ""
	}
	return settingsView{UpdateCheck: !s.UpdateCheckOff, RulesAuto: s.RulesAuto, Autostart: autostartOn(a.paths), Port: a.port,
		UsageRecord: !s.UsageOff, UsageSites: !s.UsageHideSites, UsageDays: days, Palette: pal, Theme: thm}
}

func (a *App) apiSettings(*http.Request) (any, error) { return a.settingsView(), nil }

type patchString struct {
	set bool
	ok  bool
	val string
}

func (p *patchString) UnmarshalJSON(b []byte) error {
	p.set = true
	var s string
	if string(b) == "null" || json.Unmarshal(b, &s) != nil {
		p.ok = false
		return nil
	}
	p.val, p.ok = s, true
	return nil
}

func (a *App) apiSettingsPatch(r *http.Request) (any, error) {
	var in struct {
		UpdateCheck *bool       `json:"update_check"`
		RulesAuto   *bool       `json:"rules_auto"`
		Autostart   *bool       `json:"autostart"`
		UsageRecord *bool       `json:"usage_record"`
		UsageSites  *bool       `json:"usage_sites"`
		UsageDays   *int        `json:"usage_days"`
		Palette     patchString `json:"palette"`
		Theme       patchString `json:"theme"`
	}
	if err := readBody(r, &in); err != nil {
		return nil, err
	}
	if in.UsageDays != nil && (*in.UsageDays < 1 || *in.UsageDays > usageKeepDays) {
		return nil, fail(http.StatusBadRequest, "bad_days", "明细可以留 1 到 %d 天", usageKeepDays)
	}
	var palette, theme string
	if in.Palette.set {
		var ok bool
		if in.Palette.ok {
			palette, ok = normalizePalette(in.Palette.val)
		}
		if !ok {
			return nil, fail(http.StatusBadRequest, "bad_palette", "不支持的配色方案")
		}
	}
	if in.Theme.set {
		var ok bool
		if in.Theme.ok {
			theme, ok = normalizeTheme(in.Theme.val)
		}
		if !ok {
			return nil, fail(http.StatusBadRequest, "bad_theme", "外观明暗可以是 auto、light 或 dark")
		}
	}
	if in.Autostart != nil {
		_ = a.settings.Update(func(s *Settings) { s.AutostartSet = true })
		if err := setAutostart(a.paths, *in.Autostart); err != nil {
			return nil, fmt.Errorf("没能改登录自启：%w", err)
		}
	}
	err := a.settings.Update(func(s *Settings) {
		if in.UpdateCheck != nil {
			s.UpdateCheckOff = !*in.UpdateCheck
		}
		if in.RulesAuto != nil {
			s.RulesAuto = *in.RulesAuto
		}
		if in.UsageRecord != nil {
			s.UsageOff = !*in.UsageRecord
		}
		if in.UsageSites != nil {
			s.UsageHideSites = !*in.UsageSites
		}
		if in.UsageDays != nil {
			s.UsageDays = *in.UsageDays
		}
		if in.Palette.set {
			s.Palette = palette
		}
		if in.Theme.set {
			s.Theme = theme
		}
	})
	return a.settingsView(), err
}

// ---------- 状态 ----------

type statusView struct {
	Version string      `json:"version"`
	Kernel  kernelView  `json:"kernel"`
	Update  *UpdateView `json:"update"`
}

type kernelView struct {
	Running   bool     `json:"running"`
	Version   string   `json:"version,omitempty"`
	Mode      string   `json:"mode,omitempty"`
	Tun       bool     `json:"tun"`
	MixedPort int      `json:"mixed_port"`
	Chain     []string `json:"chain,omitempty"` // 默认出口 → … → 当前节点
	Delay     int      `json:"delay"`           // 当前节点延迟 ms，-1 = 没测过，0 = 超时
}

func (a *App) kernelView() kernelView {
	v := kernelView{MixedPort: a.kernel.mixedPort(), Delay: -1}
	v.Version = a.kernel.version()
	if v.Version == "" {
		return v
	}
	v.Running = true
	if c, err := a.kernel.configs(); err == nil {
		v.Mode, v.Tun = strings.ToLower(c.Mode), c.Tun.Enable
	}
	if all, err := a.kernel.proxies(); err == nil {
		start := a.kernel.matchGroup()
		switch v.Mode {
		case "direct":
			start = "DIRECT"
		case "global":
			start = "GLOBAL"
		}
		if start != "" {
			v.Chain = chainFrom(all, start)
			v.Delay = all[v.Chain[len(v.Chain)-1]].delay()
		}
	}
	return v
}

func (a *App) apiStatus(*http.Request) (any, error) {
	return statusView{Version: a.version, Kernel: a.kernelView(), Update: a.updater.View()}, nil
}

// apiPanel：zashboard 进阶面板的免密地址（和 panel.cmd 打开的一样，带内核密钥，所以单独一个接口，不混在 status 里）
func (a *App) apiPanel(*http.Request) (any, error) {
	base, secret := a.kernel.endpoint()
	host, port, _ := net.SplitHostPort(strings.TrimPrefix(base, "http://"))
	return map[string]string{"url": base + "/ui/?hostname=" + host + "&port=" + port + "&secret=" + pathEscape(secret)}, nil
}

// ---------- 运行 ----------

func (a *App) listen() (net.Listener, error) {
	want := a.settings.Get().Port
	if want == 0 {
		want = defaultPort
	}
	var first error
	for p := want; p < want+10; p++ {
		l, err := net.Listen("tcp4", "127.0.0.1:"+strconv.Itoa(p))
		if err == nil {
			a.port = p
			return l, nil
		}
		if first == nil {
			first = err
		}
	}
	return nil, fmt.Errorf("端口 %d 到 %d 都被占用：%w", want, want+9, first)
}

func (a *App) run(ctx context.Context) error {
	ctx, a.stop = context.WithCancel(ctx)
	defer a.stop()
	l, err := a.listen()
	if err != nil {
		return err
	}
	if err := writeJSONFile(a.paths.EndpointFile(), Endpoint{a.port, os.Getpid(), a.version}); err != nil {
		return err
	}
	srv := &http.Server{Handler: a.handler(), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute}
	var wg sync.WaitGroup
	for _, job := range a.jobs() {
		wg.Go(func() { job(ctx) })
	}
	go func() {
		<-ctx.Done()
		c, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = srv.Shutdown(c)
	}()
	if !a.settings.Get().AutostartSet {
		if err := setAutostart(a.paths, true); err != nil {
			log.Printf("登录自启没设成：%v", err)
		}
		_ = a.settings.Update(func(s *Settings) { s.AutostartSet = true })
	}
	log.Printf("助手 %s 已启动：127.0.0.1:%d", a.version, a.port)
	err = srv.Serve(l)
	a.stop()
	wg.Wait()
	if errors.Is(err, http.ErrServerClosed) {
		err = nil
	}
	// 只删自己写的那份：换新版时新助手可能已经写了它的
	var e Endpoint
	if readJSONFile(a.paths.EndpointFile(), &e) == nil && e.PID == os.Getpid() {
		_ = os.Remove(a.paths.EndpointFile())
	}
	return err
}

// jobs：后台一直跑的活
func (a *App) jobs() []func(context.Context) {
	return []func(context.Context){a.updateLoop, a.kernelUp.recoverLoop, a.collector.loop, a.quota.loop, a.switcher.loop}
}
