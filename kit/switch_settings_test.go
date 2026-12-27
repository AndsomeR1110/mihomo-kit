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

// txKernel：带 GLOBAL / 默认出口分组、可注入失败的假内核，专测切换事务的回滚与归属复核
type txKernel struct {
	running     bool
	tunOn       bool
	strictRoute bool
	mode        string
	globalNow   string
	started     int

	failGlobalRestore bool // PUT /proxies/GLOBAL 想改回 DIRECT 时失败
	failReload        bool // PUT /configs 失败
	failStrictPatch   bool // 带 strict-route 的 PATCH 失败
	ignoreStrict      bool // PATCH 成功但内核实际没换 strict-route
}

func resp(code int, body string) *http.Response {
	return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}
}

func boolStr(b bool) string { return map[bool]string{true: "true", false: "false"}[b] }

func (k *txKernel) install(t *testing.T, v *v3Rig) {
	t.Helper()
	v.switcher.startSvc = func(Paths) error {
		k.started++
		k.running = true
		k.tunOn = parseConf(v.paths.configText()).scalarIn("tun", "enable") == "true"
		return nil
	}
	v.switcher.flush = func() {}
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if !k.running {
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
			return resp(200, `{"version":"v1.19"}`), nil
		case "GET /configs":
			return resp(200, `{"mode":"`+k.mode+`","mixed-port":7898,"tun":{"enable":`+boolStr(k.tunOn)+`,"strict-route":`+boolStr(k.strictRoute)+`}}`), nil
		case "PATCH /configs":
			var patch struct {
				Mode string `json:"mode"`
				Tun  *struct {
					Enable      *bool `json:"enable"`
					StrictRoute *bool `json:"strict-route"`
				} `json:"tun"`
			}
			_ = json.Unmarshal([]byte(body), &patch)
			if patch.Tun != nil && patch.Tun.StrictRoute != nil && k.failStrictPatch {
				return resp(500, `{"message":"strict denied"}`), nil
			}
			if patch.Mode != "" {
				k.mode = patch.Mode
			}
			if patch.Tun != nil {
				if patch.Tun.Enable != nil {
					k.tunOn = *patch.Tun.Enable
				}
				if patch.Tun.StrictRoute != nil && !k.ignoreStrict {
					k.strictRoute = *patch.Tun.StrictRoute
				}
			}
			return resp(204, ""), nil
		case "PUT /configs":
			if k.failReload {
				return resp(500, `{"message":"reload denied"}`), nil
			}
			return resp(204, ""), nil
		case "GET /rules":
			return resp(200, `{"rules":[{"type":"Match","proxy":"默认出口"}]}`), nil
		case "GET /providers/proxies":
			return resp(200, `{"providers":{}}`), nil
		case "GET /proxies":
			return resp(200, `{"proxies":{"GLOBAL":{"type":"Selector","now":"`+k.globalNow+`","all":["DIRECT","默认出口"]},`+
				`"默认出口":{"type":"Selector","now":"HK-1","all":["HK-1","DIRECT"]},"HK-1":{"type":"Vless"}}}`), nil
		case "PUT /proxies/GLOBAL":
			var in struct{ Name string }
			_ = json.Unmarshal([]byte(body), &in)
			if k.failGlobalRestore && in.Name == "DIRECT" {
				return resp(500, `{"message":"global locked"}`), nil
			}
			k.globalNow = in.Name
			return resp(204, ""), nil
		default:
			return resp(200, `{}`), nil
		}
	})
}

// B1：setSystemProxy 写入后 settings 落盘失败，回滚前必须复核归属，绝不清掉中途接管的第三方代理
func TestSetSystemProxyRollbackRespectsTakeover(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: false\nrules:\n  - MATCH,DIRECT\n")
	k := &txKernel{running: true, mode: "rule", globalNow: "DIRECT"}
	k.install(t, v)

	sysProxy := ""
	sets := []string{}
	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error { sysProxy = addr; sets = append(sets, addr); return nil }

	// 1. 初始空 → 写入套件代理 → 第三方接管 → settings.Update 失败：第三方代理必须原样保留
	v.switcher.settingsFn = func(func(*Settings)) error {
		if sysProxy != "127.0.0.1:7898" {
			t.Fatalf("settings 写入前系统代理应为套件代理，got=%q", sysProxy)
		}
		sysProxy = "127.0.0.1:10809" // 第三方代理在这一刻接管
		return errors.New("settings locked")
	}
	err := v.switcher.setSystemProxy(true)
	v.switcher.settingsFn = nil
	if err == nil || !strings.Contains(err.Error(), "settings locked") {
		t.Fatalf("settings 失败应原样上报：%v", err)
	}
	if sysProxy != "127.0.0.1:10809" {
		t.Fatalf("B1 回滚误清了第三方代理：sys=%q sets=%v", sysProxy, sets)
	}
	if len(sets) != 1 {
		t.Fatalf("B1 第三方接管后不应再写系统代理：sets=%v", sets)
	}

	// 2. 无人接管时仍正常回滚到写入前的空值
	sysProxy, sets = "", nil
	v.switcher.settingsFn = func(func(*Settings)) error { return errors.New("settings locked") }
	err = v.switcher.setSystemProxy(true)
	v.switcher.settingsFn = nil
	if err == nil || sysProxy != "" || len(sets) != 2 {
		t.Fatalf("无人接管时应回滚为空：err=%v sys=%q sets=%v", err, sysProxy, sets)
	}

	// 3. 关闭方向：写空后第三方接管 → 不得把套件代理写回去覆盖第三方
	sysProxy, sets = "127.0.0.1:7898", nil
	v.switcher.settingsFn = func(func(*Settings)) error {
		sysProxy = "127.0.0.1:10809"
		return errors.New("settings locked")
	}
	_ = v.switcher.setSystemProxy(false)
	v.switcher.settingsFn = nil
	if sysProxy != "127.0.0.1:10809" || len(sets) != 1 {
		t.Fatalf("关闭方向回滚不得覆盖第三方：sys=%q sets=%v", sysProxy, sets)
	}

	// 4. 写回本身失败必须一并纳入返回错误
	sysProxy, sets = "", nil
	failWrite := false
	v.switcher.sysSet = func(addr string) error {
		if failWrite {
			return errors.New("registry denied")
		}
		sysProxy = addr
		return nil
	}
	v.switcher.settingsFn = func(func(*Settings)) error { failWrite = true; return errors.New("settings locked") }
	err = v.switcher.setSystemProxy(true)
	v.switcher.settingsFn = nil
	if err == nil || !strings.Contains(err.Error(), "settings locked") || !strings.Contains(err.Error(), "registry denied") || !strings.Contains(err.Error(), "回滚未完成") {
		t.Fatalf("写回失败必须纳入返回错误：%v", err)
	}

	// 5. 复核读取失败：不写回，并在错误里说明未回滚
	sysProxy = ""
	failWrite = false
	readFail := false
	v.switcher.sysGet = func() (string, error) {
		if readFail {
			return "", errors.New("registry read denied")
		}
		return sysProxy, nil
	}
	v.switcher.settingsFn = func(func(*Settings)) error { readFail = true; return errors.New("settings locked") }
	err = v.switcher.setSystemProxy(true)
	v.switcher.settingsFn = nil
	if err == nil || !strings.Contains(err.Error(), "registry read denied") || sysProxy != "127.0.0.1:7898" {
		t.Fatalf("复核读取失败时不应盲写并须上报：err=%v sys=%q", err, sysProxy)
	}
}

// N3：内核停机且第三方代理接管时，明确要求开启系统代理的请求必须直接 409，绝不拉起内核
func TestSwitchStoppedOtherProxyPrecheck(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: true\nrules:\n  - MATCH,DIRECT\n")
	k := &txKernel{running: false, mode: "rule", globalNow: "DIRECT"}
	k.install(t, v)
	sysProxy := "127.0.0.1:10809"
	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error { sysProxy = addr; return nil }

	for _, body := range []string{
		`{"system_proxy":true}`,
		`{"on":true,"way":"system"}`,
		`{"tun":false,"system_proxy":true}`,
	} {
		got := v.api(409, "POST", "/api/switch", body)
		if !strings.Contains(got, `"code":"other_proxy"`) {
			t.Fatalf("%s 应返回 other_proxy：%s", body, got)
		}
		if k.started != 0 || k.running || k.tunOn {
			t.Fatalf("%s 停机预检失败却拉起了内核：started=%d running=%v tun=%v", body, k.started, k.running, k.tunOn)
		}
		if sysProxy != "127.0.0.1:10809" {
			t.Fatalf("%s 不得触碰第三方代理：sys=%q", body, sysProxy)
		}
		if parseConf(v.paths.configText()).scalarIn("tun", "enable") != "true" {
			t.Fatalf("%s 预检失败不得改写磁盘 tun.enable", body)
		}
	}

	// settings 里 way=system，{"on":true} 同样要先预检
	_ = v.settings.Update(func(x *Settings) { x.Way = waySystem })
	v.api(409, "POST", "/api/switch", `{"on":true}`)
	if k.started != 0 || k.running {
		t.Fatalf("way=system 的 on:true 预检失败却拉起了内核：started=%d", k.started)
	}

	// 只是记住 way=system（代理没开）不做系统代理写入，不受预检影响
	_ = v.settings.Update(func(x *Settings) { x.Way = wayTun })
	v.api(200, "POST", "/api/switch", `{"way":"system"}`)
	if k.started != 0 || v.settings.Get().Way != waySystem {
		t.Fatalf("停机只换 way 不应启动内核且应记住：started=%d way=%q", k.started, v.settings.Get().Way)
	}

	// 在线且 TUN 开着时切 way:system：同样先 409，TUN 不被关、Way 不被改
	_ = v.settings.Update(func(x *Settings) { x.Way = wayTun })
	k.running, k.tunOn = true, true
	v.api(409, "POST", "/api/switch", `{"way":"system"}`)
	if !k.tunOn || v.settings.Get().Way != wayTun || sysProxy != "127.0.0.1:10809" {
		t.Fatalf("在线切 way:system 预检失败后状态被改：tun=%v way=%q sys=%q", k.tunOn, v.settings.Get().Way, sysProxy)
	}
}

// M6：setMode("global") 回滚恢复 GLOBAL 原选择；回滚失败要写进返回的错误里
func TestSwitchModeGlobalRollbackAndErrors(t *testing.T) {
	v := newV3Rig(t)
	write(t, v.paths.Root, "config/config.yaml", "mode: rule\nmixed-port: 7898\ntun:\n  enable: false\nrules:\n  - MATCH,默认出口\n")
	k := &txKernel{running: true, mode: "rule", globalNow: "DIRECT"}
	k.install(t, v)
	sysProxy := ""
	failSysSet := false
	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(addr string) error {
		if failSysSet {
			return errors.New("sysproxy denied")
		}
		sysProxy = addr
		return nil
	}

	// 1. setMode 自身落盘失败：模式和 GLOBAL 都退回
	v.switcher.keepFn = func(section, key, value string) error { return errors.New("disk full") }
	err := v.switcher.setMode("global")
	v.switcher.keepFn = nil
	if err == nil || k.mode != "rule" || k.globalNow != "DIRECT" {
		t.Fatalf("setMode 落盘失败未回滚：err=%v mode=%q global=%q", err, k.mode, k.globalNow)
	}

	// 2. 组合请求下游失败：API 回滚栈把模式和 GLOBAL 一起退回
	failSysSet = true
	v.api(500, "POST", "/api/switch", `{"mode":"global","system_proxy":true}`)
	failSysSet = false
	if k.mode != "rule" || k.globalNow != "DIRECT" {
		t.Fatalf("组合请求失败后 GLOBAL / 模式未恢复：mode=%q global=%q", k.mode, k.globalNow)
	}

	// 3. 成功路径：全局模式下 GLOBAL 跟着默认出口
	v.api(200, "POST", "/api/switch", `{"mode":"global"}`)
	if k.mode != "global" || k.globalNow != "默认出口" {
		t.Fatalf("切全局后 GLOBAL 应指向默认出口：mode=%q global=%q", k.mode, k.globalNow)
	}

	// 4. 回滚自身失败：错误消息必须带上回滚失败原因，不再静默吞掉
	v.api(200, "POST", "/api/switch", `{"mode":"rule"}`)
	k.globalNow = "DIRECT"
	k.failGlobalRestore = true
	failSysSet = true
	got := v.api(500, "POST", "/api/switch", `{"mode":"global","system_proxy":true}`)
	failSysSet, k.failGlobalRestore = false, false
	if !strings.Contains(got, "sysproxy denied") || !strings.Contains(got, "回滚未完成") || !strings.Contains(got, "GLOBAL") {
		t.Fatalf("回滚失败必须上报：%s", got)
	}
	if k.mode != "rule" {
		t.Fatalf("GLOBAL 回滚失败不应影响模式回滚：mode=%q", k.mode)
	}

	// 5. setMode 落盘失败且 GLOBAL 恢复失败：错误里同时带上两者
	k.globalNow = "DIRECT"
	k.failGlobalRestore = true
	v.switcher.keepFn = func(section, key, value string) error { return errors.New("disk full") }
	err = v.switcher.setMode("global")
	v.switcher.keepFn, k.failGlobalRestore = nil, false
	if err == nil || !strings.Contains(err.Error(), "disk full") || !strings.Contains(err.Error(), "global locked") {
		t.Fatalf("setMode 回滚失败必须附在错误里：%v", err)
	}
}

// M6：restoreConfigSnapshot 不得吞掉 reload / strict-route 恢复错误，并在恢复后核对结果
func TestRestoreConfigSnapshotReportsErrors(t *testing.T) {
	v := newV3Rig(t)
	installTestChecker(t, v.App)
	for _, f := range []string{"on.yaml", "off.yaml"} {
		b, err := os.ReadFile("../config/dns/" + f)
		if err != nil {
			t.Fatal(err)
		}
		write(t, v.paths.Root, "config/dns/"+f, string(b))
	}
	orig := "mode: rule\nmixed-port: 7898\ndns:\n  enable: true\n  nameserver:\n    - 9.9.9.9\ntun:\n  enable: true\n  strict-route: false\nrules:\n  - MATCH,DIRECT\n"
	changed := strings.Replace(orig, "9.9.9.9", "1.1.1.1", 1)
	k := &txKernel{running: true, mode: "rule", globalNow: "DIRECT", tunOn: true}
	k.install(t, v)
	prev := kernelConfigs{}
	prev.Tun.Enable, prev.Tun.StrictRoute = true, false

	// 1. 正常恢复：文件、TUN、strict-route 都回到原样
	write(t, v.paths.Root, "config/config.yaml", changed)
	k.strictRoute = true
	if err := v.switcher.restoreConfigSnapshot(orig, prev, true); err != nil {
		t.Fatalf("正常恢复不应报错：%v", err)
	}
	if v.paths.configText() != orig || k.strictRoute {
		t.Fatalf("恢复不完整：strict=%v", k.strictRoute)
	}

	// 2. reload 失败必须上报
	write(t, v.paths.Root, "config/config.yaml", changed)
	k.failReload = true
	err := v.switcher.restoreConfigSnapshot(orig, prev, true)
	k.failReload = false
	if err == nil || !strings.Contains(err.Error(), "重新加载") {
		t.Fatalf("reload 失败被吞掉：%v", err)
	}
	if v.paths.configText() != orig {
		t.Fatal("reload 失败时文件仍应写回原配置")
	}

	// 3. strict-route PATCH 失败必须上报
	write(t, v.paths.Root, "config/config.yaml", changed)
	k.strictRoute = true
	k.failStrictPatch = true
	err = v.switcher.restoreConfigSnapshot(orig, prev, true)
	k.failStrictPatch = false
	if err == nil || !strings.Contains(err.Error(), "strict-route") {
		t.Fatalf("strict-route 恢复失败被吞掉：%v", err)
	}

	// 4. PATCH 返回成功但内核实际没换：恢复后核对发现不一致必须上报
	write(t, v.paths.Root, "config/config.yaml", changed)
	k.strictRoute = true
	k.ignoreStrict = true
	err = v.switcher.restoreConfigSnapshot(orig, prev, true)
	k.ignoreStrict = false
	if err == nil || !strings.Contains(err.Error(), "不一致") {
		t.Fatalf("恢复后核对未发现 strict-route 不一致：%v", err)
	}

	// 5. API 层 custom DNS 回滚中 reload 失败：错误消息带上回滚失败
	write(t, v.paths.Root, "config/config.yaml", orig)
	k.strictRoute, k.tunOn = false, true
	sysProxy := ""
	v.switcher.sysGet = func() (string, error) { return sysProxy, nil }
	v.switcher.sysSet = func(string) error { return errors.New("sysproxy denied") }
	reloads := 0
	base := v.kernel.http.Transport
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if r.Method == "PUT" && r.URL.Path == "/configs" {
			reloads++
			if reloads > 1 { // 第一次是打开防泄露的热加载，之后的是回滚
				return resp(500, `{"message":"reload denied"}`), nil
			}
		}
		return base.RoundTrip(r)
	})
	got := v.api(500, "POST", "/api/switch", `{"dns_guard":true,"system_proxy":true}`)
	v.kernel.http.Transport = base
	if !strings.Contains(got, "sysproxy denied") || !strings.Contains(got, "回滚未完成") {
		t.Fatalf("API 回滚中 reload 失败必须上报：%s", got)
	}
	if v.paths.configText() != orig {
		t.Fatal("API 回滚仍应写回原自定义 DNS 配置")
	}
}
