package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// 将测试程序复制到临时套件目录充当 mihomo -t，不依赖本机内核或联网。
// 只有 Changer.check 在子进程中传入完整参数时才走此分支。
func TestMain(m *testing.M) {
	if len(os.Args) == 6 && os.Args[1] == "-t" && os.Args[2] == "-d" && os.Args[4] == "-f" && os.Args[5] == os.Getenv("KIT_TEST_CANDIDATE") {
		b, err := os.ReadFile(os.Args[5])
		if err != nil || len(b) == 0 || strings.Contains(string(b), "# reject") || (strings.Contains(string(b), "# require A") && !strings.Contains(string(b), "  A:")) {
			fmt.Println(`level=error msg="invalid https://example.invalid/SECRET"`)
			os.Exit(1)
		}
		fmt.Println("test is successful")
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func installTestChecker(t *testing.T, a *App) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	if err = copyFile(exe, a.paths.Kernel(), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("KIT_TEST_CANDIDATE", a.paths.join("data", "candidate.yaml"))
}

type v3Transport func(*http.Request) (*http.Response, error)

func (fn v3Transport) RoundTrip(r *http.Request) (*http.Response, error) { return fn(r) }

type v3Rig struct {
	*App
	t       *testing.T
	calls   []string
	reply   map[string]string
	offline bool
}

const v3Config = `mode: rule
mixed-port: 7898
proxy-providers:
  A:  # 备注
    type: http
    url: 'https://user:SECRET@sub.example:8443/sub/SECRET?token=SECRET'   # 地址
    interval: 3600   # 秒
    health-check:
      url: https://test.example/generate_204
      interval: 600
  # >>> imported-providers >>>
  'B,C': {type: http, health-check: {url: https://health.example/, interval: 99}, url: "https://b.example/SECRET?a=1,2"} # B
  file: {type: file, path: foo}
  # <<< imported-providers <<<
proxy-groups:
  - name: 全部
    use: [A, 'B,C', file]  # 引用
    proxies: [A, DIRECT]
  - name: 其他
    use:  # 唯一
      - 'A'  # 注释
  - {name: 内联, use: ["B,C", A], filter: 'use: [A]'}
rules:
  - MATCH,DIRECT
`

func newV3Rig(t *testing.T) *v3Rig {
	t.Helper()
	v := &v3Rig{App: testApp(t), t: t, reply: map[string]string{
		"GET /version":           `{"version":"v3"}`,
		"GET /configs":           `{"mode":"Global","allow-lan":true,"mixed-port":1234,"tun":{"enable":true}}`,
		"GET /connections":       `{"connections":[{"id":"c/a ?","metadata":{"host":"example.test"}}]}`,
		"GET /providers/proxies": `{"providers":{"file":{"vehicleType":"File"},"B,C":{"vehicleType":"http"},"A":{"vehicleType":"HTTP","updatedAt":"2026-01-01T00:00:00Z","proxies":[{},{}]}}}`,
		"GET /providers/rules":   `{"providers":{"z":{"vehicleType":"File"},"b":{"vehicleType":"HTTP"},"a":{"vehicleType":"HTTP","behavior":"domain","format":"mrs","ruleCount":9,"updatedAt":"2026-02-01T00:00:00Z"}}}`,
	}}
	write(t, v.paths.Root, "config/config.yaml", v3Config)
	v.kernel.http.Transport = v3Transport(func(r *http.Request) (*http.Response, error) {
		if v.offline {
			return nil, errors.New("offline")
		}
		key := r.Method + " " + r.URL.RequestURI()
		if r.Body != nil {
			data, err := io.ReadAll(r.Body)
			r.Body.Close()
			if err != nil {
				t.Fatal(err)
			}
			key += " " + string(data)
		}
		v.calls = append(v.calls, key)
		body := v.reply[key]
		status := 200
		if strings.HasPrefix(body, "!") {
			status, body = 502, body[1:]
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})
	return v
}

func (v *v3Rig) api(code int, method, path, body string) string {
	v.t.Helper()
	req := httptest.NewRequest(method, "http://127.0.0.1"+path, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+v.token)
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	w := httptest.NewRecorder()
	v.handler().ServeHTTP(w, req)
	got := strings.TrimSpace(w.Body.String())
	if strings.Contains(got, "SECRET") {
		v.t.Fatalf("%s %s 泄露令牌", method, path)
	}
	if w.Code != code || !json.Valid(w.Body.Bytes()) {
		v.t.Fatalf("%s %s: HTTP %d want %d: %s", method, path, w.Code, code, got)
	}
	return got
}

func (v *v3Rig) checkCalls(want ...string) {
	v.t.Helper()
	if !reflect.DeepEqual(v.calls, want) {
		v.t.Fatalf("内核调用 %v，应为 %v", v.calls, want)
	}
	v.calls = nil
}

func TestV3Connections(t *testing.T) {
	v := newV3Rig(t)
	if !strings.Contains(v.api(200, "GET", "/api/connections", ""), `"id":"c/a ?"`) {
		t.Fatal("缺少连接 ID")
	}
	if v.api(200, "DELETE", "/api/connections?id=+c%2Fa+%3F+", "") != `{"closed":"one","id":"c/a ?","ok":true}` {
		t.Fatal("单条")
	}
	if v.api(200, "DELETE", "/api/connections", "") != `{"closed":"all","ok":true}` {
		t.Fatal("全部")
	}
	v.api(400, "DELETE", "/api/connections?id=a&id=b", "")
	v.api(400, "DELETE", "/api/connections?id=+", "")
	v.checkCalls("GET /connections", "DELETE /connections/c%2Fa%20%3F", "DELETE /connections")
}

// 每条连接带上分类，网页按它上色；旧字段一个不少
func TestV4ConnectionCategory(t *testing.T) {
	v := newV3Rig(t)
	v.reply["GET /connections"] = `{"connections":[
		{"id":"a","metadata":{"host":"rr1.googlevideo.com","process":"chrome.exe"},"rule":"RuleSet","rulePayload":"youtube","chains":["香港 01","香港组"],"upload":1,"download":9},
		{"id":"b","metadata":{"host":"claude.ai"},"download":8},
		{"id":"c","metadata":{"destinationIP":"1.1.1.1"},"download":7},
		{"id":"d","metadata":{"host":"example.test"},"download":6}]}`
	var got struct {
		Total       int
		Connections []map[string]any
	}
	data := v.api(200, "GET", "/api/connections", "")
	if err := json.Unmarshal([]byte(data), &got); err != nil || got.Total != 4 || len(got.Connections) != 4 {
		t.Fatal(data)
	}
	for i, want := range [][2]string{{"YouTube", "video"}, {"Claude", "ai"}, {"只有 IP 的连接", "ip"}, {"其他网站", "other"}} {
		if c := got.Connections[i]; c["service"] != want[0] || c["category"] != want[1] {
			t.Errorf("第 %d 条是 %v / %v，应为 %v", i+1, c["service"], c["category"], want)
		}
	}
	first := got.Connections[0]
	if first["id"] != "a" || first["host"] != "rr1.googlevideo.com" || first["app"] != "Chrome" || first["rule"] != "RuleSet,youtube" || first["up"] != 1.0 || first["down"] != 9.0 {
		t.Error(data)
	}
	if chain := []any{"香港组", "香港 01"}; !reflect.DeepEqual(first["chain"], chain) {
		t.Errorf("链路 %v，应为 %v", first["chain"], chain)
	}
}

func TestV3ConfProviders(t *testing.T) {
	c := parseConf("\ufeff" + strings.ReplaceAll(v3Config, "\n", "\r\n"))
	ps, err := c.providers()
	if err != nil || len(ps) != 3 || ps[0].name != "A" || ps[0].interval != 3600 || ps[1].name != "B,C" || ps[1].url != "https://b.example/SECRET?a=1,2" || ps[1].interval != 0 || ps[2].kind != "file" {
		t.Fatal("读取订阅", err)
	}
	n := 300
	if err = c.editProvider(ps[0], "新 A", "https://x.example/one?a=1&b=2", &n); err != nil {
		t.Fatal(err)
	}
	check := func(parts ...string) {
		t.Helper()
		for _, p := range parts {
			if !strings.Contains(c.String(), p) {
				t.Fatalf("缺少 %q", p)
			}
		}
	}
	check("\ufeffmode: rule\r\n", "  新 A:  # 备注", "url: 'https://x.example/one?a=1&b=2'   # 地址", "interval: 300   # 秒", "interval: 600", "use: [新 A, 'B,C', file]  # 引用", "- 新 A  # 注释", `use: ["B,C", 新 A]`, "filter: 'use: [A]'", "proxies: [A, DIRECT]")
	ps, err = c.providers()
	if err != nil {
		t.Fatal(err)
	}
	n = 604800
	if err = c.editProvider(ps[1], "B", "http://b.example/new,2", &n); err != nil {
		t.Fatal(err)
	}
	check("B: {type: http, health-check: {url: https://health.example/, interval: 99}, url: 'http://b.example/new,2', interval: 604800} # B", "use: [新 A, B, file]", "use: [B, 新 A]")
	for _, name := range []string{"新 A", "B", "file"} {
		ps, i, err := c.findProvider(name)
		if err != nil {
			t.Fatal(err)
		}
		if err = c.deleteProvider(ps, i); err != nil {
			t.Fatal(err)
		}
	}
	check("proxy-providers: {}", "  # >>> imported-providers >>>", "  # <<< imported-providers <<<", "use: []  # 唯一", "use: []  # 引用", "use: [], filter: 'use: [A]'", "proxies: [A, DIRECT]")
	c = parseConf("proxy-providers: {x: {type: http}, y: {type: file}}\nproxy-groups: [{name: g, use: [x,y]}]\n")
	ps, i, err := c.findProvider("x")
	if err != nil {
		t.Fatal(err)
	}
	if err = c.editProvider(ps[i], "a,b", "https://x.example/", &n); err != nil {
		t.Fatal(err)
	}
	check("use: ['a,b',y]", "url: 'https://x.example/', interval: 604800")
	ps, i, err = c.findProvider("a,b")
	if err != nil {
		t.Fatal(err)
	}
	if err = c.deleteProvider(ps, i); err != nil {
		t.Fatal(err)
	}
	check("proxy-providers: {y: {type: file}}", "use: [y]")
}

func TestV3Subscriptions(t *testing.T) {
	v := newV3Rig(t)
	v.quota.subs["A"] = &subState{id: "A", title: "账户", page: "https://members.example/", known: true, used: 9, total: 20, at: time.Unix(1000, 0), err: "访问 https://s.example/SECRET 失败"}
	v.quota.subs["B,C"] = &subState{id: "B,C", title: "https://s.example/SECRET", page: "https://b.example/SECRET?a=1,2"}
	for _, online := range []bool{true, false} {
		v.offline = !online
		var got struct {
			Running       bool `json:"kernel_running"`
			Subscriptions []map[string]any
		}
		data := v.api(200, "GET", "/api/subscriptions", "")
		if err := json.Unmarshal([]byte(data), &got); err != nil || got.Running != online || len(got.Subscriptions) != 3 {
			t.Fatal(data)
		}
		p, b, f := got.Subscriptions[0], got.Subscriptions[1], got.Subscriptions[2]
		if len(p) != 17 || p["title"] != "账户" || p["name"] != "A" || p["url_host"] != "https://sub.example:8443/•••" || p["interval"] != 3600.0 || p["left"] != 11.0 || p["page"] != "https://members.example/" || b["name"] != "B,C" || b["page"] != "" || f["title"] != "file" || f["level"] != "unknown" {
			t.Fatal(data)
		}
		if online && (p["count"] != 2.0 || p["vehicle_type"] != "HTTP" || p["updated_at"] != "2026-01-01T00:00:00Z") || !online && (p["count"] != 0.0 || p["updated_at"] != "") {
			t.Fatal(data)
		}
	}
	v.api(200, "GET", "/api/config", "")
	v.api(200, "GET", "/api/quota", "")
	for _, conf := range []string{
		`"proxy-providers": {A: {type: http, url: https://x/SECRET}}`,
		"proxy-providers: {}\nproxy-providers:\n  s: {url: https://x/SECRET}\n",
		`proxy-providers: {s: {type: http, "url": "https://x/generate_204?token=SECRET"}}`,
		"proxy-providers:\n  s:\n    url: >\n      https://x/SECRET\n",
		"proxy-providers:\n  s: {url: 'https://x/it''s-SECRET'}\n",
	} {
		if strings.Contains(maskConfig(conf), "SECRET") {
			t.Error("配置泄露令牌")
		}
	}
}

func TestV3ProviderUpdates(t *testing.T) {
	for _, kind := range []string{"proxies", "rules"} {
		t.Run(kind, func(t *testing.T) {
			v := newV3Rig(t)
			path, a, b := "/api/subscriptions/update", "A", "B%2CC"
			if kind == "rules" {
				path, a, b = "/api/providers/rules/update", "a", "b"
			}
			get, put := "GET /providers/"+kind, "PUT /providers/"+kind+"/"
			if got := v.api(200, "POST", path, `{"name":"a/b ?"}`); got != `{"failed":[],"ok":true,"updated":["a/b ?"]}` {
				t.Fatal(got)
			}
			v.checkCalls(put + "a%2Fb%20%3F")
			if got := v.api(200, "POST", path, "{}"); !strings.Contains(got, `"ok":true`) {
				t.Fatal(got)
			}
			v.checkCalls(get, put+a, put+b)
			v.reply[put+a] = `!{"message":"error https://sub.example/SECRET"}`
			if got := v.api(200, "POST", path, ""); !strings.Contains(got, `"ok":false`) || !strings.Contains(got, "链接已隐藏") || strings.Contains(got, `"updated":[]`) {
				t.Fatal(got)
			}
			v.checkCalls(get, put+a, put+b)
			if got := v.api(200, "POST", path, `{"name":"`+a+`"}`); !strings.Contains(got, `"ok":false,"updated":[]`) {
				t.Fatal(got)
			}
			v.checkCalls(put + a)
			if (len(v.quota.wake) > 0) != (kind == "proxies") {
				t.Error("余量刷新")
			}
		})
	}
}

func TestV3Validation(t *testing.T) {
	v := newV3Rig(t)
	const path = "/api/subscriptions"
	for _, body := range []string{
		"{}", `{"name":"A","url":"ftp://sub.example/SECRET"}`, `{"name":"A","url":"https://:42/a"}`,
		`{"name":"A","url":"https://x/SECRET\nfoo"}`, `{"name":"A","url":"https://x/ a"}`,
		`{"name":"A","interval":299}`, `{"name":"A","interval":604801}`,
		`{"name":"A","new_name":""}`, `{"name":"A","new_name":"a\nb"}`, `{"name":"A","new_name":"a'b"}`,
		`{"name":"A","new_name":"` + strings.Repeat("甲", 65) + `"}`,
	} {
		v.api(400, "PATCH", path, body)
	}
	v.api(409, "PATCH", path, `{"name":"A","new_name":"B,C"}`)
	v.api(404, "PATCH", path, `{"name":"missing"}`)
	v.api(400, "DELETE", path, "")
	v.api(404, "DELETE", path+"?name=missing", "")
	if got := v.api(200, "PATCH", path, `{"name":"A","new_name":"A","interval":3600,"url":""}`); got != `{"changed":false,"name":"A","ok":true}` {
		t.Fatal(got)
	}
	if v.paths.configText() != v3Config {
		t.Fatal("配置被改动")
	}
	for _, bad := range []string{
		"proxy-providers:\n  A: {type: http,\n    url: https://x/SECRET}\n",
		"proxy-providers:\n  A: *defaults\n",
		"proxy-providers:\n  A: {type: file, type: http}\n",
		v3Config + "proxy-providers: {}\n",
		strings.Replace(v3Config, "[A, 'B,C', file]", "*alias", 1),
		strings.Replace(v3Config, "[A, 'B,C', file]", "[A,\n      file]", 1),
	} {
		write(t, v.paths.Root, "config/config.yaml", bad)
		v.api(422, "DELETE", path+"?name=A", "")
		if v.paths.configText() != bad {
			t.Fatal("复杂配置不应修改")
		}
	}
	v.checkCalls()
}

func TestV3EditDeleteUndo(t *testing.T) {
	v := newV3Rig(t)
	installTestChecker(t, v.App)
	var logs bytes.Buffer
	old := log.Writer()
	log.SetOutput(&logs)
	defer log.SetOutput(old)
	const path = "/api/subscriptions"
	if got := v.api(200, "PATCH", path, `{"name":"A","new_name":"主","url":"https://x.example/SECRET?token=SECRET","interval":300}`); got != `{"changed":true,"name":"主","ok":true}` {
		t.Fatal(got)
	}
	after := v.paths.configText()
	if !strings.Contains(after, "use: [主, 'B,C', file]") || !strings.Contains(after, "https://x.example/SECRET?token=SECRET") || !strings.Contains(after, "interval: 300") || len(v.quota.wake) == 0 {
		t.Fatal("订阅修改未生效")
	}
	v.api(200, "GET", "/api/config", "")
	v.api(200, "GET", "/api/changes", "")
	if got := v.api(200, "DELETE", path+"?name=主", ""); got != `{"deleted":"主","ok":true}` || strings.Contains(v.paths.configText(), "主") {
		t.Fatal(got)
	}
	v.api(200, "POST", "/api/undo", "")
	if v.paths.configText() != after {
		t.Fatal("删除撤销失败")
	}
	v.api(200, "PATCH", "/api/kernel", `{"allow_lan":false}`)
	v.api(200, "POST", "/api/undo", "")
	if v.paths.configText() != "allow-lan: false\n"+v3Config {
		t.Fatal("撤销覆盖了局域网设置")
	}
	v.calls = nil
	write(t, v.paths.Root, "config/config.yaml", v3Config+"# require A\n")
	v.api(422, "DELETE", path+"?name=A", "")
	v.checkCalls()
	if v.paths.configText() != v3Config+"# require A\n" {
		t.Fatal("预检失败不应落盘")
	}
	write(t, v.paths.Root, "config/config.yaml", v3Config)
	const reload = `PUT /configs {"path":"","payload":""}`
	v.reply[reload] = `!{"message":"failed https://x.example/SECRET"}`
	v.api(422, "PATCH", path, `{"name":"A","interval":601}`)
	v.checkCalls("GET /version", reload, reload)
	if v.paths.configText() != v3Config || strings.Contains(logs.String(), "SECRET") {
		t.Fatal("回滚失败或日志泄露")
	}
}

func TestV3Kernel(t *testing.T) {
	v := newV3Rig(t)
	installTestChecker(t, v.App)
	data := v.api(200, "GET", "/api/kernel", "")
	for _, s := range []string{`"version":"v3"`, `"running":true`, `"allow_lan":true`, `"mixed_port":1234`, `"tun":true`, `"mode":"global"`, `"rule_count":9`, `"format":"mrs"`, `"behavior":"domain"`, `"vehicle_type":"HTTP"`, `"updated_at":"2026-02-01T00:00:00Z"`} {
		if !strings.Contains(data, s) {
			t.Fatal(data)
		}
	}
	if strings.Index(data, `"name":"a"`) >= strings.Index(data, `"name":"b"`) || strings.Index(data, `"name":"b"`) >= strings.Index(data, `"name":"z"`) {
		t.Fatal(data)
	}
	v.api(400, "PATCH", "/api/kernel", "{}")
	v.api(200, "PATCH", "/api/kernel", `{"allow_lan":false}`)
	if v.paths.configText() != "allow-lan: false\n"+v3Config {
		t.Fatal("开关未持久化")
	}
	if err := os.MkdirAll(v.paths.Private(), 0700); err != nil {
		t.Fatal(err)
	}
	write(t, v.paths.Root, "backup/applied/config.yaml", "old")
	if got := v.api(200, "POST", "/api/kernel/reload", ""); got != `{"ok":true,"version":"v3"}` {
		t.Fatal(got)
	}
	if b, err := os.ReadFile(filepath.Join(v.paths.Backup(), "applied", "config.yaml")); err != nil || string(b) != v.paths.configText() {
		t.Fatal("快照未更新", err)
	}
	v.api(200, "POST", "/api/kernel/flush-fakeip", "")
	v.checkCalls("GET /version", "GET /configs", "GET /providers/rules", "GET /configs", `PATCH /configs {"allow-lan":false}`, "GET /version", `PUT /configs {"path":"","payload":""}`, "POST /cache/fakeip/flush")
	write(t, v.paths.Root, "config/config.yaml", v3Config+"# reject\n")
	v.api(422, "POST", "/api/kernel/reload", "")
	v.checkCalls("GET /version")
}

func TestV3KernelSetSafety(t *testing.T) {
	v := newV3Rig(t)
	for _, bad := range []string{"allow-lan: *open\n", "allow-lan: false\nallow-lan: true\n", "{mode: direct}\n", "mode: direct\n---\nmode: rule\n"} {
		write(t, v.paths.Root, "config/config.yaml", bad)
		v.api(422, "PATCH", "/api/kernel", `{"allow_lan":true}`)
		if v.paths.configText() != bad {
			t.Fatal("误写配置")
		}
	}
	v.checkCalls()
	const orig = "\ufeff---\r\nmode: rule\r\n"
	write(t, v.paths.Root, "config/config.yaml", orig)
	v.reply[`PATCH /configs {"allow-lan":true}`] = `!{"message":"error https://x/it's-SECRET"}`
	v.api(500, "PATCH", "/api/kernel", `{"allow_lan":true}`)
	if v.paths.configText() != orig {
		t.Fatal("内核拒绝时不能持久化")
	}
	v.offline = true
	v.api(200, "PATCH", "/api/kernel", `{"allow_lan":true}`)
	if v.paths.configText() != "\ufeff---\r\nallow-lan: true\r\nmode: rule\r\n" {
		t.Fatal("未保留文档头")
	}
}

func TestV3Offline(t *testing.T) {
	v := newV3Rig(t)
	v.offline = true
	v.api(200, "PATCH", "/api/kernel", `{"allow_lan":true}`)
	if got := v.api(200, "GET", "/api/kernel", ""); got != `{"allow_lan":true,"mixed_port":7898,"mode":"rule","rule_providers":[],"running":false,"tun":false,"version":""}` {
		t.Fatal(got)
	}
	for _, route := range []string{"DELETE /api/connections", "DELETE /api/connections?id=x", "POST /api/subscriptions/update", "POST /api/providers/rules/update", "POST /api/kernel/flush-fakeip", "POST /api/kernel/reload"} {
		method, path, _ := strings.Cut(route, " ")
		if got := v.api(503, method, path, ""); !strings.Contains(got, `"code":"kernel_down"`) {
			t.Fatal(got)
		}
	}
}
