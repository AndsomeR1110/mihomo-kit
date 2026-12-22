package main

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// 用量记录：每天一个文件 data/usage/2026-12-22.json，只存在本机，不上传。
// 一行 = 某个小时里，某个应用经某个节点去某个网站用了多少。只记主域名，不记完整网址。
// 90 天后（可改）只留每天每个服务的合计，两年后删掉。
type usageRow struct {
	Hour int    `json:"h"`           // 0–23；-1 = 已经并成全天合计
	Svc  string `json:"s"`           // 服务，见 identify
	Site string `json:"d,omitempty"` // 主域名
	App  string `json:"a,omitempty"` // 应用
	Node string `json:"x,omitempty"` // 出口节点；直连是 DIRECT
	Up   int64  `json:"u"`
	Down int64  `json:"n"`
}

func (r usageRow) proxied() bool { return r.Node != "DIRECT" && r.Node != "" }
func (r usageRow) total() int64  { return r.Up + r.Down }

type usageKey struct {
	hour                 int
	svc, site, app, node string
}

type usageDay struct {
	Day  string     `json:"day"`
	Rows []usageRow `json:"rows"`
}

type UsageStore struct {
	dir      string
	settings *SettingsStore

	mu    sync.Mutex
	day   string
	rows  map[usageKey]*[2]int64
	dirty bool
	cache map[string]*usageDay // 过去的日子不会再变
}

const (
	usageDetailDays = 90
	usageKeepDays   = 730
	smallSite       = 200 << 10 // 一小时里不到 200 KB 的零碎网站并在一起，文件才不会越滚越大
)

var dayRe = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)

func openUsage(p Paths, s *SettingsStore) *UsageStore {
	return &UsageStore{dir: filepath.Join(p.Data(), "usage"), settings: s, rows: map[usageKey]*[2]int64{}, cache: map[string]*usageDay{}}
}

func dayOf(t time.Time) string { return t.Format("2006-01-02") }

func (u *UsageStore) file(day string) string { return filepath.Join(u.dir, day+".json") }

func (u *UsageStore) load(day string) *usageDay {
	d := &usageDay{Day: day}
	if err := readJSONFile(u.file(day), d); err != nil && !errors.Is(err, fs.ErrNotExist) {
		// 文件坏了：挪开留着，不挡今天继续记
		_ = os.Rename(u.file(day), u.file(day)+".broken")
	}
	return d
}

// Add 记一笔。跨了零点先把昨天的写好
func (u *UsageStore) Add(now time.Time, svc, site, app, node string, up, down int64) {
	if up <= 0 && down <= 0 {
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	if d := dayOf(now); d != u.day {
		u.flush(false)
		u.day, u.rows = d, map[usageKey]*[2]int64{}
		for _, r := range u.load(d).Rows {
			u.rows[usageKey{r.Hour, r.Svc, r.Site, r.App, r.Node}] = &[2]int64{r.Up, r.Down}
		}
	}
	k := usageKey{now.Hour(), svc, site, app, node}
	c := u.rows[k]
	if c == nil {
		c = &[2]int64{}
		u.rows[k] = c
	}
	c[0] += up
	c[1] += down
	u.dirty = true
}

// flush 写今天的文件。compact 时把已经过完的小时里的零碎网站并起来
func (u *UsageStore) flush(compact bool) {
	if u.day == "" || !u.dirty {
		return
	}
	d := u.snapshot()
	if compact {
		d.Rows = mergeSmall(d.Rows, time.Now().Hour())
		u.rows = map[usageKey]*[2]int64{}
		for _, r := range d.Rows {
			u.rows[usageKey{r.Hour, r.Svc, r.Site, r.App, r.Node}] = &[2]int64{r.Up, r.Down}
		}
	}
	if err := os.MkdirAll(u.dir, 0o700); err != nil {
		return
	}
	b, err := json.Marshal(d)
	if err == nil && writeFileAtomic(u.file(u.day), b, 0o600) == nil {
		u.dirty = false
	}
}

func (u *UsageStore) Flush() {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.flush(true)
}

func (u *UsageStore) snapshot() *usageDay {
	d := &usageDay{Day: u.day, Rows: make([]usageRow, 0, len(u.rows))}
	for k, v := range u.rows {
		d.Rows = append(d.Rows, usageRow{k.hour, k.svc, k.site, k.app, k.node, v[0], v[1]})
	}
	sort.Slice(d.Rows, func(i, j int) bool {
		a, b := d.Rows[i], d.Rows[j]
		if a.Hour != b.Hour {
			return a.Hour < b.Hour
		}
		if a.total() != b.total() {
			return a.total() > b.total()
		}
		return a.Svc+a.Site+a.App+a.Node < b.Svc+b.Site+b.App+b.Node
	})
	return d
}

func mergeSmall(rows []usageRow, nowHour int) []usageRow {
	return regroup(rows, func(r usageRow) usageKey {
		if r.Hour < nowHour && r.total() < smallSite {
			r.Site = ""
		}
		return usageKey{r.Hour, r.Svc, r.Site, r.App, r.Node}
	})
}

func regroup(rows []usageRow, key func(usageRow) usageKey) []usageRow {
	at := map[usageKey]int{}
	out := rows[:0:0]
	for _, r := range rows {
		k := key(r)
		if i, ok := at[k]; ok {
			out[i].Up += r.Up
			out[i].Down += r.Down
			continue
		}
		at[k] = len(out)
		out = append(out, usageRow{k.hour, k.svc, k.site, k.app, k.node, r.Up, r.Down})
	}
	return out
}

// Day 取某天的记录
func (u *UsageStore) Day(day string) *usageDay {
	u.mu.Lock()
	defer u.mu.Unlock()
	if day == u.day {
		return u.snapshot()
	}
	if d := u.cache[day]; d != nil {
		return d
	}
	d := u.load(day)
	if day < dayOf(time.Now()) {
		if len(u.cache) > 120 {
			u.cache = map[string]*usageDay{}
		}
		u.cache[day] = d
	}
	return d
}

func (u *UsageStore) days() []string {
	files, _ := filepath.Glob(filepath.Join(u.dir, "*.json"))
	var out []string
	for _, f := range files {
		if d := strings.TrimSuffix(filepath.Base(f), ".json"); dayRe.MatchString(d) {
			out = append(out, d)
		}
	}
	sort.Strings(out)
	return out
}

// Tidy 每天跑一次：旧明细并成每天每个服务的合计，太旧的删掉
func (u *UsageStore) Tidy(now time.Time) {
	keep := u.settings.Get().UsageDays
	if keep == 0 {
		keep = usageDetailDays
	}
	detail, drop := dayOf(now.AddDate(0, 0, -keep)), dayOf(now.AddDate(0, 0, -usageKeepDays))
	u.mu.Lock()
	defer u.mu.Unlock()
	for _, day := range u.days() {
		if day == u.day {
			continue
		}
		if day < drop {
			_ = os.Remove(u.file(day))
			delete(u.cache, day)
			continue
		}
		if day >= detail {
			continue
		}
		d := u.load(day)
		if len(d.Rows) == 0 || d.Rows[0].Hour == -1 {
			continue
		}
		d.Rows = regroup(d.Rows, func(r usageRow) usageKey {
			node := "" // 走没走代理要留着，走的哪个节点不用
			if r.proxied() {
				node = "*"
			} else if r.Node != "" {
				node = r.Node
			}
			return usageKey{-1, r.Svc, "", "", node}
		})
		if b, err := json.Marshal(d); err == nil {
			_ = writeFileAtomic(u.file(day), b, 0o600)
		}
		delete(u.cache, day)
	}
}

// Clear 删掉 before 之前的记录；before 为空 = 全部
func (u *UsageStore) Clear(before string) error {
	u.mu.Lock()
	defer u.mu.Unlock()
	var errs []error
	for _, day := range u.days() {
		if before == "" || day < before {
			errs = append(errs, os.Remove(u.file(day)))
		}
	}
	if before == "" {
		u.rows, u.dirty = map[usageKey]*[2]int64{}, false
		broken, _ := filepath.Glob(filepath.Join(u.dir, "*.broken"))
		for _, f := range broken {
			errs = append(errs, os.Remove(f))
		}
	}
	u.cache = map[string]*usageDay{}
	return errors.Join(errs...)
}

// ---------- 汇总 ----------

type usageItem struct {
	Key      string   `json:"key"`
	Label    string   `json:"label"`
	Cat      string   `json:"category,omitempty"`
	CatLabel string   `json:"category_label,omitempty"`
	Up       int64    `json:"up"`
	Down     int64    `json:"down"`
	Bytes    int64    `json:"bytes"`
	Share    float64  `json:"share"` // 占本次范围的比例，0–1
	Sites    []string `json:"sites,omitempty"`
	Apps     []string `json:"apps,omitempty"`
	Region   string   `json:"region,omitempty"`
}

type usageBar struct {
	Key   string           `json:"key"` // 日期，或 0–23 点
	Bytes int64            `json:"bytes"`
	By    map[string]int64 `json:"by"` // 分类 → 字节
}

type usageReport struct {
	From       string      `json:"from"`
	To         string      `json:"to"`
	Via        string      `json:"via"`       // proxy = 只算走代理的（会消耗套餐），direct，all
	Bytes      int64       `json:"bytes"`     // 本次范围合计
	Proxy      int64       `json:"proxy"`     // 走代理的
	Direct     int64       `json:"direct"`    // 直连的，不耗套餐
	Untracked  int64       `json:"untracked"` // 来不及细分的短连接，不在上面三个数里
	Services   []usageItem `json:"services"`
	Categories []usageItem `json:"categories"`
	Apps       []usageItem `json:"apps"`
	Exits      []usageItem `json:"exits"`
	Hours      []usageBar  `json:"hours,omitempty"` // 只看一天时
	Days       []usageBar  `json:"days,omitempty"`  // 看多天时
}

type tally struct {
	up, down    int64
	sites, apps map[string]int64
}

func top(m map[string]int64, n int) []string {
	var ks []string
	for k := range m {
		if k != "" {
			ks = append(ks, k)
		}
	}
	sort.Slice(ks, func(i, j int) bool {
		if m[ks[i]] != m[ks[j]] {
			return m[ks[i]] > m[ks[j]]
		}
		return ks[i] < ks[j]
	})
	if len(ks) > n {
		ks = ks[:n]
	}
	return ks
}

func (u *UsageStore) Report(from, to time.Time, via string) *usageReport {
	rep := &usageReport{From: dayOf(from), To: dayOf(to), Via: via}
	single := rep.From == rep.To
	svc, cat, app, exit := map[string]*tally{}, map[string]*tally{}, map[string]*tally{}, map[string]*tally{}
	bump := func(m map[string]*tally, k string, r usageRow) {
		t := m[k]
		if t == nil {
			t = &tally{sites: map[string]int64{}, apps: map[string]int64{}}
			m[k] = t
		}
		t.up += r.Up
		t.down += r.Down
		t.sites[r.Site] += r.total()
		t.apps[r.App] += r.total()
	}
	var hours [24]usageBar
	for t := from; dayOf(t) <= rep.To; t = t.AddDate(0, 0, 1) {
		bar := usageBar{Key: dayOf(t), By: map[string]int64{}}
		for _, r := range u.Day(dayOf(t)).Rows {
			if r.Svc == untracked {
				rep.Untracked += r.total()
				continue
			}
			if r.proxied() {
				rep.Proxy += r.total()
			} else {
				rep.Direct += r.total()
			}
			if (via == "proxy" && !r.proxied()) || (via == "direct" && r.proxied()) {
				continue
			}
			_, c := serviceLabel(r.Svc)
			rep.Bytes += r.total()
			bump(svc, r.Svc, r)
			bump(cat, c, r)
			bump(app, r.App, r)
			bump(exit, r.Node, r)
			bar.Bytes += r.total()
			bar.By[c] += r.total()
			if single && r.Hour >= 0 && r.Hour < 24 {
				h := &hours[r.Hour]
				if h.By == nil {
					h.By = map[string]int64{}
				}
				h.Bytes += r.total()
				h.By[c] += r.total()
			}
		}
		if !single {
			rep.Days = append(rep.Days, bar)
		}
	}
	if single {
		for i := range hours {
			hours[i].Key = time.Date(2000, 1, 1, i, 0, 0, 0, time.UTC).Format("15")
			rep.Hours = append(rep.Hours, hours[i])
		}
	}
	list := func(m map[string]*tally, fill func(*usageItem, *tally)) []usageItem {
		out := make([]usageItem, 0, len(m))
		for k, t := range m {
			it := usageItem{Key: k, Up: t.up, Down: t.down, Bytes: t.up + t.down}
			if rep.Bytes > 0 {
				it.Share = float64(it.Bytes) / float64(rep.Bytes)
			}
			fill(&it, t)
			out = append(out, it)
		}
		sort.Slice(out, func(i, j int) bool {
			if out[i].Bytes != out[j].Bytes {
				return out[i].Bytes > out[j].Bytes
			}
			return out[i].Key < out[j].Key
		})
		return out
	}
	rep.Services = list(svc, func(it *usageItem, t *tally) {
		it.Label, it.Cat = serviceLabel(it.Key)
		it.CatLabel = categoryByKey[it.Cat].Label
		it.Sites, it.Apps = top(t.sites, 3), top(t.apps, 3)
	})
	rep.Categories = list(cat, func(it *usageItem, t *tally) {
		if c := categoryByKey[it.Key]; c != nil {
			it.Label = c.Label
		}
	})
	rep.Apps = list(app, func(it *usageItem, t *tally) {
		if it.Label = it.Key; it.Key == "" {
			it.Label = "没认出的应用"
		}
		it.Sites = top(t.sites, 3)
	})
	rep.Exits = list(exit, func(it *usageItem, t *tally) {
		switch it.Key {
		case "DIRECT", "":
			it.Label = "直连"
		case "*":
			it.Label = "代理（旧记录不分节点）"
		default:
			it.Label, it.Region = it.Key, regionOf(it.Key)
		}
	})
	return rep
}

// usageMoment：时间线上的一格——某个小时里主要干了什么
type usageMoment struct {
	Hour  int         `json:"hour"`
	Bytes int64       `json:"bytes"`
	Items []usageItem `json:"items"` // 按「服务 + 应用」
}

func (u *UsageStore) Timeline(day, via string) []usageMoment {
	type k struct{ svc, app string }
	by := map[int]map[k]*tally{}
	for _, r := range u.Day(day).Rows {
		if r.Svc == untracked || r.Hour < 0 || (via == "proxy" && !r.proxied()) || (via == "direct" && r.proxied()) {
			continue
		}
		if by[r.Hour] == nil {
			by[r.Hour] = map[k]*tally{}
		}
		t := by[r.Hour][k{r.Svc, r.App}]
		if t == nil {
			t = &tally{sites: map[string]int64{}}
			by[r.Hour][k{r.Svc, r.App}] = t
		}
		t.up += r.Up
		t.down += r.Down
		t.sites[r.Site] += r.total()
	}
	out := []usageMoment{}
	for h := 23; h >= 0; h-- {
		m := usageMoment{Hour: h}
		for key, t := range by[h] {
			it := usageItem{Key: key.svc, Up: t.up, Down: t.down, Bytes: t.up + t.down, Sites: top(t.sites, 3)}
			it.Label, it.Cat = serviceLabel(key.svc)
			if key.app != "" {
				it.Apps = []string{key.app}
			}
			m.Bytes += it.Bytes
			m.Items = append(m.Items, it)
		}
		if m.Bytes == 0 {
			continue
		}
		sort.Slice(m.Items, func(i, j int) bool { return m.Items[i].Bytes > m.Items[j].Bytes })
		for i := range m.Items {
			m.Items[i].Share = float64(m.Items[i].Bytes) / float64(m.Bytes)
		}
		if len(m.Items) > 8 {
			m.Items = m.Items[:8]
		}
		out = append(out, m)
	}
	return out
}
