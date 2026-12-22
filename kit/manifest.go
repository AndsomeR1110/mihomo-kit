package main

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"regexp"
	"strconv"
	"strings"
)

// 编译时用 -ldflags "-X main.buildVersion=1.2.0 -X main.updateKey=<公钥>" 填进来；自己 go build 的开发版两个都是空的
var (
	buildVersion string
	updateKey    string // Ed25519 公钥，base64。没有它就不接受任何更新
	updateBase   = "https://github.com/" + updateRepo + "/releases/"
)

const (
	updateRepo   = "AndsomeR1110/mihomo-kit"
	manifestName = "update.json"
	signContext  = "mihomo-kit update v1\n"
)

// Manifest：一次发布的说明书。发布流程签名，助手只信验过签名的，所以走哪个镜像下载都不怕被换
type Manifest struct {
	Version string `json:"version"`
	Date    string `json:"date"`
	Notes   string `json:"notes"`
	File    string `json:"file"`
	Size    int64  `json:"size"`
	SHA256  string `json:"sha256"`
}

type envelope struct {
	Manifest string `json:"manifest"` // Manifest 的 JSON 原文，签的就是这串字节
	Sig      string `json:"sig"`
}

func signManifest(seed []byte, m Manifest) ([]byte, error) {
	if len(seed) != ed25519.SeedSize {
		return nil, errors.New("签名私钥应该是 32 字节（64 位十六进制）")
	}
	raw, err := json.Marshal(m)
	if err != nil {
		return nil, err
	}
	sig := ed25519.Sign(ed25519.NewKeyFromSeed(seed), append([]byte(signContext), raw...))
	return json.MarshalIndent(envelope{string(raw), base64.StdEncoding.EncodeToString(sig)}, "", "  ")
}

func openManifest(pub string, data []byte) (*Manifest, error) {
	key, err := base64.StdEncoding.DecodeString(pub)
	if err != nil || len(key) != ed25519.PublicKeySize {
		return nil, errors.New("这份助手没有内置更新公钥（自己编译的开发版），不能自动更新")
	}
	var env envelope
	if err := json.Unmarshal(data, &env); err != nil {
		return nil, errors.New("更新说明格式不对")
	}
	sig, err := base64.StdEncoding.DecodeString(env.Sig)
	if err != nil || !ed25519.Verify(key, append([]byte(signContext), env.Manifest...), sig) {
		return nil, errors.New("更新说明的签名不对，可能被改过，已丢弃")
	}
	var m Manifest
	if err := json.Unmarshal([]byte(env.Manifest), &m); err != nil {
		return nil, err
	}
	if _, ok := parseVersion(m.Version); !ok || len(m.SHA256) != 64 || m.Size <= 0 ||
		!regexp.MustCompile(`^[A-Za-z0-9._-]+\.zip$`).MatchString(m.File) {
		return nil, errors.New("更新说明内容不完整")
	}
	return &m, nil
}

func parseSeed(s string) ([]byte, error) {
	b, err := hex.DecodeString(strings.TrimSpace(s))
	if err != nil || len(b) != ed25519.SeedSize {
		return nil, errors.New("签名私钥应该是 64 位十六进制")
	}
	return b, nil
}

func publicKeyOf(seed []byte) string {
	return base64.StdEncoding.EncodeToString(ed25519.NewKeyFromSeed(seed).Public().(ed25519.PublicKey))
}

func parseVersion(s string) ([3]int, bool) {
	var v [3]int
	m := regexp.MustCompile(`^v?(\d{1,6})\.(\d{1,6})(?:\.(\d{1,6}))?$`).FindStringSubmatch(strings.TrimSpace(s))
	if m == nil {
		return v, false
	}
	for i := range v {
		v[i], _ = strconv.Atoi(m[i+1])
	}
	return v, true
}

// newer：a 比 b 新
func newer(a, b string) bool {
	x, ok1 := parseVersion(a)
	y, ok2 := parseVersion(b)
	if !ok1 || !ok2 {
		return false
	}
	for i := range x {
		if x[i] != y[i] {
			return x[i] > y[i]
		}
	}
	return false
}

// appVersion：脚本（VERSION 文件）和程序各有版本号，取旧的那个——只更新了一半时还会提示更新
func appVersion(p Paths) string {
	v := p.Version()
	if buildVersion != "" && newer(v, buildVersion) {
		return buildVersion
	}
	return v
}
