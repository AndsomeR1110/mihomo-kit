package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// Paths：套件目录里各处的位置。助手只往 data/ 写自己的东西；改 config/ 都走专门的函数（先备份、先校验）。
type Paths struct{ Root string }

func (p Paths) join(s ...string) string { return filepath.Join(append([]string{p.Root}, s...)...) }
func (p Paths) Bin() string             { return p.join("bin") }
func (p Paths) Config() string          { return p.join("config") }
func (p Paths) ConfigFile() string      { return p.join("config", "config.yaml") }
func (p Paths) Private() string         { return p.join("config", "private") }
func (p Paths) Data() string            { return p.join("data") }
func (p Paths) Logs() string            { return p.join("logs") }
func (p Paths) Backup() string          { return p.join("backup") }
func (p Paths) TokenFile() string       { return p.join("data", "token") }
func (p Paths) EndpointFile() string    { return p.join("data", "endpoint.json") }
func (p Paths) SettingsFile() string    { return p.join("data", "settings.json") }
func (p Paths) UpdateDir() string       { return p.join("data", "update") }

func (p Paths) Kernel() string {
	if runtime.GOOS == "windows" {
		return p.join("bin", "mihomo.exe")
	}
	return p.join("bin", "mihomo")
}

// CLIExe / DaemonExe：命令行程序和后台程序。Windows 上是两个文件（后台那个没有黑窗口），macOS 上是同一个。
func (p Paths) CLIExe() string {
	if runtime.GOOS == "windows" {
		return p.join("bin", "kit.exe")
	}
	return p.join("bin", "kit")
}

func (p Paths) DaemonExe() string {
	if runtime.GOOS == "windows" {
		return p.join("bin", "mihomo-kit.exe")
	}
	return p.join("bin", "kit")
}

func isRoot(dir string) bool {
	if _, err := os.Stat(filepath.Join(dir, "VERSION")); err != nil {
		return false
	}
	_, err := os.Stat(filepath.Join(dir, "config", "config.template.yaml"))
	return err == nil
}

// findRoot：--root > 环境变量 MIHOMO_KIT_ROOT > 程序自己所在的 bin/ 的上一级 > 从当前目录往上找
func findRoot(flag string) (Paths, error) {
	for _, d := range []string{flag, os.Getenv("MIHOMO_KIT_ROOT")} {
		if d == "" {
			continue
		}
		abs, err := filepath.Abs(d)
		if err != nil || !isRoot(abs) {
			return Paths{}, errors.New("这里不是 mihomo-kit 的目录：" + d)
		}
		return Paths{abs}, nil
	}
	if exe, err := os.Executable(); err == nil {
		if r, err := filepath.EvalSymlinks(exe); err == nil {
			exe = r
		}
		if d := filepath.Dir(filepath.Dir(exe)); isRoot(d) {
			return Paths{d}, nil
		}
	}
	if d, err := os.Getwd(); err == nil {
		for {
			if isRoot(d) {
				return Paths{d}, nil
			}
			up := filepath.Dir(d)
			if up == d {
				break
			}
			d = up
		}
	}
	return Paths{}, errors.New("找不到 mihomo-kit 的目录，用 --root <套件目录> 指明")
}

func (p Paths) Version() string {
	b, err := os.ReadFile(p.join("VERSION"))
	if err != nil {
		return "0.0.0"
	}
	return strings.TrimSpace(strings.TrimPrefix(string(b), "\ufeff"))
}

// writeFileAtomic：先写同目录的临时文件再改名，断电也不会留下半份
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	_, werr := tmp.Write(data)
	serr := tmp.Sync()
	cerr := tmp.Close()
	if err := errors.Join(werr, serr, cerr); err != nil {
		os.Remove(name)
		return err
	}
	_ = os.Chmod(name, perm)
	// Windows 上杀毒软件扫描时会短暂占住目标文件，多试几次
	for i := 0; ; i++ {
		if err = os.Rename(name, path); err == nil {
			return nil
		}
		if i >= 10 {
			os.Remove(name)
			return err
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func writeJSONFile(path string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(path, append(b, '\n'), 0o600)
}

func readJSONFile(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

func readText(path string) string {
	b, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return string(b)
}
