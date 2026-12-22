package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

// kit mcp：给 Claude Code、Codex、Cursor 这类 Agent 用的 MCP 服务（标准输入输出，一行一条 JSON）。
// 它自己不做事，只把工具调用转给后台助手的接口，所以网页能做的 Agent 都能做，规矩也一样。

const mcpInstructions = `mihomo-kit 是这台电脑的代理套件（mihomo 内核 + 本机助手）。
先用 kit_status 看状态；网站打不开先用 kit_explain 查它走哪，再用 kit_test、kit_log。
换国家用 kit_exit；让某个服务或网站单独走一个出口用 kit_route_service / kit_route_site；只有这些不够用时才用 kit_config_edit。
会影响用户上网的事（关代理、换出口、改配置）只在用户要求时做，做完说清楚改了什么；每次改配置都能用 kit_undo 撤销。
kit_update_apply 和 force 要用户明确同意。不要读 config/private 里的文件，那是用户的节点凭据。`

var mcpVersions = map[string]bool{"2024-11-05": true, "2025-03-26": true, "2025-06-18": true, "2025-11-25": true}

type rpcMessage struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
}

type mcpServer struct {
	p      Paths
	out    *json.Encoder
	client string
	call   func(client, method, path string, body any) (json.RawMessage, error)
}

func (c *cli) mcp([]string) error {
	s := &mcpServer{p: c.p, call: func(client, method, path string, body any) (json.RawMessage, error) {
		e, err := ensureDaemon(c.p) // 助手更新、重启过也能接着用
		if err != nil {
			return nil, err
		}
		if client != "" {
			os.Setenv("KIT_CLIENT", client)
		}
		return callDaemon(c.p, e, 2*time.Minute, method, path, body)
	}}
	return s.serve(os.Stdin, os.Stdout)
}

func (s *mcpServer) serve(in io.Reader, out io.Writer) error {
	s.out = json.NewEncoder(out)
	s.out.SetEscapeHTML(false)
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), 8<<20)
	for sc.Scan() {
		line := strings.TrimSpace(strings.TrimPrefix(sc.Text(), "\ufeff"))
		if line == "" {
			continue
		}
		var m rpcMessage
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			s.fail(json.RawMessage("null"), -32700, "不是合法的 JSON")
			continue
		}
		if len(m.ID) == 0 || string(m.ID) == "null" {
			continue // 通知，不用回
		}
		s.handle(m)
	}
	return sc.Err()
}

func (s *mcpServer) reply(id json.RawMessage, result any) {
	_ = s.out.Encode(map[string]any{"jsonrpc": "2.0", "id": id, "result": result})
}

func (s *mcpServer) fail(id json.RawMessage, code int, msg string) {
	_ = s.out.Encode(map[string]any{"jsonrpc": "2.0", "id": id, "error": map[string]any{"code": code, "message": msg}})
}

func (s *mcpServer) handle(m rpcMessage) {
	switch m.Method {
	case "initialize":
		var p struct {
			ProtocolVersion string `json:"protocolVersion"`
			ClientInfo      struct {
				Name  string `json:"name"`
				Title string `json:"title"`
			} `json:"clientInfo"`
		}
		_ = json.Unmarshal(m.Params, &p)
		if s.client = p.ClientInfo.Title; s.client == "" {
			s.client = p.ClientInfo.Name
		}
		if s.client == "" {
			s.client = "Agent"
		}
		if !mcpVersions[p.ProtocolVersion] {
			p.ProtocolVersion = "2025-06-18"
		}
		s.reply(m.ID, map[string]any{"protocolVersion": p.ProtocolVersion, "capabilities": map[string]any{"tools": map[string]any{}},
			"serverInfo": map[string]any{"name": "mihomo-kit", "title": "mihomo-kit 代理套件", "version": appVersion(s.p)}, "instructions": mcpInstructions})
	case "ping":
		s.reply(m.ID, map[string]any{})
	case "tools/list":
		s.reply(m.ID, map[string]any{"tools": toolList()})
	case "tools/call":
		var p struct {
			Name      string         `json:"name"`
			Arguments map[string]any `json:"arguments"`
		}
		if err := json.Unmarshal(m.Params, &p); err != nil {
			s.fail(m.ID, -32602, "参数不对")
			return
		}
		for _, e := range endpoints {
			if e.Tool != "" && e.Tool == p.Name {
				s.reply(m.ID, s.run(e, p.Arguments))
				return
			}
		}
		s.fail(m.ID, -32602, "没有这个工具："+p.Name)
	default:
		s.fail(m.ID, -32601, "不支持："+m.Method)
	}
}

func (s *mcpServer) run(e endpoint, args map[string]any) map[string]any {
	text := func(t string, bad bool) map[string]any {
		return map[string]any{"content": []any{map[string]any{"type": "text", "text": t}}, "isError": bad}
	}
	known := map[string]bool{}
	for _, a := range e.Args {
		known[a.Name] = true
		if _, ok := args[a.Name]; a.Need && !ok {
			return text("缺少参数 "+a.Name+"："+a.Desc, true)
		}
	}
	for k := range args {
		if !known[k] {
			return text("没有 "+k+" 这个参数", true)
		}
	}
	if args == nil {
		args = map[string]any{}
	}
	path, body := e.request(args)
	raw, err := s.call(s.client, e.Method, path, body)
	if err != nil {
		var ae *apiError
		if errors.As(err, &ae) {
			return text(ae.Msg+"（"+ae.Code+"）", true)
		}
		return text(err.Error(), true)
	}
	out := text(strings.TrimSpace(string(raw)), false)
	if json.Valid(raw) && strings.HasPrefix(strings.TrimSpace(string(raw)), "{") {
		out["structuredContent"] = raw
	}
	return out
}

func jsonText(v any) string {
	switch x := v.(type) {
	case nil:
		return ""
	case string:
		return x
	case bool:
		if x {
			return "1"
		}
		return ""
	case float64:
		return fmt.Sprintf("%.0f", x)
	}
	return fmt.Sprint(v)
}
