package main

import (
	"context"
	"log"
	"net/http"
	"strings"
	"sync"
	"time"
)

// 更新中心：套件、mihomo 内核、网页面板、规则集四样东西的版本、更新和退回，都从这里走。
// 查新版只看不动；装哪一样、什么时候装由用户点。唯一能自己装的是规则集，默认关着。

const (
	compKit    = "kit"
	compKernel = "kernel"
	compPanel  = "panel"
	compRules  = "rules"
)

var compName = map[string]string{compKit: "套件", compKernel: "mihomo 内核", compPanel: "网页面板 zashboard", compRules: "规则集"}

// updateGate：同一时间只更新一样
type updateGate struct {
	mu     sync.Mutex
	holder string
	extra  func() string // 不在本进程里、但也占着的（换内核的进程）
}

func (g *updateGate) take(who string) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	h := g.holder
	if h == "" && g.extra != nil {
		h = g.extra()
	}
	if h != "" {
		return fail(http.StatusConflict, "busy", "正在更新%s，等它好了再来", compName[h])
	}
	g.holder = who
	return nil
}

func (g *updateGate) free(who string) {
	g.mu.Lock()
	if g.holder == who {
		g.holder = ""
	}
	g.mu.Unlock()
}

// progressState：一个组件此刻在干什么
type progressState struct {
	mu       sync.Mutex
	state    string // idle / checking / downloading / testing / confirming / switching / rolling_back
	progress int
	err      string
	checked  time.Time
}

func (s *progressState) set(state string, progress int, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.state, s.progress, s.err = state, progress, ""
	if err != nil {
		s.err = hideLinks(err.Error())
	}
}

func (s *progressState) step(p int) {
	s.mu.Lock()
	s.progress = p
	s.mu.Unlock()
}

type releaseChoice struct {
	Version string `json:"version"`
	Source  string `json:"source"` // signed = 本套件推荐并签过名；upstream = 上游最新稳定版
	Date    string `json:"date,omitempty"`
	Notes   string `json:"notes,omitempty"`
	Size    int64  `json:"size,omitempty"`
}

type componentView struct {
	ID        string          `json:"id"` // kit / kernel / panel / rules
	Name      string          `json:"name"`
	Current   string          `json:"current"`
	Latest    string          `json:"latest,omitempty"`
	Available bool            `json:"available"`        // 有比现在新的
	Notify    bool            `json:"notify"`           // 该不该主动提示
	Source    string          `json:"source,omitempty"` // 内核：signed / upstream
	Date      string          `json:"date,omitempty"`
	Notes     string          `json:"notes,omitempty"`
	Size      int64           `json:"size,omitempty"`
	Skipped   bool            `json:"skipped,omitempty"`
	State     string          `json:"state"`
	Phase     string          `json:"phase,omitempty"` // 换内核走到哪一步
	Progress  int             `json:"progress,omitempty"`
	Error     string          `json:"error,omitempty"`
	CheckedAt time.Time       `json:"checked_at,omitzero"`
	Previous  string          `json:"previous,omitempty"` // 能退回到哪一版；空 = 没有
	Blocked   string          `json:"blocked,omitempty"`  // 现在不能更新的原因
	Last      *ApplyRecord    `json:"last,omitempty"`     // 上一次更新或退回的结果
	Others    []releaseChoice `json:"others,omitempty"`   // 内核：另外还能装哪一版
}

type updatesView struct {
	Components []componentView `json:"components"`
	Notify     []string        `json:"notify"`     // 该提示的组件
	Summary    string          `json:"summary"`    // 一句话，给托盘和首页
	AutoCheck  bool            `json:"auto_check"` // 自动查新版
	AutoRules  bool            `json:"auto_rules"` // 规则集自动静默更新
	Busy       bool            `json:"busy"`
}

func (u *Updater) component() componentView {
	v := u.View()
	c := componentView{ID: compKit, Name: compName[compKit], Current: v.Current, Latest: v.Latest, Available: v.Available, Notify: v.Notify,
		Date: v.Date, Notes: v.Notes, Size: v.Size, Skipped: v.Skipped, State: v.State, Progress: v.Progress, Error: v.Error,
		CheckedAt: v.CheckedAt, Last: v.Last, Previous: previousKit(u.app.paths, v.Current)}
	if !v.Supported {
		c.Blocked = "这是自己编译的开发版，不能自动更新"
	}
	return c
}

func (a *App) updatesView() updatesView {
	set := a.settings.Get()
	out := updatesView{AutoCheck: !set.UpdateCheckOff, AutoRules: set.RulesAuto, Notify: []string{},
		Components: []componentView{a.updater.component(), a.kernelUp.component(), a.panelUp.component(), a.rulesUp.component()}}
	var say []string
	for _, c := range out.Components {
		if c.Notify {
			out.Notify = append(out.Notify, c.ID)
			say = append(say, map[string]string{compKit: "套件", compKernel: "内核", compPanel: "面板", compRules: "规则集"}[c.ID]+" "+c.Latest)
		}
		out.Busy = out.Busy || c.State != "idle" && c.State != "checking"
	}
	if len(say) > 0 {
		out.Summary = "有新版：" + strings.Join(say, "、")
	}
	return out
}

// checkAll 四样一起查；某一样查不到不影响别的，原因记在它自己那里
func (a *App) checkAll(ctx context.Context) {
	if a.updater.key != "" { // 内核的推荐版本写在套件的更新说明里，先查它
		if err := a.updater.Check(ctx); err != nil {
			log.Printf("查套件新版：%v", err)
		}
	}
	var wg sync.WaitGroup
	for name, check := range map[string]func(context.Context) error{compKernel: a.kernelUp.Check, compPanel: a.panelUp.Check, compRules: a.rulesUp.Check} {
		wg.Go(func() {
			if err := check(ctx); err != nil {
				log.Printf("查%s新版：%v", compName[name], err)
			}
		})
	}
	wg.Wait()
}

func (a *App) updateLoop(ctx context.Context) {
	wait := 3 * time.Minute // 刚开机网络还没好，等等再查
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
		wait = updateEvery
		set := a.settings.Get()
		if !set.UpdateCheckOff {
			a.checkAll(ctx)
			if a.updater.key != "" && a.updater.View().Error != "" {
				wait = time.Hour
			}
		}
		if set.RulesAuto {
			if err := a.rulesUp.auto(ctx); err != nil {
				log.Printf("自动更新规则集：%v", err)
			}
		}
	}
}

// ---------- 接口 ----------

func (a *App) apiUpdates(*http.Request) (any, error) { return a.updatesView(), nil }

func (a *App) apiUpdatesCheck(r *http.Request) (any, error) {
	a.checkAll(r.Context())
	return a.updatesView(), nil
}

type componentAsk struct {
	Component string `json:"component"`
	Version   string `json:"version"`
	Days      *int   `json:"days"`
}

func readAsk(r *http.Request) (componentAsk, error) {
	var in componentAsk
	if err := readBody(r, &in); err != nil {
		return in, err
	}
	if compName[in.Component] == "" {
		return in, fail(http.StatusBadRequest, "bad_component", "component 可以是 kit（套件）、kernel（内核）、panel（网页面板）、rules（规则集）")
	}
	return in, nil
}

func (a *App) apiUpdatesApply(r *http.Request) (any, error) {
	in, err := readAsk(r)
	if err != nil {
		return nil, err
	}
	switch in.Component {
	case compKit:
		err = a.updater.Apply()
	case compKernel:
		err = a.kernelUp.Apply(in.Version)
	case compPanel:
		err = a.panelUp.Apply()
	case compRules:
		err = a.rulesUp.Apply()
	}
	if err != nil {
		return nil, err
	}
	return a.updatesView(), nil
}

func (a *App) apiUpdatesRollback(r *http.Request) (any, error) {
	in, err := readAsk(r)
	if err != nil {
		return nil, err
	}
	switch in.Component {
	case compKit:
		err = a.updater.Rollback()
	case compKernel:
		err = a.kernelUp.Rollback()
	case compPanel:
		err = a.panelUp.Rollback()
	case compRules:
		err = a.rulesUp.Rollback()
	}
	if err != nil {
		return nil, err
	}
	return a.updatesView(), nil
}

// apiUpdatesSkip：跳过这一版；version 留空 = 恢复提示
func (a *App) apiUpdatesSkip(r *http.Request) (any, error) {
	in, err := readAsk(r)
	if err != nil {
		return nil, err
	}
	if _, ok := parseVersion(in.Version); in.Version != "" && !ok {
		return nil, fail(http.StatusBadRequest, "bad_version", "版本号不对：%s", in.Version)
	}
	err = a.settings.Update(func(s *Settings) {
		switch in.Component {
		case compKit:
			s.UpdateSkip = in.Version
		case compKernel:
			s.KernelSkip = in.Version
		case compPanel:
			s.PanelSkip = in.Version
		}
	})
	return a.updatesView(), err
}

// apiUpdatesSnooze：过几天再提示，默认 3 天
func (a *App) apiUpdatesSnooze(r *http.Request) (any, error) {
	in, err := readAsk(r)
	if err != nil {
		return nil, err
	}
	days := 3
	if in.Days != nil {
		days = min(max(*in.Days, 0), 90)
	}
	until := time.Now().AddDate(0, 0, days)
	err = a.settings.Update(func(s *Settings) {
		switch in.Component {
		case compKit:
			s.UpdateSnooze = until
		case compKernel:
			s.KernelSnooze = until
		case compPanel:
			s.PanelSnooze = until
		}
	})
	return a.updatesView(), err
}
