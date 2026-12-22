// MihomoTray.cs — mihomo 托盘管家 v3
// 单文件 C# WinForms 托盘程序，由 .NET Framework 4.x 自带 csc 编译（C# 5 语法，无外部依赖）。
// 编译与部署见同目录 build.ps1 / README.md。本文件编码：UTF-8 with BOM。
//
// 相比 v2（PowerShell）的变化：
//   · 进程 PerMonitorV2 DPI 感知（manifest），不再被系统位图拉伸 → 175% 下锐利
//   · 自绘弹出菜单：所有尺寸按目标显示器 DPI 精确换算，96dpi 基准行高 24px
//   · 深浅两套配色、Win11 圆角 + 细边框 + 阴影
//   · 当前出口节点从 external-controller API 读取，secret 取自 .url
//   · 功能契约与 v2 一致：双击开面板、气泡、免 UAC 启停（失败回退 UAC）
// v3.1：代理模式热切换（规则 / 全局 / 直连，调 scripts\proxy-mode.ps1）与「DNS 覆写」开关（scripts\dns-override.ps1）
// v3.2：菜单里直接切节点（每个 select 分组一行，点开是节点列表 + 延迟，可测速）；子菜单 / 长列表滚动；
//       「导入订阅 / 节点」（scripts\import-subscription.ps1）与「更新面板」（scripts\update-panel.ps1）入口
// v3.3：「订阅」菜单——已用 / 总量 / 到期（内核读订阅响应头 subscription-userinfo）、立即更新订阅、打开面板成员页
// v3.4：「自建节点…」（自己的 IP / 家宽落地，可选前置；scripts\custom-node.ps1 的窗口）；新配色与图标；
//       菜单顶部显示当前出口的延迟；导入 / 自建节点改为热加载（不弹管理员）
// v4.0：「线路图」外观——顶部色块写明流量从哪出去、经过哪几站，启停是一个开关，代理模式是一排分段，
//       常用入口是一排方格；图标全部自绘（不再依赖 Segoe Fluent Icons）；国旗显示成地区小标

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("mihomo 托盘管家")]
[assembly: AssemblyProduct("mihomo 托盘管家")]
[assembly: AssemblyVersion("4.0.0.0")]
[assembly: AssemblyFileVersion("4.0.0.0")]

namespace MihomoTray
{
    // ═══════════════════════════ 配置 ═══════════════════════════
    static class Config
    {
        public const string ServiceName = "mihomo";
        public const string PanelShortcutName = "mihomo 面板.url";
        public const string PanelShortcutFallback = "";
        public const string ApiFallback = "http://127.0.0.1:9097";

        // 出口显示从哪个策略组开始解析；留空 = 自动（rule 模式取 MATCH 规则指向的组，global 模式取 GLOBAL）
        public const string ExitGroup = "";
        // dark | light | auto（auto 跟随任务栏深浅色）
        public const string Theme = "auto";

        public const int PollMs = 3000;          // 服务状态轮询间隔
        public const int ExitRefreshSec = 15;    // 出口节点刷新间隔
        public const int ServiceTimeoutSec = 20; // 启停等待上限

        public static readonly string TrayDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        public static readonly string RootDir = FindRoot();
        public static readonly string IconOn = Path.Combine(RootDir, "panel-icon.ico");
        public static readonly string IconOff = Path.Combine(RootDir, "panel-icon-off.ico");
        public static readonly string ConfigFile = Path.Combine(RootDir, @"config\config.yaml");
        public static readonly string StatusScript = Path.Combine(RootDir, @"scripts\status.ps1");
        public static readonly string ProxyModeScript = Path.Combine(RootDir, @"scripts\proxy-mode.ps1");
        public static readonly string DnsOverrideScript = Path.Combine(RootDir, @"scripts\dns-override.ps1");
        public static readonly string DnsSchemeDir = Path.Combine(RootDir, @"config\dns");
        public static readonly string ImportScript = Path.Combine(RootDir, @"scripts\import-subscription.ps1");
        public static readonly string UpdatePanelScript = Path.Combine(RootDir, @"scripts\update-panel.ps1");
        public static readonly string CustomNodeScript = Path.Combine(RootDir, @"scripts\custom-node.ps1");
        public static readonly string HelperCli = Path.Combine(RootDir, @"bin\kit.exe");
        public static readonly string HelperEndpointFile = Path.Combine(RootDir, @"data\endpoint.json");
        public static readonly string HelperTokenFile = Path.Combine(RootDir, @"data\token");
        public const int HelperRefreshSec = 60;
        public static readonly string SubscriptionFile = Path.Combine(RootDir, @"config\private\subscription.txt");
        public static readonly string SubscriptionMetaFile = Path.Combine(RootDir, @"config\private\subscription-meta.json");
        public const string SubscriptionProvider = "nodes"; // 主订阅所在的 proxy-provider
        public const string DelayTestUrl = "https://www.gstatic.com/generate_204";

        static string FindRoot()
        {
            try
            {
                DirectoryInfo parent = Directory.GetParent(TrayDir);
                if (parent != null && File.Exists(Path.Combine(parent.FullName, "panel-icon.ico")))
                    return parent.FullName;
            }
            catch { }
            return @"D:\mihomo";
        }
    }

    // ═══════════════════════════ 入口 ═══════════════════════════
    static class Program
    {
        [STAThread]
        static void Main()
        {
            bool created;
            using (Mutex mutex = new Mutex(true, @"Local\mihomo-tray-manager", out created))
            {
                if (!created) return; // 已有实例在运行

                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e) { Log(e.Exception); };
                AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs e) { Log(e.ExceptionObject as Exception); };

                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new TrayApp());
                GC.KeepAlive(mutex);
            }
        }

        public static void Log(Exception ex)
        {
            if (ex == null) return;
            try
            {
                File.AppendAllText(Path.Combine(Path.GetTempPath(), "mihomo-tray.log"),
                    DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + ex + Environment.NewLine);
            }
            catch { }
        }
    }

    enum ServiceState { Unknown, Missing, Stopped, Starting, Running, Stopping }

    // ═══════════════════════════ 托盘主体 ═══════════════════════════
    sealed class TrayApp : ApplicationContext
    {
        readonly NotifyIcon tray = new NotifyIcon();
        readonly PopupMenu menu = new PopupMenu();
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        readonly Row header, restartRow, panelRow, reportRow, quitRow;
        readonly Row modeRow, dnsRow, importRow, customRow, updatePanelRow, moreRow, tilesRow, nodesLabel, subRow;
        readonly Row homeRow, newVersionRow;
        KitUpdate kitUpdate;     // 助手查到的新版；助手没在运行为 null
        DateTime helperAt = DateTime.MinValue;
        string toldVersion;      // 已经弹过气泡的版本，每次启动托盘只提醒一次
        Action balloonClick;
        List<Row> groupRows = new List<Row>();
        SubscriptionStatus sub;  // 主订阅的流量 / 到期（内核读订阅响应头得来）；内核没在运行时为 null
        bool subMode;            // config\private\subscription.txt 里有订阅链接
        bool refreshingSub;

        Icon iconOn, iconOff;
        ServiceState state = ServiceState.Unknown;
        ServiceState stable = ServiceState.Unknown; // 最近一次稳定态（Running/Stopped），用于判断是否弹气泡
        bool busy;
        string busyText;
        string exitName;
        string exitRaw;  // 出口节点在内核里的原名（查延迟用）
        List<string> chain = new List<string>(); // 从规则指向的分组一路到出口节点，画线路条用
        string mode;     // 运行中的代理模式：rule / global / direct；内核没在运行时为 null
        string dnsState; // DNS 覆写：on / off / custom / missing；读不到为 null
        ProxySnapshot proxies; // 最近一次读到的分组与节点；内核没在运行时为 null
        string groupKey = "";  // 当前菜单里分组行对应的分组列表，变了才重排菜单
        DateTime exitAt = DateTime.MinValue;
        int fetching;
        bool testing;
        bool cleaned;

        public TrayApp()
        {
            header     = Row.Header();
            header.Click = ToggleService;
            modeRow    = Row.Group(RowKind.Segments, ModePart("rule", "规则"), ModePart("global", "全局"), ModePart("direct", "直连"));
            nodesLabel = Row.Label("节点");
            nodesLabel.Glyph = "bolt";
            nodesLabel.Click = TestAll;
            nodesLabel.KeepOpen = true;
            subRow     = Row.Cmd("cloud", "订阅", null, null);
            subRow.Submenu = SubRows;
            dnsRow     = Row.Cmd("shield", "DNS 覆写（防泄露）", null, ToggleDns);
            panelRow   = Row.Cmd("panel", "打开面板", null, OpenPanel);
            importRow  = Row.Cmd("import", "导入", null, OpenImport);
            customRow  = Row.Cmd("server", "自建节点", null, OpenCustomNodes);
            restartRow = Row.Cmd("restart", "重启代理", null, DoRestart);
            updatePanelRow = Row.Cmd("update", "更新面板", "拉取 zashboard 最新版", UpdatePanel);
            reportRow  = Row.Cmd("report", "详细状态报告", null, OpenReport);
            quitRow    = Row.Cmd("quit", "退出托盘", "内核不受影响", ExitApp);
            moreRow    = Row.Cmd("more", "更多", null, null);
            bool helper = File.Exists(Config.HelperCli); // 有助手时第一格是首页，zashboard 面板收进「更多」
            homeRow    = Row.Cmd("gauge", "首页", null, OpenHome);
            moreRow.Submenu = delegate
            {
                List<Row> rows = new List<Row>();
                if (helper) rows.Add(panelRow);
                rows.AddRange(new[] { restartRow, updatePanelRow, reportRow, Row.Separator(), quitRow });
                return rows;
            };
            if (helper) { panelRow.Text = "进阶面板"; panelRow.Hint = "zashboard"; }
            tilesRow   = Row.Group(RowKind.Tiles, helper ? homeRow : panelRow, importRow, customRow, moreRow);
            newVersionRow = Row.Cmd("update", "有新版", null, null);
            newVersionRow.Submenu = NewVersionRows;

            subMode = SubscriptionMeta.HasSubscription();
            RebuildRows();
            IntPtr handle = menu.Handle; // 预建窗口句柄：后台线程要靠它 BeginInvoke 回 UI 线程
            if (handle == IntPtr.Zero) Program.Log(new InvalidOperationException("menu handle"));

            LoadIcons();
            tray.Text = "mihomo";
            tray.MouseUp += OnTrayMouseUp;
            tray.MouseDoubleClick += OnTrayDoubleClick;
            tray.BalloonTipClicked += delegate { Action a = balloonClick; balloonClick = null; if (a != null) a(); };
            tray.Visible = true;

            SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
            Application.ApplicationExit += delegate { Cleanup(); };

            timer.Interval = Config.PollMs;
            timer.Tick += delegate { Poll(); };
            timer.Start();
            Poll();
            UpdateUi();
        }

        Row ModePart(string key, string text)
        {
            Row r = Row.Cmd(null, text, null, delegate { SetMode(key); });
            r.Key = key;
            r.KeepOpen = true;
            return r;
        }

        // 菜单结构：线路（出口 + 开关）/ 模式 / 节点（每个可手选的分组一行，点开是节点列表）/ 订阅与 DNS / 一排常用入口
        void RebuildRows()
        {
            List<Row> rows = new List<Row> { header };
            if (kitUpdate != null && kitUpdate.Notify) rows.Add(newVersionRow);
            if (state == ServiceState.Running) rows.Add(modeRow);
            if (groupRows.Count > 0)
            {
                rows.Add(nodesLabel);
                rows.AddRange(groupRows);
                rows.Add(Row.Separator());
            }
            if (subMode) rows.Add(subRow);
            rows.Add(dnsRow);
            rows.Add(Row.Separator());
            rows.Add(tilesRow);
            menu.SetRows(rows);
        }

        // 子菜单开着时不重排（会把它收掉），下次打开菜单再换
        void RebuildIfIdle() { if (!menu.HasOpenChild) RebuildRows(); }

        // ── 状态 ──────────────────────────────────────────
        void Poll()
        {
            ServiceState s = ServiceOps.Query();
            if (s != state)
            {
                state = s;
                OnStateChanged();
            }
            if (state == ServiceState.Running && (DateTime.UtcNow - exitAt).TotalSeconds >= Config.ExitRefreshSec)
                RefreshExit();
            if ((DateTime.UtcNow - helperAt).TotalSeconds >= Config.HelperRefreshSec) RefreshHelper();
        }

        // ── 本机助手：有没有新版 ───────────────────────────────
        void RefreshHelper()
        {
            helperAt = DateTime.UtcNow;
            if (!File.Exists(Config.HelperEndpointFile)) { SetKitUpdate(null); return; }
            ThreadPool.QueueUserWorkItem(delegate
            {
                KitUpdate u = null;
                try { u = KitHelper.GetUpdate(); } catch { }
                Post(delegate { SetKitUpdate(u); });
            });
        }

        void SetKitUpdate(KitUpdate u)
        {
            bool before = kitUpdate != null && kitUpdate.Notify, now = u != null && u.Notify;
            kitUpdate = u;
            if (now)
            {
                newVersionRow.Text = "有新版 " + u.Latest;
                newVersionRow.Hint = u.Busy ? "正在更新…" : "现在是 " + u.Current;
                if (toldVersion != u.Latest)
                {
                    toldVersion = u.Latest;
                    Balloon("mihomo-kit 有新版 " + u.Latest, "点这里看改了什么，更不更新由你选。更新时上网不会断", ToolTipIcon.Info);
                    balloonClick = OpenHome;
                }
            }
            if (before != now) RebuildIfIdle();
            menu.Repaint();
        }

        List<Row> NewVersionRows()
        {
            bool idle = kitUpdate != null && !kitUpdate.Busy;
            Row go = Row.Cmd("update", "现在更新", "上网不会断", delegate { HelperPost("/api/update/apply", null, "正在更新", "一般一两分钟，好了托盘会自己换成新的"); });
            Row see = Row.Cmd("report", "看看改了什么", null, OpenHome);
            Row later = Row.Cmd("clock", "三天后再提醒", null, delegate { HelperPost("/api/update/snooze", "{}", null, null); });
            Row skip = Row.Cmd("chevron", "跳过这一版", null, delegate { HelperPost("/api/update/skip", KitHelper.SkipBody(kitUpdate.Latest), null, null); });
            foreach (Row r in new[] { go, later, skip }) r.Enabled = idle;
            return new List<Row> { go, see, Row.Separator(), later, skip };
        }

        void HelperPost(string path, string json, string title, string text)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                try { KitHelper.Post(path, json); } catch (Exception ex) { err = ex.Message; }
                Post(delegate
                {
                    if (err != null) Balloon("没有成功", err, ToolTipIcon.Warning);
                    else if (title != null) Balloon(title, text, ToolTipIcon.Info);
                    RefreshHelper();
                });
            });
        }

        // 首页由助手提供；kit.exe open 会先把助手叫起来，再用一次性的链接打开浏览器
        void OpenHome()
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(Config.HelperCli, "open");
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = Config.RootDir;
                using (Process.Start(psi)) { }
            }
            catch (Exception ex) { Balloon("打不开首页", ex.Message, ToolTipIcon.Warning); }
        }

        void OnStateChanged()
        {
            if (!busy && (state == ServiceState.Running || state == ServiceState.Stopped))
            {
                if (stable != ServiceState.Unknown && stable != state) NotifyStable(state);
                stable = state;
            }
            if (state != ServiceState.Running) { exitName = null; mode = null; sub = null; ApplySnapshot(null); }
            exitAt = DateTime.MinValue; // 状态一变就尽快刷新出口
            UpdateUi();
            RebuildIfIdle();
        }

        void NotifyStable(ServiceState s)
        {
            if (s == ServiceState.Running) Balloon("mihomo 已启动", "代理内核运行中", ToolTipIcon.Info);
            else Balloon("mihomo 已停止", "已切换为完全直连", ToolTipIcon.Info);
        }

        void UpdateUi()
        {
            bool running = state == ServiceState.Running;
            bool starting = state == ServiceState.Starting;
            string status, title;
            bool pending = false;

            if (busy) { status = "请稍候"; title = busyText; pending = true; }
            else
            {
                switch (state)
                {
                    case ServiceState.Running:  status = MihomoApi.TunOff ? "运行中，全局接管关着" : "运行中"; title = exitName ?? "正在读取出口"; break;
                    case ServiceState.Stopped:  status = "代理没在运行"; title = "直连"; break;
                    case ServiceState.Starting: status = "请稍候"; title = "启动中…"; pending = true; break;
                    case ServiceState.Stopping: status = "请稍候"; title = "停止中…"; pending = true; break;
                    case ServiceState.Missing:  status = "先运行套件里的 install.cmd"; title = "未找到服务 " + Config.ServiceName; pending = true; break;
                    default:                    status = "读不到服务状态"; title = "状态未知"; break;
                }
            }

            header.Hint = status;
            header.Text = KitArt.SplitRegion(title, out header.Code);
            header.Pending = pending;
            header.Live = running && !busy;
            header.Stops = RouteStops(header.Live);
            header.Toggle = state == ServiceState.Missing ? Toggle.None : running || starting ? Toggle.On : Toggle.Off;
            header.Enabled = !busy;
            restartRow.Enabled = !busy && running;

            foreach (Row p in modeRow.Parts) { p.Enabled = !busy && running; p.Selected = running && mode == p.Key; }
            dnsRow.Toggle = dnsState == "on" ? Toggle.On : dnsState == "off" ? Toggle.Off : Toggle.None;
            dnsRow.Hint = DnsHint(dnsState);
            dnsRow.Enabled = !busy;
            importRow.Enabled = !busy;
            customRow.Enabled = !busy;
            updatePanelRow.Enabled = !busy;
            bool usage = sub != null && sub.HasUsage;
            subRow.Hint = usage ? SubUsage.ShortHint(sub) : null;
            subRow.Tone = usage ? SubUsage.HintTone(sub, DateTime.Now) : Tone.Dim;
            subRow.Meter = usage && sub.Total > 0 ? (float)((double)sub.Used / sub.Total) : -1;

            bool canPick = !busy && running && proxies != null;
            foreach (Row r in groupRows)
            {
                r.Enabled = canPick;
                ProxyGroupInfo g = proxies == null ? null : proxies.Group(r.Key);
                r.Hint = g == null ? null : KitArt.SplitRegion(MihomoApi.Friendly(g.Now), out r.HintCode);
            }
            nodesLabel.Enabled = canPick && !testing;
            nodesLabel.Hint = testing ? "测速中…" : "全部测速";

            Icon want = running ? iconOn : iconOff;
            if (want != null && tray.Icon != want) tray.Icon = want;

            string tip = "mihomo · " + (busy || !running ? title : status);
            if (running && !busy && !string.IsNullOrEmpty(exitName)) tip += " · " + exitName;
            tray.Text = Truncate(tip, 63);

            menu.Repaint();
        }

        // 线路条的站名：本机 → 分组 → … → 出口（最后一站写延迟，出口名已经是大标题了）
        string[] RouteStops(bool live)
        {
            List<string> stops = new List<string> { "本机" };
            if (!live) { stops.Add("不经过代理"); return stops.ToArray(); }
            for (int i = 0; i < chain.Count - 1; i++) stops.Add(KitText.Plain(MihomoApi.Friendly(chain[i])));
            while (stops.Count > 3) stops.RemoveAt(2); // 放不下：留第一个和最后一个分组
            if (chain.Count > 3) stops.Add(KitText.Plain(MihomoApi.Friendly(chain[chain.Count - 2])));
            int d = proxies != null && exitRaw != null ? proxies.Delay(exitRaw) : -1;
            stops.Add(d > 0 ? d + " ms" : d == 0 ? "超时" : "出口");
            return stops.ToArray();
        }

        static string DnsHint(string s)
        {
            switch (s)
            {
                case "on":
                case "off":     return null; // 开关本身就说明了
                case "custom":  return "自定义";
                case "missing": return "缺少 dns 段";
                default:        return "读不到配置";
            }
        }

        static string ModeName(string m)
        {
            switch (m)
            {
                case "rule":   return "规则模式";
                case "global": return "全局模式";
                case "direct": return "直连模式";
                default:       return m;
            }
        }

        static string Truncate(string s, int max)
        {
            if (s.Length <= max) return s;
            int cut = max - 1;
            if (char.IsHighSurrogate(s[cut - 1])) cut--; // 不把 emoji 劈成半个
            return s.Substring(0, cut) + "…";
        }

        // ── 出口节点与分组 ──────────────────────────────────────────
        void RefreshExit()
        {
            if (Interlocked.CompareExchange(ref fetching, 1, 0) != 0) return;
            exitAt = DateTime.UtcNow;
            bool wantSub = subMode;
            List<string> hops = new List<string>();
            ThreadPool.QueueUserWorkItem(delegate
            {
                string name = null;
                string liveMode = null;
                ProxySnapshot snap = null;
                SubscriptionStatus subSnap = null;
                bool ok = true;
                try { name = MihomoApi.ResolveExit(out liveMode, hops); }
                catch { ok = false; }
                if (ok) { try { snap = MihomoApi.Snapshot(); } catch { snap = null; } }
                if (ok && wantSub) { try { subSnap = MihomoApi.Provider(Config.SubscriptionProvider); } catch { subSnap = null; } }
                Post(delegate
                {
                    Interlocked.Exchange(ref fetching, 0);
                    if (!ok) { exitAt = DateTime.UtcNow.AddSeconds(3 - Config.ExitRefreshSec); return; } // 3 秒后重试
                    if (state != ServiceState.Running) return;
                    exitName = MihomoApi.Friendly(name);
                    exitRaw = name;
                    chain = hops;
                    mode = liveMode;
                    sub = subSnap;
                    if (snap != null) ApplySnapshot(snap);
                    UpdateUi();
                    menu.RefreshChild();
                });
            });
        }

        // 分组行跟着内核里的分组走（GLOBAL 的 all 就是配置里的顺序），只列可以手选的 select 组
        void ApplySnapshot(ProxySnapshot snap)
        {
            proxies = snap;
            List<string> names = snap == null ? new List<string>() : snap.SelectableGroups();
            string key = string.Join("\n", names.ToArray());
            if (key == groupKey) return;
            groupKey = key;
            groupRows = new List<Row>();
            foreach (string n in names)
            {
                string g = n;
                Row r = Row.Cmd(null, g, null, null);
                r.Key = g;
                r.Submenu = delegate { return NodeRows(g); };
                groupRows.Add(r);
            }
            RebuildIfIdle();
        }

        // 某个分组的节点列表：当前节点打勾，右侧是最近一次测速的延迟
        List<Row> NodeRows(string group)
        {
            List<Row> list = new List<Row>();
            ProxyGroupInfo g = proxies == null ? null : proxies.Group(group);
            if (g == null) { list.Add(Row.Label("读不到「" + group + "」，稍后再试")); return list; }
            Row head = Row.Label(group);
            head.Glyph = "bolt";
            head.Hint = testing ? "测速中…" : "测速";
            head.Enabled = !testing;
            head.KeepOpen = true;
            head.Click = delegate { TestGroup(group); };
            list.Add(head);
            foreach (string n in g.All)
            {
                string node = n;
                bool current = node == g.Now;
                int delay = proxies.Delay(node);
                Row r = Row.Cmd(current ? "check" : "", null, null, delegate { SelectNode(group, node); });
                r.Text = KitArt.SplitRegion(MihomoApi.Friendly(node), out r.Code);
                r.Selected = current;
                ProxyGroupInfo inner = proxies.Group(node);
                if (inner != null) r.Hint = KitArt.SplitRegion(MihomoApi.Friendly(inner.Now), out r.HintCode);
                else { r.Value = DelayText(delay); r.Tone = DelayTone(delay); }
                list.Add(r);
            }
            return list;
        }

        static string DelayText(int ms)
        {
            if (ms > 0) return ms + " ms";
            if (ms == 0) return "超时";
            return null;
        }

        static Tone DelayTone(int ms)
        {
            if (ms < 0) return Tone.Dim;
            if (ms == 0) return Tone.Bad;
            if (ms < 300) return Tone.Good;
            if (ms < 800) return Tone.Warn;
            return Tone.Bad;
        }

        void SelectNode(string group, string node)
        {
            if (state != ServiceState.Running) return;
            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                try { MihomoApi.Select(group, node); }
                catch (Exception ex) { err = ex.Message; }
                Post(delegate
                {
                    if (err != null) Balloon("没有切换成功", err, ToolTipIcon.Warning);
                    exitAt = DateTime.MinValue; // 马上刷新出口和分组
                    Poll();
                });
            });
        }

        // ── 订阅：流量 / 到期 / 立即更新 / 成员页 ──────────────────────
        List<Row> SubRows()
        {
            List<Row> list = new List<Row>();
            bool running = state == ServiceState.Running;
            string title = SubscriptionMeta.Title();
            if (title != null) list.Add(Row.Label(title));
            if (sub != null && sub.HasUsage)
            {
                list.Add(Row.Cmd("gauge", SubUsage.UsedLine(sub), SubUsage.LeftHint(sub), null));
                string exp = SubUsage.ExpireLine(sub, DateTime.Now);
                if (exp != null)
                {
                    Row er = Row.Cmd("calendar", exp, SubUsage.DaysHint(sub, DateTime.Now), null);
                    er.Tone = SubUsage.ExpireTone(sub, DateTime.Now);
                    list.Add(er);
                }
            }
            else
            {
                list.Add(Row.Cmd("info", running ? "订阅没有提供流量信息" : "代理没在运行，读不到流量", null, null));
            }
            if (sub != null && sub.UpdatedAt > DateTime.MinValue)
                list.Add(Row.Cmd("clock", "上次更新", sub.UpdatedAt.ToString("MM-dd HH:mm"), null));
            int iv = SubscriptionMeta.IntervalSec();
            if (iv > 0) list.Add(Row.Cmd("update", "自动更新", "每 " + SubUsage.IntervalText(iv), null));
            list.Add(Row.Separator());
            Row upd = Row.Cmd("restart", refreshingSub ? "更新中…" : "立即更新订阅", "重新拉节点和流量", RefreshSubscription);
            upd.Enabled = running && !busy && !refreshingSub;
            upd.KeepOpen = true;
            list.Add(upd);
            string web = SubscriptionMeta.WebPage();
            if (web != null)
            {
                Uri wu = new Uri(web);
                list.Add(Row.Cmd("external", "打开成员页", wu.Host, delegate { Launch(web, null, null); }));
            }
            return list;
        }

        // PUT /providers/proxies/nodes：内核马上重新拉订阅（节点、流量、到期都会更新）
        void RefreshSubscription()
        {
            if (refreshingSub || busy || state != ServiceState.Running) return;
            refreshingSub = true;
            menu.RefreshChild();
            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                SubscriptionStatus st = null;
                try { MihomoApi.UpdateProvider(Config.SubscriptionProvider); }
                catch (Exception ex) { err = ex.Message; }
                try { st = MihomoApi.Provider(Config.SubscriptionProvider); } catch { st = null; }
                Post(delegate
                {
                    refreshingSub = false;
                    if (st != null) sub = st;
                    if (err != null) Balloon("订阅没有更新成功", err, ToolTipIcon.Warning);
                    else Balloon("订阅已更新", st != null && st.HasUsage ? SubUsage.UsedLine(st) : "节点已重新拉取", ToolTipIcon.Info);
                    exitAt = DateTime.MinValue;
                    UpdateUi();
                    menu.RefreshChild();
                    Poll();
                });
            });
        }

        void TestGroup(string group) { RunDelayTest(new List<string> { group }); }

        void TestAll()
        {
            if (proxies == null) return;
            RunDelayTest(proxies.SelectableGroups());
        }

        // 测速：调内核 /group/{name}/delay（并发测组里所有节点），测完刷新延迟
        void RunDelayTest(List<string> groups)
        {
            if (testing || state != ServiceState.Running || groups.Count == 0) return;
            testing = true;
            UpdateUi();
            menu.RefreshChild();
            ThreadPool.QueueUserWorkItem(delegate
            {
                foreach (string g in groups)
                {
                    try { MihomoApi.TestGroupDelay(g); }
                    catch { }
                }
                Post(delegate
                {
                    testing = false;
                    exitAt = DateTime.MinValue;
                    UpdateUi();
                    Poll();
                });
            });
        }

        // ── 托盘交互 ──────────────────────────────────────────
        void OnTrayMouseUp(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Right) return;
            dnsState = DnsOverride.ReadState(); // 读的是本地小文件，很快
            bool hadSub = subMode;
            subMode = SubscriptionMeta.HasSubscription();
            if (subMode && !hadSub) exitAt = DateTime.MinValue; // 刚导入订阅：马上读一次流量
            Poll(); // 打开前同步一次，所见即所得
            RebuildRows();
            UpdateUi();
            menu.ShowAt(Cursor.Position);
            if (state == ServiceState.Running && (DateTime.UtcNow - exitAt).TotalSeconds > 3) RefreshExit();
        }

        void OnTrayDoubleClick(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            if (File.Exists(Config.HelperCli)) OpenHome(); else OpenPanel();
        }

        // ── 菜单动作 ──────────────────────────────────────────
        void DoStart()   { RunService("启动中…", ServiceOps.Start, false); }
        void DoStop()    { RunService("停止中…", ServiceOps.Stop, false); }
        void ToggleService()
        {
            if (state == ServiceState.Running || state == ServiceState.Starting) DoStop();
            else DoStart();
        }
        void DoRestart() { RunService("重启中…", ServiceOps.Restart, true); }

        void RunService(string text, Func<string> op, bool isRestart)
        {
            if (busy) return;
            busy = true;
            busyText = text;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                string err;
                try { err = op(); }
                catch (Exception ex) { err = ex.Message; }

                Post(delegate
                {
                    busy = false;
                    busyText = null;
                    ServiceState before = stable;
                    state = ServiceOps.Query();
                    if (state == ServiceState.Running || state == ServiceState.Stopped)
                    {
                        if (err == null)
                        {
                            if (isRestart && state == ServiceState.Running) Balloon("mihomo 已重启", "代理内核运行中", ToolTipIcon.Info);
                            else if (state != before) NotifyStable(state);
                        }
                        stable = state;
                    }
                    if (err != null) Balloon("操作未完成", err, ToolTipIcon.Warning);
                    if (state != ServiceState.Running) { exitName = null; ApplySnapshot(null); }
                    exitAt = DateTime.MinValue;
                    UpdateUi();
                    RebuildIfIdle();
                    Poll();
                });
            });
        }

        // 代理模式热切换：后台隐藏运行 proxy-mode.ps1（调 API 立即生效并写回 config.yaml），不需要管理员
        void SetMode(string m)
        {
            if (busy || state != ServiceState.Running || m == mode) return;
            if (m != "rule" && m != "global" && m != "direct") return;
            if (!File.Exists(Config.ProxyModeScript))
            {
                Balloon("找不到脚本", Config.ProxyModeScript, ToolTipIcon.Warning);
                return;
            }
            busy = true;
            busyText = "切换模式…";
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                try
                {
                    ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
                        "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " + ProcessArgs.Quote(Config.ProxyModeScript) +
                        " -Mode " + m + " -NoPause");
                    psi.UseShellExecute = false;
                    psi.CreateNoWindow = true;
                    psi.WorkingDirectory = Config.RootDir;
                    using (Process p = Process.Start(psi))
                    {
                        if (!p.WaitForExit(20000)) { try { p.Kill(); } catch { } err = "切换超时"; }
                        else if (p.ExitCode != 0) err = "内核没有接受切换，详见 logs\\scripts 里的 proxy-mode 记录";
                    }
                }
                catch (Exception ex) { err = ex.Message; }

                Post(delegate
                {
                    busy = false;
                    busyText = null;
                    if (err == null) { mode = m; Balloon("已切换为" + ModeName(m), "立即生效，重启后保持", ToolTipIcon.Info); }
                    else Balloon("模式没有切换", err, ToolTipIcon.Warning);
                    exitAt = DateTime.MinValue; // 出口可能跟着变
                    UpdateUi();
                    Poll();
                });
            });
        }

        // DNS 覆写要改配置并重启内核（需要管理员）：开一个窗口运行 dns-override.ps1，过程和结果都在窗口里
        void ToggleDns()
        {
            if (busy) return;
            string target = dnsState == "on" ? "off" : dnsState == "off" ? "on" : "toggle";
            RunScriptWindow(Config.DnsOverrideScript, "-State " + target);
        }

        // 导入：窗口里先弹粘贴框（自动带上剪贴板里的链接），过程和结果都在窗口里
        void OpenImport() { RunScriptWindow(Config.ImportScript, null); }

        void UpdatePanel() { RunScriptWindow(Config.UpdatePanelScript, null); }

        // 自建节点：只要窗口，不要黑色控制台（脚本自己就是一个 WinForms 窗口，保存后热加载，不需要管理员）
        void OpenCustomNodes()
        {
            if (busy) return;
            if (!File.Exists(Config.CustomNodeScript))
            {
                Balloon("找不到脚本", Config.CustomNodeScript + "（运行 update.cmd 升级套件）", ToolTipIcon.Warning);
                return;
            }
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
                    "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " + ProcessArgs.Quote(Config.CustomNodeScript));
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = Config.RootDir;
                using (Process.Start(psi)) { }
                exitAt = DateTime.UtcNow.AddSeconds(5 - Config.ExitRefreshSec); // 窗口里保存后，几秒内刷新节点列表
            }
            catch (Exception ex) { Balloon("打不开自建节点窗口", ex.Message, ToolTipIcon.Warning); }
        }

        void RunScriptWindow(string script, string args)
        {
            if (busy) return;
            if (!File.Exists(script))
            {
                Balloon("找不到脚本", script, ToolTipIcon.Warning);
                return;
            }
            Launch("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -File " + ProcessArgs.Quote(script) + (string.IsNullOrEmpty(args) ? "" : " " + args),
                Config.RootDir);
        }

        void OpenPanel()
        {
            string url = null;
            try { url = PanelLink.ReadUrl(); } catch { }
            string safeUrl;
            if (!PanelLink.TryGetSafeHttpUrl(url, out safeUrl))
            {
                Balloon("找不到有效的面板地址", "请检查桌面「" + Config.PanelShortcutName + "」或 config\\config.yaml", ToolTipIcon.Warning);
                return;
            }
            Launch(safeUrl, null, null);
        }

        void OpenReport()
        {
            if (!File.Exists(Config.StatusScript))
            {
                Balloon("找不到状态脚本", Config.StatusScript, ToolTipIcon.Warning);
                return;
            }
            // 新控制台窗口展示报告；-NoExit 保留窗口供阅读（脚本自身的暂停由 -NoPause 关闭）
            Launch("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -NoExit -File " + ProcessArgs.Quote(Config.StatusScript) + " -NoPause",
                Config.RootDir);
        }

        void Launch(string file, string args, string dir)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(file);
                if (args != null) psi.Arguments = args;
                if (dir != null) psi.WorkingDirectory = dir;
                psi.UseShellExecute = true;
                using (Process.Start(psi)) { }
            }
            catch (Exception ex)
            {
                Balloon("无法打开", ex.Message, ToolTipIcon.Warning);
            }
        }

        void ExitApp()
        {
            ExitThread(); // → ExitThreadCore → Cleanup；只退托盘，不碰内核
        }

        // ── 杂项 ──────────────────────────────────────────
        void Balloon(string title, string text, ToolTipIcon icon)
        {
            try { tray.ShowBalloonTip(3000, title, string.IsNullOrEmpty(text) ? " " : text, icon); }
            catch { }
        }

        void Post(Action action)
        {
            try
            {
                if (!cleaned && menu.IsHandleCreated && !menu.IsDisposed) menu.BeginInvoke(action);
            }
            catch { }
        }

        void LoadIcons()
        {
            int size = Dpi.TrayIconSize();
            Icon oldOn = iconOn, oldOff = iconOff;
            iconOn = IconLoader.Load(Config.IconOn, size);
            iconOff = IconLoader.Load(Config.IconOff, size);
            tray.Icon = state == ServiceState.Running ? iconOn : iconOff;
            if (oldOn != null) oldOn.Dispose();
            if (oldOff != null) oldOff.Dispose();
        }

        void OnDisplayChanged(object sender, EventArgs e)
        {
            Post(LoadIcons); // 缩放改变后按新尺寸重载托盘图标
        }

        protected override void ExitThreadCore()
        {
            Cleanup();
            base.ExitThreadCore();
        }

        void Cleanup()
        {
            if (cleaned) return;
            cleaned = true;
            try
            {
                timer.Stop();
                SystemEvents.DisplaySettingsChanged -= OnDisplayChanged;
                menu.CloseMenu();
                tray.Visible = false; // 先隐藏，避免退出后图标残留
                tray.Dispose();
            }
            catch { }
        }
    }

    // ═══════════════════════════ 服务控制 ═══════════════════════════
    enum ServiceAction { Start, Stop, Restart }

    static class ProcessArgs
    {
        public static string Quote(string arg)
        {
            if (string.IsNullOrEmpty(arg)) return "\"\"";
            bool needsQuotes = false;
            for (int i = 0; i < arg.Length; i++)
            {
                char c = arg[i];
                if (char.IsWhiteSpace(c) || c == '"') { needsQuotes = true; break; }
            }
            if (!needsQuotes) return arg;

            StringBuilder sb = new StringBuilder();
            sb.Append('"');
            int slashes = 0;
            for (int i = 0; i < arg.Length; i++)
            {
                char c = arg[i];
                if (c == '\\')
                {
                    slashes++;
                }
                else if (c == '"')
                {
                    if (slashes > 0) { sb.Append('\\', slashes * 2); slashes = 0; }
                    sb.Append("\\\"");
                }
                else
                {
                    if (slashes > 0) { sb.Append('\\', slashes); slashes = 0; }
                    sb.Append(c);
                }
            }
            if (slashes > 0) sb.Append('\\', slashes * 2);
            sb.Append('"');
            return sb.ToString();
        }
    }

    static class ServiceOps
    {
        static string N { get { return Config.ServiceName; } }

        public static ServiceState Query()
        {
            try
            {
                using (ServiceController sc = new ServiceController(N))
                {
                    switch (sc.Status)
                    {
                        case ServiceControllerStatus.Running: return ServiceState.Running;
                        case ServiceControllerStatus.Stopped:
                        case ServiceControllerStatus.Paused: return ServiceState.Stopped;
                        case ServiceControllerStatus.StartPending:
                        case ServiceControllerStatus.ContinuePending: return ServiceState.Starting;
                        default: return ServiceState.Stopping;
                    }
                }
            }
            catch (InvalidOperationException) { return ServiceState.Missing; }
            catch { return ServiceState.Unknown; }
        }

        static TimeSpan Wait { get { return TimeSpan.FromSeconds(Config.ServiceTimeoutSec); } }

        // 返回 null = 成功（或已交给 UAC 提权进程），否则为错误说明
        public static string Start()
        {
            try
            {
                using (ServiceController sc = new ServiceController(N))
                {
                    EnsureAutoStart();
                    sc.Refresh();
                    if (sc.Status == ServiceControllerStatus.Running) return null;
                    if (sc.Status == ServiceControllerStatus.StopPending) sc.WaitForStatus(ServiceControllerStatus.Stopped, Wait);
                    if (sc.Status != ServiceControllerStatus.StartPending) sc.Start();
                    sc.WaitForStatus(ServiceControllerStatus.Running, Wait);
                    return null;
                }
            }
            catch (System.ServiceProcess.TimeoutException) { return "等待服务启动超时，可查看「详细状态报告」。"; }
            catch (Exception ex)
            {
                if (IsAccessDenied(ex)) return Elevated(ServiceAction.Start);
                return "启动失败：" + Innermost(ex).Message;
            }
        }

        public static string Stop()
        {
            try
            {
                using (ServiceController sc = new ServiceController(N))
                {
                    sc.Refresh();
                    if (sc.Status == ServiceControllerStatus.Stopped) return null;
                    if (sc.Status != ServiceControllerStatus.StopPending) sc.Stop(); // 只停内核，不改启动类型
                    sc.WaitForStatus(ServiceControllerStatus.Stopped, Wait);
                    return null;
                }
            }
            catch (System.ServiceProcess.TimeoutException) { return "等待服务停止超时，可查看「详细状态报告」。"; }
            catch (Exception ex)
            {
                if (IsAccessDenied(ex)) return Elevated(ServiceAction.Stop);
                return "停止失败：" + Innermost(ex).Message;
            }
        }

        public static string Restart()
        {
            try
            {
                using (ServiceController sc = new ServiceController(N))
                {
                    EnsureAutoStart();
                    sc.Refresh();
                    if (sc.Status != ServiceControllerStatus.Stopped)
                    {
                        if (sc.Status != ServiceControllerStatus.StopPending) sc.Stop();
                        sc.WaitForStatus(ServiceControllerStatus.Stopped, Wait);
                    }
                    sc.Start();
                    sc.WaitForStatus(ServiceControllerStatus.Running, Wait);
                    return null;
                }
            }
            catch (System.ServiceProcess.TimeoutException) { return "等待服务重启超时，可查看「详细状态报告」。"; }
            catch (Exception ex)
            {
                if (IsAccessDenied(ex)) return Elevated(ServiceAction.Restart);
                return "重启失败：" + Innermost(ex).Message;
            }
        }

        // start 语义：恢复 Automatic。已是 Automatic 就不碰（不需要 DC 权限）
        static void EnsureAutoStart()
        {
            int start = ReadStartType();
            if (start == 2 || start < 0) return; // 2 = SERVICE_AUTO_START；读不到则不动
            if (!Native.SetServiceAutoStart(N))
                throw new UnauthorizedAccessException("无权修改服务启动类型");
        }

        static int ReadStartType()
        {
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\" + N))
                {
                    if (k == null) return -1;
                    object v = k.GetValue("Start");
                    return v is int ? (int)v : -1;
                }
            }
            catch { return -1; }
        }

        static bool IsAccessDenied(Exception ex)
        {
            for (Exception e = ex; e != null; e = e.InnerException)
            {
                if (e is UnauthorizedAccessException) return true;
                Win32Exception w = e as Win32Exception;
                if (w != null && w.NativeErrorCode == 5) return true;
            }
            return false;
        }

        static Exception Innermost(Exception ex)
        {
            while (ex.InnerException != null) ex = ex.InnerException;
            return ex;
        }

        public static string BuildElevatedCommand(ServiceAction action)
        {
            string svc = N.Replace("'", "''");
            switch (action)
            {
                case ServiceAction.Start:
                    return "$ErrorActionPreference='Stop'; Set-Service -Name '" + svc + "' -StartupType Automatic; Start-Service -Name '" + svc + "'";
                case ServiceAction.Stop:
                    return "$ErrorActionPreference='Stop'; Stop-Service -Name '" + svc + "' -Force";
                case ServiceAction.Restart:
                    return "$ErrorActionPreference='Stop'; Set-Service -Name '" + svc + "' -StartupType Automatic; Restart-Service -Name '" + svc + "' -Force";
                default:
                    throw new ArgumentOutOfRangeException("action");
            }
        }

        // 回退：弹 UAC，用固定枚举 + UTF-16LE Base64 -EncodedCommand 执行；被拒/取消不抛出
        static string Elevated(ServiceAction action)
        {
            try
            {
                string script = BuildElevatedCommand(action);
                string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
                    "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand " + encoded);
                psi.Verb = "runas";
                psi.UseShellExecute = true;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                using (Process p = Process.Start(psi))
                {
                    if (p != null)
                    {
                        if (!p.WaitForExit((Config.ServiceTimeoutSec + 10) * 1000))
                            return "等待管理员操作超时，可查看「详细状态报告」。";
                        if (p.ExitCode != 0)
                            return "管理员操作失败（退出码 " + p.ExitCode + "），可查看「详细状态报告」。";
                    }
                }
                return null;
            }
            catch (Win32Exception ex)
            {
                return ex.NativeErrorCode == 1223 ? "已取消管理员授权，操作未执行。" : "提权失败：" + ex.Message;
            }
            catch (Exception ex)
            {
                return "提权失败：" + ex.Message;
            }
        }
    }

    // ═══════════════════════════ 面板地址 / API ═══════════════════════════
    sealed class ApiEndpoint
    {
        public string Base;
        public string Secret;
    }

    static class PanelLink
    {
        static bool HasUnsafeUriChars(string s)
        {
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (char.IsWhiteSpace(c) || c < 0x20 || c == 0x7F ||
                    c == '"' || c == '\'' || c == '<' || c == '>' || c == '`' || c == '\\')
                    return true;
            }
            return false;
        }

        static bool IsValidHost(string host)
        {
            if (string.IsNullOrEmpty(host) || HasUnsafeUriChars(host) || host.IndexOf('%') >= 0) return false;
            IPAddress ip;
            if (IPAddress.TryParse(host, out ip)) return true;
            return Regex.IsMatch(host, @"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$");
        }

        static string FormatCanonicalSafeUrl(Uri u)
        {
            string host = u.Host.Trim('[', ']');
            IPAddress ip;
            if (IPAddress.TryParse(host, out ip))
            {
                host = ip.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6
                    ? "[" + ip.ToString() + "]"
                    : ip.ToString();
            }
            string portPart = u.IsDefaultPort ? "" : ":" + u.Port;
            string pathAndQuery = u.GetComponents(UriComponents.PathAndQuery, UriFormat.UriEscaped);
            if (string.IsNullOrEmpty(pathAndQuery)) pathAndQuery = "/";
            else if (!pathAndQuery.StartsWith("/")) pathAndQuery = "/" + pathAndQuery;
            string frag = u.GetComponents(UriComponents.Fragment, UriFormat.UriEscaped);
            string fragPart = string.IsNullOrEmpty(frag) ? "" : "#" + frag;
            return u.Scheme + "://" + host + portPart + pathAndQuery + fragPart;
        }

        public static bool TryGetSafeHttpUrl(string url, out string canonicalUrl)
        {
            canonicalUrl = null;
            Uri u;
            if (!TryGetSafeHttpUri(url, out u)) return false;
            string formatted = FormatCanonicalSafeUrl(u);
            if (HasUnsafeUriChars(formatted)) return false;
            canonicalUrl = formatted;
            return true;
        }

        public static bool TryGetSafeHttpUri(string url, out Uri safeUri)
        {
            safeUri = null;
            if (string.IsNullOrEmpty(url)) return false;
            if (HasUnsafeUriChars(url)) return false;
            Uri u;
            if (!Uri.TryCreate(url, UriKind.Absolute, out u)) return false;
            if (u.Scheme != Uri.UriSchemeHttp && u.Scheme != Uri.UriSchemeHttps) return false;
            if (string.IsNullOrEmpty(u.Host) || !string.IsNullOrEmpty(u.UserInfo)) return false;
            if (u.Port < 1 || u.Port > 65535) return false;
            if (!IsValidHost(u.Host.Trim('[', ']')) || !IsValidHost(u.DnsSafeHost.Trim('[', ']'))) return false;
            if (HasUnsafeUriChars(u.AbsoluteUri)) return false;
            safeUri = u;
            return true;
        }

        public static bool IsSafeHttpUrl(string url)
        {
            string canonical;
            return TryGetSafeHttpUrl(url, out canonical);
        }

        public static string ShortcutPath()
        {
            string[] candidates = {
                SafeCombine(Environment.SpecialFolder.DesktopDirectory),
                Config.PanelShortcutFallback,
                SafeCombine(Environment.SpecialFolder.CommonDesktopDirectory)
            };
            foreach (string c in candidates)
            {
                try { if (!string.IsNullOrEmpty(c) && File.Exists(c)) return c; } catch { }
            }
            return null;
        }

        static string SafeCombine(Environment.SpecialFolder folder)
        {
            try { return Path.Combine(Environment.GetFolderPath(folder), Config.PanelShortcutName); }
            catch { return null; }
        }

        static string ReadShortcutUrl()
        {
            string path = ShortcutPath();
            if (path == null) return null;
            foreach (string line in File.ReadAllLines(path))
            {
                string t = line.Trim();
                if (t.StartsWith("URL=", StringComparison.OrdinalIgnoreCase))
                {
                    string candidate = t.Substring(4).Trim();
                    string canonical;
                    return TryGetSafeHttpUrl(candidate, out canonical) ? canonical : null;
                }
            }
            return null;
        }

        static string ParseYamlScalar(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            string s = raw.TrimStart();
            if (s.Length == 0) return "";
            if (s[0] == '"')
            {
                StringBuilder sb = new StringBuilder();
                bool esc = false;
                for (int i = 1; i < s.Length; i++)
                {
                    char c = s[i];
                    if (esc)
                    {
                        if (c == 'n') sb.Append('\n');
                        else if (c == 'r') sb.Append('\r');
                        else if (c == 't') sb.Append('\t');
                        else sb.Append(c);
                        esc = false;
                    }
                    else if (c == '\\') esc = true;
                    else if (c == '"') break;
                    else sb.Append(c);
                }
                return sb.ToString();
            }
            if (s[0] == '\'')
            {
                StringBuilder sb = new StringBuilder();
                for (int i = 1; i < s.Length; i++)
                {
                    char c = s[i];
                    if (c == '\'')
                    {
                        if (i + 1 < s.Length && s[i + 1] == '\'') { sb.Append('\''); i++; }
                        else break;
                    }
                    else sb.Append(c);
                }
                return sb.ToString();
            }
            if (s[0] == '#') return "";
            return Regex.Replace(s, @"\s+#.*$", "").Trim();
        }

        static string FormatHostPortBase(string host, string portStr)
        {
            if (string.IsNullOrEmpty(host) || string.IsNullOrEmpty(portStr)) return null;
            int port;
            if (!int.TryParse(portStr.Trim(), out port) || port < 1 || port > 65535) return null;

            string h = host.Trim().Trim('[', ']');
            if (h == "0.0.0.0" || h == "*" || h == "::" || h == "0:0:0:0:0:0:0:0") h = "127.0.0.1";
            if (!IsValidHost(h)) return null;

            IPAddress ip;
            if (IPAddress.TryParse(h, out ip) && ip.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6)
                return "http://[" + ip.ToString() + "]:" + port;
            return "http://" + h + ":" + port;
        }

        static string NormalizeControllerBase(string controller)
        {
            if (string.IsNullOrEmpty(controller)) return Config.ApiFallback;
            string trimmed = controller.Trim();
            if (HasUnsafeUriChars(trimmed)) return Config.ApiFallback;
            string c = Regex.Replace(trimmed, @"^https?://", "", RegexOptions.IgnoreCase).TrimEnd('/');
            if (c.IndexOf('/') >= 0) return Config.ApiFallback;

            string formatted = null;
            Match m6 = Regex.Match(c, @"^\[([^\]]+)\]:(\d+)$");
            if (m6.Success)
            {
                formatted = FormatHostPortBase(m6.Groups[1].Value, m6.Groups[2].Value);
            }
            else
            {
                Match mPortOnly = Regex.Match(c, @"^:(\d+)$");
                if (mPortOnly.Success)
                {
                    formatted = FormatHostPortBase("127.0.0.1", mPortOnly.Groups[1].Value);
                }
                else
                {
                    Match mHostPort = Regex.Match(c, @"^([^:]+):(\d+)$");
                    if (mHostPort.Success)
                        formatted = FormatHostPortBase(mHostPort.Groups[1].Value, mHostPort.Groups[2].Value);
                }
            }
            return formatted ?? Config.ApiFallback;
        }

        public static ApiEndpoint ReadApiFromConfig(string configPath)
        {
            ApiEndpoint ep = new ApiEndpoint { Base = Config.ApiFallback, Secret = "" };
            if (string.IsNullOrEmpty(configPath) || !File.Exists(configPath)) return ep;
            try
            {
                string text = File.ReadAllText(configPath, Encoding.UTF8);
                Match mc = Regex.Match(text, @"(?m)^external-controller\s*:\s*([^\r\n]*)$");
                if (mc.Success)
                {
                    string ctrl = ParseYamlScalar(mc.Groups[1].Value);
                    if (!string.IsNullOrEmpty(ctrl)) ep.Base = NormalizeControllerBase(ctrl);
                }
                Match ms = Regex.Match(text, @"(?m)^secret\s*:\s*([^\r\n]*)$");
                if (ms.Success)
                {
                    string sec = ParseYamlScalar(ms.Groups[1].Value);
                    if (!string.IsNullOrEmpty(sec) && sec != "__API_SECRET__") ep.Secret = sec;
                }
            }
            catch { }
            return ep;
        }

        public static string BuildPanelUrlFromConfig(string configPath)
        {
            if (string.IsNullOrEmpty(configPath) || !File.Exists(configPath)) return null;
            ApiEndpoint ep = ReadApiFromConfig(configPath);
            Uri u;
            if (!TryGetSafeHttpUri(ep.Base, out u)) return null;
            string bareHost = u.Host.Trim('[', ']');
            IPAddress ip;
            if (IPAddress.TryParse(bareHost, out ip)) bareHost = ip.ToString();
            int port = u.Port;
            string url = ep.Base + "/ui/?hostname=" + Uri.EscapeDataString(bareHost) + "&port=" + port;
            if (!string.IsNullOrEmpty(ep.Secret)) url += "&secret=" + Uri.EscapeDataString(ep.Secret);
            string canonical;
            return TryGetSafeHttpUrl(url, out canonical) ? canonical : null;
        }

        // 每次现读，不缓存、不硬编码（URL 含密钥）；桌面快捷方式不存在时回退读 config\config.yaml
        public static string ReadUrl()
        {
            string url = null;
            try { url = ReadShortcutUrl(); } catch { }
            string canonical;
            if (TryGetSafeHttpUrl(url, out canonical)) return canonical;
            return BuildPanelUrlFromConfig(Config.ConfigFile);
        }

        public static ApiEndpoint ReadApiFromShortcutAndConfig(string shortcutUrl, string configPath)
        {
            ApiEndpoint cfgEp = ReadApiFromConfig(configPath);
            Uri u;
            if (!TryGetSafeHttpUri(shortcutUrl, out u)) return cfgEp;

            // 兼容 metacubexd / zashboard / yacd：…#/setup?hostname=…&port=…&secret=…
            string host = Param(shortcutUrl, "hostname"), port = Param(shortcutUrl, "port"), secret = Param(shortcutUrl, "secret");
            if (string.IsNullOrEmpty(host)) host = u.Host;
            if (string.IsNullOrEmpty(port)) port = u.Port.ToString();

            string shortcutBase = FormatHostPortBase(host, port);
            if (string.IsNullOrEmpty(shortcutBase)) return cfgEp;

            ApiEndpoint ep = new ApiEndpoint { Base = shortcutBase, Secret = "" };
            if (!string.IsNullOrEmpty(secret) && secret != "__API_SECRET__")
            {
                ep.Secret = secret;
            }
            else if (string.Equals(shortcutBase, cfgEp.Base, StringComparison.OrdinalIgnoreCase))
            {
                // 仅当快捷方式指向与 config.yaml 相同的控制器地址时才复用本地 secret，防止跨主机泄露
                ep.Secret = cfgEp.Secret;
            }
            return ep;
        }

        public static ApiEndpoint ReadApi()
        {
            string url = null;
            try { url = ReadShortcutUrl(); } catch { }
            return ReadApiFromShortcutAndConfig(url, Config.ConfigFile);
        }

        static string Param(string url, string key)
        {
            Match m = Regex.Match(url, "[?&#]" + key + "=([^&#]*)", RegexOptions.IgnoreCase);
            return m.Success ? Uri.UnescapeDataString(m.Groups[1].Value) : null;
        }
    }

    static class MihomoApi
    {
        // 首页里把代理关了，或改成了「系统代理」：内核还在跑，但不再接管全部流量，得让人看得出来
        public static volatile bool TunOff;

        static string matchGroup;
        static DateTime matchAt = DateTime.MinValue;

        // 解析当前“默认出口”：MATCH 规则指向的组 → 沿 now 一路展开到具体节点
        public static string ResolveExit(out string mode, List<string> hops)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            Dictionary<string, object> configs = Get(ep, "/configs");
            mode = Str(configs, "mode").ToLowerInvariant();
            object tun, enable = null;
            Dictionary<string, object> t = configs.TryGetValue("tun", out tun) ? tun as Dictionary<string, object> : null;
            TunOff = t != null && t.TryGetValue("enable", out enable) && enable is bool && !(bool)enable;
            if (mode == "direct") { hops.Add("DIRECT"); return "DIRECT"; }

            string start = Config.ExitGroup;
            if (string.IsNullOrEmpty(start)) start = mode == "global" ? "GLOBAL" : MatchGroup(ep);
            if (string.IsNullOrEmpty(start)) return null;

            string name = start;
            hops.Add(name);
            for (int depth = 0; depth < 8; depth++)
            {
                string now = Str(Get(ep, "/proxies/" + Uri.EscapeDataString(name)), "now");
                if (now.Length == 0 || now == name) break;
                name = now;
                hops.Add(name);
            }
            return name;
        }

        public static string Friendly(string name)
        {
            if (string.IsNullOrEmpty(name)) return null;
            if (name == "DIRECT") return "直连";
            if (name == "REJECT") return "拒绝";
            return name;
        }

        static string MatchGroup(ApiEndpoint ep)
        {
            if (matchGroup != null && (DateTime.UtcNow - matchAt).TotalMinutes < 5) return matchGroup;
            string found = null;
            Dictionary<string, object> r = Get(ep, "/rules");
            object[] list = (r != null && r.ContainsKey("rules")) ? r["rules"] as object[] : null;
            if (list != null)
            {
                foreach (object o in list)
                {
                    Dictionary<string, object> rule = o as Dictionary<string, object>;
                    if (rule != null && string.Equals(Str(rule, "type"), "Match", StringComparison.OrdinalIgnoreCase))
                        found = Str(rule, "proxy");
                }
            }
            matchGroup = found;
            matchAt = DateTime.UtcNow;
            return found;
        }

        // 切换分组里的节点：PUT /proxies/{group} {"name": node}
        public static void Select(string group, string node)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            JavaScriptSerializer js = new JavaScriptSerializer();
            Dictionary<string, object> body = new Dictionary<string, object>();
            body["name"] = node;
            Send(ep, "PUT", "/proxies/" + Uri.EscapeDataString(group), js.Serialize(body), 5000);
        }

        // 并发测一个组里所有节点的延迟（内核会把结果记进各节点的 history）
        public static void TestGroupDelay(string group)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            Send(ep, "GET", "/group/" + Uri.EscapeDataString(group) + "/delay?url=" + Uri.EscapeDataString(Config.DelayTestUrl) +
                 "&timeout=5000", null, 15000);
        }

        public static ProxySnapshot Snapshot()
        {
            return ProxySnapshot.Parse(Get(PanelLink.ReadApi(), "/proxies"));
        }

        public static SubscriptionStatus Provider(string name)
        {
            return SubscriptionStatus.Parse(Get(PanelLink.ReadApi(), "/providers/proxies/" + Uri.EscapeDataString(name)));
        }

        // 订阅服务器慢时拉取要一会儿，给足 30 秒
        public static void UpdateProvider(string name)
        {
            Send(PanelLink.ReadApi(), "PUT", "/providers/proxies/" + Uri.EscapeDataString(name), null, 30000);
        }

        internal static void Send(ApiEndpoint ep, string method, string path, string json, int timeoutMs)
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(ep.Base + path);
            req.Method = method;
            req.Proxy = null;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.KeepAlive = false;
            if (!string.IsNullOrEmpty(ep.Secret)) req.Headers[HttpRequestHeader.Authorization] = "Bearer " + ep.Secret;
            if (json != null)
            {
                byte[] data = Encoding.UTF8.GetBytes(json);
                req.ContentType = "application/json";
                req.ContentLength = data.Length;
                using (Stream s = req.GetRequestStream()) s.Write(data, 0, data.Length);
            }
            try
            {
                using (WebResponse resp = req.GetResponse()) { }
            }
            catch (WebException ex)
            {
                HttpWebResponse r = ex.Response as HttpWebResponse;
                if (r == null) throw;
                string msg = "";
                try { using (StreamReader sr = new StreamReader(r.GetResponseStream(), Encoding.UTF8)) msg = sr.ReadToEnd(); } catch { }
                r.Close();
                throw new InvalidOperationException("内核返回 " + (int)r.StatusCode + (msg.Length > 0 ? "：" + msg.Trim() : ""));
            }
        }

        internal static Dictionary<string, object> Get(ApiEndpoint ep, string path)
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(ep.Base + path);
            req.Proxy = null; // 本机 API 绝不走系统代理
            req.Timeout = 2500;
            req.ReadWriteTimeout = 2500;
            req.KeepAlive = false;
            if (!string.IsNullOrEmpty(ep.Secret)) req.Headers[HttpRequestHeader.Authorization] = "Bearer " + ep.Secret;
            using (WebResponse resp = req.GetResponse())
            using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
            {
                JavaScriptSerializer js = new JavaScriptSerializer();
                js.MaxJsonLength = int.MaxValue;
                return js.DeserializeObject(sr.ReadToEnd()) as Dictionary<string, object>;
            }
        }

        internal static string Str(Dictionary<string, object> d, string key)
        {
            object v;
            return d != null && d.TryGetValue(key, out v) && v != null ? v.ToString() : "";
        }
    }

    // ═══════════════════════════ 本机助手（bin\kit.exe）的接口 ═══════════════════════════
    sealed class KitUpdate
    {
        public string Current, Latest;
        public bool Notify, Busy;

        public static KitUpdate Parse(Dictionary<string, object> d)
        {
            if (d == null) return null;
            KitUpdate u = new KitUpdate();
            u.Current = MihomoApi.Str(d, "current");
            u.Latest = MihomoApi.Str(d, "latest");
            u.Notify = MihomoApi.Str(d, "notify") == "True" && u.Latest.Length > 0;
            string state = MihomoApi.Str(d, "state");
            u.Busy = state == "downloading" || state == "applying";
            return u;
        }
    }

    static class KitHelper
    {
        static ApiEndpoint Endpoint()
        {
            JavaScriptSerializer js = new JavaScriptSerializer();
            Dictionary<string, object> d = js.DeserializeObject(File.ReadAllText(Config.HelperEndpointFile)) as Dictionary<string, object>;
            int port;
            if (!int.TryParse(MihomoApi.Str(d, "port"), out port) || port < 1 || port > 65535) throw new InvalidOperationException("助手没在运行");
            ApiEndpoint ep = new ApiEndpoint();
            ep.Base = "http://127.0.0.1:" + port;
            ep.Secret = File.ReadAllText(Config.HelperTokenFile).Trim();
            return ep;
        }

        public static KitUpdate GetUpdate() { return KitUpdate.Parse(MihomoApi.Get(Endpoint(), "/api/update")); }

        public static void Post(string path, string json) { MihomoApi.Send(Endpoint(), "POST", path, json, 10000); }

        public static string SkipBody(string version)
        {
            Dictionary<string, object> d = new Dictionary<string, object>();
            d["version"] = version;
            return new JavaScriptSerializer().Serialize(d);
        }
    }

    // ═══════════════════════════ 分组与节点快照（GET /proxies） ═══════════════════════════
    sealed class ProxyGroupInfo
    {
        public string Name;
        public string Type;   // Selector / URLTest / Fallback / LoadBalance
        public string Now;
        public bool Hidden;   // 配置里 hidden: true（比如自建节点的前置分组），托盘不列
        public List<string> All = new List<string>();
    }

    sealed class ProxySnapshot
    {
        readonly Dictionary<string, ProxyGroupInfo> groups = new Dictionary<string, ProxyGroupInfo>();
        readonly Dictionary<string, int> delays = new Dictionary<string, int>();
        readonly List<string> order = new List<string>(); // GLOBAL.all = 配置里的分组顺序

        public static ProxySnapshot Parse(Dictionary<string, object> root)
        {
            ProxySnapshot s = new ProxySnapshot();
            object po;
            Dictionary<string, object> map = (root != null && root.TryGetValue("proxies", out po)) ? po as Dictionary<string, object> : null;
            if (map == null) return s;
            foreach (KeyValuePair<string, object> kv in map)
            {
                Dictionary<string, object> p = kv.Value as Dictionary<string, object>;
                if (p == null) continue;
                object all;
                if (p.TryGetValue("all", out all) && all is object[])
                {
                    ProxyGroupInfo g = new ProxyGroupInfo();
                    g.Name = kv.Key;
                    g.Type = Str(p, "type");
                    g.Now = Str(p, "now");
                    object hid;
                    g.Hidden = p.TryGetValue("hidden", out hid) && hid is bool && (bool)hid;
                    foreach (object o in (object[])all) if (o != null) g.All.Add(o.ToString());
                    s.groups[kv.Key] = g;
                }
                s.delays[kv.Key] = LastDelay(p);
            }
            ProxyGroupInfo global;
            if (s.groups.TryGetValue("GLOBAL", out global)) s.order.AddRange(global.All);
            foreach (string k in s.groups.Keys) if (!s.order.Contains(k)) s.order.Add(k);
            return s;
        }

        public ProxyGroupInfo Group(string name)
        {
            ProxyGroupInfo g;
            return name != null && groups.TryGetValue(name, out g) ? g : null;
        }

        // 托盘里列出的分组：可以手选的 select 组，按配置顺序，不含 GLOBAL
        public List<string> SelectableGroups()
        {
            List<string> list = new List<string>();
            foreach (string n in order)
            {
                ProxyGroupInfo g = Group(n);
                if (g != null && n != "GLOBAL" && !g.Hidden && string.Equals(g.Type, "Selector", StringComparison.OrdinalIgnoreCase)) list.Add(n);
            }
            return list;
        }

        // 最近一次测速：>0 毫秒，0 = 超时 / 失败，-1 = 还没测过
        public int Delay(string name)
        {
            int d;
            return name != null && delays.TryGetValue(name, out d) ? d : -1;
        }

        static int LastDelay(Dictionary<string, object> p)
        {
            object h;
            object[] list = p.TryGetValue("history", out h) ? h as object[] : null;
            if (list == null || list.Length == 0) return -1;
            Dictionary<string, object> last = list[list.Length - 1] as Dictionary<string, object>;
            object d;
            if (last == null || !last.TryGetValue("delay", out d) || d == null) return -1;
            try { return Convert.ToInt32(d); } catch { return -1; }
        }

        static string Str(Dictionary<string, object> d, string key)
        {
            object v;
            return d.TryGetValue(key, out v) && v != null ? v.ToString() : "";
        }
    }

    // ═══════════════════════════ 订阅：流量 / 到期 / 成员页 ═══════════════════════════
    // 流量和到期是内核每次更新订阅时从响应头 subscription-userinfo 读的（GET /providers/proxies/nodes 的 subscriptionInfo）。
    // 成员页地址、订阅名称、更新间隔由导入脚本存在 config\private\subscription-meta.json（common.ps1 的 Save-SubscriptionMeta）。
    sealed class SubscriptionStatus
    {
        public bool HasUsage;
        public long Upload, Download, Total, Expire; // Expire：Unix 秒，0 = 不过期
        public DateTime UpdatedAt = DateTime.MinValue; // 本地时间

        public long Used { get { return Upload + Download; } }

        public static SubscriptionStatus Parse(Dictionary<string, object> p)
        {
            SubscriptionStatus s = new SubscriptionStatus();
            if (p == null) return s;
            Dictionary<string, object> info = Field(p, "subscriptionInfo") as Dictionary<string, object>;
            if (info != null)
            {
                s.Upload = Num(info, "Upload");
                s.Download = Num(info, "Download");
                s.Total = Num(info, "Total");
                s.Expire = Num(info, "Expire");
                s.HasUsage = true;
            }
            object ua = Field(p, "updatedAt");
            DateTime t;
            if (ua != null && DateTime.TryParse(ua.ToString(), System.Globalization.CultureInfo.InvariantCulture,
                    System.Globalization.DateTimeStyles.AdjustToUniversal | System.Globalization.DateTimeStyles.AssumeUniversal, out t) && t.Year > 2000)
                s.UpdatedAt = t.ToLocalTime();
            return s;
        }

        // 字段名大小写都认（内核输出 Upload / Download / Total / Expire）
        static object Field(Dictionary<string, object> d, string key)
        {
            object v;
            if (d.TryGetValue(key, out v)) return v;
            foreach (KeyValuePair<string, object> kv in d)
                if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase)) return kv.Value;
            return null;
        }

        static long Num(Dictionary<string, object> d, string key)
        {
            object v = Field(d, key);
            if (v == null) return 0;
            try { long n = Convert.ToInt64(v, System.Globalization.CultureInfo.InvariantCulture); return n < 0 ? 0 : n; }
            catch { return 0; }
        }
    }

    static class SubUsage
    {
        static readonly System.Globalization.CultureInfo Inv = System.Globalization.CultureInfo.InvariantCulture;

        // 和面板一致：1 GB = 10^9 字节
        public static string Bytes(double b)
        {
            if (b < 0) b = 0;
            if (b >= 1e12) return (b / 1e12).ToString("0.00", Inv) + " TB";
            if (b >= 1e9) return (b / 1e9).ToString("0.0", Inv) + " GB";
            if (b >= 1e6) return (b / 1e6).ToString("0.0", Inv) + " MB";
            if (b >= 1e3) return (b / 1e3).ToString("0", Inv) + " KB";
            return b.ToString("0", Inv) + " B";
        }

        public static string UsedLine(SubscriptionStatus s)
        {
            if (s.Total > 0) return "已用 " + Bytes(s.Used) + " / 共 " + Bytes(s.Total);
            return "已用 " + Bytes(s.Used);
        }

        public static string LeftHint(SubscriptionStatus s)
        {
            if (s.Total <= 0) return null;
            if (s.Used >= s.Total) return "已用完";
            return "剩 " + Bytes(s.Total - s.Used);
        }

        // 主菜单「订阅」右侧：有总量显示剩余，否则显示已用
        public static string ShortHint(SubscriptionStatus s)
        {
            string left = LeftHint(s);
            return left != null ? left : "已用 " + Bytes(s.Used);
        }

        public static int DaysLeft(SubscriptionStatus s, DateTime now)
        {
            DateTime at = ExpireAt(s);
            return (int)Math.Floor((at.Date - now.Date).TotalDays);
        }

        static DateTime ExpireAt(SubscriptionStatus s)
        {
            return new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(s.Expire).ToLocalTime();
        }

        public static string ExpireLine(SubscriptionStatus s, DateTime now)
        {
            if (s.Expire <= 0) return null;
            string day = ExpireAt(s).ToString("yyyy-MM-dd", Inv);
            int d = DaysLeft(s, now);
            if (d < 0) return day + " 已到期";
            return day + " 到期";
        }

        public static string DaysHint(SubscriptionStatus s, DateTime now)
        {
            if (s.Expire <= 0) return null;
            int d = DaysLeft(s, now);
            if (d < 0) return null;
            if (d == 0) return "今天";
            return "还有 " + d + " 天";
        }

        public static Tone ExpireTone(SubscriptionStatus s, DateTime now)
        {
            if (s.Expire <= 0) return Tone.Dim;
            int d = DaysLeft(s, now);
            if (d < 0) return Tone.Bad;
            if (d <= 3) return Tone.Warn;
            return Tone.Dim;
        }

        // 主菜单提示的颜色：用完或过期红，剩不到 10% 或 3 天内到期黄
        public static Tone HintTone(SubscriptionStatus s, DateTime now)
        {
            if (s.Total > 0 && s.Used >= s.Total) return Tone.Bad;
            Tone t = ExpireTone(s, now);
            if (t == Tone.Bad) return Tone.Bad;
            if (s.Total > 0 && (s.Total - s.Used) * 10 < s.Total) return Tone.Warn;
            return t;
        }

        public static string IntervalText(int sec)
        {
            if (sec % 86400 == 0) return (sec / 86400) + " 天";
            if (sec % 3600 == 0) return (sec / 3600) + " 小时";
            return Math.Max(1, sec / 60) + " 分钟";
        }
    }

    static class SubscriptionMeta
    {
        // subscription.txt 里有一行 http(s) 链接 = 订阅模式（和 common.ps1 的 Test-SubscriptionMode 同口径，只看有没有）
        public static bool HasSubscription()
        {
            try
            {
                if (!File.Exists(Config.SubscriptionFile)) return false;
                foreach (string line in File.ReadAllLines(Config.SubscriptionFile, Encoding.UTF8))
                {
                    string t = line.Trim().TrimStart('\uFEFF');
                    if (t.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || t.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            catch { }
            return false;
        }

        static Dictionary<string, object> Read()
        {
            try
            {
                if (!File.Exists(Config.SubscriptionMetaFile)) return null;
                FileInfo fi = new FileInfo(Config.SubscriptionMetaFile);
                if (fi.Length > 64 * 1024) return null;
                return new JavaScriptSerializer().DeserializeObject(File.ReadAllText(Config.SubscriptionMetaFile, Encoding.UTF8)) as Dictionary<string, object>;
            }
            catch { return null; }
        }

        static string Str(Dictionary<string, object> d, string key)
        {
            object v;
            return d != null && d.TryGetValue(key, out v) && v != null ? v.ToString() : "";
        }

        // 成员页：只认 https、通过 PanelLink 的安全检查
        public static string WebPage()
        {
            return SafeWebPage(Str(Read(), "web_page_url"));
        }

        public static string SafeWebPage(string url)
        {
            if (string.IsNullOrEmpty(url) || url.Length > 512 || !url.StartsWith("https://", StringComparison.Ordinal)) return null;
            string canonical;
            if (!PanelLink.TryGetSafeHttpUrl(url, out canonical)) return null;
            return canonical.StartsWith("https://", StringComparison.Ordinal) ? canonical : null;
        }

        public static string Title()
        {
            string t = Regex.Replace(Str(Read(), "title"), @"[\x00-\x1F\x7F]", "").Trim();
            if (t.Length == 0) return null;
            return t.Length > 40 ? t.Substring(0, 40) : t;
        }

        public static int IntervalSec()
        {
            int n;
            return int.TryParse(Str(Read(), "interval_sec"), out n) && n > 0 ? n : 0;
        }
    }

    // ═══════════════════════════ DNS 覆写状态 ═══════════════════════════
    // 与 scripts\common.ps1 的 Get-DnsOverrideInfoFromText 同一判断：dns: 段去掉注释和空行后
    // 与 config\dns\on.yaml / off.yaml 比较，再看 tun.strict-route 是否配套（on = true，off = false）。
    static class DnsOverride
    {
        public static string ReadState()
        {
            try
            {
                string cfg = File.ReadAllText(Config.ConfigFile, Encoding.UTF8);
                string on = File.ReadAllText(Path.Combine(Config.DnsSchemeDir, "on.yaml"), Encoding.UTF8);
                string off = File.ReadAllText(Path.Combine(Config.DnsSchemeDir, "off.yaml"), Encoding.UTF8);
                return StateFromText(cfg, on, off);
            }
            catch { return null; }
        }

        public static string StateFromText(string config, string onYaml, string offYaml)
        {
            string sig = Signature(Block(config));
            if (sig.Length == 0) return "missing";
            bool strict = StrictRoute(config);
            string on = Signature(Block(onYaml));
            string off = Signature(Block(offYaml));
            if (on.Length > 0 && sig == on && strict) return "on";
            if (off.Length > 0 && sig == off && !strict) return "off";
            return "custom";
        }

        static string[] Lines(string t)
        {
            return (t ?? "").Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
        }

        static bool Indented(string l) { return l.Length > 0 && (l[0] == ' ' || l[0] == '\t'); }

        // 顶层 dns: 段：到下一个顶格的行为止
        static string Block(string text)
        {
            string[] lines = Lines(text);
            StringBuilder sb = new StringBuilder();
            bool inBlock = false;
            foreach (string l in lines)
            {
                if (!inBlock)
                {
                    if (Regex.IsMatch(l, @"^dns:[ \t]*(#.*)?$")) { inBlock = true; sb.Append(l).Append('\n'); }
                    continue;
                }
                if (l.Length == 0 || Indented(l)) { sb.Append(l).Append('\n'); continue; }
                break;
            }
            return sb.ToString();
        }

        // 去掉注释（引号里的 # 不算）、行尾空白和空行
        static string Signature(string block)
        {
            StringBuilder sb = new StringBuilder();
            foreach (string raw in Lines(block))
            {
                string l = StripComment(raw).TrimEnd();
                if (l.Length == 0) continue;
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(l);
            }
            return sb.ToString();
        }

        static string StripComment(string l)
        {
            char q = '\0';
            for (int i = 0; i < l.Length; i++)
            {
                char c = l[i];
                if (q != '\0') { if (c == q) q = '\0'; }
                else if (c == '"' || c == '\'') q = c;
                else if (c == '#' && (i == 0 || char.IsWhiteSpace(l[i - 1]))) return l.Substring(0, i);
            }
            return l;
        }

        // tun 段里的 strict-route；没写按内核默认 false
        static bool StrictRoute(string text)
        {
            bool inTun = false;
            foreach (string l in Lines(text))
            {
                if (Regex.IsMatch(l, @"^tun:[ \t]*(#.*)?$")) { inTun = true; continue; }
                if (inTun && l.Length > 0 && !Indented(l) && l[0] != '#') inTun = false;
                if (!inTun) continue;
                Match m = Regex.Match(l, @"^[ \t]+strict-route:[ \t]*(true|false)\b");
                if (m.Success) return m.Groups[1].Value == "true";
            }
            return false;
        }
    }

    // ═══════════════════════════ 外观 ═══════════════════════════
    // >>> kit-art >>>
    // 「线路图」外观的公用部分：配色、图标、线路条、地区小标。
    // 托盘（tray\MihomoTray.cs）和脚本窗口（scripts\kit-ui.ps1）各带一份，两份必须一字不差（tests\Run-Tests.ps1 会比对）。
    sealed class Palette
    {
        public Color Back, Field, Hover, Text, TextDim, TextDisabled, Separator, Border, Accent, Fill, Muted, Good, Pending, Bad;
        public Color HeadOn, HeadOff, Terminus; // 顶部色块：运行中 / 停止；终点站（出口）
        public Color HeadInk, OnFill;           // 压在 HeadOn、Fill 上面的字和线
        public bool IsDark;

        // 图标的底、线、终点
        public static readonly Color LogoOn = C(0x1F2126), LogoInk = C(0xFFFFFF), LogoDot = C(0xFF7A1A);

        static Color C(int rgb)
        {
            return Color.FromArgb(255, (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
        }

        public static Palette Dark()
        {
            Palette p = new Palette();
            p.IsDark = true;
            p.Back = C(0x1D1E22);         p.Field = C(0x27292E);        p.Hover = C(0x2D2F36);
            p.Text = C(0xF1F2F4);         p.TextDim = C(0xA3A7B1);      p.TextDisabled = C(0x656973);
            p.Separator = C(0x303239);    p.Border = C(0x41444D);
            p.Accent = C(0xFF9A52);       p.Fill = C(0xFF7A1A);         p.Muted = C(0x7A7F8A);
            p.Good = C(0x4CC38A);         p.Pending = C(0xF5B544);      p.Bad = C(0xFF7F75);
            p.HeadOn = C(0x0D0E10);       p.HeadOff = C(0x34363D);      p.Terminus = C(0xFF7A1A);
            p.HeadInk = C(0xFFFFFF);      p.OnFill = C(0x231000);
            return p;
        }

        public static Palette Light()
        {
            Palette p = new Palette();
            p.Back = C(0xFFFFFF);         p.Field = C(0xF3F4F6);        p.Hover = C(0xEEF0F4);
            p.Text = C(0x17181C);         p.TextDim = C(0x5F646E);      p.TextDisabled = C(0xA9ADB6);
            p.Separator = C(0xE6E7EB);    p.Border = C(0xCDD0D7);
            p.Accent = C(0xB8430A);       p.Fill = C(0x1F2126);         p.Muted = C(0x8A8F9A);
            p.Good = C(0x117A57);         p.Pending = C(0xA96400);      p.Bad = C(0xC9372D);
            p.HeadOn = C(0x1F2126);       p.HeadOff = C(0x5F646E);      p.Terminus = C(0xFF7A1A);
            p.HeadInk = C(0xFFFFFF);      p.OnFill = C(0xFFFFFF);
            return p;
        }

        // key：SystemUsesLightTheme（任务栏，托盘菜单用）或 AppsUseLightTheme（窗口用）
        public static Palette ForWindows(string theme, string key)
        {
            string mode = (theme ?? "").ToLowerInvariant();
            if (mode == "light") return Light();
            if (mode == "dark") return Dark();
            return ReadsLight(key) ? Light() : Dark();
        }

        static bool ReadsLight(string key)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object v = k == null ? null : k.GetValue(key);
                    // 任务栏没写过这个值时是深色；窗口没写过时是浅色
                    return v is int ? (int)v == 1 : key == "AppsUseLightTheme";
                }
            }
            catch { return key == "AppsUseLightTheme"; }
        }
    }

    static class KitArt
    {
        // 图标画在 20×20 的格子里，1.5 粗的圆头线。M/L/C/Z 同 SVG（绝对坐标），O = 圆圈，D = 实心圆点。
        // 自己画而不用 Segoe Fluent Icons：Win10 / Win11 / 精简系统上长得都一样
        public static string Path(string name)
        {
            switch (name)
            {
                case "panel":    return "M 5 4 L 15 4 C 16.1 4 17 4.9 17 6 L 17 14 C 17 15.1 16.1 16 15 16 L 5 16 C 3.9 16 3 15.1 3 14 L 3 6 C 3 4.9 3.9 4 5 4 Z M 3 7.8 L 17 7.8 M 7.8 7.8 L 7.8 16";
                case "import":   return "M 10 3 L 10 12 M 6.5 8.6 L 10 12.1 L 13.5 8.6 M 3.4 12.8 L 3.4 14.6 C 3.4 15.9 4.3 16.8 5.6 16.8 L 14.4 16.8 C 15.7 16.8 16.6 15.9 16.6 14.6 L 16.6 12.8";
                case "server":   return "M 5 3.5 L 15 3.5 C 15.9 3.5 16.6 4.2 16.6 5.1 L 16.6 7.6 C 16.6 8.5 15.9 9.2 15 9.2 L 5 9.2 C 4.1 9.2 3.4 8.5 3.4 7.6 L 3.4 5.1 C 3.4 4.2 4.1 3.5 5 3.5 Z M 5 10.8 L 15 10.8 C 15.9 10.8 16.6 11.5 16.6 12.4 L 16.6 14.9 C 16.6 15.8 15.9 16.5 15 16.5 L 5 16.5 C 4.1 16.5 3.4 15.8 3.4 14.9 L 3.4 12.4 C 3.4 11.5 4.1 10.8 5 10.8 Z D 6.6 6.35 0.95 D 6.6 13.65 0.95";
                case "shield":   return "M 10 2.8 L 16 5 L 16 9.8 C 16 13.4 13.6 16 10 17.3 C 6.4 16 4 13.4 4 9.8 L 4 5 Z M 7.3 9.9 L 9.3 11.9 L 12.8 7.9";
                case "cloud":    return "M 5.8 15.6 C 3.8 15.6 2.5 14.2 2.5 12.4 C 2.5 10.7 3.7 9.4 5.3 9.2 C 5.7 6.6 7.7 4.8 10.2 4.8 C 12.7 4.8 14.6 6.5 15 8.8 C 16.6 9 17.6 10.3 17.6 12 C 17.6 14.1 16.2 15.6 14.2 15.6 Z";
                case "bolt":     return "M 11.2 2.8 L 4.9 11.3 L 9.6 11.3 L 8.8 17.2 L 15.1 8.7 L 10.4 8.7 Z";
                case "more":     return "D 4.7 10 1.25 D 10 10 1.25 D 15.3 10 1.25";
                case "restart":  return "M 16 11.2 C 15.4 14.1 13 16.2 10 16.2 C 6.6 16.2 3.8 13.4 3.8 10 C 3.8 6.6 6.6 3.8 10 3.8 C 12.2 3.8 14.1 4.9 15.2 6.6 M 15.6 3.2 L 15.6 6.9 L 11.9 6.9";
                case "update":   return "O 10 10 6.8 M 10 13.3 L 10 6.9 M 7.3 9.5 L 10 6.8 L 12.7 9.5";
                case "report":   return "M 5.6 2.9 L 11.8 2.9 L 15.4 6.5 L 15.4 15.6 C 15.4 16.5 14.8 17.1 13.9 17.1 L 5.6 17.1 C 4.9 17.1 4.4 16.6 4.4 15.9 L 4.4 4.1 C 4.4 3.4 4.9 2.9 5.6 2.9 Z M 7.4 9.6 L 12.4 9.6 M 7.4 12.8 L 11 12.8";
                case "quit":     return "M 10 2.9 L 10 9.4 M 6.3 5.1 C 4.7 6.3 3.6 8.2 3.6 10.4 C 3.6 13.9 6.5 16.7 10 16.7 C 13.5 16.7 16.4 13.9 16.4 10.4 C 16.4 8.2 15.3 6.3 13.7 5.1";
                case "check":    return "M 4.4 10.6 L 8.3 14.3 L 15.6 6.2";
                case "chevron":  return "M 8 5.8 L 12.2 10 L 8 14.2";
                case "down":     return "M 5.8 8 L 10 12.2 L 14.2 8";
                case "external": return "M 8.2 4.4 L 5.4 4.4 C 4.2 4.4 3.4 5.2 3.4 6.4 L 3.4 14.6 C 3.4 15.8 4.2 16.6 5.4 16.6 L 13.6 16.6 C 14.8 16.6 15.6 15.8 15.6 14.6 L 15.6 11.8 M 11.4 3.4 L 16.6 3.4 L 16.6 8.6 M 16.2 3.8 L 9.6 10.4";
                case "clock":    return "O 10 10 6.8 M 10 6.2 L 10 10.2 L 12.8 11.8";
                case "calendar": return "M 5 4.4 L 15 4.4 C 16 4.4 16.6 5 16.6 6 L 16.6 15 C 16.6 16 16 16.6 15 16.6 L 5 16.6 C 4 16.6 3.4 16 3.4 15 L 3.4 6 C 3.4 5 4 4.4 5 4.4 Z M 3.4 8.2 L 16.6 8.2 M 7 2.8 L 7 5.6 M 13 2.8 L 13 5.6";
                case "gauge":    return "M 4.6 14.8 C 3.5 13.5 2.9 11.9 2.9 10.4 C 2.9 6.4 6.1 3.4 10 3.4 C 13.9 3.4 17.1 6.4 17.1 10.4 C 17.1 11.9 16.5 13.5 15.4 14.8 M 10 11 L 13.2 7.4 D 10 11.2 1.3";
                case "info":     return "O 10 10 6.8 M 10 9.4 L 10 13.4 D 10 6.8 0.95";
                case "plus":     return "M 10 4 L 10 16 M 4 10 L 16 10";
                case "trash":    return "M 3.8 5.6 L 16.2 5.6 M 7.6 5.4 L 7.6 3.4 L 12.4 3.4 L 12.4 5.4 M 5.2 5.8 L 6 15.6 C 6.1 16.3 6.6 16.8 7.3 16.8 L 12.7 16.8 C 13.4 16.8 13.9 16.3 14 15.6 L 14.8 5.8";
                case "paste":    return "M 7.4 4.2 L 5.6 4.2 C 4.7 4.2 4.2 4.7 4.2 5.6 L 4.2 15.6 C 4.2 16.5 4.7 17 5.6 17 L 14.4 17 C 15.3 17 15.8 16.5 15.8 15.6 L 15.8 5.6 C 15.8 4.7 15.3 4.2 14.4 4.2 L 12.6 4.2 M 7.6 2.8 L 12.4 2.8 L 12.4 5.8 L 7.6 5.8 Z";
                default:         return "";
            }
        }

        public static void Glyph(Graphics g, string name, RectangleF box, Color c)
        {
            string d = Path(name);
            if (d.Length == 0) return;
            float side = Math.Min(box.Width, box.Height), k = side / 20f;
            float ox = box.Left + (box.Width - side) / 2f, oy = box.Top + (box.Height - side) / 2f;
            string[] t = d.Split(' ');
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath path = new GraphicsPath())
            using (SolidBrush dot = new SolidBrush(c))
            using (Pen pen = new Pen(c, Math.Max(1.2f, 1.5f * k)))
            {
                pen.StartCap = pen.EndCap = LineCap.Round;
                pen.LineJoin = LineJoin.Round;
                PointF cur = PointF.Empty;
                for (int i = 0; i < t.Length; )
                {
                    string op = t[i++];
                    if (op == "Z") { path.CloseFigure(); continue; }
                    int n = op == "C" ? 6 : op == "O" || op == "D" ? 3 : 2;
                    float[] v = new float[n];
                    for (int j = 0; j < n; j++) v[j] = float.Parse(t[i++], System.Globalization.CultureInfo.InvariantCulture) * k;
                    if (op == "O" || op == "D")
                    {
                        RectangleF e = new RectangleF(ox + v[0] - v[2], oy + v[1] - v[2], v[2] * 2, v[2] * 2);
                        if (op == "D") g.FillEllipse(dot, e); else g.DrawEllipse(pen, e);
                        continue;
                    }
                    PointF p = new PointF(ox + v[n - 2], oy + v[n - 1]);
                    if (op == "M") path.StartFigure();
                    else if (op == "L") path.AddLine(cur, p);
                    else path.AddBezier(cur, new PointF(ox + v[0], oy + v[1]), new PointF(ox + v[2], oy + v[3]), p);
                    cur = p;
                }
                g.DrawPath(pen, path);
            }
            g.SmoothingMode = old;
        }

        // 应用图标的矢量版：和 assets\icon\app.svg 同一组坐标（512 网格）
        public static void Logo(Graphics g, RectangleF b, bool on)
        {
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float k = b.Width / 512f;
            using (GraphicsPath tile = Round(new RectangleF(b.Left + 8 * k, b.Top + 8 * k, 496 * k, 496 * k), 112 * k))
            using (SolidBrush bg = new SolidBrush(on ? Palette.LogoOn : Color.FromArgb(255, 0x6F, 0x74, 0x7E)))
                g.FillPath(bg, tile);
            using (GraphicsPath m = new GraphicsPath())
            using (Pen pen = new Pen(on ? Palette.LogoInk : Color.White, 60 * k))
            {
                pen.StartCap = pen.EndCap = LineCap.Round;
                pen.LineJoin = LineJoin.Round;
                float x = b.Left, y = b.Top;
                m.AddLine(x + 114 * k, y + 372 * k, x + 114 * k, y + 226 * k);
                m.AddArc(x + 114 * k, y + 155 * k, 142 * k, 142 * k, 180, 180);
                m.AddLine(x + 256 * k, y + 226 * k, x + 256 * k, y + 372 * k);
                m.StartFigure();
                m.AddArc(x + 256 * k, y + 155 * k, 142 * k, 142 * k, 180, 180);
                m.AddLine(x + 398 * k, y + 226 * k, x + 398 * k, y + (on ? 366 : 262) * k);
                g.DrawPath(pen, m);
                float r = 52 * k;
                using (SolidBrush t = new SolidBrush(on ? Palette.LogoDot : Color.White))
                    g.FillEllipse(t, x + 398 * k - r, y + 372 * k - r, r * 2, r * 2);
            }
            g.SmoothingMode = old;
        }

        // 线路条：从左到右一条线，每站一个点，站名在线下面；最后一站是出口（实心）。
        // live = false 时画成虚线、终点空心，表示没有接通。
        public static void Route(Graphics g, Rectangle box, string[] stops, Font font, Color line, Color text, Color textStrong,
                                 Color back, Color terminus, bool live, float scale)
        {
            int n = stops.Length;
            if (n < 2) return;
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float r = 4f * scale, rEnd = 5.5f * scale, y = box.Top + rEnd + 1f;
            float x0 = box.Left + r, x1 = box.Right - rEnd;
            using (Pen pen = new Pen(line, 2.5f * scale))
            {
                if (!live) pen.DashPattern = new float[] { 1.6f, 1.6f };
                g.DrawLine(pen, x0, y, x1, y);
            }
            const TextFormatFlags tf = TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix |
                                       TextFormatFlags.Top | TextFormatFlags.EndEllipsis;
            float step = (x1 - x0) / (n - 1);
            int ly = (int)Math.Round(y + rEnd + 4f * scale), lh = box.Bottom - ly;
            for (int i = 0; i < n; i++)
            {
                float x = x0 + step * i;
                bool end = i == n - 1;
                float rr = end ? rEnd : r;
                using (SolidBrush halo = new SolidBrush(back)) g.FillEllipse(halo, x - rr - 2f * scale, y - rr - 2f * scale, (rr + 2f * scale) * 2, (rr + 2f * scale) * 2);
                RectangleF e = new RectangleF(x - rr, y - rr, rr * 2, rr * 2);
                if (end && live) using (SolidBrush b = new SolidBrush(terminus)) g.FillEllipse(b, e);
                else
                {
                    e.Inflate(-1f * scale, -1f * scale);
                    using (Pen ring = new Pen(line, 2f * scale)) g.DrawEllipse(ring, e);
                }
                int w = (int)(i == 0 || end ? step * 0.62f : step * 0.94f);
                if (n == 2) w = (int)(step * 0.5f);
                Rectangle lr = i == 0 ? new Rectangle(box.Left, ly, w, lh)
                             : end ? new Rectangle(box.Right - w, ly, w, lh)
                             : new Rectangle((int)x - w / 2, ly, w, lh);
                TextRenderer.DrawText(g, stops[i], font, lr, end ? textStrong : text,
                    tf | (i == 0 ? TextFormatFlags.Left : end ? TextFormatFlags.Right : TextFormatFlags.HorizontalCenter));
            }
            g.SmoothingMode = old;
        }

        // 节点名开头的国旗 emoji：Windows 的字体没有国旗，会显示成两个小字母。拆出来画成地区小标
        public static string SplitRegion(string name, out string code)
        {
            code = null;
            if (string.IsNullOrEmpty(name) || name.Length < 4) return name;
            char[] c = new char[2];
            for (int i = 0; i < 2; i++)
            {
                if (!char.IsSurrogatePair(name, i * 2)) return name;
                int cp = char.ConvertToUtf32(name, i * 2) - 0x1F1E6;
                if (cp < 0 || cp > 25) return name;
                c[i] = (char)('A' + cp);
            }
            string rest = name.Substring(4).Trim();
            if (rest.Length == 0) return name;
            code = new string(c);
            return rest;
        }

        public static void Chip(Graphics g, string code, Rectangle r, Font font, Color fill, Color text)
        {
            FillRound(g, r, r.Height * 0.28f, fill);
            TextRenderer.DrawText(g, code, font, r, text, TextFormatFlags.SingleLine | TextFormatFlags.NoPadding |
                TextFormatFlags.NoPrefix | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }

        public static void Switch(Graphics g, RectangleF r, bool on, Color track, Color knob, Color outline)
        {
            FillRound(g, r, r.Height / 2f, track);
            if (outline.A > 0)
                using (GraphicsPath p = Round(RectangleF.Inflate(r, -0.75f, -0.75f), r.Height / 2f - 0.75f))
                using (Pen pen = new Pen(outline, 1.5f)) Smooth(g, delegate { g.DrawPath(pen, p); });
            float m = r.Height * 0.2f, d = r.Height - m * 2;
            using (SolidBrush b = new SolidBrush(knob))
                Smooth(g, delegate { g.FillEllipse(b, on ? r.Right - m - d : r.Left + m, r.Top + m, d, d); });
        }

        static void Smooth(Graphics g, Action draw)
        {
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            draw();
            g.SmoothingMode = old;
        }

        public static GraphicsPath Round(RectangleF r, float radius)
        {
            float d = Math.Max(1f, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            GraphicsPath path = new GraphicsPath();
            path.AddArc(r.Left, r.Top, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        public static void FillRound(Graphics g, RectangleF r, float radius, Color c)
        {
            if (r.Width <= 0 || r.Height <= 0) return;
            using (GraphicsPath path = Round(r, radius))
            using (SolidBrush b = new SolidBrush(c))
                Smooth(g, delegate { g.FillPath(b, path); });
        }

        // TextRenderer 不支持半透明字，按底色先混好
        public static Color Mix(Color over, Color back, float a)
        {
            return Color.FromArgb(255, (int)(over.R * a + back.R * (1 - a)), (int)(over.G * a + back.G * (1 - a)), (int)(over.B * a + back.B * (1 - a)));
        }
    }
    // <<< kit-art <<<

    enum RowKind { Header, Item, Separator, Label, Segments, Tiles }
    enum Tone { Dim, Good, Warn, Bad }
    enum Toggle { None, Off, On }

    sealed class Row
    {
        public RowKind Kind;
        public string Glyph;     // KitArt.Path 里的图标名；空 = 不画
        public string Text;
        public string Code;      // 文字前的地区小标（HK / US…）
        public string Hint;      // 右侧弱化说明
        public string HintCode;  // 说明前的地区小标
        public string Value;     // 最右侧的数值（延迟），颜色跟 Tone
        public Tone Tone;        // Value 的颜色；没有 Value 时是 Hint 的颜色
        public bool Enabled = true;
        public bool Selected;    // 分段里选中的那一段；节点列表里当前的节点
        public bool KeepOpen;    // 点了不收菜单（开关、分段、测速：结果就在菜单里看）
        public Toggle Toggle;    // 右侧画开关
        public float Meter = -1; // 0..1：文字下面画一条用量
        public Action Click;
        public Func<List<Row>> Submenu; // 有子菜单时点击（或悬停）展开，右侧画 ›
        public string Key;       // 调用方自用（分组行 = 分组名）
        public List<Row> Parts;  // Segments / Tiles 里并排的几格
        // 仅 Header：小字状态、线路条、是否接通、是否正在处理
        public string[] Stops;
        public bool Live, Pending;

        public static Row Cmd(string glyph, string text, string hint, Action click)
        {
            Row r = new Row();
            r.Kind = RowKind.Item; r.Glyph = glyph; r.Text = text; r.Hint = hint; r.Click = click;
            return r;
        }

        public static Row Separator() { Row r = new Row(); r.Kind = RowKind.Separator; return r; }
        public static Row Header() { Row r = new Row(); r.Kind = RowKind.Header; r.Text = ""; r.KeepOpen = true; return r; }
        public static Row Label(string text) { Row r = new Row(); r.Kind = RowKind.Label; r.Text = text; return r; }
        public static Row Group(RowKind kind, params Row[] parts)
        {
            Row r = new Row();
            r.Kind = kind; r.Parts = new List<Row>(parts);
            return r;
        }
    }

    // ═══════════════════════════ 自绘弹出菜单 ═══════════════════════════
    // 不用 ContextMenuStrip：.NET Framework 的 ToolStrip 在高 DPI 下各项度量的缩放规则不透明、难以精确控制。
    // 这里所有尺寸 = 96dpi 基准值 × (目标显示器 DPI / 96)，像素级可控。
    // 子菜单是另一个 PopupMenu（节点列表可能很长：超出屏幕高度时滚轮滚动）。
    sealed class PopupMenu : Form
    {
        const int WM_DPICHANGED = 0x02E0;

        // 96dpi 基准尺寸
        const float RootW = 316f, ChildMinW = 216f, ChildMaxW = 380f, Pad = 6f;
        const float HeaderH = 108f, RowH = 32f, MeterRowH = 44f, SegH = 46f, TileH = 66f, SepH = 9f, LabelH = 30f;
        const float Inset = 10f, GlyphW = 18f, TextX = 38f, ChevronW = 16f, Gap = 14f, ChipW = 24f, Radius = 6f;
        const float TextPt = 9f, SmallPt = 8f, TitlePt = 13.5f, ChipPt = 6.75f;

        const TextFormatFlags TF = TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix |
                                   TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis;

        // 中文为主，直接用 YaHei UI（其西文字形即 Segoe UI），避免字体链接造成的基线跳动
        static readonly string TextFontName = FontProbe.First("Microsoft YaHei UI", "Segoe UI") ?? "Segoe UI";

        readonly PopupMenu parent;
        PopupMenu child;
        int childOf = -1, childPart = -1;   // 当前子菜单属于哪一行、哪一格
        Func<List<Row>> childSource;
        readonly System.Windows.Forms.Timer hoverTimer = new System.Windows.Forms.Timer();

        List<Row> rows = new List<Row>();
        Rectangle[] rects = new Rectangle[0];
        Palette pal = Palette.Dark();
        float scale = 1f;
        int dpiNow = 96;
        Font textFont, boldFont, smallFont, smallBold, titleFont, chipFont;
        int hot = -1, hotPart = -1;
        int scrollY, contentH;
        Point anchor;
        bool pressed, dwmRounded;
        DateTime hiddenAt = DateTime.MinValue;

        public PopupMenu() : this(null) { }

        PopupMenu(PopupMenu parentMenu)
        {
            parent = parentMenu;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            TopMost = true;
            KeyPreview = true;
            Text = "mihomo";
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            hoverTimer.Interval = 280;
            hoverTimer.Tick += delegate
            {
                hoverTimer.Stop();
                Row r = Target(hot, hotPart);
                if (Visible && r != null && r.Submenu != null && !IsChildOpen(hot, hotPart)) OpenChild(hot, hotPart);
            };
            Relayout(96);
        }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x00000080 /* WS_EX_TOOLWINDOW：不进 Alt+Tab */ | 0x00000008 /* WS_EX_TOPMOST */;
                cp.ClassStyle |= 0x00020000; /* CS_DROPSHADOW */
                return cp;
            }
        }

        public bool HasOpenChild { get { return child != null && child.Visible; } }

        // 菜单开着时换内容：按原来的锚点重新摆放（启停之后分组行会出现 / 消失）
        public void SetRows(List<Row> list)
        {
            rows = list;
            hot = hotPart = -1;
            if (Visible) { CloseChild(); Bounds = Place(); Invalidate(); }
            else Relayout(dpiNow);
        }

        public void Repaint()
        {
            if (!Actionable(hot, hotPart)) hot = hotPart = -1;
            if (Visible) Invalidate();
        }

        // 子菜单开着时按最新数据重建（例如测速结束、切换节点后）
        public void RefreshChild()
        {
            if (child == null || !child.Visible || childSource == null) return;
            child.rows = childSource();
            child.Relayout(child.dpiNow);
            child.ScrollTo(child.scrollY);
            child.Invalidate();
        }

        // ── 弹出 / 收起 ──────────────────────────────
        public void ShowAt(Point at)
        {
            if (Visible) { CloseMenu(); return; }
            if ((DateTime.UtcNow - hiddenAt).TotalMilliseconds < 250) return; // 菜单开着时再点图标 = 关闭，不立即重开

            pal = Palette.ForWindows(Config.Theme, "SystemUsesLightTheme");
            dpiNow = Dpi.At(at);
            anchor = at;
            ShowBounds(Place());
        }

        // 方向自适应：优先在光标右上方展开，越界则翻转，并夹在工作区（避开任务栏）内
        Rectangle Place()
        {
            Size size = Relayout(dpiNow);
            Rectangle wa = Screen.FromPoint(anchor).WorkingArea;
            size = FitHeight(size, wa);
            int x = anchor.X;
            if (x + size.Width > wa.Right) x = anchor.X - size.Width;
            x = Math.Max(wa.Left, Math.Min(x, wa.Right - size.Width));
            int y = anchor.Y - size.Height;
            if (y < wa.Top) y = anchor.Y;
            y = Math.Max(wa.Top, Math.Min(y, wa.Bottom - size.Height));
            return new Rectangle(x, y, size.Width, size.Height);
        }

        // 子菜单：贴着父菜单那一行的右边（放不下就左边），顶部和那一行对齐
        void ShowBeside(Rectangle rowScreen, Rectangle menuScreen, Palette p, int dpi)
        {
            pal = p;
            dpiNow = dpi;
            Size size = Relayout(dpi);
            Rectangle wa = Screen.FromPoint(rowScreen.Location).WorkingArea;
            size = FitHeight(size, wa);
            int x = menuScreen.Right + S(3);
            if (x + size.Width > wa.Right) x = menuScreen.Left - size.Width - S(3);
            x = Math.Max(wa.Left, Math.Min(x, wa.Right - size.Width));
            int y = rowScreen.Top - S(Pad);
            y = Math.Max(wa.Top, Math.Min(y, wa.Bottom - size.Height));
            ShowBounds(new Rectangle(x, y, size.Width, size.Height));
        }

        Size FitHeight(Size size, Rectangle wa)
        {
            scrollY = 0;
            int maxH = wa.Height - S(16);
            if (size.Height > maxH) size.Height = maxH;
            return size;
        }

        void ShowBounds(Rectangle b)
        {
            hot = hotPart = -1;
            pressed = false;
            Bounds = b;
            ApplyDwm();
            Show();
            Activate();
            Native.SetForegroundWindow(Handle); // 拿到前台，才能在点击别处时收到 Deactivate
        }

        public void CloseMenu()
        {
            CloseChild();
            hoverTimer.Stop();
            if (!Visible) return;
            Hide();
            hiddenAt = DateTime.UtcNow;
            hot = hotPart = -1;
            pressed = false;
        }

        bool IsChildOpen(int i, int part) { return childOf >= 0 && childOf == i && childPart == part; }

        void OpenChild(int i, int part)
        {
            Row owner = Target(i, part);
            if (owner == null || owner.Submenu == null || !Actionable(i, part)) return;
            CloseChild();
            if (child == null) child = new PopupMenu(this);
            childSource = owner.Submenu;
            childOf = i;
            childPart = part;
            child.rows = owner.Submenu();
            Rectangle r = part >= 0 ? PartRect(i, part) : rects[i];
            r.Offset(0, -scrollY);
            child.ShowBeside(RectangleToScreen(r), Bounds, pal, dpiNow);
            Invalidate();
        }

        void CloseChild()
        {
            if (child != null && child.Visible) child.CloseMenu();
            childOf = childPart = -1;
            childSource = null;
        }

        protected override void OnDeactivate(EventArgs e)
        {
            base.OnDeactivate(e);
            if (child != null && child.Visible) return; // 焦点进了自己的子菜单
            CloseMenu();
            if (parent != null)
            {
                // 子菜单失焦：焦点回到父菜单就只关自己，点到别处就一起关
                PopupMenu p = parent;
                p.BeginInvoke((Action)delegate
                {
                    Form active = Form.ActiveForm;
                    bool inChain = active == p || (p.child != null && p.child.Visible && active == p.child);
                    if (!inChain) p.CloseMenu(); else p.Invalidate();
                });
            }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; CloseMenu(); return; } // Alt+F4 只收起
            base.OnFormClosing(e);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_DPICHANGED) { m.Result = IntPtr.Zero; return; } // 尺寸由 ShowAt 按目标屏 DPI 自算
            base.WndProc(ref m);
        }

        void ApplyDwm()
        {
            try
            {
                int pref = 2; // DWMWA_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND（Win11）
                dwmRounded = Native.DwmSetWindowAttribute(Handle, 33, ref pref, 4) == 0;
                int border = pal.Border.R | (pal.Border.G << 8) | (pal.Border.B << 16); // DWMWA_BORDER_COLOR
                Native.DwmSetWindowAttribute(Handle, 34, ref border, 4);
            }
            catch { dwmRounded = false; }
        }

        // ── 布局 ──────────────────────────────
        int S(float v) { return (int)Math.Round(v * scale); }

        Font MakeFont(float pt, FontStyle style) { return new Font(TextFontName, pt * dpiNow / 72f, style, GraphicsUnit.Pixel); }

        void DisposeFonts()
        {
            foreach (Font f in new Font[] { textFont, boldFont, smallFont, smallBold, titleFont, chipFont }) if (f != null) f.Dispose();
        }

        Size Relayout(int dpi)
        {
            scale = dpi / 96f;
            dpiNow = dpi;
            DisposeFonts();
            textFont = MakeFont(TextPt, FontStyle.Regular);
            boldFont = MakeFont(TextPt, FontStyle.Bold);
            smallFont = MakeFont(SmallPt, FontStyle.Regular);
            smallBold = MakeFont(SmallPt, FontStyle.Bold);
            titleFont = MakeFont(TitlePt, FontStyle.Bold);
            chipFont = MakeFont(ChipPt, FontStyle.Bold);

            int width = S(RootW);
            if (parent != null)
            {
                int inner = S(ChildMinW);
                foreach (Row r in rows) if (r.Kind != RowKind.Separator) inner = Math.Max(inner, RowWidth(r));
                width = Math.Min(inner, S(ChildMaxW)) + S(Pad) * 2;
            }

            int pad = S(Pad), y = rows.Count > 0 && rows[0].Kind == RowKind.Header ? 0 : pad;
            rects = new Rectangle[rows.Count];
            for (int i = 0; i < rows.Count; i++)
            {
                RowKind k = rows[i].Kind;
                int h = S(k == RowKind.Separator ? SepH : k == RowKind.Label ? LabelH : k == RowKind.Header ? HeaderH :
                          k == RowKind.Segments ? SegH : k == RowKind.Tiles ? TileH : rows[i].Meter >= 0 ? MeterRowH : RowH);
                rects[i] = k == RowKind.Header ? new Rectangle(0, y, width, h) : new Rectangle(pad, y, width - pad * 2, h);
                y += h;
                if (k == RowKind.Header) y += S(4);
            }
            contentH = y + pad;
            return new Size(width, contentH);
        }

        int RowWidth(Row r)
        {
            int w = S(r.Glyph != null ? TextX : Inset + 2) + Measure(r.Text, boldFont) + S(Inset);
            if (r.Code != null) w += S(ChipW + 6);
            if (!string.IsNullOrEmpty(r.Hint)) w += S(Gap) + Measure(r.Hint, textFont) + (r.HintCode != null ? S(ChipW + 6) : 0);
            if (!string.IsNullOrEmpty(r.Value)) w += S(Gap) + Measure(r.Value, textFont);
            if (r.Submenu != null) w += S(ChevronW);
            return w;
        }

        int Measure(string s, Font f)
        {
            if (string.IsNullOrEmpty(s)) return 0;
            return TextRenderer.MeasureText(s, f, new Size(int.MaxValue, int.MaxValue),
                TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix).Width;
        }

        // 分段 / 方格里第 p 格的位置（未减滚动）
        Rectangle PartRect(int i, int p)
        {
            Rectangle rc = rects[i];
            int n = rows[i].Parts.Count;
            if (rows[i].Kind == RowKind.Segments)
            {
                Rectangle track = SegTrack(rc);
                int a = track.Left + track.Width * p / n, b = track.Left + track.Width * (p + 1) / n;
                return Rectangle.FromLTRB(a, track.Top, b, track.Bottom);
            }
            int l = rc.Left + rc.Width * p / n, r = rc.Left + rc.Width * (p + 1) / n;
            return Rectangle.FromLTRB(l, rc.Top + S(2), r, rc.Bottom);
        }

        Rectangle SegTrack(Rectangle rc) { return Rectangle.FromLTRB(rc.Left + S(4), rc.Top + S(8), rc.Right - S(4), rc.Bottom - S(6)); }

        Rectangle HeaderSwitch(Rectangle rc) { return new Rectangle(rc.Right - S(16) - S(42), rc.Top + S(23), S(42), S(23)); }

        // 「节点 …… 测速」这种小标题行，右侧能点的那一截
        Rectangle LabelAction(int i)
        {
            Rectangle rc = rects[i];
            int w = Measure(rows[i].Hint, smallFont) + S(14 + 5 + 16);
            return new Rectangle(rc.Right - w, rc.Top + S(4), w, rc.Height - S(6));
        }

        Color ToneColor(Tone t, Color dim)
        {
            switch (t)
            {
                case Tone.Good: return pal.Good;
                case Tone.Warn: return pal.Pending;
                case Tone.Bad:  return pal.Bad;
                default:        return dim;
            }
        }

        // ── 绘制 ──────────────────────────────
        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(pal.Back);

            for (int i = 0; i < rows.Count && i < rects.Length; i++)
            {
                Rectangle rc = rects[i];
                rc.Offset(0, -scrollY);
                if (rc.Bottom < 0 || rc.Top > Height) continue;
                switch (rows[i].Kind)
                {
                    case RowKind.Separator:
                        using (SolidBrush b = new SolidBrush(pal.Separator))
                            g.FillRectangle(b, rc.Left + S(Inset), rc.Top + rc.Height / 2, rc.Width - S(Inset) * 2, Math.Max(1, S(1)));
                        break;
                    case RowKind.Header:   PaintHeader(g, rows[i], rc, i == hot); break;
                    case RowKind.Label:    PaintLabel(g, i, rc); break;
                    case RowKind.Segments: PaintSegments(g, i); break;
                    case RowKind.Tiles:    PaintTiles(g, i); break;
                    default:               PaintItem(g, i, rc); break;
                }
            }

            if (contentH > Height) DrawScrollBar(g);

            if (!dwmRounded) // Win10 等无 DWM 圆角/边框时自己描 1px 边
                using (Pen p = new Pen(pal.Border))
                    g.DrawRectangle(p, 0, 0, Width - 1, Height - 1);
        }

        // 顶部色块：小字状态、出口名、开关，下面是「本机 → 分组 → 出口」的线路条
        void PaintHeader(Graphics g, Row r, Rectangle rc, bool isHot)
        {
            Color back = r.Live ? pal.HeadOn : pal.HeadOff;
            using (SolidBrush b = new SolidBrush(back)) g.FillRectangle(b, rc);
            Color ink = r.Live ? pal.HeadInk : Color.White;
            Color soft = KitArt.Mix(ink, back, 0.80f), line = KitArt.Mix(ink, back, r.Live ? 0.92f : 0.55f);
            int x = rc.Left + S(16), right = rc.Right - S(16);

            if (r.Toggle != Toggle.None)
            {
                Rectangle sw = HeaderSwitch(rc);
                bool on = r.Toggle == Toggle.On;
                if (isHot && r.Enabled) KitArt.FillRound(g, Rectangle.Inflate(sw, S(4), S(4)), S(16), KitArt.Mix(ink, back, 0.20f));
                Color track = on ? (r.Enabled ? ink : soft) : KitArt.Mix(ink, back, 0.16f);
                KitArt.Switch(g, sw, on, track, on ? back : soft, on ? Color.Empty : KitArt.Mix(ink, back, 0.55f));
                right = sw.Left - S(12);
            }

            int sx = x;
            if (r.Pending)
            {
                KitArt.FillRound(g, new RectangleF(x, rc.Top + S(17), S(8), S(8)), S(4), pal.Terminus);
                sx += S(14);
            }
            TextRenderer.DrawText(g, r.Hint ?? "", smallFont, Rectangle.FromLTRB(sx, rc.Top + S(12), right, rc.Top + S(30)), soft, TF | TextFormatFlags.Left);
            int tx = x;
            Rectangle tr = Rectangle.FromLTRB(x, rc.Top + S(31), right, rc.Top + S(57));
            if (r.Code != null)
            {
                KitArt.Chip(g, r.Code, new Rectangle(x, tr.Top + (tr.Height - S(18)) / 2 + S(1), S(28), S(18)), smallBold, KitArt.Mix(ink, back, 0.22f), ink);
                tx += S(36);
            }
            TextRenderer.DrawText(g, r.Text, titleFont, Rectangle.FromLTRB(tx, tr.Top, right, tr.Bottom), ink, TF | TextFormatFlags.Left);

            if (r.Stops != null)
                KitArt.Route(g, Rectangle.FromLTRB(x, rc.Top + S(69), rc.Right - S(16), rc.Bottom - S(4)), r.Stops, smallFont,
                             line, soft, ink, back, pal.Terminus, r.Live, scale);
        }

        void PaintLabel(Graphics g, int i, Rectangle rc)
        {
            Row r = rows[i];
            int right = rc.Right - S(Inset);
            if (r.Click != null)
            {
                Rectangle a = LabelAction(i);
                a.Offset(0, -scrollY);
                if (i == hot && r.Enabled) KitArt.FillRound(g, a, S(Radius), pal.Hover);
                Color c = r.Enabled ? pal.Accent : pal.TextDisabled;
                KitArt.Glyph(g, r.Glyph, new RectangleF(a.Left + S(8), a.Top, S(14), a.Height), c);
                TextRenderer.DrawText(g, r.Hint, smallFont, Rectangle.FromLTRB(a.Left + S(8 + 14 + 5), a.Top, a.Right, a.Bottom), c, TF | TextFormatFlags.Left);
                right = a.Left - S(6);
            }
            TextRenderer.DrawText(g, r.Text, smallBold, Rectangle.FromLTRB(rc.Left + S(Inset), rc.Top + S(4), right, rc.Bottom - S(2)), pal.TextDim, TF | TextFormatFlags.Left);
        }

        void PaintSegments(Graphics g, int i)
        {
            Rectangle track = SegTrack(rects[i]);
            track.Offset(0, -scrollY);
            KitArt.FillRound(g, track, S(8), pal.IsDark ? Color.FromArgb(255, 0x14, 0x15, 0x18) : pal.Hover);
            for (int p = 0; p < rows[i].Parts.Count; p++)
            {
                Row r = rows[i].Parts[p];
                Rectangle pr = PartRect(i, p);
                pr.Offset(0, -scrollY);
                Rectangle plate = Rectangle.Inflate(pr, -S(3), -S(3));
                bool isHot = i == hot && p == hotPart;
                if (r.Selected)
                {
                    if (!pal.IsDark) KitArt.FillRound(g, new Rectangle(plate.Left, plate.Top + 1, plate.Width, plate.Height), S(6), pal.Border);
                    KitArt.FillRound(g, plate, S(6), pal.IsDark ? Color.FromArgb(255, 0x3A, 0x3D, 0x46) : Color.White);
                }
                else if (isHot && r.Enabled) KitArt.FillRound(g, plate, S(6), pal.IsDark ? pal.Hover : pal.Separator);
                TextRenderer.DrawText(g, r.Text, r.Selected ? boldFont : textFont, plate,
                    r.Selected ? pal.Text : r.Enabled ? pal.TextDim : pal.TextDisabled, TF | TextFormatFlags.HorizontalCenter);
            }
        }

        void PaintTiles(Graphics g, int i)
        {
            for (int p = 0; p < rows[i].Parts.Count; p++)
            {
                Row r = rows[i].Parts[p];
                Rectangle pr = PartRect(i, p);
                pr.Offset(0, -scrollY);
                Rectangle plate = Rectangle.Inflate(pr, -S(2), -S(2));
                if (((i == hot && p == hotPart) || IsChildOpen(i, p)) && r.Enabled) KitArt.FillRound(g, plate, S(8), pal.Hover);
                KitArt.Glyph(g, r.Glyph, new RectangleF(plate.Left, plate.Top + S(9), plate.Width, S(20)), r.Enabled ? pal.Accent : pal.TextDisabled);
                TextRenderer.DrawText(g, r.Text, smallFont, Rectangle.FromLTRB(plate.Left, plate.Top + S(33), plate.Right, plate.Bottom - S(6)),
                    r.Enabled ? pal.Text : pal.TextDisabled, TF | TextFormatFlags.HorizontalCenter);
            }
        }

        void PaintItem(Graphics g, int i, Rectangle rc)
        {
            Row r = rows[i];
            Color fg = r.Enabled ? pal.Text : pal.TextDisabled;
            Color dim = r.Enabled ? pal.TextDim : pal.TextDisabled;
            if ((i == hot || IsChildOpen(i, -1)) && Actionable(i, -1)) KitArt.FillRound(g, rc, S(Radius), pal.Hover);

            int x = rc.Left + S(Inset), right = rc.Right - S(Inset);
            Rectangle line = r.Meter >= 0 ? new Rectangle(rc.Left, rc.Top + S(3), rc.Width, rc.Height - S(14)) : rc;
            if (r.Glyph != null)
            {
                if (r.Glyph.Length > 0) KitArt.Glyph(g, r.Glyph, new RectangleF(x, line.Top, S(GlyphW), line.Height), r.Selected ? pal.Accent : dim);
                x = rc.Left + S(TextX);
            }
            int meterL = x;

            if (r.Toggle != Toggle.None)
            {
                Rectangle sw = new Rectangle(right - S(32), line.Top + (line.Height - S(18)) / 2, S(32), S(18));
                bool on = r.Toggle == Toggle.On;
                Color edge = r.Enabled ? pal.Muted : pal.TextDisabled, fill = r.Enabled ? pal.Fill : KitArt.Mix(pal.Fill, pal.Back, 0.35f);
                KitArt.Switch(g, sw, on, on ? fill : pal.Back, on ? pal.OnFill : edge, on ? Color.Empty : edge);
                right = sw.Left - S(Gap);
            }
            if (r.Submenu != null)
            {
                KitArt.Glyph(g, "chevron", new RectangleF(right - S(ChevronW) + S(3), line.Top, S(ChevronW), line.Height), dim);
                right -= S(ChevronW);
            }
            if (!string.IsNullOrEmpty(r.Value))
            {
                int vw = Measure(r.Value, textFont);
                TextRenderer.DrawText(g, r.Value, textFont, Rectangle.FromLTRB(right - vw - S(2), line.Top, right, line.Bottom), r.Enabled ? ToneColor(r.Tone, dim) : dim, TF | TextFormatFlags.Right);
                right -= vw + S(string.IsNullOrEmpty(r.Hint) ? Gap : 10);
            }

            if (r.Code != null)
            {
                KitArt.Chip(g, r.Code, new Rectangle(x, line.Top + (line.Height - S(16)) / 2, S(ChipW), S(16)), chipFont, ChipBack(i == hot), dim);
                x += S(ChipW + 7);
            }
            Font tf = r.Selected ? boldFont : textFont;
            bool hasHint = !string.IsNullOrEmpty(r.Hint);
            int chipW = hasHint && r.HintCode != null ? S(ChipW + 6) : 0;
            int hintW = hasHint ? Measure(r.Hint, textFont) + chipW : 0;
            int room = right - x;
            int labelW = Math.Min(Measure(r.Text, tf) + S(1), hasHint ? Math.Max(room - hintW - S(Gap), room * 45 / 100) : room);
            TextRenderer.DrawText(g, r.Text, tf, new Rectangle(x, line.Top, Math.Max(0, labelW), line.Height), r.Selected ? pal.Accent : fg, TF | TextFormatFlags.Left);
            if (hasHint)
            {
                int hl = Math.Max(x + labelW + S(Gap), right - hintW - S(1));
                if (chipW > 0)
                {
                    KitArt.Chip(g, r.HintCode, new Rectangle(hl, line.Top + (line.Height - S(16)) / 2, S(ChipW), S(16)), chipFont, ChipBack(i == hot), dim);
                    hl += chipW;
                }
                Color hc = r.Enabled && string.IsNullOrEmpty(r.Value) ? ToneColor(r.Tone, dim) : dim;
                TextRenderer.DrawText(g, r.Hint, textFont, Rectangle.FromLTRB(hl, line.Top, right, line.Bottom), hc, TF | TextFormatFlags.Right);
            }
            if (r.Meter >= 0)
            {
                RectangleF bar = new RectangleF(meterL, rc.Bottom - S(13), rc.Right - S(Inset) - meterL, S(4));
                KitArt.FillRound(g, bar, bar.Height / 2f, pal.IsDark ? pal.Border : pal.Separator);
                bar.Width = Math.Max(bar.Height, bar.Width * Math.Min(1f, r.Meter));
                KitArt.FillRound(g, bar, bar.Height / 2f, r.Tone == Tone.Dim ? pal.Fill : ToneColor(r.Tone, pal.Fill));
            }
        }

        Color ChipBack(bool isHot) { return isHot ? pal.Border : pal.IsDark ? pal.Separator : pal.Hover; }

        void DrawScrollBar(Graphics g)
        {
            int track = Height - S(Pad) * 2;
            int thumb = Math.Max(S(24), track * Height / contentH);
            int maxScroll = contentH - Height;
            int top = S(Pad) + (maxScroll <= 0 ? 0 : (track - thumb) * scrollY / maxScroll);
            KitArt.FillRound(g, new Rectangle(Width - S(5), top, S(3), thumb), S(1.5f), pal.Border);
        }

        // ── 鼠标 / 键盘 ──────────────────────────────
        Row Target(int i, int part)
        {
            if (i < 0 || i >= rows.Count) return null;
            Row r = rows[i];
            if (r.Parts == null) return r;
            return part >= 0 && part < r.Parts.Count ? r.Parts[part] : null;
        }

        bool Actionable(int i, int part)
        {
            Row r = Target(i, part);
            if (r == null || !r.Enabled || r.Kind == RowKind.Separator) return false;
            if (r.Kind == RowKind.Header) return r.Toggle != Toggle.None && r.Click != null;
            return r.Click != null || r.Submenu != null;
        }

        int HitTest(Point pt, out int part)
        {
            part = -1;
            pt.Offset(0, scrollY);
            for (int i = 0; i < rects.Length && i < rows.Count; i++)
            {
                if (!rects[i].Contains(pt)) continue;
                Row r = rows[i];
                if (r.Parts != null)
                {
                    for (int p = 0; p < r.Parts.Count; p++)
                        if (PartRect(i, p).Contains(pt)) { part = p; break; }
                }
                else if (r.Kind == RowKind.Header && !Rectangle.Inflate(HeaderSwitch(rects[i]), S(8), S(8)).Contains(pt)) return -1;
                else if (r.Kind == RowKind.Label && (r.Click == null || !LabelAction(i).Contains(pt))) return -1;
                return Actionable(i, part) ? i : -1;
            }
            return -1;
        }

        void SetHot(int i, int part)
        {
            if (!Actionable(i, part)) i = part = -1;
            if (i == hot && part == hotPart) return;
            hot = i;
            hotPart = part;
            hoverTimer.Stop();
            Row r = Target(i, part);
            if (r != null && r.Submenu != null && !IsChildOpen(i, part)) hoverTimer.Start();                 // 悬停一会儿展开子菜单
            else if (r != null && r.Submenu == null && childOf >= 0) { CloseChild(); Activate(); } // 移到别的行就收起子菜单
            Invalidate();
        }

        void ScrollTo(int y)
        {
            int max = Math.Max(0, contentH - Height);
            int ny = Math.Max(0, Math.Min(y, max));
            if (ny != scrollY) { scrollY = ny; Invalidate(); }
        }

        void EnsureVisible(int i)
        {
            if (i < 0 || i >= rects.Length || contentH <= Height) return;
            if (rects[i].Top - scrollY < S(Pad)) ScrollTo(rects[i].Top - S(Pad));
            else if (rects[i].Bottom - scrollY > Height - S(Pad)) ScrollTo(rects[i].Bottom - Height + S(Pad));
        }

        void HotFromMouse(Point p)
        {
            int part;
            int i = HitTest(p, out part);
            SetHot(i, part);
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            if (contentH <= Height) return;
            ScrollTo(scrollY - e.Delta / 120 * S(RowH) * 3);
            HotFromMouse(e.Location);
        }

        protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); HotFromMouse(e.Location); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); if (childOf < 0) SetHot(-1, -1); }
        protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); pressed = true; }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            bool wasPressed = pressed;
            pressed = false;
            int part;
            int i = HitTest(e.Location, out part);
            if (wasPressed && i >= 0) RunRow(i, part);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            Row r = Target(hot, hotPart);
            bool inParts = hot >= 0 && hot < rows.Count && rows[hot].Parts != null;
            switch (keyData)
            {
                case Keys.Up: MoveHot(-1); return true;
                case Keys.Down:
                case Keys.Tab: MoveHot(1); return true;
                case Keys.Right:
                    if (inParts && MovePart(1)) return true;
                    if (r != null && r.Submenu != null) { OpenChild(hot, hotPart); if (child != null) child.MoveHot(1); }
                    return true;
                case Keys.Left:
                    if (inParts && MovePart(-1)) return true;
                    if (parent != null) { CloseMenu(); parent.Activate(); }
                    return true;
                case Keys.Enter:
                case Keys.Space: if (hot >= 0) RunRow(hot, hotPart); return true;
                case Keys.Escape:
                    if (parent != null) { CloseMenu(); parent.Activate(); }
                    else CloseMenu();
                    return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        bool MovePart(int dir)
        {
            for (int p = hotPart + dir; p >= 0 && p < rows[hot].Parts.Count; p += dir)
                if (Actionable(hot, p)) { SetHot(hot, p); return true; }
            return false;
        }

        void MoveHot(int dir)
        {
            int n = rows.Count;
            if (n == 0) return;
            int i = hot < 0 ? (dir > 0 ? -1 : n) : hot;
            for (int k = 0; k < n; k++)
            {
                i += dir;
                if (i >= n) i = 0;
                if (i < 0) i = n - 1;
                int part = -1;
                if (rows[i].Parts != null)
                {
                    // 分段落在选中的那一段，方格落在第一格
                    part = Math.Max(0, rows[i].Parts.FindIndex(delegate(Row p) { return p.Selected; }));
                    while (part < rows[i].Parts.Count && !Actionable(i, part)) part++;
                }
                if (Actionable(i, part)) { SetHot(i, part); EnsureVisible(i); return; }
            }
        }

        void RunRow(int i, int part)
        {
            Row r = Target(i, part);
            if (r == null) return;
            if (r.Submenu != null)
            {
                if (IsChildOpen(i, part)) { CloseChild(); Activate(); Invalidate(); }
                else OpenChild(i, part);
                return;
            }
            Action act = r.Click;
            if (act == null) return;
            PopupMenu root = this;
            while (root.parent != null) root = root.parent;
            if (!r.KeepOpen) root.CloseMenu(); // 先把整串菜单收起，再执行动作
            root.BeginInvoke(act);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                hoverTimer.Dispose();
                if (child != null) child.Dispose();
                DisposeFonts();
            }
            base.Dispose(disposing);
        }
    }

    // ═══════════════════════════ 工具 ═══════════════════════════
    static class KitText
    {
        // 去掉开头的国旗，只留名字
        public static string Plain(string name) { string code; return KitArt.SplitRegion(name, out code); }
    }

    static class FontProbe
    {
        public static string First(params string[] candidates)
        {
            foreach (string c in candidates)
            {
                try { using (new FontFamily(c)) return c; } // 未安装会抛 ArgumentException
                catch { }
            }
            return null;
        }
    }

    static class Dpi
    {
        public static int At(Point p)
        {
            try
            {
                Native.POINT pt;
                pt.X = p.X;
                pt.Y = p.Y;
                IntPtr mon = Native.MonitorFromPoint(pt, 2 /* MONITOR_DEFAULTTONEAREST */);
                uint dx, dy;
                if (mon != IntPtr.Zero && Native.GetDpiForMonitor(mon, 0 /* MDT_EFFECTIVE_DPI */, out dx, out dy) == 0 && dx > 0)
                    return (int)dx;
            }
            catch { }
            using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) return Math.Max(96, (int)g.DpiX);
        }

        // 托盘图标像素尺寸 = 主屏 DPI 下的 SM_CXSMICON（175% → 28px）
        public static int TrayIconSize()
        {
            int dpi = At(new Point(0, 0)); // (0,0) 必在主屏
            try
            {
                int s = Native.GetSystemMetricsForDpi(49 /* SM_CXSMICON */, (uint)dpi);
                if (s > 0) return s;
            }
            catch { }
            int s2 = Native.GetSystemMetrics(49);
            return s2 > 0 ? s2 : 16;
        }
    }

    static class IconLoader
    {
        // LoadIconWithScaleDown：从 ico 里取更大的一档高质量缩小到目标尺寸，而不是把 16px 放大
        public static Icon Load(string path, int size)
        {
            if (File.Exists(path))
            {
                try
                {
                    IntPtr h;
                    if (Native.LoadIconWithScaleDown(IntPtr.Zero, path, size, size, out h) == 0 && h != IntPtr.Zero)
                    {
                        try { using (Icon tmp = Icon.FromHandle(h)) return (Icon)tmp.Clone(); }
                        finally { Native.DestroyIcon(h); }
                    }
                }
                catch { }
                try { return new Icon(path, size, size); }
                catch { }
            }
            return new Icon(SystemIcons.Application, size, size);
        }
    }

    static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X; public int Y; }

        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT pt, uint flags);
        [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll")] public static extern int GetSystemMetricsForDpi(int index, uint dpi);
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
        [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);
        [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
        [DllImport("comctl32.dll", CharSet = CharSet.Unicode)]
        public static extern int LoadIconWithScaleDown(IntPtr hinst, string name, int cx, int cy, out IntPtr hicon);

        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr OpenSCManager(string machine, string database, uint access);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr OpenService(IntPtr scm, string name, uint access);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool ChangeServiceConfig(IntPtr svc, uint type, uint start, uint errorControl, string binaryPath,
            string loadOrderGroup, IntPtr tagId, string dependencies, string startName, string password, string displayName);
        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool CloseServiceHandle(IntPtr h);

        // 需要 SERVICE_CHANGE_CONFIG 权限；没有就返回 false，由调用方回退 UAC
        public static bool SetServiceAutoStart(string name)
        {
            const uint NoChange = 0xFFFFFFFF;
            IntPtr scm = OpenSCManager(null, null, 0x0001 /* SC_MANAGER_CONNECT */);
            if (scm == IntPtr.Zero) return false;
            try
            {
                IntPtr svc = OpenService(scm, name, 0x0002 /* SERVICE_CHANGE_CONFIG */);
                if (svc == IntPtr.Zero) return false;
                try { return ChangeServiceConfig(svc, NoChange, 2 /* AUTO_START */, NoChange, null, null, IntPtr.Zero, null, null, null, null); }
                finally { CloseServiceHandle(svc); }
            }
            finally { CloseServiceHandle(scm); }
        }
    }
}
