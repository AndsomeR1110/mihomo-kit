package main

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

// 改 config.yaml 只动该动的几行：用户写的注释、顺序、缩进都原样留着，所以按行改，不整份重写。
// 助手自己加的内容都放在「# >>> kit-… >>>」标记之间，一眼看得出，也能整段拿掉。

type confText struct {
	lines []string
	nl    string
	bom   bool
}

func parseConf(s string) *confText {
	c := &confText{nl: "\n"}
	if strings.Contains(s, "\r\n") {
		c.nl = "\r\n"
	}
	if strings.HasPrefix(s, "\ufeff") {
		c.bom, s = true, strings.TrimPrefix(s, "\ufeff")
	}
	c.lines = strings.Split(strings.ReplaceAll(s, "\r\n", "\n"), "\n")
	return c
}

func (c *confText) String() string {
	s := strings.Join(c.lines, c.nl)
	if c.bom {
		s = "\ufeff" + s
	}
	return s
}

func (c *confText) insert(at int, add ...string) {
	c.lines = append(c.lines[:at:at], append(append([]string{}, add...), c.lines[at:]...)...)
}

// section：顶层某一段 [键所在行, 最后一行有内容的下一行)。没有返回 -1
func (c *confText) section(key string) (int, int) {
	start := -1
	for i, l := range c.lines {
		if l == key+":" || strings.HasPrefix(l, key+": ") || strings.HasPrefix(l, key+":\t") {
			start = i
			break
		}
	}
	if start < 0 {
		return -1, -1
	}
	end := start + 1
	for i := start + 1; i < len(c.lines); i++ {
		l := c.lines[i]
		if strings.TrimSpace(l) == "" || (l[0] == '#' && !strings.HasPrefix(l, "# <<< kit-")) {
			continue
		}
		if l[0] != '#' && l[0] != ' ' && l[0] != '\t' && l[0] != '-' {
			break
		}
		end = i + 1
	}
	return start, end
}

// openSection 确保这一段存在，而且是一行一项的写法，返回位置
func (c *confText) openSection(key, before string) (int, int, error) {
	s, e := c.section(key)
	if s < 0 {
		at := len(c.lines)
		if b, _ := c.section(before); b >= 0 {
			for at = b; at > 0 && strings.HasPrefix(c.lines[at-1], "#"); at-- {
			}
		}
		c.insert(at, key+":", "")
		return at, at + 1, nil
	}
	v := strings.TrimSpace(stripComment(strings.TrimPrefix(c.lines[s], key+":")))
	switch v {
	case "":
	case "[]", "{}", "null", "~":
		c.lines[s] = key + ":"
	default:
		return 0, 0, fmt.Errorf("config.yaml 的 %s 写成了一行，助手不敢改；请先改成一行一项的写法", key)
	}
	return s, e, nil
}

func stripComment(s string) string {
	if strings.HasPrefix(strings.TrimSpace(s), "#") {
		return ""
	}
	quote := byte(0)
	for i := 0; i < len(s); i++ {
		switch ch := s[i]; {
		case quote != 0:
			if ch == quote {
				quote = 0
			}
		case (ch == '"' || ch == '\'') && (i == 0 || strings.IndexByte(" \t[{,:", s[i-1]) >= 0):
			quote = ch
		case ch == '#' && i > 0 && (s[i-1] == ' ' || s[i-1] == '\t'):
			return s[:i]
		}
	}
	return s
}

func unquoteYAML(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && s[0] == '\'' && s[len(s)-1] == '\'' {
		return strings.ReplaceAll(s[1:len(s)-1], "''", "'")
	}
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		if u, err := strconv.Unquote(s); err == nil {
			return u
		}
		return s[1 : len(s)-1]
	}
	return s
}

var yamlPlain = regexp.MustCompile(`^[\p{Han}A-Za-z][\p{Han}A-Za-z0-9_+.·-]*( [\p{Han}A-Za-z0-9_+.·-]+)*$`)
var yamlWords = regexp.MustCompile(`(?i)^(true|false|yes|no|on|off|null|y|n)$`)

func quoteYAML(s string) string {
	if yamlPlain.MatchString(s) && !yamlWords.MatchString(s) {
		return s
	}
	return "'" + strings.ReplaceAll(s, "'", "''") + "'"
}

// splitFlow 拆开 [a, 'b, c', "d"] 里面的内容
func splitFlow(s string) []string {
	var out []string
	quote, start := byte(0), 0
	push := func(end int) {
		if x := unquoteYAML(s[start:end]); x != "" {
			out = append(out, x)
		}
	}
	for i := 0; i < len(s); i++ {
		switch ch := s[i]; {
		case quote != 0:
			if ch == quote {
				quote = 0
			}
		case (ch == '"' || ch == '\'') && strings.TrimSpace(s[start:i]) == "":
			quote = ch
		case ch == ',':
			push(i)
			start = i + 1
		}
	}
	push(len(s))
	return out
}

func markers(name string) (string, string) {
	return "# >>> " + name + " >>>", "# <<< " + name + " <<<"
}

// block：两行标记之间的内容
func (c *confText) block(name string) (start, end int, ok bool) {
	a, b := markers(name)
	start = -1
	for i, l := range c.lines {
		switch t := strings.TrimSpace(l); {
		case strings.HasPrefix(t, a):
			start = i
		case start >= 0 && t == b:
			return start, i + 1, true
		}
	}
	return 0, 0, false
}

func (c *confText) dropBlock(name string) {
	if s, e, ok := c.block(name); ok {
		c.lines = append(c.lines[:s:s], c.lines[e:]...)
	}
}

func markedBlock(name, note, indent string, body []string) []string {
	// 标记顶格写：导入脚本给分组加「防绕圈」那行时按缩进认分组的头尾，顶格的注释它会跳过，不会加到标记外面去
	a, b := markers(name)
	out := []string{a + "  " + note}
	for _, l := range body {
		if l != "" {
			l = indent + l
		}
		out = append(out, l)
	}
	return append(out, b)
}

var listItem = regexp.MustCompile(`^(\s*)- `)

// listIndent：这一段里每项前面空几格
func (c *confText) listIndent(s, e int) string {
	for _, l := range c.lines[s:e] {
		if m := listItem.FindStringSubmatch(l); m != nil {
			return m[1]
		}
	}
	return "  "
}

func (c *confText) mapIndent(s, e int) string {
	for _, l := range c.lines[s+1 : e] {
		if t := strings.TrimLeft(l, " "); t != "" && t[0] != '#' {
			return l[:len(l)-len(t)]
		}
	}
	return "  "
}

type confGroup struct {
	Name       string
	start, end int
	Proxies    []string
}

var nameField = regexp.MustCompile(`(?:^|[\s{,])name:\s*('(?:[^']|'')*'|"(?:[^"\\]|\\.)*"|[^,}#]+)`)
var flowProxies = regexp.MustCompile(`((?:^|[\s{,])proxies:\s*\[)([^\]]*)(\])`)

// groups 读出 proxy-groups 每一组的名字、行范围和 proxies 列表
func (c *confText) groups() []confGroup {
	s, e := c.section("proxy-groups")
	if s < 0 {
		return nil
	}
	indent := c.listIndent(s, e)
	var out []confGroup
	for i := s + 1; i < e; i++ {
		if strings.HasPrefix(c.lines[i], indent+"- ") {
			if n := len(out); n > 0 {
				out[n-1].end = i
			}
			out = append(out, confGroup{start: i, end: e})
		}
	}
	for i := range out {
		g := &out[i]
		inList := false
		for j := g.start; j < g.end; j++ {
			l := c.lines[j]
			if strings.HasPrefix(strings.TrimSpace(l), "#") {
				continue
			}
			if g.Name == "" {
				if m := nameField.FindStringSubmatch(l); m != nil {
					g.Name = unquoteYAML(m[1])
				}
			}
			if m := flowProxies.FindStringSubmatch(l); m != nil {
				g.Proxies = splitFlow(m[2])
				continue
			}
			t := strings.TrimSpace(stripComment(l))
			if t == "proxies:" {
				inList = true
			} else if inList && strings.HasPrefix(t, "- ") {
				g.Proxies = append(g.Proxies, unquoteYAML(t[2:]))
			} else if t != "" {
				inList = false
			}
		}
	}
	return out
}

// 自建节点带「前置」时，导入脚本会给可能绕圈的分组加这样一行。重新生成分组时要留着，丢了内核会无限绕圈崩掉
const relayGuard = "# 自建节点：带前置的不放这组，防止绕圈"

func (c *confText) guards() map[string]string {
	out := map[string]string{}
	for _, g := range c.groups() {
		for _, l := range c.lines[g.start:g.end] {
			if strings.Contains(l, relayGuard) {
				out[g.Name] = strings.TrimSpace(l)
			}
		}
	}
	return out
}

// guardFor：新加进出口的分组要不要也带上那行。出口下面自动收节点的分组全都带着，说明出口本身就是某个节点的前置
func (c *confText) guardFor(exit string) string {
	g := c.group(exit)
	if g == nil {
		return ""
	}
	guards, line := c.guards(), ""
	for _, n := range g.Proxies {
		sub := c.group(n)
		if sub == nil || !strings.Contains(strings.Join(c.lines[sub.start:sub.end], "\n"), "include-all") {
			continue
		}
		if guards[n] == "" {
			return ""
		}
		line = guards[n]
	}
	return line
}

func (c *confText) group(name string) *confGroup {
	for _, g := range c.groups() {
		if g.Name == name {
			return &g
		}
	}
	return nil
}

// addToGroup 把几个名字加进某组的 proxies；DIRECT 排在最后的，加在它前面
func (c *confText) addToGroup(name string, add []string) error {
	g := c.group(name)
	if g == nil {
		return fmt.Errorf("config.yaml 里没有「%s」这个分组", name)
	}
	have := map[string]bool{}
	for _, p := range g.Proxies {
		have[p] = true
	}
	var fresh []string
	for _, a := range add {
		if !have[a] {
			fresh, have[a] = append(fresh, a), true
		}
	}
	if len(fresh) == 0 {
		return nil
	}
	for j := g.start; j < g.end; j++ {
		l := c.lines[j]
		if strings.HasPrefix(strings.TrimSpace(l), "#") {
			continue
		}
		if m := flowProxies.FindStringSubmatchIndex(l); m != nil {
			names := splitFlow(l[m[4]:m[5]])
			if n := len(names); n > 0 && names[n-1] == "DIRECT" {
				names = append(append(append([]string{}, names[:n-1]...), fresh...), "DIRECT")
			} else {
				names = append(names, fresh...)
			}
			for i := range names {
				names[i] = quoteYAML(names[i])
			}
			c.lines[j] = l[:m[4]] + strings.Join(names, ", ") + l[m[5]:]
			return nil
		}
		if strings.TrimSpace(stripComment(l)) == "proxies:" {
			at, indent, direct := j+1, strings.Repeat(" ", len(l)-len(strings.TrimLeft(l, " "))+2), -1
			for k := j + 1; k < g.end; k++ {
				t := strings.TrimSpace(stripComment(c.lines[k]))
				if strings.HasPrefix(t, "- ") {
					indent, at, direct = c.lines[k][:len(c.lines[k])-len(strings.TrimLeft(c.lines[k], " "))], k+1, -1
					if t == "- DIRECT" {
						direct = k
					}
				} else if t != "" {
					break
				}
			}
			if direct >= 0 {
				at = direct
			}
			for i := range fresh {
				fresh[i] = indent + "- " + quoteYAML(fresh[i])
			}
			c.insert(at, fresh...)
			return nil
		}
	}
	return fmt.Errorf("分组「%s」没有 proxies 列表，助手不知道往哪加；请手动把 %s 加进去", name, strings.Join(fresh, "、"))
}

// setScalar 改某段下面的一个简单值（section 为空 = 顶层），留着行尾注释
func (c *confText) setScalar(section, key, value string) {
	s, e, indent := -1, len(c.lines), ""
	if section != "" {
		if s, e = c.section(section); s < 0 {
			c.lines = append(c.lines, section+":", "  "+key+": "+value, "")
			return
		}
		indent = c.mapIndent(s, e)
	}
	re := regexp.MustCompile(`^` + indent + regexp.QuoteMeta(key) + `:(\s*)([^#]*?)(\s+#.*)?$`)
	for i := s + 1; i < e; i++ {
		if m := re.FindStringSubmatch(c.lines[i]); m != nil {
			if m[1] == "" {
				m[1] = " "
			}
			c.lines[i] = indent + key + ":" + m[1] + value + m[3]
			return
		}
	}
	if section == "" {
		at := 0
		for i, l := range c.lines {
			if strings.HasPrefix(l, "log-level:") {
				at = i
				break
			}
		}
		c.insert(at, key+": "+value)
		return
	}
	c.insert(s+1, indent+key+": "+value)
}

// scalarIn 读某段下面的一个简单值
func (c *confText) scalarIn(section, key string) string {
	s, e := c.section(section)
	if s < 0 {
		return ""
	}
	indent := c.mapIndent(s, e)
	for _, l := range c.lines[s+1 : e] {
		if strings.HasPrefix(l, indent+key+":") {
			return unquoteYAML(stripComment(l[len(indent)+len(key)+1:]))
		}
	}
	return ""
}

// ruleTarget：一行规则去哪（最后一项，跳过 no-resolve / src）
func ruleTarget(rule string) string {
	p := strings.Split(rule, ",")
	for i := len(p) - 1; i > 0; i-- {
		if t := strings.TrimSpace(p[i]); t != "no-resolve" && t != "src" {
			return t
		}
	}
	return ""
}

func (c *confText) ruleAt(i int) string {
	t := strings.TrimSpace(c.lines[i])
	if !strings.HasPrefix(t, "- ") {
		return ""
	}
	return unquoteYAML(stripComment(t[2:]))
}

// putRules 把一段规则放进 rules：first = 最前面，否则放在第一条不直连的规则前面（局域网、校园网那些照旧排前面）
func (c *confText) putRules(name, note string, rules []string, first bool) error {
	c.dropBlock(name)
	if len(rules) == 0 {
		return nil
	}
	s, e, err := c.openSection("rules", "")
	if err != nil {
		return err
	}
	at := s + 1
	if !first {
		at = e
		inKit := false
		for i := s + 1; i < e; i++ {
			t := strings.TrimSpace(c.lines[i])
			if strings.HasPrefix(t, "# >>> kit-") {
				inKit = true
			} else if strings.HasPrefix(t, "# <<< kit-") {
				inKit = false
			}
			if r := c.ruleAt(i); !inKit && r != "" && ruleTarget(r) != "DIRECT" && ruleTarget(r) != "REJECT" {
				for at = i; at > s+1 && strings.HasPrefix(strings.TrimSpace(c.lines[at-1]), "#") && !strings.Contains(c.lines[at-1], "<<< kit-"); at-- {
				}
				break
			}
		}
	}
	body := make([]string, len(rules))
	for i, r := range rules {
		if strings.Contains(r, ": ") || strings.Contains(r, " #") || strings.ContainsAny(r[:1], "'\"[{&*!|>%@`") {
			r = "'" + strings.ReplaceAll(r, "'", "''") + "'"
		}
		body[i] = "- " + r
	}
	c.insert(at, markedBlock(name, note, c.listIndent(s, e), body)...)
	return nil
}

// putItems 把一段内容接在 proxy-groups / rule-providers 这种段的最后
func (c *confText) putItems(section, before, name, note string, body []string, list bool) error {
	c.dropBlock(name)
	if len(body) == 0 {
		return nil
	}
	s, e, err := c.openSection(section, before)
	if err != nil {
		return err
	}
	indent := c.mapIndent(s, e)
	if list {
		indent = c.listIndent(s, e)
	}
	c.insert(e, markedBlock(name, note, indent, body)...)
	return nil
}
