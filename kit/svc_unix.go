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
	"time"
)

// macOS：内核是 launchd 的系统守护进程，做法和 macos/scripts/common.sh 里的 start_service / stop_service 一样

const (
	coreLabel = "com.mihomo-kit.mihomo"
	corePlist = "/Library/LaunchDaemons/" + coreLabel + ".plist"
)

type launchdKernel struct{ p Paths }

func systemKernel(p Paths) kernelService {
	if testService != "" {
		return scriptKernel(testService)
	}
	return launchdKernel{p}
}

// rootctl：以管理员身份跑 launchctl。不是 root 时走 sudo -n，只认装菜单栏图标时放行过的那三条固定命令
func rootctl(args ...string) error {
	name, all := "/bin/launchctl", args
	if os.Geteuid() != 0 {
		name, all = "/usr/bin/sudo", append([]string{"-n", "/bin/launchctl"}, args...)
	}
	out, err := exec.Command(name, all...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("launchctl %s：%s", args[0], strings.TrimSpace(string(out)))
	}
	return nil
}

func (launchdKernel) print() (string, bool) {
	if runtime.GOOS != "darwin" {
		return "", false
	}
	out, err := exec.Command("/bin/launchctl", "print", "system/"+coreLabel).Output()
	return string(out), err == nil
}

func (k launchdKernel) Running() bool {
	out, ok := k.print()
	return ok && strings.Contains(out, "\n\tstate = running")
}

func (k launchdKernel) pids() []int {
	out, err := exec.Command("/bin/ps", "-axo", "pid=,comm=").Output()
	if err != nil {
		return nil
	}
	var pids []int
	for _, l := range strings.Split(string(out), "\n") {
		id, comm, _ := strings.Cut(strings.TrimSpace(l), " ")
		if n, err := strconv.Atoi(id); err == nil && strings.TrimSpace(comm) == k.p.Kernel() {
			pids = append(pids, n)
		}
	}
	return pids
}

func (k launchdKernel) Stop() error {
	if _, loaded := k.print(); loaded {
		if err := rootctl("bootout", "system/"+coreLabel); err != nil {
			if _, still := k.print(); still {
				return err
			}
		}
	}
	for i := 0; i < 50; i++ {
		if _, loaded := k.print(); !loaded && len(k.pids()) == 0 {
			return nil
		}
		if i == 40 {
			for _, pid := range k.pids() {
				_ = syscall.Kill(pid, syscall.SIGKILL)
			}
		}
		time.Sleep(500 * time.Millisecond)
	}
	return errors.New("等了 25 秒还没停")
}

func (k launchdKernel) Start() error {
	if k.Running() {
		return nil
	}
	if err := rootctl("enable", "system/"+coreLabel); err != nil {
		return err
	}
	var err error
	for range 5 { // 刚卸下就装上，launchd 偶尔会说还在忙
		if err = rootctl("bootstrap", "system", corePlist); err == nil {
			return nil
		}
		if _, loaded := k.print(); loaded {
			return nil
		}
		time.Sleep(time.Second)
	}
	return err
}

// canServiceQuietly：装菜单栏图标时给过免密授权，就不用再弹密码框
func canServiceQuietly() bool {
	for _, c := range [][]string{{"enable", "system/" + coreLabel}, {"bootstrap", "system", corePlist}, {"bootout", "system/" + coreLabel}} {
		if exec.Command("/usr/bin/sudo", append([]string{"-n", "-l", "/bin/launchctl"}, c...)...).Run() != nil {
			return false
		}
	}
	return true
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// runPrivileged 以管理员身份跑本程序自己的一条内部命令。装了守护进程、又没有免密授权时，由系统弹一次密码框
func runPrivileged(p Paths, why string, args ...string) (func() error, error) {
	args = append([]string{"--root", p.Root}, args...)
	exe := p.DaemonExe()
	if _, err := os.Stat(exe); err != nil {
		if exe, err = os.Executable(); err != nil {
			return nil, err
		}
	}
	cmd := exec.Command(exe, args...)
	if _, err := os.Stat(corePlist); runtime.GOOS == "darwin" && err == nil && os.Geteuid() != 0 && !canServiceQuietly() {
		line := shellQuote(exe)
		for _, a := range args {
			line += " " + shellQuote(a)
		}
		quoted := `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(line+" >/dev/null 2>&1") + `"`
		cmd = exec.Command("/usr/bin/osascript", "-e", "do shell script "+quoted+` with prompt "mihomo-kit 要`+why+`" with administrator privileges`)
	}
	cmd.Dir = p.Root
	var out strings.Builder
	cmd.Stderr = &out
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	return func() error {
		err := cmd.Wait()
		if err != nil && strings.Contains(out.String(), "-128") {
			return errors.New("你在密码框里点了「取消」")
		}
		return err
	}, nil
}

// giveBack：以 root 身份写出来的文件交还给套件目录的主人，不然助手以后改不动
func giveBack(p Paths, names ...string) {
	if os.Geteuid() != 0 {
		return
	}
	fi, err := os.Stat(p.Root)
	if err != nil {
		return
	}
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		for _, n := range names {
			_ = os.Lchown(filepath.Clean(n), int(st.Uid), int(st.Gid))
		}
	}
}

func processNames() []string {
	out, err := exec.Command("/bin/ps", "-axo", "comm=").Output()
	if err != nil {
		return nil
	}
	return strings.Split(string(out), "\n")
}
