// MihomoTray.cs — mihomo 托盘管家 v5「渡光 · Ferrylight」
// 单文件 C# WinForms 托盘程序，由 .NET Framework 4.x 自带 csc 编译（C# 5 语法，无外部依赖）。
// 编译与部署见同目录 build.ps1 / README.md。本文件编码：UTF-8 with BOM + CRLF。
//
// v5.0：「渡光 · Ferrylight」精简单窗操控舱——
//   · 彻底取消飘在窗口外的二级浮窗：「更多」改为原地内联展开/收起抽屉，「切换节点」改为单窗内钻入视图
//   · 紧凑身材（96dpi 基准宽 272px，主视图高 ~263px），100% / 125% / 150% / 175% DPI 锐利零裁切
//   · 主视图 5 大黄金分区：渡光头部卡（双弧光褶 + 呼吸点 + 主开关）/ 模式三段胶囊 / TUN 与系统代理双独立磁贴 /
//     渡光面板 & 进阶面板（zashboard）双直达 / 紧凑底栏（切节点 › + 更多 ▾）
//   · 优先读本机助手 /api/switch 瞬间同步状态，助手离线自动回退直连内核 API + Windows WinInet 注册表
//   · 同步 data\settings.json 中的 V5 8 套无绿配色与明暗模式（默认 mist-atlas 雾紫晴图 + auto 跟随任务栏）
//   · 内置 --render-preview <out-dir> 离线高保真 GDI+ 渲染取证（不建托盘图标、不改系统状态）

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Net.Sockets;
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
[assembly: AssemblyVersion("5.0.0.0")]
[assembly: AssemblyFileVersion("5.0.0.0")]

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
        // dark | light | auto（auto 跟随任务栏深浅色；优先读 data\settings.json）
        public const string Theme = "auto";
        public const string DefaultPalette = "mist-atlas";

        public const int PollMs = 3000;          // 服务状态轮询间隔
        public const int ExitRefreshSec = 10;    // 出口与状态刷新间隔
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
        public static readonly string DoctorScript = Path.Combine(RootDir, @"scripts\doctor.ps1");
        public static readonly string UpdatePanelScript = Path.Combine(RootDir, @"scripts\update-panel.ps1");
        public static readonly string CustomNodeScript = Path.Combine(RootDir, @"scripts\custom-node.ps1");
        public static readonly string HelperCli = Path.Combine(RootDir, @"bin\kit.exe");
        public static readonly string HelperEndpointFile = Path.Combine(RootDir, @"data\endpoint.json");
        public static readonly string HelperTokenFile = Path.Combine(RootDir, @"data\token");
        public static readonly string HelperSettingsFile = Path.Combine(RootDir, @"data\settings.json");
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
        static int Main(string[] args)
        {
            string previewDir = ParseRenderPreviewArg(args);
            if (previewDir != null)
            {
                try
                {
                    Application.EnableVisualStyles();
                    Application.SetCompatibleTextRenderingDefault(false);
                    PreviewRenderer.RenderAll(previewDir);
                    return 0;
                }
                catch (Exception ex)
                {
                    try { Console.Error.WriteLine(ex.ToString()); } catch { }
                    return 1;
                }
            }

            bool created;
            using (Mutex mutex = new Mutex(true, @"Local\mihomo-tray-manager", out created))
            {
                if (!created) return 0; // 已有实例在运行

                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e) { Log(e.Exception); };
                AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs e) { Log(e.ExceptionObject as Exception); };

                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new TrayApp());
                GC.KeepAlive(mutex);
            }
            return 0;
        }

        static string ParseRenderPreviewArg(string[] args)
        {
            if (args == null) return null;
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (string.Equals(a, "--render-preview", StringComparison.OrdinalIgnoreCase))
                {
                    if (i + 1 < args.Length && !string.IsNullOrEmpty(args[i + 1])) return args[i + 1];
                    return Path.Combine(Path.GetTempPath(), "mihomo-tray-preview");
                }
                if (a != null && a.StartsWith("--render-preview=", StringComparison.OrdinalIgnoreCase))
                    return a.Substring("--render-preview=".Length);
            }
            return null;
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

    // 写操作与后台 GET 刷新代次门控：写操作开始/结束双向递增代次并在执行期内拦截一切 GET 覆盖
    sealed class RefreshGate
    {
        int stateGen;
        int mutatingCount;
        int writeSeq;        // 每个写操作开始时分配的递增票号
        int contendedSeq;    // 最近一次发生并发写入时的票号：票号不大于它的写操作都与别人重叠过

        public int StateGen { get { return stateGen; } }
        public int MutatingCount { get { return mutatingCount; } }
        public int ActiveMutations { get { return mutatingCount; } }

        public int BeginMutation()
        {
            writeSeq++;
            if (mutatingCount > 0) contendedSeq = writeSeq; // 与在途写操作重叠：双方的 POST 快照都不可信
            mutatingCount++;
            return ++stateGen;
        }

        // 开始一个会返回完整状态快照的写操作，返回票号
        public int BeginWrite()
        {
            BeginMutation();
            return writeSeq;
        }

        // 结束写操作；仅当整个生命周期内没有任何并发写入（结束后 ActiveMutations == 0）时返回 true，
        // 调用方才可应用自己的 POST 快照，否则一律收口走单次权威刷新，杜绝乱序覆盖新状态
        public bool FinishWrite(int ticket)
        {
            EndMutation();
            return mutatingCount == 0 && ticket > contendedSeq;
        }

        public int EndMutation()
        {
            if (mutatingCount > 0) mutatingCount--;
            return ++stateGen;
        }

        public int CaptureForRefresh() { return stateGen; }

        public bool CanApplyRefresh(int genAtStart)
        {
            return mutatingCount == 0 && genAtStart == stateGen;
        }
    }

    // ═══════════════════════════ 托盘主体 ═══════════════════════════
    sealed class TrayApp : ApplicationContext
    {
        readonly NotifyIcon tray = new NotifyIcon();
        readonly PopupMenu menu = new PopupMenu();
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();

        KitUpdate kitUpdate;     // 更新中心现在的情况；助手没在运行为 null
        int helperMisses;        // 更新途中连着几次没问到助手
        DateTime helperAt = DateTime.MinValue;
        DateTime quotaAt = DateTime.MinValue;

        SubscriptionStatus sub;  // 主订阅流量（内核回退路径用）
        string helperQuotaHint;  // 助手 /api/quota 拿到的简短余量提示
        Tone helperQuotaTone = Tone.Dim;
        bool subMode;            // config\private\subscription.txt 里有订阅链接

        Icon iconOn, iconOff;
        ServiceState state = ServiceState.Unknown;
        ServiceState stable = ServiceState.Unknown;
        bool kernelRunning;      // 助手 /api/switch 或服务显示内核在运行
        bool helperOnline;       // 最近一次 /api/switch 成功连上本机助手
        bool proxyOn;            // 代理是否激活（mode != direct && (tun || sysProxy)）
        bool tunOn;
        bool sysProxyOn;
        bool canSysProxy = true;
        string otherProxy;
        bool hasLiveSnapshot;    // 至少读完过一次状态（防止长期卡在「正在读取出口」）

        bool busy;
        string busyText;
        bool tunBusy;
        bool sysBusy;
        bool modeBusy;
        readonly object switchLock = new object(); // 主开关 / TUN / 系统代理 / 模式 / DNS 覆写等写操作的串行锁

        string exitName;
        string exitRaw;
        int exitDelay = -1;
        string mode;             // rule / global / direct
        string dnsState;         // on / off / custom / missing
        ProxySnapshot proxies;
        string activeGroup;      // 钻入节点视图当前选中的策略组
        bool moreExpanded;       // 底栏「更多」原地内联抽屉展开态
        bool updateExpanded;     // 有新版条原地内联操作展开态
        CockpitView viewMode = CockpitView.Main;

        DateTime exitAt = DateTime.MinValue;
        int fetching;
        readonly RefreshGate gate = new RefreshGate();
        bool refreshPending;     // 刷新进行中或写操作期间收到请求不丢弃，待完成后自动补跑一次
        bool refreshPendingQuota;
        bool testing;
        bool cleaned;

        public TrayApp()
        {
            subMode = SubscriptionMeta.HasSubscription();
            WireMenuActions();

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
            RefreshState(true);
            UpdateUi();
        }

        void WireMenuActions()
        {
            menu.OnToggleProxy = ToggleProxy;
            menu.OnSetMode = SetMode;
            menu.OnToggleTun = ToggleTun;
            menu.OnToggleSysProxy = ToggleSystemProxy;
            menu.OnOpenHome = OpenHomeOrPanel;
            menu.OnOpenPanel = OpenPanel;
            menu.OnToggleMore = ToggleMore;
            menu.OnOpenNodes = OpenNodesView;
            menu.OnBackToMain = BackToMainView;
            menu.OnPickGroup = PickGroup;
            menu.OnSelectNode = SelectNode;
            menu.OnTestGroup = TestGroup;
            menu.OnToggleDns = ToggleDns;
            menu.OnRestart = DoRestart;
            menu.OnOpenImport = OpenImport;
            menu.OnOpenCustomNodes = OpenCustomNodes;
            menu.OnOpenUpdates = OpenUpdates;
            menu.OnOpenRescue = OpenRescue;
            menu.OnOpenReport = OpenReport;
            menu.OnExitApp = ExitApp;
            menu.OnToggleUpdate = ToggleUpdateExpanded;
            menu.OnUpdateApply = ApplyUpdate;
            menu.OnUpdateSnooze = delegate { PutOffUpdates("/api/updates/snooze"); };
            menu.OnUpdateSkip = delegate { PutOffUpdates("/api/updates/skip"); };
            menu.OnMenuClosed = delegate
            {
                // 下次打开恢复简洁主视图，避免停留在展开抽屉或深层列表
                viewMode = CockpitView.Main;
                moreExpanded = false;
                updateExpanded = false;
            };
        }

        // ── 状态轮询与助手优先读取 ─────────────────────────────────
        void Poll()
        {
            ServiceState s = ServiceOps.Query();
            if (s != state)
            {
                state = s;
                OnStateChanged();
            }
            if ((DateTime.UtcNow - exitAt).TotalSeconds >= Config.ExitRefreshSec)
                RefreshState(false);
            // 正在更新时勤看一眼，换好了马上告诉用户
            if ((DateTime.UtcNow - helperAt).TotalSeconds >= (kitUpdate != null && kitUpdate.Busy ? 3 : Config.HelperRefreshSec))
                RefreshHelperUpdate();
        }

        void RefreshHelperUpdate()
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
            bool now = u != null && (u.Notify || u.Busy || u.Restore);
            KitUpdate was = kitUpdate;
            // 换内核时助手可能忙得没来得及回：别当成更新结束了
            if (u == null && was != null && was.Busy && helperMisses++ < 10) return;
            helperMisses = 0;
            kitUpdate = u;
            if (u != null && was != null && was.Busy && !u.Busy)
            {
                string title, text;
                if (u.Result(was.Component, out title, out text)) Balloon(title, text, u.LastOk(was.Component) ? ToolTipIcon.Info : ToolTipIcon.Warning);
            }
            // 新版提示严格保持在操控舱单窗内联展示，不弹外部气泡
            if (!now) updateExpanded = false;
            UpdateUi();
        }

        // 只有一样要更新就直接更新；好几样一起来就打开更新中心，让用户看清楚再逐个点
        void ApplyUpdate()
        {
            KitUpdate u = kitUpdate;
            if (u == null || u.Restore || u.Items.Count != 1) { OpenUpdates(); return; }
            string text = u.Component == "kernel"
                ? "下载和预检时照常上网。随后 Windows 会问一次要不要允许，点「是」；换的几秒会断一下网，起不来会自动换回旧内核"
                : u.Component == "kit" ? "一般一两分钟，好了托盘会自己换成新的" : "上网不受影响";
            HelperPost("/api/updates/apply", KitUpdate.Ask(u.Component, u.Component == "kernel" ? u.Latest : null), "正在更新" + u.Name, text);
        }

        void PutOffUpdates(string path)
        {
            KitUpdate u = kitUpdate;
            if (u == null) return;
            updateExpanded = false;
            foreach (KeyValuePair<string, string> it in u.Items)
                HelperPost(path, KitUpdate.Ask(it.Key, path.EndsWith("skip", StringComparison.Ordinal) ? it.Value : null), null, null);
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
                    RefreshHelperUpdate();
                });
            });
        }

        void OnStateChanged()
        {
            if (!busy && (state == ServiceState.Running || state == ServiceState.Stopped))
            {
                if (stable != ServiceState.Unknown && stable != state) NotifyStable(state);
                stable = state;
            }
            if (state != ServiceState.Running && !helperOnline)
            {
                kernelRunning = false;
                proxyOn = false;
                tunOn = false;
                exitName = null;
                exitRaw = null;
                exitDelay = -1;
                mode = null;
                sub = null;
                proxies = null;
            }
            exitAt = DateTime.MinValue;
            UpdateUi();
        }

        void NotifyStable(ServiceState s)
        {
            if (s == ServiceState.Running) Balloon("mihomo 已启动", "代理内核运行中", ToolTipIcon.Info);
            else Balloon("mihomo 已停止", "已切换为完全直连", ToolTipIcon.Info);
        }

        // 写操作收口：单次权威复查（仍有写入在途时只登记待补刷，由最后一个写操作结束后统一执行）
        void RefreshNow()
        {
            exitAt = DateTime.MinValue;
            RefreshState(false);
        }

        // 优先读助手 /api/switch + /api/groups + /api/quota；助手离线自动回退内核 API + 本机系统代理
        void RefreshState(bool includeQuota)
        {
            if (gate.MutatingCount > 0)
            {
                refreshPending = true;
                if (includeQuota) refreshPendingQuota = true;
                return;
            }
            if (Interlocked.CompareExchange(ref fetching, 1, 0) != 0)
            {
                refreshPending = true;
                if (includeQuota) refreshPendingQuota = true;
                return;
            }
            int genAtStart = gate.CaptureForRefresh();
            exitAt = DateTime.UtcNow;
            bool wantSub = subMode;
            bool wantQuota = includeQuota || (DateTime.UtcNow - quotaAt).TotalSeconds >= 30;
            bool svcRunning = state == ServiceState.Running;

            ThreadPool.QueueUserWorkItem(delegate
            {
                bool gotHelper = false;
                KitSwitchState hSwitch = null;
                ProxySnapshot hGroups = null;
                string hQuotaHint = null;
                Tone hQuotaTone = Tone.Dim;
                bool quotaChecked = false;

                // 路径 1：本机助手（优先瞬间发布 /api/switch 核心状态，随后再补刷分组与余量）
                try
                {
                    hSwitch = KitHelper.GetSwitch();
                    if (hSwitch != null)
                    {
                        gotHelper = true;
                        KitSwitchState swFirst = hSwitch;
                        Post(delegate
                        {
                            if (!gate.CanApplyRefresh(genAtStart)) return;
                            hasLiveSnapshot = true;
                            helperOnline = true;
                            ApplySwitchState(swFirst);
                            UpdateUi();
                        });
                        if (hSwitch.Running)
                        {
                            try { hGroups = KitHelper.GetGroups(); } catch { hGroups = null; }
                        }
                        if (wantQuota)
                        {
                            quotaChecked = true;
                            try { hQuotaHint = KitHelper.GetQuotaHint(out hQuotaTone); } catch { hQuotaHint = null; }
                        }
                    }
                }
                catch { gotHelper = false; }

                // 路径 2：助手离线，自动回退内核 API + Windows WinInet 注册表
                string fbExit = null, fbMode = null, fbDns = null, fbOtherProxy = null;
                ProxySnapshot fbSnap = null;
                SubscriptionStatus fbSub = null;
                bool fbKernelUp = false, fbTun = false, fbSys = false;
                if (!gotHelper)
                {
                    fbDns = DnsOverride.ReadState();
                    if (svcRunning || state == ServiceState.Missing || state == ServiceState.Unknown)
                    {
                        List<string> hops = new List<string>();
                        try
                        {
                            fbExit = MihomoApi.ResolveExit(out fbMode, hops);
                            fbKernelUp = true;
                            fbTun = !MihomoApi.TunOff;
                        }
                        catch { fbKernelUp = false; }
                        if (fbKernelUp)
                        {
                            try { fbSnap = MihomoApi.Snapshot(); } catch { fbSnap = null; }
                            if (wantSub) { try { fbSub = MihomoApi.Provider(Config.SubscriptionProvider); } catch { fbSub = null; } }
                        }
                    }
                    if (!fbKernelUp) MihomoApi.InvalidateLiveMixedPort();
                    int mixedPort = MihomoApi.ResolveMixedPort(fbKernelUp, MihomoApi.LiveMixedPort, Config.ConfigFile);
                    bool sysEn; string curSys; string sysReadErr;
                    if (WinSysProxy.TryReadServer(out sysEn, out curSys, out sysReadErr) && sysEn)
                    {
                        fbSys = WinSysProxy.MatchesOurProxy(curSys, mixedPort);
                        if (!fbSys && !string.IsNullOrEmpty(curSys)) fbOtherProxy = curSys;
                    }
                }

                Post(delegate
                {
                    Interlocked.Exchange(ref fetching, 0);
                    if (gate.MutatingCount > 0)
                    {
                        // 写操作仍在进行中：丢弃旧快照并登记待补刷
                        refreshPending = true;
                        if (wantQuota) refreshPendingQuota = true;
                        return;
                    }
                    if (gate.CanApplyRefresh(genAtStart))
                    {
                        hasLiveSnapshot = true;
                        if (gotHelper)
                        {
                            helperOnline = true;
                            ApplySwitchState(hSwitch);
                            if (hGroups != null) ApplySnapshot(hGroups);
                            else if (!hSwitch.Running) proxies = null;
                            if (quotaChecked)
                            {
                                quotaAt = DateTime.UtcNow;
                                helperQuotaHint = hQuotaHint;
                                helperQuotaTone = hQuotaTone;
                            }
                        }
                        else
                        {
                            helperOnline = false;
                            dnsState = fbDns;
                            sysProxyOn = fbSys;
                            canSysProxy = true;
                            otherProxy = fbOtherProxy;
                            kernelRunning = fbKernelUp;
                            if (fbKernelUp)
                            {
                                tunOn = fbTun;
                                mode = string.IsNullOrEmpty(fbMode) ? "rule" : fbMode;
                                proxyOn = mode != "direct" && (tunOn || sysProxyOn);
                                exitRaw = fbExit;
                                exitName = MihomoApi.Friendly(fbExit);
                                sub = fbSub;
                                if (fbSnap != null)
                                {
                                    ApplySnapshot(fbSnap);
                                    exitDelay = exitRaw != null ? fbSnap.Delay(exitRaw) : -1;
                                }
                                else exitDelay = -1;
                            }
                            else
                            {
                                tunOn = false;
                                proxyOn = false;
                                mode = null;
                                exitName = null;
                                exitRaw = null;
                                exitDelay = -1;
                                proxies = null;
                                if (state == ServiceState.Running)
                                    exitAt = DateTime.UtcNow.AddSeconds(2 - Config.ExitRefreshSec); // 内核刚起时 2 秒重试
                            }
                        }
                        UpdateUi();
                    }
                    if (refreshPending && gate.MutatingCount == 0)
                    {
                        bool rq = refreshPendingQuota;
                        refreshPending = false;
                        refreshPendingQuota = false;
                        RefreshState(rq);
                    }
                });
            });
        }

        void ApplySwitchState(KitSwitchState sw)
        {
            if (sw == null) return;
            kernelRunning = sw.Running;
            proxyOn = sw.On;
            tunOn = sw.Tun;
            sysProxyOn = sw.SystemProxy;
            canSysProxy = sw.CanSystem;
            otherProxy = sw.OtherProxy;
            mode = string.IsNullOrEmpty(sw.Mode) ? (sw.Running ? "rule" : null) : sw.Mode;
            if (!string.IsNullOrEmpty(sw.DnsGuard)) dnsState = sw.DnsGuard;
            else dnsState = DnsOverride.ReadState();

            if (sw.Running && !string.IsNullOrEmpty(sw.ExitNode))
            {
                exitRaw = sw.ExitNode;
                exitName = MihomoApi.Friendly(sw.ExitNode);
                exitDelay = sw.ExitDelay;
            }
            else if (sw.Running && mode == "direct")
            {
                exitRaw = "DIRECT";
                exitName = "直连";
                exitDelay = -1;
            }
            else
            {
                exitRaw = null;
                exitName = null;
                exitDelay = -1;
            }
        }

        void ApplySnapshot(ProxySnapshot snap)
        {
            proxies = snap;
            if (proxies == null) return;
            List<string> groups = proxies.SelectableGroups();
            if (groups.Count > 0 && (string.IsNullOrEmpty(activeGroup) || !groups.Contains(activeGroup)))
                activeGroup = groups[0];
        }

        // ── 构建视图模型并同步到 UI ──────────────────────────────
        void UpdateUi()
        {
            CockpitModel m = BuildModel();
            menu.UpdateModel(m);

            bool activeIcon = kernelRunning && proxyOn;
            Icon want = activeIcon ? iconOn : iconOff;
            if (want != null && tray.Icon != want) tray.Icon = want;

            string tip = "mihomo · " + (m.Pending ? m.ExitTitle : m.StatusText);
            if (m.Live && !string.IsNullOrEmpty(exitName)) tip += " · " + exitName;
            tray.Text = Truncate(tip, 63);
        }

        CockpitModel BuildModel()
        {
            CockpitModel m = new CockpitModel();
            bool running = kernelRunning || state == ServiceState.Running;
            bool starting = state == ServiceState.Starting;
            bool stopping = state == ServiceState.Stopping;
            bool isDirect = running && string.Equals(mode, "direct", StringComparison.OrdinalIgnoreCase);
            bool live = running && proxyOn && !isDirect && !busy;

            m.Running = running;
            m.Live = live;
            m.ProxyOn = (running && proxyOn) || starting;
            m.CanToggleProxy = !busy && (helperOnline || state != ServiceState.Missing);
            m.Mode = running ? (string.IsNullOrEmpty(mode) ? "rule" : mode) : null;
            m.ModeEnabled = running && !busy && !modeBusy;

            m.TunOn = running && tunOn;
            m.TunBusy = tunBusy;
            m.TunEnabled = !busy && !tunBusy && (helperOnline || state != ServiceState.Missing);

            m.SysProxyOn = sysProxyOn;
            m.SysProxyBusy = sysBusy;
            m.SysProxyEnabled = !busy && !sysBusy && canSysProxy && (helperOnline || state != ServiceState.Missing);

            m.HasHelperCli = File.Exists(Config.HelperCli);
            m.DnsState = dnsState;
            m.DnsEnabled = !busy;
            m.RestartEnabled = !busy && running;
            m.ActionsEnabled = !busy;

            // 状态文案与出口标题（杜绝长期卡在「正在读取出口」）
            if (busy)
            {
                m.Pending = true;
                m.StatusText = "处理中…";
                m.ExitTitle = busyText ?? "请稍候";
            }
            else if (starting)
            {
                m.Pending = true;
                m.StatusText = "启动中…";
                m.ExitTitle = "正在拉起内核";
            }
            else if (stopping)
            {
                m.Pending = true;
                m.StatusText = "停止中…";
                m.ExitTitle = "正在停止代理";
            }
            else if (!running && state == ServiceState.Missing && !helperOnline)
            {
                m.Pending = true;
                m.StatusText = "未安装服务";
                m.ExitTitle = "先运行 install.cmd";
            }
            else if (!running)
            {
                m.StatusText = "代理已关 · 直连";
                m.ExitTitle = "未开启代理";
            }
            else if (isDirect)
            {
                m.StatusText = "直连模式 · 绕过代理";
                m.ExitTitle = "全部直连";
            }
            else if (!proxyOn)
            {
                m.StatusText = "代理已关 · 直连";
                m.ExitTitle = "点击右侧开启";
            }
            else
            {
                string delayPart = exitDelay > 0 ? " · " + exitDelay + " ms" : exitDelay == 0 ? " · 超时" : "";
                m.StatusText = "运行中" + delayPart;
                string rawTitle = !string.IsNullOrEmpty(exitName) ? exitName : (!hasLiveSnapshot ? "读取出口…" : "已连接");
                m.ExitTitle = KitArt.SplitRegion(rawTitle, out m.ExitCode);
                if (m.ExitCode == null && exitRaw != null)
                {
                    string c;
                    KitArt.SplitRegion(exitRaw, out c);
                    m.ExitCode = c;
                }
            }

            // 底栏订阅余量简短提示
            if (!string.IsNullOrEmpty(helperQuotaHint))
            {
                m.QuotaHint = helperQuotaHint;
                m.QuotaTone = helperQuotaTone;
            }
            else if (sub != null && sub.HasUsage)
            {
                m.QuotaHint = CompactQuota(sub);
                m.QuotaTone = SubUsage.HintTone(sub, DateTime.Now);
            }

            // 新版提示（单窗内联展开，不弹外部飘窗）
            if (kitUpdate != null && (kitUpdate.Notify || kitUpdate.Busy || kitUpdate.Restore))
            {
                m.UpdateNotify = true;
                m.UpdateText = kitUpdate.Text;
                m.UpdateMany = kitUpdate.Restore || kitUpdate.Items.Count > 1;
                m.UpdateCanSkip = kitUpdate.Items.Count > 0;
                m.UpdateBusy = kitUpdate.Busy;
                m.UpdateExpanded = updateExpanded;
            }

            m.MoreExpanded = moreExpanded;
            m.View = viewMode;
            m.Testing = testing;

            // 钻入节点视图数据
            if (proxies != null)
            {
                m.Groups = proxies.SelectableGroups();
                if (m.Groups.Count > 0)
                {
                    if (string.IsNullOrEmpty(activeGroup) || !m.Groups.Contains(activeGroup))
                        activeGroup = m.Groups[0];
                    m.ActiveGroup = activeGroup;
                    ProxyGroupInfo g = proxies.Group(activeGroup);
                    if (g != null)
                    {
                        foreach (string n in g.All)
                        {
                            NodeItem item = new NodeItem();
                            item.RawName = n;
                            item.DisplayName = KitArt.SplitRegion(MihomoApi.Friendly(n), out item.Code);
                            item.Selected = string.Equals(n, g.Now, StringComparison.Ordinal);
                            ProxyGroupInfo inner = proxies.Group(n);
                            if (inner != null)
                            {
                                item.IsGroup = true;
                                item.SubNow = KitArt.SplitRegion(MihomoApi.Friendly(inner.Now), out item.SubCode);
                                item.Delay = -1;
                            }
                            else
                            {
                                item.Delay = proxies.Delay(n);
                            }
                            m.Nodes.Add(item);
                        }
                    }
                }
            }
            return m;
        }

        static string CompactQuota(SubscriptionStatus s)
        {
            if (s == null || !s.HasUsage) return null;
            if (s.Total <= 0) return "已用 " + ShortBytes(s.Used);
            if (s.Used >= s.Total) return "已用完";
            return "剩 " + ShortBytes(s.Total - s.Used);
        }

        internal static string ShortBytes(double b)
        {
            if (b < 0) b = 0;
            if (b >= 1e12) return (b / 1e12).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + "T";
            if (b >= 1e9) return (b / 1e9).ToString(b >= 100e9 ? "0" : "0.0", System.Globalization.CultureInfo.InvariantCulture) + "G";
            if (b >= 1e6) return (b / 1e6).ToString("0", System.Globalization.CultureInfo.InvariantCulture) + "M";
            return "0G";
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
            if (s == null || s.Length <= max) return s ?? "";
            int cut = max - 1;
            if (char.IsHighSurrogate(s[cut - 1])) cut--;
            return s.Substring(0, cut) + "…";
        }

        // ── 托盘鼠标交互 ─────────────────────────────────────────
        void OnTrayMouseUp(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Right) return;
            dnsState = DnsOverride.ReadState();
            subMode = SubscriptionMeta.HasSubscription();
            viewMode = CockpitView.Main;
            moreExpanded = false;
            updateExpanded = false;

            // 每次弹出同步 data\settings.json 里的 V5 配色与明暗
            TrayTheme theme = TrayTheme.LoadCurrent();
            ServiceState s = ServiceOps.Query();
            if (s != state) state = s;
            UpdateUi();
            menu.ShowAt(Cursor.Position, theme);
            RefreshState(true);
        }

        void OnTrayDoubleClick(object sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            OpenHomeOrPanel();
        }

        // ── 导航与视图切换（全部在单窗原地完成） ──────────────────
        void ToggleMore()
        {
            moreExpanded = !moreExpanded;
            if (moreExpanded) updateExpanded = false; // 与新版展开区互斥，防止低高度溢出
            menu.ResetMoreScroll();
            UpdateUi();
        }

        void ToggleUpdateExpanded()
        {
            updateExpanded = !updateExpanded;
            if (updateExpanded) moreExpanded = false; // 与更多抽屉互斥，防止低高度溢出
            UpdateUi();
        }

        void OpenNodesView()
        {
            viewMode = CockpitView.Nodes;
            moreExpanded = false;
            UpdateUi();
            if (proxies == null) RefreshState(false);
        }

        void BackToMainView()
        {
            viewMode = CockpitView.Main;
            UpdateUi();
        }

        void PickGroup(string group)
        {
            if (string.IsNullOrEmpty(group) || group == activeGroup) return;
            activeGroup = group;
            menu.ResetNodeScroll();
            UpdateUi();
        }

        // ── 主开关 / 模式 / 独立 TUN / 独立系统代理 ──────────────
        static bool WaitKernelConfigs(out Dictionary<string, object> cfg)
        {
            cfg = null;
            for (int i = 0; i < 20; i++)
            {
                try
                {
                    cfg = MihomoApi.GetConfigs();
                    if (cfg != null) return true;
                }
                catch { }
                Thread.Sleep(250);
            }
            return false;
        }

        // N4：写入系统代理前必须确认内核已就绪并读到实盘 mixed-port；独立系统代理开关与主开关 TUN 失败回退共用此处，
        // 无法确认运行端口时立即抛错中止，绝不回退磁盘配置或默认 7897
        static int RequireLiveMixedPort()
        {
            Dictionary<string, object> readyCfg;
            bool ready = WaitKernelConfigs(out readyCfg);
            int livePort;
            string portErr = MihomoApi.CheckLiveMixedPort(ready, readyCfg, out livePort);
            if (portErr != null) throw new InvalidOperationException(portErr);
            return livePort;
        }

        void ToggleProxy()
        {
            if (busy) return;
            bool wantOn = !(kernelRunning && proxyOn);
            int ticket = gate.BeginWrite();
            busy = true;
            busyText = wantOn ? "正在开启代理…" : "正在关闭代理…";
            bool tryHelper = helperOnline;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                KitSwitchState next = null;
                string err = null;
                bool usedHelper = false;
                bool helperLost = false;
                bool fbUpdated = false;
                bool fbKernel = false, fbTun = false, fbSys = false, fbProxyOn = false;
                string fbMode = null;

                lock (switchLock) // 影响代理整体状态的写操作在工作线程上串行执行，杜绝并发 POST 乱序
                {
                    if (tryHelper)
                    {
                        try
                        {
                            Dictionary<string, object> payload = new Dictionary<string, object>();
                            payload["on"] = wantOn;
                            next = KitHelper.PostSwitch(payload);
                            usedHelper = true; // PostSwitch 成功必带有效完整快照；空响应会抛 ApiAmbiguousException，绝不误入离线写
                        }
                        catch (Exception ex)
                        {
                            ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                            if (kind == ApiErrorKind.Unreachable) helperLost = true;
                            else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "代理切换结果未确认，正在复查最新状态";
                            else err = ex.Message;
                        }
                    }

                    if (!usedHelper && err == null)
                    {
                        try
                        {
                            if (wantOn)
                            {
                                // 助手离线且有效代理为关（含内核在跑但 TUN/系统代理均关或直连）：开启服务并恢复接管
                                if (ServiceOps.Query() != ServiceState.Running)
                                {
                                    string startErr = ServiceOps.Start();
                                    if (startErr != null) throw new InvalidOperationException(startErr);
                                }
                                Dictionary<string, object> cfg;
                                if (!WaitKernelConfigs(out cfg))
                                    throw new InvalidOperationException("内核已启动但控制接口暂未就绪，请稍候重试");

                                string curMode = MihomoApi.Str(cfg, "mode").ToLowerInvariant();
                                if (curMode == "direct")
                                {
                                    MihomoApi.PatchConfigs("{\"mode\":\"rule\"}");
                                    curMode = "rule";
                                }
                                if (string.IsNullOrEmpty(curMode)) curMode = "rule";

                                // 优先恢复 TUN 并读回核验；若无权限开 TUN 再安全回退系统代理
                                bool tunNow = MihomoApi.ReadTunEnabled(cfg);
                                if (!tunNow)
                                {
                                    try { MihomoApi.PatchConfigs("{\"tun\":{\"enable\":true}}"); } catch { }
                                    Dictionary<string, object> afterCfg = MihomoApi.GetConfigs();
                                    tunNow = MihomoApi.ReadTunEnabled(afterCfg);
                                    cfg = afterCfg;
                                }
                                bool sysNow;
                                if (tunNow)
                                {
                                    int shownPort = MihomoApi.Int(cfg, "mixed-port", 0);
                                    if (shownPort < 1 || shownPort > 65535) shownPort = MihomoApi.ReadEffectiveMixedPort();
                                    sysNow = WinSysProxy.IsOurs(shownPort); // 只读展示，不写入
                                    WinSysProxy.FlushDns();
                                }
                                else
                                {
                                    // TUN 开不了→回退系统代理：与独立系统代理开关完全一致，先确认实盘 mixed-port 再写
                                    int livePort;
                                    try { livePort = RequireLiveMixedPort(); }
                                    catch (InvalidOperationException pex) { throw new InvalidOperationException("未能开启 TUN，且" + pex.Message); }
                                    sysNow = WinSysProxy.IsOurs(livePort);
                                    if (!sysNow)
                                    {
                                        string sysErr = WinSysProxy.ToggleSafe(true, livePort);
                                        if (sysErr != null)
                                            throw new InvalidOperationException("未能开启 TUN，且" + sysErr);
                                        sysNow = WinSysProxy.IsOurs(livePort);
                                        if (!sysNow)
                                            throw new InvalidOperationException("未能开启 TUN 或系统代理");
                                    }
                                }
                                fbUpdated = true;
                                fbKernel = true;
                                fbTun = tunNow;
                                fbSys = sysNow;
                                fbMode = curMode;
                                fbProxyOn = curMode != "direct" && (tunNow || sysNow);
                            }
                            else
                            {
                                // 明确关闭代理并停止服务前，先安全撤销本套件系统代理并回读确认；清理失败则中止停服！
                                string clearErr;
                                if (!WinSysProxy.TryClearIfOurs(MihomoApi.ReadEffectiveMixedPort(), out clearErr))
                                    throw new InvalidOperationException(clearErr);
                                try { MihomoApi.PatchConfigs("{\"tun\":{\"enable\":false}}"); } catch { }
                                string stopErr = ServiceOps.Stop();
                                if (stopErr != null) throw new InvalidOperationException(stopErr);
                                MihomoApi.InvalidateLiveMixedPort();
                                fbUpdated = true;
                                fbKernel = false;
                                fbTun = false;
                                fbSys = false;
                                fbProxyOn = false;
                                fbMode = null;
                            }
                        }
                        catch (Exception ex) { err = ex.Message; }
                    }
                }

                Post(delegate
                {
                    busy = false;
                    busyText = null;
                    bool exclusive = gate.FinishWrite(ticket);
                    if (helperLost) helperOnline = false;
                    ServiceState curSvc = ServiceOps.Query();
                    state = curSvc;
                    if (curSvc == ServiceState.Running || curSvc == ServiceState.Stopped) stable = curSvc;

                    if (next != null) { if (exclusive) ApplySwitchState(next); }
                    else if (fbUpdated)
                    {
                        if (exclusive)
                        {
                            kernelRunning = fbKernel;
                            tunOn = fbTun;
                            sysProxyOn = fbSys;
                            proxyOn = fbProxyOn;
                            mode = fbMode;
                            if (!fbKernel) { exitName = null; exitRaw = null; exitDelay = -1; proxies = null; }
                        }
                    }
                    else if (err != null) Balloon("代理切换未完成", err, ToolTipIcon.Warning);

                    UpdateUi();
                    RefreshNow();
                });
            });
        }

        void ToggleTun()
        {
            if (busy || tunBusy) return;
            bool want = !(kernelRunning && tunOn);
            int ticket = gate.BeginWrite();
            tunBusy = true;
            bool tryHelper = helperOnline;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                KitSwitchState next = null;
                string err = null;
                bool usedHelper = false;
                bool helperLost = false;
                lock (switchLock) // 影响代理整体状态的写操作在工作线程上串行执行，杜绝并发 POST 乱序
                {
                    if (tryHelper)
                    {
                        try
                        {
                            Dictionary<string, object> payload = new Dictionary<string, object>();
                            payload["tun"] = want;
                            next = KitHelper.PostSwitch(payload);
                            usedHelper = true; // PostSwitch 成功必带有效完整快照；空响应会抛 ApiAmbiguousException，绝不误入离线写
                        }
                        catch (Exception ex)
                        {
                            ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                            if (kind == ApiErrorKind.Unreachable) helperLost = true;
                            else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "TUN 切换结果未确认，正在复查最新状态";
                            else err = ex.Message;
                        }
                    }
                    if (!usedHelper && err == null)
                    {
                        try
                        {
                            if (want && ServiceOps.Query() != ServiceState.Running)
                            {
                                string startErr = ServiceOps.Start();
                                if (startErr != null) throw new InvalidOperationException(startErr);
                                Dictionary<string, object> readyCfg;
                                if (!WaitKernelConfigs(out readyCfg))
                                    throw new InvalidOperationException("内核已启动但控制接口暂未就绪");
                            }
                            MihomoApi.PatchConfigs("{\"tun\":{\"enable\":" + (want ? "true" : "false") + "}}");
                            Dictionary<string, object> checkCfg = MihomoApi.GetConfigs();
                            if (MihomoApi.ReadTunEnabled(checkCfg) != want)
                                throw new InvalidOperationException(want ? "内核没能开启 TUN，多半未以系统服务运行" : "内核没能关闭 TUN");
                            WinSysProxy.FlushDns();
                        }
                        catch (Exception ex) { err = ex.Message; }
                    }
                }

                Post(delegate
                {
                    tunBusy = false;
                    bool exclusive = gate.FinishWrite(ticket);
                    if (helperLost) helperOnline = false;
                    if (next != null) { if (exclusive) ApplySwitchState(next); }
                    else if (err != null) Balloon("TUN 切换未完成", err, ToolTipIcon.Warning);
                    else if (exclusive)
                    {
                        tunOn = want;
                        if (want) kernelRunning = true;
                        proxyOn = kernelRunning && mode != "direct" && (tunOn || sysProxyOn);
                    }
                    UpdateUi();
                    RefreshNow();
                });
            });
        }

        void ToggleSystemProxy()
        {
            if (busy || sysBusy) return;
            bool want = !sysProxyOn;
            int ticket = gate.BeginWrite();
            sysBusy = true;
            bool tryHelper = helperOnline;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                KitSwitchState next = null;
                string err = null;
                bool usedHelper = false;
                bool helperLost = false;
                lock (switchLock) // 影响代理整体状态的写操作在工作线程上串行执行，杜绝并发 POST 乱序
                {
                    if (tryHelper)
                    {
                        try
                        {
                            Dictionary<string, object> payload = new Dictionary<string, object>();
                            payload["system_proxy"] = want;
                            next = KitHelper.PostSwitch(payload);
                            usedHelper = true; // PostSwitch 成功必带有效完整快照；空响应会抛 ApiAmbiguousException，绝不误入离线写
                        }
                        catch (Exception ex)
                        {
                            ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                            if (kind == ApiErrorKind.Unreachable) helperLost = true;
                            else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "系统代理切换结果未确认，正在复查最新状态";
                            else err = ex.Message;
                        }
                    }
                    if (!usedHelper && err == null)
                    {
                        try
                        {
                            if (want)
                            {
                                int prePort = MihomoApi.ReadEffectiveMixedPort();
                                bool preEn; string preSrv; string preReadErr;
                                bool preOk = WinSysProxy.TryReadServer(out preEn, out preSrv, out preReadErr);
                                bool preWrite;
                                string preGuard = WinSysProxy.ValidateToggleChecked(preOk, preEn, preSrv, preReadErr, true, prePort, out preWrite);
                                if (preGuard != null) throw new InvalidOperationException(preGuard);
                                if (ServiceOps.Query() != ServiceState.Running)
                                {
                                    string startErr = ServiceOps.Start();
                                    if (startErr != null) throw new InvalidOperationException(startErr);
                                }
                                // 必须确认内核已就绪并读到实际代理端口，绝不把未经确认的端口写入 WinInet
                                int livePort = RequireLiveMixedPort();
                                string guardErr = WinSysProxy.ToggleSafe(true, livePort);
                                if (guardErr != null) throw new InvalidOperationException(guardErr);
                            }
                            else
                            {
                                int port = MihomoApi.ReadEffectiveMixedPort();
                                string guardErr = WinSysProxy.ToggleSafe(false, port);
                                if (guardErr != null) throw new InvalidOperationException(guardErr);
                            }
                        }
                        catch (Exception ex) { err = ex.Message; }
                    }
                }

                Post(delegate
                {
                    sysBusy = false;
                    bool exclusive = gate.FinishWrite(ticket);
                    if (helperLost) helperOnline = false;
                    if (next != null) { if (exclusive) ApplySwitchState(next); }
                    else if (err != null) Balloon("系统代理切换未完成", err, ToolTipIcon.Warning);
                    else if (exclusive)
                    {
                        sysProxyOn = want;
                        if (want) kernelRunning = true;
                        proxyOn = kernelRunning && mode != "direct" && (tunOn || sysProxyOn);
                    }
                    UpdateUi();
                    RefreshNow();
                });
            });
        }

        void SetMode(string m)
        {
            if (busy || modeBusy || !(kernelRunning || state == ServiceState.Running) || m == mode) return;
            if (m != "rule" && m != "global" && m != "direct") return;
            int ticket = gate.BeginWrite();
            modeBusy = true;
            bool tryHelper = helperOnline;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                KitSwitchState next = null;
                string err = null;
                bool usedHelper = false;
                bool helperLost = false;
                lock (switchLock) // 影响代理整体状态的写操作在工作线程上串行执行，杜绝并发 POST 乱序
                {
                    if (tryHelper)
                    {
                        try
                        {
                            Dictionary<string, object> payload = new Dictionary<string, object>();
                            payload["mode"] = m;
                            next = KitHelper.PostSwitch(payload);
                            usedHelper = true; // PostSwitch 成功必带有效完整快照；空响应会抛 ApiAmbiguousException，绝不误入离线写
                        }
                        catch (Exception ex)
                        {
                            ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                            if (kind == ApiErrorKind.Unreachable) helperLost = true;
                            else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "模式切换结果未确认，正在复查最新状态";
                            else err = ex.Message;
                        }
                    }
                    if (!usedHelper && err == null)
                    {
                        try
                        {
                            if (File.Exists(Config.ProxyModeScript))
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
                            else
                            {
                                MihomoApi.PatchConfigs("{\"mode\":\"" + m + "\"}");
                            }
                        }
                        catch (Exception ex) { err = ex.Message; }
                    }
                }

                Post(delegate
                {
                    modeBusy = false;
                    bool exclusive = gate.FinishWrite(ticket);
                    if (helperLost) helperOnline = false;
                    if (next != null) { if (exclusive) ApplySwitchState(next); }
                    else if (err == null) { if (exclusive) mode = m; }
                    else Balloon("模式没有切换", err, ToolTipIcon.Warning);
                    UpdateUi();
                    RefreshNow();
                });
            });
        }

        void SelectNode(string group, string node)
        {
            if (!(kernelRunning || state == ServiceState.Running)) return;
            gate.BeginMutation();
            // 乐观回切主视图，手感干脆
            if (proxies != null)
            {
                ProxyGroupInfo g = proxies.Group(group);
                if (g != null) g.Now = node;
            }
            viewMode = CockpitView.Main;
            bool tryHelper = helperOnline;
            UpdateUi();

            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                bool usedHelper = false;
                bool helperLost = false;
                if (tryHelper)
                {
                    try
                    {
                        KitHelper.SelectGroup(group, node);
                        usedHelper = true;
                    }
                    catch (Exception ex)
                    {
                        ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                        if (kind == ApiErrorKind.Unreachable) helperLost = true;
                        else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "节点切换结果未确认，正在复查最新状态";
                        else err = ex.Message;
                    }
                }
                if (!usedHelper && err == null)
                {
                    try { MihomoApi.Select(group, node); }
                    catch (Exception ex) { err = ex.Message; }
                }
                Post(delegate
                {
                    gate.EndMutation();
                    if (helperLost) helperOnline = false;
                    if (err != null) Balloon("没有切换成功", err, ToolTipIcon.Warning);
                    exitAt = DateTime.MinValue;
                    RefreshState(false);
                });
            });
        }

        void TestGroup(string group)
        {
            if (testing || !(kernelRunning || state == ServiceState.Running) || string.IsNullOrEmpty(group)) return;
            testing = true;
            bool tryHelper = helperOnline;
            UpdateUi();
            ThreadPool.QueueUserWorkItem(delegate
            {
                bool usedHelper = false;
                bool helperLost = false;
                bool stopFallback = false;
                if (tryHelper)
                {
                    try { KitHelper.TestGroup(group); usedHelper = true; }
                    catch (Exception ex)
                    {
                        if (MihomoApi.ClassifyError(ex) == ApiErrorKind.Unreachable) helperLost = true;
                        else stopFallback = true;
                    }
                }
                if (!usedHelper && !stopFallback)
                {
                    try { MihomoApi.TestGroupDelay(group); } catch { }
                }
                Post(delegate
                {
                    testing = false;
                    if (helperLost) helperOnline = false;
                    exitAt = DateTime.MinValue;
                    UpdateUi();
                    RefreshState(false);
                });
            });
        }

        // ── 服务启停与次级工具 ───────────────────────────────────
        void DoStart()   { RunService("启动中…", ServiceOps.Start, false); }
        void DoStop()
        {
            RunService("停止中…", delegate
            {
                string clearErr;
                if (!WinSysProxy.TryClearIfOurs(MihomoApi.ReadEffectiveMixedPort(), out clearErr))
                    return clearErr;
                string stopErr = ServiceOps.Stop();
                if (stopErr == null) MihomoApi.InvalidateLiveMixedPort();
                return stopErr;
            }, false);
        }
        void DoRestart() { RunService("重启中…", ServiceOps.Restart, true); }

        void RunService(string text, Func<string> op, bool isRestart)
        {
            if (busy) return;
            gate.BeginMutation();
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
                    gate.EndMutation();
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
                    if (state != ServiceState.Running) { kernelRunning = false; proxyOn = false; tunOn = false; exitName = null; proxies = null; }
                    exitAt = DateTime.MinValue;
                    UpdateUi();
                    RefreshState(false);
                });
            });
        }

        void ToggleDns()
        {
            if (busy) return;
            if (helperOnline && (dnsState == "on" || dnsState == "off"))
            {
                bool want = dnsState != "on";
                int ticket = gate.BeginWrite();
                busy = true;
                busyText = want ? "开启 DNS 覆写…" : "关闭 DNS 覆写…";
                UpdateUi();
                ThreadPool.QueueUserWorkItem(delegate
                {
                    KitSwitchState next = null;
                    string err = null;
                    bool helperLost = false;
                    lock (switchLock) // 与其他写操作串行，杜绝并发 POST 乱序
                    {
                        try
                        {
                            Dictionary<string, object> payload = new Dictionary<string, object>();
                            payload["dns_guard"] = want;
                            next = KitHelper.PostSwitch(payload);
                        }
                        catch (Exception ex)
                        {
                            ApiErrorKind kind = MihomoApi.ClassifyError(ex);
                            if (kind == ApiErrorKind.Unreachable) helperLost = true;
                            else if (kind == ApiErrorKind.Timeout || kind == ApiErrorKind.Ambiguous) err = "DNS 覆写切换结果未确认，正在复查最新状态";
                            else err = ex.Message;
                        }
                    }
                    Post(delegate
                    {
                        busy = false;
                        busyText = null;
                        bool exclusive = gate.FinishWrite(ticket);
                        if (helperLost)
                        {
                            helperOnline = false;
                            string fallbackTarget = want ? "on" : "off";
                            UpdateUi();
                            RunScriptWindow(Config.DnsOverrideScript, "-State " + fallbackTarget);
                            return;
                        }
                        if (next != null) { if (exclusive) ApplySwitchState(next); }
                        else if (err != null) Balloon("DNS 覆写未切换", err, ToolTipIcon.Warning);
                        UpdateUi();
                        RefreshNow();
                    });
                });
                return;
            }
            string target = dnsState == "on" ? "off" : dnsState == "off" ? "on" : "toggle";
            RunScriptWindow(Config.DnsOverrideScript, "-State " + target);
        }

        void OpenHomeOrPanel()
        {
            if (File.Exists(Config.HelperCli)) OpenHome();
            else OpenPanel();
        }

        void OpenHome() { OpenHelperPage(null); }

        // 更新中心在助手的页面里；没装助手的老用户还是用脚本更新面板
        void OpenUpdates()
        {
            if (File.Exists(Config.HelperCli)) OpenHelperPage("updates");
            else RunScriptWindow(Config.UpdatePanelScript, null);
        }

        // 急救与体检也在助手的页面里；没装助手就跑命令行版的诊断
        void OpenRescue()
        {
            if (File.Exists(Config.HelperCli)) OpenHelperPage("rescue");
            else RunScriptWindow(Config.DoctorScript, null);
        }

        void OpenHelperPage(string page)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(Config.HelperCli, page == null ? "open" : "open " + page);
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = Config.RootDir;
                using (Process.Start(psi)) { }
            }
            catch (Exception ex) { Balloon("打不开渡光面板", ex.Message, ToolTipIcon.Warning); }
        }

        void OpenPanel()
        {
            string url = null;
            if (helperOnline) { try { url = KitHelper.GetPanelUrl(); } catch { url = null; } }
            if (string.IsNullOrEmpty(url)) { try { url = PanelLink.ReadUrl(); } catch { } }
            string safeUrl;
            if (!PanelLink.TryGetSafeHttpUrl(url, out safeUrl))
            {
                Balloon("找不到有效的面板地址", "请检查桌面「" + Config.PanelShortcutName + "」或 config\\config.yaml", ToolTipIcon.Warning);
                return;
            }
            Launch(safeUrl, null, null);
        }

        void OpenImport() { RunScriptWindow(Config.ImportScript, null); }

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
                exitAt = DateTime.UtcNow.AddSeconds(5 - Config.ExitRefreshSec);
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

        void OpenReport()
        {
            if (!File.Exists(Config.StatusScript))
            {
                Balloon("找不到状态脚本", Config.StatusScript, ToolTipIcon.Warning);
                return;
            }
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

        void ExitApp() { ExitThread(); }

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
            tray.Icon = (kernelRunning && proxyOn) ? iconOn : iconOff;
            if (oldOn != null) oldOn.Dispose();
            if (oldOff != null) oldOff.Dispose();
        }

        void OnDisplayChanged(object sender, EventArgs e) { Post(LoadIcons); }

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
                tray.Visible = false;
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
                    if (sc.Status != ServiceControllerStatus.StopPending) sc.Stop();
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

        static void EnsureAutoStart()
        {
            int start = ReadStartType();
            if (start == 2 || start < 0) return;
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

    // ═══════════════════════════ Windows 系统代理回退 ═══════════════════════════
    static class WinSysProxy
    {
        const string InetKey = @"Software\Microsoft\Windows\CurrentVersion\Internet Settings";
        const string ProxyBypass = "localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>";

        // 明确区分「读取失败」vs「代理关闭/空」vs「套件代理」vs「第三方代理」，绝不把异常当空代理放行
        public static bool TryReadServer(out bool enabled, out string server, out string readErr)
        {
            enabled = false;
            server = "";
            readErr = null;
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(InetKey))
                {
                    if (k == null)
                    {
                        readErr = "无法打开系统代理注册表项";
                        return false;
                    }
                    object en = k.GetValue("ProxyEnable");
                    if (en == null)
                    {
                        enabled = false;
                        server = "";
                        return true;
                    }
                    if (!(en is int))
                    {
                        readErr = "系统代理 ProxyEnable 字段格式异常";
                        return false;
                    }
                    enabled = (int)en != 0;
                    if (!enabled)
                    {
                        server = "";
                        return true;
                    }
                    object srv = k.GetValue("ProxyServer");
                    server = srv == null ? "" : srv.ToString().Trim();
                    return true;
                }
            }
            catch (Exception ex)
            {
                readErr = "读取系统代理设置失败：" + ex.Message;
                return false;
            }
        }

        public static bool MatchesOurProxy(string currentServer, int mixedPort)
        {
            if (string.IsNullOrEmpty(currentServer)) return false;
            string cur = currentServer.Trim();
            if (cur.Length == 0) return false;
            string addr = "127.0.0.1:" + mixedPort;
            return string.Equals(cur, addr, StringComparison.OrdinalIgnoreCase) ||
                   string.Equals(cur, "http://" + addr, StringComparison.OrdinalIgnoreCase);
        }

        public static bool IsOurs(int mixedPort)
        {
            bool enabled; string cur; string readErr;
            return TryReadServer(out enabled, out cur, out readErr) && enabled && MatchesOurProxy(cur, mixedPort);
        }

        // 写注册表前的纯逻辑归属校验：绝不覆盖或清空第三方代理
        public static string ValidateToggle(bool wantOn, string currentServer, int mixedPort, out bool shouldWrite)
        {
            string cur = string.IsNullOrEmpty(currentServer) ? "" : currentServer.Trim();
            bool ours = MatchesOurProxy(cur, mixedPort);
            if (wantOn)
            {
                if (cur.Length == 0) { shouldWrite = true; return null; }
                if (ours) { shouldWrite = false; return null; }
                shouldWrite = false;
                return "当前由其他代理接管（" + cur + "），已保留原有代理设置";
            }
            if (cur.Length == 0) { shouldWrite = false; return null; }
            if (ours) { shouldWrite = true; return null; }
            shouldWrite = false;
            return "当前由其他代理接管（" + cur + "），未改动系统代理设置";
        }

        // 带读取状态校验的完整归属判定：读取失败或异常启用状态一律拒绝写入
        public static string ValidateToggleChecked(bool readOk, bool enabled, string currentServer, string readErr, bool wantOn, int mixedPort, out bool shouldWrite)
        {
            if (!readOk)
            {
                shouldWrite = false;
                return string.IsNullOrEmpty(readErr) ? "无法读取当前系统代理设置，已拒绝修改以免误伤原代理" : readErr;
            }
            string cur = enabled && !string.IsNullOrEmpty(currentServer) ? currentServer.Trim() : "";
            if (enabled && cur.Length == 0)
            {
                shouldWrite = false;
                return "系统代理处于异常启用状态，已拒绝修改原有代理设置";
            }
            return ValidateToggle(wantOn, cur, mixedPort, out shouldWrite);
        }

        public static string ToggleSafe(bool wantOn, int mixedPort)
        {
            // 实际写注册表前重新读取当前注册表代理并校验归属
            bool enabled; string cur; string readErr;
            bool readOk = TryReadServer(out enabled, out cur, out readErr);
            bool shouldWrite;
            string msg = ValidateToggleChecked(readOk, enabled, cur, readErr, wantOn, mixedPort, out shouldWrite);
            if (msg != null) return msg;
            if (!shouldWrite) return null;
            Set(wantOn ? ("127.0.0.1:" + mixedPort) : "");
            return null;
        }

        public static bool VerifyCleared(bool readOk, bool enabled, string server, string readErr, int mixedPort, out string err)
        {
            err = null;
            if (!readOk)
            {
                err = "无法确认系统代理是否已撤销，已中止停止内核：" + (readErr ?? "读取失败");
                return false;
            }
            if (enabled && MatchesOurProxy(server, mixedPort))
            {
                err = "系统代理仍指向本套件端口（" + server + "），已中止停止内核以免断网";
                return false;
            }
            return true;
        }

        // 停服前安全清理并回读确认：清理失败或仍指向本套件端口时返回 false 中止停服
        public static bool TryClearIfOurs(int mixedPort, out string err)
        {
            err = null;
            bool enabled; string cur; string readErr;
            if (!TryReadServer(out enabled, out cur, out readErr))
            {
                err = string.IsNullOrEmpty(readErr) ? "无法读取当前系统代理，已中止停止内核以免残留失效代理" : readErr;
                return false;
            }
            if (!enabled || !MatchesOurProxy(cur, mixedPort)) return true;

            try { Set(""); }
            catch (Exception ex)
            {
                err = "撤销本套件系统代理失败，已中止停止内核：" + ex.Message;
                return false;
            }

            bool afterEn; string afterSrv; string afterErr;
            bool afterOk = TryReadServer(out afterEn, out afterSrv, out afterErr);
            return VerifyCleared(afterOk, afterEn, afterSrv, afterErr, mixedPort, out err);
        }

        public static void Set(string addr)
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(InetKey, true))
            {
                if (k == null) throw new InvalidOperationException("打不开系统代理注册表项");
                if (!string.IsNullOrEmpty(addr))
                {
                    k.SetValue("ProxyServer", addr, RegistryValueKind.String);
                    k.SetValue("ProxyOverride", ProxyBypass, RegistryValueKind.String);
                    k.SetValue("ProxyEnable", 1, RegistryValueKind.DWord);
                }
                else
                {
                    k.SetValue("ProxyEnable", 0, RegistryValueKind.DWord);
                }
            }
            try
            {
                Native.InternetSetOptionW(IntPtr.Zero, 39 /* INTERNET_OPTION_SETTINGS_CHANGED */, IntPtr.Zero, 0);
                Native.InternetSetOptionW(IntPtr.Zero, 37 /* INTERNET_OPTION_REFRESH */, IntPtr.Zero, 0);
            }
            catch { }
        }

        public static void FlushDns()
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("ipconfig.exe", "/flushdns");
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                using (Process p = Process.Start(psi)) { if (p != null) p.WaitForExit(3000); }
            }
            catch { }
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

        internal static string ParseYamlScalar(string raw)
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
                string text = File.ReadAllText(configPath, Encoding.UTF8).Replace("\r\n", "\n").Replace('\r', '\n');
                Match mc = Regex.Match(text, @"(?m)^external-controller\s*:\s*([^\r\n]*)\r?$");
                if (mc.Success)
                {
                    string ctrl = ParseYamlScalar(mc.Groups[1].Value);
                    if (!string.IsNullOrEmpty(ctrl)) ep.Base = NormalizeControllerBase(ctrl);
                }
                Match ms = Regex.Match(text, @"(?m)^secret\s*:\s*([^\r\n]*)\r?$");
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

    enum ApiErrorKind { None, Unreachable, HttpRejected, Timeout, Ambiguous, Other }

    sealed class ApiHttpException : Exception
    {
        public readonly int StatusCode;
        public ApiHttpException(int statusCode, string message) : base(message) { StatusCode = statusCode; }
    }

    sealed class ApiUnreachableException : Exception
    {
        public ApiUnreachableException(string message, Exception inner) : base(message, inner) { }
    }

    sealed class ApiTimeoutException : Exception
    {
        public ApiTimeoutException(string message, Exception inner) : base(message, inner) { }
    }

    sealed class ApiAmbiguousException : Exception
    {
        public ApiAmbiguousException(string message) : base(message) { }
        public ApiAmbiguousException(string message, Exception inner) : base(message, inner) { }
    }

    static class MihomoApi
    {
        public static volatile bool TunOff;
        public static volatile int LiveMixedPort;

        static string matchGroup;
        static DateTime matchAt = DateTime.MinValue;

        public static void InvalidateLiveMixedPort() { LiveMixedPort = 0; }

        static bool HasConnectionRefusedSocketError(Exception ex)
        {
            for (Exception e = ex; e != null; e = e.InnerException)
            {
                SocketException se = e as SocketException;
                if (se != null && (se.SocketErrorCode == SocketError.ConnectionRefused ||
                                   se.SocketErrorCode == SocketError.HostNotFound ||
                                   se.SocketErrorCode == SocketError.HostUnreachable ||
                                   se.SocketErrorCode == SocketError.NetworkUnreachable))
                    return true;
            }
            return false;
        }

        static Exception WrapWebException(WebException ex)
        {
            HttpWebResponse r = ex.Response as HttpWebResponse;
            if (r != null)
            {
                string msg = "";
                try { using (StreamReader sr = new StreamReader(r.GetResponseStream(), Encoding.UTF8)) msg = sr.ReadToEnd(); } catch { }
                int code = (int)r.StatusCode;
                r.Close();
                string clean = ExtractErrorMessage(msg);
                return new ApiHttpException(code, clean.Length > 0 ? clean : "接口返回 " + code);
            }
            if (ex.Status == WebExceptionStatus.Timeout)
                return new ApiTimeoutException("请求超时，正在复查最新状态", ex);
            if (ex.Status == WebExceptionStatus.ConnectFailure ||
                ex.Status == WebExceptionStatus.NameResolutionFailure ||
                ex.Status == WebExceptionStatus.ProxyNameResolutionFailure ||
                HasConnectionRefusedSocketError(ex))
                return new ApiUnreachableException("连接目标服务失败", ex);
            // ReceiveFailure / ConnectionClosed / KeepAliveFailure / SendFailure 等结果未知，绝不盲目回退重复操作
            return new ApiAmbiguousException("连接中断，结果未知，正在复查最新状态", ex);
        }

        public static ApiErrorKind ClassifyError(Exception ex)
        {
            if (ex == null) return ApiErrorKind.None;
            if (ex is ApiHttpException) return ApiErrorKind.HttpRejected;
            if (ex is ApiTimeoutException) return ApiErrorKind.Timeout;
            if (ex is ApiAmbiguousException) return ApiErrorKind.Ambiguous;
            if (ex is ApiUnreachableException) return ApiErrorKind.Unreachable;
            WebException w = ex as WebException;
            if (w != null)
            {
                if (w.Response is HttpWebResponse) return ApiErrorKind.HttpRejected;
                if (w.Status == WebExceptionStatus.Timeout) return ApiErrorKind.Timeout;
                if (w.Status == WebExceptionStatus.ConnectFailure ||
                    w.Status == WebExceptionStatus.NameResolutionFailure ||
                    w.Status == WebExceptionStatus.ProxyNameResolutionFailure ||
                    HasConnectionRefusedSocketError(w))
                    return ApiErrorKind.Unreachable;
                if (w.Status == WebExceptionStatus.ReceiveFailure ||
                    w.Status == WebExceptionStatus.ConnectionClosed ||
                    w.Status == WebExceptionStatus.KeepAliveFailure ||
                    w.Status == WebExceptionStatus.SendFailure ||
                    w.Status == WebExceptionStatus.ServerProtocolViolation ||
                    w.Status == WebExceptionStatus.PipelineFailure ||
                    w.Status == WebExceptionStatus.RequestCanceled)
                    return ApiErrorKind.Ambiguous;
            }
            return ApiErrorKind.Other;
        }

        public static int ReadMixedPortFromConfig(string configPath)
        {
            try
            {
                if (!string.IsNullOrEmpty(configPath) && File.Exists(configPath))
                {
                    string text = File.ReadAllText(configPath, Encoding.UTF8).Replace("\r\n", "\n").Replace('\r', '\n');
                    Match m = Regex.Match(text, @"(?m)^mixed-port\s*:\s*([^\r\n]*)\r?$");
                    if (m.Success)
                    {
                        int p;
                        if (int.TryParse(PanelLink.ParseYamlScalar(m.Groups[1].Value), out p) && p >= 1 && p <= 65535)
                            return p;
                    }
                }
            }
            catch { }
            return 7897;
        }

        public static int ReadMixedPort()
        {
            return ReadMixedPortFromConfig(Config.ConfigFile);
        }

        // 实时内核可达时取运行端口；内核不可达/离线时绝不复用过期缓存，直接重读磁盘 config.yaml
        public static int ResolveMixedPort(bool kernelReachable, int livePort, string configPath)
        {
            if (kernelReachable && livePort >= 1 && livePort <= 65535) return livePort;
            return ReadMixedPortFromConfig(configPath);
        }

        public static int ReadEffectiveMixedPort()
        {
            try
            {
                Dictionary<string, object> configs = GetWithTimeout(PanelLink.ReadApi(), "/configs", 1500);
                int lp = Int(configs, "mixed-port", 0);
                if (lp >= 1 && lp <= 65535)
                {
                    LiveMixedPort = lp;
                    return lp;
                }
            }
            catch { }
            LiveMixedPort = 0; // 控制接口不可达时立即失效旧缓存，改读磁盘最新 config.yaml
            return ReadMixedPort();
        }

        public static Dictionary<string, object> GetConfigs()
        {
            Dictionary<string, object> configs = Get(PanelLink.ReadApi(), "/configs");
            int lp = Int(configs, "mixed-port", 0);
            if (lp >= 1 && lp <= 65535) LiveMixedPort = lp;
            return configs;
        }

        // N4：只认内核就绪后实盘 /configs 里的 mixed-port；未就绪或端口无效时返回错误且 port=0，绝不回退磁盘配置 / 7897
        public static string CheckLiveMixedPort(bool kernelReady, Dictionary<string, object> liveCfg, out int port)
        {
            port = 0;
            if (!kernelReady || liveCfg == null) return "内核控制接口未就绪，未修改系统代理设置";
            int lp = Int(liveCfg, "mixed-port", 0);
            if (lp < 1 || lp > 65535) return "未确认内核代理端口，未修改系统代理设置";
            port = lp;
            return null;
        }

        public static bool ReadTunEnabled(Dictionary<string, object> configs)
        {
            if (configs == null) return false;
            object tun, enable = null;
            Dictionary<string, object> t = configs.TryGetValue("tun", out tun) ? tun as Dictionary<string, object> : null;
            return t != null && t.TryGetValue("enable", out enable) && enable is bool && (bool)enable;
        }

        public static string ResolveExit(out string mode, List<string> hops)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            Dictionary<string, object> configs = Get(ep, "/configs");
            int lp = Int(configs, "mixed-port", 0);
            if (lp >= 1 && lp <= 65535) LiveMixedPort = lp;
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

        public static void PatchConfigs(string json)
        {
            Send(PanelLink.ReadApi(), "PATCH", "/configs", json, 12000);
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

        public static void Select(string group, string node)
        {
            ApiEndpoint ep = PanelLink.ReadApi();
            JavaScriptSerializer js = new JavaScriptSerializer();
            Dictionary<string, object> body = new Dictionary<string, object>();
            body["name"] = node;
            Send(ep, "PUT", "/proxies/" + Uri.EscapeDataString(group), js.Serialize(body), 5000);
        }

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

        public static void UpdateProvider(string name)
        {
            Send(PanelLink.ReadApi(), "PUT", "/providers/proxies/" + Uri.EscapeDataString(name), null, 30000);
        }

        internal static void Send(ApiEndpoint ep, string method, string path, string json, int timeoutMs)
        {
            SendAndRead(ep, method, path, json, timeoutMs);
        }

        internal static Dictionary<string, object> SendAndRead(ApiEndpoint ep, string method, string path, string json, int timeoutMs)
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
                using (WebResponse resp = req.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string body = sr.ReadToEnd();
                    if (string.IsNullOrEmpty(body) || body.Trim().Length == 0) return null;
                    JavaScriptSerializer js = new JavaScriptSerializer();
                    js.MaxJsonLength = int.MaxValue;
                    return js.DeserializeObject(body) as Dictionary<string, object>;
                }
            }
            catch (WebException ex)
            {
                throw WrapWebException(ex);
            }
        }

        static string ExtractErrorMessage(string raw)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            try
            {
                Dictionary<string, object> d = new JavaScriptSerializer().DeserializeObject(raw) as Dictionary<string, object>;
                if (d != null)
                {
                    object eo;
                    if (d.TryGetValue("error", out eo) && eo is Dictionary<string, object>)
                    {
                        string m = Str((Dictionary<string, object>)eo, "message");
                        if (m.Length > 0) return m;
                    }
                    string m2 = Str(d, "message");
                    if (m2.Length > 0) return m2;
                }
            }
            catch { }
            return raw.Trim();
        }

        internal static Dictionary<string, object> Get(ApiEndpoint ep, string path)
        {
            return GetWithTimeout(ep, path, 2500);
        }

        internal static Dictionary<string, object> GetWithTimeout(ApiEndpoint ep, string path, int timeoutMs)
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(ep.Base + path);
            req.Proxy = null;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.KeepAlive = false;
            if (!string.IsNullOrEmpty(ep.Secret)) req.Headers[HttpRequestHeader.Authorization] = "Bearer " + ep.Secret;
            try
            {
                using (WebResponse resp = req.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    JavaScriptSerializer js = new JavaScriptSerializer();
                    js.MaxJsonLength = int.MaxValue;
                    return js.DeserializeObject(sr.ReadToEnd()) as Dictionary<string, object>;
                }
            }
            catch (WebException ex)
            {
                throw WrapWebException(ex);
            }
        }

        internal static string Str(Dictionary<string, object> d, string key)
        {
            object v;
            return d != null && d.TryGetValue(key, out v) && v != null ? v.ToString() : "";
        }

        internal static bool Bool(Dictionary<string, object> d, string key)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return false;
            if (v is bool) return (bool)v;
            bool b;
            return bool.TryParse(v.ToString(), out b) && b;
        }

        internal static int Int(Dictionary<string, object> d, string key, int def)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return def;
            try { return Convert.ToInt32(v, System.Globalization.CultureInfo.InvariantCulture); }
            catch { return def; }
        }

        internal static double Double(Dictionary<string, object> d, string key, double def)
        {
            object v;
            if (d == null || !d.TryGetValue(key, out v) || v == null) return def;
            try { return Convert.ToDouble(v, System.Globalization.CultureInfo.InvariantCulture); }
            catch { return def; }
        }
    }

    // ═══════════════════════════ 本机助手（bin\kit.exe）的接口 ═══════════════════════════
    // GET /api/updates：套件、内核、面板、规则集四样的情况。托盘只关心：该提示哪几样、正在更新哪一样、上次成没成
    sealed class KitUpdate
    {
        public string Component = "", Name = "", Latest = "", Text = "";
        public bool Notify, Busy, Restore;
        public List<KeyValuePair<string, string>> Items = new List<KeyValuePair<string, string>>(); // 要提示的：组件 → 新版本
        readonly Dictionary<string, Dictionary<string, object>> all = new Dictionary<string, Dictionary<string, object>>();

        static string Short(string id)
        {
            return id == "kernel" ? "内核" : id == "panel" ? "面板" : id == "rules" ? "规则集" : "套件";
        }

        public static KitUpdate Parse(Dictionary<string, object> d)
        {
            object co;
            object[] list = d != null && d.TryGetValue("components", out co) ? co as object[] : null;
            if (list == null) return null;
            KitUpdate u = new KitUpdate();
            List<string> say = new List<string>();
            foreach (object o in list)
            {
                Dictionary<string, object> c = o as Dictionary<string, object>;
                string id = c == null ? "" : MihomoApi.Str(c, "id");
                if (id.Length == 0) continue;
                u.all[id] = c;
                string latest = MihomoApi.Str(c, "latest"), state = MihomoApi.Str(c, "state");
                if (!u.Busy && state != "idle" && state != "checking" && state.Length > 0)
                {
                    u.Busy = true;
                    u.Component = id;
                    u.Text = Doing(id, state, MihomoApi.Str(c, "phase"), MihomoApi.Int(c, "progress", 0));
                }
                Dictionary<string, object> last = Last(c);
                if (last != null && MihomoApi.Bool(last, "needs_restore")) u.Restore = true;
                if (MihomoApi.Bool(c, "notify") && latest.Length > 0)
                {
                    u.Items.Add(new KeyValuePair<string, string>(id, latest));
                    say.Add(Short(id) + " " + latest);
                }
            }
            u.Notify = u.Items.Count > 0;
            if (u.Busy) return u;
            if (u.Notify)
            {
                u.Component = u.Items[0].Key;
                u.Latest = u.Items[0].Value;
                u.Name = Short(u.Component);
                u.Text = "有新版：" + string.Join("、", say.ToArray());
            }
            if (u.Restore) u.Text = "上次更新没换好，点开恢复";
            return u;
        }

        static string Doing(string id, string state, string phase, int progress)
        {
            string n = Short(id);
            switch (state)
            {
                case "downloading": return id == "rules" ? "正在更新规则集…" : "正在下载" + n + " " + progress + "%";
                case "testing": return "正在预检新内核…";
                case "confirming": return "等你在系统窗口里点「是」";
                case "switching": return phase == "back" ? "正在换回旧内核…" : phase == "verify" ? "正在确认新内核…" : "正在换上新" + n + "…";
                default: return "正在更新" + n + "…";
            }
        }

        static Dictionary<string, object> Last(Dictionary<string, object> c)
        {
            object v;
            return c != null && c.TryGetValue("last", out v) ? v as Dictionary<string, object> : null;
        }

        public bool LastOk(string id)
        {
            Dictionary<string, object> c;
            Dictionary<string, object> last = all.TryGetValue(id, out c) ? Last(c) : null;
            return last != null && MihomoApi.Bool(last, "ok") && MihomoApi.Str(c, "error").Length == 0;
        }

        // 刚更新完的那一样结果怎样，给气泡用
        public bool Result(string id, out string title, out string text)
        {
            title = text = null;
            Dictionary<string, object> c;
            if (!all.TryGetValue(id, out c)) return false;
            string n = Short(id), error = MihomoApi.Str(c, "error");
            if (error.Length > 0) { title = n + "没有更新"; text = error; return true; }
            Dictionary<string, object> last = Last(c);
            if (last == null) return false;
            string to = MihomoApi.Str(last, "to");
            if (MihomoApi.Bool(last, "ok"))
            {
                title = n + (MihomoApi.Str(last, "kind") == "rollback" ? "已退回" : "已更新");
                text = to.Length > 0 ? "现在是 " + to : "";
                return true;
            }
            title = n + (MihomoApi.Bool(last, "rolled_back") ? "没更新成，已自动换回原来的" : "没更新成");
            text = MihomoApi.Str(last, "error");
            return true;
        }

        public static string Ask(string component, string version)
        {
            Dictionary<string, object> d = new Dictionary<string, object>();
            d["component"] = component;
            if (version != null) d["version"] = version;
            return new JavaScriptSerializer().Serialize(d);
        }
    }

    sealed class KitSwitchState
    {
        public bool Running, On, Tun, SystemProxy, CanSystem;
        public string Way, Mode, DnsGuard, OtherProxy;
        public string ExitGroup, ExitChoice, ExitNode, ExitRegion;
        public int ExitDelay = -1;

        public static KitSwitchState Parse(Dictionary<string, object> d)
        {
            if (d == null) return null;
            KitSwitchState s = new KitSwitchState();
            s.Running = MihomoApi.Bool(d, "running");
            s.On = MihomoApi.Bool(d, "on");
            s.Tun = MihomoApi.Bool(d, "tun");
            s.SystemProxy = MihomoApi.Bool(d, "system_proxy");
            s.CanSystem = MihomoApi.Bool(d, "can_system_proxy");
            s.Way = MihomoApi.Str(d, "way");
            s.Mode = MihomoApi.Str(d, "mode").ToLowerInvariant();
            s.DnsGuard = MihomoApi.Str(d, "dns_guard");
            s.OtherProxy = MihomoApi.Str(d, "other_proxy");
            object eo;
            Dictionary<string, object> ex = d.TryGetValue("exit", out eo) ? eo as Dictionary<string, object> : null;
            if (ex != null)
            {
                s.ExitGroup = MihomoApi.Str(ex, "group");
                s.ExitChoice = MihomoApi.Str(ex, "choice");
                s.ExitNode = MihomoApi.Str(ex, "node");
                s.ExitRegion = MihomoApi.Str(ex, "region");
                s.ExitDelay = MihomoApi.Int(ex, "delay", -1);
            }
            return s;
        }
    }

    static class KitHelper
    {
        static ApiEndpoint Endpoint()
        {
            if (!File.Exists(Config.HelperEndpointFile) || !File.Exists(Config.HelperTokenFile))
                throw new ApiUnreachableException("助手没在运行", null);
            JavaScriptSerializer js = new JavaScriptSerializer();
            Dictionary<string, object> d = js.DeserializeObject(File.ReadAllText(Config.HelperEndpointFile, Encoding.UTF8)) as Dictionary<string, object>;
            int port;
            if (!int.TryParse(MihomoApi.Str(d, "port"), out port) || port < 1 || port > 65535)
                throw new ApiUnreachableException("助手没在运行", null);
            ApiEndpoint ep = new ApiEndpoint();
            ep.Base = "http://127.0.0.1:" + port;
            ep.Secret = File.ReadAllText(Config.HelperTokenFile, Encoding.UTF8).Trim();
            return ep;
        }

        public static KitUpdate GetUpdate() { return KitUpdate.Parse(MihomoApi.GetWithTimeout(Endpoint(), "/api/updates", 2500)); }

        public static KitSwitchState GetSwitch() { return KitSwitchState.Parse(MihomoApi.GetWithTimeout(Endpoint(), "/api/switch", 1400)); }

        public static KitSwitchState PostSwitch(Dictionary<string, object> payload)
        {
            string json = new JavaScriptSerializer().Serialize(payload);
            Dictionary<string, object> body;
            try { body = MihomoApi.SendAndRead(Endpoint(), "POST", "/api/switch", json, 22000); }
            catch (ArgumentException ex) { throw new ApiAmbiguousException("助手返回无法识别的响应，正在核对最新状态", ex); }
            return ParseSwitchResponse(body);
        }

        // M5：POST /api/switch 的 2xx 响应必须带完整状态；空响应或缺关键字段一律抛 ApiAmbiguousException，
        // 绝不返回 null（否则调用方会误判助手没处理而重复执行离线写操作 / 停服）
        public static KitSwitchState ParseSwitchResponse(Dictionary<string, object> body)
        {
            if (body == null || !HasBool(body, "running") || !HasBool(body, "on") ||
                !HasBool(body, "tun") || !HasBool(body, "system_proxy"))
                throw new ApiAmbiguousException("助手返回空响应，正在核对最新状态");
            return KitSwitchState.Parse(body);
        }

        static bool HasBool(Dictionary<string, object> d, string key)
        {
            object v;
            return d.TryGetValue(key, out v) && v is bool;
        }

        public static ProxySnapshot GetGroups()
        {
            return ProxySnapshot.ParseHelperGroups(MihomoApi.GetWithTimeout(Endpoint(), "/api/groups", 1800));
        }

        public static void SelectGroup(string group, string name)
        {
            Dictionary<string, object> d = new Dictionary<string, object>();
            d["group"] = group;
            d["name"] = name;
            MihomoApi.Send(Endpoint(), "POST", "/api/groups/select", new JavaScriptSerializer().Serialize(d), 8000);
        }

        public static void TestGroup(string group)
        {
            Dictionary<string, object> d = new Dictionary<string, object>();
            d["group"] = group;
            MihomoApi.Send(Endpoint(), "POST", "/api/test", new JavaScriptSerializer().Serialize(d), 25000);
        }

        public static string GetPanelUrl()
        {
            Dictionary<string, object> d = MihomoApi.GetWithTimeout(Endpoint(), "/api/panel", 1200);
            return MihomoApi.Str(d, "url");
        }

        public static string GetQuotaHint(out Tone tone)
        {
            tone = Tone.Dim;
            Dictionary<string, object> d = MihomoApi.GetWithTimeout(Endpoint(), "/api/quota", 1200);
            object so;
            object[] subs = (d != null && d.TryGetValue("subscriptions", out so)) ? so as object[] : null;
            if (subs == null || subs.Length == 0) return null;
            Dictionary<string, object> first = subs[0] as Dictionary<string, object>;
            if (first == null) return null;
            string level = MihomoApi.Str(first, "level");
            if (level == "unknown") return null;
            if (level == "low") tone = Tone.Warn;
            else if (level == "empty" || level == "expired") tone = Tone.Bad;
            double total = MihomoApi.Double(first, "total", 0);
            double left = MihomoApi.Double(first, "left", 0);
            double used = MihomoApi.Double(first, "used", 0);
            if (total > 0) return left <= 0 ? "已用完" : "剩 " + TrayApp.ShortBytes(left);
            return used > 0 ? "已用 " + TrayApp.ShortBytes(used) : null;
        }

        public static void Post(string path, string json) { MihomoApi.Send(Endpoint(), "POST", path, json, 10000); }

        // 每次弹出前读取 data\settings.json 中的 palette / theme（失败回退默认 mist-atlas + auto）
        public static void ReadAppearance(out string palette, out string theme)
        {
            palette = Config.DefaultPalette;
            theme = Config.Theme;
            try
            {
                if (!File.Exists(Config.HelperSettingsFile)) return;
                string raw = File.ReadAllText(Config.HelperSettingsFile, Encoding.UTF8);
                Dictionary<string, object> d = new JavaScriptSerializer().DeserializeObject(raw) as Dictionary<string, object>;
                if (d == null) return;
                string p = MihomoApi.Str(d, "palette").Trim();
                string t = MihomoApi.Str(d, "theme").Trim();
                if (p.Length > 0) palette = p;
                if (t.Length > 0) theme = t;
            }
            catch { }
        }
    }

    // ═══════════════════════════ 分组与节点快照（GET /proxies & /api/groups） ═══════════════════════════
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

        // 解析助手 GET /api/groups 返回的统一结构
        public static ProxySnapshot ParseHelperGroups(Dictionary<string, object> root)
        {
            ProxySnapshot s = new ProxySnapshot();
            object go;
            object[] list = (root != null && root.TryGetValue("groups", out go)) ? go as object[] : null;
            if (list == null) return null;
            foreach (object item in list)
            {
                Dictionary<string, object> gd = item as Dictionary<string, object>;
                if (gd == null) continue;
                string name = Str(gd, "name");
                if (name.Length == 0) continue;
                ProxyGroupInfo g = new ProxyGroupInfo();
                g.Name = name;
                g.Type = string.Equals(Str(gd, "type"), "select", StringComparison.OrdinalIgnoreCase) ? "Selector" : "URLTest";
                g.Now = Str(gd, "now");
                object mo;
                object[] members = gd.TryGetValue("members", out mo) ? mo as object[] : null;
                if (members != null)
                {
                    foreach (object mObj in members)
                    {
                        Dictionary<string, object> md = mObj as Dictionary<string, object>;
                        if (md == null) continue;
                        string mn = Str(md, "name");
                        if (mn.Length == 0) continue;
                        g.All.Add(mn);
                        s.delays[mn] = MihomoApi.Int(md, "delay", -1);
                    }
                }
                s.groups[name] = g;
                s.order.Add(name);
            }
            return s;
        }

        public ProxyGroupInfo Group(string name)
        {
            ProxyGroupInfo g;
            return name != null && groups.TryGetValue(name, out g) ? g : null;
        }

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
    sealed class SubscriptionStatus
    {
        public bool HasUsage;
        public long Upload, Download, Total, Expire;
        public DateTime UpdatedAt = DateTime.MinValue;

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

        public static string WebPage() { return SafeWebPage(Str(Read(), "web_page_url")); }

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

        static string[] Lines(string t) { return (t ?? "").Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'); }
        static bool Indented(string l) { return l.Length > 0 && (l[0] == ' ' || l[0] == '\t'); }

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

    // ═══════════════════════════ 外观（kit-art 保留区） ═══════════════════════════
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

    // ═══════════════════════════ V5「渡光 · Ferrylight」8 套无绿配色系统 ═══════════════════════════
    sealed class TrayTheme
    {
        public string Id;
        public string DisplayName;
        public bool IsDark;

        public Color Bg, On, OnV, Primary, OnPrimary, Pc, OnPc;
        public Color Sc0, Sc1, Sc2, Sc3, Sc4;
        public Color S1, S2, S3, S4, FoldA, FoldB, FoldC;
        public Color Rim, Line;
        public Color Good, Warn, Bad, BadContainer;
        public Color XUs, XJp, XSg, XTw, XHk, XAuto, XDirect, XReject;

        static Color Hex(int rgb)
        {
            return Color.FromArgb(255, (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
        }

        public static string NormalizeId(string raw)
        {
            string s = (raw ?? "").Trim().ToLowerInvariant();
            if (s == "celadon-bamboo") return "wisteria-sakura";
            if (s == "tundra-sand") return "amber-sand";
            switch (s)
            {
                case "mist-atlas":
                case "terracotta-pine":
                case "wisteria-sakura":
                case "sunset-lotus":
                case "ginkgo-osmanthus":
                case "amber-sand":
                case "mother-of-pearl":
                case "transit-classic":
                    return s;
                default:
                    return Config.DefaultPalette;
            }
        }

        public static TrayTheme LoadCurrent()
        {
            string pal, thm;
            KitHelper.ReadAppearance(out pal, out thm);
            bool dark = ResolveDark(thm);
            return Create(pal, dark);
        }

        static bool ResolveDark(string theme)
        {
            string m = (theme ?? "").Trim().ToLowerInvariant();
            if (m == "light") return false;
            if (m == "dark") return true;
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object v = k == null ? null : k.GetValue("SystemUsesLightTheme");
                    if (v is int) return (int)v == 0;
                }
            }
            catch { }
            return true; // 任务栏默认深色
        }

        public static TrayTheme Create(string paletteId, bool dark)
        {
            string id = NormalizeId(paletteId);
            TrayTheme t = new TrayTheme();
            t.Id = id;
            t.IsDark = dark;
            if (dark)
            {
                t.Warn = Hex(0xFFD089);
                t.Bad = Hex(0xFFB4AB);
                t.BadContainer = Hex(0x7D1015);
            }
            else
            {
                t.Warn = Hex(0x74400A);
                t.Bad = Hex(0x991929);
                t.BadContainer = Hex(0xFFDAD6);
            }

            switch (id)
            {
                case "terracotta-pine":
                    t.DisplayName = "赤陶松烟";
                    if (!dark)
                    {
                        SetCore(t, 0xFFF8F5, 0x221A16, 0x53433D, 0x8C402A, 0xFFFFFF, 0xFFDBCF, 0x6B2F1C);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F2EF, 0xF3ECE9, 0xE9E2DF, 0xDED7D4, 0xC9A59B, 0xCAC3BF);
                        SetStage(t, 0xF0C4AE, 0xF3DCC8, 0xFFE8C4, 0xFFF8F5, 0xE09F80, 0xE6BA71, 0xECB08C);
                        SetExits(t, 0xB14A6C, 0xC16925, 0x9A5188, 0xB17450, 0x7A63A6, 0xB64F2C, 0x896647, 0x85787D);
                    }
                    else
                    {
                        SetCore(t, 0x1C130F, 0xF0E0D9, 0xD8C2BA, 0xFFB59D, 0x1C130F, 0x6F3522, 0xFFDBCF);
                        SetSurfaces(t, 0x160F0C, 0x221914, 0x281E1A, 0x312823, 0x3C322D, 0x845D50, 0x4F443F);
                        SetStage(t, 0x6B3A2A, 0x46291F, 0x463121, 0x1C130F, 0x97543C, 0x896033, 0x9C6040);
                        SetExits(t, 0xEF9CB3, 0xF1B26C, 0xE69FDB, 0xD69C84, 0xBCA6E9, 0xE68468, 0xDAC0A2, 0xCCADB7);
                    }
                    break;

                case "wisteria-sakura":
                    t.DisplayName = "紫藤樱雾";
                    if (!dark)
                    {
                        SetCore(t, 0xFFF8FC, 0x261823, 0x53334C, 0x823E68, 0xFFFFFF, 0xFBD9EE, 0x602047);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F2F6, 0xF3EBF0, 0xE9E2E6, 0xDED6DB, 0xC4A4B8, 0xCBC2C8);
                        SetStage(t, 0xF7C6DE, 0xF5DFEE, 0xE7D6F6, 0xFFF8FC, 0xE996B7, 0xB69BD9, 0xE8AACB);
                        SetExits(t, 0xB04A6F, 0xBF692A, 0x99518B, 0xB07354, 0x7A62A8, 0xB54F30, 0x89654B, 0x857780);
                    }
                    else
                    {
                        SetCore(t, 0x1D1220, 0xF9E6F4, 0xE9C8DD, 0xF5B8DF, 0x1D1220, 0x68264E, 0xFFDEEF);
                        SetSurfaces(t, 0x170E19, 0x231826, 0x291E2C, 0x332735, 0x3E3240, 0x7F5E76, 0x524553);
                        SetStage(t, 0x612847, 0x48203F, 0x39254B, 0x1D1220, 0x973960, 0x674486, 0xA15B84);
                        SetExits(t, 0xEE9CB7, 0xF0B271, 0xE5A0DF, 0xD69C89, 0xBCA6ED, 0xE6856D, 0xDAC0A6, 0xCCADBC);
                    }
                    break;

                case "sunset-lotus":
                    t.DisplayName = "晚照藕荷";
                    if (!dark)
                    {
                        SetCore(t, 0xFFF8F4, 0x2B161D, 0x552D3E, 0x8D3944, 0xFFFFFF, 0xFFDBD7, 0x682233);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F2EE, 0xF3EBE8, 0xEAE1DE, 0xDFD6D4, 0xC9A2A7, 0xCCC2C0);
                        SetStage(t, 0xFFC698, 0xF8DBCD, 0xE8CDE1, 0xFFF8F4, 0xF49E66, 0xCF90BC, 0xF3B384);
                        SetExits(t, 0xB04A6C, 0xC06828, 0x9A5088, 0xB07251, 0x7B61A4, 0xB54E2E, 0x896449, 0x86767D);
                    }
                    else
                    {
                        SetCore(t, 0x21141C, 0xFFE6E1, 0xEBC5CD, 0xFFB4AB, 0x21141C, 0x722E42, 0xFFE1DE);
                        SetSurfaces(t, 0x1A1016, 0x271A21, 0x2D2027, 0x372930, 0x42343A, 0x865D5C, 0x56464B);
                        SetStage(t, 0x783832, 0x53243A, 0x382442, 0x21141C, 0xB44C2E, 0x804771, 0xA35A37);
                        SetExits(t, 0xEF9CB3, 0xF1B26E, 0xE6A0DB, 0xD79C86, 0xBEA6E9, 0xE7856B, 0xDBC0A3, 0xCDADB8);
                    }
                    break;

                case "ginkgo-osmanthus":
                    t.DisplayName = "银杏桂月";
                    if (!dark)
                    {
                        SetCore(t, 0xFFFBF3, 0x24190F, 0x4D3B24, 0x704700, 0xFFFFFF, 0xFFE5AE, 0x583300);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F5ED, 0xF3EEE6, 0xE9E4DC, 0xDED9D1, 0xBCA987, 0xCAC5BC);
                        SetStage(t, 0xFFE09A, 0xF6E3C6, 0xFBEED9, 0xFFFBF3, 0xF1BD56, 0xECAF76, 0xF7C969);
                        SetExits(t, 0xAD4B66, 0xBC6922, 0x975181, 0xAD734A, 0x78629D, 0xB24F28, 0x876542, 0x837676);
                    }
                    else
                    {
                        SetCore(t, 0x1F160D, 0xF9EADA, 0xEAD2B4, 0xFFCE76, 0x1F160D, 0x57370F, 0xFFE7B8);
                        SetSurfaces(t, 0x18110A, 0x251C13, 0x2B2218, 0x352B22, 0x40362C, 0x856A3D, 0x53493E);
                        SetStage(t, 0x684A17, 0x462D13, 0x3F231A, 0x1F160D, 0x9B6618, 0x90552F, 0xA87622);
                        SetExits(t, 0xF09FAE, 0xF1B56A, 0xE7A2D5, 0xD89F82, 0xBFA9E3, 0xE78867, 0xDCC29E, 0xCEAFB3);
                    }
                    break;

                case "amber-sand":
                    t.DisplayName = "晨沙暖岩";
                    if (!dark)
                    {
                        SetCore(t, 0xFFF9F2, 0x2D1D14, 0x4B352A, 0x784422, 0xFFFFFF, 0xF6DABE, 0x56280E);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F3EC, 0xF3EDE6, 0xEAE3DC, 0xE0D8D1, 0xC0A797, 0xCDC4BD);
                        SetStage(t, 0xE9C8A5, 0xF4DFC3, 0xFCE2D7, 0xFFF9F2, 0xCB9762, 0xE7977B, 0xD69F72);
                        SetExits(t, 0xAD4A68, 0xBC6825, 0x975183, 0xAD724D, 0x79629E, 0xB24F2B, 0x876445, 0x847578);
                    }
                    else
                    {
                        SetCore(t, 0x201713, 0xF9E8D8, 0xE3C6B5, 0xF6BF88, 0x201713, 0x613514, 0xFCE2C7);
                        SetSurfaces(t, 0x19120F, 0x261D18, 0x2C231E, 0x362C27, 0x413631, 0x816348, 0x544942);
                        SetStage(t, 0x543322, 0x38261B, 0x512B25, 0x201713, 0x855633, 0x974735, 0x9A6039);
                        SetExits(t, 0xEF9EAF, 0xF1B36C, 0xE6A1D6, 0xD89E84, 0xBFA8E3, 0xE78869, 0xDBC19F, 0xCEAEB4);
                    }
                    break;

                case "mother-of-pearl":
                    t.DisplayName = "螺钿微霞";
                    if (!dark)
                    {
                        SetCore(t, 0xFFFAF6, 0x2D1721, 0x543340, 0x843550, 0xFFFFFF, 0xFFDAE4, 0x662138);
                        SetSurfaces(t, 0xFFFFFF, 0xF9F4F0, 0xF3EDEA, 0xEAE3E1, 0xE0D8D6, 0xC5A0AD, 0xCDC4C3);
                        SetStage(t, 0xFFEACA, 0xF8E9DC, 0xFACFDE, 0xFFFAF6, 0xF8DCA3, 0xE785A9, 0xE7A0C4);
                        SetExits(t, 0xAE486C, 0xBD662A, 0x984F87, 0xAE6F52, 0x7A5FA2, 0xB34D30, 0x88624A, 0x85737C);
                    }
                    else
                    {
                        SetCore(t, 0x201320, 0xFCE4EC, 0xE9C6DA, 0xFFAFC6, 0x201320, 0x682044, 0xFFDEEB);
                        SetSurfaces(t, 0x190F19, 0x261926, 0x2C1F2B, 0x362834, 0x41323F, 0x855A6A, 0x554551);
                        SetStage(t, 0x50334B, 0x3E1D33, 0x622337, 0x201320, 0x896553, 0x9D3255, 0x884866);
                        SetExits(t, 0xF09CB6, 0xF2B274, 0xE7A0DC, 0xD99C8B, 0xC0A6E9, 0xE88670, 0xDDBFA6, 0xCFACBB);
                    }
                    break;

                case "transit-classic":
                    t.DisplayName = "炭黑线路";
                    if (!dark)
                    {
                        SetCore(t, 0xFAF7F4, 0x181515, 0x403733, 0x322C2A, 0xFFFFFF, 0xFFDCC6, 0x582508);
                        SetSurfaces(t, 0xFFFFFF, 0xF4F1EE, 0xEDEAE8, 0xE3E0DE, 0xD8D5D3, 0x9F9C9B, 0xC4C1BE);
                        SetStage(t, 0xDED8D5, 0xEBE5DF, 0xF5E2D3, 0xFAF7F4, 0xB7AAA2, 0xF49B61, 0xC9BDB3);
                        SetExits(t, 0xA24767, 0xB16426, 0x8D4D81, 0xA26D4D, 0x705E9C, 0xA84B2C, 0x7E6045, 0x7A7177);
                    }
                    else
                    {
                        SetCore(t, 0x181514, 0xFBF5F2, 0xE7D9D1, 0xFFAD78, 0x181514, 0x692F13, 0xFFE0CD);
                        SetSurfaces(t, 0x131110, 0x1E1B1A, 0x252220, 0x2F2B2A, 0x3A3735, 0x825A41, 0x4E4B49);
                        SetStage(t, 0x403635, 0x292423, 0x4A2E20, 0x181514, 0x655653, 0xA04B21, 0x675049);
                        SetExits(t, 0xF09CAC, 0xF2B16B, 0xE7A0D2, 0xDA9C82, 0xC1A6DF, 0xE88767, 0xDDBE9D, 0xD0ACB1);
                    }
                    break;

                default: // mist-atlas
                    t.DisplayName = "雾紫晴图";
                    if (!dark)
                    {
                        SetCore(t, 0xFDF7FF, 0x1D1B20, 0x49454E, 0x65558F, 0xFFFFFF, 0xE9DDFF, 0x4D3D75);
                        SetSurfaces(t, 0xFFFFFF, 0xF8F2FA, 0xF2ECF4, 0xECE6EE, 0xE6E0E9, 0xB7AFCA, 0xC7C2C9);
                        SetStage(t, 0xD6C2EF, 0xEBDCF4, 0xF8E5E8, 0xFDF7FF, 0xB79BE0, 0xF3BFD0, 0xC3A6EA);
                        SetExits(t, 0xAF4B71, 0xC06B2A, 0x99528E, 0xAF7555, 0x7864AC, 0xB55030, 0x87674C, 0x847983);
                    }
                    else
                    {
                        SetCore(t, 0x141218, 0xE6E0E9, 0xCAC4D0, 0xCFBDFE, 0x36275D, 0x4D3D75, 0xE9DDFF);
                        SetSurfaces(t, 0x0F0D13, 0x1D1B20, 0x211F24, 0x2B292F, 0x36343A, 0x696081, 0x46434A);
                        SetStage(t, 0x503B65, 0x342640, 0x402B3B, 0x141218, 0x82609F, 0x7A4560, 0x8765AD);
                        SetExits(t, 0xED9CB7, 0xEFB270, 0xE39FE0, 0xD49C89, 0xB9A6EF, 0xE4846C, 0xD8C1A6, 0xC9ADBC);
                    }
                    break;
            }
            t.Good = t.Primary; // V5 零丑绿：正向状态统一走主题主色
            return t;
        }

        static void SetCore(TrayTheme t, int bg, int on, int onv, int primary, int onPrimary, int pc, int onPc)
        {
            t.Bg = Hex(bg); t.On = Hex(on); t.OnV = Hex(onv);
            t.Primary = Hex(primary); t.OnPrimary = Hex(onPrimary);
            t.Pc = Hex(pc); t.OnPc = Hex(onPc);
        }

        static void SetSurfaces(TrayTheme t, int sc0, int sc1, int sc2, int sc3, int sc4, int rim, int line)
        {
            t.Sc0 = Hex(sc0); t.Sc1 = Hex(sc1); t.Sc2 = Hex(sc2); t.Sc3 = Hex(sc3); t.Sc4 = Hex(sc4);
            t.Rim = Hex(rim); t.Line = Hex(line);
        }

        static void SetStage(TrayTheme t, int s1, int s2, int s3, int s4, int fa, int fb, int fc)
        {
            t.S1 = Hex(s1); t.S2 = Hex(s2); t.S3 = Hex(s3); t.S4 = Hex(s4);
            t.FoldA = Hex(fa); t.FoldB = Hex(fb); t.FoldC = Hex(fc);
        }

        static void SetExits(TrayTheme t, int us, int jp, int sg, int tw, int hk, int auto, int direct, int reject)
        {
            t.XUs = Hex(us); t.XJp = Hex(jp); t.XSg = Hex(sg); t.XTw = Hex(tw);
            t.XHk = Hex(hk); t.XAuto = Hex(auto); t.XDirect = Hex(direct); t.XReject = Hex(reject);
        }

        public Color ExitAccent(string code)
        {
            switch ((code ?? "").ToUpperInvariant())
            {
                case "US": return XUs;
                case "JP": return XJp;
                case "SG": return XSg;
                case "TW": return XTw;
                case "HK": return XHk;
                default:   return Primary;
            }
        }

        public Color ToneColor(Tone tone)
        {
            switch (tone)
            {
                case Tone.Good: return Good;
                case Tone.Warn: return Warn;
                case Tone.Bad:  return Bad;
                default:        return OnV;
            }
        }

        public Color DisabledText() { return KitArt.Mix(OnV, Bg, 0.48f); }
        public Color RaisedPlate() { return IsDark ? Sc4 : Sc0; }
        public Color SubtleBorder() { return KitArt.Mix(Line, Bg, IsDark ? 0.72f : 0.65f); }
    }

    // ═══════════════════════════ V5 拓展矢量图标与画法（在 kit-art 块外） ═══════════════════════════
    static class TrayArt
    {
        public static void Glyph(Graphics g, string name, RectangleF box, Color c)
        {
            string extra = ExtraPath(name);
            if (extra.Length == 0)
            {
                KitArt.Glyph(g, name, box, c);
                return;
            }
            DrawPath(g, extra, box, c);
        }

        static string ExtraPath(string name)
        {
            switch (name)
            {
                case "back":     return "M 12.2 5.4 L 7.6 10 L 12.2 14.6";
                case "up":       return "M 5.8 12.2 L 10 8 L 14.2 12.2";
                case "tun":      return "O 10 10 6.8 M 3.4 10 L 16.6 10 M 10 3.2 C 12.2 5.2 12.2 14.8 10 16.8 M 10 3.2 C 7.8 5.2 7.8 14.8 10 16.8";
                case "sysproxy": return "M 3.6 5.2 L 16.4 5.2 C 17 5.2 17.4 5.6 17.4 6.2 L 17.4 13 C 17.4 13.6 17 14 16.4 14 L 3.6 14 C 3 14 2.6 13.6 2.6 13 L 2.6 6.2 C 2.6 5.6 3 5.2 3.6 5.2 Z M 7.2 16.8 L 12.8 16.8 M 10 14 L 10 16.8";
                case "nodes":    return "O 5.5 6.2 2.1 O 14.5 6.2 2.1 O 10 14.5 2.1 M 7.1 7.6 L 9 12.6 M 12.9 7.6 L 11 12.6";
                default:         return "";
            }
        }

        static void DrawPath(Graphics g, string d, RectangleF box, Color c)
        {
            float side = Math.Min(box.Width, box.Height), k = side / 20f;
            float ox = box.Left + (box.Width - side) / 2f, oy = box.Top + (box.Height - side) / 2f;
            string[] t = d.Split(' ');
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath path = new GraphicsPath())
            using (SolidBrush dot = new SolidBrush(c))
            using (Pen pen = new Pen(c, Math.Max(1.25f, 1.55f * k)))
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

        public static void StrokeRound(Graphics g, RectangleF r, float radius, Color c, float width)
        {
            if (r.Width <= 0 || r.Height <= 0 || c.A == 0) return;
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath path = KitArt.Round(RectangleF.Inflate(r, -width / 2f, -width / 2f), Math.Max(0.5f, radius - width / 2f)))
            using (Pen p = new Pen(c, width))
                g.DrawPath(p, path);
            g.SmoothingMode = old;
        }

        // GDI+ 抗锯齿网格对齐文字绘制：彻底杜绝浅色底上 ClearType DIB 黑边发虚，深浅双态及渐变底均锐利清晰
        public static void DrawText(Graphics g, string text, Font font, Rectangle rect, Color color, StringAlignment align)
        {
            if (string.IsNullOrEmpty(text) || rect.Width <= 0 || rect.Height <= 0) return;
            System.Drawing.Text.TextRenderingHint oldHint = g.TextRenderingHint;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            using (SolidBrush br = new SolidBrush(color))
            using (StringFormat sf = StringFormat.GenericTypographic)
            {
                sf.FormatFlags |= StringFormatFlags.NoWrap;
                sf.Alignment = align;
                sf.LineAlignment = StringAlignment.Center;
                sf.Trimming = StringTrimming.EllipsisCharacter;
                sf.HotkeyPrefix = System.Drawing.Text.HotkeyPrefix.None;
                g.DrawString(text, font, br, new RectangleF(rect.X, rect.Y, rect.Width, rect.Height), sf);
            }
            g.TextRenderingHint = oldHint;
        }

        public static int MeasureText(string text, Font font)
        {
            if (string.IsNullOrEmpty(text) || font == null) return 0;
            using (Bitmap tmp = new Bitmap(1, 1, PixelFormat.Format32bppArgb))
            using (Graphics g = Graphics.FromImage(tmp))
            using (StringFormat sf = StringFormat.GenericTypographic)
            {
                g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
                sf.FormatFlags |= StringFormatFlags.NoWrap | StringFormatFlags.MeasureTrailingSpaces;
                sf.HotkeyPrefix = System.Drawing.Text.HotkeyPrefix.None;
                SizeF sz = g.MeasureString(text, font, 4096, sf);
                return (int)Math.Ceiling(sz.Width);
            }
        }

        public static void Chip(Graphics g, string code, Rectangle r, Font font, Color fill, Color text)
        {
            KitArt.FillRound(g, r, r.Height * 0.28f, fill);
            DrawText(g, code, font, r, text, StringAlignment.Center);
        }

        // 绘制 V5 渡光头部卡双弧柔光褶背景
        public static void PaintAuroraHeader(Graphics g, Rectangle rc, float radius, TrayTheme t, bool live, float scale)
        {
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath clip = KitArt.Round(rc, radius))
            {
                GraphicsState gs = g.Save();
                g.SetClip(clip, CombineMode.Intersect);
                try
                {
                    if (live)
                    {
                        using (LinearGradientBrush lg = new LinearGradientBrush(
                            new PointF(rc.Left, rc.Top),
                            new PointF(rc.Right, rc.Bottom),
                            t.S1, t.S3))
                        {
                            ColorBlend cb = new ColorBlend(3);
                            cb.Positions = new float[] { 0f, 0.52f, 1f };
                            cb.Colors = new Color[] { t.S1, t.S2, t.S3 };
                            lg.InterpolationColors = cb;
                            g.FillRectangle(lg, rc);
                        }

                        // 第一道柔光褶弧（左上至中右）
                        using (GraphicsPath fold1 = new GraphicsPath())
                        {
                            float w = rc.Width, h = rc.Height;
                            fold1.AddBezier(
                                new PointF(rc.Left - w * 0.08f, rc.Top + h * 0.92f),
                                new PointF(rc.Left + w * 0.24f, rc.Top + h * 0.05f),
                                new PointF(rc.Left + w * 0.60f, rc.Top + h * 0.65f),
                                new PointF(rc.Right + w * 0.06f, rc.Top - h * 0.15f));
                            fold1.AddLine(rc.Right + w * 0.06f, rc.Bottom + h * 0.2f, rc.Left - w * 0.08f, rc.Bottom + h * 0.2f);
                            fold1.CloseFigure();
                            using (SolidBrush b1 = new SolidBrush(Color.FromArgb(t.IsDark ? 48 : 66, t.FoldA)))
                                g.FillPath(b1, fold1);
                        }

                        // 第二道柔光褶弧（右侧柔和反弧）
                        using (GraphicsPath fold2 = new GraphicsPath())
                        {
                            float w = rc.Width, h = rc.Height;
                            fold2.AddBezier(
                                new PointF(rc.Left + w * 0.18f, rc.Bottom + h * 0.10f),
                                new PointF(rc.Left + w * 0.52f, rc.Top + h * 0.18f),
                                new PointF(rc.Left + w * 0.80f, rc.Top + h * 0.80f),
                                new PointF(rc.Right + w * 0.12f, rc.Top + h * 0.14f));
                            fold2.AddLine(rc.Right + w * 0.12f, rc.Bottom + h * 0.2f, rc.Left + w * 0.18f, rc.Bottom + h * 0.2f);
                            fold2.CloseFigure();
                            using (SolidBrush b2 = new SolidBrush(Color.FromArgb(t.IsDark ? 42 : 58, t.FoldB)))
                                g.FillPath(b2, fold2);
                        }

                        // 顶部细腻液态玻璃高光边带
                        using (LinearGradientBrush hi = new LinearGradientBrush(
                            new PointF(rc.Left, rc.Top),
                            new PointF(rc.Left, rc.Top + Math.Max(4f, 16f * scale)),
                            Color.FromArgb(t.IsDark ? 36 : 120, Color.White),
                            Color.FromArgb(0, Color.White)))
                            g.FillRectangle(hi, rc.Left, rc.Top, rc.Width, Math.Max(4f, 16f * scale));
                    }
                    else
                    {
                        using (SolidBrush offBg = new SolidBrush(t.Sc2))
                            g.FillRectangle(offBg, rc);
                        // 极淡的柔光暗示，保持静谧关闭态
                        using (GraphicsPath faint = new GraphicsPath())
                        {
                            float w = rc.Width, h = rc.Height;
                            faint.AddBezier(
                                new PointF(rc.Left, rc.Bottom),
                                new PointF(rc.Left + w * 0.35f, rc.Top + h * 0.45f),
                                new PointF(rc.Left + w * 0.72f, rc.Top + h * 0.85f),
                                new PointF(rc.Right, rc.Top + h * 0.25f));
                            faint.AddLine(rc.Right, rc.Bottom, rc.Left, rc.Bottom);
                            faint.CloseFigure();
                            using (SolidBrush bf = new SolidBrush(Color.FromArgb(t.IsDark ? 18 : 24, t.FoldA)))
                                g.FillPath(bf, faint);
                        }
                    }
                }
                finally { g.Restore(gs); }
            }

            Color border = live ? Color.FromArgb(t.IsDark ? 150 : 165, t.Rim) : t.SubtleBorder();
            StrokeRound(g, rc, radius, border, Math.Max(1f, 1f * scale));
            g.SmoothingMode = old;
        }
    }

    // ═══════════════════════════ 单窗操控舱数据模型 ═══════════════════════════
    enum Tone { Dim, Good, Warn, Bad }
    enum CockpitView { Main, Nodes }

    sealed class NodeItem
    {
        public string RawName;
        public string DisplayName;
        public string Code;
        public bool Selected;
        public bool IsGroup;
        public string SubNow;
        public string SubCode;
        public int Delay = -1;
    }

    sealed class CockpitModel
    {
        public CockpitView View = CockpitView.Main;
        public bool Running, Live, ProxyOn, Pending;
        public bool CanToggleProxy = true;
        public string StatusText = "";
        public string ExitTitle = "";
        public string ExitCode;

        public string Mode = "rule";
        public bool ModeEnabled = true;

        public bool TunOn, TunBusy;
        public bool TunEnabled = true;

        public bool SysProxyOn, SysProxyBusy;
        public bool SysProxyEnabled = true;

        public bool HasHelperCli = true;

        public string QuotaHint;
        public Tone QuotaTone = Tone.Dim;

        public bool UpdateNotify, UpdateBusy, UpdateExpanded;
        public bool UpdateMany, UpdateCanSkip; // 不止一样：按钮改成打开更新中心
        public string UpdateText;

        public bool MoreExpanded;
        public string DnsState;
        public bool DnsEnabled = true;
        public bool RestartEnabled = true;
        public bool ActionsEnabled = true;

        public bool Testing;
        public List<string> Groups = new List<string>();
        public string ActiveGroup;
        public List<NodeItem> Nodes = new List<NodeItem>();
    }

    sealed class HitZone
    {
        public string Id;
        public Rectangle Rect;
        public bool Enabled = true;
        public bool KeepOpen = true;
        public bool InNodeScroll; // 属于节点滚动视口
        public bool InMoreScroll; // 属于「更多」抽屉滚动视口
        public Action Click;
    }

    // ═══════════════════════════ V5「渡光」单窗自绘操控舱 ═══════════════════════════
    // 零二级飘窗！「更多」原地内联增高/收起，「切换节点」原地单窗钻入，鼠标永不离开主窗。
    sealed class PopupMenu : Form
    {
        const int WM_DPICHANGED = 0x02E0;

        // 96dpi 基准尺寸：宽 272px，主视图高 263px（严控 240–275px）
        const float BaseW = 272f;
        const float PadX = 9f, PadTop = 9f, PadBot = 8f, GapY = 7f;
        const float HeaderH = 66f;
        const float UpdateBarH = 28f, UpdateActH = 26f;
        const float ModeH = 34f;
        const float TileH = 50f;
        const float PanelBtnH = 34f;
        const float FooterH = 30f;
        const float MoreRowH = 24f, MoreTallRowH = 26f, MoreSepH = 6f, MorePad = 3f;

        // 钻入节点视图（96dpi）
        const float NodesTopH = 32f, GroupPillH = 24f, NodeRowH = 32f, NodeRowGap = 2f, NodesMaxViewportH = 238f;

        const float TitlePt = 10.5f, TextPt = 8.75f, TileTitlePt = 8.5f, SmallPt = 7.75f, ChipPt = 6.75f;

        static readonly string TextFontName = FontProbe.First("Microsoft YaHei UI", "Segoe UI") ?? "Segoe UI";

        // 回调动作
        public Action OnToggleProxy, OnToggleTun, OnToggleSysProxy, OnOpenHome, OnOpenPanel;
        public Action OnToggleMore, OnOpenNodes, OnBackToMain, OnToggleDns, OnRestart;
        public Action OnOpenImport, OnOpenCustomNodes, OnOpenUpdates, OnOpenRescue, OnOpenReport, OnExitApp;
        public Action OnToggleUpdate, OnUpdateApply, OnUpdateSnooze, OnUpdateSkip, OnMenuClosed;
        public Action<string> OnSetMode, OnPickGroup, OnTestGroup;
        public Action<string, string> OnSelectNode;

        CockpitModel model = new CockpitModel();
        TrayTheme theme = TrayTheme.Create(Config.DefaultPalette, true);
        float scale = 1f;
        int dpiNow = 96;
        Font titleFont, textFont, boldFont, tileBoldFont, smallFont, smallBold, chipFont;

        // 布局缓存（96dpi -> 当前 DPI）
        readonly List<HitZone> zones = new List<HitZone>();
        Rectangle headerRc, headerExitRc, headerSwitchRc;
        Rectangle updateBarRc, updateBoxRc;
        Rectangle modeTrackRc;
        Rectangle[] modeSegRcs = new Rectangle[3];
        Rectangle tunTileRc, sysTileRc;
        Rectangle homeBtnRc, panelBtnRc;
        Rectangle footerSepRc, footerNodesRc, footerMoreRc;
        Rectangle moreBoxRc, moreViewportRc;
        readonly List<MoreItemLayout> moreItems = new List<MoreItemLayout>();
        int moreScrollY, moreContentH;

        // 节点钻入视图布局
        Rectangle nodesBackRc, nodesTitleRc, nodesTestRc, nodesSepRc, nodesViewportRc;
        readonly List<GroupPillLayout> groupPills = new List<GroupPillLayout>();
        readonly List<NodeRowLayout> nodeRows = new List<NodeRowLayout>();
        int nodeScrollY, nodeContentH;
        int maxLayoutHeight;
        int totalH;

        int hotIndex = -1;
        Point anchor;
        bool anchorBottomUp = true; // 贴底任务栏时底部锚定，展开向上生长不越界
        int lockedBottomY;
        int lockedTopY;
        bool pressed, dwmRounded;
        DateTime hiddenAt = DateTime.MinValue;

        sealed class MoreItemLayout
        {
            public string Id, Glyph, Text, Hint;
            public Rectangle Rect;
            public bool IsSeparator, Enabled = true, IsDanger;
            public int ToggleState; // 0=none, 1=off, 2=on
        }

        sealed class GroupPillLayout
        {
            public string Name;
            public Rectangle Rect;
            public bool Active;
        }

        sealed class NodeRowLayout
        {
            public NodeItem Item;
            public Rectangle Rect; // 相对视口内容的坐标（绘制时减 nodeScrollY）
        }

        public PopupMenu()
        {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            TopMost = true;
            KeyPreview = true;
            Text = "mihomo";
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            Relayout(96);
        }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x00000080 /* WS_EX_TOOLWINDOW */ | 0x00000008 /* WS_EX_TOPMOST */;
                cp.ClassStyle |= 0x00020000; /* CS_DROPSHADOW */
                return cp;
            }
        }

        int MaxWorkHeightAt(Point p, int dpi)
        {
            Rectangle wa = Screen.FromPoint(p).WorkingArea;
            return Math.Max(200, wa.Height - (int)Math.Round(16f * dpi / 96f));
        }

        public void UpdateModel(CockpitModel m)
        {
            model = m ?? new CockpitModel();
            if (Visible)
            {
                maxLayoutHeight = MaxWorkHeightAt(anchor, dpiNow);
                Size sz = Relayout(dpiNow);
                Bounds = PlaceAdaptive(sz, false);
                Invalidate();
            }
            else
            {
                maxLayoutHeight = 0;
                Relayout(dpiNow);
            }
        }

        public void ResetNodeScroll() { nodeScrollY = 0; }
        public void ResetMoreScroll() { moreScrollY = 0; }

        // 供反射测试验证低高度工作区（如 720px @ 175% DPI）下「更多」抽屉高度约束与滚轮命中同步
        public int LayoutForWorkHeight(CockpitModel m, int dpi, int workAreaHeight, out bool moreScrollable, out int viewportH, out int contentH)
        {
            model = m ?? new CockpitModel();
            moreScrollY = 0;
            nodeScrollY = 0;
            maxLayoutHeight = Math.Max(200, workAreaHeight - (int)Math.Round(16f * dpi / 96f));
            Size sz = Relayout(dpi);
            moreScrollable = !moreViewportRc.IsEmpty && moreContentH > moreViewportRc.Height;
            viewportH = moreViewportRc.Height;
            contentH = moreContentH;
            return sz.Height;
        }

        public string HitTestZoneIdAt(int x, int y)
        {
            int idx = HitTest(new Point(x, y));
            return idx >= 0 && idx < zones.Count ? zones[idx].Id : null;
        }

        public Rectangle GetMoreViewportRect() { return moreViewportRc; }
        public void ScrollMoreToForTest(int y) { ScrollMoreTo(y); }

        public void ShowAt(Point at, TrayTheme nextTheme)
        {
            if (Visible) { CloseMenu(); return; }
            if ((DateTime.UtcNow - hiddenAt).TotalMilliseconds < 240) return;

            theme = nextTheme ?? TrayTheme.LoadCurrent();
            dpiNow = Dpi.At(at);
            anchor = at;
            nodeScrollY = 0;
            moreScrollY = 0;
            hotIndex = -1;
            pressed = false;

            maxLayoutHeight = MaxWorkHeightAt(at, dpiNow);
            Size sz = Relayout(dpiNow);
            Bounds = PlaceAdaptive(sz, true);
            ApplyDwm();
            Show();
            Activate();
            Native.SetForegroundWindow(Handle);
        }

        // 自适应定位：初弹决定向上还是向下生长；原地展开/钻入保持任务栏侧锚点不跳动、绝不越出工作区
        Rectangle PlaceAdaptive(Size size, bool initial)
        {
            Rectangle wa = Screen.FromPoint(anchor).WorkingArea;
            int maxH = wa.Height - S(16);
            int h = Math.Min(size.Height, maxH);
            int w = size.Width;

            int x = anchor.X;
            if (x + w > wa.Right) x = anchor.X - w;
            x = Math.Max(wa.Left, Math.Min(x, wa.Right - w));

            int y;
            if (initial)
            {
                // 光标位于屏幕下半区（任务栏在底部）：向上展开并锁定底边
                anchorBottomUp = anchor.Y >= wa.Top + wa.Height / 2;
                if (anchorBottomUp)
                {
                    int bottom = Math.Min(wa.Bottom - S(6), anchor.Y);
                    lockedBottomY = bottom;
                    y = bottom - h;
                }
                else
                {
                    int top = Math.Max(wa.Top + S(6), anchor.Y);
                    lockedTopY = top;
                    y = top;
                }
            }
            else
            {
                y = anchorBottomUp ? (lockedBottomY - h) : lockedTopY;
            }
            y = Math.Max(wa.Top + S(4), Math.Min(y, wa.Bottom - h - S(4)));
            return new Rectangle(x, y, w, h);
        }

        public void CloseMenu()
        {
            if (!Visible) return;
            Hide();
            hiddenAt = DateTime.UtcNow;
            hotIndex = -1;
            pressed = false;
            if (OnMenuClosed != null) OnMenuClosed();
        }

        protected override void OnDeactivate(EventArgs e)
        {
            base.OnDeactivate(e);
            CloseMenu();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; CloseMenu(); return; }
            base.OnFormClosing(e);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_DPICHANGED) { m.Result = IntPtr.Zero; return; }
            base.WndProc(ref m);
        }

        void ApplyDwm()
        {
            try
            {
                int pref = 2; // DWMWCP_ROUND
                dwmRounded = Native.DwmSetWindowAttribute(Handle, 33, ref pref, 4) == 0;
                Color bc = theme.SubtleBorder();
                int border = bc.R | (bc.G << 8) | (bc.B << 16);
                Native.DwmSetWindowAttribute(Handle, 34, ref border, 4);
            }
            catch { dwmRounded = false; }
        }

        // ── 离线 GDI+ 真实渲染导出（--render-preview 共用完全同一套布局与绘制逻辑） ──
        public Bitmap RenderPreviewBitmap(CockpitModel previewModel, TrayTheme previewTheme, int dpi, bool withFrame)
        {
            model = previewModel;
            theme = previewTheme;
            nodeScrollY = 0;
            moreScrollY = 0;
            maxLayoutHeight = 0;
            hotIndex = -1;
            Size sz = Relayout(dpi);
            int w = sz.Width, h = sz.Height;

            // 先在不透明 32bppRgb 位图上执行与 OnPaint 完全一致的 GDI+ 绘制，杜绝透明底 ClearType Alpha 失真
            Bitmap content = new Bitmap(w, h, PixelFormat.Format32bppRgb);
            using (Graphics g = Graphics.FromImage(content))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                PaintSurface(g, w, h, true);
            }

            if (!withFrame) return content;

            int pad = Math.Max(8, S(12));
            float corner = S(12);
            Bitmap framed = new Bitmap(w + pad * 2, h + pad * 2, PixelFormat.Format32bppArgb);
            using (Graphics g = Graphics.FromImage(framed))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.Clear(Color.Transparent);

                // 柔和拟真阴影
                for (int layer = 4; layer >= 1; layer--)
                {
                    int spread = layer * Math.Max(1, S(2));
                    int alpha = theme.IsDark ? (26 - layer * 4) : (16 - layer * 3);
                    RectangleF sr = new RectangleF(pad - spread * 0.45f, pad + S(3) - spread * 0.25f, w + spread * 0.9f, h + spread * 0.9f);
                    using (GraphicsPath sp = KitArt.Round(sr, corner + spread * 0.4f))
                    using (SolidBrush sb = new SolidBrush(Color.FromArgb(Math.Max(4, alpha), 18, 12, 26)))
                        g.FillPath(sb, sp);
                }

                Rectangle dest = new Rectangle(pad, pad, w, h);
                using (GraphicsPath clip = KitArt.Round(dest, corner))
                {
                    GraphicsState gs = g.Save();
                    try
                    {
                        g.SetClip(clip);
                        g.DrawImage(content, dest);
                    }
                    finally { g.Restore(gs); }
                }
                TrayArt.StrokeRound(g, dest, corner, Color.FromArgb(theme.IsDark ? 190 : 210, theme.Rim), Math.Max(1f, 1f * scale));
            }
            content.Dispose();
            return framed;
        }

        // ── 布局计算（单点真相：绘制与点击命中 100% 同坐标） ───────
        int S(float v) { return (int)Math.Round(v * scale); }

        Font MakeFont(float pt, FontStyle style) { return new Font(TextFontName, pt * dpiNow / 72f, style, GraphicsUnit.Pixel); }

        void DisposeFonts()
        {
            foreach (Font f in new Font[] { titleFont, textFont, boldFont, tileBoldFont, smallFont, smallBold, chipFont })
                if (f != null) f.Dispose();
        }

        int Measure(string s, Font f)
        {
            return TrayArt.MeasureText(s, f);
        }

        void AddZone(string id, Rectangle rc, bool enabled, bool keepOpen, bool inNodeScroll, Action click)
        {
            HitZone z = new HitZone();
            z.Id = id; z.Rect = rc; z.Enabled = enabled; z.KeepOpen = keepOpen; z.InNodeScroll = inNodeScroll; z.Click = click;
            zones.Add(z);
        }

        void AddMoreZone(string id, Rectangle rc, bool enabled, bool keepOpen, Action click)
        {
            HitZone z = new HitZone();
            z.Id = id; z.Rect = rc; z.Enabled = enabled; z.KeepOpen = keepOpen; z.InMoreScroll = true; z.Click = click;
            zones.Add(z);
        }

        Size Relayout(int dpi)
        {
            scale = dpi / 96f;
            dpiNow = dpi;
            DisposeFonts();
            titleFont = MakeFont(TitlePt, FontStyle.Bold);
            textFont = MakeFont(TextPt, FontStyle.Regular);
            boldFont = MakeFont(TextPt, FontStyle.Bold);
            tileBoldFont = MakeFont(TileTitlePt, FontStyle.Bold);
            smallFont = MakeFont(SmallPt, FontStyle.Regular);
            smallBold = MakeFont(SmallPt, FontStyle.Bold);
            chipFont = MakeFont(ChipPt, FontStyle.Bold);

            zones.Clear();
            moreItems.Clear();
            groupPills.Clear();
            nodeRows.Clear();

            int width = S(BaseW);
            if (model.View == CockpitView.Nodes)
                return RelayoutNodes(width);
            return RelayoutMain(width);
        }

        Size RelayoutMain(int width)
        {
            int px = S(PadX), cw = width - px * 2, y = S(PadTop);
            int gap = S(GapY);

            // ① 渡光头部卡（~66px）
            headerRc = new Rectangle(px, y, cw, S(HeaderH));
            int swW = S(40), swH = S(22);
            headerSwitchRc = new Rectangle(headerRc.Right - S(11) - swW, headerRc.Top + (headerRc.Height - swH) / 2, swW, swH);
            headerExitRc = Rectangle.FromLTRB(headerRc.Left, headerRc.Top, headerSwitchRc.Left - S(6), headerRc.Bottom);
            AddZone("header-exit", headerExitRc, model.Running, true, false, OnOpenNodes);
            AddZone("header-switch", Rectangle.Inflate(headerSwitchRc, S(6), S(8)), model.CanToggleProxy, true, false, OnToggleProxy);
            y = headerRc.Bottom + gap;

            // 可选：单窗内联新版提示条（与「更多」抽屉互斥，防止同时展开导致低高度工作区溢出）
            if (model.UpdateNotify)
            {
                updateBarRc = new Rectangle(px, y, cw, S(UpdateBarH));
                AddZone("update-toggle", updateBarRc, true, true, false, OnToggleUpdate);
                y = updateBarRc.Bottom + S(4);
                if (model.UpdateExpanded && !model.MoreExpanded)
                {
                    int upPad = S(5), colGap = S(5), btnW = (cw - upPad * 2 - colGap) / 2, btnH = S(UpdateActH);
                    updateBoxRc = new Rectangle(px, y, cw, upPad * 2 + btnH * 2 + S(4));
                    Rectangle r1 = new Rectangle(px + upPad, y + upPad, btnW, btnH);
                    Rectangle r2 = new Rectangle(r1.Right + colGap, y + upPad, cw - upPad * 2 - colGap - btnW, btnH);
                    Rectangle r3 = new Rectangle(px + upPad, r1.Bottom + S(4), btnW, btnH);
                    Rectangle r4 = new Rectangle(r3.Right + colGap, r1.Bottom + S(4), cw - upPad * 2 - colGap - btnW, btnH);
                    AddZone("update-apply", r1, !model.UpdateBusy, false, false, OnUpdateApply);
                    AddZone("update-notes", r2, true, false, false, OnOpenUpdates);
                    AddZone("update-snooze", r3, !model.UpdateBusy && model.UpdateCanSkip, true, false, OnUpdateSnooze);
                    AddZone("update-skip", r4, !model.UpdateBusy && model.UpdateCanSkip, true, false, OnUpdateSkip);
                    y = updateBoxRc.Bottom + gap;
                }
                else
                {
                    updateBoxRc = Rectangle.Empty;
                    y += S(2);
                }
            }
            else
            {
                updateBarRc = Rectangle.Empty;
                updateBoxRc = Rectangle.Empty;
            }

            // ② 代理模式分段条（规则 / 全局 / 直连，~34px）
            modeTrackRc = new Rectangle(px, y, cw, S(ModeH));
            int segPad = S(3);
            int innerW = modeTrackRc.Width - segPad * 2;
            string[] modeKeys = new string[] { "rule", "global", "direct" };
            for (int i = 0; i < 3; i++)
            {
                int l = modeTrackRc.Left + segPad + innerW * i / 3;
                int r = modeTrackRc.Left + segPad + innerW * (i + 1) / 3;
                modeSegRcs[i] = Rectangle.FromLTRB(l, modeTrackRc.Top + segPad, r, modeTrackRc.Bottom - segPad);
                string mk = modeKeys[i];
                AddZone("mode-" + mk, modeSegRcs[i], model.ModeEnabled, true, false, delegate { if (OnSetMode != null) OnSetMode(mk); });
            }
            y = modeTrackRc.Bottom + gap;

            // ③ 双接管独立开关磁贴（左 TUN 模式 / 右 系统代理，~50px）
            int colG = S(8);
            int halfW = (cw - colG) / 2;
            tunTileRc = new Rectangle(px, y, halfW, S(TileH));
            sysTileRc = new Rectangle(tunTileRc.Right + colG, y, cw - colG - halfW, S(TileH));
            AddZone("tile-tun", tunTileRc, model.TunEnabled, true, false, OnToggleTun);
            AddZone("tile-sys", sysTileRc, model.SysProxyEnabled, true, false, OnToggleSysProxy);
            y = tunTileRc.Bottom + gap;

            // ④ 双面板直达按钮（左 渡光面板 / 右 进阶面板 zashboard，~34px）
            homeBtnRc = new Rectangle(px, y, halfW, S(PanelBtnH));
            panelBtnRc = new Rectangle(homeBtnRc.Right + colG, y, cw - colG - halfW, S(PanelBtnH));
            AddZone("btn-home", homeBtnRc, true, false, false, OnOpenHome);
            AddZone("btn-panel", panelBtnRc, true, false, false, OnOpenPanel);
            y = panelBtnRc.Bottom + S(6);

            // 底栏分隔线 + ⑤ 紧凑底栏（左 切节点 › / 右 更多 ▾，~30px）
            footerSepRc = new Rectangle(px + S(4), y, cw - S(8), Math.Max(1, S(1)));
            y += S(5);
            int moreW = S(72);
            footerNodesRc = new Rectangle(px, y, cw - moreW - S(6), S(FooterH));
            footerMoreRc = new Rectangle(px + cw - moreW, y, moreW, S(FooterH));
            AddZone("footer-nodes", footerNodesRc, true, true, false, OnOpenNodes);
            AddZone("footer-more", footerMoreRc, true, true, false, OnToggleMore);
            y = footerNodesRc.Bottom;

            // 原地内联展开「更多」工具抽屉（零外部浮窗！低高度工作区自动启用抽屉内滚轮滚动）
            if (model.MoreExpanded)
            {
                y += S(5);
                int mp = S(MorePad);
                int boxTop = y;
                int vpTop = boxTop + mp;
                int my = vpTop;
                int mw = cw - mp * 2;
                int mx = px + mp;

                int dnsTgl = model.DnsState == "on" ? 2 : model.DnsState == "off" ? 1 : 0;
                string dnsHint = model.DnsState == "custom" ? "自定义" : model.DnsState == "missing" ? "缺少配置" : null;
                AddMoreItem("more-dns", "shield", "DNS 覆写", dnsHint, new Rectangle(mx, my, mw, S(MoreTallRowH)), model.DnsEnabled, dnsTgl, false, true, OnToggleDns);
                my += S(MoreTallRowH);
                AddMoreItem("more-restart", "restart", "重启代理", null, new Rectangle(mx, my, mw, S(MoreRowH)), model.RestartEnabled, 0, false, true, OnRestart);
                my += S(MoreRowH);
                AddMoreItem("more-import", "import", "导入订阅", null, new Rectangle(mx, my, mw, S(MoreRowH)), model.ActionsEnabled, 0, false, false, OnOpenImport);
                my += S(MoreRowH);
                AddMoreItem("more-custom", "server", "自建节点", null, new Rectangle(mx, my, mw, S(MoreRowH)), model.ActionsEnabled, 0, false, false, OnOpenCustomNodes);
                my += S(MoreRowH);
                AddMoreItem("more-updates", "update", "更新中心", "套件、内核等", new Rectangle(mx, my, mw, S(MoreRowH)), true, 0, false, false, OnOpenUpdates);
                my += S(MoreRowH);
                AddMoreItem("more-rescue", "shield", "急救与体检", "一键修复", new Rectangle(mx, my, mw, S(MoreRowH)), true, 0, false, false, OnOpenRescue);
                my += S(MoreRowH);
                AddMoreItem("more-report", "report", "详细状态报告", null, new Rectangle(mx, my, mw, S(MoreRowH)), true, 0, false, false, OnOpenReport);
                my += S(MoreRowH);

                MoreItemLayout sep = new MoreItemLayout();
                sep.IsSeparator = true;
                sep.Rect = new Rectangle(mx, my, mw, S(MoreSepH));
                moreItems.Add(sep);
                my += S(MoreSepH);

                AddMoreItem("more-quit", "quit", "退出托盘", "内核不受影响", new Rectangle(mx, my, mw, S(MoreTallRowH)), true, 0, true, false, OnExitApp);
                my += S(MoreTallRowH);

                moreContentH = my - vpTop;
                int fullBoxH = moreContentH + mp * 2;
                int boxH = fullBoxH;
                if (maxLayoutHeight > 0)
                {
                    // 严格按真实剩余高度动态夹紧，总高绝不超过 maxLayoutHeight
                    int availBoxH = Math.Max(0, maxLayoutHeight - boxTop - S(PadBot));
                    if (availBoxH < fullBoxH) boxH = availBoxH;
                }

                moreBoxRc = new Rectangle(px, boxTop, cw, boxH);
                moreViewportRc = new Rectangle(mx, vpTop, mw, Math.Max(0, boxH - mp * 2));
                int maxMoreScroll = Math.Max(0, moreContentH - moreViewportRc.Height);
                if (moreScrollY > maxMoreScroll) moreScrollY = maxMoreScroll;
                if (moreScrollY < 0) moreScrollY = 0;
                y = moreBoxRc.Bottom;
            }
            else
            {
                moreBoxRc = Rectangle.Empty;
                moreViewportRc = Rectangle.Empty;
                moreContentH = 0;
                moreScrollY = 0;
            }

            totalH = y + S(PadBot);
            return new Size(width, totalH);
        }

        void AddMoreItem(string id, string glyph, string text, string hint, Rectangle rc, bool enabled, int toggleState, bool isDanger, bool keepOpen, Action click)
        {
            MoreItemLayout it = new MoreItemLayout();
            it.Id = id; it.Glyph = glyph; it.Text = text; it.Hint = hint;
            it.Rect = rc; it.Enabled = enabled; it.ToggleState = toggleState; it.IsDanger = isDanger;
            moreItems.Add(it);
            AddMoreZone(id, rc, enabled, keepOpen, click);
        }

        Size RelayoutNodes(int width)
        {
            int px = S(PadX), cw = width - px * 2, y = S(8);

            // 顶部栏：‹ 返回 | 切换节点 | 测速
            int topH = S(NodesTopH);
            int backW = S(58), testW = S(model.Testing ? 64 : 56);
            nodesBackRc = new Rectangle(px, y + S(2), backW, topH - S(4));
            nodesTestRc = new Rectangle(px + cw - testW, y + S(2), testW, topH - S(4));
            nodesTitleRc = Rectangle.FromLTRB(nodesBackRc.Right + S(4), y, nodesTestRc.Left - S(4), y + topH);
            AddZone("nodes-back", nodesBackRc, true, true, false, OnBackToMain);
            AddZone("nodes-test", nodesTestRc, model.Running && !model.Testing && !string.IsNullOrEmpty(model.ActiveGroup), true, false,
                delegate { if (OnTestGroup != null) OnTestGroup(model.ActiveGroup); });
            y += topH + S(6);

            // 策略组胶囊（自动流式换行，紧凑内距让 4 组默认单行对齐）
            if (model.Groups != null && model.Groups.Count > 0)
            {
                int gx = px, gy = y, pillH = S(GroupPillH), pillGapX = S(4), pillGapY = S(4);
                foreach (string gname in model.Groups)
                {
                    string g = gname;
                    int pw = Math.Min(cw, Measure(g, smallBold) + S(12));
                    if (gx > px && gx + pw > px + cw)
                    {
                        gx = px;
                        gy += pillH + pillGapY;
                    }
                    GroupPillLayout gp = new GroupPillLayout();
                    gp.Name = g;
                    gp.Rect = new Rectangle(gx, gy, pw, pillH);
                    gp.Active = string.Equals(g, model.ActiveGroup, StringComparison.Ordinal);
                    groupPills.Add(gp);
                    AddZone("group-" + g, gp.Rect, true, true, false, delegate { if (OnPickGroup != null) OnPickGroup(g); });
                    gx += pw + pillGapX;
                }
                y = gy + pillH + S(6);
            }

            nodesSepRc = new Rectangle(px + S(4), y, cw - S(8), Math.Max(1, S(1)));
            y += S(6);

            // 节点列表滚轮视口
            int rowH = S(NodeRowH), rowGap = S(NodeRowGap);
            int listW = cw;
            int ny = 0;
            if (model.Nodes != null && model.Nodes.Count > 0)
            {
                for (int i = 0; i < model.Nodes.Count; i++)
                {
                    NodeItem item = model.Nodes[i];
                    NodeRowLayout nr = new NodeRowLayout();
                    nr.Item = item;
                    nr.Rect = new Rectangle(px, y + ny, listW, rowH);
                    nodeRows.Add(nr);
                    string grp = model.ActiveGroup, raw = item.RawName;
                    AddZone("node-" + i, nr.Rect, model.Running, true, true, delegate { if (OnSelectNode != null) OnSelectNode(grp, raw); });
                    ny += rowH + rowGap;
                }
                if (ny > rowGap) ny -= rowGap;
            }
            else
            {
                ny = S(76);
            }
            nodeContentH = ny;
            int maxVp = S(NodesMaxViewportH);
            if (maxLayoutHeight > 0)
            {
                int availVp = Math.Max(0, maxLayoutHeight - y - S(PadBot));
                if (availVp < maxVp) maxVp = availVp;
            }
            int vpH = Math.Min(Math.Max(Math.Min(S(76), maxVp), nodeContentH), maxVp);
            nodesViewportRc = new Rectangle(px, y, cw, vpH);
            int maxScroll = Math.Max(0, nodeContentH - vpH);
            if (nodeScrollY > maxScroll) nodeScrollY = maxScroll;
            if (nodeScrollY < 0) nodeScrollY = 0;

            totalH = nodesViewportRc.Bottom + S(PadBot);
            return new Size(width, totalH);
        }

        // ── 绘制 ─────────────────────────────────────────────────
        protected override void OnPaint(PaintEventArgs e)
        {
            PaintSurface(e.Graphics, Width, Height, false);
        }

        void PaintSurface(Graphics g, int w, int h, bool previewMode)
        {
            g.Clear(theme.Bg);
            if (model.View == CockpitView.Nodes)
                PaintNodesView(g, w, h);
            else
                PaintMainView(g, w, h);

            if (!dwmRounded && !previewMode)
            {
                using (Pen p = new Pen(theme.SubtleBorder()))
                    g.DrawRectangle(p, 0, 0, w - 1, h - 1);
            }
        }

        bool IsHot(string id) { return hotIndex >= 0 && hotIndex < zones.Count && zones[hotIndex].Id == id; }

        void PaintMainView(Graphics g, int w, int h)
        {
            PaintHeaderCard(g);
            if (model.UpdateNotify) PaintUpdateInline(g);
            PaintModeBar(g);
            PaintDualTiles(g);
            PaintPanelButtons(g);
            PaintFooter(g);
            if (model.MoreExpanded) PaintMoreDrawer(g);
        }

        void PaintHeaderCard(Graphics g)
        {
            float r = S(14);
            TrayArt.PaintAuroraHeader(g, headerRc, r, theme, model.Live, scale);

            // 左侧可点击出口区悬停高光
            if (IsHot("header-exit") && model.Running)
            {
                Rectangle hoverRc = Rectangle.Inflate(headerExitRc, -S(3), -S(3));
                KitArt.FillRound(g, hoverRc, S(11), Color.FromArgb(theme.IsDark ? 24 : 38, theme.IsDark ? Color.White : theme.Primary));
            }

            // 开关绘制
            bool swOn = model.ProxyOn;
            bool swHot = IsHot("header-switch");
            if (swHot && model.CanToggleProxy)
                KitArt.FillRound(g, Rectangle.Inflate(headerSwitchRc, S(4), S(4)), S(15), Color.FromArgb(theme.IsDark ? 36 : 45, theme.Primary));

            Color track = swOn
                ? (model.CanToggleProxy ? theme.Primary : KitArt.Mix(theme.Primary, theme.Sc2, 0.5f))
                : (theme.IsDark ? theme.Sc3 : theme.Sc4);
            Color knob = swOn ? theme.OnPrimary : (theme.IsDark ? theme.OnV : theme.Sc0);
            Color outline = swOn ? Color.Empty : theme.Rim;
            KitArt.Switch(g, headerSwitchRc, swOn, track, knob, outline);

            // 状态行（呼吸点 + 精简状态）
            int lx = headerRc.Left + S(12);
            int rightLimit = headerSwitchRc.Left - S(10);
            int dotSize = S(7);
            int dotY = headerRc.Top + S(15);
            Color dotColor = model.Pending ? theme.Warn : model.Live ? theme.Primary : KitArt.Mix(theme.OnV, theme.Sc2, 0.55f);
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            if (model.Live || model.Pending)
            {
                using (SolidBrush halo = new SolidBrush(Color.FromArgb(theme.IsDark ? 68 : 56, dotColor)))
                    g.FillEllipse(halo, lx - S(3), dotY - S(3), dotSize + S(6), dotSize + S(6));
            }
            using (SolidBrush db = new SolidBrush(dotColor))
                g.FillEllipse(db, lx, dotY, dotSize, dotSize);
            g.SmoothingMode = old;

            Color statusColor = model.Live
                ? (theme.IsDark ? theme.OnV : KitArt.Mix(theme.On, theme.S2, 0.80f))
                : theme.OnV;
            TrayArt.DrawText(g, model.StatusText ?? "", smallFont,
                Rectangle.FromLTRB(lx + dotSize + S(6), headerRc.Top + S(10), rightLimit, headerRc.Top + S(27)),
                statusColor, StringAlignment.Near);

            // 出口主行（地区小标 + 当前出口名 + 钻入箭头 ›）
            int rowTop = headerRc.Top + S(31), rowBot = headerRc.Top + S(56);
            int chevW = model.Running ? S(13) : 0;
            int tx = lx;
            if (!string.IsNullOrEmpty(model.ExitCode))
            {
                int cw = S(24), ch = S(16);
                Rectangle chipRc = new Rectangle(tx, rowTop + (rowBot - rowTop - ch) / 2, cw, ch);
                Color accent = theme.ExitAccent(model.ExitCode);
                Color chipBg = theme.IsDark ? KitArt.Mix(accent, theme.Sc1, 0.28f) : KitArt.Mix(accent, theme.Sc0, 0.18f);
                Color chipInk = theme.IsDark ? theme.On : KitArt.Mix(accent, theme.On, 0.55f);
                TrayArt.Chip(g, model.ExitCode, chipRc, chipFont, chipBg, chipInk);
                tx += cw + S(6);
            }
            int textMaxW = Math.Max(0, rightLimit - chevW - tx);
            int measured = Measure(model.ExitTitle, titleFont);
            int drawW = Math.Min(textMaxW, measured + S(2));
            TrayArt.DrawText(g, model.ExitTitle ?? "", titleFont,
                new Rectangle(tx, rowTop, textMaxW, rowBot - rowTop),
                theme.On, StringAlignment.Near);
            if (model.Running && chevW > 0)
            {
                int cx = Math.Min(rightLimit - chevW, tx + drawW + S(2));
                KitArt.Glyph(g, "chevron", new RectangleF(cx, rowTop + S(6), S(13), S(13)), statusColor);
            }
        }

        void PaintUpdateInline(Graphics g)
        {
            bool hot = IsHot("update-toggle");
            Color bg = hot ? KitArt.Mix(theme.Pc, theme.Sc2, 0.72f) : KitArt.Mix(theme.Pc, theme.Sc1, 0.55f);
            KitArt.FillRound(g, updateBarRc, S(9), bg);
            TrayArt.StrokeRound(g, updateBarRc, S(9), Color.FromArgb(140, theme.Rim), Math.Max(1f, 1f * scale));

            TrayArt.Glyph(g, "update", new RectangleF(updateBarRc.Left + S(9), updateBarRc.Top + S(7), S(14), S(14)), theme.OnPc);
            string label = model.UpdateText ?? "";
            TrayArt.DrawText(g, label, smallBold,
                Rectangle.FromLTRB(updateBarRc.Left + S(27), updateBarRc.Top, updateBarRc.Right - S(24), updateBarRc.Bottom),
                theme.OnPc, StringAlignment.Near);
            TrayArt.Glyph(g, !updateBoxRc.IsEmpty ? "up" : "down",
                new RectangleF(updateBarRc.Right - S(20), updateBarRc.Top + S(8), S(12), S(12)), theme.OnPc);

            if (model.UpdateExpanded && !updateBoxRc.IsEmpty)
            {
                KitArt.FillRound(g, updateBoxRc, S(10), theme.Sc1);
                TrayArt.StrokeRound(g, updateBoxRc, S(10), theme.SubtleBorder(), Math.Max(1f, 1f * scale));
                PaintMiniActionButton(g, "update-apply", model.UpdateMany ? "去处理" : "立即更新", true);
                PaintMiniActionButton(g, "update-notes", "查看详情", false);
                PaintMiniActionButton(g, "update-snooze", "三天后提醒", false);
                PaintMiniActionButton(g, "update-skip", "跳过此版", false);
            }
        }

        void PaintMiniActionButton(Graphics g, string zoneId, string text, bool primary)
        {
            HitZone z = FindZone(zoneId);
            if (z == null) return;
            bool hot = IsHot(zoneId);
            Color bg = primary
                ? (hot ? KitArt.Mix(theme.Primary, theme.On, 0.85f) : theme.Primary)
                : (hot ? theme.Sc3 : theme.Sc2);
            Color fg = primary ? theme.OnPrimary : (z.Enabled ? theme.On : theme.DisabledText());
            KitArt.FillRound(g, z.Rect, S(7), bg);
            TrayArt.DrawText(g, text, primary ? smallBold : smallFont, z.Rect, fg, StringAlignment.Center);
        }

        void PaintModeBar(Graphics g)
        {
            KitArt.FillRound(g, modeTrackRc, S(11), theme.Sc2);
            TrayArt.StrokeRound(g, modeTrackRc, S(11), theme.SubtleBorder(), Math.Max(1f, 1f * scale));

            string[] keys = new string[] { "rule", "global", "direct" };
            string[] labels = new string[] { "规则", "全局", "直连" };
            for (int i = 0; i < 3; i++)
            {
                Rectangle pr = modeSegRcs[i];
                bool selected = model.Running && string.Equals(model.Mode, keys[i], StringComparison.OrdinalIgnoreCase);
                bool hot = IsHot("mode-" + keys[i]);
                if (selected)
                {
                    KitArt.FillRound(g, pr, S(8), theme.RaisedPlate());
                    TrayArt.StrokeRound(g, pr, S(8), theme.IsDark ? Color.FromArgb(145, theme.Rim) : theme.Line, Math.Max(1f, 1f * scale));
                }
                else if (hot && model.ModeEnabled)
                {
                    KitArt.FillRound(g, pr, S(8), theme.Sc3);
                }
                Color fg = selected ? theme.Primary : (model.ModeEnabled ? theme.OnV : theme.DisabledText());
                TrayArt.DrawText(g, labels[i], selected ? boldFont : textFont, pr, fg, StringAlignment.Center);
            }
        }

        void PaintDualTiles(Graphics g)
        {
            PaintToggleTile(g, tunTileRc, "tile-tun", "tun", "TUN 模式",
                model.TunBusy ? "切换中…" : (model.TunOn ? "已开启" : "已关闭"),
                model.TunOn, model.TunEnabled);
            PaintToggleTile(g, sysTileRc, "tile-sys", "sysproxy", "系统代理",
                model.SysProxyBusy ? "切换中…" : (model.SysProxyOn ? "已开启" : "已关闭"),
                model.SysProxyOn, model.SysProxyEnabled);
        }

        void PaintToggleTile(Graphics g, Rectangle rc, string zoneId, string glyph, string title, string sub, bool active, bool enabled)
        {
            bool hot = IsHot(zoneId) && enabled;
            float r = S(12);

            Color fill = active
                ? (hot ? KitArt.Mix(theme.Pc, theme.Primary, 0.85f) : theme.Pc)
                : (hot ? theme.Sc3 : theme.Sc1);
            Color border = active
                ? Color.FromArgb(theme.IsDark ? 190 : 175, theme.Primary)
                : theme.SubtleBorder();

            KitArt.FillRound(g, rc, r, fill);
            TrayArt.StrokeRound(g, rc, r, border, Math.Max(1f, 1f * scale));

            // 左侧圆角图标徽章
            int badgeSize = S(26);
            Rectangle badgeRc = new Rectangle(rc.Left + S(9), rc.Top + (rc.Height - badgeSize) / 2, badgeSize, badgeSize);
            Color badgeBg = active
                ? (theme.IsDark ? KitArt.Mix(theme.Primary, theme.Pc, 0.25f) : KitArt.Mix(theme.Primary, theme.Sc0, 0.16f))
                : theme.Sc3;
            Color iconColor = !enabled ? theme.DisabledText() : (active ? (theme.IsDark ? theme.OnPc : theme.Primary) : theme.OnV);
            KitArt.FillRound(g, badgeRc, S(8), badgeBg);
            TrayArt.Glyph(g, glyph, new RectangleF(badgeRc.Left + S(5), badgeRc.Top + S(5), badgeRc.Width - S(10), badgeRc.Height - S(10)), iconColor);

            // 右上角状态小圆点（一眼区分激活与否）
            int ind = S(6);
            RectangleF indRc = new RectangleF(rc.Right - S(12), rc.Top + S(9), ind, ind);
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            if (active)
            {
                using (SolidBrush sb = new SolidBrush(theme.Primary))
                    g.FillEllipse(sb, indRc);
            }
            else
            {
                using (Pen p = new Pen(theme.Line, Math.Max(1f, 1.2f * scale)))
                    g.DrawEllipse(p, indRc);
            }
            g.SmoothingMode = old;

            // 右侧两行文字
            int tx = badgeRc.Right + S(7);
            int tr = rc.Right - S(8);
            Color titleColor = !enabled ? theme.DisabledText() : (active ? theme.OnPc : theme.On);
            Color subColor = !enabled ? theme.DisabledText() : (active ? KitArt.Mix(theme.OnPc, theme.Pc, 0.82f) : theme.OnV);
            TrayArt.DrawText(g, title, tileBoldFont, new Rectangle(tx, rc.Top + S(8), tr - tx - S(6), S(17)), titleColor, StringAlignment.Near);
            TrayArt.DrawText(g, sub, smallFont, new Rectangle(tx, rc.Top + S(26), tr - tx, S(16)), subColor, StringAlignment.Near);
        }

        void PaintPanelButtons(Graphics g)
        {
            PaintActionPill(g, homeBtnRc, "btn-home", "gauge", "渡光面板", true);
            PaintActionPill(g, panelBtnRc, "btn-panel", "panel", "进阶面板", false);
        }

        void PaintActionPill(Graphics g, Rectangle rc, string zoneId, string glyph, string text, bool emphasize)
        {
            bool hot = IsHot(zoneId);
            Color fill = emphasize
                ? (hot ? KitArt.Mix(theme.Pc, theme.Sc2, 0.55f) : KitArt.Mix(theme.Pc, theme.Sc1, 0.34f))
                : (hot ? theme.Sc3 : theme.Sc2);
            Color border = emphasize ? Color.FromArgb(theme.IsDark ? 120 : 130, theme.Rim) : theme.SubtleBorder();
            KitArt.FillRound(g, rc, S(10), fill);
            TrayArt.StrokeRound(g, rc, S(10), border, Math.Max(1f, 1f * scale));

            int ico = S(14), gap = S(6), tw = Measure(text, emphasize ? boldFont : textFont);
            int total = ico + gap + tw;
            int sx = rc.Left + Math.Max(S(8), (rc.Width - total) / 2);
            Color icoCol = emphasize ? theme.Primary : theme.OnV;
            TrayArt.Glyph(g, glyph, new RectangleF(sx, rc.Top + (rc.Height - ico) / 2f, ico, ico), icoCol);
            TrayArt.DrawText(g, text, emphasize ? boldFont : textFont,
                Rectangle.FromLTRB(sx + ico + gap, rc.Top, rc.Right - S(6), rc.Bottom),
                theme.On, StringAlignment.Near);
        }

        void PaintFooter(Graphics g)
        {
            using (SolidBrush sb = new SolidBrush(theme.SubtleBorder()))
                g.FillRectangle(sb, footerSepRc);

            // 左侧：切节点 ›（带简洁余量提示）
            bool nodesHot = IsHot("footer-nodes");
            if (nodesHot) KitArt.FillRound(g, footerNodesRc, S(8), theme.Sc2);
            int nx = footerNodesRc.Left + S(6);
            TrayArt.Glyph(g, "nodes", new RectangleF(nx, footerNodesRc.Top + S(8), S(14), S(14)), theme.Primary);
            nx += S(19);
            string baseLabel = "切节点";
            int baseW = Measure(baseLabel, boldFont);
            TrayArt.DrawText(g, baseLabel, boldFont, new Rectangle(nx, footerNodesRc.Top, baseW + S(2), footerNodesRc.Height), theme.On, StringAlignment.Near);
            nx += baseW + S(4);

            if (!string.IsNullOrEmpty(model.QuotaHint))
            {
                string qText = "· " + model.QuotaHint;
                int room = footerNodesRc.Right - S(16) - nx;
                if (room >= S(36))
                {
                    int qw = Math.Min(room, Measure(qText, smallFont) + S(2));
                    TrayArt.DrawText(g, qText, smallFont, new Rectangle(nx, footerNodesRc.Top, qw, footerNodesRc.Height),
                        theme.ToneColor(model.QuotaTone), StringAlignment.Near);
                    nx += qw + S(2);
                }
            }
            TrayArt.Glyph(g, "chevron", new RectangleF(Math.Min(footerNodesRc.Right - S(15), nx), footerNodesRc.Top + S(9), S(12), S(12)), theme.OnV);

            // 右侧：更多 ▾ / 收起 ▴（原地内联展开，零飘窗）
            bool moreHot = IsHot("footer-more");
            if (model.MoreExpanded)
            {
                KitArt.FillRound(g, footerMoreRc, S(8), theme.Pc);
                TrayArt.StrokeRound(g, footerMoreRc, S(8), Color.FromArgb(140, theme.Rim), Math.Max(1f, 1f * scale));
            }
            else if (moreHot)
            {
                KitArt.FillRound(g, footerMoreRc, S(8), theme.Sc2);
            }

            string mLabel = model.MoreExpanded ? "收起" : "更多";
            Color mFg = model.MoreExpanded ? theme.OnPc : theme.OnV;
            int mw = Measure(mLabel, model.MoreExpanded ? smallBold : textFont);
            int mx = footerMoreRc.Left + Math.Max(S(6), (footerMoreRc.Width - mw - S(14)) / 2);
            TrayArt.DrawText(g, mLabel, model.MoreExpanded ? smallBold : textFont,
                new Rectangle(mx, footerMoreRc.Top, mw + S(2), footerMoreRc.Height), mFg, StringAlignment.Near);
            TrayArt.Glyph(g, model.MoreExpanded ? "up" : "down",
                new RectangleF(mx + mw + S(3), footerMoreRc.Top + S(9), S(12), S(12)), mFg);
        }

        void PaintMoreDrawer(Graphics g)
        {
            if (moreBoxRc.IsEmpty) return;
            KitArt.FillRound(g, moreBoxRc, S(11), theme.Sc1);
            TrayArt.StrokeRound(g, moreBoxRc, S(11), theme.SubtleBorder(), Math.Max(1f, 1f * scale));

            bool scrollable = !moreViewportRc.IsEmpty && moreContentH > moreViewportRc.Height;
            int sbReserve = scrollable ? S(7) : 0;

            GraphicsState gs = g.Save();
            g.SetClip(moreViewportRc);
            try
            {
                foreach (MoreItemLayout it in moreItems)
                {
                    Rectangle rc = it.Rect;
                    rc.Offset(0, -moreScrollY);
                    if (rc.Bottom < moreViewportRc.Top || rc.Top > moreViewportRc.Bottom) continue;
                    rc.Width -= sbReserve;

                    if (it.IsSeparator)
                    {
                        using (SolidBrush sb = new SolidBrush(theme.SubtleBorder()))
                            g.FillRectangle(sb, rc.Left + S(8), rc.Top + rc.Height / 2, rc.Width - S(16), Math.Max(1, S(1)));
                        continue;
                    }

                    bool hot = IsHot(it.Id) && it.Enabled;
                    if (hot)
                    {
                        Color hBg = it.IsDanger ? Color.FromArgb(theme.IsDark ? 110 : 140, theme.BadContainer) : theme.Sc3;
                        KitArt.FillRound(g, rc, S(7), hBg);
                    }

                    Color fg = !it.Enabled ? theme.DisabledText() : (it.IsDanger && hot ? theme.Bad : theme.On);
                    Color dim = !it.Enabled ? theme.DisabledText() : theme.OnV;
                    int x = rc.Left + S(8);
                    int right = rc.Right - S(8);

                    TrayArt.Glyph(g, it.Glyph, new RectangleF(x, rc.Top + (rc.Height - S(14)) / 2f, S(14), S(14)),
                        it.IsDanger ? (hot ? theme.Bad : dim) : (it.ToggleState == 2 ? theme.Primary : dim));
                    x += S(21);

                    if (it.ToggleState > 0)
                    {
                        int swW = S(28), swH = S(16);
                        Rectangle sw = new Rectangle(right - swW, rc.Top + (rc.Height - swH) / 2, swW, swH);
                        bool on = it.ToggleState == 2;
                        KitArt.Switch(g, sw, on,
                            on ? theme.Primary : (theme.IsDark ? theme.Sc3 : theme.Sc4),
                            on ? theme.OnPrimary : (theme.IsDark ? theme.OnV : theme.Sc0),
                            on ? Color.Empty : theme.Line);
                        right = sw.Left - S(8);
                    }
                    else if (!string.IsNullOrEmpty(it.Hint))
                    {
                        int hw = Measure(it.Hint, smallFont);
                        TrayArt.DrawText(g, it.Hint, smallFont,
                            Rectangle.FromLTRB(right - hw - S(2), rc.Top, right, rc.Bottom),
                            dim, StringAlignment.Far);
                        right -= hw + S(8);
                    }

                    TrayArt.DrawText(g, it.Text, textFont, Rectangle.FromLTRB(x, rc.Top, Math.Max(x, right), rc.Bottom), fg, StringAlignment.Near);
                }
            }
            finally { g.Restore(gs); }

            if (scrollable)
            {
                int track = moreViewportRc.Height - S(4);
                int thumb = Math.Max(S(20), track * moreViewportRc.Height / moreContentH);
                int maxScroll = moreContentH - moreViewportRc.Height;
                int top = moreViewportRc.Top + S(2) + (maxScroll <= 0 ? 0 : (track - thumb) * moreScrollY / maxScroll);
                KitArt.FillRound(g, new Rectangle(moreViewportRc.Right - S(4), top, S(3), thumb), S(1.5f), theme.Rim);
            }
        }

        // ── 单窗内钻入「切换节点」视图绘制 ──────────────────────
        void PaintNodesView(Graphics g, int w, int h)
        {
            // 顶部：‹ 返回 | 切换节点 | 测速
            bool backHot = IsHot("nodes-back");
            KitArt.FillRound(g, nodesBackRc, S(8), backHot ? theme.Sc3 : theme.Sc2);
            TrayArt.Glyph(g, "back", new RectangleF(nodesBackRc.Left + S(6), nodesBackRc.Top + S(7), S(13), S(13)), theme.On);
            TrayArt.DrawText(g, "返回", smallBold,
                Rectangle.FromLTRB(nodesBackRc.Left + S(20), nodesBackRc.Top, nodesBackRc.Right - S(4), nodesBackRc.Bottom),
                theme.On, StringAlignment.Near);

            TrayArt.DrawText(g, "切换节点", boldFont, nodesTitleRc, theme.On, StringAlignment.Center);

            bool testEnabled = model.Running && !model.Testing && !string.IsNullOrEmpty(model.ActiveGroup);
            bool testHot = IsHot("nodes-test") && testEnabled;
            KitArt.FillRound(g, nodesTestRc, S(8), testHot ? theme.Pc : theme.Sc2);
            Color tc = testEnabled ? theme.Primary : theme.DisabledText();
            TrayArt.Glyph(g, "bolt", new RectangleF(nodesTestRc.Left + S(7), nodesTestRc.Top + S(7), S(13), S(13)), tc);
            TrayArt.DrawText(g, model.Testing ? "测速中" : "测速", smallBold,
                Rectangle.FromLTRB(nodesTestRc.Left + S(21), nodesTestRc.Top, nodesTestRc.Right - S(4), nodesTestRc.Bottom),
                tc, StringAlignment.Near);

            // 策略组胶囊
            foreach (GroupPillLayout gp in groupPills)
            {
                bool hot = IsHot("group-" + gp.Name);
                Color bg = gp.Active ? theme.Pc : (hot ? theme.Sc3 : theme.Sc2);
                KitArt.FillRound(g, gp.Rect, S(12), bg);
                if (gp.Active)
                    TrayArt.StrokeRound(g, gp.Rect, S(12), Color.FromArgb(theme.IsDark ? 185 : 170, theme.Primary), Math.Max(1f, 1f * scale));
                Color fg = gp.Active ? theme.OnPc : theme.OnV;
                TrayArt.DrawText(g, gp.Name, gp.Active ? smallBold : smallFont, gp.Rect, fg, StringAlignment.Center);
            }

            using (SolidBrush sb = new SolidBrush(theme.SubtleBorder()))
                g.FillRectangle(sb, nodesSepRc);

            // 滚轮裁剪视口
            GraphicsState gsNodes = g.Save();
            g.SetClip(nodesViewportRc);
            try
            {
                if (nodeRows.Count == 0)
                {
                    string emptyMsg = !model.Running ? "代理未运行，开启后可切换节点" : "正在读取策略组与节点…";
                    TrayArt.DrawText(g, emptyMsg, smallFont, nodesViewportRc, theme.OnV, StringAlignment.Center);
                }
                else
                {
                    int sbReserve = nodeContentH > nodesViewportRc.Height ? S(7) : 0;
                    for (int i = 0; i < nodeRows.Count; i++)
                    {
                        NodeRowLayout nr = nodeRows[i];
                        Rectangle rc = nr.Rect;
                        rc.Offset(0, -nodeScrollY);
                        if (rc.Bottom < nodesViewportRc.Top || rc.Top > nodesViewportRc.Bottom) continue;
                        rc.Width -= sbReserve;

                        NodeItem item = nr.Item;
                        bool hot = IsHot("node-" + i) && model.Running;
                        if (item.Selected)
                        {
                            KitArt.FillRound(g, rc, S(9), theme.Pc);
                            TrayArt.StrokeRound(g, rc, S(9), Color.FromArgb(theme.IsDark ? 165 : 155, theme.Primary), Math.Max(1f, 1f * scale));
                        }
                        else if (hot)
                        {
                            KitArt.FillRound(g, rc, S(9), theme.Sc2);
                        }

                        int x = rc.Left + S(8);
                        int right = rc.Right - S(8);

                        // 当前节点对勾或小圆点占位
                        if (item.Selected)
                        {
                            KitArt.Glyph(g, "check", new RectangleF(x, rc.Top + S(9), S(14), S(14)), theme.IsDark ? theme.OnPc : theme.Primary);
                        }
                        x += S(18);

                        // 右侧延迟或子分组当前出口
                        if (item.IsGroup && !string.IsNullOrEmpty(item.SubNow))
                        {
                            int hw = Math.Min(S(76), Measure(item.SubNow, smallFont) + S(2));
                            TrayArt.DrawText(g, item.SubNow, smallFont,
                                Rectangle.FromLTRB(right - hw, rc.Top, right, rc.Bottom),
                                item.Selected ? theme.OnPc : theme.OnV, StringAlignment.Far);
                            right -= hw + S(6);
                        }
                        else
                        {
                            string dt = DelayText(item.Delay);
                            if (dt != null)
                            {
                                int dw = Measure(dt, smallBold) + S(2);
                                Color dc = DelayColor(item.Delay, item.Selected);
                                TrayArt.DrawText(g, dt, smallBold,
                                    Rectangle.FromLTRB(right - dw, rc.Top, right, rc.Bottom),
                                    dc, StringAlignment.Far);
                                right -= dw + S(6);
                            }
                        }

                        // 地区小标
                        if (!string.IsNullOrEmpty(item.Code))
                        {
                            int cw = S(22), ch = S(15);
                            Rectangle chipRc = new Rectangle(x, rc.Top + (rc.Height - ch) / 2, cw, ch);
                            Color acc = theme.ExitAccent(item.Code);
                            Color cBg = item.Selected
                                ? (theme.IsDark ? KitArt.Mix(theme.Primary, theme.Pc, 0.30f) : KitArt.Mix(theme.Primary, theme.Sc0, 0.22f))
                                : (theme.IsDark ? KitArt.Mix(acc, theme.Sc2, 0.26f) : KitArt.Mix(acc, theme.Sc0, 0.16f));
                            Color cInk = item.Selected ? theme.OnPc : (theme.IsDark ? theme.On : KitArt.Mix(acc, theme.On, 0.55f));
                            TrayArt.Chip(g, item.Code, chipRc, chipFont, cBg, cInk);
                            x += cw + S(6);
                        }

                        Color fg = item.Selected ? theme.OnPc : theme.On;
                        TrayArt.DrawText(g, item.DisplayName ?? "", item.Selected ? boldFont : textFont,
                            Rectangle.FromLTRB(x, rc.Top, Math.Max(x, right), rc.Bottom), fg, StringAlignment.Near);
                    }
                }
            }
            finally { g.Restore(gsNodes); }

            // 自定义细圆角滚动条
            if (nodeContentH > nodesViewportRc.Height)
            {
                int track = nodesViewportRc.Height - S(4);
                int thumb = Math.Max(S(24), track * nodesViewportRc.Height / nodeContentH);
                int maxScroll = nodeContentH - nodesViewportRc.Height;
                int top = nodesViewportRc.Top + S(2) + (maxScroll <= 0 ? 0 : (track - thumb) * nodeScrollY / maxScroll);
                KitArt.FillRound(g, new Rectangle(nodesViewportRc.Right - S(4), top, S(3), thumb), S(1.5f), theme.Rim);
            }
        }

        string DelayText(int ms)
        {
            if (ms > 0) return ms + " ms";
            if (ms == 0) return "超时";
            return null;
        }

        Color DelayColor(int ms, bool selected)
        {
            if (ms == 0) return theme.Bad;
            if (ms > 0 && ms < 200) return selected ? theme.OnPc : theme.Good;
            if (ms >= 200 && ms < 500) return theme.Warn;
            if (ms >= 500) return theme.Bad;
            return theme.OnV;
        }

        HitZone FindZone(string id)
        {
            for (int i = 0; i < zones.Count; i++)
                if (zones[i].Id == id) return zones[i];
            return null;
        }

        // ── 鼠标与键盘交互 ───────────────────────────────────────
        int HitTest(Point pt)
        {
            for (int i = zones.Count - 1; i >= 0; i--)
            {
                HitZone z = zones[i];
                if (!z.Enabled || z.Click == null) continue;
                if (z.InNodeScroll)
                {
                    if (!nodesViewportRc.Contains(pt)) continue;
                    Rectangle r = z.Rect;
                    r.Offset(0, -nodeScrollY);
                    if (r.Contains(pt)) return i;
                }
                else if (z.InMoreScroll)
                {
                    if (!moreViewportRc.Contains(pt)) continue;
                    Rectangle r = z.Rect;
                    r.Offset(0, -moreScrollY);
                    if (r.Contains(pt)) return i;
                }
                else if (z.Rect.Contains(pt))
                {
                    return i;
                }
            }
            return -1;
        }

        void SetHot(int idx)
        {
            if (idx == hotIndex) return;
            hotIndex = idx;
            Cursor = idx >= 0 ? Cursors.Hand : Cursors.Default;
            Invalidate();
        }

        void ScrollNodesTo(int y)
        {
            int max = Math.Max(0, nodeContentH - nodesViewportRc.Height);
            int ny = Math.Max(0, Math.Min(y, max));
            if (ny != nodeScrollY) { nodeScrollY = ny; Invalidate(); }
        }

        void ScrollMoreTo(int y)
        {
            int max = Math.Max(0, moreContentH - moreViewportRc.Height);
            int ny = Math.Max(0, Math.Min(y, max));
            if (ny != moreScrollY) { moreScrollY = ny; Invalidate(); }
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            if (model.View == CockpitView.Nodes && nodeContentH > nodesViewportRc.Height)
            {
                ScrollNodesTo(nodeScrollY - e.Delta / 120 * S(NodeRowH) * 2);
                SetHot(HitTest(e.Location));
            }
            else if (model.View == CockpitView.Main && model.MoreExpanded && moreContentH > moreViewportRc.Height)
            {
                ScrollMoreTo(moreScrollY - e.Delta / 120 * S(MoreRowH) * 2);
                SetHot(HitTest(e.Location));
            }
        }

        protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); SetHot(HitTest(e.Location)); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); SetHot(-1); }
        protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); if (e.Button == MouseButtons.Left) pressed = true; }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            bool was = pressed;
            pressed = false;
            if (!was || e.Button != MouseButtons.Left) return;
            int i = HitTest(e.Location);
            if (i >= 0) ActivateZone(i);
        }

        void ActivateZone(int i)
        {
            if (i < 0 || i >= zones.Count) return;
            HitZone z = zones[i];
            if (!z.Enabled || z.Click == null) return;
            Action act = z.Click;
            if (!z.KeepOpen) CloseMenu();
            BeginInvoke(act);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            switch (keyData)
            {
                case Keys.Escape:
                    if (model.View == CockpitView.Nodes && OnBackToMain != null) { OnBackToMain(); return true; }
                    if (model.MoreExpanded && OnToggleMore != null) { OnToggleMore(); return true; }
                    CloseMenu();
                    return true;
                case Keys.Left:
                    if (model.View == CockpitView.Nodes && OnBackToMain != null) { OnBackToMain(); return true; }
                    MoveHot(-1);
                    return true;
                case Keys.Up:
                    MoveHot(-1);
                    return true;
                case Keys.Down:
                case Keys.Tab:
                case Keys.Right:
                    MoveHot(1);
                    return true;
                case Keys.Enter:
                case Keys.Space:
                    if (hotIndex >= 0) ActivateZone(hotIndex);
                    return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        void MoveHot(int dir)
        {
            if (zones.Count == 0) return;
            int idx = hotIndex < 0 ? (dir > 0 ? -1 : zones.Count) : hotIndex;
            for (int k = 0; k < zones.Count; k++)
            {
                idx += dir;
                if (idx >= zones.Count) idx = 0;
                if (idx < 0) idx = zones.Count - 1;
                if (zones[idx].Enabled && zones[idx].Click != null)
                {
                    SetHot(idx);
                    if (zones[idx].InNodeScroll)
                    {
                        Rectangle r = zones[idx].Rect;
                        if (r.Top - nodeScrollY < nodesViewportRc.Top) ScrollNodesTo(r.Top - nodesViewportRc.Top);
                        else if (r.Bottom - nodeScrollY > nodesViewportRc.Bottom) ScrollNodesTo(r.Bottom - nodesViewportRc.Bottom);
                    }
                    else if (zones[idx].InMoreScroll)
                    {
                        Rectangle r = zones[idx].Rect;
                        if (r.Top - moreScrollY < moreViewportRc.Top) ScrollMoreTo(r.Top - moreViewportRc.Top);
                        else if (r.Bottom - moreScrollY > moreViewportRc.Bottom) ScrollMoreTo(r.Bottom - moreViewportRc.Bottom);
                    }
                    return;
                }
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) DisposeFonts();
            base.Dispose(disposing);
        }
    }

    // ═══════════════════════════ 离线高保真 GDI+ 渲染取证（--render-preview） ═══════════════════════════
    static class PreviewRenderer
    {
        public static void RenderAll(string outDir)
        {
            Directory.CreateDirectory(outDir);
            using (PopupMenu menu = new PopupMenu())
            {
                // 01: 主视图 · 深色雾紫晴图 · 175% DPI（168）
                Save(menu.RenderPreviewBitmap(MakeMainModel(true, true, false, false), TrayTheme.Create("mist-atlas", true), 168, true),
                    Path.Combine(outDir, "01-main-dark-mist.png"));

                // 02: 主视图 · 浅色雾紫晴图 · 175% DPI（展示双独立开关可同时亮起与高对比度）
                Save(menu.RenderPreviewBitmap(MakeMainModel(true, true, true, false), TrayTheme.Create("mist-atlas", false), 168, true),
                    Path.Combine(outDir, "02-main-light-mist.png"));

                // 03: 原地展开「更多」抽屉态 · 深色 · 175% DPI
                Save(menu.RenderPreviewBitmap(MakeMainModel(true, true, false, true), TrayTheme.Create("mist-atlas", true), 168, true),
                    Path.Combine(outDir, "03-expanded-more-dark.png"));

                // 04: 单窗内钻入「切换节点」视图 · 深色 · 175% DPI
                Save(menu.RenderPreviewBitmap(MakeNodesModel(), TrayTheme.Create("mist-atlas", true), 168, true),
                    Path.Combine(outDir, "04-nodes-drill-dark.png"));

                // 05: 代理关闭 / 直连态 · 深色 · 175% DPI
                Save(menu.RenderPreviewBitmap(MakeOffModel(), TrayTheme.Create("mist-atlas", true), 168, true),
                    Path.Combine(outDir, "05-off-state-dark.png"));

                // 06: 其余无绿配色对比条（赤陶松烟 / 紫藤樱雾 / 晚照藕荷 / 银杏桂月 / 晨沙暖岩 / 螺钿微霞 / 炭黑线路）
                RenderPalettesStrip(menu, Path.Combine(outDir, "06-palettes-strip.png"));

                // 07 / 08: 有新版（两样一起）与正在换内核
                CockpitModel up = MakeMainModel(true, true, false, false);
                up.UpdateNotify = up.UpdateExpanded = up.UpdateMany = up.UpdateCanSkip = true;
                up.UpdateText = "有新版：套件 1.3.0、内核 1.19.36";
                Save(menu.RenderPreviewBitmap(up, TrayTheme.Create("mist-atlas", true), 168, true), Path.Combine(outDir, "07-updates-dark.png"));
                CockpitModel now = MakeMainModel(true, true, false, false);
                now.UpdateNotify = now.UpdateBusy = true;
                now.UpdateText = "正在确认新内核…";
                Save(menu.RenderPreviewBitmap(now, TrayTheme.Create("mist-atlas", false), 168, true), Path.Combine(outDir, "08-switching-light.png"));
            }
        }

        static CockpitModel MakeMainModel(bool running, bool tunOn, bool sysOn, bool moreExpanded)
        {
            CockpitModel m = new CockpitModel();
            m.View = CockpitView.Main;
            m.Running = running;
            m.Live = running && (tunOn || sysOn);
            m.ProxyOn = m.Live;
            m.StatusText = "运行中 · 147 ms";
            m.ExitCode = "HK";
            m.ExitTitle = "香港 01 · IEPL";
            m.Mode = "rule";
            m.ModeEnabled = running;
            m.TunOn = tunOn;
            m.SysProxyOn = sysOn;
            m.QuotaHint = "剩 62.4G";
            m.QuotaTone = Tone.Dim;
            m.MoreExpanded = moreExpanded;
            m.DnsState = "on";
            return m;
        }

        static CockpitModel MakeOffModel()
        {
            CockpitModel m = new CockpitModel();
            m.View = CockpitView.Main;
            m.Running = false;
            m.Live = false;
            m.ProxyOn = false;
            m.StatusText = "代理已关 · 直连";
            m.ExitTitle = "未开启代理";
            m.Mode = "direct";
            m.ModeEnabled = false;
            m.TunOn = false;
            m.SysProxyOn = false;
            m.QuotaHint = "剩 62.4G";
            m.DnsState = "off";
            m.RestartEnabled = false;
            return m;
        }

        static CockpitModel MakeNodesModel()
        {
            CockpitModel m = new CockpitModel();
            m.View = CockpitView.Nodes;
            m.Running = true;
            m.Live = true;
            m.ProxyOn = true;
            m.Groups = new List<string>(new string[] { "默认出口", "香港组", "美国组", "全部节点" });
            m.ActiveGroup = "香港组";
            m.Nodes.Add(MakeNode("🇭🇰 香港 01 · IEPL", "HK", "香港 01 · IEPL", true, 48));
            m.Nodes.Add(MakeNode("🇭🇰 香港 02 · BGP", "HK", "香港 02 · BGP", false, 86));
            m.Nodes.Add(MakeNode("🇯🇵 日本 01 · 东京", "JP", "日本 01 · 东京", false, 71));
            m.Nodes.Add(MakeNode("🇸🇬 新加坡 01 · 狮城", "SG", "新加坡 01 · 狮城", false, 112));
            m.Nodes.Add(MakeNode("🇭🇰 香港 04 · 备用", "HK", "香港 04 · 备用", false, 312));
            m.Nodes.Add(MakeNode("🇹🇼 台湾 01 · 台北", "TW", "台湾 01 · 台北", false, 0));
            m.Nodes.Add(MakeNode("🇺🇸 美国 02 · 洛杉矶", "US", "美国 02 · 洛杉矶", false, 164));
            m.Nodes.Add(MakeNode("🇺🇸 美国 03 · 家宽", "US", "美国 03 · 家宽", false, 486));
            return m;
        }

        static NodeItem MakeNode(string raw, string code, string display, bool selected, int delay)
        {
            NodeItem n = new NodeItem();
            n.RawName = raw; n.Code = code; n.DisplayName = display; n.Selected = selected; n.Delay = delay;
            return n;
        }

        static void RenderPalettesStrip(PopupMenu menu, string path)
        {
            // 其余 7 套无绿配色（4 列 × 2 行，末格附赤陶松烟浅色对照，全面检验深浅双态）
            string[] ids = new string[]
            {
                "terracotta-pine", "wisteria-sakura", "sunset-lotus", "ginkgo-osmanthus",
                "amber-sand", "mother-of-pearl", "transit-classic", "terracotta-pine"
            };
            bool[] darks = new bool[]
            {
                true, false, true, false,
                true, false, true, false
            };
            string[] codes = new string[] { "JP", "HK", "US", "SG", "TW", "HK", "US", "JP" };
            string[] exits = new string[]
            {
                "日本 01 · 东京", "香港 01 · IEPL", "美国 02 · 洛杉矶", "新加坡 01 · 狮城",
                "台湾 01 · 台北", "香港 02 · BGP", "美国 01 · 圣何塞", "日本 02 · 大阪"
            };
            int[] delays = new int[] { 71, 48, 164, 112, 92, 86, 188, 94 };

            int dpi = 120; // 125% DPI 紧凑横条
            List<Bitmap> cards = new List<Bitmap>();
            List<string> captions = new List<string>();
            for (int i = 0; i < ids.Length; i++)
            {
                TrayTheme t = TrayTheme.Create(ids[i], darks[i]);
                CockpitModel m = MakeMainModel(true, i != 5, i % 3 == 1 || i == 5, false);
                m.ExitCode = codes[i];
                m.ExitTitle = exits[i];
                m.StatusText = "运行中 · " + delays[i] + " ms";
                cards.Add(menu.RenderPreviewBitmap(m, t, dpi, true));
                captions.Add(t.DisplayName + " · " + t.Id + " (" + (darks[i] ? "深色" : "浅色") + ")");
            }

            int cols = 4, rows = 2;
            int cellW = cards[0].Width, cellH = cards[0].Height;
            int gapX = 16, gapY = 20, labelH = 26, pad = 22;
            int outW = pad * 2 + cols * cellW + (cols - 1) * gapX;
            int outH = pad * 2 + rows * (cellH + labelH) + (rows - 1) * gapY;

            using (Bitmap bmp = new Bitmap(outW, outH, PixelFormat.Format32bppRgb))
            using (Graphics g = Graphics.FromImage(bmp))
            using (Font capFont = new Font(FontProbe.First("Microsoft YaHei UI", "Segoe UI") ?? "Segoe UI", 13f, FontStyle.Bold, GraphicsUnit.Pixel))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.FromArgb(255, 0x18, 0x16, 0x1D));

                for (int i = 0; i < cards.Count; i++)
                {
                    int col = i % cols, row = i / cols;
                    int x = pad + col * (cellW + gapX);
                    int y = pad + row * (cellH + labelH + gapY);
                    TrayArt.DrawText(g, captions[i], capFont, new Rectangle(x + 8, y, cellW - 16, labelH),
                        Color.FromArgb(255, 0xE6, 0xE0, 0xE9), StringAlignment.Center);
                    g.DrawImage(cards[i], x, y + labelH);
                }
                bmp.Save(path, ImageFormat.Png);
            }
            foreach (Bitmap b in cards) b.Dispose();
        }

        static void Save(Bitmap bmp, string path)
        {
            using (bmp) bmp.Save(path, ImageFormat.Png);
        }
    }

    // ═══════════════════════════ 工具 ═══════════════════════════
    static class KitText
    {
        public static string Plain(string name) { string code; return KitArt.SplitRegion(name, out code); }
    }

    static class FontProbe
    {
        public static string First(params string[] candidates)
        {
            foreach (string c in candidates)
            {
                try { using (new FontFamily(c)) return c; }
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

        public static int TrayIconSize()
        {
            int dpi = At(new Point(0, 0));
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
        [DllImport("wininet.dll", SetLastError = true)]
        public static extern bool InternetSetOptionW(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);

        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr OpenSCManager(string machine, string database, uint access);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr OpenService(IntPtr scm, string name, uint access);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool ChangeServiceConfig(IntPtr svc, uint type, uint start, uint errorControl, string binaryPath,
            string loadOrderGroup, IntPtr tagId, string dependencies, string startName, string password, string displayName);
        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool CloseServiceHandle(IntPtr h);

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
