package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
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

	// 合法 8 套配色与 2 个旧 ID 规范化
	for in, want := range map[string]string{
		"mist-atlas":       "mist-atlas",
		"terracotta-pine":  "terracotta-pine",
		"wisteria-sakura":  "wisteria-sakura",
		"sunset-lotus":     "sunset-lotus",
		"ginkgo-osmanthus": "ginkgo-osmanthus",
		"amber-sand":       "amber-sand",
		"mother-of-pearl":  "mother-of-pearl",
		"transit-classic":  "transit-classic",
		"celadon-bamboo":   "wisteria-sakura",
		"tundra-sand":      "amber-sand",
	} {
		raw := v.api(200, "PATCH", "/api/settings", `{"palette":"`+in+`"}`)
		var out settingsView
		_ = json.Unmarshal([]byte(raw), &out)
		if out.Palette != want || v.settings.Get().Palette != want {
			t.Fatalf("palette %q → view=%q store=%q，应为 %q", in, out.Palette, v.settings.Get().Palette, want)
		}
	}

	for _, thm := range []string{"auto", "light", "dark"} {
		raw := v.api(200, "PATCH", "/api/settings", `{"theme":"`+thm+`"}`)
		var out settingsView
		_ = json.Unmarshal([]byte(raw), &out)
		if out.Theme != thm || v.settings.Get().Theme != thm {
			t.Fatalf("theme %q → view=%q store=%q", thm, out.Theme, v.settings.Get().Theme)
		}
	}

	// 持久化到 data/settings.json，重新打开可读回
	reopened := openSettings(v.paths).Get()
	if reopened.Palette != "amber-sand" && reopened.Palette == "" {
		t.Fatalf("settings.json 未持久化 palette：%+v", reopened)
	}
	if reopened.Theme != "dark" {
		t.Fatalf("settings.json 未持久化 theme：%+v", reopened)
	}

	// 非法配色与非法明暗必须返回 400 且不污染已存值
	before := v.settings.Get()
	for _, bad := range []string{
		`{"palette":""}`,
		`{"palette":"mint-green"}`,
		`{"palette":"neon-blue"}`,
		`{"theme":""}`,
		`{"theme":"sepia"}`,
	} {
		v.api(400, "PATCH", "/api/settings", bad)
	}
	after := v.settings.Get()
	if after.Palette != before.Palette || after.Theme != before.Theme {
		t.Fatalf("非法请求污染了设置：before=%+v after=%+v", before, after)
	}
}
