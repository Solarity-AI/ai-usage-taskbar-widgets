// WidgetStrip.cs: a shared strip across the top of the primary monitor that the Solarity taskbar widgets sit on
// instead of the taskbar. Windows reserves it like a second taskbar (an AppBar), so maximized windows stop below it
// and the taskbar, which Quick Settings lifts above every always-on-top window, can no longer cover the pills.
//
// The same file ships in every Solarity taskbar widget; change all copies together.
// Keep the copies identical; bump Version when you change it.
//
// Contract for the widgets:
//   * Strip.Find() returns the strip window (class "SolarityWidgetStrip") or IntPtr.Zero. When it does not exist, the
//     widget falls back to the taskbar and places its pill itself.
//   * Strip.Ensure() is called from the widget's UI thread on its housekeeping timer. The first widget to call it
//     creates the strip and keeps it for its lifetime (a named mutex makes sure only one does); when that widget
//     exits, the next Ensure() in another widget creates it again.
//   * Strip.Close() on exit gives the reserved space back.
//   * HKCU\Software\Solarity\WidgetStrip  Enabled (DWORD) = 0 turns the strip off: no widget creates it, the
//     current host removes it, and every pill goes back to the taskbar.
//
// Version 2: the strip's host places every pill, so there is exactly 1 writer of pill positions.
//   * Strip.Managed(strip) is true when the strip's host is version 2 or later. Then the widget calls
//     Strip.Join(pill, id) and never moves its pill itself: no x/y in SetWindowPos, UpdateLayeredWindow, WPF
//     Left/Top. To redraw at a new size it asks Strip.Keep(pill, w, h, out x, out y) for the spot that keeps its
//     right edge where the host put it, and reads its live window rect (GetWindowRect) for hover and the card.
//   * The host packs the joined pills right to left from the strip's right edge in a fixed order (DefaultOrder, or
//     HKCU\Software\Solarity\WidgetStrip  Order (REG_SZ), ids right to left, comma separated), 1 gap between them,
//     each centred vertically, on a 200 ms timer and whenever a widget calls Relayout(). Windows that did not join
//     (anything else always-on-top) never move a pill.
//   * Dragging: Strip.Dragging(pill, true) while the user drags (the host leaves it alone and keeps its slot), then
//     Strip.Dropped(pill) saves the new order from the pills' centres and lays them out again.
//   * When Managed() is false (no strip, or a version 1 host) the widget keeps its own placement, as in version 1;
//     a widget on the taskbar calls Strip.Leave(pill).
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace SolarityWidgets
{
    public static class Strip
    {
        public const int Version = 3;   // 3: a screenshot overlay no longer hides the strip
        public const string ClassName = "SolarityWidgetStrip";
        public const int HeightDip = 40;
        const string MutexName = "Local\\SolarityWidgetStrip.Host";
        const string SettingsKey = "Software\\Solarity\\WidgetStrip";
        const string LayoutProp = "SolarityLayout";    // on the strip: its host's Version
        const string PillProp = "SolarityPill";        // on a pill: the global atom of its id
        const string DragProp = "SolarityDragging";    // on a pill: set while its widget drags it
        const int WM_APP_BAR = 0x8000 + 0x2F1;   // WM_APP + n: our AppBar callback
        const int WM_RELAYOUT = 0x8000 + 0x2F2;  // posted by any widget: lay the pills out now
        const int TimerId = 0x5357, TimerMs = 200, HiddenGraceMs = 1500;

        // Right to left: the first id sits at the strip's right edge. Unknown ids follow, sorted by id.
        public static readonly string[] DefaultOrder = { "ci", "remote-hw", "claude", "codex", "antigravity", "ai-sync", "hw", "qa", "fleet" };

        static IntPtr hwnd = IntPtr.Zero;
        static Mutex mutex;
        static WndProcDelegate proc;             // kept alive: the window procedure must never be collected
        static uint taskbarCreated;
        static bool registered, fullscreen, laying;
        static RECT lastSet;                     // what ABM_SETPOS last got: never re-send the same (it broadcasts a work-area change)
        static readonly Dictionary<IntPtr, int> seenAt = new Dictionary<IntPtr, int>();     // host: when each pill was last visible
        static readonly Dictionary<IntPtr, RECT> seenRect = new Dictionary<IntPtr, RECT>();  // host: its rect then
        static string[] order; static int orderAt;

        public static bool Hosting { get { return hwnd != IntPtr.Zero; } }

        public static IntPtr Find()
        {
            if (!Enabled()) return IntPtr.Zero;
            IntPtr h = FindWindowW(ClassName, null);
            return h != IntPtr.Zero && IsWindowVisible(h) ? h : IntPtr.Zero;
        }

        public static bool Enabled()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(SettingsKey))
                {
                    object v = k == null ? null : k.GetValue("Enabled");
                    return !(v is int) || (int)v != 0;
                }
            }
            catch { return true; }
        }

        // Creates the strip when no widget has one yet; returns the strip window or IntPtr.Zero.
        public static IntPtr Ensure()
        {
            try
            {
                if (!Enabled()) { Close(); return IntPtr.Zero; }
                if (hwnd != IntPtr.Zero) return fullscreen ? IntPtr.Zero : hwnd;
                IntPtr other = FindWindowW(ClassName, null);
                if (other != IntPtr.Zero) return IsWindowVisible(other) ? other : IntPtr.Zero;
                if (mutex == null) mutex = new Mutex(false, MutexName);
                bool owned;
                try { owned = mutex.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                if (!owned) return IntPtr.Zero;   // another widget is creating it right now
                Create();
                return hwnd;
            }
            catch { return IntPtr.Zero; }
        }

        public static void Close()
        {
            if (hwnd != IntPtr.Zero)
            {
                try { KillTimer(hwnd, new IntPtr(TimerId)); RemovePropW(hwnd, LayoutProp); } catch { }
                Unregister();
                DestroyWindow(hwnd);
                hwnd = IntPtr.Zero;
            }
            if (mutex != null)
            {
                try { mutex.ReleaseMutex(); } catch { }
                mutex.Dispose(); mutex = null;
            }
        }

        // ------------------------------------------------------------------ version 2: the host places the pills
        // True when strip is a strip whose host lays the pills out (version 2 or later).
        public static bool Managed(IntPtr strip)
        {
            try { return strip != IntPtr.Zero && GetPropW(strip, LayoutProp).ToInt64() >= 2; } catch { return false; }
        }

        public static bool Managed() { return Managed(Find()); }

        // Puts the pill under the host's layout as id (one of DefaultOrder, lower case). Cheap to call on every tick.
        public static void Join(IntPtr pill, string id)
        {
            try
            {
                if (pill == IntPtr.Zero || string.IsNullOrEmpty(id) || GetPropW(pill, PillProp) != IntPtr.Zero) return;
                ushort atom = GlobalAddAtomW(id.Trim().ToLowerInvariant());
                if (atom == 0) return;
                SetPropW(pill, PillProp, new IntPtr(atom));
                Relayout();
            }
            catch { }
        }

        // Takes the pill out of the host's layout (the widget went back to the taskbar or is closing).
        public static void Leave(IntPtr pill)
        {
            try
            {
                if (pill == IntPtr.Zero || GetPropW(pill, PillProp) == IntPtr.Zero) return;
                RemovePropW(pill, PillProp); RemovePropW(pill, DragProp);
                Relayout();
            }
            catch { }
        }

        public static bool Joined(IntPtr pill)
        {
            try { return pill != IntPtr.Zero && GetPropW(pill, PillProp) != IntPtr.Zero; } catch { return false; }
        }

        // Asks the host to lay the pills out now instead of at its next tick.
        public static void Relayout()
        {
            try
            {
                IntPtr s = FindWindowW(ClassName, null);
                if (s != IntPtr.Zero) PostMessageW(s, WM_RELAYOUT, IntPtr.Zero, IntPtr.Zero);
            }
            catch { }
        }

        // Where a joined pill draws a w x h bitmap: its right edge stays where the host put it, centred in the strip.
        // A pill that has no size yet starts at the strip's right edge; the host moves it to its slot.
        public static void Keep(IntPtr pill, int w, int h, out int x, out int y)
        {
            RECT s = new RECT(), r = new RECT();
            IntPtr strip = FindWindowW(ClassName, null);
            bool haveStrip = strip != IntPtr.Zero && GetWindowRect(strip, out s) && s.Bottom > s.Top;
            bool havePill = GetWindowRect(pill, out r) && r.Right > r.Left && r.Bottom > r.Top;
            int right = havePill ? r.Right : haveStrip ? s.Right - Gap(s.Bottom - s.Top) : r.Right;
            x = right - w;
            y = haveStrip ? s.Top + (s.Bottom - s.Top - h) / 2 : r.Top;
            if (!havePill || r.Right - r.Left != w || r.Bottom - r.Top != h) Relayout();
        }

        public static void Dragging(IntPtr pill, bool on)
        {
            try
            {
                if (on) SetPropW(pill, DragProp, new IntPtr(1));
                else RemovePropW(pill, DragProp);
            }
            catch { }
        }

        // The user dropped a dragged pill: the pills' order right to left by their centres becomes the saved Order.
        public static void Dropped(IntPtr pill)
        {
            Dragging(pill, false);
            try
            {
                List<Pill> all = Collect(false);
                all.Sort(delegate(Pill a, Pill b) { return (b.R.Left + b.R.Right).CompareTo(a.R.Left + a.R.Right); });
                List<string> ids = new List<string>();
                foreach (Pill p in all) if (!ids.Contains(p.Id)) ids.Add(p.Id);
                foreach (string id in CurrentOrder()) if (!ids.Contains(id)) ids.Add(id);
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(SettingsKey)) k.SetValue("Order", string.Join(",", ids.ToArray()), RegistryValueKind.String);
                order = null;
            }
            catch { }
            Relayout();
        }

        // The gap between pills (and at the strip's right edge) for a strip stripPx pixels tall: 6 DIP.
        public static int Gap(int stripPx) { return (int)Math.Round(6.0 * stripPx / HeightDip, MidpointRounding.AwayFromZero); }

        // A pill's place in the order: its index in order, else after all of them by id.
        public static int Rank(string id, string[] order)
        {
            for (int i = 0; i < order.Length; i++) if (order[i] == id) return i;
            return order.Length;
        }

        public static string[] ParseOrder(string text)
        {
            List<string> ids = new List<string>();
            if (!string.IsNullOrEmpty(text))
                foreach (string part in text.Split(','))
                {
                    string id = part.Trim().ToLowerInvariant();
                    if (id.Length > 0 && !ids.Contains(id)) ids.Add(id);
                }
            return ids.Count > 0 ? ids.ToArray() : (string[])DefaultOrder.Clone();
        }

        // The layout itself, kept pure for the self-tests: pills given right to left (their final order), each w x h;
        // returns their top-left corners, packed from the strip's right edge with 1 gap, centred vertically.
        public static int[][] Pack(RECT strip, int[] widths, int[] heights)
        {
            int sh = strip.Bottom - strip.Top, gap = Gap(sh), right = strip.Right - gap;
            int[][] at = new int[widths.Length][];
            for (int i = 0; i < widths.Length; i++)
            {
                at[i] = new int[] { right - widths[i], strip.Top + (sh - heights[i]) / 2 };
                right -= widths[i] + gap;
            }
            return at;
        }

        sealed class Pill { public IntPtr H; public string Id; public RECT R; public bool Visible, Dragged; }

        static string[] CurrentOrder()
        {
            int now = Environment.TickCount;
            if (order != null && unchecked(now - orderAt) < 2000) return order;
            string text = null;
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(SettingsKey))
                    text = k == null ? null : k.GetValue("Order") as string;
            }
            catch { }
            order = ParseOrder(text); orderAt = now;
            return order;
        }

        // Every joined pill. host: also pills hidden for under HiddenGraceMs keep their slot (a widget that hides and
        // shows its pill to redraw must not make the others jump).
        static List<Pill> Collect(bool host)
        {
            List<Pill> list = new List<Pill>();
            int now = Environment.TickCount;
            EnumWindowsProc cb = delegate(IntPtr h, IntPtr l)
            {
                IntPtr atom = GetPropW(h, PillProp);
                if (atom == IntPtr.Zero) return true;
                StringBuilder sb = new StringBuilder(64);
                if (GlobalGetAtomNameW((ushort)atom.ToInt64(), sb, sb.Capacity) == 0) return true;
                Pill p = new Pill(); p.H = h; p.Id = sb.ToString(); p.Dragged = GetPropW(h, DragProp) != IntPtr.Zero;
                p.Visible = IsWindowVisible(h) && GetWindowRect(h, out p.R) && p.R.Right > p.R.Left && p.R.Bottom > p.R.Top;
                if (p.Visible)
                {
                    if (host) { seenAt[h] = now; seenRect[h] = p.R; }
                    list.Add(p);
                }
                else if (host && seenAt.ContainsKey(h) && unchecked(now - seenAt[h]) < HiddenGraceMs)
                {
                    p.R = seenRect[h];
                    list.Add(p);
                }
                return true;
            };
            EnumWindows(cb, IntPtr.Zero);
            GC.KeepAlive(cb);
            if (host)
            {
                List<IntPtr> gone = new List<IntPtr>();
                foreach (KeyValuePair<IntPtr, int> kv in seenAt) if (unchecked(now - kv.Value) >= HiddenGraceMs) gone.Add(kv.Key);
                foreach (IntPtr g in gone) { seenAt.Remove(g); seenRect.Remove(g); }
            }
            return list;
        }

        // The host's layout pass: the only code that moves a joined pill while the strip is up.
        static void Layout()
        {
            if (hwnd == IntPtr.Zero || fullscreen || laying) return;
            laying = true;
            IntPtr oldCtx = IntPtr.Zero;
            try
            {
                // Physical pixels whatever the host process's DPI mode (PowerShell hosts are system-aware).
                try { oldCtx = SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { oldCtx = IntPtr.Zero; }
                RECT sr;
                if (!GetWindowRect(hwnd, out sr) || sr.Bottom <= sr.Top) return;
                List<Pill> pills = Collect(true);
                string[] ord = CurrentOrder();
                pills.Sort(delegate(Pill a, Pill b)
                {
                    int c = Rank(a.Id, ord).CompareTo(Rank(b.Id, ord));
                    if (c == 0) c = string.CompareOrdinal(a.Id, b.Id);
                    if (c == 0) c = a.H.ToInt64().CompareTo(b.H.ToInt64());
                    return c;
                });
                int[] ws = new int[pills.Count], hs = new int[pills.Count];
                for (int i = 0; i < pills.Count; i++) { ws[i] = pills[i].R.Right - pills[i].R.Left; hs[i] = pills[i].R.Bottom - pills[i].R.Top; }
                int[][] at = Pack(sr, ws, hs);
                for (int i = 0; i < pills.Count; i++)
                {
                    Pill p = pills[i];
                    if (!p.Visible || p.Dragged || (p.R.Left == at[i][0] && p.R.Top == at[i][1])) continue;
                    SetWindowPos(p.H, IntPtr.Zero, at[i][0], at[i][1], 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS);
                }
            }
            catch { }
            finally
            {
                if (oldCtx != IntPtr.Zero) try { SetThreadDpiAwarenessContext(oldCtx); } catch { }
                laying = false;
            }
        }

        // ------------------------------------------------------------------ window
        static void Create()
        {
            IntPtr inst = GetModuleHandleW(null);
            proc = WndProc;
            WNDCLASSEX wc = new WNDCLASSEX();
            wc.cbSize = Marshal.SizeOf(typeof(WNDCLASSEX));
            wc.lpfnWndProc = Marshal.GetFunctionPointerForDelegate(proc);
            wc.hInstance = inst;
            wc.hCursor = LoadCursorW(IntPtr.Zero, new IntPtr(32512));
            wc.lpszClassName = ClassName;
            RegisterClassExW(ref wc);   // fails harmlessly when this process registered it before
            taskbarCreated = RegisterWindowMessageW("TaskbarCreated");
            // A tool window that never takes focus and is not always-on-top: the pills (always-on-top) sit above it.
            hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, ClassName, "Widget strip", WS_POPUP,
                0, 0, 1, 1, IntPtr.Zero, IntPtr.Zero, inst, IntPtr.Zero);
            if (hwnd == IntPtr.Zero) { Close(); return; }
            Register();
            Place();
            SetPropW(hwnd, LayoutProp, new IntPtr(Version));
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            SetTimer(hwnd, new IntPtr(TimerId), TimerMs, IntPtr.Zero);
        }

        static void Register()
        {
            APPBARDATA ab = Bar();
            ab.uCallbackMessage = WM_APP_BAR;
            registered = SHAppBarMessage(ABM_NEW, ref ab) != IntPtr.Zero;
            lastSet = new RECT();
        }

        static void Unregister()
        {
            if (!registered) return;
            APPBARDATA ab = Bar();
            SHAppBarMessage(ABM_REMOVE, ref ab);
            registered = false;
        }

        static APPBARDATA Bar()
        {
            APPBARDATA ab = new APPBARDATA();
            ab.cbSize = Marshal.SizeOf(typeof(APPBARDATA));
            ab.hWnd = hwnd;
            ab.uEdge = ABE_TOP;
            return ab;
        }

        // The rect the strip wants: the top edge of the primary monitor, HeightDip tall at that monitor's scale.
        public static RECT Wanted(RECT monitor, uint dpi)
        {
            int h = (int)Math.Round(HeightDip * (dpi == 0 ? 96 : dpi) / 96.0);
            RECT r = monitor;
            r.Bottom = r.Top + h;
            return r;
        }

        static void Place()
        {
            if (hwnd == IntPtr.Zero || !registered) return;
            IntPtr mon = MonitorFromPoint(new POINT(), MONITOR_DEFAULTTOPRIMARY);
            MONITORINFO mi = new MONITORINFO(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
            if (!GetMonitorInfoW(mon, ref mi)) return;
            uint dx = 96, dy = 96;
            try { GetDpiForMonitor(mon, 0, out dx, out dy); } catch { }
            RECT want = Wanted(mi.rcMonitor, dy);
            int h = want.Bottom - want.Top;
            if (Same(want, lastSet)) return;     // nothing changed: a settings broadcast we caused ourselves
            lastSet = want;
            APPBARDATA ab = Bar();
            ab.rc = want;
            SHAppBarMessage(ABM_QUERYPOS, ref ab);   // the shell may move the top down (another top bar)
            ab.rc.Bottom = ab.rc.Top + h;
            SHAppBarMessage(ABM_SETPOS, ref ab);
            RECT cur;
            if (GetWindowRect(hwnd, out cur) && Same(cur, ab.rc)) return;
            SetWindowPos(hwnd, HWND_BOTTOM, ab.rc.Left, ab.rc.Top, ab.rc.Right - ab.rc.Left, h, SWP_NOACTIVATE);
        }

        static bool Same(RECT a, RECT b) { return a.Left == b.Left && a.Top == b.Top && a.Right == b.Right && a.Bottom == b.Bottom; }

        static IntPtr WndProc(IntPtr h, uint msg, IntPtr w, IntPtr l)
        {
            try
            {
                if (msg == WM_APP_BAR)
                {
                    int code = w.ToInt32();
                    if (code == ABN_POSCHANGED) { lastSet = new RECT(); Place(); Layout(); }
                    else if (code == ABN_FULLSCREENAPP)
                    {
                        // A full-screen app: get out of its way. The shell says the same of a screenshot overlay
                        // (Win+Shift+S, Print Screen), which must not hide the strip and every pill on it.
                        fullscreen = l != IntPtr.Zero && !ScreenshotInFront();
                        ShowWindow(h, fullscreen ? SW_HIDE : SW_SHOWNOACTIVATE);
                    }
                    return IntPtr.Zero;
                }
                if (msg == WM_RELAYOUT) { Layout(); return IntPtr.Zero; }
                if (taskbarCreated != 0 && msg == taskbarCreated) { registered = false; Register(); Place(); return IntPtr.Zero; }   // Explorer restarted
                switch (msg)
                {
                    case WM_TIMER:
                        if (w.ToInt64() == TimerId)
                        {
                            // The overlay can take the foreground just after the shell's note: show the strip again.
                            if (fullscreen && ScreenshotInFront()) { fullscreen = false; ShowWindow(h, SW_SHOWNOACTIVATE); }
                            Layout(); return IntPtr.Zero;
                        }
                        break;
                    case WM_DISPLAYCHANGE: case WM_DPICHANGED:
                        lastSet = new RECT(); Place(); InvalidateRect(h, IntPtr.Zero, true); Layout(); break;
                    case WM_SETTINGCHANGE:   // the light/dark switch; work-area broadcasts land here too, so no re-placing
                        InvalidateRect(h, IntPtr.Zero, true); break;
                    case WM_MOUSEACTIVATE: return new IntPtr(MA_NOACTIVATE);
                    case WM_ERASEBKGND:
                        {
                            RECT rc; GetClientRect(h, out rc);
                            IntPtr br = CreateSolidBrush(Dark() ? 0x00202020u : 0x00F3F3F3u);
                            FillRect(w, ref rc, br); DeleteObject(br);
                            return new IntPtr(1);
                        }
                    case WM_CLOSE: return IntPtr.Zero;   // only Close() removes the strip
                }
            }
            catch { }
            return DefWindowProcW(h, msg, w, l);
        }

        // The processes of the screenshot overlays that cover the monitor while the user picks an area.
        static readonly string[] ScreenshotProcesses = { "SnippingTool", "ScreenClippingHost", "ScreenSketch" };

        public static bool IsScreenshotProcess(string name)
        {
            foreach (string p in ScreenshotProcesses) if (string.Equals(p, name, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        static bool ScreenshotInFront()
        {
            try
            {
                IntPtr fg = GetForegroundWindow();
                if (fg == IntPtr.Zero) return false;
                uint pid; GetWindowThreadProcessId(fg, out pid);
                using (System.Diagnostics.Process p = System.Diagnostics.Process.GetProcessById((int)pid)) return IsScreenshotProcess(p.ProcessName);
            }
            catch { return false; }
        }

        static bool Dark()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"))
                {
                    object v = k == null ? null : k.GetValue("SystemUsesLightTheme");
                    return !(v is int) || (int)v == 0;
                }
            }
            catch { return true; }
        }

        // ------------------------------------------------------------------ Win32
        delegate IntPtr WndProcDelegate(IntPtr h, uint msg, IntPtr w, IntPtr l);
        delegate bool EnumWindowsProc(IntPtr h, IntPtr l);
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)] struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
        [StructLayout(LayoutKind.Sequential)] struct APPBARDATA { public int cbSize; public IntPtr hWnd; public uint uCallbackMessage, uEdge; public RECT rc; public IntPtr lParam; }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WNDCLASSEX
        {
            public int cbSize; public uint style; public IntPtr lpfnWndProc; public int cbClsExtra, cbWndExtra;
            public IntPtr hInstance, hIcon, hCursor, hbrBackground; public string lpszMenuName, lpszClassName; public IntPtr hIconSm;
        }
        const uint ABM_NEW = 0, ABM_REMOVE = 1, ABM_QUERYPOS = 2, ABM_SETPOS = 3, ABE_TOP = 1;
        const int ABN_POSCHANGED = 1, ABN_FULLSCREENAPP = 2;
        const uint WS_POPUP = 0x80000000, WS_EX_TOOLWINDOW = 0x80, WS_EX_NOACTIVATE = 0x08000000;
        const int SW_HIDE = 0, SW_SHOWNOACTIVATE = 4, MA_NOACTIVATE = 3;
        const uint SWP_NOSIZE = 0x1, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_ASYNCWINDOWPOS = 0x4000, MONITOR_DEFAULTTOPRIMARY = 1;
        const uint WM_CLOSE = 0x10, WM_ERASEBKGND = 0x14, WM_SETTINGCHANGE = 0x1A, WM_MOUSEACTIVATE = 0x21, WM_DISPLAYCHANGE = 0x7E, WM_TIMER = 0x113, WM_DPICHANGED = 0x2E0;
        static readonly IntPtr HWND_BOTTOM = new IntPtr(1);
        [DllImport("shell32.dll")] static extern IntPtr SHAppBarMessage(uint msg, ref APPBARDATA d);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string c, string t);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassExW(ref WNDCLASSEX wc);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterWindowMessageW(string s);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowExW(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
        [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr DefWindowProcW(IntPtr h, uint msg, IntPtr w, IntPtr l);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern bool InvalidateRect(IntPtr h, IntPtr r, bool erase);
        [DllImport("user32.dll")] static extern int FillRect(IntPtr dc, ref RECT r, IntPtr br);
        [DllImport("user32.dll")] static extern IntPtr LoadCursorW(IntPtr inst, IntPtr id);
        [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(POINT p, uint f);
        [DllImport("user32.dll")] static extern bool GetMonitorInfoW(IntPtr m, ref MONITORINFO mi);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetPropW(IntPtr h, string name);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool SetPropW(IntPtr h, string name, IntPtr data);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr RemovePropW(IntPtr h, string name);
        [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr h, int msg, IntPtr w, IntPtr l);
        [DllImport("user32.dll")] static extern IntPtr SetTimer(IntPtr h, IntPtr id, uint ms, IntPtr fn);
        [DllImport("user32.dll")] static extern bool KillTimer(IntPtr h, IntPtr id);
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern ushort GlobalAddAtomW(string s);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern uint GlobalGetAtomNameW(ushort atom, StringBuilder buf, int size);
        [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr m, int type, out uint dx, out uint dy);
        [DllImport("gdi32.dll")] static extern IntPtr CreateSolidBrush(uint color);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandleW(string name);
    }
}
