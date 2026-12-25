package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Kernel：正在运行的 mihomo 内核的本机接口。地址和密钥每次从 config.yaml 现读，改了配置不用重启助手。
type Kernel struct {
	paths Paths
	http  *http.Client
}

func newKernel(p Paths) *Kernel {
	// Proxy 留空：本机接口绝不走系统代理
	return &Kernel{paths: p, http: &http.Client{Transport: &http.Transport{MaxIdleConnsPerHost: 2, IdleConnTimeout: 90 * time.Second}}}
}

var errKernelDown = errors.New("内核没在运行")

// configScalar 取 config.yaml 顶层的一个简单值（key: value  # 注释），取不到返回 def
func configScalar(text, key, def string) string {
	re := regexp.MustCompile(`(?m)^` + regexp.QuoteMeta(key) + `[ \t]*:[ \t]*(.*?)[ \t]*\r?$`)
	m := re.FindStringSubmatch(strings.TrimPrefix(text, "\ufeff"))
	if m == nil {
		return def
	}
	v := m[1]
	if len(v) > 0 && (v[0] == '"' || v[0] == '\'') {
		if i := strings.IndexByte(v[1:], v[0]); i >= 0 {
			return v[1 : 1+i]
		}
	}
	if strings.HasPrefix(v, "#") {
		return def
	}
	if i := strings.Index(v, " #"); i >= 0 {
		v = strings.TrimSpace(v[:i])
	}
	if v == "" {
		return def
	}
	return v
}

func (p Paths) configText() string {
	b, err := os.ReadFile(p.ConfigFile())
	if err != nil {
		return ""
	}
	return string(b)
}

func (k *Kernel) endpoint() (base, secret string) {
	text := k.paths.configText()
	ctl := configScalar(text, "external-controller", "127.0.0.1:9097")
	host, port, err := net.SplitHostPort(ctl)
	if err != nil {
		host, port = "127.0.0.1", "9097"
	}
	// 只连本机：监听在 0.0.0.0 / :: 时也从回环地址进
	if ip := net.ParseIP(host); ip == nil || !ip.IsLoopback() {
		host = "127.0.0.1"
	}
	return "http://" + net.JoinHostPort(host, port), configScalar(text, "secret", "")
}

func (k *Kernel) mixedPort() int {
	n, err := strconv.Atoi(configScalar(k.paths.configText(), "mixed-port", "7897"))
	if err != nil {
		return 7897
	}
	return n
}

type kernelError struct {
	Code int
	Msg  string
}

func (e *kernelError) Error() string { return fmt.Sprintf("内核返回 %d：%s", e.Code, e.Msg) }

func (k *Kernel) do(ctx context.Context, method, path string, body any, out any) error {
	base, secret := k.endpoint()
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, base+path, rd)
	if err != nil {
		return err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if secret != "" {
		req.Header.Set("Authorization", "Bearer "+secret)
	}
	resp, err := k.http.Do(req)
	if err != nil {
		if ctx.Err() == nil {
			return errKernelDown
		}
		return err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode >= 300 {
		var m struct{ Message string }
		_ = json.Unmarshal(data, &m)
		if m.Message == "" {
			m.Message = strings.TrimSpace(string(data))
		}
		return &kernelError{resp.StatusCode, hideLinks(m.Message)}
	}
	if out != nil && len(data) > 0 {
		return json.Unmarshal(data, out)
	}
	return nil
}

func (k *Kernel) call(timeout time.Duration, method, path string, body, out any) error {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	return k.do(ctx, method, path, body, out)
}

func (k *Kernel) get(path string, out any) error { return k.call(4*time.Second, "GET", path, nil, out) }

func (k *Kernel) version() string {
	var v struct{ Version string }
	if k.call(2*time.Second, "GET", "/version", nil, &v) != nil {
		return ""
	}
	return v.Version
}

type kernelConfigs struct {
	AllowLAN bool   `json:"allow-lan"`
	Mode     string `json:"mode"`
	Tun      struct {
		Enable      bool `json:"enable"`
		StrictRoute bool `json:"strict-route"`
	} `json:"tun"`
	MixedPort int `json:"mixed-port"`
}

func (k *Kernel) configs() (c kernelConfigs, err error) { err = k.get("/configs", &c); return }

type kernelProxy struct {
	Name     string   `json:"name"`
	Type     string   `json:"type"`
	Now      string   `json:"now"`
	All      []string `json:"all"`
	Hidden   bool     `json:"hidden"`
	Provider string   `json:"provider-name"`
	History  []struct {
		Delay int `json:"delay"`
	} `json:"history"`
}

func (p kernelProxy) delay() int {
	if n := len(p.History); n > 0 {
		return p.History[n-1].Delay
	}
	return -1
}

func (p kernelProxy) isGroup() bool { return len(p.All) > 0 || p.Now != "" }

// proxies：全部分组和节点
func (k *Kernel) proxies() (map[string]kernelProxy, error) {
	var r struct{ Proxies map[string]kernelProxy }
	if err := k.get("/proxies", &r); err != nil {
		return nil, err
	}
	// 订阅里的节点不在 /proxies 里，要从来源那边补
	ps, err := k.providers()
	if err != nil {
		return nil, err
	}
	for src, p := range ps {
		for _, n := range p.Proxies {
			if _, ok := r.Proxies[n.Name]; !ok {
				n.Provider = src
				r.Proxies[n.Name] = n
			}
		}
	}
	return r.Proxies, nil
}

type kernelProvider struct {
	Name         string        `json:"name"`
	VehicleType  string        `json:"vehicleType"`
	UpdatedAt    time.Time     `json:"updatedAt"`
	Proxies      []kernelProxy `json:"proxies"`
	Subscription *struct {
		Upload, Download, Total, Expire int64
	} `json:"subscriptionInfo"`
}

func (k *Kernel) providers() (map[string]kernelProvider, error) {
	var r struct{ Providers map[string]kernelProvider }
	err := k.get("/providers/proxies", &r)
	return r.Providers, err
}

// matchGroup：兜底规则（MATCH）指向的分组，也就是「默认出口」
func (k *Kernel) matchGroup() string {
	var r struct {
		Rules []struct{ Type, Proxy string }
	}
	if k.get("/rules", &r) != nil {
		return ""
	}
	for i := len(r.Rules) - 1; i >= 0; i-- {
		if strings.EqualFold(r.Rules[i].Type, "match") {
			return r.Rules[i].Proxy
		}
	}
	return ""
}

// chainFrom 沿「当前选中」一路展开到具体节点
func chainFrom(all map[string]kernelProxy, name string) []string {
	out := []string{name}
	for i := 0; i < 8; i++ {
		p, ok := all[name]
		if !ok || p.Now == "" || p.Now == name {
			break
		}
		name = p.Now
		out = append(out, name)
	}
	return out
}

func pathEscape(s string) string { return url.PathEscape(s) }
