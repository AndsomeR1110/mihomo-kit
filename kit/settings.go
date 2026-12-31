package main

import (
	"crypto/rand"
	"encoding/hex"
	"os"
	"strings"
	"sync"
	"time"
)

// Settings：助手自己的设置（data/settings.json）。零值就是出厂默认，所以字段名都按「关掉 / 改掉默认」来起。
type Settings struct {
	UpdateCheckOff    bool      `json:"update_check_off"`              // true = 不自动查新版
	UpdateSkip        string    `json:"update_skip,omitempty"`         // 用户说「跳过这一版」的版本号
	UpdateSnooze      time.Time `json:"update_snooze,omitempty"`       // 「稍后再说」到什么时候
	KernelSkip        string    `json:"kernel_skip,omitempty"`         // 内核：跳过的版本
	KernelSnooze      time.Time `json:"kernel_snooze,omitempty"`       // 内核：稍后再说
	PanelSkip         string    `json:"panel_skip,omitempty"`          // 网页面板：跳过的版本
	PanelSnooze       time.Time `json:"panel_snooze,omitempty"`        // 网页面板：稍后再说
	RulesAuto         bool      `json:"rules_auto,omitempty"`          // 规则集自动静默更新
	UsageOff          bool      `json:"usage_off,omitempty"`           // true = 不记用量
	UsageHideSites    bool      `json:"usage_hide_sites,omitempty"`    // true = 只记到服务，不记主域名
	UsageDays         int       `json:"usage_days,omitempty"`          // 明细留多少天，0 = 90
	Way               string    `json:"way,omitempty"`                 // 打开代理用哪种办法：空 = 全局接管（TUN），system = 只设系统代理
	SystemProxy       bool      `json:"system_proxy,omitempty"`        // 系统代理是助手打开的
	SystemProxyPaused bool      `json:"system_proxy_paused,omitempty"` // 内核停了，暂时关掉，等它回来
	WelcomeDone       bool      `json:"welcome_done,omitempty"`        // 新手引导看完了
	AutostartSet      bool      `json:"autostart_set"`                 // 登录自启已经按默认打开过一次，之后听用户的
	Port              int       `json:"port,omitempty"`                // 网页和接口的端口，0 = 9098
	Palette           string    `json:"palette,omitempty"`             // 外观配色 ID（默认 mist-atlas）
	Theme             string    `json:"theme,omitempty"`               // 外观明暗：auto / light / dark
}

var validPalettes = map[string]bool{
	"mist-atlas":       true,
	"terracotta-pine":  true,
	"wisteria-sakura":  true,
	"sunset-lotus":     true,
	"ginkgo-osmanthus": true,
	"amber-sand":       true,
	"mother-of-pearl":  true,
	"transit-classic":  true,
}

var legacyPalettes = map[string]string{
	"celadon-bamboo": "wisteria-sakura",
	"tundra-sand":    "amber-sand",
}

func normalizePalette(v string) (string, bool) {
	v = strings.ToLower(strings.TrimSpace(v))
	if mapped, ok := legacyPalettes[v]; ok {
		v = mapped
	}
	return v, validPalettes[v]
}

func normalizeTheme(v string) (string, bool) {
	v = strings.ToLower(strings.TrimSpace(v))
	switch v {
	case "auto", "light", "dark":
		return v, true
	default:
		return "", false
	}
}

type SettingsStore struct {
	mu   sync.Mutex
	path string
	cur  Settings
}

func openSettings(p Paths) *SettingsStore {
	s := &SettingsStore{path: p.SettingsFile()}
	_ = readJSONFile(s.path, &s.cur)
	return s
}

func (s *SettingsStore) Get() Settings {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.cur
}

func (s *SettingsStore) Update(f func(*Settings)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := s.cur
	f(&next)
	if err := writeJSONFile(s.path, next); err != nil {
		return err
	}
	s.cur = next
	return nil
}

// ensureData 建好 data/ 并收紧权限（里面有接口钥匙和用量记录，只给本人、管理员和系统看）
func ensureData(p Paths) error {
	if _, err := os.Stat(p.Data()); err == nil {
		return nil
	}
	if err := os.MkdirAll(p.Data(), 0o700); err != nil {
		return err
	}
	_ = protectDir(p.Data()) // FAT 盘、网络盘不支持权限，不挡使用
	return nil
}

// loadToken 读接口钥匙；没有就生成一把
func loadToken(p Paths) (string, error) {
	if b, err := os.ReadFile(p.TokenFile()); err == nil {
		if t := strings.TrimSpace(string(b)); len(t) >= 32 {
			return t, nil
		}
	}
	return newToken(p)
}

func newToken(p Paths) (string, error) {
	if err := ensureData(p); err != nil {
		return "", err
	}
	t := randomHex(24)
	return t, writeFileAtomic(p.TokenFile(), []byte(t+"\n"), 0o600)
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}
