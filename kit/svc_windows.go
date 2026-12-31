package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

// Windows：内核是 WinSW 包着的系统服务「mihomo」。停、启和换 bin\mihomo.exe 要管理员，
// 只有 __kernel 这个进程会要（每次换内核弹一次 UAC），助手自己不提权，也不给普通用户开服务的长期权限。

const coreService = "mihomo"

var (
	advapi             = syscall.NewLazyDLL(system32("advapi32.dll"))
	procOpenSCManager  = advapi.NewProc("OpenSCManagerW")
	procOpenService    = advapi.NewProc("OpenServiceW")
	procCloseService   = advapi.NewProc("CloseServiceHandle")
	procQueryService   = advapi.NewProc("QueryServiceStatusEx")
	procControlService = advapi.NewProc("ControlService")
	procStartService   = advapi.NewProc("StartServiceW")
	kernel32           = syscall.NewLazyDLL(system32("kernel32.dll"))
	procImageName      = kernel32.NewProc("QueryFullProcessImageNameW")
	shell32            = syscall.NewLazyDLL(system32("shell32.dll"))
	procShellExecute   = shell32.NewProc("ShellExecuteExW")
	procIsAdmin        = shell32.NewProc("IsUserAnAdmin")
	procForeground     = syscall.NewLazyDLL(system32("user32.dll")).NewProc("GetForegroundWindow")
	ole32              = syscall.NewLazyDLL(system32("ole32.dll"))
	procCoInit         = ole32.NewProc("CoInitializeEx")
	procCoUninit       = ole32.NewProc("CoUninitialize")
)

const (
	svcStopped, svcStartPending, svcStopPending, svcRunning = 1, 2, 3, 4

	errServiceMissing syscall.Errno = 1060
	errAlreadyRunning syscall.Errno = 1056
	errNotActive      syscall.Errno = 1062
	errCancelled      syscall.Errno = 1223
)

type serviceStatus struct {
	Type, State, Accepted, ExitCode, SpecificCode, CheckPoint, WaitHint, PID, Flags uint32
}

type winService struct{ p Paths }

func systemKernel(p Paths) kernelService {
	if testService != "" {
		return scriptKernel(testService)
	}
	return winService{p}
}

// with 打开服务做一件事。access 只要用得到的权限
func (winService) with(access uint32, do func(h uintptr) error) error {
	const connect = 0x0001
	scm, _, err := procOpenSCManager.Call(0, 0, connect)
	if scm == 0 {
		return err
	}
	defer procCloseService.Call(scm)
	name, _ := syscall.UTF16PtrFromString(coreService)
	h, _, err := procOpenService.Call(scm, uintptr(unsafe.Pointer(name)), uintptr(access))
	if h == 0 {
		return err
	}
	defer procCloseService.Call(h)
	return do(h)
}

const (
	accessQuery = 0x0004
	accessStart = 0x0010
	accessStop  = 0x0020
)

func queryService(h uintptr) (st serviceStatus, err error) {
	var need uint32
	ok, _, e := procQueryService.Call(h, 0, uintptr(unsafe.Pointer(&st)), unsafe.Sizeof(st), uintptr(unsafe.Pointer(&need)))
	if ok == 0 {
		err = e
	}
	return
}

func (s winService) status() (st serviceStatus, err error) {
	err = s.with(accessQuery, func(h uintptr) error {
		st, err = queryService(h)
		return err
	})
	return
}

func (s winService) installed() bool {
	_, err := s.status()
	return err == nil
}

func (s winService) Running() bool {
	st, err := s.status()
	return err == nil && st.State != svcStopped && st.State != svcStopPending
}

func (s winService) waitState(h uintptr, want uint32, limit time.Duration) error {
	for end := time.Now().Add(limit); time.Now().Before(end); time.Sleep(200 * time.Millisecond) {
		st, err := queryService(h)
		if err != nil {
			return err
		}
		if st.State == want {
			return nil
		}
		if want == svcRunning && st.State == svcStopped {
			return fmt.Errorf("服务一启动就停了（退出码 %d）", st.ExitCode)
		}
	}
	return errors.New("等了太久，服务的状态没有变")
}

func (s winService) Stop() error {
	err := s.with(accessQuery|accessStop, func(h uintptr) error {
		if st, err := queryService(h); err == nil && st.State == svcStopped {
			return nil
		}
		var out [7]uint32
		if ok, _, e := procControlService.Call(h, 1, uintptr(unsafe.Pointer(&out))); ok == 0 && !errors.Is(e, errNotActive) {
			// 正在启动 / 正在停的时候不收命令，等它停
			if st, qerr := queryService(h); qerr != nil || st.State == svcRunning {
				return e
			}
		}
		return s.waitState(h, svcStopped, 40*time.Second)
	})
	if err != nil && !errors.Is(err, errServiceMissing) {
		return err
	}
	// 服务停了，内核进程可能还在收尾；赖着不走的结束掉（只认本套件 bin 里的那个）
	for i := 0; i < 50; i++ {
		pids := processesOf(s.p.Kernel())
		if len(pids) == 0 {
			return nil
		}
		if i == 25 {
			for _, pid := range pids {
				if proc, err := os.FindProcess(int(pid)); err == nil {
					_ = proc.Kill()
				}
			}
		}
		time.Sleep(200 * time.Millisecond)
	}
	return errors.New("内核进程没有退出")
}

func (s winService) Start() error {
	return s.with(accessQuery|accessStart, func(h uintptr) error {
		for i := 0; ; i++ {
			ok, _, e := procStartService.Call(h, 0, 0)
			if ok != 0 || errors.Is(e, errAlreadyRunning) {
				break
			}
			if i >= 10 {
				return e
			}
			time.Sleep(500 * time.Millisecond)
		}
		return s.waitState(h, svcRunning, 30*time.Second)
	})
}

// processesOf：正在运行的、程序文件正好是 exe 的进程
func processesOf(exe string) []uint32 {
	snap, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil
	}
	defer syscall.CloseHandle(snap)
	var e syscall.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	var out []uint32
	for err = syscall.Process32First(snap, &e); err == nil; err = syscall.Process32Next(snap, &e) {
		if strings.EqualFold(syscall.UTF16ToString(e.ExeFile[:]), filepath.Base(exe)) && strings.EqualFold(imageOf(e.ProcessID), exe) {
			out = append(out, e.ProcessID)
		}
	}
	return out
}

func imageOf(pid uint32) string {
	h, err := syscall.OpenProcess(0x1000, false, pid)
	if err != nil {
		return ""
	}
	defer syscall.CloseHandle(h)
	buf := make([]uint16, 1024)
	n := uint32(len(buf))
	if ok, _, _ := procImageName.Call(uintptr(h), 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&n))); ok == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}

func elevated() bool {
	ok, _, _ := procIsAdmin.Call()
	return ok != 0
}

type shellExecuteInfo struct {
	size                        uint32
	mask                        uint32
	hwnd                        uintptr
	verb, file, parameters, dir *uint16
	show                        int32
	instApp                     uintptr
	idList                      uintptr
	class                       *uint16
	keyClass                    uintptr
	hotKey                      uint32
	icon                        uintptr
	process                     syscall.Handle
}

// runElevated 弹一次 UAC，以管理员身份启动 exe；用户点「否」返回说明
func runElevated(exe, dir string, args ...string) (syscall.Handle, error) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	const apartment, noOLE1 = 0x2, 0x4
	if hr, _, _ := procCoInit.Call(0, apartment|noOLE1); int32(hr) >= 0 {
		defer procCoUninit.Call()
	}
	var quoted []string
	for _, a := range args {
		quoted = append(quoted, syscall.EscapeArg(a))
	}
	verb, _ := syscall.UTF16PtrFromString("runas")
	file, err := syscall.UTF16PtrFromString(exe)
	if err != nil {
		return 0, err
	}
	params, err := syscall.UTF16PtrFromString(strings.Join(quoted, " "))
	if err != nil {
		return 0, err
	}
	cwd, err := syscall.UTF16PtrFromString(dir)
	if err != nil {
		return 0, err
	}
	const keepProcess, noAsync = 0x40, 0x100
	info := shellExecuteInfo{mask: keepProcess | noAsync, verb: verb, file: file, parameters: params, dir: cwd}
	info.size = uint32(unsafe.Sizeof(info))
	// 挂在用户眼前的窗口（浏览器）上，确认框才会直接弹到前面，而不是在任务栏里闪
	info.hwnd, _, _ = procForeground.Call()
	if ok, _, e := procShellExecute.Call(uintptr(unsafe.Pointer(&info))); ok == 0 {
		if errors.Is(e, errCancelled) {
			return 0, errors.New("你在系统确认框里点了「否」")
		}
		return 0, e
	}
	if info.process == 0 {
		return 0, errors.New("系统没有启动它")
	}
	return info.process, nil
}

// runPrivileged 以管理员身份跑本程序自己的一条内部命令。装了系统服务才需要，会弹一次确认框
func runPrivileged(p Paths, _ string, args ...string) (func() error, error) {
	args = append([]string{"--root", p.Root}, args...)
	exe := p.DaemonExe()
	if _, err := os.Stat(exe); err != nil {
		if exe, err = os.Executable(); err != nil {
			return nil, err
		}
	}
	if testService != "" || elevated() || !(winService{p}).installed() {
		cmd := exec.Command(exe, args...)
		cmd.Dir = p.Root
		hideWindow(cmd)
		if err := cmd.Start(); err != nil {
			return nil, err
		}
		return cmd.Wait, nil
	}
	h, err := runElevated(exe, p.Root, args...)
	if err != nil {
		return nil, err
	}
	return func() error {
		defer syscall.CloseHandle(h)
		if _, err := syscall.WaitForSingleObject(h, uint32(swapMax/time.Millisecond)); err != nil {
			return err
		}
		var code uint32
		if err := syscall.GetExitCodeProcess(h, &code); err != nil {
			return err
		}
		if code != 0 {
			return fmt.Errorf("退出码 %d", code)
		}
		return nil
	}, nil
}

func giveBack(Paths, ...string) {} // data\ 的权限是继承的，管理员写的文件本人也能改

func processNames() []string {
	snap, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil
	}
	defer syscall.CloseHandle(snap)
	var e syscall.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	var out []string
	for err = syscall.Process32First(snap, &e); err == nil; err = syscall.Process32Next(snap, &e) {
		out = append(out, syscall.UTF16ToString(e.ExeFile[:]))
	}
	return out
}
