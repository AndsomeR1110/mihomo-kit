package main

import (
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strings"
	"syscall"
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
