package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"strings"
	"testing"
)

func TestSwitchIndependentTunAndSystemProxy(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: false\nrules:\n  - MATCH,DIRECT\n")

	running := true
	tunOn := false
	mode := "rule"
	sysProxy := ""
	started := 0
	flushed := 0

	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error { sysProxy = addr; return nil }
	v.switcher.startSvc = func(Paths) error {
		started++
		running = true
		return nil
	}
	v.switcher.flush = func() { flushed++ }

	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if !running {
			return nil, errors.New("offline")
		}
		var body string
		if r.Body != nil {
			b, _ := io.ReadAll(r.Body)
			r.Body.Close()
			body = string(b)
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /version":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"version":"v1.19"}`)), Header: http.Header{}}, nil
		case "GET /configs":
			resp := `{"mode":"` + mode + `","mixed-port":7898,"tun":{"enable":` + map[bool]string{true: "true", false: "false"}[tunOn] + `}}`
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(resp)), Header: http.Header{}}, nil
		case "PATCH /configs":
			var patch struct {
				Mode string `json:"mode"`
				Tun  *struct {
					Enable *bool `json:"enable"`
				} `json:"tun"`
			}
			_ = json.Unmarshal([]byte(body), &patch)
			if patch.Mode != "" {
				mode = patch.Mode
			}
			if patch.Tun != nil && patch.Tun.Enable != nil {
				tunOn = *patch.Tun.Enable
			}
			return &http.Response{StatusCode: 204, Body: io.NopCloser(strings.NewReader("")), Header: http.Header{}}, nil
		case "GET /proxies":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"proxies":{"GLOBAL":{"type":"Selector","now":"DIRECT","all":["DIRECT"]}}}`)), Header: http.Header{}}, nil
		default:
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{}`)), Header: http.Header{}}, nil
		}
	})

	call := func(code int, body string) switchView {
		t.Helper()
		raw := v.api(code, "POST", "/api/switch", body)
		var out switchView
		_ = json.Unmarshal([]byte(raw), &out)
		return out
	}

	// 1. 内核停止时单独打开 TUN：自动拉起内核、打开 TUN、记住 way = tun，不改系统代理
	running = false
	_ = v.settings.Update(func(x *Settings) { x.Way = waySystem })
	sv := call(200, `{"tun":true}`)
	if started != 1 || !sv.Running || !sv.Tun || sv.SystemProxy || sv.Way != wayTun || !sv.On || flushed != 1 {
		t.Fatalf("tun:true 启动状态不对：started=%d flushed=%d view=%+v", started, flushed, sv)
	}
	if parseConf(v.paths.configText()).scalarIn("tun", "enable") != "true" {
		t.Fatal("tun:true 未写回 config.yaml")
	}

	// 2. TUN 开着时单独打开系统代理：两者同时开启
	sv = call(200, `{"system_proxy":true}`)
	if !sv.Tun || !sv.SystemProxy || sysProxy != "127.0.0.1:7898" || !v.settings.Get().SystemProxy {
		t.Fatalf("system_proxy:true 不应关闭 TUN：sys=%q view=%+v", sysProxy, sv)
	}

	// 3. 单独关闭 TUN：系统代理保持开启，代理整体仍为 On
	sv = call(200, `{"tun":false}`)
	if sv.Tun || !sv.SystemProxy || !sv.On || sysProxy != "127.0.0.1:7898" {
		t.Fatalf("tun:false 不应强制关闭系统代理：sys=%q view=%+v", sysProxy, sv)
	}
	if parseConf(v.paths.configText()).scalarIn("tun", "enable") != "false" {
		t.Fatal("tun:false 未写回 config.yaml")
	}

	// 4. 单独关闭系统代理：两个都关，On = false
	sv = call(200, `{"system_proxy":false}`)
	if sv.Tun || sv.SystemProxy || sv.On || sysProxy != "" || v.settings.Get().SystemProxy {
		t.Fatalf("system_proxy:false 未正确关闭：sys=%q view=%+v", sysProxy, sv)
	}

	// 5. 内核停止时单独打开系统代理：自动拉起内核、打开系统代理、不开启 TUN
	running = false
	sv = call(200, `{"system_proxy":true}`)
	if started != 2 || !sv.Running || sv.Tun || !sv.SystemProxy || !sv.On {
		t.Fatalf("内核停止时 system_proxy:true 应自动拉起内核：started=%d view=%+v", started, sv)
	}

	// 6. 单独关闭系统代理时不影响已开启的 TUN
	sv = call(200, `{"tun":true}`)
	if !sv.Tun || !sv.SystemProxy {
		t.Fatalf("tun:true 不应关闭已有系统代理：%+v", sv)
	}
	sv = call(200, `{"system_proxy":false}`)
	if !sv.Tun || sv.SystemProxy || !sv.On {
		t.Fatalf("system_proxy:false 不应关闭 TUN：%+v", sv)
	}

	// 7. 兼容旧参数 {on: false} 同时关闭 TUN 与系统代理，{on: true} 按 way 开启
	sv = call(200, `{"system_proxy":true}`)
	sv = call(200, `{"on":false}`)
	if sv.On || sv.Tun || sv.SystemProxy {
		t.Fatalf("旧参数 on:false 应全部关闭：%+v", sv)
	}
	sv = call(200, `{"on":true,"way":"system"}`)
	if !sv.On || sv.Tun || !sv.SystemProxy || sv.Way != waySystem {
		t.Fatalf("旧参数 on:true way:system 行为回归：%+v", sv)
	}
}

func TestSettingsPaletteAndTheme(t *testing.T) {
	v := newV3Rig(t)

	// 合法 8 套配色与 2 个旧 ID 规范化（含空白修剪与大小写规范）
	paletteCases := []struct {
		in   string
		want string
	}{
		{"mist-atlas", "mist-atlas"},
		{"terracotta-pine", "terracotta-pine"},
		{"wisteria-sakura", "wisteria-sakura"},
		{"sunset-lotus", "sunset-lotus"},
		{"ginkgo-osmanthus", "ginkgo-osmanthus"},
		{"amber-sand", "amber-sand"},
		{"mother-of-pearl", "mother-of-pearl"},
		{"transit-classic", "transit-classic"},
		{"celadon-bamboo", "wisteria-sakura"},
		{"tundra-sand", "amber-sand"},
		{"  Mist-Atlas  ", "mist-atlas"},
		{"\tCELADON-BAMBOO\n", "wisteria-sakura"},
		{"  Amber-Sand ", "amber-sand"},
	}
	for _, tc := range paletteCases {
		body, _ := json.Marshal(map[string]any{"palette": tc.in})
		raw := v.api(200, "PATCH", "/api/settings", string(body))
		var out settingsView
		_ = json.Unmarshal([]byte(raw), &out)
		if out.Palette != tc.want || v.settings.Get().Palette != tc.want {
			t.Fatalf("palette %q → view=%q store=%q，应为 %q", tc.in, out.Palette, v.settings.Get().Palette, tc.want)
		}
	}

	for _, tc := range []struct {
		in   string
		want string
	}{
		{"auto", "auto"},
		{"light", "light"},
		{"  LIGHT ", "light"},
		{" DARK\t", "dark"},
	} {
		body, _ := json.Marshal(map[string]any{"theme": tc.in})
		raw := v.api(200, "PATCH", "/api/settings", string(body))
		var out settingsView
		_ = json.Unmarshal([]byte(raw), &out)
		if out.Theme != tc.want || v.settings.Get().Theme != tc.want {
			t.Fatalf("theme %q → view=%q store=%q，应为 %q", tc.in, out.Theme, v.settings.Get().Theme, tc.want)
		}
	}

	// 持久化到 data/settings.json，重新打开可读回（精确相等断言）
	reopened := openSettings(v.paths).Get()
	if reopened.Palette != "amber-sand" {
		t.Fatalf("settings.json 未精确持久化 palette：got=%q want=%q", reopened.Palette, "amber-sand")
	}
	if reopened.Theme != "dark" {
		t.Fatalf("settings.json 未精确持久化 theme：got=%q want=%q", reopened.Theme, "dark")
	}

	// 非法配色、非法明暗、显式 null、空白与非字符串必须返回 400 且不污染已存值
	before := v.settings.Get()
	for _, bad := range []string{
		`{"palette":""}`,
		`{"palette":"   "}`,
		`{"palette":null}`,
		`{"palette":123}`,
		`{"palette":"mint-green"}`,
		`{"palette":"neon-blue"}`,
		`{"theme":""}`,
		`{"theme":"  "}`,
		`{"theme":null}`,
		`{"theme":false}`,
		`{"theme":"sepia"}`,
	} {
		v.api(400, "PATCH", "/api/settings", bad)
	}
	after := v.settings.Get()
	if after.Palette != before.Palette || after.Theme != before.Theme {
		t.Fatalf("非法请求污染了设置：before=%+v after=%+v", before, after)
	}
}

func TestSwitchStoppedCombinedRequestsAndRollback(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: true\nrules:\n  - MATCH,DIRECT\n")

	running := false
	tunOn := false
	mode := "rule"
	sysProxy := ""
	started := 0
	failSysSet := false
	failTunPatch := false

	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error {
		if failSysSet {
			return errors.New("sysproxy write denied")
		}
		sysProxy = addr
		return nil
	}
	v.switcher.startSvc = func(Paths) error {
		started++
		running = true
		// 模拟真实内核按磁盘 config.yaml（或默认开启）拉起
		tunOn = parseConf(v.paths.configText()).scalarIn("tun", "enable") == "true"
		return nil
	}
	v.switcher.flush = func() {}

	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if !running {
			return nil, errors.New("offline")
		}
		var body string
		if r.Body != nil {
			b, _ := io.ReadAll(r.Body)
			r.Body.Close()
			body = string(b)
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /version":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"version":"v1.19"}`)), Header: http.Header{}}, nil
		case "GET /configs":
			resp := `{"mode":"` + mode + `","mixed-port":7898,"tun":{"enable":` + map[bool]string{true: "true", false: "false"}[tunOn] + `}}`
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(resp)), Header: http.Header{}}, nil
		case "PATCH /configs":
			var patch struct {
				Mode string `json:"mode"`
				Tun  *struct {
					Enable *bool `json:"enable"`
				} `json:"tun"`
			}
			_ = json.Unmarshal([]byte(body), &patch)
			if patch.Tun != nil && patch.Tun.Enable != nil {
				if failTunPatch {
					return &http.Response{StatusCode: 500, Body: io.NopCloser(strings.NewReader(`{"message":"tun denied"}`)), Header: http.Header{}}, nil
				}
				tunOn = *patch.Tun.Enable
			}
			if patch.Mode != "" {
				mode = patch.Mode
			}
			return &http.Response{StatusCode: 204, Body: io.NopCloser(strings.NewReader("")), Header: http.Header{}}, nil
		case "GET /proxies":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"proxies":{"GLOBAL":{"type":"Selector","now":"DIRECT","all":["DIRECT"]}}}`)), Header: http.Header{}}, nil
		default:
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{}`)), Header: http.Header{}}, nil
		}
	})

	call := func(code int, body string) switchView {
		t.Helper()
		raw := v.api(code, "POST", "/api/switch", body)
		var out switchView
		_ = json.Unmarshal([]byte(raw), &out)
		return out
	}

	// B2-1：停机且磁盘 tun.enable: true，收到 {"tun":false,"system_proxy":true} 不得误开 TUN
	sv := call(200, `{"tun":false,"system_proxy":true}`)
	if started != 1 || !sv.Running || sv.Tun || !sv.SystemProxy || sysProxy != "127.0.0.1:7898" {
		t.Fatalf("B2 停机组合请求误开 TUN：started=%d sys=%q view=%+v", started, sysProxy, sv)
	}
	if parseConf(v.paths.configText()).scalarIn("tun", "enable") != "false" {
		t.Fatal("B2 停机组合请求未持久化 tun.enable: false")
	}

	// B2-2：停机且磁盘 tun.enable: true，仅收到 {"tun":false} 不启动内核但持久化 tun.enable: false
	running = false
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: true\nrules:\n  - MATCH,DIRECT\n")
	sv = call(200, `{"tun":false}`)
	if started != 1 || sv.Running {
		t.Fatalf("停机单独 tun:false 不应启动内核：started=%d view=%+v", started, sv)
	}
	if parseConf(v.paths.configText()).scalarIn("tun", "enable") != "false" {
		t.Fatal("停机单独 tun:false 未写回 config.yaml")
	}

	// M6-1：停机收到 {"mode":"global","tun":true} 应先拉起内核再依次切模式与开 TUN
	sv = call(200, `{"mode":"global","tun":true}`)
	if started != 2 || !sv.Running || sv.Mode != "global" || !sv.Tun {
		t.Fatalf("M6 停机 mode+tun 组合失败：started=%d view=%+v", started, sv)
	}

	// M6-2：部分失败回滚：{"mode":"rule","tun":false,"system_proxy":true} 当 sysSet 失败时回滚 mode 与 tun
	sysProxy = ""
	failSysSet = true
	v.api(500, "POST", "/api/switch", `{"mode":"rule","tun":false,"system_proxy":true}`)
	failSysSet = false
	if mode != "global" || !tunOn || sysProxy != "" {
		t.Fatalf("M6 system_proxy 失败后未回滚 mode/tun：mode=%q tun=%v sys=%q", mode, tunOn, sysProxy)
	}

	// M6-3：部分失败回滚：{"mode":"rule","tun":false} 当 tun PATCH 失败时回滚 mode
	failTunPatch = true
	v.api(500, "POST", "/api/switch", `{"mode":"rule","tun":false}`)
	failTunPatch = false
	if mode != "global" || !tunOn {
		t.Fatalf("M6 tun 失败后未回滚 mode：mode=%q tun=%v", mode, tunOn)
	}
}

func TestSwitchPausedSystemProxyAndLoopRace(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: false\nrules:\n  - MATCH,DIRECT\n")

	running := true
	tunOn := false
	sysProxy := ""

	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error { sysProxy = addr; return nil }
	v.switcher.startSvc = func(Paths) error { running = true; return nil }
	v.switcher.flush = func() {}
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if !running {
			return nil, errors.New("offline")
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /version":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"version":"v1.19"}`)), Header: http.Header{}}, nil
		case "GET /configs":
			resp := `{"mode":"rule","mixed-port":7898,"tun":{"enable":` + map[bool]string{true: "true", false: "false"}[tunOn] + `}}`
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(resp)), Header: http.Header{}}, nil
		case "PATCH /configs":
			tunOn = false
			return &http.Response{StatusCode: 204, Body: io.NopCloser(strings.NewReader("")), Header: http.Header{}}, nil
		default:
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{}`)), Header: http.Header{}}, nil
		}
	})

	// B3-1：系统代理处于暂停状态（cur == ""），显式 {on:false} 必须清零恢复意图，不让 loop 复原
	_ = v.settings.Update(func(x *Settings) { x.SystemProxy = true; x.SystemProxyPaused = true })
	v.api(200, "POST", "/api/switch", `{"on":false}`)
	if st := v.settings.Get(); st.SystemProxy || st.SystemProxyPaused {
		t.Fatalf("B3 on:false 未清零暂停中的系统代理意图：%+v", st)
	}
	down := 0
	v.switcher.loopStep(&down)
	if sysProxy != "" {
		t.Fatalf("B3 loopStep 不应恢复已被 on:false 关闭的系统代理：sys=%q", sysProxy)
	}

	// B3-2：第三方代理存在且历史暂停标记残留时，{system_proxy:false} 必须清零意图且绝不触碰第三方代理
	sysProxy = "127.0.0.1:9999"
	_ = v.settings.Update(func(x *Settings) { x.SystemProxy = true; x.SystemProxyPaused = true })
	v.api(200, "POST", "/api/switch", `{"system_proxy":false}`)
	if st := v.settings.Get(); st.SystemProxy || st.SystemProxyPaused || sysProxy != "127.0.0.1:9999" {
		t.Fatalf("B3 system_proxy:false 应清零意图且不碰第三方代理：st=%+v sys=%q", st, sysProxy)
	}

	// B3-3：严格同步竞态：确保 loopStep 已跨过无锁初检并完成 /version，再在 s.mu 内显式关闭，释放锁后必须重读设置且绝不恢复
	sysProxy = ""
	_ = v.settings.Update(func(x *Settings) { x.SystemProxy = true; x.SystemProxyPaused = true })
	versionCalled := make(chan struct{}, 4)
	origTransport := v.kernel.http.Transport
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/version" {
			select {
			case versionCalled <- struct{}{}:
			default:
			}
		}
		return origTransport.RoundTrip(r)
	})
	v.switcher.mu.Lock()
	done := make(chan struct{})
	go func() {
		defer close(done)
		d := 0
		v.switcher.loopStep(&d)
	}()
	<-versionCalled // 此刻 loopStep 已通过首次无锁 settings.Get()，即将阻塞在 s.mu.Lock()
	_ = v.settings.Update(func(x *Settings) { x.SystemProxy = false; x.SystemProxyPaused = false })
	v.switcher.mu.Unlock()
	<-done
	if sysProxy != "" {
		t.Fatalf("B3 并发关闭后 loopStep 仍误恢复了系统代理：sys=%q", sysProxy)
	}

	// B3-4：停机且系统代理处于暂停状态时，显式 {on:false} 同样必须清零恢复意图
	running = false
	sysProxy = ""
	_ = v.settings.Update(func(x *Settings) { x.SystemProxy = true; x.SystemProxyPaused = true })
	v.api(200, "POST", "/api/switch", `{"on":false}`)
	if st := v.settings.Get(); st.SystemProxy || st.SystemProxyPaused {
		t.Fatalf("B3 停机 on:false 未清零暂停中的系统代理意图：%+v", st)
	}
	running = true
	down = 0
	v.switcher.loopStep(&down)
	if sysProxy != "" {
		t.Fatalf("B3 停机 on:false 后内核恢复，loopStep 不应误开系统代理：sys=%q", sysProxy)
	}
}

func TestSwitchSecondReviewGuardsAndTransactions(t *testing.T) {
	v := newV3Rig(t)
	installTestChecker(t, v.App)
	for _, f := range []string{"on.yaml", "off.yaml"} {
		b, err := os.ReadFile("../config/dns/" + f)
		if err != nil {
			t.Fatal(err)
		}
		write(t, v.paths.Root, "config/dns/"+f, string(b))
	}

	customConfig := "mode: rule\nmixed-port: 7898\ndns:\n  enable: true\n  nameserver:\n    - 9.9.9.9\ntun:\n  enable: false\n  strict-route: false\nrules:\n  - MATCH,DIRECT\n"
	write(t, v.paths.Root, "config/config.yaml", customConfig)

	running := false
	tunOn := false
	strictRoute := false
	mode := "rule"
	sysProxy := ""
	started := 0
	failSysSet := false

	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error {
		if failSysSet {
			return errors.New("sysproxy denied")
		}
		sysProxy = addr
		return nil
	}
	v.switcher.startSvc = func(Paths) error {
		started++
		running = true
		return nil
	}
	v.switcher.flush = func() {}
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if !running {
			return nil, errors.New("offline")
		}
		var body string
		if r.Body != nil {
			b, _ := io.ReadAll(r.Body)
			r.Body.Close()
			body = string(b)
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /version":
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"version":"v1.19"}`)), Header: http.Header{}}, nil
		case "GET /configs":
			resp := `{"mode":"` + mode + `","mixed-port":7898,"tun":{"enable":` + map[bool]string{true: "true", false: "false"}[tunOn] + `,"strict-route":` + map[bool]string{true: "true", false: "false"}[strictRoute] + `}}`
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(resp)), Header: http.Header{}}, nil
		case "PATCH /configs":
			var patch struct {
				Mode string `json:"mode"`
				Tun  *struct {
					Enable      *bool `json:"enable"`
					StrictRoute *bool `json:"strict-route"`
				} `json:"tun"`
			}
			_ = json.Unmarshal([]byte(body), &patch)
			if patch.Mode != "" {
				mode = patch.Mode
			}
			if patch.Tun != nil {
				if patch.Tun.Enable != nil {
					tunOn = *patch.Tun.Enable
				}
				if patch.Tun.StrictRoute != nil {
					strictRoute = *patch.Tun.StrictRoute
				}
			}
			return &http.Response{StatusCode: 204, Body: io.NopCloser(strings.NewReader("")), Header: http.Header{}}, nil
		case "PUT /configs":
			return &http.Response{StatusCode: 204, Body: io.NopCloser(strings.NewReader("")), Header: http.Header{}}, nil
		default:
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{}`)), Header: http.Header{}}, nil
		}
	})

	// N1：内核停机时仅传 {"mode":"global"} 必须直接返回 503 kernel_down，绝不意外拉起内核
	got := v.api(503, "POST", "/api/switch", `{"mode":"global"}`)
	if started != 0 || running || !strings.Contains(got, `"code":"kernel_down"`) {
		t.Fatalf("N1 停机仅切 mode 不应启动内核：started=%d running=%v got=%s", started, running, got)
	}

	// B1：在线 setSystemProxy(true) 遇第三方代理时拒绝覆盖，保持第三方代理原值
	running = true
	sysProxy = "127.0.0.1:10809"
	got = v.api(409, "POST", "/api/switch", `{"system_proxy":true}`)
	if sysProxy != "127.0.0.1:10809" || !strings.Contains(got, `"code":"other_proxy"`) {
		t.Fatalf("B1 在线开启系统代理不得覆盖第三方代理：sys=%q got=%s", sysProxy, got)
	}
	sysProxy = ""

	// M6-a：setTun 修改运行内核后若 keep() 落盘失败，必须立即回滚运行内核 tun.enable
	tunOn = false
	v.switcher.keepFn = func(section, key, value string) error {
		return errors.New("disk full")
	}
	v.api(500, "POST", "/api/switch", `{"tun":true}`)
	v.switcher.keepFn = nil
	if tunOn {
		t.Fatal("M6-a keep() 写盘失败后未回滚运行内核 tun.enable")
	}

	// M6-b：toggleTun(true) 若写 Settings.Way 失败，必须一并回滚运行内核 TUN、config.yaml 与 Way
	tunOn = false
	_ = v.settings.Update(func(x *Settings) { x.Way = waySystem })
	v.switcher.settingsFn = func(func(*Settings)) error {
		return errors.New("settings locked")
	}
	v.api(500, "POST", "/api/switch", `{"tun":true}`)
	v.switcher.settingsFn = nil
	if tunOn || v.settings.Get().Way != waySystem || parseConf(v.paths.configText()).scalarIn("tun", "enable") != "false" {
		t.Fatalf("M6-b 写 Settings.Way 失败后未完整回滚：tun=%v way=%q disk=%q", tunOn, v.settings.Get().Way, parseConf(v.paths.configText()).scalarIn("tun", "enable"))
	}

	// M6-c：原 DNSGuard == "custom"，组合请求 {"dns_guard":true,"system_proxy":true} 下游失败时必须完整还原原自定义 DNS 配置与 strict-route
	if v.switcher.dnsGuard() != "custom" {
		t.Fatalf("前置条件应为 custom DNS，got=%q", v.switcher.dnsGuard())
	}
	failSysSet = true
	v.api(500, "POST", "/api/switch", `{"dns_guard":true,"system_proxy":true}`)
	failSysSet = false
	if v.paths.configText() != customConfig || strictRoute || v.switcher.dnsGuard() != "custom" {
		t.Fatalf("M6-c custom DNS 事务回滚不完整：strict=%v guard=%q text=%q", strictRoute, v.switcher.dnsGuard(), v.paths.configText())
	}
}
