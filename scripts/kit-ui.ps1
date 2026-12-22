# 套件窗口的外观（自建节点、导入）：一份 C#（WinForms，C# 5 语法），用到时由 Add-Type 现场编译，不带任何二进制。
# 配色、图标、线路条和托盘是同一份代码（>>> kit-art >>> 之间，和 tray\MihomoTray.cs 里的必须一致）。
# 放在 .ps1 里而不是 .cs：老版本的 update.cmd 只会带上 scripts\*.ps1。

# >>> kit-ui.cs >>>
$KitUiSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

namespace MihomoKit
{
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

    // ═══════════════════════════ 窗口公用 ═══════════════════════════
    static class Ui
    {
        public static Palette P = Palette.Light();
        public static float Scale = 1f;
        public static Font Text, Bold, Small, SmallBold, Title, Mono;

        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, string l);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string id);

        public static int S(float v) { return (int)Math.Round(v * Scale); }

        // powershell.exe 自己不声明 DPI 感知，不调这个的话 125% 以上窗口会被系统拉伸发糊
        public static void Init(string theme)
        {
            try { SetProcessDPIAware(); } catch { }
            float dpi = 96f;
            try { using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) dpi = Math.Max(96f, g.DpiX); } catch { }
            Use(Palette.ForWindows(theme, "AppsUseLightTheme"), dpi / 96f);
        }

        public static void Use(Palette p, float scale)
        {
            P = p;
            Scale = scale;
            Text = Make("Microsoft YaHei UI", 9f, FontStyle.Regular);
            Bold = Make("Microsoft YaHei UI", 9f, FontStyle.Bold);
            Small = Make("Microsoft YaHei UI", 8f, FontStyle.Regular);
            SmallBold = Make("Microsoft YaHei UI", 8f, FontStyle.Bold);
            Title = Make("Microsoft YaHei UI", 13.5f, FontStyle.Bold);
            Mono = Make("Consolas", 9.5f, FontStyle.Regular);
        }

        static Font Make(string name, float pt, FontStyle style) { return new Font(name, pt * 96f / 72f * Scale, style, GraphicsUnit.Pixel); }

        public static void Cue(TextBox t, string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            try { SendMessage(t.Handle, 0x1501 /* EM_SETCUEBANNER */, (IntPtr)1, text); } catch { }
        }

        public static void DarkScroll(Control c)
        {
            if (!P.IsDark) return;
            try { SetWindowTheme(c.Handle, "DarkMode_Explorer", null); } catch { }
        }

        public static void DarkTitle(Form f)
        {
            int on = P.IsDark ? 1 : 0;
            try { DwmSetWindowAttribute(f.Handle, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, ref on, 4); } catch { }
        }

        public const TextFormatFlags One = TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix |
                                           TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis;

        public static int Width(string s, Font f)
        {
            return string.IsNullOrEmpty(s) ? 0 : TextRenderer.MeasureText(s, f, new Size(int.MaxValue, int.MaxValue),
                TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix).Width;
        }

        public static Color ToneColor(string tone)
        {
            return tone == "good" ? P.Good : tone == "warn" ? P.Pending : tone == "bad" ? P.Bad : P.TextDim;
        }

        public static void Frame(Graphics g, Rectangle r, Color fill, Color border, float width)
        {
            KitArt.FillRound(g, r, S(7), border);
            KitArt.FillRound(g, RectangleF.Inflate(r, -width, -width), S(7) - width, fill);
        }
    }

    public class KitControl : Control
    {
        protected bool Hot;
        public KitControl()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.ResizeRedraw, true);
            BackColor = Ui.P.Back;
        }
        protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); Hot = true; Invalidate(); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); Hot = false; Invalidate(); }
        protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
        protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }
        protected override void OnEnabledChanged(EventArgs e) { base.OnEnabledChanged(e); Invalidate(); }
        protected override void OnTextChanged(EventArgs e) { base.OnTextChanged(e); Invalidate(); }
    }

    // 按钮：primary 主色实心 / plain 描边 / head 放在顶部色块上
    public sealed class KitButton : KitControl
    {
        readonly string kind, glyph;
        public KitButton(string text, string buttonKind, string glyphName)
        {
            kind = buttonKind;
            glyph = glyphName;
            Text = text;
            TabStop = true;
            SetStyle(ControlStyles.Selectable, true);
            AccessibleRole = AccessibleRole.PushButton;
            Cursor = Cursors.Hand;
            Fit();
        }
        public void Fit()
        {
            Size = new Size(Ui.Width(Text, kind == "primary" ? Ui.Bold : Ui.Text) + Ui.S(glyph == null ? 32 : 46), Ui.S(kind == "head" ? 28 : 34));
        }
        protected override void OnMouseDown(MouseEventArgs e) { Focus(); base.OnMouseDown(e); }
        protected override bool IsInputKey(Keys k) { return k == Keys.Enter || base.IsInputKey(k); }
        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter) { e.Handled = true; OnClick(EventArgs.Empty); }
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            Palette p = Ui.P;
            g.Clear(BackColor);
            Rectangle r = new Rectangle(0, 0, Width, Height);
            Color fg;
            bool ring = Focused && ShowFocusCues;
            if (kind == "primary")
            {
                Color c = !Enabled ? p.Muted : Hot ? KitArt.Mix(Color.Black, p.Fill, 0.14f) : p.Fill;
                if (ring) { KitArt.FillRound(g, r, Ui.S(8), p.Accent); r.Inflate(-Ui.S(2), -Ui.S(2)); KitArt.FillRound(g, r, Ui.S(6), BackColor); r.Inflate(-Ui.S(1), -Ui.S(1)); }
                KitArt.FillRound(g, r, Ui.S(7), c);
                fg = Enabled ? p.OnFill : Color.White;
            }
            else if (kind == "head")
            {
                fg = BackColor == p.HeadOn ? p.HeadInk : Color.White;
                KitArt.FillRound(g, r, Ui.S(7), KitArt.Mix(fg, BackColor, Hot || ring ? 0.30f : 0.16f));
            }
            else
            {
                Ui.Frame(g, r, Hot && Enabled ? p.Hover : p.Back, ring ? p.Accent : p.Border, ring ? 2f * Ui.Scale : Math.Max(1f, Ui.Scale));
                fg = Enabled ? p.Text : p.TextDisabled;
            }
            Font f = kind == "primary" ? Ui.Bold : Ui.Text;
            int tw = Ui.Width(Text, f), gw = glyph == null ? 0 : Ui.S(20), x = (Width - tw - gw) / 2;
            if (glyph != null) KitArt.Glyph(g, glyph, new RectangleF(x - Ui.S(1), 0, Ui.S(16), Height), fg);
            TextRenderer.DrawText(g, Text, f, new Rectangle(x + gw, 0, Width - x - gw, Height), fg, Ui.One | TextFormatFlags.Left);
        }
    }

    // 一个字段：上面是标签，下面是输入框 / 下拉 / 开关
    public sealed class KitField : KitControl
    {
        public readonly string Key, Kind; // text / list / combo / check
        public readonly bool Secret;
        public bool Wide;
        public string Help;
        public Action Changed;
        readonly string label;
        readonly TextBox box;
        string[] items = new string[0];
        string value = "";
        bool on, reveal;
        ToolStripDropDown drop;
        DateTime closedAt = DateTime.MinValue;

        public static int FullHeight { get { return Ui.S(66); } }

        public KitField(string key, string labelText, string kind, bool secret, string[] choices, string cue)
        {
            Key = key; label = labelText; Kind = kind; Secret = secret;
            if (choices != null) items = choices;
            Height = FullHeight;
            AccessibleName = labelText;
            if (kind == "text" || kind == "combo")
            {
                box = new TextBox();
                box.BorderStyle = BorderStyle.None;
                box.Font = key == "server" || key == "port" || secret ? Ui.Mono : Ui.Text;
                box.BackColor = Ui.P.Field;
                box.ForeColor = Ui.P.Text;
                box.AccessibleName = labelText;
                if (secret) box.UseSystemPasswordChar = true;
                box.TextChanged += delegate { if (Changed != null) Changed(); };
                box.GotFocus += delegate { Invalidate(); };
                box.LostFocus += delegate { Invalidate(); };
                Controls.Add(box);
                box.HandleCreated += delegate { Ui.Cue(box, cue); };
            }
            else
            {
                TabStop = true;
                SetStyle(ControlStyles.Selectable, true);
                AccessibleRole = kind == "check" ? AccessibleRole.CheckButton : AccessibleRole.ComboBox;
                if (kind == "list" && items.Length > 0) value = items[0];
            }
        }

        public string Value
        {
            get { return box != null ? box.Text.Trim() : value; }
            set
            {
                string v = value ?? "";
                if (box != null) box.Text = v;
                else
                {
                    if (Kind == "list" && Array.IndexOf(items, v) < 0) v = items.Length > 0 ? items[0] : "";
                    this.value = v;
                    if (Changed != null) Changed();
                }
                Invalidate();
            }
        }
        public int Index { get { return Array.IndexOf(items, value); } }
        public bool Checked { get { return on; } set { on = value; Invalidate(); if (Changed != null) Changed(); } }
        public void SetItems(string[] list) { items = list ?? new string[0]; }
        public void FocusBox() { if (box != null) { box.Focus(); box.SelectAll(); } else Focus(); }

        Rectangle BoxRect { get { return new Rectangle(0, Ui.S(20), Width, Ui.S(34)); } }
        bool HasArrow { get { return Kind == "list" || Kind == "combo"; } }
        Rectangle RevealRect { get { int w = Ui.S(40); return new Rectangle(Width - w, Ui.S(20), w, Ui.S(34)); } }

        protected override void OnLayout(LayoutEventArgs e)
        {
            base.OnLayout(e);
            if (box == null) return;
            Rectangle r = BoxRect;
            int right = Secret ? Ui.S(42) : HasArrow ? Ui.S(32) : Ui.S(10);
            box.SetBounds(Ui.S(10), r.Top + (r.Height - box.PreferredHeight) / 2, Math.Max(10, Width - Ui.S(10) - right), box.PreferredHeight);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            Palette p = Ui.P;
            g.Clear(BackColor);
            Rectangle r = BoxRect;
            bool focus = Focused || (box != null && box.Focused) || (drop != null && drop.Visible);
            if (Kind == "check")
            {
                Rectangle sw = new Rectangle(0, r.Top + (r.Height - Ui.S(20)) / 2, Ui.S(36), Ui.S(20));
                if (focus) KitArt.FillRound(g, Rectangle.Inflate(sw, Ui.S(3), Ui.S(3)), Ui.S(13), p.Hover);
                KitArt.Switch(g, sw, on, on ? p.Fill : p.Back, on ? p.OnFill : p.Muted, on ? Color.Empty : p.Muted);
                TextRenderer.DrawText(g, label, Ui.Text, new Rectangle(sw.Right + Ui.S(10), r.Top, Width - sw.Right - Ui.S(10), r.Height), p.Text, Ui.One | TextFormatFlags.Left);
                return;
            }
            TextRenderer.DrawText(g, label, Ui.Small, new Rectangle(0, 0, Width, Ui.S(17)), focus ? p.Accent : p.TextDim, Ui.One | TextFormatFlags.Left);
            Ui.Frame(g, r, p.Field, focus ? p.Accent : Hot ? p.Muted : p.Border, focus ? 1.6f * Ui.Scale : Math.Max(1f, Ui.Scale));
            if (box == null)
                TextRenderer.DrawText(g, value, Ui.Text, Rectangle.FromLTRB(Ui.S(10), r.Top, Width - Ui.S(32), r.Bottom), p.Text, Ui.One | TextFormatFlags.Left);
            if (HasArrow) KitArt.Glyph(g, "down", new RectangleF(Width - Ui.S(30), r.Top, Ui.S(18), r.Height), p.TextDim);
            if (Secret) TextRenderer.DrawText(g, reveal ? "隐藏" : "显示", Ui.Small, RevealRect, p.Accent, Ui.One | TextFormatFlags.HorizontalCenter);
            if (!string.IsNullOrEmpty(Help))
                TextRenderer.DrawText(g, Help, Ui.Small, new Rectangle(0, r.Bottom + Ui.S(5), Width, Height - r.Bottom - Ui.S(5)), p.TextDim,
                    TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.WordBreak | TextFormatFlags.Left);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            Cursor = (Kind == "check" || HasArrow || (Secret && RevealRect.Contains(e.Location))) && e.Y >= Ui.S(20) && e.Y < Ui.S(54) ? Cursors.Hand : Cursors.Default;
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (Kind == "check") { Focus(); if (BoxRect.Contains(e.Location)) Checked = !on; return; }
            if (Secret && RevealRect.Contains(e.Location)) { reveal = !reveal; box.UseSystemPasswordChar = !reveal; Invalidate(); return; }
            if (box != null) box.Focus(); else Focus();
            if (HasArrow && BoxRect.Contains(e.Location)) OpenDrop();
        }

        protected override bool IsInputKey(Keys k)
        {
            return (Kind == "list" && (k == Keys.Up || k == Keys.Down)) || base.IsInputKey(k);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (Kind == "check" && e.KeyCode == Keys.Space) { Checked = !on; e.Handled = true; }
            if (Kind != "list") return;
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.F4 || (e.Alt && e.KeyCode == Keys.Down)) { OpenDrop(); e.Handled = true; }
            else if (e.KeyCode == Keys.Down && Index < items.Length - 1) { Value = items[Index + 1]; e.Handled = true; }
            else if (e.KeyCode == Keys.Up && Index > 0) { Value = items[Index - 1]; e.Handled = true; }
        }

        void OpenDrop()
        {
            if (items.Length == 0 || (DateTime.UtcNow - closedAt).TotalMilliseconds < 200) return; // 再点一次 = 收起
            ListBox list = new ListBox();
            list.BorderStyle = BorderStyle.None;
            list.DrawMode = DrawMode.OwnerDrawFixed;
            list.ItemHeight = Ui.S(30);
            list.BackColor = Ui.P.Back;
            list.IntegralHeight = false;
            foreach (string s in items) list.Items.Add(s);
            list.SelectedIndex = Array.IndexOf(items, Value);
            list.Size = new Size(Width - Ui.S(10), Math.Min(items.Length, 9) * list.ItemHeight);
            list.DrawItem += delegate(object o, DrawItemEventArgs d)
            {
                if (d.Index < 0) return;
                bool sel = (d.State & DrawItemState.Selected) != 0;
                using (SolidBrush b = new SolidBrush(Ui.P.Back)) d.Graphics.FillRectangle(b, d.Bounds);
                if (sel) KitArt.FillRound(d.Graphics, d.Bounds, Ui.S(5), Ui.P.Hover);
                string t = items[d.Index].Length == 0 ? "（不填）" : items[d.Index];
                bool cur = items[d.Index] == Value;
                TextRenderer.DrawText(d.Graphics, t, cur ? Ui.Bold : Ui.Text, Rectangle.FromLTRB(d.Bounds.Left + Ui.S(9), d.Bounds.Top, d.Bounds.Right - Ui.S(6), d.Bounds.Bottom),
                    cur ? Ui.P.Accent : Ui.P.Text, Ui.One | TextFormatFlags.Left);
            };
            ToolStripControlHost host = new ToolStripControlHost(list);
            host.AutoSize = false;
            host.Size = list.Size;
            host.Margin = Padding.Empty;
            ToolStripDropDown dd = new ToolStripDropDown();
            dd.Padding = new Padding(Ui.S(4));
            dd.BackColor = Ui.P.Back;
            dd.Renderer = new DropRenderer();
            dd.Items.Add(host);
            Action pick = delegate
            {
                int i = list.SelectedIndex;
                dd.Close();
                if (i >= 0) Value = items[i];
            };
            list.MouseMove += delegate(object o, MouseEventArgs m) { int i = list.IndexFromPoint(m.Location); if (i >= 0 && i != list.SelectedIndex) list.SelectedIndex = i; };
            list.MouseUp += delegate(object o, MouseEventArgs m) { if (list.IndexFromPoint(m.Location) >= 0) pick(); };
            list.KeyDown += delegate(object o, KeyEventArgs k) { if (k.KeyCode == Keys.Enter || k.KeyCode == Keys.Space) { k.Handled = true; pick(); } };
            dd.Closed += delegate { closedAt = DateTime.UtcNow; drop = null; Invalidate(); if (box != null) box.Focus(); else Focus(); };
            drop = dd;
            Ui.DarkScroll(list);
            dd.Show(this, new Point(0, Ui.S(57)));
            list.Focus();
            Invalidate();
        }
    }

    sealed class DropRenderer : ToolStripRenderer
    {
        protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
        {
            using (SolidBrush b = new SolidBrush(Ui.P.Back)) e.Graphics.FillRectangle(b, e.AffectedBounds);
        }
        protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e)
        {
            using (Pen p = new Pen(Ui.P.Border)) e.Graphics.DrawRectangle(p, 0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1);
        }
    }

    // 顶部色块：小字、大标题、线路条（和托盘菜单顶部同一种画法）
    public sealed class KitHead : KitControl
    {
        string small = "", title = "", code;
        string[] stops;
        bool live = true;

        public void Set(string smallText, string titleText, string[] stopNames, bool isLive)
        {
            small = smallText;
            title = KitArt.SplitRegion(titleText, out code);
            stops = stopNames;
            live = isLive;
            BackColor = live ? Ui.P.HeadOn : Ui.P.HeadOff;
            foreach (Control c in Controls) c.BackColor = BackColor;
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            Color back = BackColor, ink = live ? Ui.P.HeadInk : Color.White, soft = KitArt.Mix(ink, back, 0.80f);
            g.Clear(back);
            int x = Ui.S(24), right = Width - Ui.S(24);
            int textRight = right;
            foreach (Control c in Controls) if (c.Visible) textRight = Math.Min(textRight, c.Left - Ui.S(12));
            TextRenderer.DrawText(g, small, Ui.Small, Rectangle.FromLTRB(x, Ui.S(14), textRight, Ui.S(32)), soft, Ui.One | TextFormatFlags.Left);
            int tx = x;
            if (code != null)
            {
                KitArt.Chip(g, code, new Rectangle(x, Ui.S(38), Ui.S(28), Ui.S(18)), Ui.SmallBold, KitArt.Mix(ink, back, 0.22f), ink);
                tx += Ui.S(36);
            }
            TextRenderer.DrawText(g, title, Ui.Title, Rectangle.FromLTRB(tx, Ui.S(33), textRight, Ui.S(60)), ink, Ui.One | TextFormatFlags.Left);
            if (stops != null)
                KitArt.Route(g, Rectangle.FromLTRB(x, Ui.S(75), right, Height - Ui.S(6)), stops, Ui.Small,
                    KitArt.Mix(ink, back, live ? 0.92f : 0.55f), soft, ink, back, Ui.P.Terminus, live, Ui.Scale);
        }
    }

    // 左侧节点列表：两行一项，右边是延迟
    public sealed class KitNodeList : KitControl
    {
        sealed class Item { public string Name, Code, Sub, Delay, Tone; }
        readonly List<Item> list = new List<Item>();
        int selected = -1, hover = -1, scroll;
        public Action<int> Picked;
        public string EmptyText = "";

        public KitNodeList() { TabStop = true; SetStyle(ControlStyles.Selectable, true); AccessibleRole = AccessibleRole.List; }
        int RowH { get { return Ui.S(54); } }
        public void Clear() { list.Clear(); hover = -1; if (selected >= 0) selected = -1; Invalidate(); }
        public void Add(string name, string sub, string delay, string tone)
        {
            Item it = new Item();
            it.Name = KitArt.SplitRegion(name, out it.Code);
            it.Sub = sub; it.Delay = delay; it.Tone = tone;
            list.Add(it);
            Invalidate();
        }
        public int Selected { get { return selected; } set { selected = value; Reveal(); Invalidate(); } }

        void Reveal()
        {
            if (selected < 0) return;
            if (selected * RowH < scroll) scroll = selected * RowH;
            else if ((selected + 1) * RowH > scroll + Height) scroll = (selected + 1) * RowH - Height;
        }
        void Pick(int i) { if (i < 0 || i >= list.Count) return; Selected = i; if (Picked != null) Picked(i); }
        int At(Point p) { int i = (p.Y + scroll) / RowH; return i >= 0 && i < list.Count ? i : -1; }

        protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); int i = At(e.Location); if (i != hover) { hover = i; Invalidate(); } }
        protected override void OnMouseLeave(EventArgs e) { hover = -1; base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); Focus(); Pick(At(e.Location)); }
        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            scroll = Math.Max(0, Math.Min(scroll - e.Delta / 120 * RowH, Math.Max(0, list.Count * RowH - Height)));
            Invalidate();
        }
        protected override bool IsInputKey(Keys k) { return k == Keys.Up || k == Keys.Down || base.IsInputKey(k); }
        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.KeyCode == Keys.Down) { Pick(Math.Min(list.Count - 1, selected + 1)); e.Handled = true; }
            if (e.KeyCode == Keys.Up) { Pick(Math.Max(0, selected - 1)); e.Handled = true; }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            Palette p = Ui.P;
            g.Clear(BackColor);
            if (list.Count == 0)
            {
                TextRenderer.DrawText(g, EmptyText, Ui.Text, new Rectangle(Ui.S(12), Ui.S(10), Width - Ui.S(24), Height), p.TextDim,
                    TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix | TextFormatFlags.Left);
                return;
            }
            for (int i = 0; i < list.Count; i++)
            {
                Item it = list[i];
                Rectangle r = new Rectangle(0, i * RowH - scroll, Width, RowH - Ui.S(2));
                if (r.Bottom < 0 || r.Top > Height) continue;
                bool sel = i == selected;
                if (sel || i == hover) KitArt.FillRound(g, r, Ui.S(8), sel ? p.Back : KitArt.Mix(p.Back, BackColor, 0.5f));
                if (sel && Focused && ShowFocusCues) Ui.Frame(g, r, p.Back, p.Accent, 1.5f * Ui.Scale);
                int x = r.Left + Ui.S(12), right = r.Right - Ui.S(12), top = r.Top + Ui.S(7);
                if (!string.IsNullOrEmpty(it.Delay))
                {
                    int w = Ui.Width(it.Delay, Ui.Text);
                    TextRenderer.DrawText(g, it.Delay, Ui.Text, Rectangle.FromLTRB(right - w - 2, top, right, top + Ui.S(20)), Ui.ToneColor(it.Tone), Ui.One | TextFormatFlags.Right);
                    right -= w + Ui.S(10);
                }
                int tx = x;
                if (it.Code != null)
                {
                    KitArt.Chip(g, it.Code, new Rectangle(x, top + Ui.S(2), Ui.S(24), Ui.S(16)), Ui.SmallBold, p.Hover, p.TextDim);
                    tx += Ui.S(31);
                }
                TextRenderer.DrawText(g, it.Name, Ui.Bold, Rectangle.FromLTRB(tx, top, right, top + Ui.S(20)), sel ? p.Accent : p.Text, Ui.One | TextFormatFlags.Left);
                TextRenderer.DrawText(g, it.Sub, Ui.Small, Rectangle.FromLTRB(x, top + Ui.S(21), r.Right - Ui.S(12), top + Ui.S(39)), p.TextDim, Ui.One | TextFormatFlags.Left);
            }
        }
    }

    public sealed class KitText : KitControl
    {
        public Color Ink = Ui.P.TextDim;
        public Font Face = Ui.Small;
        public bool Middle;
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(BackColor);
            Rectangle r = ClientRectangle;
            TextFormatFlags f = TextFormatFlags.WordBreak | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.Left | TextFormatFlags.EndEllipsis;
            if (Middle)
            {
                int h = TextRenderer.MeasureText(e.Graphics, Text, Face, new Size(r.Width, int.MaxValue), f).Height;
                if (h < r.Height) r = new Rectangle(0, (r.Height - h) / 2, r.Width, h + 2);
            }
            TextRenderer.DrawText(e.Graphics, Text, Face, r, Ink, f);
        }
    }

    // ═══════════════════════════ 自建节点窗口 ═══════════════════════════
    // 只管界面：字段定义、规则、保存都在 scripts\custom-node.ps1，通过下面这些 On… 回调连起来
    public sealed class NodeWindow : Form
    {
        public Action OnNew, OnSave, OnDelete, OnTest, OnUse, OnImport;
        public Action<int> OnPick;
        public bool Busy;

        readonly Dictionary<string, string[]> typeFields = new Dictionary<string, string[]>();
        readonly List<string> typeKeys = new List<string>(), typeLabels = new List<string>();
        readonly List<KitField> fields = new List<KitField>();
        readonly Dictionary<string, KitField> byKey = new Dictionary<string, KitField>();
        readonly Panel side = new Panel(), body = new Panel(), bar = new Panel();
        readonly KitNodeList list = new KitNodeList();
        readonly KitHead head = new KitHead();
        readonly KitText status = new KitText(), sideTitle = new KitText();
        KitButton btnNew, btnImport, btnSave, btnClose, btnTest, btnUse, btnDelete;
        bool editing;
        string dialerNone = "", delayText = "";

        public NodeWindow(string title, string iconPath)
        {
            Text = title;
            Font = Ui.Text;
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Ui.P.Back;
            KeyPreview = true;
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            ClientSize = new Size(Math.Min(Ui.S(960), wa.Width - Ui.S(40)), Math.Min(Ui.S(690), wa.Height - Ui.S(60)));
            MinimumSize = new Size(Math.Min(Ui.S(800), Width), Math.Min(Ui.S(520), Height));
            if (File.Exists(iconPath)) { try { Icon = new Icon(iconPath); } catch { } }
        }

        public void AddType(string key, string label, string[] keys) { typeKeys.Add(key); typeLabels.Add(label); typeFields[key] = keys; }

        public void AddField(string key, string label, string kind, bool secret, string[] items, string cue)
        {
            KitField f = new KitField(key, label, kind, secret, key == "type" ? typeLabels.ToArray() : items, cue);
            f.TabIndex = fields.Count;
            fields.Add(f);
            byKey[key] = f;
            body.Controls.Add(f);
        }

        public void Build(string noDialerText, string emptyText)
        {
            dialerNone = noDialerText;
            Palette p = Ui.P;
            side.BackColor = p.Field;
            side.Dock = DockStyle.Left;
            side.Width = Ui.S(292);
            sideTitle.Text = "自建节点";
            sideTitle.Face = Ui.Title;
            sideTitle.Ink = p.Text;
            sideTitle.BackColor = p.Field;
            list.BackColor = p.Field;
            list.EmptyText = emptyText;
            list.Picked = delegate(int i) { if (!Busy && OnPick != null) OnPick(i); };
            btnNew = Button(side, "新建", "plain", "plus", delegate { if (OnNew != null) OnNew(); });
            btnImport = Button(side, "导入分享链接或订阅…", "plain", "import", delegate { if (OnImport != null) OnImport(); });
            btnNew.BackColor = btnImport.BackColor = p.Field;
            side.Controls.Add(sideTitle);
            side.Controls.Add(list);
            side.Layout += delegate
            {
                int m = Ui.S(14), w = side.Width - m * 2;
                sideTitle.SetBounds(m + Ui.S(6), Ui.S(17), Ui.S(130), Ui.S(28));
                btnNew.Location = new Point(side.Width - m - btnNew.Width, Ui.S(14));
                btnImport.SetBounds(m, side.Height - Ui.S(15) - btnImport.Height, w, btnImport.Height);
                list.SetBounds(m, Ui.S(62), w, btnImport.Top - Ui.S(74));
            };

            head.Dock = DockStyle.Top;
            head.Height = Ui.S(116);
            btnTest = Button(head, "测速", "head", "bolt", delegate { if (OnTest != null) OnTest(); });
            btnUse = Button(head, "设为当前出口", "head", "check", delegate { if (OnUse != null) OnUse(); });
            btnDelete = Button(head, "删除", "head", "trash", delegate { if (OnDelete != null) OnDelete(); });
            head.Layout += delegate
            {
                int x = head.Width - Ui.S(20);
                foreach (KitButton b in new KitButton[] { btnDelete, btnUse, btnTest }) { x -= b.Width; b.Location = new Point(x, Ui.S(20)); x -= Ui.S(8); }
            };

            bar.Dock = DockStyle.Bottom;
            bar.Height = Ui.S(74);
            bar.BackColor = p.Back;
            bar.Paint += delegate(object o, PaintEventArgs e) { using (Pen pen = new Pen(p.Separator)) e.Graphics.DrawLine(pen, 0, 0, bar.Width, 0); };
            btnSave = Button(bar, "保存并生效", "primary", null, delegate { if (OnSave != null) OnSave(); });
            btnClose = Button(bar, "关闭", "plain", null, delegate { Close(); });
            status.Middle = true;
            bar.Controls.Add(status);
            bar.Resize += delegate { LayoutBar(); };

            body.Dock = DockStyle.Fill;
            body.AutoScroll = true;
            body.BackColor = p.Back;
            body.Resize += delegate { LayoutFields(); };
            body.HandleCreated += delegate { Ui.DarkScroll(body); };

            Panel main = new Panel();
            main.Dock = DockStyle.Fill;
            main.Controls.Add(body);
            main.Controls.Add(bar);
            main.Controls.Add(head);
            Controls.Add(main);
            Controls.Add(side);

            foreach (string k in new string[] { "name", "server", "port", "dialer" }) if (byKey.ContainsKey(k)) byKey[k].Changed = delegate { RefreshHead(); };
            if (byKey.ContainsKey("type")) byKey["type"].Changed = delegate { LayoutFields(); };
            HandleCreated += delegate { Ui.DarkTitle(this); };
            FormClosing += delegate(object o, FormClosingEventArgs e) { if (Busy) e.Cancel = true; };
            LayoutFields();
            LayoutBar();
            RefreshHead();
        }

        KitButton Button(Control host, string text, string kind, string glyph, Action click)
        {
            KitButton b = new KitButton(text, kind, glyph);
            b.Click += delegate { if (!Busy) click(); };
            host.Controls.Add(b);
            return b;
        }

        void LayoutBar()
        {
            if (btnSave == null) return;
            int y = (bar.Height - btnSave.Height) / 2;
            btnSave.Location = new Point(bar.Width - Ui.S(24) - btnSave.Width, y);
            btnClose.Location = new Point(btnSave.Left - Ui.S(10) - btnClose.Width, y);
            status.SetBounds(Ui.S(24), Ui.S(8), Math.Max(40, btnClose.Left - Ui.S(24 + 20)), bar.Height - Ui.S(16));
        }

        // 两列排字段：当前类型用得上的才显示；Wide 的独占一行
        void LayoutFields()
        {
            if (fields.Count == 0 || body.ClientSize.Width < 50) return;
            string[] want;
            if (!typeFields.TryGetValue(TypeKey, out want)) want = new string[0];
            body.SuspendLayout();
            int m = Ui.S(24), gap = Ui.S(20), y = body.AutoScrollPosition.Y + Ui.S(20);
            int full = body.ClientSize.Width - m * 2, half = (full - gap) / 2;
            List<KitField> show = new List<KitField>();
            foreach (KitField f in fields)
            {
                bool always = f.Key == "name" || f.Key == "type" || f.Key == "server" || f.Key == "port" || f.Key == "dialer";
                f.Visible = always || Array.IndexOf(want, f.Key) >= 0;
                if (always || Array.IndexOf(want, f.Key) >= 0) show.Add(f);
            }
            for (int i = 0; i < show.Count; )
            {
                KitField a = show[i++], b = !a.Wide && i < show.Count && !show[i].Wide ? show[i++] : null;
                bool checks = a.Kind == "check" && (b == null || b.Kind == "check"); // 整行都是开关：没有标签，收紧上方留白
                if (checks) y -= Ui.S(16);
                int h = KitField.FullHeight + (a.Help == null ? 0 : Ui.S(26));
                a.SetBounds(m, y, a.Wide ? full : half, h);
                if (b != null) b.SetBounds(m + half + gap, y, half, h);
                y += h;
            }
            body.AutoScrollMinSize = new Size(0, y - body.AutoScrollPosition.Y + Ui.S(8));
            body.ResumeLayout(false);
        }

        // ── 给脚本用的 ──────────────────────────────
        public string TypeKey
        {
            get { int i = byKey.ContainsKey("type") ? byKey["type"].Index : -1; return i >= 0 && i < typeKeys.Count ? typeKeys[i] : ""; }
            set { int i = typeKeys.IndexOf(value); byKey["type"].Value = typeLabels[i < 0 ? 0 : i]; }
        }
        public string[] FieldKeys { get { List<string> k = new List<string>(); foreach (KitField f in fields) k.Add(f.Key); return k.ToArray(); } }
        public bool IsCheck(string key) { return byKey[key].Kind == "check"; }
        public string GetText(string key) { string v = byKey[key].Value; return key == "dialer" && v == dialerNone ? "" : v; }
        public bool GetChecked(string key) { return byKey[key].Checked; }
        public void SetText(string key, string v) { byKey[key].Value = key == "dialer" && string.IsNullOrEmpty(v) ? dialerNone : v; }
        public void SetChecked(string key, bool v) { byKey[key].Checked = v; }
        public void SetDialers(string[] names)
        {
            List<string> all = new List<string> { dialerNone };
            all.AddRange(names);
            byKey["dialer"].SetItems(all.ToArray());
        }
        public void SetWide(string key, string help) { byKey[key].Wide = true; byKey[key].Help = help; }
        public void FocusField(string key) { byKey[key].FocusBox(); }
        public void ClearNodes() { list.Clear(); }
        public void AddNode(string name, string sub, string delay, string tone) { list.Add(name, sub, delay, tone); }
        public int SelectedNode { get { return list.Selected; } set { list.Selected = value; } }

        // 切到「编辑第几台」或「新建」
        public void SetEditing(bool isEditing, string delay)
        {
            editing = isEditing;
            delayText = delay ?? "";
            btnTest.Visible = btnUse.Visible = btnDelete.Visible = isEditing;
            body.AutoScrollPosition = Point.Empty;
            LayoutFields();
            RefreshHead();
        }

        public void SetStatus(string text, string tone)
        {
            status.Text = text;
            status.Ink = Ui.ToneColor(tone);
            status.Invalidate();
        }

        public void SetBusy(bool busy)
        {
            Busy = busy;
            UseWaitCursor = busy;
            btnSave.Enabled = !busy;
            Application.DoEvents();
        }

        void RefreshHead()
        {
            string name = GetText("name"), server = GetText("server"), port = GetText("port"), via = GetText("dialer");
            bool ready = server.Length > 0 && port.Length > 0;
            List<string> stops = new List<string> { "本机" };
            if (via.Length > 0) { string c; stops.Add(KitArt.SplitRegion(via, out c)); }
            stops.Add(ready ? "从 " + server + " 出去" : "填上地址和端口");
            string small = editing ? (delayText.Length > 0 ? "正在编辑 · " + delayText : "正在编辑") : "新建节点";
            head.Set(small, name.Length > 0 ? name : "给它起个名字", stops.ToArray(), ready);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys k)
        {
            if (k == (Keys.Control | Keys.S)) { if (!Busy && OnSave != null) OnSave(); return true; }
            if (k == Keys.Escape) { Close(); return true; }
            return base.ProcessCmdKey(ref msg, k);
        }
    }

    // ═══════════════════════════ 导入窗口 ═══════════════════════════
    public sealed class ImportWindow : Form
    {
        // 认一认粘贴的内容，返回 {总数, 说明}；由 import-subscription.ps1 提供
        public Func<string, string[]> OnInspect;
        readonly TextBox box = new TextBox();
        readonly KitHead head = new KitHead();
        readonly Panel frame = new Panel();
        readonly KitText found = new KitText();
        readonly KitButton ok, cancel, paste;
        readonly System.Windows.Forms.Timer wait = new System.Windows.Forms.Timer();

        public string Content { get { return box.Text; } set { box.Text = value; Inspect(); } }

        public ImportWindow(string iconPath)
        {
            Palette p = Ui.P;
            Text = "导入订阅 / 节点";
            Font = Ui.Text;
            AutoScaleMode = AutoScaleMode.None;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = p.Back;
            TopMost = true;
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            ClientSize = new Size(Math.Min(Ui.S(680), wa.Width - Ui.S(40)), Math.Min(Ui.S(500), wa.Height - Ui.S(60)));
            MinimumSize = new Size(Math.Min(Ui.S(520), Width), Math.Min(Ui.S(380), Height));
            if (File.Exists(iconPath)) { try { Icon = new Icon(iconPath); } catch { } }

            head.Dock = DockStyle.Top;
            head.Height = Ui.S(74);
            head.Set("订阅链接、分享链接、base64、Clash 节点配置，混在一起也行", "把链接粘贴到这里", null, true);

            box.Multiline = true;
            box.ScrollBars = ScrollBars.Vertical;
            box.WordWrap = true;
            box.AcceptsReturn = true;
            box.MaxLength = 0;
            box.BorderStyle = BorderStyle.None;
            box.Font = Ui.Mono;
            box.BackColor = p.Field;
            box.ForeColor = p.Text;
            box.AccessibleName = "要导入的内容";
            box.TextChanged += delegate { wait.Stop(); wait.Start(); };
            box.HandleCreated += delegate { Ui.DarkScroll(box); };
            frame.Controls.Add(box);
            frame.BackColor = p.Back;
            frame.Paint += delegate(object o, PaintEventArgs e)
            {
                Ui.Frame(e.Graphics, frame.ClientRectangle, p.Field, box.Focused ? p.Accent : p.Border, box.Focused ? 1.6f * Ui.Scale : Math.Max(1f, Ui.Scale));
            };
            box.GotFocus += delegate { frame.Invalidate(); };
            box.LostFocus += delegate { frame.Invalidate(); };

            ok = new KitButton("导入", "primary", null);
            cancel = new KitButton("取消", "plain", null);
            paste = new KitButton("从剪贴板粘贴", "plain", "paste");
            ok.Click += delegate { DialogResult = DialogResult.OK; };
            cancel.Click += delegate { DialogResult = DialogResult.Cancel; };
            paste.Click += delegate { try { string t = Clipboard.GetText(); if (t.Length > 0) Content = t; } catch { } };
            found.Middle = true;
            Controls.AddRange(new Control[] { frame, found, paste, cancel, ok, head });
            wait.Interval = 300;
            wait.Tick += delegate { Inspect(); };
            HandleCreated += delegate { Ui.DarkTitle(this); };
            Shown += delegate { Activate(); box.Focus(); box.SelectionStart = box.TextLength; };
            Inspect();
        }

        void Inspect()
        {
            wait.Stop();
            string t = box.Text;
            string n = null, note = "一行一条。只贴一条订阅链接时，会当作主订阅。", tone = "dim";
            if (t.Trim().Length > 0 && OnInspect != null)
            {
                try
                {
                    string[] r = OnInspect(t);
                    if (r != null && r.Length > 1) { n = r[0]; note = r[1]; tone = n == "0" ? "bad" : "good"; }
                }
                catch { note = ""; } // 只是预览，认不出来也不挡导入
            }
            found.Text = note;
            found.Ink = Ui.ToneColor(tone);
            ok.Text = n != null && n != "0" ? "导入 " + n + " 项" : "导入";
            ok.Enabled = t.Trim().Length > 0;
            ok.Fit();
            PerformLayout();
        }

        protected override void OnLayout(LayoutEventArgs e)
        {
            base.OnLayout(e);
            if (ok == null) return;
            int m = Ui.S(24), w = ClientSize.Width, y = ClientSize.Height - Ui.S(18) - ok.Height;
            ok.Location = new Point(w - m - ok.Width, y);
            cancel.Location = new Point(ok.Left - Ui.S(10) - cancel.Width, y);
            paste.Location = new Point(m, y);
            found.SetBounds(m, y - Ui.S(44), w - m * 2, Ui.S(36));
            frame.SetBounds(m, head.Height + Ui.S(18), w - m * 2, found.Top - head.Height - Ui.S(24));
            box.SetBounds(Ui.S(12), Ui.S(10), frame.Width - Ui.S(16), frame.Height - Ui.S(20));
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys k)
        {
            if (k == Keys.Escape) { DialogResult = DialogResult.Cancel; return true; }
            if (k == (Keys.Control | Keys.Enter) && ok.Enabled) { DialogResult = DialogResult.OK; return true; }
            return base.ProcessCmdKey(ref msg, k);
        }
    }

    // 供脚本调用的入口（PowerShell 里拿不到 internal 的 Ui）
    public static class KitUi
    {
        public static void Init(string theme) { Ui.Init(theme); }
        public static void Preview(bool dark, float scale) { Ui.Use(dark ? Palette.Dark() : Palette.Light(), scale); }
    }
}
'@
# <<< kit-ui.cs <<<

# 编译并初始化；失败抛错，由调用方决定退路。$Theme：auto（跟随 Windows 的应用深浅色）/ dark / light
function Initialize-KitUi([string]$Theme = 'auto') {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if (-not ('MihomoKit.KitUi' -as [type])) {
        $refs = @('System.Windows.Forms', 'System.Drawing')
        if ($PSVersionTable.PSEdition -eq 'Core') {
            $refs = @([System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object {
                -not $_.IsDynamic -and $_.Location -and $_.GetName().Name -match '^(System\.(Windows\.Forms|Drawing|ComponentModel|Runtime|Collections|Private|ObjectModel|Diagnostics)|Microsoft\.Win32|netstandard)'
            } | ForEach-Object { $_.Location })
            $refs += @('System.Drawing.Common', 'System.Drawing.Primitives', 'System.Windows.Forms.Primitives', 'System.ComponentModel.Primitives',
                       'System.Collections', 'System.Runtime.InteropServices', 'Microsoft.Win32.Registry', 'Microsoft.Win32.Primitives')
        }
        Add-Type -TypeDefinition $KitUiSource -ReferencedAssemblies $refs -ErrorAction Stop
    }
    [MihomoKit.KitUi]::Init($Theme)
    [System.Windows.Forms.Application]::EnableVisualStyles()
}
