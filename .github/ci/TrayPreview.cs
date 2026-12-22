// 把托盘菜单按给定状态画成 PNG（只在 CI / 本地预览用，不进托盘程序）：假的节点和流量，不连内核、不碰服务
using System;
using System.Collections;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Reflection;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace MihomoTray
{
    static class TrayPreview
    {
        const BindingFlags F = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;
        static void Set(object o, string f, object v) { o.GetType().GetField(f, F).SetValue(o, v); }
        static object Get(object o, string f) { return o.GetType().GetField(f, F).GetValue(o); }
        static object Call(object o, string m, params object[] a) { return o.GetType().GetMethod(m, F).Invoke(o, a); }

        const string Proxies = "{\"proxies\":{\"GLOBAL\":{\"type\":\"Selector\",\"now\":\"默认出口\",\"all\":[\"默认出口\",\"香港组\",\"美国组\",\"全部节点\"]}," +
            "\"默认出口\":{\"type\":\"Selector\",\"now\":\"香港组\",\"all\":[\"香港组\",\"美国组\",\"全部节点\",\"DIRECT\"]}," +
            "\"香港组\":{\"type\":\"Selector\",\"now\":\"🇭🇰 香港 01\",\"all\":[\"🇭🇰 香港 01\",\"🇭🇰 香港 02\"]}," +
            "\"美国组\":{\"type\":\"Selector\",\"now\":\"🇺🇸 美国 02\",\"all\":[\"🇺🇸 美国 02\"]}," +
            "\"全部节点\":{\"type\":\"Selector\",\"now\":\"家宽落地\",\"all\":[\"家宽落地\",\"自己的 VPS\",\"🇭🇰 香港 01\",\"🇭🇰 香港 02\",\"🇺🇸 美国 02\",\"🇯🇵 日本 01\",\"香港组\"]}," +
            "\"家宽落地\":{\"type\":\"Socks5\",\"history\":[{\"delay\":142}]},\"自己的 VPS\":{\"type\":\"Vless\",\"history\":[{\"delay\":0}]}," +
            "\"🇭🇰 香港 01\":{\"type\":\"Vless\",\"history\":[{\"delay\":86}]},\"🇭🇰 香港 02\":{\"type\":\"Vless\",\"history\":[{\"delay\":95}]}," +
            "\"🇺🇸 美国 02\":{\"type\":\"Vless\",\"history\":[{\"delay\":388}]},\"🇯🇵 日本 01\":{\"type\":\"Vless\",\"history\":[{\"delay\":920}]}}}";

        static void Shot(Form m, int dpi, Palette pal, string file)
        {
            Set(m, "pal", pal);
            Set(m, "dwmRounded", true);
            Size z = (Size)Call(m, "Relayout", dpi);
            m.Size = z;
            Rectangle[] rects = (Rectangle[])Get(m, "rects");
            IList rows = (IList)Get(m, "rows");
            for (int i = 0; i < rows.Count; i++)
            {
                Row r = (Row)rows[i];
                int need = r.Kind == RowKind.Item ? (int)Call(m, "RowWidth", r) : 0;
                if (need > rects[i].Width) Console.WriteLine("::warning::" + Path.GetFileName(file) + " 「" + r.Text + "」放不下：要 " + need + "，有 " + rects[i].Width);
            }
            using (Bitmap b = new Bitmap(z.Width, z.Height))
            {
                using (Graphics g = Graphics.FromImage(b))
                using (PaintEventArgs e = new PaintEventArgs(g, new Rectangle(Point.Empty, z))) Call(m, "OnPaint", e);
                b.Save(file, ImageFormat.Png);
            }
        }

        [STAThread]
        static int Main(string[] args)
        {
            string dir = args[0];
            int dpi = args.Length > 1 ? int.Parse(args[1]) : 192;
            Console.OutputEncoding = new System.Text.UTF8Encoding(false);
            Directory.CreateDirectory(dir);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            TrayApp app = new TrayApp();
            ((System.Windows.Forms.Timer)Get(app, "timer")).Stop();
            PopupMenu menu = (PopupMenu)Get(app, "menu");
            JavaScriptSerializer js = new JavaScriptSerializer();
            foreach (bool dark in new bool[] { true, false })
            {
                string t = dark ? "dark" : "light";
                Palette pal = dark ? Palette.Dark() : Palette.Light();
                Set(app, "busy", false);
                Set(app, "state", ServiceState.Running);
                Set(app, "subMode", true);
                Set(app, "mode", "rule");
                Set(app, "dnsState", "on");
                Set(app, "exitName", "🇭🇰 香港 01");
                Set(app, "exitRaw", "🇭🇰 香港 01");
                Set(app, "chain", new List<string> { "默认出口", "香港组", "🇭🇰 香港 01" });
                long exp = (long)(DateTime.UtcNow.AddDays(23) - new DateTime(1970, 1, 1)).TotalSeconds;
                Set(app, "sub", SubscriptionStatus.Parse(js.DeserializeObject("{\"updatedAt\":\"2026-12-22T02:00:00Z\",\"subscriptionInfo\":{\"Upload\":0,\"Download\":117600000000,\"Total\":200000000000,\"Expire\":" + exp + "}}") as Dictionary<string, object>));
                Call(app, "ApplySnapshot", ProxySnapshot.Parse(js.DeserializeObject(Proxies) as Dictionary<string, object>));
                Call(app, "UpdateUi");
                Call(app, "RebuildRows");
                Set(menu, "hot", ((IList)Get(menu, "rows")).IndexOf(((IList)Get(app, "groupRows"))[3]));
                Shot(menu, dpi, pal, Path.Combine(dir, "menu-" + t + ".png"));

                PopupMenu child = (PopupMenu)typeof(PopupMenu).GetConstructor(F, null, new Type[] { typeof(PopupMenu) }, null).Invoke(new object[] { menu });
                Set(child, "rows", Call(app, "NodeRows", "全部节点"));
                Set(child, "hot", 3);
                Shot(child, dpi, pal, Path.Combine(dir, "nodes-" + t + ".png"));
                Set(child, "hot", -1);
                Set(child, "rows", Call(app, "SubRows"));
                Shot(child, dpi, pal, Path.Combine(dir, "sub-" + t + ".png"));
                Set(child, "rows", ((Row)Get(app, "moreRow")).Submenu());
                Shot(child, dpi, pal, Path.Combine(dir, "more-" + t + ".png"));

                Set(app, "state", ServiceState.Stopped);
                Call(app, "ApplySnapshot", new object[] { null });
                Set(app, "sub", null);
                Call(app, "UpdateUi");
                Call(app, "RebuildRows");
                Shot(menu, dpi, pal, Path.Combine(dir, "stopped-" + t + ".png"));
                Set(app, "busy", true);
                Set(app, "busyText", "启动中…");
                Call(app, "UpdateUi");
                Shot(menu, dpi, pal, Path.Combine(dir, "busy-" + t + ".png"));
            }
            Console.WriteLine("::notice::托盘字体 " + ((Font)Get(menu, "textFont")).Name);
            Environment.Exit(0);
            return 0;
        }
    }
}
