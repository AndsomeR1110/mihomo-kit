package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// 换内核的最后几步，在单独的进程里做：只有它要管理员权限（Windows 弹一次 UAC，macOS 用装菜单栏时给过的授权或弹密码框），
// 助手自己一直是普通身份。每走一步都写进 data/kernel-update/journal.json，网页照着显示，断电了也知道停在哪。
//
//	核对 → 备份旧内核 → 停服务 → 换文件（改名，一瞬间的事）→ 起服务 → 看新内核是不是真的好了
//	新内核没起来、崩了、版本不对、网卡接管没恢复：自动停掉，换回旧内核再起来

var (
	kernelLimit  = "30s" // 新内核多久没就绪就换回去；自动测试编译时会改短
	kernelSettle = "3s"  // 就绪后还要稳稳地跑这么久才算数
)

type kernelJob struct {
	Kind    string    `json:"kind"` // update / rollback
	From    string    `json:"from"`
	To      string    `json:"to"`
	Running bool      `json:"running"` // 换之前服务在跑，换完要起来
	Tun     bool      `json:"tun"`     // 换之前网卡接管开着，换完也得开着
	Note    string    `json:"note,omitempty"`
	Backup  string    `json:"backup,omitempty"` // 旧内核备份在 backup/ 下哪个目录
	PID     int       `json:"pid"`              // 换内核的进程；0 = 还没启动（在等用户点允许）
	Phase   string    `json:"phase"`            // ready / backup / stop / swap / start / verify / back
	At      time.Time `json:"at"`
}

// kernelService：内核的系统服务（Windows 服务 / launchd）
type kernelService interface {
	Running() bool
	Stop() error
	Start() error
}

var testService string // 只有自动测试用：代替系统服务的程序，参数 running / stop / start

type scriptKernel string

func (s scriptKernel) run(what string) error { return exec.Command(string(s), what).Run() }
func (s scriptKernel) Running() bool         { return s.run("running") == nil }
func (s scriptKernel) Stop() error           { return s.run("stop") }
func (s scriptKernel) Start() error          { return s.run("start") }

func kernelUpdateDir(p Paths) string  { return p.join("data", "kernel-update") }
func kernelJournal(p Paths) string    { return filepath.Join(kernelUpdateDir(p), "journal.json") }
func stagedKernel(p Paths) string     { return filepath.Join(kernelUpdateDir(p), "mihomo"+exeSuffix()) }
func kernelRecordFile(p Paths) string { return filepath.Join(p.Data(), "last-kernel-update.json") }

const swapMax = 5 * time.Minute // 一次换内核不可能比这更久；用来识破「进程号恰好被别的程序用了」

func readSwap(p Paths) *kernelJob {
	var j kernelJob
	if readJSONFile(kernelJournal(p), &j) != nil {
		return nil
	}
	return &j
}

// liveSwap：换内核的进程正在跑就返回它的进度
func liveSwap(p Paths) *kernelJob {
	j := readSwap(p)
	if j == nil || j.PID == 0 || time.Since(j.At) > swapMax || !processAlive(j.PID) {
		return nil
	}
	return j
}

type swapper struct {
	p             Paths
	svc           kernelService
	limit, settle time.Duration
}

func runKernelSwap(p Paths, sum string) error {
	limit, err1 := time.ParseDuration(kernelLimit)
	settle, err2 := time.ParseDuration(kernelSettle)
	if err := errors.Join(err1, err2); err != nil {
		return err
	}
	return (&swapper{p, systemKernel(p), limit, settle}).run(sum)
}

// run：sum 是助手核对过的新内核的摘要，从命令行传进来（要权限的弹窗里看得到），文件在这期间被换掉就不会用
func (s *swapper) run(sum string) error {
	job := readSwap(s.p)
	if job == nil || !hexSum.MatchString(sum) {
		return errors.New("没有要换的内核")
	}
	job.PID = os.Getpid()
	rec := ApplyRecord{Kind: job.Kind, From: job.From, To: job.To, Note: job.Note}
	err := s.swap(job, sum, &rec)
	rec.OK, rec.At = err == nil, time.Now()
	if err != nil {
		rec.Error = hideLinks(err.Error())
		log.Printf("换内核 %s → %s 没成功：%v", job.From, job.To, err)
	}
	werr := writeJSONFile(kernelRecordFile(s.p), rec)
	giveBack(s.p, kernelRecordFile(s.p))
	pruneKernelBackups(s.p, 2)
	return errors.Join(err, werr)
}

func (s *swapper) phase(job *kernelJob, name string) {
	job.Phase, job.At = name, time.Now()
	if err := writeJSONFile(kernelJournal(s.p), job); err != nil {
		log.Printf("记进度：%v", err)
	}
	giveBack(s.p, kernelJournal(s.p))
}

func (s *swapper) swap(job *kernelJob, sum string, rec *ApplyRecord) error {
	bin := s.p.Kernel()
	next := bin + ".new"
	s.phase(job, "backup")
	// 先复制到 bin/ 里再核对：核对过的就是待会儿换上去的那一份
	if err := copyFile(stagedKernel(s.p), next, 0o755); err != nil {
		return fmt.Errorf("新内核放不进 bin：%w", err)
	}
	defer os.Remove(next)
	giveBack(s.p, next)
	if got, _, err := hashFile(next); err != nil || !strings.EqualFold(got, sum) {
		return errors.New("新内核在这期间被改过，不用它")
	}
	old, _, err := hashFile(bin)
	if err != nil {
		return fmt.Errorf("读不了现在的内核：%w", err)
	}
	same := strings.EqualFold(old, sum) // 上次没收好尾、旧内核其实还在：不用换，把服务起来就行
	if !same {
		b, err := saveKernelBackup(s.p, job.From, old)
		if err != nil {
			return fmt.Errorf("备份现在的内核：%w", err)
		}
		job.Backup, rec.Backup = b, b
	}
	if job.Running {
		s.phase(job, "stop")
		if err := s.svc.Stop(); err != nil {
			_ = s.svc.Start()
			return fmt.Errorf("现在的内核停不下来，没有换：%w", err)
		}
	}
	if !same {
		s.phase(job, "swap")
		if err := renameOver(next, bin); err != nil {
			if job.Running {
				_ = s.svc.Start()
			}
			return fmt.Errorf("换不了 bin 里的内核（多半被别的程序占着），没有换：%w", err)
		}
	}
	if !job.Running {
		if rec.Note == "" {
			rec.Note = "内核现在没在运行，下次启动就用新版"
		}
		return nil
	}
	s.phase(job, "start")
	if err = s.svc.Start(); err == nil {
		s.phase(job, "verify")
		err = s.probe(job.To, job.Tun)
	}
	if err == nil {
		return nil
	}
	why := fmt.Errorf("内核 %s 没能正常工作：%w", job.To, err)
	if same {
		rec.NeedsRestore = true
		return why
	}
	s.phase(job, "back")
	log.Printf("%v，换回 %s", why, job.From)
	if e := s.back(job); e != nil {
		rec.NeedsRestore = true
		return fmt.Errorf("%w；换回 %s 也没成功：%v", why, job.From, e)
	}
	rec.RolledBack = true
	return why
}

// back 换回旧内核，再起来
func (s *swapper) back(job *kernelJob) error {
	if err := s.svc.Stop(); err != nil {
		log.Printf("停新内核：%v", err)
	}
	b := readKernelBackup(filepath.Join(s.p.Backup(), job.Backup))
	if b == nil {
		return errors.New("备份不见了")
	}
	tmp := s.p.Kernel() + ".back"
	defer os.Remove(tmp)
	if err := copyFile(b.file(), tmp, 0o755); err != nil {
		return err
	}
	giveBack(s.p, tmp)
	if got, _, err := hashFile(tmp); err != nil || !strings.EqualFold(got, b.SHA256) {
		return errors.New("备份的内核坏了")
	}
	if err := renameOver(tmp, s.p.Kernel()); err != nil {
		return err
	}
	if err := s.svc.Start(); err != nil {
		return err
	}
	return s.probe(job.From, job.Tun)
}

// probe 等内核真的能用：接口报的版本对、配置读得到、网卡接管恢复了，而且连着好一小会儿（起来又崩的不算）
func (s *swapper) probe(want string, tun bool) error {
	k := newKernel(s.p)
	defer k.http.CloseIdleConnections()
	last := errors.New("一直没有响应")
	var since time.Time
	for end := time.Now().Add(s.limit); time.Now().Before(end); time.Sleep(300 * time.Millisecond) {
		err := func() error {
			v := trimV(k.version())
			if v == "" {
				return errors.New("一直没有响应")
			}
			if _, known := parseVersion(want); known && v != want {
				return fmt.Errorf("跑起来的是 %s", v)
			}
			c, err := k.configs()
			if err != nil {
				return err
			}
			if tun && !c.Tun.Enable {
				return errors.New("网卡接管（TUN）没有恢复")
			}
			return nil
		}()
		if err != nil {
			last, since = err, time.Time{}
			continue
		}
		if since.IsZero() {
			since = time.Now()
		}
		if time.Since(since) >= s.settle {
			return nil
		}
	}
	return last
}

// ---------- 备份 ----------

// kernelBackup：backup/kernel-<版本>/ 里的一份内核
type kernelBackup struct {
	Version string    `json:"version"`
	SHA256  string    `json:"sha256"`
	At      time.Time `json:"at"`
	dir     string
}

func (b *kernelBackup) file() string { return filepath.Join(b.dir, "mihomo"+exeSuffix()) }

var notInName = regexp.MustCompile(`[^A-Za-z0-9._-]+`)

func saveKernelBackup(p Paths, version, sum string) (string, error) {
	name := "kernel-" + strings.Trim(notInName.ReplaceAllString(version, "-"), "-.")
	if version == "" {
		name = "kernel-" + sum[:12]
	}
	b := kernelBackup{Version: version, SHA256: sum, At: time.Now(), dir: filepath.Join(p.Backup(), name)}
	if err := os.MkdirAll(b.dir, 0o755); err != nil {
		return "", err
	}
	defer giveBack(p, p.Backup(), b.dir, b.file(), filepath.Join(b.dir, "info.json"))
	if have, _, err := hashFile(b.file()); err != nil || !strings.EqualFold(have, sum) {
		if err := copyFile(p.Kernel(), b.file(), 0o755); err != nil {
			return "", err
		}
		if have, _, err = hashFile(b.file()); err != nil || !strings.EqualFold(have, sum) {
			return "", errors.New("存下来的和原来的不一样（磁盘满了？）")
		}
	}
	return name, writeJSONFile(filepath.Join(b.dir, "info.json"), b)
}

func readKernelBackup(dir string) *kernelBackup {
	b := kernelBackup{dir: dir}
	if readJSONFile(filepath.Join(dir, "info.json"), &b) != nil || !hexSum.MatchString(b.SHA256) {
		return nil
	}
	if _, err := os.Stat(b.file()); err != nil {
		return nil
	}
	return &b
}

// kernelBackups 新的在前
func kernelBackups(p Paths) []*kernelBackup {
	dirs, _ := filepath.Glob(filepath.Join(p.Backup(), "kernel-*"))
	var out []*kernelBackup
	for _, d := range dirs {
		if b := readKernelBackup(d); b != nil {
			out = append(out, b)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].At.After(out[j].At) })
	return out
}

func pruneKernelBackups(p Paths, keep int) {
	for i, b := range kernelBackups(p) {
		if i >= keep {
			_ = os.RemoveAll(b.dir)
		}
	}
}

// previous：点「换回上一版」会换成哪一份
func (k *KernelUpdater) previous(cur installedKernel, last *ApplyRecord) *kernelBackup {
	if last != nil && last.NeedsRestore && last.Backup != "" && filepath.Base(last.Backup) == last.Backup {
		if b := readKernelBackup(filepath.Join(k.app.paths.Backup(), last.Backup)); b != nil {
			return b
		}
	}
	for _, b := range kernelBackups(k.app.paths) {
		if !strings.EqualFold(b.SHA256, cur.Sum) {
			return b
		}
	}
	return nil
}

// ---------- 中断了怎么办 ----------

// recoverLoop：助手启动时看看上次换内核有没有收好尾（换到一半断电、进程被杀）。
// 文件是一瞬间改名换上去的，所以 bin 里要么是完整的旧内核、要么是完整的新内核；这里只看它起没起来
func (k *KernelUpdater) recoverLoop(ctx context.Context) {
	p := k.app.paths
	if readSwap(p) == nil || k.app.gate.take(compKernel) != nil {
		// 正有一个在换（助手自己重启了一下）：等它做完
		for liveSwap(p) != nil {
			select {
			case <-ctx.Done():
				return
			case <-time.After(time.Second):
			}
		}
		if readSwap(p) == nil {
			return
		}
		if rec := readRecord(kernelRecordFile(p)); rec != nil && rec.At.After(readSwap(p).At) {
			_ = os.RemoveAll(kernelUpdateDir(p)) // 换完了，只是没人收拾
			return
		}
		if k.app.gate.take(compKernel) != nil {
			return
		}
	}
	defer k.app.gate.free(compKernel)
	k.recover(ctx, 90*time.Second)
}

func (k *KernelUpdater) recover(ctx context.Context, wait time.Duration) {
	p := k.app.paths
	job := readSwap(p)
	if job == nil {
		return
	}
	defer os.RemoveAll(kernelUpdateDir(p))
	if rec := readRecord(kernelRecordFile(p)); job.PID == 0 || rec != nil && !rec.At.Before(job.At) {
		return // 还没动手，或者其实已经做完了
	}
	_ = os.Remove(p.Kernel() + ".new")
	_ = os.Remove(p.Kernel() + ".back")
	rec := ApplyRecord{Kind: job.Kind, From: job.From, To: job.To, Backup: job.Backup}
	now := ""
	for end := time.Now().Add(wait); job.Running; {
		if now = trimV(k.app.kernel.version()); now != "" || time.Now().After(end) {
			break
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(time.Second):
		}
	}
	switch {
	case !job.Running:
		now = k.installed().Version
		rec.OK = now == job.To
	case now == "":
		rec.NeedsRestore = true
		rec.Error = "上次换内核到一半中断了，内核没有起来。点「恢复」把它换回来"
	case now == job.To:
		rec.OK, rec.Note = true, "中途断过一次，检查过新内核工作正常"
	}
	if !rec.OK && rec.Error == "" {
		rec.RolledBack = true
		rec.Error = "上次换内核到一半中断了，现在用的还是 " + now
	}
	rec.At = time.Now()
	_ = writeJSONFile(kernelRecordFile(p), rec)
	log.Printf("上次换内核没收好尾：%+v", rec)
}

// launchSwap 启动换内核的进程
func launchSwap(p Paths, sum string) (func() error, error) {
	return runPrivileged(p, "更换 mihomo 内核", "__kernel", sum)
}
