package main

import (
	"net/url"
	"sort"
	"strings"
)

// 接口说明只写这一份：OpenAPI、MCP 的工具、AGENTS.md 里的表都从这里来（测试保证和真的接口对得上）。

type param struct {
	Name, Type, Desc string
	Enum             []string
	Need             bool
}

type endpoint struct {
	Method, Path string
	Tool         string // MCP 里的工具名；空 = 不给 MCP
	Title, Desc  string
	Args         []param
}

const toHelp = `去哪：地区代码或中文名（US、JP、日本）、auto（自动选最快）、direct（直连），或 kit_groups 里的分组 / 节点名`

var forceArg = param{"force", "boolean", "目标的节点都测不通时也切过去。默认不切，并返回 region_down；先问用户", nil, false}
var components = []string{compKit, compKernel, compPanel, compRules}
var viaArg = param{"via", "string", "只看走代理的（默认）、直连的，或全部", []string{"proxy", "direct", "all"}, false}

var endpoints = []endpoint{
	{"GET", "/api/status", "kit_status", "看总体状态", "套件版本、内核在不在运行、现在走哪个节点、有没有新版。先看这个。", nil},
	{"GET", "/api/switch", "kit_switch_get", "看代理开关和出口", "代理开没开、用哪种办法接管（tun / system）、代理模式、防 DNS 泄露开没开、现在从哪出去、能切到哪些国家。", nil},
	{"POST", "/api/switch", "kit_switch_set", "开关代理、换接管办法和模式", "只写要改的项。会马上影响用户上网。", []param{
		{"on", "boolean", "true 打开代理，false 全部直连", nil, false},
		{"way", "string", "tun = 全局接管（所有程序，推荐）；system = 只设系统代理", []string{"tun", "system"}, false},
		{"mode", "string", "rule = 按规则分流（日常）；global = 全走默认出口；direct = 全直连", []string{"rule", "global", "direct"}, false},
		{"dns_guard", "boolean", "防 DNS 泄露。打开后校园网登录页这类内网网站会打不开", nil, false},
		{"tun", "boolean", "单独开关 TUN 全局接管，不影响系统代理", nil, false},
		{"system_proxy", "boolean", "单独开关系统代理，不影响 TUN", nil, false}}},
	{"POST", "/api/exit", "kit_exit", "换默认出口（换国家）", "没有单独指定的境外网站都从这里出去。订阅里有、配置里还没有的国家会自动补上分组。换完会断开旧连接，程序自己重连。", []param{
		{"to", "string", toHelp, nil, true}, forceArg}},
	{"GET", "/api/routes", "kit_routes", "看哪个服务走哪", "每个服务（ChatGPT、Claude、YouTube…）现在按哪条规则、从哪个节点出去，以及单独指定过的网站和程序。", []param{
		{"all", "string", "1 = 列出全部认识的服务，不只是用过的", []string{"1"}, false}}},
	{"PUT", "/api/routes/service", "kit_route_service", "让某个服务单独走一个出口", "例如让 ChatGPT 走日本，其他不变。to 留空 = 恢复按规则走。", []param{
		{"service", "string", "kit_routes 里的 key 或名字，如 chatgpt、YouTube", nil, true},
		{"to", "string", toHelp + `；exit = 跟默认出口；空 = 恢复`, nil, true}, forceArg}},
	{"PUT", "/api/routes/site", "kit_route_site", "让某个网站、IP 段或程序走一个出口", "规则里没照顾到的网站用这个。连同子域名一起算。to 留空 = 去掉。", []param{
		{"match", "string", "example.com、1.2.3.0/24，或 process:chrome.exe", nil, true},
		{"to", "string", toHelp + `；block = 不让访问；空 = 去掉。不能指定到单个节点`, nil, true}, forceArg}},
	{"GET", "/api/explain", "kit_explain", "查一个网站从哪出去", "照着内核正在用的规则算：命中哪条、经过哪些分组、最后哪个节点。网站打不开时先查这个。", []param{
		{"host", "string", "网址或域名", nil, true}}},
	{"GET", "/api/groups", "kit_groups", "看所有分组和节点", "每个分组现在选的哪个、里面有哪些节点、延迟（毫秒，-1 没测过，0 不通）。", nil},
	{"POST", "/api/groups/select", "kit_group_select", "给某个分组手动选节点", "只能给 type = select 的分组选。", []param{
		{"group", "string", "分组名", nil, true}, {"name", "string", "节点或子分组的名字", nil, true}}},
	{"POST", "/api/test", "kit_test", "测延迟", "测一个分组或一个节点；都不写就全部测一遍。不通的不在结果里。", []param{
		{"group", "string", "分组名", nil, false}, {"node", "string", "节点名", nil, false}}},
	{"GET", "/api/connections", "kit_connections", "看正在进行的连接", "每条连接是哪个程序、去哪个网站、命中哪条规则、走哪个节点。按流量从大到小，最多 100 条。", []param{
		{"host", "string", "只看网址里带这几个字的", nil, false}}},
	{"DELETE", "/api/connections", "kit_connections_close", "断开实时连接", "指定 ID 断开一条，省略时断开全部。断开全部前请向用户确认。", []param{
		{"id", "string", "kit_connections 返回的连接 ID", nil, false}}},
	{"GET", "/api/subscriptions", "kit_subscriptions", "列出订阅与余量", "按配置顺序列出来源、脱敏域名、更新间隔、节点数和余量。内核离线也能看。", nil},
	{"POST", "/api/subscriptions/update", "kit_subscriptions_update", "更新订阅", "逐个更新并刷新余量。检查 updated 和 failed 判断每项结果。", []param{
		{"name", "string", "订阅名，留空更新全部 HTTP 订阅", nil, false}}},
	{"PATCH", "/api/subscriptions", "kit_subscriptions_edit", "修改订阅", "同步修改分组引用，校验、热加载并保留撤销快照。只传要改的项。", []param{
		{"name", "string", "现有订阅名", nil, true},
		{"new_name", "string", "新名称，1 到 64 个字符，不能重名", nil, false},
		{"url", "string", "新的 HTTP 或 HTTPS 订阅地址，留空不改", nil, false},
		{"interval", "integer", "更新间隔，300 到 604800 秒", nil, false}}},
	{"DELETE", "/api/subscriptions", "kit_subscriptions_delete", "删除订阅", "移除订阅和分组引用，校验成功才生效。可用 kit_undo 撤销。", []param{
		{"name", "string", "要删除的订阅名", nil, true}}},
	{"GET", "/api/kernel", "kit_kernel_info", "看内核和规则集", "运行状态、版本、局域网共享、混合端口、模式、TUN 和规则集。", nil},
	{"PATCH", "/api/kernel", "kit_kernel_set", "设置局域网共享", "立即应用并保存到配置。开启会允许局域网设备访问代理，请先确认用户意图。", []param{
		{"allow_lan", "boolean", "是否允许局域网设备使用代理", nil, true}}},
	{"POST", "/api/kernel/reload", "kit_kernel_reload", "重载内核配置", "先检查 config.yaml，检查通过才热加载并更新已应用快照。", nil},
	{"POST", "/api/kernel/flush-fakeip", "kit_kernel_flush_fakeip", "清理 Fake-IP 缓存", "清空当前内核的 Fake-IP 映射。", nil},
	{"POST", "/api/providers/rules/update", "kit_rule_providers_update", "更新规则集", "逐个更新并分别返回 updated 和 failed。", []param{
		{"name", "string", "规则集名，留空更新全部 HTTP 规则集", nil, false}}},
	{"GET", "/api/log", "kit_log", "看内核日志", "排查连不上时用。", []param{
		{"lines", "integer", "最后多少行，默认 80", nil, false}, {"grep", "string", "只要带这几个字的", nil, false}, {"of", "string", "helper = 看助手自己的日志", []string{"kernel", "helper"}, false}}},
	{"GET", "/api/quota", "kit_quota", "看订阅还剩多少流量", "已用、总量、剩余（字节）、到期或重置时间。estimated = 含本机刚用掉的估算。", nil},
	{"POST", "/api/quota/refresh", "", "马上问一次剩余流量", "5 秒内只会真的问一次。", nil},
	{"GET", "/api/usage", "kit_usage", "看流量花在哪", "按服务、分类、程序、出口、小时或天分开的用量（字节），只含这台电脑。", []param{
		{"range", "string", "today（默认）、yesterday、7d、30d、month、2026-12-01 或 2026-12-01..2026-12-07", nil, false}, viaArg}},
	{"GET", "/api/usage/timeline", "kit_timeline", "看某天每个小时在干什么", "", []param{
		{"range", "string", "today（默认）、yesterday 或 2026-12-01", nil, false}, viaArg}},
	{"DELETE", "/api/usage", "", "清除用量记录", "找不回来。", []param{{"before", "string", "只清这天以前的，2026-12-01", nil, false}}},
	{"GET", "/api/live", "", "此刻的网速和在用流量的服务", "", nil},
	{"GET", "/api/config", "kit_config_get", "读配置", "config.yaml 的原文，密钥和订阅链接已盖掉。", []param{
		{"section", "string", "只要某个顶层段：rules、proxy-groups、dns、tun…", nil, false}}},
	{"POST", "/api/config", "kit_config_edit", "改配置", "把一段原文换成新的。先让内核检查，通过才写回并热加载，出错自动退回，用户能撤销。换国家、指定服务走哪请用专门的工具，别直接改。", []param{
		{"old", "string", "要换掉的原文，一字不差、只出现一次", nil, true}, {"new", "string", "换成什么", nil, true},
		{"what", "string", "一句话说明改了什么，用户会在改动记录里看到", nil, true}, {"dry_run", "boolean", "只检查，不生效", nil, false}}},
	{"POST", "/api/import", "kit_import", "导入订阅或节点", "订阅链接、clash:// 导入链接、各种分享链接、Clash 节点配置都认，可以多条。不要自己编链接，用用户给的。", []param{
		{"text", "string", "要导入的内容", nil, true}, {"replace", "boolean", "替换现在的主订阅；默认是追加", nil, false}}},
	{"GET", "/api/changes", "kit_changes", "看配置改过什么", "谁在什么时候改了什么，新的在前。", nil},
	{"POST", "/api/undo", "kit_undo", "撤销最近一次改配置", "可以连着撤销多次。", nil},
	{"GET", "/api/checkup", "kit_checkup", "体检", "从内核、配置、节点、系统代理到国内外网站看一遍，只看不动。上不了网时先用它。最长十几秒。", nil},
	{"POST", "/api/rescue", "kit_rescue", "一键急救", "会断网或改变上网方式，用户要求时再用。Windows 上可能弹一次系统确认框。返回做了什么和重新体检的结果。", []param{
		{"action", "string", "direct = 关掉代理先恢复直连；repair = 把没在运行或没反应的代理修好；restart = 重启内核", []string{"direct", "repair", "restart"}, true}}},
	{"GET", "/api/report", "kit_report", "脱敏排查报告", "体检结果、状态和最近的警告，节点、网站、地址和密钥都已隐藏，可以发给别人看。", nil},
	{"GET", "/api/egress", "", "经代理看出口在哪个国家、多少毫秒", "", nil},
	{"GET", "/api/welcome", "", "新手引导该不该出现", "", nil},
	{"POST", "/api/welcome/done", "", "新手引导看完了", "", nil},
	{"GET", "/api/updates", "kit_updates", "更新中心：四样东西的版本", "套件、mihomo 内核、网页面板、规则集各自的当前版本、最新版本、更新说明、进度、上次结果和能退回到哪一版。", nil},
	{"POST", "/api/updates/check", "kit_updates_check", "马上查一次新版", "四样一起查，只查不装。", nil},
	{"POST", "/api/updates/apply", "kit_updates_apply", "更新其中一样", "更不更新由用户决定，用户明确说了再用。马上返回，进度看 kit_updates。换内核前会先检查配置，切换时断网几秒，Windows 会弹一次系统确认框；没起来会自动换回旧内核。", []param{
		{"component", "string", "更新哪一样", components, true},
		{"version", "string", "只对内核有用：装哪一版，要在 kit_updates 列出来的里面；不写 = 推荐的那一版", nil, false}}},
	{"POST", "/api/updates/rollback", "kit_updates_rollback", "退回上一版", "换回更新前留着的那一份。用户要求时再用。", []param{
		{"component", "string", "退回哪一样", components, true}}},
	{"POST", "/api/updates/skip", "", "跳过某一样的这一版", "", []param{{"component", "string", "哪一样", components, true}, {"version", "string", "版本号；空 = 恢复提示", nil, false}}},
	{"POST", "/api/updates/snooze", "", "过几天再提醒某一样", "", []param{{"component", "string", "哪一样", components, true}, {"days", "integer", "几天，默认 3", nil, false}}},
	{"GET", "/api/update", "kit_update_check", "只看套件自己有没有新版", "", nil},
	{"POST", "/api/update/check", "", "马上查一次套件的新版", "", nil},
	{"POST", "/api/update/apply", "kit_update_apply", "更新套件", "要不要更新由用户决定，用户明确说了再用。上网不会断，装不上自动退回。", nil},
	{"POST", "/api/update/skip", "", "跳过这一版", "", []param{{"version", "string", "版本号；空 = 恢复提示", nil, true}}},
	{"POST", "/api/update/snooze", "", "过几天再提醒", "", []param{{"days", "integer", "几天，默认 3", nil, false}}},
	{"GET", "/api/settings", "", "助手自己的设置", "", nil},
	{"PATCH", "/api/settings", "", "改助手自己的设置", "只写要改的项。", []param{
		{"update_check", "boolean", "自动查新版（四样一起）", nil, false}, {"rules_auto", "boolean", "规则集每天自动静默更新", nil, false}, {"autostart", "boolean", "随登录启动", nil, false}, {"usage_record", "boolean", "记录用量", nil, false},
		{"usage_sites", "boolean", "记到主域名", nil, false}, {"usage_days", "integer", "明细留多少天", nil, false},
		{"palette", "string", "外观配色 ID（8 套无绿配色）", []string{"mist-atlas", "terracotta-pine", "wisteria-sakura", "sunset-lotus", "ginkgo-osmanthus", "amber-sand", "mother-of-pearl", "transit-classic"}, false},
		{"theme", "string", "外观明暗", []string{"auto", "light", "dark"}, false}}},
	{"GET", "/api/panel", "", "进阶面板 zashboard 的免密地址", "地址里带内核密钥，别外传。", nil},
	{"GET", "/api/agent", "", "接入方法要用的几个路径", "", nil},
	{"GET", "/api/openapi.json", "", "这份说明的 OpenAPI 版", "", nil},
	{"POST", "/api/ticket", "", "换一张打开网页用的一次性票据", "60 秒内有效。", nil},
	{"POST", "/api/token/reset", "", "换一把接口钥匙", "旧的马上失效。", nil},
	{"POST", "/api/shutdown", "", "停掉助手", "不影响上网。", nil},
}

func schema(args []param) map[string]any {
	props, need := map[string]any{}, []string{}
	for _, a := range args {
		p := map[string]any{"type": a.Type, "description": a.Desc}
		if a.Enum != nil {
			p["enum"] = a.Enum
		}
		props[a.Name] = p
		if a.Need {
			need = append(need, a.Name)
		}
	}
	s := map[string]any{"type": "object", "properties": props, "additionalProperties": false}
	if len(need) > 0 {
		s["required"] = need
	}
	return s
}

func (e endpoint) inQuery() bool { return e.Method == "GET" || e.Method == "DELETE" }

// request 把工具参数放到该放的地方：GET 放地址里，其余放请求体
func (e endpoint) request(args map[string]any) (path string, body any) {
	if !e.inQuery() {
		if len(e.Args) == 0 {
			return e.Path, nil
		}
		return e.Path, args
	}
	q := url.Values{}
	for k, v := range args {
		if s := strings.TrimSpace(jsonText(v)); s != "" {
			q.Set(k, s)
		}
	}
	if len(q) == 0 {
		return e.Path, nil
	}
	return e.Path + "?" + q.Encode(), nil
}

func openAPI(version string, port int) map[string]any {
	paths := map[string]map[string]any{}
	for _, e := range endpoints {
		op := map[string]any{"summary": e.Title, "description": e.Desc, "responses": map[string]any{
			"200":     map[string]any{"description": "成功"},
			"default": map[string]any{"description": `出错：{"error":{"code":"…","message":"给人看的中文说明"}}`}}}
		if e.Tool != "" {
			op["operationId"] = e.Tool
		}
		if len(e.Args) > 0 {
			if e.inQuery() {
				ps := []any{}
				for _, a := range e.Args {
					sc := map[string]any{"type": a.Type}
					if a.Enum != nil {
						sc["enum"] = a.Enum
					}
					ps = append(ps, map[string]any{"name": a.Name, "in": "query", "required": a.Need, "description": a.Desc, "schema": sc})
				}
				op["parameters"] = ps
			} else {
				op["requestBody"] = map[string]any{"required": true, "content": map[string]any{"application/json": map[string]any{"schema": schema(e.Args)}}}
			}
		}
		if paths[e.Path] == nil {
			paths[e.Path] = map[string]any{}
		}
		paths[e.Path][strings.ToLower(e.Method)] = op
	}
	return map[string]any{"openapi": "3.1.0",
		"info":       map[string]any{"title": "mihomo-kit 本机助手", "version": version, "description": "只在本机监听。每个请求带 Authorization: Bearer <data/token 里的钥匙>。用法和注意事项见 AGENTS.md。"},
		"servers":    []any{map[string]any{"url": Endpoint{Port: port}.base()}},
		"security":   []any{map[string]any{"token": []string{}}},
		"components": map[string]any{"securitySchemes": map[string]any{"token": map[string]any{"type": "http", "scheme": "bearer"}}},
		"paths":      paths}
}

func toolList() []map[string]any {
	out := []map[string]any{}
	for _, e := range endpoints {
		if e.Tool == "" {
			continue
		}
		d := e.Title
		if e.Desc != "" {
			d += "。" + e.Desc
		}
		out = append(out, map[string]any{"name": e.Tool, "title": e.Title, "description": d, "inputSchema": schema(e.Args),
			"annotations": map[string]any{"title": e.Title, "readOnlyHint": e.Method == "GET", "destructiveHint": e.Method == "DELETE" || e.Tool == "kit_kernel_flush_fakeip", "openWorldHint": false}})
	}
	return out
}

// apiTable 是 AGENTS.md 里那张表
func apiTable() string {
	es := append([]endpoint{}, endpoints...)
	sort.SliceStable(es, func(i, j int) bool { return es[i].Tool != "" && es[j].Tool == "" })
	var b strings.Builder
	b.WriteString("| MCP 工具 | 接口 | 做什么 | 参数 |\n|---|---|---|---|\n")
	for _, e := range es {
		var args []string
		for _, a := range e.Args {
			n := "`" + a.Name + "`"
			if !a.Need {
				n += "?"
			}
			args = append(args, n)
		}
		tool := "—"
		if e.Tool != "" {
			tool = "`" + e.Tool + "`"
		}
		b.WriteString("| " + tool + " | `" + e.Method + " " + e.Path + "` | " + e.Title + " | " + strings.Join(args, " ") + " |\n")
	}
	return b.String()
}
