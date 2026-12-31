//go:build !windows

package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
)

const agentLabel = "com.mihomo-kit.helper"

func protectDir(dir string) error { return os.Chmod(dir, 0o700) }

func hideWindow(*exec.Cmd) {}

func spawnDetached(exe, dir string, args ...string) error {
	cmd := exec.Command(exe, args...)
	cmd.Dir = dir
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}

func processAlive(pid int) bool {
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}

func openBrowser(url string) error {
	if runtime.GOOS == "darwin" {
		return exec.Command("/usr/bin/open", url).Run()
	}
	return exec.Command("xdg-open", url).Run()
}

func agentPlist() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, "Library", "LaunchAgents", agentLabel+".plist")
}

func guiDomain() string { return fmt.Sprintf("gui/%d", os.Getuid()) }

func launchctl(args ...string) error {
	out, err := exec.Command("/bin/launchctl", args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("launchctl %s：%s", args[0], strings.TrimSpace(string(out)))
	}
	return nil
}

func xmlText(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace(s)
}

func autostartOn(p Paths) bool {
	if runtime.GOOS != "darwin" {
		return false
	}
	b, err := os.ReadFile(agentPlist())
	return err == nil && strings.Contains(string(b), "<string>"+xmlText(p.DaemonExe())+"</string>")
}

// setAutostart：macOS 用当前用户的 LaunchAgent（登录后启动，异常退出自动拉起，不需要管理员）
func setAutostart(p Paths, on bool) error {
	if runtime.GOOS != "darwin" {
		return errors.New("这个系统不支持登录自启")
	}
	file := agentPlist()
	if !on {
		// 只删登记，不 bootout：正在运行的助手（可能就是自己）继续跑到注销
		err := os.Remove(file)
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return err
	}
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		return err
	}
	text := `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>` + agentLabel + `</string>
    <key>ProgramArguments</key>
    <array>
        <string>` + xmlText(p.DaemonExe()) + `</string>
        <string>serve</string>
        <string>--root</string>
        <string>` + xmlText(p.Root) + `</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>AbandonProcessGroup</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
`
	return writeFileAtomic(file, []byte(text), 0o644)
}

func startDaemon(p Paths) error {
	if autostartOn(p) {
		target := guiDomain() + "/" + agentLabel
		if launchctl("kickstart", target) == nil {
			return nil
		}
		_ = launchctl("bootout", target)
		if launchctl("bootstrap", guiDomain(), agentPlist()) == nil {
			return nil
		}
	}
	return spawnDetached(p.DaemonExe(), p.Root, "serve", "--root", p.Root)
}

// restartSelf：由 launchd 拉起的，异常退出后 launchd 会重新启动它（这时去 kickstart 自己是没用的）
func restartSelf(p Paths) error {
	if runtime.GOOS == "darwin" && os.Getppid() == 1 && autostartOn(p) {
		return errors.New("退回完成，等 launchd 用旧版程序重新启动")
	}
	return spawnDetached(p.DaemonExe(), p.Root, "serve", "--root", p.Root)
}

// rebuildTray：装过菜单栏图标的，用新源码重新编译一份换上
func rebuildTray(p Paths) string {
	if runtime.GOOS != "darwin" {
		return ""
	}
	if _, err := os.Stat(p.join("macos", "menubar", "MihomoBar.app")); err != nil {
		return ""
	}
	if err := exec.Command("/bin/bash", p.join("macos", "menubar", "build.sh"), "--no-sudoers", "--no-pause").Run(); err != nil {
		return "菜单栏图标没能一起更新，旧的还能用；想换新的请双击 macos/menubar/install.command"
	}
	return ""
}

func refuseElevated() error {
	if runtime.GOOS == "darwin" && os.Geteuid() == 0 {
		return errors.New("请不要用 sudo 运行助手，它不需要管理员")
	}
	return nil
}

func writeConfigFile(path string, data []byte, perm os.FileMode) error {
	return writeFileAtomic(path, data, perm)
}

const networksetup = "/usr/sbin/networksetup"

var errNoSysProxy = errors.New("这个系统没有「系统代理」开关")

// sysProxyGet：系统代理现在指向哪（没开返回空）
func sysProxyGet() (string, error) {
	if runtime.GOOS != "darwin" {
		return "", errNoSysProxy
	}
	out, err := exec.Command("/usr/sbin/scutil", "--proxy").Output()
	if err != nil {
		return "", err
	}
	v := map[string]string{}
	for _, l := range strings.Split(string(out), "\n") {
		if k, x, ok := strings.Cut(l, " : "); ok {
			v[strings.TrimSpace(k)] = strings.TrimSpace(x)
		}
	}
	if v["HTTPSEnable"] != "1" {
		return "", nil
	}
	return v["HTTPSProxy"] + ":" + v["HTTPSPort"], nil
}

func networkServices() []string {
	out, err := exec.Command(networksetup, "-listallnetworkservices").Output()
	if err != nil {
		return nil
	}
	var names []string
	for i, l := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		if i > 0 && l != "" && !strings.HasPrefix(l, "*") { // 第一行是说明，带 * 的是停用的
			names = append(names, l)
		}
	}
	return names
}

// sysProxySet 给每个网络服务（Wi-Fi、网线……）都设上；addr 为空 = 关掉
func sysProxySet(addr string) error {
	if runtime.GOOS != "darwin" {
		return errNoSysProxy
	}
	kinds := []string{"webproxy", "securewebproxy", "socksfirewallproxy"}
	host, port, _ := strings.Cut(addr, ":")
	if addr != "" {
		if _, err := strconv.Atoi(port); err != nil {
			return errors.New("端口不对")
		}
	}
	done := 0
	var last string
	for _, svc := range networkServices() {
		ok := true
		run := func(args ...string) {
			// 失败时它常常退出码还是 0，只在输出里写 Error
			if out, err := exec.Command(networksetup, args...).CombinedOutput(); err != nil || strings.Contains(string(out), "rror") || strings.Contains(string(out), "requires admin") {
				ok, last = false, strings.TrimSpace(string(out))
			}
		}
		for _, k := range kinds {
			if addr == "" {
				run("-set"+k+"state", svc, "off")
			} else {
				run("-set"+k, svc, host, port)
				run("-set"+k+"state", svc, "on")
			}
		}
		if addr != "" {
			run("-setproxybypassdomains", svc, "localhost", "127.0.0.1", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "*.local", "169.254/16")
		}
		if ok {
			done++
		}
	}
	if done == 0 {
		return fmt.Errorf("系统不让改代理设置（要用管理员账户登录）：%s", last)
	}
	return nil
}

func flushDNS() {
	if runtime.GOOS == "darwin" {
		_ = exec.Command("/usr/bin/dscacheutil", "-flushcache").Run()
	}
}

func startKernel(Paths) error { return errors.New("需要管理员") }

func system32(name string) string { return name } // 只有 Windows 用得到

func alert(string) {}
