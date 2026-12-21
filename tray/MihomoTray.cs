// MihomoTray.cs — mihomo 托盘管家 v3
// 单文件 C# WinForms 托盘程序，由 .NET Framework 4.x 自带 csc 编译（C# 5 语法，无外部依赖）。
// 编译与部署见同目录 build.ps1 / README.md。本文件编码：UTF-8 with BOM。
//
// 相比 v2（PowerShell）的变化：
//   · 进程 PerMonitorV2 DPI 感知（manifest），不再被系统位图拉伸 → 175% 下锐利
//   · 自绘弹出菜单：所有尺寸按目标显示器 DPI 精确换算，96dpi 基准行高 24px
//   · 暗色主题、Win11 圆角 + 细边框 + 阴影；图标用 Segoe Fluent Icons 统一对齐
//   · 状态行右侧显示当前出口节点（从 external-controller API 读取，secret 取自 .url）
//   · 功能契约与 v2 一致：7 项菜单、双击开面板、气泡、免 UAC 启停（失败回退 UAC）
// v3.1：代理模式热切换（规则 / 全局 / 直连，调 scripts\proxy-mode.ps1）与「DNS 覆写」开关（scripts\dns-override.ps1）
// v3.2：菜单里直接切节点（每个 select 分组一行，点开是节点列表 + 延迟，可测速）；子菜单 / 长列表滚动；
//       「导入订阅 / 节点」（scripts\import-subscription.ps1）与「更新面板」（scripts\update-panel.ps1）入口
// v3.3：「订阅」菜单——已用 / 总量 / 到期（内核读订阅响应头 subscription-userinfo）、立即更新订阅、打开面板成员页
// v3.4：「自建节点…」（自己的 IP / 家宽落地，可选前置；scripts\custom-node.ps1 的窗口）；新配色与图标；
//       菜单顶部显示当前出口的延迟；导入 / 自建节点改为热加载（不弹管理员）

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
[assembly: AssemblyVersion("3.4.0.0")]
[assembly: AssemblyFileVersion("3.4.0.0")]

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
        readonly Row header, startRow, stopRow, restartRow, panelRow, reportRow, quitRow;
        readonly Row modeRow, dnsRow, importRow, customRow, updatePanelRow, moreRow, nodesLabel, testAllRow, subRow;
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
            // 字形：Segoe Fluent Icons / MDL2 码位；无图标字体时回退到 Unicode 符号
            header     = Row.Header();
            nodesLabel = Row.Label("节点");
            testAllRow = Row.Cmd("\uE916", "⏱", "全部测速", null, TestAll);
            startRow   = Row.Cmd("\uE768", "▶", "启动代理", null, DoStart);
            stopRow    = Row.Cmd("\uE71A", "■", "停止代理", "完全直连", DoStop);
            restartRow = Row.Cmd("\uE72C", "↻", "重启代理", null, DoRestart);
            modeRow    = Row.Cmd("\uE8AB", "⇄", "代理模式", null, null);
            modeRow.Submenu = ModeRows;
            dnsRow     = Row.Cmd("\uE72E", "◆", "DNS 覆写（防泄露）", null, ToggleDns);
            importRow  = Row.Cmd("\uE896", "＋", "导入订阅 / 节点", "链接、订阅都行", OpenImport);
            customRow  = Row.Cmd("\uE968", "⌂", "自建节点…", "自己的 IP / 落地", OpenCustomNodes);
            subRow     = Row.Cmd("\uE753", "☁", "订阅", null, null);
            subRow.Submenu = SubRows;
            panelRow   = Row.Cmd("\uE774", "◈", "打开面板", "双击图标", OpenPanel);
            updatePanelRow = Row.Cmd("\uE895", "⟳", "更新面板", "拉取 zashboard 最新版", UpdatePanel);
            reportRow  = Row.Cmd("\uE946", "☰", "详细状态报告", null, OpenReport);
            moreRow    = Row.Cmd("\uE712", "…", "更多", null, null);
            moreRow.Submenu = delegate { return new List<Row> { updatePanelRow, reportRow }; };
            quitRow    = Row.Cmd("\uE711", "✕", "退出托盘", "内核不受影响", ExitApp);

            subMode = SubscriptionMeta.HasSubscription();
            RebuildRows();
            IntPtr handle = menu.Handle; // 预建窗口句柄：后台线程要靠它 BeginInvoke 回 UI 线程
            if (handle == IntPtr.Zero) Program.Log(new InvalidOperationException("menu handle"));

            LoadIcons();
            tray.Text = "mihomo";
            tray.MouseUp += OnTrayMouseUp;
            tray.MouseDoubleClick += OnTrayDoubleClick;
            tray.Visible = true;

            SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
            Application.ApplicationExit += delegate { Cleanup(); };

            timer.Interval = Config.PollMs;
            timer.Tick += delegate { Poll(); };
            timer.Start();
            Poll();
            UpdateUi();
        }

        // 菜单结构：状态 / 节点（每个可手选的分组一行，点开是节点列表）/ 模式与 DNS / 导入与面板 / 启停 / 更多
        void RebuildRows()
        {
            List<Row> rows = new List<Row> { header, Row.Separator() };
            if (groupRows.Count > 0)
            {
                rows.Add(nodesLabel);
                rows.AddRange(groupRows);
                rows.Add(testAllRow);
                rows.Add(Row.Separator());
            }
            rows.Add(modeRow);
            rows.Add(dnsRow);
            rows.Add(Row.Separator());
            if (subMode) rows.Add(subRow);
            rows.Add(importRow);
            rows.Add(customRow);
            rows.Add(panelRow);
            rows.Add(Row.Separator());
            rows.Add(startRow);
            rows.Add(stopRow);
            rows.Add(restartRow);
            rows.Add(Row.Separator());
            rows.Add(moreRow);
            rows.Add(quitRow);
            menu.SetRows(rows);
        }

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
            string title;
            Dot dot = Dot.Muted;

            if (busy) { title = busyText; dot = Dot.Pending; }
            else
            {
                switch (state)
                {
                    case ServiceState.Running:  title = "运行中"; dot = Dot.Accent; break;
                    case ServiceState.Stopped:  title = "已停止（直连）"; break;
                    case ServiceState.Starting: title = "启动中…"; dot = Dot.Pending; break;
                    case ServiceState.Stopping: title = "停止中…"; dot = Dot.Pending; break;
                    case ServiceState.Missing:  title = "未找到服务 " + Config.ServiceName; dot = Dot.Pending; break;
                    default:                    title = "状态未知"; break;
                }
            }

            header.Text = title;
            header.DotKind = dot;
            header.Hint = running && !busy ? ExitHint() : null;

            startRow.Enabled   = !busy && !running && !starting;
            stopRow.Enabled    = !busy && (running || starting);
            restartRow.Enabled = !busy && running;

            modeRow.Enabled = !busy && running;
            modeRow.Hint = running ? ModeName(mode) : null;
            dnsRow.Hint = DnsHint(dnsState);
            dnsRow.Enabled = !busy;
            importRow.Enabled = !busy;
            customRow.Enabled = !busy;
            updatePanelRow.Enabled = !busy;
            subRow.Hint = sub != null && sub.HasUsage ? SubUsage.ShortHint(sub) : null;
            subRow.Tone = sub != null && sub.HasUsage ? SubUsage.HintTone(sub, DateTime.Now) : Tone.Dim;

            bool canPick = !busy && running && proxies != null;
            foreach (Row r in groupRows)
            {
                r.Enabled = canPick;
                ProxyGroupInfo g = proxies == null ? null : proxies.Group(r.Key);
                r.Hint = g == null ? null : MihomoApi.Friendly(g.Now);
            }
            testAllRow.Enabled = canPick && !testing;
            testAllRow.Text = testing ? "测速中…" : "全部测速";

            Icon want = running ? iconOn : iconOff;
            if (want != null && tray.Icon != want) tray.Icon = want;

            string tip = "mihomo · " + title;
            if (running && !busy && !string.IsNullOrEmpty(exitName)) tip += " · " + exitName;
            tray.Text = Truncate(tip, 63);

            menu.Repaint();
        }

        List<Row> ModeRows()
        {
            List<Row> list = new List<Row>();
            string[] keys = { "rule", "global", "direct" };
            string[] hints = { "按规则分流", "全走默认出口", "全部不走代理" };
            for (int i = 0; i < keys.Length; i++)
            {
                string k = keys[i];
                bool current = mode == k;
                Row r = Row.Cmd(current ? "\uE73E" : "", current ? "✓" : "", ModeName(k), hints[i], delegate { SetMode(k); });
                r.Enabled = !busy && state == ServiceState.Running;
                list.Add(r);
            }
            return list;
        }

        // 顶部状态行右侧：出口节点 + 最近一次测速的延迟
        string ExitHint()
        {
            if (string.IsNullOrEmpty(exitName)) return null;
            int d = proxies != null && exitRaw != null ? proxies.Delay(exitRaw) : -1;
            return d > 0 ? exitName + " · " + d + " ms" : exitName;
        }

        static string DnsHint(string s)
        {
            switch (s)
            {
                case "on":      return "已开启";
                case "off":     return "已关闭";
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
            ThreadPool.QueueUserWorkItem(delegate
            {
                string name = null;
                string liveMode = null;
                ProxySnapshot snap = null;
                SubscriptionStatus subSnap = null;
                bool ok = true;
                try { name = MihomoApi.ResolveExit(out liveMode); }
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
                Row r = Row.Cmd("", "", g, null, null);
                r.Key = g;
                r.Submenu = delegate { return NodeRows(g); };
                groupRows.Add(r);
            }
            if (!menu.Visible) RebuildRows(); // 菜单开着时不重排，下次打开再换
        }

        // 某个分组的节点列表：当前节点打勾，右侧是最近一次测速的延迟
        List<Row> NodeRows(string group)
        {
            List<Row> list = new List<Row>();
            ProxyGroupInfo g = proxies == null ? null : proxies.Group(group);
            if (g == null) { list.Add(Row.Label("读不到「" + group + "」，稍后再试")); return list; }
            Row test = Row.Cmd("\uE916", "⏱", testing ? "测速中…" : "测速", group, delegate { TestGroup(group); });
            test.Enabled = !testing;
            list.Add(test);
            list.Add(Row.Separator());
            foreach (string n in g.All)
            {
                string node = n;
                bool current = node == g.Now;
                int delay = proxies.Delay(node);
                Row r = Row.Cmd(current ? "\uE73E" : "", current ? "✓" : "", MihomoApi.Friendly(node), DelayText(delay),
                                delegate { SelectNode(group, node); });
                r.Tone = DelayTone(delay);
                if (proxies.Group(node) != null) r.Hint = "分组 · " + MihomoApi.Friendly(proxies.Group(node).Now);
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
                list.Add(Row.Cmd("\uE9D9", "▤", SubUsage.UsedLine(sub), SubUsage.LeftHint(sub), null));
                string exp = SubUsage.ExpireLine(sub, DateTime.Now);
                if (exp != null)
                {
                    Row er = Row.Cmd("\uE787", "▦", exp, SubUsage.DaysHint(sub, DateTime.Now), null);
                    er.Tone = SubUsage.ExpireTone(sub, DateTime.Now);
                    list.Add(er);
                }
            }
            else
            {
                list.Add(Row.Cmd("\uE946", "ⓘ", running ? "订阅没有提供流量信息" : "代理没在运行，读不到流量", null, null));
            }
            if (sub != null && sub.UpdatedAt > DateTime.MinValue)
                list.Add(Row.Cmd("\uE823", "◷", "上次更新", sub.UpdatedAt.ToString("MM-dd HH:mm"), null));
            int iv = SubscriptionMeta.IntervalSec();
            if (iv > 0) list.Add(Row.Cmd("\uE895", "⟳", "自动更新", "每 " + SubUsage.IntervalText(iv), null));
            list.Add(Row.Separator());
            Row upd = Row.Cmd("\uE72C", "↻", refreshingSub ? "更新中…" : "立即更新订阅", "重新拉节点和流量", RefreshSubscription);
            upd.Enabled = running && !busy && !refreshingSub;
            list.Add(upd);
            string web = SubscriptionMeta.WebPage();
            if (web != null)
            {
                Uri wu = new Uri(web);
                list.Add(Row.Cmd("\uE774", "◈", "打开成员页", wu.Host, delegate { Launch(web, null, null); }));
            }
            return list;
        }

        // PUT /providers/proxies/nodes：内核马上重新拉订阅（节点、流量、到期都会更新）
        void RefreshSubscription()
        {
            if (refreshingSub || busy || state != ServiceState.Running) return;
            refreshingSub = true;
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
            if (e.Button == MouseButtons.Left) OpenPanel();
        }

        // ── 菜单动作 ──────────────────────────────────────────
        void DoStart()   { RunService("启动中…", ServiceOps.Start, false); }
        void DoStop()    { RunService("停止中…", ServiceOps.Stop, false); }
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
        static string matchGroup;
        static DateTime matchAt = DateTime.MinValue;

        // 解析当前“默认出口”：MATCH 规则指向的组 → 沿 now 一路展开到具体节点
        public static string ResolveExit(out string mode)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            mode = Str(Get(ep, "/configs"), "mode").ToLowerInvariant();
            if (mode == "direct") return "DIRECT";

            string start = Config.ExitGroup;
            if (string.IsNullOrEmpty(start)) start = mode == "global" ? "GLOBAL" : MatchGroup(ep);
            if (string.IsNullOrEmpty(start)) return null;

            string name = start;
            for (int depth = 0; depth < 8; depth++)
            {
                string now = Str(Get(ep, "/proxies/" + Uri.EscapeDataString(name)), "now");
                if (now.Length == 0 || now == name) break;
                name = now;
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

        static void Send(ApiEndpoint ep, string method, string path, string json, int timeoutMs)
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

        static Dictionary<string, object> Get(ApiEndpoint ep, string path)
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

        static string Str(Dictionary<string, object> d, string key)
        {
            object v;
            return d != null && d.TryGetValue(key, out v) && v != null ? v.ToString() : "";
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
    sealed class Palette
    {
        public Color Back, Hover, Text, TextDim, TextDisabled, Separator, Border, Accent, Muted, Pending, Bad;

        static Color C(int rgb)
        {
            return Color.FromArgb(255, (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
        }

        // 配色跟新图标走：青绿（#2DD4BF / #0D9488）为主色，靛蓝（#6366F1）为辅，底色带一点蓝
        public Color Brand1, Brand2;

        public static Palette Dark()
        {
            Palette p = new Palette();
            p.Back = C(0x161C28);         p.Hover = C(0x232C3D);
            p.Text = C(0xEEF2F7);         p.TextDim = C(0x92A0B5);      p.TextDisabled = C(0x586274);
            p.Separator = C(0x262F40);    p.Border = C(0x323D52);
            p.Accent = C(0x2DD4BF);       p.Muted = C(0x7D889B);        p.Pending = C(0xF5B54A);
            p.Bad = C(0xF27474);
            p.Brand1 = C(0x2DD4BF);       p.Brand2 = C(0x6366F1);
            return p;
        }

        public static Palette Light()
        {
            Palette p = new Palette();
            p.Back = C(0xFBFCFE);         p.Hover = C(0xEAF0F7);
            p.Text = C(0x18202E);         p.TextDim = C(0x5E6B7E);      p.TextDisabled = C(0xA9B3C1);
            p.Separator = C(0xE4E9F0);    p.Border = C(0xD3DBE6);
            p.Accent = C(0x0D9488);       p.Muted = C(0x94A0B2);        p.Pending = C(0xC2810F);
            p.Bad = C(0xD0453B);
            p.Brand1 = C(0x14B8A6);       p.Brand2 = C(0x6366F1);
            return p;
        }

        public static Palette Current()
        {
            string mode = Config.Theme.ToLowerInvariant();
            if (mode == "light") return Light();
            if (mode == "auto" && SystemUsesLight()) return Light();
            return Dark();
        }

        static bool SystemUsesLight()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object v = k == null ? null : k.GetValue("SystemUsesLightTheme");
                    return v is int && (int)v == 1;
                }
            }
            catch { return false; }
        }
    }

    enum RowKind { Header, Item, Separator, Label }
    enum Dot { Muted, Accent, Pending }
    enum Tone { Dim, Good, Warn, Bad }

    sealed class Row
    {
        public RowKind Kind;
        public string Glyph;     // 图标字体码位
        public string AltGlyph;  // 无图标字体时的回退符号
        public string Text;
        public string Hint;      // 右侧弱化说明
        public Tone Tone;        // 右侧说明的颜色（延迟：绿 / 黄 / 红）
        public bool Enabled = true;
        public Action Click;
        public Func<List<Row>> Submenu; // 有子菜单时点击（或悬停）展开，右侧画 ›
        public string Key;       // 调用方自用（分组行 = 分组名）
        public Dot DotKind;      // 仅 Header

        public static Row Cmd(string glyph, string alt, string text, string hint, Action click)
        {
            Row r = new Row();
            r.Kind = RowKind.Item; r.Glyph = glyph; r.AltGlyph = alt; r.Text = text; r.Hint = hint; r.Click = click;
            return r;
        }

        public static Row Separator() { Row r = new Row(); r.Kind = RowKind.Separator; return r; }
        public static Row Header() { Row r = new Row(); r.Kind = RowKind.Header; r.Text = ""; return r; }
        public static Row Label(string text) { Row r = new Row(); r.Kind = RowKind.Label; r.Text = text; return r; }
    }

    // ═══════════════════════════ 自绘弹出菜单 ═══════════════════════════
    // 不用 ContextMenuStrip：.NET Framework 的 ToolStrip 在高 DPI 下各项度量的缩放规则不透明、难以精确控制。
    // 这里所有尺寸 = 96dpi 基准值 × (目标显示器 DPI / 96)，像素级可控。
    // 子菜单是另一个 PopupMenu（节点列表可能很长：超出屏幕高度时滚轮滚动）。
    sealed class PopupMenu : Form
    {
        const int WM_DPICHANGED = 0x02E0;

        // 96dpi 基准尺寸
        const float PadOuter = 5f, RowH = 28f, HeaderH = 42f, SepH = 11f, LabelH = 24f, Radius = 6f;
        const float GlyphX = 6f, GlyphW = 24f, TextX = 34f, PadRight = 12f, HintGap = 20f, ChevronW = 14f;
        const float MinInnerW = 220f;
        const float TextPt = 9f, LabelPt = 8f, GlyphPx = 12f;

        const TextFormatFlags TF = TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix |
                                   TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis;

        // 中文为主，直接用 YaHei UI（其西文字形即 Segoe UI），避免字体链接造成的基线跳动
        static readonly string TextFontName = FontProbe.First("Microsoft YaHei UI", "Segoe UI") ?? "Segoe UI";
        static readonly string IconFontName = FontProbe.First("Segoe Fluent Icons", "Segoe MDL2 Assets");

        readonly PopupMenu parent;
        readonly float maxInnerW;
        PopupMenu child;
        int childOf = -1;          // 当前子菜单属于哪一行
        Func<List<Row>> childSource;
        readonly System.Windows.Forms.Timer hoverTimer = new System.Windows.Forms.Timer();

        List<Row> rows = new List<Row>();
        Rectangle[] rects = new Rectangle[0];
        Palette pal = Palette.Dark();
        float scale = 1f;
        int dpiNow = 96;
        Font textFont, labelFont, glyphFont, headerFont;
        int hot = -1;
        int scrollY, contentH;
        bool pressed, dwmRounded;
        DateTime hiddenAt = DateTime.MinValue;

        public PopupMenu() : this(null, 300f) { }

        PopupMenu(PopupMenu parentMenu, float maxWidth)
        {
            parent = parentMenu;
            maxInnerW = maxWidth;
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
            hoverTimer.Tick += delegate { hoverTimer.Stop(); if (Visible && hot >= 0 && rows[hot].Submenu != null && hot != childOf) OpenChild(hot); };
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

        public void SetRows(List<Row> list)
        {
            rows = list;
            Relayout(dpiNow);
        }

        public void Repaint()
        {
            if (!Actionable(hot)) hot = -1;
            if (Visible) Invalidate();
        }

        // 子菜单开着时按最新数据重建（例如测速结束、切换节点后）
        public void RefreshChild()
        {
            if (child == null || !child.Visible || childSource == null) return;
            child.rows = childSource();
            child.Relayout(child.dpiNow);
            child.Invalidate();
        }

        // ── 弹出 / 收起 ──────────────────────────────
        public void ShowAt(Point anchor)
        {
            if (Visible) { CloseMenu(); return; }
            if ((DateTime.UtcNow - hiddenAt).TotalMilliseconds < 250) return; // 菜单开着时再点图标 = 关闭，不立即重开

            pal = Palette.Current();
            dpiNow = Dpi.At(anchor);
            Size size = Relayout(dpiNow);
            Rectangle wa = Screen.FromPoint(anchor).WorkingArea;
            size = FitHeight(size, wa);

            // 方向自适应：优先在光标右上方展开，越界则翻转，并夹在工作区（避开任务栏）内
            int x = anchor.X;
            if (x + size.Width > wa.Right) x = anchor.X - size.Width;
            x = Math.Max(wa.Left, Math.Min(x, wa.Right - size.Width));
            int y = anchor.Y - size.Height;
            if (y < wa.Top) y = anchor.Y;
            y = Math.Max(wa.Top, Math.Min(y, wa.Bottom - size.Height));
            ShowBounds(new Rectangle(x, y, size.Width, size.Height));
        }

        // 子菜单：贴着父菜单那一行的右边（放不下就左边），顶部和那一行对齐
        void ShowBeside(Rectangle rowScreen, Palette p, int dpi)
        {
            pal = p;
            dpiNow = dpi;
            Size size = Relayout(dpi);
            Rectangle wa = Screen.FromPoint(rowScreen.Location).WorkingArea;
            size = FitHeight(size, wa);
            int x = rowScreen.Right + S(2);
            if (x + size.Width > wa.Right) x = rowScreen.Left - size.Width - S(2);
            x = Math.Max(wa.Left, Math.Min(x, wa.Right - size.Width));
            int y = rowScreen.Top - S(PadOuter);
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
            hot = -1;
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
            hot = -1;
            pressed = false;
        }

        void OpenChild(int i)
        {
            Func<List<Row>> src = rows[i].Submenu;
            if (src == null || !Actionable(i)) return;
            CloseChild();
            if (child == null) child = new PopupMenu(this, 380f);
            childSource = src;
            childOf = i;
            child.rows = src();
            Rectangle r = rects[i];
            r.Offset(0, -scrollY);
            child.ShowBeside(RectangleToScreen(r), pal, dpiNow);
            Invalidate();
        }

        void CloseChild()
        {
            if (child != null && child.Visible) child.CloseMenu();
            childOf = -1;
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

        Size Relayout(int dpi)
        {
            scale = dpi / 96f;
            if (textFont != null) textFont.Dispose();
            if (labelFont != null) labelFont.Dispose();
            if (glyphFont != null) glyphFont.Dispose();
            if (headerFont != null) headerFont.Dispose();
            textFont = new Font(TextFontName, TextPt * dpi / 72f, FontStyle.Regular, GraphicsUnit.Pixel);
            headerFont = new Font(TextFontName, (TextPt + 0.5f) * dpi / 72f, FontStyle.Bold, GraphicsUnit.Pixel);
            labelFont = new Font(TextFontName, LabelPt * dpi / 72f, FontStyle.Bold, GraphicsUnit.Pixel);
            glyphFont = IconFontName != null
                ? new Font(IconFontName, GlyphPx * scale, FontStyle.Regular, GraphicsUnit.Pixel)
                : new Font("Segoe UI Symbol", TextPt * dpi / 72f, FontStyle.Regular, GraphicsUnit.Pixel);

            int inner = S(MinInnerW);
            foreach (Row r in rows)
            {
                if (r.Kind == RowKind.Separator) continue;
                int w = S(TextX) + Measure(r.Text, r.Kind == RowKind.Header ? headerFont : textFont) + S(PadRight);
                if (!string.IsNullOrEmpty(r.Hint)) w += S(HintGap) + Measure(r.Hint);
                if (r.Submenu != null) w += S(ChevronW);
                inner = Math.Max(inner, w);
            }
            inner = Math.Min(inner, S(maxInnerW));

            int pad = S(PadOuter), y = pad;
            rects = new Rectangle[rows.Count];
            for (int i = 0; i < rows.Count; i++)
            {
                RowKind k = rows[i].Kind;
                int h = k == RowKind.Separator ? S(SepH) : k == RowKind.Label ? S(LabelH) : k == RowKind.Header ? S(HeaderH) : S(RowH);
                rects[i] = new Rectangle(pad, y, inner, h);
                y += h;
            }
            contentH = y + pad;
            return new Size(inner + pad * 2, contentH);
        }

        int Measure(string s) { return Measure(s, textFont); }

        int Measure(string s, Font f)
        {
            if (string.IsNullOrEmpty(s)) return 0;
            return TextRenderer.MeasureText(s, f, new Size(int.MaxValue, int.MaxValue),
                TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix).Width;
        }

        Color ToneColor(Tone t, Color dim)
        {
            switch (t)
            {
                case Tone.Good: return pal.Accent;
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
                Row r = rows[i];
                Rectangle rc = rects[i];
                rc.Offset(0, -scrollY);
                if (rc.Bottom < 0 || rc.Top > Height) continue;

                if (r.Kind == RowKind.Separator)
                {
                    using (SolidBrush b = new SolidBrush(pal.Separator))
                        g.FillRectangle(b, rc.Left + S(8), rc.Top + rc.Height / 2, rc.Width - S(16), 1);
                    continue;
                }
                if (r.Kind == RowKind.Label)
                {
                    Rectangle lr = Rectangle.FromLTRB(rc.Left + S(10), rc.Top + S(4), rc.Right - S(PadRight), rc.Bottom);
                    TextRenderer.DrawText(g, r.Text, labelFont, lr, pal.TextDim, TF | TextFormatFlags.Left);
                    continue;
                }

                bool disabled = r.Kind == RowKind.Item && !r.Enabled;
                Color fg = disabled ? pal.TextDisabled : pal.Text;
                Color dim = disabled ? pal.TextDisabled : pal.TextDim;

                if ((i == hot || i == childOf) && Actionable(i))
                {
                    FillRound(g, rc, S(Radius), pal.Hover);
                    // 左侧一小条主色，和 Win11 菜单的选中指示一样
                    int barH = Math.Max(S(10), rc.Height - S(14));
                    FillRound(g, new Rectangle(rc.Left + S(1), rc.Top + (rc.Height - barH) / 2, S(3), barH), S(1.5f), pal.Accent);
                }

                Rectangle glyphRc = new Rectangle(rc.Left + S(GlyphX), rc.Top, S(GlyphW), rc.Height);
                if (r.Kind == RowKind.Header) DrawBadge(g, glyphRc, r.DotKind);
                else
                {
                    string glyph = IconFontName != null ? r.Glyph : r.AltGlyph;
                    TextRenderer.DrawText(g, glyph, glyphFont, glyphRc, fg, TF | TextFormatFlags.HorizontalCenter);
                }

                int right = rc.Right - S(PadRight);
                if (r.Submenu != null)
                {
                    Rectangle chev = Rectangle.FromLTRB(right - S(ChevronW) + S(6), rc.Top, right + S(6), rc.Bottom);
                    string cg = IconFontName != null ? "\uE76C" : "›";
                    TextRenderer.DrawText(g, cg, glyphFont, chev, dim, TF | TextFormatFlags.HorizontalCenter);
                    right -= S(ChevronW);
                }

                Rectangle textRc = Rectangle.FromLTRB(rc.Left + S(TextX), rc.Top, right, rc.Bottom);
                int hintW = string.IsNullOrEmpty(r.Hint) ? 0 : Math.Min(Measure(r.Hint), textRc.Width / 2);
                bool isHeader = r.Kind == RowKind.Header;
                Font tf = isHeader ? headerFont : textFont;
                int labelW = Math.Min(Measure(r.Text, tf), textRc.Width - (hintW > 0 ? hintW + S(HintGap) : 0));
                Rectangle labelRc = new Rectangle(textRc.Left, textRc.Top, Math.Max(0, labelW), textRc.Height);
                TextRenderer.DrawText(g, r.Text, tf, labelRc, fg, TF | TextFormatFlags.Left);
                if (isHeader && hintW > 0 && r.DotKind == Dot.Accent) r.Tone = Tone.Good; // 运行中：出口节点用主色

                if (hintW > 0)
                {
                    Rectangle hintRc = Rectangle.FromLTRB(textRc.Left + labelW + S(HintGap), rc.Top, textRc.Right, rc.Bottom);
                    if (hintRc.Width > S(16))
                        TextRenderer.DrawText(g, r.Hint, textFont, hintRc, disabled ? dim : ToneColor(r.Tone, dim), TF | TextFormatFlags.Right);
                }
            }

            if (contentH > Height) DrawScrollBar(g);

            if (!dwmRounded) // Win10 等无 DWM 圆角/边框时自己描 1px 边
                using (Pen p = new Pen(pal.Border))
                    g.DrawRectangle(p, 0, 0, Width - 1, Height - 1);
        }

        void DrawScrollBar(Graphics g)
        {
            int track = Height - S(PadOuter) * 2;
            int thumb = Math.Max(S(24), track * Height / contentH);
            int maxScroll = contentH - Height;
            int top = S(PadOuter) + (maxScroll <= 0 ? 0 : (track - thumb) * scrollY / maxScroll);
            Rectangle bar = new Rectangle(Width - S(5), top, S(3), thumb);
            FillRound(g, bar, S(1.5f), pal.Separator);
        }

        // 菜单顶部的小徽标：和托盘图标同一个「M 形线路」，运行中是品牌渐变，停止是灰色，处理中是琥珀色
        void DrawBadge(Graphics g, Rectangle box, Dot kind)
        {
            int size = S(24);
            Rectangle b = new Rectangle(box.Left + (box.Width - size) / 2, box.Top + (box.Height - size) / 2, size, size);
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Color c1, c2;
            if (kind == Dot.Accent) { c1 = pal.Brand1; c2 = pal.Brand2; }
            else if (kind == Dot.Pending) { c1 = pal.Pending; c2 = Color.FromArgb(255, 0xE0, 0x7B, 0x39); }
            else { c1 = Color.FromArgb(255, 0x9C, 0xA3, 0xAF); c2 = Color.FromArgb(255, 0x5B, 0x64, 0x74); }
            using (GraphicsPath path = RoundPath(b, S(7)))
            using (LinearGradientBrush lg = new LinearGradientBrush(b, c1, c2, 45f))
                g.FillPath(lg, path);
            // M 形线路（512 网格里的 132,352 → 180,168 → 256,292 → 332,168 → 380,352），缩到徽标里
            float k = size / 512f;
            Func<float, float, PointF> P = delegate(float x, float y) { return new PointF(b.Left + x * k, b.Top + y * k); };
            using (Pen pen = new Pen(Color.White, 50f * k))
            {
                pen.LineJoin = LineJoin.Round;
                pen.StartCap = LineCap.Round;
                pen.EndCap = LineCap.Round;
                g.DrawLines(pen, new PointF[] { P(132, 352), P(180, 168), P(256, 292), P(332, 168), P(380, 352) });
            }
            using (SolidBrush w = new SolidBrush(Color.White))
            {
                float r = 40f * k;
                g.FillEllipse(w, b.Left + 132 * k - r, b.Top + 352 * k - r, r * 2, r * 2);
                g.FillEllipse(w, b.Left + 380 * k - r, b.Top + 352 * k - r, r * 2, r * 2);
            }
            g.SmoothingMode = old;
        }

        static GraphicsPath RoundPath(Rectangle r, int radius)
        {
            int d = Math.Max(2, radius * 2);
            GraphicsPath path = new GraphicsPath();
            path.AddArc(r.Left, r.Top, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        static void FillRound(Graphics g, Rectangle r, int radius, Color c)
        {
            int d = Math.Max(2, radius * 2);
            using (GraphicsPath path = new GraphicsPath())
            using (SolidBrush b = new SolidBrush(c))
            {
                path.AddArc(r.Left, r.Top, d, d, 180, 90);
                path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
                path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
                path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
                path.CloseFigure();
                SmoothingMode old = g.SmoothingMode;
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.FillPath(b, path);
                g.SmoothingMode = old;
            }
        }

        // ── 鼠标 / 键盘 ──────────────────────────────
        bool Actionable(int i)
        {
            return i >= 0 && i < rows.Count && rows[i].Kind == RowKind.Item && rows[i].Enabled;
        }

        int HitTest(Point p)
        {
            p.Offset(0, scrollY);
            for (int i = 0; i < rects.Length && i < rows.Count; i++)
                if (rects[i].Contains(p) && Actionable(i)) return i;
            return -1;
        }

        void SetHot(int i)
        {
            if (!Actionable(i)) i = -1;
            if (i == hot) return;
            hot = i;
            hoverTimer.Stop();
            if (i >= 0 && rows[i].Submenu != null && i != childOf) hoverTimer.Start();          // 悬停一会儿展开子菜单
            else if (i >= 0 && rows[i].Submenu == null && childOf >= 0) { CloseChild(); Activate(); } // 移到别的行就收起子菜单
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
            if (rects[i].Top - scrollY < S(PadOuter)) ScrollTo(rects[i].Top - S(PadOuter));
            else if (rects[i].Bottom - scrollY > Height - S(PadOuter)) ScrollTo(rects[i].Bottom - Height + S(PadOuter));
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            if (contentH <= Height) return;
            ScrollTo(scrollY - e.Delta / 120 * S(RowH) * 3);
            SetHot(HitTest(e.Location));
        }

        protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); SetHot(HitTest(e.Location)); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); if (childOf < 0) SetHot(-1); }
        protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); pressed = true; }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            bool wasPressed = pressed;
            pressed = false;
            int i = HitTest(e.Location);
            if (wasPressed && i >= 0) RunRow(i);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            switch (keyData)
            {
                case Keys.Up: MoveHot(-1); return true;
                case Keys.Down:
                case Keys.Tab: MoveHot(1); return true;
                case Keys.Right: if (hot >= 0 && rows[hot].Submenu != null) { OpenChild(hot); if (child != null) child.MoveHot(1); } return true;
                case Keys.Left: if (parent != null) { CloseMenu(); parent.Activate(); } return true;
                case Keys.Enter:
                case Keys.Space: if (hot >= 0) RunRow(hot); return true;
                case Keys.Escape:
                    if (parent != null) { CloseMenu(); parent.Activate(); }
                    else CloseMenu();
                    return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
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
                if (Actionable(i)) { SetHot(i); EnsureVisible(i); return; }
            }
        }

        void RunRow(int i)
        {
            if (rows[i].Submenu != null)
            {
                if (childOf == i) { CloseChild(); Activate(); Invalidate(); }
                else OpenChild(i);
                return;
            }
            Action act = rows[i].Click;
            PopupMenu root = this;
            while (root.parent != null) root = root.parent;
            root.CloseMenu(); // 先把整串菜单收起，再执行动作
            if (act != null) root.BeginInvoke(act);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                hoverTimer.Dispose();
                if (child != null) child.Dispose();
                if (textFont != null) textFont.Dispose();
                if (labelFont != null) labelFont.Dispose();
                if (glyphFont != null) glyphFont.Dispose();
                if (headerFont != null) headerFont.Dispose();
            }
            base.Dispose(disposing);
        }
    }

    // ═══════════════════════════ 工具 ═══════════════════════════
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
