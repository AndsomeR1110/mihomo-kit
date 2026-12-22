package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// 「这个网站会从哪出去」：照着内核正在用的规则，从上往下算一遍。规则集也真的打开来查
// （.mrs 是内核自己的二进制格式，用内核的 convert-ruleset 转成文本，存在 data/cache）。
type Explainer struct {
	paths  Paths
	kernel *Kernel
	mu     sync.Mutex
}

type kernelRule struct {
	Type    string `json:"type"`
	Payload string `json:"payload"`
	Proxy   string `json:"proxy"`
	Extra   struct {
		Disabled bool `json:"disabled"`
	} `json:"extra"`
}

type verdict struct {
	Rule   string // 命中的规则，如 RuleSet,anthropic
	Target string // 规则指向的分组
	Unsure bool   // 前面有算不了的规则（按进程、按 IP 归属地……），结果可能不同
}

type ruleSet struct {
	name, typ, behavior, format, path string
	payload                           []string
}

// ruleSets 读出 rule-providers 里每个规则集的写法（一行一项或 {…} 都认）
func (c *confText) ruleSets() map[string]*ruleSet {
	out := map[string]*ruleSet{}
	s, e := c.section("rule-providers")
	if s < 0 {
		return out
	}
	indent := c.mapIndent(s, e)
	keyRe := regexp.MustCompile(`^` + indent + `('[^']*'|"[^"]*"|[^\s#'":][^:]*):\s*(.*)$`)
	var cur *ruleSet
	inPayload := false
	set := func(k, v string) {
		v = unquoteYAML(v)
		switch k {
		case "type":
			cur.typ = v
		case "behavior":
			cur.behavior = v
		case "format":
			cur.format = v
		case "path":
			cur.path = v
		case "payload":
			inPayload = strings.TrimSpace(v) == ""
			if strings.HasPrefix(v, "[") {
				cur.payload = splitFlow(strings.Trim(v, "[]"))
			}
		}
	}
	for _, l := range c.lines[s+1 : e] {
		if t := strings.TrimSpace(l); t == "" || t[0] == '#' {
			continue
		}
		l = strings.TrimRight(stripComment(l), " \t")
		if m := keyRe.FindStringSubmatch(l); m != nil {
			cur, inPayload = &ruleSet{name: unquoteYAML(m[1])}, false
			out[cur.name] = cur
			if body := strings.TrimSpace(m[2]); strings.HasPrefix(body, "{") {
				body = strings.TrimSuffix(strings.TrimPrefix(body, "{"), "}")
				if i := strings.Index(body, "payload:"); i >= 0 {
					set("payload", strings.TrimSpace(body[i+8:]))
					body = body[:i]
				}
				for _, kv := range splitFlow(body) {
					if k, v, ok := strings.Cut(kv, ":"); ok {
						set(strings.TrimSpace(k), strings.TrimSpace(v))
					}
				}
				inPayload = false
			}
			continue
		}
		if cur == nil {
			continue
		}
		t := strings.TrimSpace(l)
		if inPayload && strings.HasPrefix(t, "- ") {
			cur.payload = append(cur.payload, unquoteYAML(t[2:]))
			continue
		}
		if k, v, ok := strings.Cut(t, ":"); ok {
			set(k, strings.TrimSpace(v))
		}
	}
	return out
}

// domainForms：一个域名会被规则集里哪些写法命中
func domainForms(host string) []string {
	out := []string{host, "+." + host}
	for h, first := host, true; ; first = false {
		i := strings.IndexByte(h, '.')
		if i < 0 {
			return out
		}
		h = h[i+1:]
		out = append(out, "+."+h, "."+h)
		if first {
			out = append(out, "*."+h)
		}
	}
}

func matchClassical(line, host string) (hit, known bool) {
	p := strings.Split(line, ",")
	if len(p) < 2 {
		return false, false
	}
	return matchSimple(strings.ReplaceAll(strings.ToUpper(strings.TrimSpace(p[0])), "-", ""), strings.TrimSpace(p[1]), host)
}

// matchSimple：不用查规则集的规则。known=false 表示这种规则光看域名判断不了
func matchSimple(typ, payload, host string) (hit, known bool) {
	v := strings.ToLower(payload)
	ip, err := netip.ParseAddr(host)
	isIP := err == nil
	switch strings.ToUpper(typ) {
	case "MATCH":
		return true, true
	case "DOMAIN":
		return host == v, true
	case "DOMAINSUFFIX":
		return host == v || strings.HasSuffix(host, "."+v), true
	case "DOMAINKEYWORD":
		return strings.Contains(host, v), true
	case "DOMAINREGEX":
		re, err := regexp.Compile(payload)
		return err == nil && re.MatchString(host), err == nil
	case "DOMAINWILDCARD":
		q := strings.NewReplacer(`\*`, `.*`, `\?`, `.`).Replace(regexp.QuoteMeta(v))
		re, err := regexp.Compile(`^` + q + `$`)
		return err == nil && re.MatchString(host), err == nil
	case "IPCIDR", "IPCIDR6":
		if !isIP {
			return false, true // 域名要先解析才知道；出厂规则都带 no-resolve，不会为它解析
		}
		n, err := netip.ParsePrefix(v)
		return err == nil && n.Contains(ip), err == nil
	case "DSTPORT", "SRCPORT", "INPORT", "NETWORK":
		return false, true // 按端口的规则（对时等）：普通网页是 443，不会命中
	}
	return false, false
}

func (x *Explainer) setFile(s *ruleSet) string {
	p := s.path
	if p == "" {
		return ""
	}
	if !filepath.IsAbs(p) {
		p = filepath.Join(x.paths.Config(), filepath.FromSlash(p))
	}
	return p
}

// setText 给出规则集的文本文件；mrs 先转一遍，原文件没变就用上次转好的
func (x *Explainer) setText(s *ruleSet) (string, error) {
	src := x.setFile(s)
	st, err := os.Stat(src)
	if err != nil {
		return "", fmt.Errorf("规则集 %s 还没下载", s.name)
	}
	if s.format != "mrs" {
		return src, nil
	}
	sum := sha256.Sum256([]byte(fmt.Sprintf("%s|%d|%d", src, st.Size(), st.ModTime().UnixNano())))
	dir := x.paths.join("data", "cache")
	out := filepath.Join(dir, "ruleset-"+hex.EncodeToString(sum[:8])+".txt")
	if _, err := os.Stat(out); err == nil {
		now := time.Now()
		_ = os.Chtimes(out, now, now)
		return out, nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	tmp := out + ".tmp"
	cmd := exec.Command(x.paths.Kernel(), "convert-ruleset", s.behavior, "mrs", src, tmp)
	hideWindow(cmd)
	if o, err := cmd.CombinedOutput(); err != nil {
		os.Remove(tmp)
		return "", fmt.Errorf("读不了规则集 %s：%s", s.name, strings.TrimSpace(string(o)))
	}
	if err := os.Rename(tmp, out); err != nil {
		return "", err
	}
	// 规则集每天更新，旧的转换结果一周没用就删
	if old, _ := filepath.Glob(filepath.Join(dir, "ruleset-*")); len(old) > 0 {
		for _, f := range old {
			if st, err := os.Stat(f); err == nil && time.Since(st.ModTime()) > 7*24*time.Hour {
				os.Remove(f)
			}
		}
	}
	return out, nil
}

// inSet：这些域名里哪些在规则集里。一次查很多个，文件只扫一遍，不整份读进内存
func (x *Explainer) inSet(s *ruleSet, hosts []string) (map[string]bool, error) {
	hit := map[string]bool{}
	forms := map[string][]string{}
	for _, h := range hosts {
		for _, f := range domainForms(h) {
			forms[f] = append(forms[f], h)
		}
	}
	unsure := false
	check := func(line string) {
		line = strings.ToLower(line)
		switch s.behavior {
		case "domain":
			for _, h := range forms[line] {
				hit[h] = true
			}
		case "classical":
			for _, h := range hosts {
				ok, known := matchClassical(line, h)
				if ok {
					hit[h] = true
				}
				unsure = unsure || !known
			}
		}
	}
	if s.behavior == "ipcidr" {
		return hit, nil
	}
	if s.typ == "inline" {
		for _, l := range s.payload {
			check(l)
		}
		return hit, nil
	}
	file, err := x.setText(s)
	if err != nil {
		return nil, err
	}
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	yaml := s.format == "yaml" || s.format == ""
	for sc.Scan() {
		l := strings.TrimSpace(sc.Text())
		if yaml {
			if !strings.HasPrefix(l, "- ") {
				continue
			}
			l = unquoteYAML(stripComment(l[2:]))
		}
		if l != "" && l[0] != '#' {
			check(l)
		}
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	if unsure {
		return hit, errPartly
	}
	return hit, nil
}

var errPartly = fmt.Errorf("规则集里有按进程等别的条件写的规则")
var kitSet = regexp.MustCompile(`kit-([a-z0-9]+)\b`)

// Explain 一次算一批域名
func (x *Explainer) Explain(hosts []string) (map[string]verdict, error) {
	var r struct{ Rules []kernelRule }
	if err := x.kernel.get("/rules", &r); err != nil {
		return nil, err
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	sets := parseConf(x.paths.configText()).ruleSets()
	out := map[string]verdict{}
	unsure := map[string]bool{}
	left := append([]string{}, hosts...)
	for _, rule := range r.Rules {
		if len(left) == 0 {
			break
		}
		if rule.Extra.Disabled {
			continue
		}
		hit := map[string]bool{}
		switch m := kitSet.FindStringSubmatch(rule.Payload); {
		case m != nil && serviceByKey[m[1]] != nil && (rule.Type == "RuleSet" || rule.Type == "AND"): // 助手自己加的「某服务走哪」，含义就是「认出来是这个服务」
			for _, h := range left {
				hit[h] = identify(h) == m[1]
			}
		case rule.Type == "RuleSet":
			s := sets[rule.Payload]
			got, err := map[string]bool(nil), errPartly
			if s != nil {
				got, err = x.inSet(s, left)
			}
			if err != nil {
				for _, h := range left {
					unsure[h] = true
				}
			}
			if got != nil {
				hit = got
			}
		default:
			for _, h := range left {
				ok, known := matchSimple(rule.Type, rule.Payload, h)
				hit[h] = ok
				if !known {
					unsure[h] = true
				}
			}
		}
		var rest []string
		for _, h := range left {
			if hit[h] {
				name := rule.Type
				if rule.Payload != "" {
					name += "," + rule.Payload
				}
				out[h] = verdict{Rule: name, Target: rule.Proxy, Unsure: unsure[h]}
			} else {
				rest = append(rest, h)
			}
		}
		left = rest
	}
	return out, nil
}
