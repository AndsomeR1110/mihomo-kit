package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// 换装：由旧助手的一份副本在单独的进程里做，所以能把助手自己也换掉。
// 每换一个文件都先把旧的放进 backup/update-<旧版本>/ 并记进 journal，任何一步不对都按 journal 退回。

var startLimit = "40s" // 新版助手多久没起来就退回；自动测试编译时会改短

type applyJob struct {
	From   string   `json:"from"`
	To     string   `json:"to"`
	Stage  string   `json:"stage"`
	Backup string   `json:"backup"`
	PID    int      `json:"pid"`   // 换装进程
	Files  []string `json:"files"` // 要换的（相对套件目录，/ 分隔）
	Ready  bool     `json:"ready"` // 旧文件已经全部备份好、可以开始换了；这时 Files 里备份没有的就是新增的
}

// ApplyRecord：上一次更新的结果，给网页、托盘看
type ApplyRecord struct {
	From  string    `json:"from"`
	To    string    `json:"to"`
	OK    bool      `json:"ok"`
	Error string    `json:"error,omitempty"`
	Note  string    `json:"note,omitempty"`
	At    time.Time `json:"at"`
}

func applyRecordFile(p Paths) string { return filepath.Join(p.Data(), "last-update.json") }
func journalFile(p Paths) string     { return filepath.Join(p.UpdateDir(), "journal.json") }

func readApplyRecord(p Paths) *ApplyRecord {
	var r ApplyRecord
	if readJSONFile(applyRecordFile(p), &r) != nil {
		return nil
	}
	return &r
}

// startApply 试跑新程序、写好任务单、启动换装进程
func startApply(p Paths, stage, from, to string) error {
	files, err := stagedFiles(stage)
	if err != nil {
		return err
	}
	if err := trialRun(stage, to); err != nil {
		return err
	}
	job := applyJob{From: from, To: to, Stage: stage, Files: files, Backup: p.join("backup", "update-"+from)}
	runner := filepath.Join(p.UpdateDir(), "updater"+exeSuffix())
	if err := copyFile(p.DaemonExe(), runner, 0o755); err != nil {
		// 开发时不是从 bin/ 里跑的：用正在运行的这个
		self, e2 := os.Executable()
		if e2 != nil {
			return err
		}
		if err := copyFile(self, runner, 0o755); err != nil {
			return err
		}
	}
	if err := writeJSONFile(journalFile(p), job); err != nil {
		return err
	}
	return spawnDetached(runner, p.Root, "__apply", "--root", p.Root)
}

// trialRun：新程序先在暂存目录里跑一下，跑不起来（系统不支持、被杀毒拦了）就不换
func trialRun(stage, to string) error {
	name := "bin/kit" + map[string]string{"windows": ".exe"}[runtime.GOOS]
	if runtime.GOOS != "windows" {
		name = "bin/kit-" + runtime.GOOS + "-" + runtime.GOARCH
	}
	exe := filepath.Join(stage, filepath.FromSlash(name))
	_ = os.Chmod(exe, 0o755)
	cmd := exec.Command(exe, "__selftest")
	hideWindow(cmd)
	out, err := cmd.Output()
	if err != nil {
		return fmt.Errorf("新版程序在这台电脑上跑不起来（%v）", err)
	}
	if got := strings.TrimSpace(string(out)); got != "ok "+to {
		return fmt.Errorf("新版程序报的版本不对：%q", got)
	}
	return nil
}

func stagedFiles(stage string) ([]string, error) {
	var out []string
	err := filepath.WalkDir(stage, func(name string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		rel, err := filepath.Rel(stage, name)
		out = append(out, filepath.ToSlash(rel))
		return err
	})
	return out, err
}

// runApply：换装进程的主体
func runApply(p Paths) error {
	var job applyJob
	if err := readJSONFile(journalFile(p), &job); err != nil {
		return err
	}
	job.PID = os.Getpid()
	if err := writeJSONFile(journalFile(p), job); err != nil {
		return err
	}
	log.Printf("更新 %s → %s，%d 个文件", job.From, job.To, len(job.Files))
	stopDaemon(p)
	err := swapIn(p, &job)
	if err == nil {
		if err = startDaemon(p); err == nil {
			limit, _ := time.ParseDuration(startLimit)
			err = waitDaemon(p, job.To, limit)
		}
		if err != nil {
			err = fmt.Errorf("新版助手没有正常起来：%w", err)
		}
	}
	rec := ApplyRecord{From: job.From, To: job.To, OK: err == nil, At: time.Now()}
	if err != nil {
		log.Printf("%v，退回 %s", err, job.From)
		rec.Error = err.Error()
		stopDaemon(p)
		if e := swapBack(p, &job); e != nil {
			rec.Error += "；退回时也有文件没换回去：" + e.Error()
		}
	} else {
		// 托盘 / 菜单栏是在用户电脑上现编译的，装过才重编；编不过保留旧的
		rec.Note = rebuildTray(p)
	}
	_ = os.Remove(journalFile(p))
	if err != nil {
		// 等旧助手回来了再写结果：等着看结果的命令行、网页这时才好说「已退回」。
		// macOS 的 launchd 会让刚退出过的程序歇 10 秒再起，所以多等一会
		if e := startDaemon(p); e == nil {
			e = waitDaemon(p, job.From, 30*time.Second)
			if e != nil {
				rec.Error += "；旧版助手也没起来，重新登录或双击 kit 试试"
			}
		}
	}
	_ = writeJSONFile(applyRecordFile(p), rec)
	_ = os.RemoveAll(job.Stage)
	pruneUpdateBackups(p, job.Backup)
	return err
}

// orderFiles：程序和 VERSION 放最后换
func orderFiles(files []string) []string {
	var head, tail []string
	for _, f := range files {
		if strings.HasPrefix(f, "bin/") || f == "VERSION" {
			tail = append(tail, f)
		} else {
			head = append(head, f)
		}
	}
	return append(head, tail...)
}

func swapIn(p Paths, job *applyJob) error {
	if err := os.RemoveAll(job.Backup); err != nil {
		return err
	}
	// 先把要换的旧文件全部备份好，再动第一个文件
	type step struct{ src, dst string }
	var steps []step
	for _, rel := range orderFiles(job.Files) {
		dst, rule := packageRule(rel, runtime.GOOS, runtime.GOARCH)
		if rule == ruleSkip {
			continue
		}
		target := p.join(filepath.FromSlash(dst))
		if fi, err := os.Lstat(target); err == nil {
			if rule == ruleMissing {
				continue
			}
			if !fi.Mode().IsRegular() {
				return fmt.Errorf("%s 不是普通文件，不换", dst)
			}
			if err := copyFile(target, filepath.Join(job.Backup, filepath.FromSlash(dst)), fi.Mode().Perm()); err != nil {
				return fmt.Errorf("备份 %s：%w", dst, err)
			}
		}
		steps = append(steps, step{filepath.Join(job.Stage, filepath.FromSlash(rel)), dst})
	}
	job.Files, job.Ready = nil, true
	for _, s := range steps {
		job.Files = append(job.Files, s.dst)
	}
	if err := writeJSONFile(journalFile(p), job); err != nil {
		return err
	}
	for _, s := range steps {
		fi, err := os.Stat(s.src)
		if err != nil {
			return err
		}
		mode := fi.Mode().Perm()
		if strings.HasPrefix(s.dst, "bin/") {
			mode = 0o755
		}
		if err := replaceFile(s.src, p.join(filepath.FromSlash(s.dst)), mode); err != nil {
			return fmt.Errorf("换 %s：%w", s.dst, err)
		}
	}
	return nil
}

func swapBack(p Paths, job *applyJob) error {
	if !job.Ready {
		return nil // 还没开始换
	}
	var errs []error
	for _, rel := range job.Files {
		dst := p.join(filepath.FromSlash(rel))
		old := filepath.Join(job.Backup, filepath.FromSlash(rel))
		fi, err := os.Stat(old)
		if errors.Is(err, fs.ErrNotExist) {
			// 备份里没有 = 这次新增的
			if err := os.Remove(dst); err != nil && !errors.Is(err, fs.ErrNotExist) {
				errs = append(errs, err)
			}
			continue
		}
		if err == nil {
			err = replaceFile(old, dst, fi.Mode().Perm())
		}
		if err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

// recoverUpdate：助手启动时调用。journal 还在而换装进程已经不在，说明上次换到一半断了（断电、被杀），整套退回。
// 返回 true 表示刚退回过文件，本进程该重启。
func recoverUpdate(p Paths) bool {
	cleanOldExes(p)
	var job applyJob
	if readJSONFile(journalFile(p), &job) != nil || job.PID == 0 {
		return false
	}
	if job.PID == os.Getpid() || processAlive(job.PID) {
		return false
	}
	err := swapBack(p, &job)
	rec := ApplyRecord{From: job.From, To: job.To, At: time.Now(), Error: "上次更新到一半中断了，已退回 " + job.From}
	if err != nil {
		rec.Error += "；有文件没换回去：" + err.Error()
	}
	_ = writeJSONFile(applyRecordFile(p), rec)
	_ = os.RemoveAll(p.UpdateDir())
	log.Print(rec.Error)
	return true
}

func waitDaemon(p Paths, version string, limit time.Duration) error {
	deadline := time.Now().Add(limit)
	last := errors.New("没有响应")
	for time.Now().Before(deadline) {
		if e, err := findDaemon(p); err == nil {
			if e.Version == version {
				return nil
			}
			last = fmt.Errorf("跑起来的是 %s，不是 %s", e.Version, version)
		}
		time.Sleep(300 * time.Millisecond)
	}
	return last
}

func pruneUpdateBackups(p Paths, keep string) {
	dirs, _ := filepath.Glob(filepath.Join(p.Backup(), "update-*"))
	for _, d := range dirs {
		if d != keep {
			_ = os.RemoveAll(d)
		}
	}
}

func copyFile(src, dst string, perm os.FileMode) error {
	r, err := os.Open(src)
	if err != nil {
		return err
	}
	defer r.Close()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	w, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, perm)
	if err != nil {
		return err
	}
	if _, err := io.Copy(w, r); err != nil {
		w.Close()
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	return os.Chmod(dst, perm)
}

// replaceFile 把 src 的内容放到 dst：先写到旁边再改名。
// Windows 上正在运行的 exe 不能覆盖，但可以改名：先把它挪成 .old-xxxx，下次启动再清掉
func replaceFile(src, dst string, perm os.FileMode) error {
	tmp := dst + ".new"
	if err := copyFile(src, tmp, perm); err != nil {
		os.Remove(tmp)
		return err
	}
	var err error
	for i := 0; i < 20; i++ {
		if err = os.Rename(tmp, dst); err == nil {
			return nil
		}
		if i == 3 && strings.HasSuffix(strings.ToLower(dst), ".exe") {
			_ = os.Rename(dst, dst+".old-"+randomHex(3))
		}
		time.Sleep(100 * time.Millisecond)
	}
	os.Remove(tmp)
	return err
}

func cleanOldExes(p Paths) {
	old, _ := filepath.Glob(filepath.Join(p.Bin(), "*.exe.old-*"))
	for _, f := range old {
		_ = os.Remove(f)
	}
}

func exeSuffix() string {
	if runtime.GOOS == "windows" {
		return ".exe"
	}
	return ""
}

func hashFile(name string) (sum string, size int64, err error) {
	f, err := os.Open(name)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	size, err = io.Copy(h, f)
	return hex.EncodeToString(h.Sum(nil)), size, err
}
