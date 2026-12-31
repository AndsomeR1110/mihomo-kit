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

	Kernel *KernelRelease `json:"kernel,omitempty"` // 推荐的 mihomo 内核。1.2.0 及更早的助手不认识这一项，会直接忽略
}

// KernelRelease：一个内核版本，以及各系统该下载哪个文件
type KernelRelease struct {
	Version string                 `json:"version"` // 不带 v
	Date    string                 `json:"date,omitempty"`
	Notes   string                 `json:"notes,omitempty"`
	Assets  map[string]KernelAsset `json:"assets"` // 键：windows-amd64、darwin-arm64……
}

type KernelAsset struct {
	File      string `json:"file"`
	Size      int64  `json:"size,omitempty"`
	SHA256    string `json:"sha256"`               // 压缩包的
	BinSHA256 string `json:"bin_sha256,omitempty"` // 解开以后程序本身的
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
	if m.Kernel != nil && !m.Kernel.valid() { // 内核这一项写坏了不影响套件自己更新
		m.Kernel = nil
	}
	return &m, nil
}

var (
	hexSum     = regexp.MustCompile(`^[0-9a-fA-F]{64}$`)
	kernelFile = regexp.MustCompile(`^mihomo-[A-Za-z0-9._-]+\.(zip|gz)$`)
)

func (r *KernelRelease) valid() bool {
	if _, ok := parseVersion(r.Version); !ok || len(r.Assets) == 0 {
		return false
	}
	for _, a := range r.Assets {
		if !a.valid() {
			return false
		}
	}
	return true
}

func (a KernelAsset) valid() bool {
	return kernelFile.MatchString(a.File) && a.Size >= 0 && hexSum.MatchString(a.SHA256) && (a.BinSHA256 == "" || hexSum.MatchString(a.BinSHA256))
}

// pinnedKernel：发布时把 scripts/trusted-assets.sha256 里固定的那一版内核写进更新说明，作为推荐版本
func pinnedKernel(version, pins string) (*KernelRelease, error) {
	sums := map[string]string{}
	for _, l := range strings.Split(pins, "\n") {
		if f := strings.Fields(l); len(f) == 2 && hexSum.MatchString(f[0]) {
			sums[f[1]] = strings.ToLower(f[0])
		}
	}
	version = strings.TrimPrefix(version, "v")
	r := &KernelRelease{Version: version, Assets: map[string]KernelAsset{}}
	for platform, ext := range map[string][2]string{"windows-amd64": {".zip", ".exe"}, "darwin-amd64": {".gz", ""}, "darwin-arm64": {".gz", ""}} {
		file := "mihomo-" + platform + "-v" + version + ext[0]
		a := KernelAsset{File: file, SHA256: sums[file], BinSHA256: sums["mihomo-"+platform+ext[1]]}
		if a.SHA256 == "" || a.BinSHA256 == "" {
			return nil, errors.New("摘要清单里缺 " + file)
		}
		r.Assets[platform] = a
	}
	if !r.valid() {
		return nil, errors.New("内核版本或摘要写得不对")
	}
	return r, nil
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
