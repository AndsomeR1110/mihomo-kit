package main

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// 说明书和真的接口对得上：一个不多一个不少
func TestDocsCoverRoutes(t *testing.T) {
	a := testApp(t)
	have := map[string]bool{}
	tools := map[string]bool{}
	for _, e := range endpoints {
		have[e.Method+" "+e.Path] = true
		if e.Tool != "" && tools[e.Tool] {
			t.Errorf("工具名重复：%s", e.Tool)
		}
		tools[e.Tool] = true
	}
	for r := range a.routes() {
		if !have[r] {
			t.Errorf("接口没写说明：%s", r)
		}
		delete(have, r)
	}
	for r := range have {
		t.Errorf("说明里写了没有的接口：%s", r)
	}
	b, err := os.ReadFile("../AGENTS.md")
	if err != nil {
		t.Fatal(err)
	}
	if want := apiTable(); !strings.Contains(strings.ReplaceAll(string(b), "\r\n", "\n"), want) {
		if os.Getenv("KIT_WRITE_DOCS") == "" {
			t.Fatal("AGENTS.md 里的接口表过期了：KIT_WRITE_DOCS=1 go test -run DocsCoverRoutes . 会重新生成")
		}
		s := string(b)
		i, j := strings.Index(s, "<!-- 接口表 -->\n"), strings.Index(s, "<!-- /接口表 -->")
		if i < 0 || j < i {
			t.Fatal("AGENTS.md 里没有接口表的标记")
		}
		if err := os.WriteFile("../AGENTS.md", []byte(s[:i]+"<!-- 接口表 -->\n"+want+s[j:]), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := json.Marshal(openAPI("1.0.0", 9098)); err != nil {
		t.Fatal(err)
	}
}

func TestMaskConfig(t *testing.T) {
	in := `secret: "topsecret"  # 面板密钥
authentication:
  - "user:hunter2"
proxies:
  - {name: a, type: ss, server: 1.2.3.4, password: "pw123", cipher: x}
  - name: b
    uuid: 11111111-2222
    password: 'pw, 456'
    reality-opts:
      short-id: abcd
proxy-providers:
  nodes:
    type: http
    url: "https://panel.example.com/sub/TOKEN123"
    health-check: {enable: true, url: https://www.gstatic.com/generate_204}
  flow: {type: http, url: "https://x.example/sub/TOKEN456", interval: 3}
rule-providers:
  ai:
    url: "https://raw.githubusercontent.com/a/b.mrs"
rules:
  - MATCH,默认出口
`
	got := maskConfig(in)
	for _, leak := range []string{"topsecret", "hunter2", "pw123", "pw, 456", "11111111", "abcd", "TOKEN123", "TOKEN456"} {
		if strings.Contains(got, leak) {
			t.Errorf("漏了 %s：\n%s", leak, got)
		}
	}
	for _, keep := range []string{"https://www.gstatic.com/generate_204", "server: 1.2.3.4", "https://raw.githubusercontent.com/a/b.mrs", "MATCH,默认出口", "type: http", "name: b"} {
		if !strings.Contains(got, keep) {
			t.Errorf("不该盖掉 %s：\n%s", keep, got)
		}
	}
	tpl := templateConf(t).String()
	if n := strings.Count(maskConfig(tpl), hidden); n != 1 {
		t.Errorf("出厂配置里只有一处密钥，盖掉了 %d 处", n)
	}
}

func TestMCP(t *testing.T) {
	a := testApp(t)
	var asked []string
	s := &mcpServer{p: a.paths, call: func(client, method, path string, body any) (json.RawMessage, error) {
		b, _ := json.Marshal(body)
		asked = append(asked, client+" "+method+" "+path+" "+string(b))
		if path == "/api/undo" {
			return nil, &apiError{404, "nothing", "没有可以撤销的改动"}
		}
		return json.RawMessage(`{"ok":true}` + "\n"), nil
	}}
	in := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"claude-code"}}}`,
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		`{"jsonrpc":"2.0","id":"a","method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"kit_exit","arguments":{"to":"日本"}}}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"kit_explain","arguments":{"host":"a b&c"}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"kit_undo"}}`,
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"kit_exit","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"nope"}}`,
		`{"jsonrpc":"2.0","id":8,"method":"resources/list"}`,
		`oops`,
	}, "\n")
	var out bytes.Buffer
	if err := s.serve(strings.NewReader(in), &out); err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	want := []string{`"protocolVersion":"2025-06-18"`, `"name":"kit_status"`, `"structuredContent":{"ok":true}`, `"isError":false`, `没有可以撤销的改动`, `缺少参数 to`, `没有这个工具`, `-32601`, `-32700`}
	if len(lines) != len(want) {
		t.Fatalf("回了 %d 条，应为 %d：\n%s", len(lines), len(want), out.String())
	}
	for i, w := range want {
		if !strings.Contains(lines[i], w) {
			t.Errorf("第 %d 条没有 %s：%s", i+1, w, lines[i])
		}
	}
	if got := strings.Join(asked, "|"); got != `claude-code POST /api/exit {"to":"日本"}|claude-code GET /api/explain?host=a+b%26c null|claude-code POST /api/undo null` {
		t.Error(got)
	}
}
