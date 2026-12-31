package main

import (
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

const (
	createNoWindow  = 0x08000000
	detachedProcess = 0x00000008
	runKey          = `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`
	runValue        = "mihomo-kit"
)

func hideWindow(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
}

func system32(name string) string {
	root := os.Getenv("SystemRoot")
	if root == "" {
		root = `C:\Windows`
	}
	return filepath.Join(root, "System32", name)
}

// protectDir：C:\ 下新建的目录默认所有登录用户都能读写，收紧到系统、管理员和本人
func protectDir(dir string) error {
	u, err := user.Current()
	if err != nil {
		return err
	}
	cmd := exec.Command(system32("icacls.exe"), dir, "/inheritance:r", "/grant:r",
		"*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F", "*"+u.Uid+":(OI)(CI)F")
	hideWindow(cmd)
	return cmd.Run()
}

func spawnDetached(exe, dir string, args ...string) error {
	cmd := exec.Command(exe, args...)
	cmd.Dir = dir
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: detachedProcess | syscall.CREATE_NEW_PROCESS_GROUP}
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}

func processAlive(pid int) bool {
	const queryLimited, stillActive = 0x1000, 259
	h, err := syscall.OpenProcess(queryLimited, false, uint32(pid))
	if err != nil {
		return errors.Is(err, syscall.ERROR_ACCESS_DENIED)
	}
	defer syscall.CloseHandle(h)
	var code uint32
	return syscall.GetExitCodeProcess(h, &code) == nil && code == stillActive
}

func openBrowser(url string) error {
	cmd := exec.Command(system32("rundll32.exe"), "url.dll,FileProtocolHandler", url)
	return cmd.Run()
}

func regExe(args ...string) (string, error) {
	cmd := exec.Command(system32("reg.exe"), args...)
	hideWindow(cmd)
	out, err := cmd.Output()
	return string(out), err
}

func autostartOn(p Paths) bool {
	out, err := regExe("query", runKey, "/v", runValue)
	return err == nil && strings.Contains(strings.ToLower(out), strings.ToLower(p.DaemonExe()))
}

// setAutostart：当前用户的登录启动项，不需要管理员
func setAutostart(p Paths, on bool) error {
	if on {
		_, err := regExe("add", runKey, "/v", runValue, "/t", "REG_SZ", "/d", `"`+p.DaemonExe()+`" serve`, "/f")
		return err
	}
	if !autostartOn(p) {
		return nil
	}
	_, err := regExe("delete", runKey, "/v", runValue, "/f")
	return err
}

func startDaemon(p Paths) error {
	return spawnDetached(p.DaemonExe(), p.Root, "serve", "--root", p.Root)
}

// rebuildTray：装过托盘的，用新源码重新编译一份换上（系统自带的 csc，不用装东西）
func rebuildTray(p Paths) string {
	if _, err := os.Stat(p.join("tray", "MihomoTray.exe")); err != nil {
		return ""
	}
	cmd := exec.Command(system32(`WindowsPowerShell\v1.0\powershell.exe`), "-NoProfile", "-ExecutionPolicy", "Bypass",
		"-File", p.join("tray", "build.ps1"), "-Update")
	hideWindow(cmd)
	if err := cmd.Run(); err != nil {
		return "托盘没能一起更新，旧的还能用；想换新的请双击 tray\\install.cmd"
	}
	return ""
}

func restartSelf(p Paths) error { return startDaemon(p) }

func refuseElevated() error { return nil }

// writeConfigFile 用系统的「替换文件」：内容换掉，原文件的权限（只给本人和系统看）留着
func writeConfigFile(path string, data []byte, perm os.FileMode) error {
	if _, err := os.Stat(path); err != nil {
		return writeFileAtomic(path, data, perm)
	}
	tmp := path + ".tmp-" + randomHex(6)
	if err := os.WriteFile(tmp, data, perm); err != nil {
		return err
	}
	defer os.Remove(tmp)
	to, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	from, err := syscall.UTF16PtrFromString(tmp)
	if err != nil {
		return err
	}
	proc := syscall.NewLazyDLL(system32("kernel32.dll")).NewProc("ReplaceFileW")
	if ok, _, _ := proc.Call(uintptr(unsafe.Pointer(to)), uintptr(unsafe.Pointer(from)), 0, 0, 0, 0); ok != 0 {
		return nil
	}
	return os.WriteFile(path, data, perm) // 有程序正开着它时替换不了，直接写
}

const inetKey = `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`

const proxyBypass = `localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>`

var regValue = regexp.MustCompile(`REG_\w+\s+(.*\S)`)

func inetValue(name string) string {
	out, err := regExe("query", inetKey, "/v", name)
	if err != nil {
		return ""
	}
	if m := regValue.FindStringSubmatch(out); m != nil {
		return m[1]
	}
	return ""
}

// sysProxyGet：系统代理现在指向哪（没开返回空）
func sysProxyGet() (string, error) {
	if n, _ := strconv.ParseInt(inetValue("ProxyEnable"), 0, 64); n == 0 {
		return "", nil
	}
	return inetValue("ProxyServer"), nil
}

// sysProxySet 打开并指向 addr；addr 为空 = 关掉。只改当前用户，不需要管理员
func sysProxySet(addr string) error {
	enable := "0"
	if addr != "" {
		enable = "1"
		for _, kv := range [][2]string{{"ProxyServer", addr}, {"ProxyOverride", proxyBypass}} {
			if _, err := regExe("add", inetKey, "/v", kv[0], "/t", "REG_SZ", "/d", kv[1], "/f"); err != nil {
				return errors.New("改不了系统代理设置")
			}
		}
	}
	if _, err := regExe("add", inetKey, "/v", "ProxyEnable", "/t", "REG_DWORD", "/d", enable, "/f"); err != nil {
		return errors.New("改不了系统代理设置")
	}
	// 告诉正在运行的程序设置变了，不用重开浏览器
	set := syscall.NewLazyDLL(system32("wininet.dll")).NewProc("InternetSetOptionW")
	const settingsChanged, refresh = 39, 37
	_, _, _ = set.Call(0, settingsChanged, 0, 0)
	_, _, _ = set.Call(0, refresh, 0, 0)
	return nil
}

func flushDNS() {
	cmd := exec.Command(system32("ipconfig.exe"), "/flushdns")
	hideWindow(cmd)
	_ = cmd.Run()
}

// startKernel：安装时给过当前用户启停这个服务的权限的话，不用管理员就能启动
func startKernel(Paths) error {
	cmd := exec.Command(system32("sc.exe"), "start", "mihomo")
	hideWindow(cmd)
	return cmd.Run()
}

// alert：后台版的程序（mihomo-kit.exe）没有命令行窗口。用户双击快捷方式却打不开时，弹个窗说清楚；
// 登录自启和换装的内部命令不弹，它们写日志
func alert(msg string) {
	if hwnd, _, _ := syscall.NewLazyDLL(system32("kernel32.dll")).NewProc("GetConsoleWindow").Call(); hwnd != 0 || len(os.Args) < 2 || os.Args[1] != "open" {
		return
	}
	text, _ := syscall.UTF16PtrFromString(hideLinks(msg) + "\n\n可以试试开始菜单里的「一键诊断修复」，或重新运行一次安装程序。")
	title, _ := syscall.UTF16PtrFromString("渡光面板没有打开")
	const iconWarning, setForeground = 0x30, 0x10000
	_, _, _ = syscall.NewLazyDLL(system32("user32.dll")).NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(text)), uintptr(unsafe.Pointer(title)), iconWarning|setForeground)
}
