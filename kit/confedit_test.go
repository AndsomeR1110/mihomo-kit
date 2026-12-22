package main

import (
	"os"
	"strings"
	"testing"
)

func templateConf(t *testing.T) *confText {
	t.Helper()
	b, err := os.ReadFile("../config/config.template.yaml")
	if err != nil {
		t.Fatal(err)
	}
	return parseConf(string(b))
}

func TestConfTextKeepsBytes(t *testing.T) {
	for _, s := range []string{"", "a: 1", "\ufeffa: 1\r\nb:\r\n  - x\r\n", templateConf(t).String()} {
		if got := parseConf(s).String(); got != s {
			t.Errorf("原样读写变了：%q", got)
		}
	}
}

func TestConfGroups(t *testing.T) {
	c := templateConf(t)
	g := c.group("默认出口")
	if g == nil || strings.Join(g.Proxies, "|") != "香港组|美国组|全部节点|自动选择|DIRECT" {
		t.Fatalf("%+v", g)
	}
	if err := c.addToGroup("默认出口", []string{"日本组", "香港组", "🇫🇷 a, b"}); err != nil {
		t.Fatal(err)
	}
	if g = c.group("默认出口"); strings.Join(g.Proxies, "|") != "香港组|美国组|全部节点|自动选择|日本组|🇫🇷 a, b|DIRECT" {
		t.Fatalf("%+v", g)
	}
	// 一行一个的写法、一行一组的写法
	c = parseConf("proxy-groups:\n- name: \"甲\"  # 说明\n  type: select\n  proxies:\n    - 乙\n    - DIRECT\n  # 尾巴\n- {name: 乙, type: select, proxies: [A, 'B, C']}\nrules:\n- MATCH,甲\n")
	if err := c.addToGroup("甲", []string{"丙"}); err != nil {
		t.Fatal(err)
	}
	if err := c.addToGroup("乙", []string{"丙"}); err != nil {
		t.Fatal(err)
	}
	if a, b := c.group("甲"), c.group("乙"); strings.Join(a.Proxies, "|") != "乙|丙|DIRECT" || strings.Join(b.Proxies, "|") != "A|B, C|丙" {
		t.Fatalf("%+v %+v\n%s", a, b, c)
	}
	if c.addToGroup("没有", []string{"x"}) == nil {
		t.Fatal("没有的分组应该报错")
	}
}

func TestConfScalars(t *testing.T) {
	c := templateConf(t)
	before := len(c.lines)
	c.setScalar("tun", "enable", "false")
	c.setScalar("tun", "strict-route", "true")
	c.setScalar("", "mode", "global")
	if c.scalarIn("tun", "enable") != "false" || c.scalarIn("tun", "strict-route") != "true" || configScalar(c.String(), "mode", "") != "global" || len(c.lines) != before {
		t.Fatal(c.String())
	}
	if !strings.Contains(c.String(), "strict-route: true         #") {
		t.Error("行尾的说明不该丢")
	}
	c = parseConf("log-level: info\n")
	c.setScalar("", "mode", "rule")
	c.setScalar("tun", "enable", "true")
	if c.scalarIn("tun", "enable") != "true" || configScalar(c.String(), "mode", "") != "rule" {
		t.Fatal(c.String())
	}
}

func TestConfRulesPlacement(t *testing.T) {
	orig := templateConf(t).String()
	c := parseConf(orig)
	put := func() {
		if err := c.putRules("kit-sites", "x", []string{"DOMAIN-SUFFIX,a.com,日本组"}, true); err != nil {
			t.Fatal(err)
		}
		if err := c.putRules("kit-routes", "x", []string{"RULE-SET,kit-chatgpt,ChatGPT"}, false); err != nil {
			t.Fatal(err)
		}
	}
	put()
	once := c.String()
	put()
	if c.String() != once {
		t.Fatal("重复放两次结果应该一样")
	}
	pos := func(s string) int { return strings.Index(once, s) }
	if !(pos("rules:\n") < pos("a.com") && pos("a.com") < pos("infra-direct,DIRECT") && pos("DST-PORT,123") < pos("kit-chatgpt,ChatGPT") && pos("kit-chatgpt,ChatGPT") < pos("# 4. 必须走美国") && pos("# 4. 必须走美国") < pos("RULE-SET,anthropic")) {
		t.Fatal(once[pos("rules:\n"):])
	}
	c.dropBlock("kit-sites")
	c.dropBlock("kit-routes")
	if c.String() != orig {
		t.Fatal("拿掉以后应该和原来一字不差")
	}
	if err := parseConf("rules: [\"MATCH,DIRECT\"]\n").putRules("kit-sites", "", []string{"x,y"}, true); err == nil {
		t.Fatal("写成一行的不敢改，应该报错")
	}
}

func TestDNSGuard(t *testing.T) {
	a := testApp(t)
	for _, f := range []string{"on.yaml", "off.yaml"} {
		b, err := os.ReadFile("../config/dns/" + f)
		if err != nil {
			t.Fatal(err)
		}
		write(t, a.paths.Root, "config/dns/"+f, string(b))
	}
	orig := templateConf(t)
	check := func(c *confText, want string) {
		t.Helper()
		write(t, a.paths.Root, "config/config.yaml", c.String())
		if got := a.switcher.dnsGuard(); got != want {
			t.Fatalf("得到 %q，应为 %q", got, want)
		}
	}
	check(orig, "off")
	c := parseConf(orig.String())
	for _, on := range []bool{true, false} {
		state := map[bool]string{true: "on", false: "off"}[on]
		if err := c.setDNS(a.switcher.dnsScheme(state), on); err != nil {
			t.Fatal(err)
		}
		check(c, state)
	}
	if !strings.Contains(c.String(), "# <<< dns-override <<<") {
		t.Error("标记不能丢，脚本那边还要用")
	}
	c.setScalar("tun", "strict-route", "true")
	check(c, "custom")
}

func TestCleanMatch(t *testing.T) {
	for in, want := range map[string]string{"https://www.Example.com:8443/a?b": "example.com", "*.foo.cn": "foo.cn", "1.2.3.4": "1.2.3.4/32", "10.1.2.3/8": "10.0.0.0/8",
		"Telegram.exe": "process:Telegram.exe", "程序：WeChat": "process:WeChat", "com": "", "a b.com": "", "x.com,DIRECT": "", "process:a,b": "", "中文.com": "", "": ""} {
		got, err := cleanMatch(in)
		if got != want || (err == nil) != (want != "") {
			t.Errorf("%q → %q %v，应为 %q", in, got, err, want)
		}
	}
}

// 真的改一次系统代理再关掉（只在 CI 的 Windows、macOS 上跑）
func TestSystemProxyForReal(t *testing.T) {
	if os.Getenv("KIT_TEST_SYSPROXY") == "" {
		t.Skip("没设 KIT_TEST_SYSPROXY")
	}
	const addr = "127.0.0.1:17897"
	t.Cleanup(func() { _ = sysProxySet("") })
	if err := sysProxySet(addr); err != nil {
		t.Fatal(err)
	}
	if got, err := sysProxyGet(); got != addr {
		t.Fatalf("设完读到 %q %v", got, err)
	}
	if err := sysProxySet(""); err != nil {
		t.Fatal(err)
	}
	if got, err := sysProxyGet(); got != "" {
		t.Fatalf("关掉后读到 %q %v", got, err)
	}
	flushDNS()
}

// 导入脚本加的「防绕圈」行：重新生成分组时不能丢；出口本身是前置时，新分组也要带上
func TestRelayGuardSurvives(t *testing.T) {
	c := templateConf(t)
	if err := c.putRegions(map[string]string{"JP": "日本组"}, "默认出口"); err != nil {
		t.Fatal(err)
	}
	if err := c.addToGroup("默认出口", []string{"日本组"}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(c.String(), relayGuard) {
		t.Fatal("没有前置时不该有这行")
	}
	guard := `    exclude-filter: '^(?:家宽)$'    ` + relayGuard
	addGuard := func(name string) {
		g := c.group(name)
		at := g.start + 2
		c.insert(at, guard)
	}
	addGuard("日本组")
	if err := c.putRegions(map[string]string{"JP": "日本组", "SG": "新加坡组"}, "默认出口"); err != nil {
		t.Fatal(err)
	}
	if g := c.guards(); g["日本组"] == "" || g["新加坡组"] != "" {
		t.Fatalf("%v", g)
	}
	for _, n := range []string{"香港组", "美国组", "全部节点", "自动选择"} {
		addGuard(n)
	}
	if err := c.addToGroup("默认出口", []string{"新加坡组"}); err != nil {
		t.Fatal(err)
	}
	addGuard("新加坡组")
	if err := c.putRegions(map[string]string{"JP": "日本组", "SG": "新加坡组", "KR": "韩国组"}, "默认出口"); err != nil {
		t.Fatal(err)
	}
	if g := c.guards(); len(g) != 7 || g["韩国组"] == "" {
		t.Fatalf("%v", g)
	}
	rs := routeSet{Services: map[string]string{"chatgpt": "ChatGPT"}}
	if err := c.putRoutes(rs, "默认出口"); err != nil {
		t.Fatal(err)
	}
	addGuard("ChatGPT")
	if err := c.putRoutes(rs, "默认出口"); err != nil || c.guards()["ChatGPT"] == "" {
		t.Fatal("服务分组的也不能丢")
	}
	// 两段都在分组段的最后，各归各，标记不互相套
	s := c.String()
	if !(strings.Index(s, "# <<< kit-regions <<<") < strings.Index(s, "# >>> kit-routes >>>")) {
		t.Fatal(s)
	}
}
