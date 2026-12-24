using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

// PrivacyShield.cs - Windows 10 2004+ (Build 19041+) Capture-Excluded Privacy Curtain
// Physical displays show a full-screen dark privacy curtain while DXGI Desktop Duplication & BitBlt
// cleanly capture the real desktop underneath (WDA_EXCLUDEFROMCAPTURE = 0x11, zero-flash,
// click-through for remote SendInput, physical input guard, local Ctrl+Alt+Esc emergency unlock!).
internal sealed class WinPrivacyShield : IDisposable
{
    private const string ShieldClassName = "LanMacPrivacyShieldClass";
    private const uint WDA_EXCLUDEFROMCAPTURE = 0x00000011u;

    private readonly object _lock = new object();
    private readonly IntPtr _injectedExtraInfo;
    private Thread _thread;
    private uint _threadId;
    private volatile bool _active = false;
    private volatile bool _supported = true;
    private Action _onLocalDismissed;
    private readonly List<IntPtr> _hwnds = new List<IntPtr>();
    private IntPtr _hKbHook = IntPtr.Zero;
    private IntPtr _hMsHook = IntPtr.Zero;
    private HookProc _kbHookDel;
    private HookProc _msHookDel;

    private static readonly WndProc _staticWndProc = ShieldWndProc;
    private static readonly object _clsLock = new object();
    private static bool _classRegistered = false;

    public bool IsActive { get { return _active; } }
    public bool IsSupported { get { return _supported; } }

    public WinPrivacyShield(IntPtr injectedExtraInfo)
    {
        _injectedExtraInfo = injectedExtraInfo;
    }

    public bool Enable(Action onLocalDismissed)
    {
        lock (_lock)
        {
            if (_active) return true;
            _onLocalDismissed = onLocalDismissed;
            ManualResetEvent ready = new ManualResetEvent(false);
            bool startedOk = false;
            _thread = new Thread(() => RunShieldThread(ready, ok => startedOk = ok))
            {
                IsBackground = true,
                Name = "WinPrivacyShield"
            };
            _thread.SetApartmentState(ApartmentState.STA);
            _thread.Start();
            ready.WaitOne(2500);
            ready.Close();
            if (!startedOk)
            {
                _active = false;
                return false;
            }
            _active = true;
            return true;
        }
    }

    public void Disable()
    {
        Thread t;
        uint tid;
        lock (_lock)
        {
            if (!_active && _thread == null) return;
            _active = false;
            t = _thread;
            tid = _threadId;
            _onLocalDismissed = null;
        }
        if (tid != 0)
        {
            try { PostThreadMessage(tid, 0x0012 /*WM_QUIT*/, IntPtr.Zero, IntPtr.Zero); } catch { }
        }
        if (t != null && Thread.CurrentThread != t)
        {
            try { t.Join(1200); } catch { }
        }
        lock (_lock) { _thread = null; _threadId = 0; }
    }

    public void Dispose() { Disable(); }

    private void RunShieldThread(ManualResetEvent ready, Action<bool> setOk)
    {
        _threadId = GetCurrentThreadId();
        bool dismissedLocally = false;
        try
        {
            IntPtr hInst = GetModuleHandle(null);
            lock (_clsLock)
            {
                if (!_classRegistered)
                {
                    WNDCLASSEX wc = new WNDCLASSEX
                    {
                        cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX)),
                        style = 0x0003,
                        lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_staticWndProc),
                        hInstance = hInst,
                        lpszClassName = ShieldClassName
                    };
                    RegisterClassExW(ref wc);
                    _classRegistered = true;
                }
            }

            List<RECT> mons = EnumerateMonitorRects();
            if (mons.Count == 0) { setOk(false); ready.Set(); return; }

            bool allOk = true;
            for (int i = 0; i < mons.Count; i++)
            {
                RECT m = mons[i];
                // WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TRANSPARENT | WS_EX_TOPMOST
                IntPtr hw = CreateWindowExW(
                    0x080800A8u, ShieldClassName, "LanMac Privacy Shield",
                    0x80000000u, // WS_POPUP (starts hidden until WDA_EXCLUDEFROMCAPTURE succeeds!)
                    m.Left, m.Top, Math.Max(1, m.Right - m.Left), Math.Max(1, m.Bottom - m.Top),
                    IntPtr.Zero, IntPtr.Zero, hInst, IntPtr.Zero);
                if (hw == IntPtr.Zero) { allOk = false; break; }
                _hwnds.Add(hw);
                // CRITICAL: Must call SetLayeredWindowAttributes BEFORE SetWindowDisplayAffinity on WS_EX_LAYERED windows!
                SetLayeredWindowAttributes(hw, 0, 255, 2 /*LWA_ALPHA*/);
                if (!SetWindowDisplayAffinity(hw, WDA_EXCLUDEFROMCAPTURE))
                {
                    _supported = false;
                    allOk = false;
                    break;
                }
            }

            if (!allOk)
            {
                for (int i = 0; i < _hwnds.Count; i++) DestroyWindow(_hwnds[i]);
                _hwnds.Clear();
                setOk(false); ready.Set(); return;
            }

            for (int i = 0; i < _hwnds.Count; i++)
            {
                ShowWindow(_hwnds[i], 8 /*SW_SHOWNA*/);
                SetWindowPos(_hwnds[i], new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);
                InvalidateRect(_hwnds[i], IntPtr.Zero, true);
            }

            // Block physical keyboard/mouse tampering while letting remote SendInput pass untouched.
            // Physical Ctrl+Alt+Esc immediately dismisses the privacy curtain locally!
            _kbHookDel = (nCode, wParam, lParam) =>
            {
                if (nCode >= 0)
                {
                    int flags = Marshal.ReadInt32(lParam, 8);
                    IntPtr extra = Marshal.ReadIntPtr(lParam, 16);
                    if ((flags & 0x10) != 0 || extra == _injectedExtraInfo)
                        return CallNextHookEx(_hKbHook, nCode, wParam, lParam);
                    int vk = Marshal.ReadInt32(lParam);
                    uint m = (uint)wParam.ToInt32();
                    bool down = (m == 0x0100 || m == 0x0104);
                    if (down && vk == 0x1B && (GetAsyncKeyState(0x11) & 0x8000) != 0 && (GetAsyncKeyState(0x12) & 0x8000) != 0)
                    {
                        dismissedLocally = true;
                        PostQuitMessage(0);
                        return new IntPtr(1);
                    }
                    if (down) return new IntPtr(1);
                }
                return CallNextHookEx(_hKbHook, nCode, wParam, lParam);
            };
            _msHookDel = (nCode, wParam, lParam) =>
            {
                if (nCode >= 0)
                {
                    int flags = Marshal.ReadInt32(lParam, 12);
                    IntPtr extra = Marshal.ReadIntPtr(lParam, IntPtr.Size == 8 ? 24 : 20);
                    if ((flags & 0x01) != 0 || extra == _injectedExtraInfo)
                        return CallNextHookEx(_hMsHook, nCode, wParam, lParam);
                    return new IntPtr(1);
                }
                return CallNextHookEx(_hMsHook, nCode, wParam, lParam);
            };
            _hKbHook = SetWindowsHookEx(13 /*WH_KEYBOARD_LL*/, _kbHookDel, hInst, 0);
            _hMsHook = SetWindowsHookEx(14 /*WH_MOUSE_LL*/, _msHookDel, hInst, 0);

            if (_hwnds.Count > 0) SetTimer(_hwnds[0], new IntPtr(1), 650, IntPtr.Zero);
            setOk(true);
            ready.Set();

            MSG msg;
            while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
            {
                if (msg.message == 0x0113 /*WM_TIMER*/ && _hwnds.Count > 0 && msg.hwnd == _hwnds[0])
                {
                    for (int i = 0; i < _hwnds.Count; i++)
                        SetWindowPos(_hwnds[i], new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
                }
                TranslateMessage(ref msg);
                DispatchMessage(ref msg);
            }
        }
        catch
        {
            try { setOk(false); ready.Set(); } catch { }
        }
        finally
        {
            if (_hKbHook != IntPtr.Zero) { UnhookWindowsHookEx(_hKbHook); _hKbHook = IntPtr.Zero; }
            if (_hMsHook != IntPtr.Zero) { UnhookWindowsHookEx(_hMsHook); _hMsHook = IntPtr.Zero; }
            for (int i = 0; i < _hwnds.Count; i++)
            {
                try { KillTimer(_hwnds[i], new IntPtr(1)); DestroyWindow(_hwnds[i]); } catch { }
            }
            _hwnds.Clear();
            Action cb = null;
            lock (_lock)
            {
                _active = false;
                if (dismissedLocally) cb = _onLocalDismissed;
            }
            if (cb != null) { try { cb(); } catch { } }
        }
    }

    private static List<RECT> EnumerateMonitorRects()
    {
        var list = new List<RECT>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data) =>
        {
            MONITORINFO mi = new MONITORINFO { cbSize = Marshal.SizeOf(typeof(MONITORINFO)) };
            if (GetMonitorInfo(hMon, ref mi)) list.Add(mi.rcMonitor);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    private static IntPtr ShieldWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == 0x0014 /*WM_ERASEBKGND*/) return new IntPtr(1);
        if (msg == 0x000F /*WM_PAINT*/)
        {
            PAINTSTRUCT ps;
            IntPtr hdc = BeginPaint(hWnd, out ps);
            if (hdc != IntPtr.Zero)
            {
                RECT cr; GetClientRect(hWnd, out cr);
                int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                IntPtr bg = CreateSolidBrush(0x00120B07u); // #070B12 deep obsidian
                FillRect(hdc, ref cr, bg);
                DeleteObject(bg);

                int cx = w / 2, cy = h / 2;
                IntPtr cardBr = CreateSolidBrush(0x001E140Eu);
                IntPtr cardPen = CreatePen(0, 2, 0x00F755A8u); // #A855F7 neon violet border
                IntPtr oldBr = SelectObject(hdc, cardBr);
                IntPtr oldPen = SelectObject(hdc, cardPen);
                RoundRect(hdc, cx - 260, cy - 110, cx + 260, cy + 110, 20, 20);
                SelectObject(hdc, oldBr); SelectObject(hdc, oldPen);
                DeleteObject(cardBr); DeleteObject(cardPen);

                SetBkMode(hdc, 1);
                IntPtr fTitle = CreateFont(-28, 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
                IntPtr fSub = CreateFont(-16, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
                IntPtr fHint = CreateFont(-13, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
                IntPtr oldF = SelectObject(hdc, fTitle);

                SetTextColor(hdc, 0x00FFF6F0u);
                RECT r1 = new RECT { Left = cx - 240, Top = cy - 72, Right = cx + 240, Bottom = cy - 26 };
                DrawTextW(hdc, "🛡 隐私保护模式已开启", -1, ref r1, 0x0025);

                SelectObject(hdc, fSub);
                SetTextColor(hdc, 0x00FCD4B8u);
                RECT r2 = new RECT { Left = cx - 240, Top = cy - 14, Right = cx + 240, Bottom = cy + 20 };
                DrawTextW(hdc, "当前设备正在进行远程安全操作 · 屏幕内容已隐藏", -1, ref r2, 0x0025);

                SelectObject(hdc, fHint);
                SetTextColor(hdc, 0x00B89A84u);
                RECT r3 = new RECT { Left = cx - 240, Top = cy + 44, Right = cx + 240, Bottom = cy + 78 };
                DrawTextW(hdc, "本机紧急解除隐私屏快捷键：Ctrl + Alt + Esc", -1, ref r3, 0x0025);

                SelectObject(hdc, oldF);
                DeleteObject(fTitle); DeleteObject(fSub); DeleteObject(fHint);
            }
            EndPaint(hWnd, ref ps);
            return IntPtr.Zero;
        }
        return DefWindowProcW(hWnd, msg, wParam, lParam);
    }

    private delegate IntPtr WndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);
    private delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data);

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr hdc; public bool fErase; public RECT rcPaint; public bool fRestore, fIncUpdate; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEX
    {
        public uint cbSize, style;
        public IntPtr lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public IntPtr hInstance, hIcon, hCursor, hbrBackground;
        public string lpszMenuName, lpszClassName;
        public IntPtr hIconSm;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern ushort RegisterClassExW(ref WNDCLASSEX wc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowExW(uint exStyle, string cls, string title, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] private static extern bool InvalidateRect(IntPtr hWnd, IntPtr rect, bool erase);
    [DllImport("user32.dll")] private static extern bool SetLayeredWindowAttributes(IntPtr hWnd, uint crKey, byte alpha, uint flags);
    [DllImport("user32.dll")] private static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint dwAffinity);
    [DllImport("user32.dll")] private static extern IntPtr SetWindowsHookEx(int idHook, HookProc fn, IntPtr hMod, uint tid);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] private static extern IntPtr SetTimer(IntPtr hWnd, IntPtr id, uint ms, IntPtr fn);
    [DllImport("user32.dll")] private static extern bool KillTimer(IntPtr hWnd, IntPtr id);
    [DllImport("user32.dll")] private static extern bool PostThreadMessage(uint tid, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern void PostQuitMessage(int code);
    [DllImport("user32.dll")] private static extern int GetMessage(out MSG msg, IntPtr hWnd, uint min, uint max);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref MSG msg);
    [DllImport("user32.dll")] private static extern IntPtr DispatchMessage(ref MSG msg);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr DefWindowProcW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern IntPtr BeginPaint(IntPtr hWnd, out PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool EndPaint(IntPtr hWnd, ref PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hWnd, out RECT rc);
    [DllImport("user32.dll")] private static extern int FillRect(IntPtr hdc, ref RECT rc, IntPtr hbr);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int DrawTextW(IntPtr hdc, string text, int count, ref RECT rc, uint fmt);
    [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc fn, IntPtr data);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFO mi);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateSolidBrush(uint color);
    [DllImport("gdi32.dll")] private static extern IntPtr CreatePen(int style, int width, uint color);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr hdc, IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool RoundRect(IntPtr hdc, int l, int t, int r, int b, int rw, int rh);
    [DllImport("gdi32.dll")] private static extern int SetBkMode(IntPtr hdc, int mode);
    [DllImport("gdi32.dll")] private static extern uint SetTextColor(IntPtr hdc, uint color);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateFont(int h, int w, int e, int o, int wt, uint it, uint u, uint st, uint cs, uint op, uint cp, uint q, uint pf, string face);
}
