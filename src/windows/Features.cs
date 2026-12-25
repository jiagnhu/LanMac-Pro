using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

// Trackpad gestures, live performance, the relay and signing in. Everything runs on the
// window's thread unless it says otherwise.
internal static partial class Program
{
    private const byte PKT_GESTURE = LanProto.PKT_GESTURE;
    private const int IDM_SPACE_EXPOSE = 270, IDM_SPACE_DESKTOP = 271, IDM_SPACE_APPS = 272, IDM_PERFORMANCE = 273, IDM_PROBE = 274,
        IDM_SHORTCUTS = 275, IDM_LOGIN = 276, IDM_LICENSE = 277, IDM_CTX_RELAY = 278;
    private static readonly Guid MF_MT_YUV_MATRIX = new Guid("3e23d450-2c75-4d25-a00e-b91670d12327");
    private const int PINCH_TIMER = 1; // of a picture's window
    private static bool _forwardShortcuts = true, _atLogin;

    // Touchpad gestures set to a shortcut let go of the keys before the message is read.
    // GetKeyState is as old as the message, GetAsyncKeyState is as of now.
    private static bool IsKeyHeld(int vk)
    {
        return (GetKeyState(vk) & 0x8000) != 0 || (GetAsyncKeyState(vk) & 0x8000) != 0;
    }

    [DllImport("user32.dll")] private static extern short GetKeyState(int vk);

    #region Commands and menus
    private static void AppendGlobalItems(IntPtr menu)
    {
        AppendMenu(menu, 0x0000, new IntPtr(IDM_LOGIN), "登录 Windows 时自动打开");
        if (Assembly.GetExecutingAssembly().GetManifestResourceInfo("LanMac.license") != null) AppendMenu(menu, 0x0000, new IntPtr(IDM_LICENSE), "开源软件许可");
    }
    private static void AppendRemoteItems(IntPtr menu, MacTileSession t)
    {
        AppendMenu(menu, (uint)(_forwardShortcuts ? 0x0008 : 0x0000), new IntPtr(IDM_SHORTCUTS), "操作远端时，Win 键等系统快捷键发给远端");
        if (t != null && t.Connected)
        {
            AppendMenu(menu, 0x0000, new IntPtr(IDM_PERFORMANCE), "实时性能…");
            if (!t.IsWindowsHost) AppendMenu(menu, 0x0000, new IntPtr(IDM_PROBE), "被控屏幕自检（5 秒）");
        }
        AppendMenu(menu, 0x0800, IntPtr.Zero, null);
    }
    // True if it was one of the commands here.
    private static bool HandleFeatureCommand(IntPtr owner, int id, MacTileSession t)
    {
        switch (id)
        {
            case IDM_SHORTCUTS:
                _forwardShortcuts = !_forwardShortcuts;
                SaveSettings();
                foreach (MacTileSession each in _tiles) if (each.WinHeld) each.ReleaseModifiers();
                break;
            case IDM_LOGIN:
                try { LoginItem.IsOn = !LoginItem.IsOn; } catch (Exception e) { MessageBox(owner, "没能更改登录时自动打开：" + e.Message, AppTitle, 0x30); }
                break;
            case IDM_LICENSE: ShowLicense(owner); return true;
            case IDM_CTX_RELAY:
                if (t == null || t.Connected || t.Connecting || !t.UseSocks5) return true;
                t.RelayOnly = !t.RelayOnly;
                // Public relays carry around 1 Mbps. Start with the smallest full view.
                if (t.RelayOnly && t.PreferredQuality == 0) t.PreferredQuality = 3;
                ActivateTile(t);
                break;
            case IDM_PERFORMANCE: if (t != null && t.Connected) ShowPerformance(t); return true;
            case IDM_PROBE: if (t != null && t.Connected) t.SendSetConfig(0x08, 1); return true;
            default: return false;
        }
        RefreshWallMenu();
        return true;
    }
    private static void ShowLicense(IntPtr owner)
    {
        try
        {
            string file = Path.Combine(Path.GetTempPath(), "LanMac-Licenses.txt");
            using (Stream from = Assembly.GetExecutingAssembly().GetManifestResourceStream("LanMac.license"))
            using (FileStream to = File.Create(file)) from.CopyTo(to);
            Process.Start(file);
        }
        catch (Exception e) { MessageBox(owner, e.Message, AppTitle, 0x30); }
    }
    #endregion

    #region Live performance
    private static IntPtr _performance;
    private static MacTileSession _performanceTile;
    private static WndProcDelegate _performanceProcDel;
    private static readonly string[] PerformanceRows = { "接收 / 显示", "采集", "等待编码", "编码", "发送排队及写入", "连接往返", "视频确认往返", "本机解码", "本机显示", "目标码率", "待确认帧数", "源端替换" };

    private static void ShowPerformance(MacTileSession tile)
    {
        _performanceTile = tile;
        if (_performance == IntPtr.Zero)
        {
            if (_performanceProcDel == null)
            {
                _performanceProcDel = PerformanceWndProc;
                RegisterWindowClass("LanMacPerformanceClass", _performanceProcDel, _hBgDark, 0x0003);
            }
            _performance = CreateWindowEx(0x00000088u, "LanMacPerformanceClass", "", 0x80C80000u, unchecked((int)0x80000000), unchecked((int)0x80000000), 370, 430, IntPtr.Zero, IntPtr.Zero, _hInst, IntPtr.Zero); // on top, a small title bar
            RECT work; SystemParametersInfo(0x0030, 0, out work, 0);
            SetWindowPos(_performance, new IntPtr(-1), work.Right - 390, work.Top + 60, 0, 0, 0x0001 | 0x0010);
            EnableDarkTitleBar(_performance);
        }
        SetWindowText(_performance, "实时性能 · " + tile.Name);
        ShowWindow(_performance, 4);
        InvalidateRect(_performance, IntPtr.Zero, false);
    }
    private static void UpdatePerformance()
    {
        if (_performance == IntPtr.Zero) return;
        if (!_performanceTile.Connected) DestroyWindow(_performance);
        else InvalidateRect(_performance, IntPtr.Zero, false);
    }
    private static string Ms(double? v) { return v.HasValue ? v.Value.ToString("0.0") + " ms" : "—"; }
    private static IntPtr PerformanceWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == WM_DESTROY) { _performance = IntPtr.Zero; return IntPtr.Zero; }
        if (msg == WM_ERASEBKGND) return new IntPtr(1);
        if (msg != WM_PAINT) return DefWindowProc(hWnd, msg, wParam, lParam);
        PAINTSTRUCT ps;
        IntPtr hdc = BeginPaint(hWnd, out ps);
        MacTileSession t = _performanceTile;
        HostMetrics h = LanProto.SteadyTime() - t.MetricsTime < 3 ? t.Metrics : null;
        string[] values = {
            t.LastIncoming + " / " + t.LastFps + " fps", Ms(h == null ? null : h.Capture), Ms(h == null ? null : h.Wait), Ms(h == null ? null : h.Encode), Ms(h == null ? null : h.Write),
            Ms(t.LastRttMs > 0 ? t.LastRttMs : (double?)null), Ms(h == null ? null : h.Ack), Ms(t.LastDecode), Ms(t.LastDisplay),
            h == null ? "—" : (h.TargetKbps / 1000.0).ToString("0.00") + " Mbps", h == null ? "—" : h.InFlight.ToString(), h == null ? "—" : h.Replaced.ToString() };
        RECT r; GetClientRect(hWnd, out r);
        int width = r.Right;
        IntPtr mem = CreateCompatibleDC(hdc), bitmap = CreateCompatibleBitmap(hdc, r.Right, r.Bottom), oldBitmap = SelectObject(mem, bitmap);
        FillRect(mem, ref r, _hBgDark);
        SetBkMode(mem, 1);
        IntPtr oldFont = SelectObject(mem, _hFont);
        for (int i = 0; i < values.Length; i++)
        {
            RECT line = new RECT { Left = 16, Top = 12 + 26 * i, Right = width - 16, Bottom = 36 + 26 * i };
            SetTextColor(mem, Rgb(148, 163, 184));
            DrawText(mem, PerformanceRows[i], -1, ref line, 0x0024);
            SetTextColor(mem, i == 0 || i == 5 ? Rgb(125, 211, 252) : Rgb(226, 232, 240));
            DrawText(mem, values[i], -1, ref line, 0x0026);
        }
        RECT note = new RECT { Left = 16, Top = 20 + 26 * values.Length, Right = width - 16, Bottom = r.Bottom };
        SetTextColor(mem, Rgb(100, 116, 139));
        DrawText(mem, h != null ? "每秒更新。视频确认包含发送、传输和解码，不能与其他耗时相加。静止时可能没有新帧。" : "暂无被控端统计。对方可能是旧版本，或者视频已暂停。", -1, ref note, 0x0010);
        SelectObject(mem, oldFont);
        BitBlt(hdc, 0, 0, r.Right, r.Bottom, mem, 0, 0, 0x00CC0020u);
        SelectObject(mem, oldBitmap); DeleteObject(bitmap); DeleteDC(mem);
        EndPaint(hWnd, ref ps);
        return IntPtr.Zero;
    }
    #endregion

    #region Relay
    private static volatile bool _relayOnly; // how the tunnel is running

    // All sessions through the tunnel share one process, so its route applies to every one
    // of them. False if the user would rather keep the others.
    private static bool ConfirmRoute(MacTileSession tile)
    {
        if (!tile.UseSocks5 || tile.RelayOnly == _relayOnly) return true;
        List<MacTileSession> others = _tiles.FindAll(t => t != tile && t.UseSocks5 && (t.Connected || t.Connecting));
        if (others.Count == 0) return true;
        if (MessageBox(_hWallWnd, "切换线路会断开其他公网连接：\n\n" + string.Join("、", others.ConvertAll(t => t.Name).ToArray()) + "\n\n是否断开并切换？", AppTitle, 0x34) != 6) return false;
        foreach (MacTileSession t in others) { if (t.IsPoppedOut) DockTileBackToWall(t); t.DisconnectToStandby(); }
        return true;
    }
    // Blocking, not on the window's thread. Direct tunnels are turned off on this computer
    // only, which is enough to keep both directions on the relay. Returns what went wrong.
    private static string SwitchTunnel(bool relay, string host, Func<bool> wanted)
    {
        if (!ResolveMeshIdentity()) return "连接失败：未配置公网组网（缺少 mesh.conf）";
        lock (_etLock)
        {
            _relayOnly = relay;
            StopManagedEasyTier();
            StartManagedEasyTier();
        }
        lock (_peerLock) _latestWanPeers = new List<DiscoveredPeer>();
        double until = LanProto.SteadyTime() + 25;
        while (LanProto.SteadyTime() < until && wanted())
        {
            Thread.Sleep(1000);
            StartWanPeerRefresh();
            lock (_peerLock) if (_latestWanPeers.Exists(p => p.Ip == host && (!relay || p.Route.StartsWith("relay")))) return null;
        }
        return "连接失败：公网组网中找不到对方";
    }
    #endregion

    private sealed partial class MacTileSession
    {
        public volatile bool HostGestures = false; // The Mac understands PKT_GESTURE and every desktop action.
        public volatile bool HostRec709 = false;   // a Windows host from 5.2 on
        public volatile bool RelayOnly = false;    // tunnels only
        public volatile bool WinHeld = false;      // The remote has been told that the Win key is down.
        private bool _pinching;
        public volatile HostMetrics Metrics; public double MetricsTime;
        public int Incoming, LastIncoming;
        public readonly VideoMean DecodeTimes = new VideoMean(), DisplayTimes = new VideoMean();
        public double? LastDecode, LastDisplay;
        private long _displayTicks; // spent on showing pictures since the decoder was last given one
        private uint _matrix; // MF_MT_YUV_MATRIX of the stream, 0 if it does not say

        // Macs can be watched without having allowed control.
        public string DisplayName { get { return Connected && HostInputBlocked ? "仅观看 · 对端需授权键鼠控制" : Name; } }

        private void ForgetHost()
        {
            HostGestures = false; HostRec709 = false; Metrics = null;
            _pinching = false; WinHeld = false;
        }
        // Every second.
        public void Tick()
        {
            LastIncoming = Interlocked.Exchange(ref Incoming, 0);
            LastDecode = DecodeTimes.Take(); LastDisplay = DisplayTimes.Take();
            if (_focusedPopoutTile == this && !WinHostEngine.IsBeingControlled) SyncLocalClipboardToTile(this);
        }
        // Not on the window's thread. False if the connection is over.
        private bool PrepareRoute(long gen)
        {
            if (!UseSocks5 || RelayOnly == _relayOnly) return true;
            lock (_sendQLock) { if (!IsActiveGen(gen)) return false; StatusText = RelayOnly ? "正在切换到公网中继..." : "正在恢复自动线路..."; }
            NotifyWallChanged();
            string problem = SwitchTunnel(RelayOnly, Host, () => IsActiveGen(gen) && _running);
            lock (_sendQLock)
            {
                if (!IsActiveGen(gen)) return false;
                if (problem != null) { StatusText = problem + "（双击重试）"; Alive = false; Connecting = false; }
            }
            NotifyWallChanged();
            return problem == null;
        }

        // A pinch on a precision touchpad. Like a notch of the wheel, 120 zooms by a tenth.
        public void SendPinch(short wheel)
        {
            if (!Connected || !IsZoomed || wheel == 0) return;
            if (IsWindowsHost)
            {
                SendKeyRaw(0x11, 0, true, false);
                SendWheel(wheel, 0);
                SendKeyRaw(0x11, 0, false, false);
                return;
            }
            if (!HostGestures) return;
            SendMagnify((byte)(_pinching ? 2 : 1), wheel / 1200f);
            _pinching = true;
        }

        public void EndPinch()
        {
            if (!_pinching) return;
            _pinching = false;
            if (Connected) SendMagnify(4, 0f);
        }

        // phase: 1 begins, 2 goes on, 4 ends. The same layout as in TrackpadGestures.swift.
        private void SendMagnify(byte phase, float amount)
        {
            byte[] p = new byte[12];
            p[0] = 2; p[1] = phase;
            byte[] value = BitConverter.GetBytes(amount);
            if (BitConverter.IsLittleEndian) Array.Reverse(value);
            Buffer.BlockCopy(value, 0, p, 4, 4);
            SendPacket(PKT_GESTURE, p);
        }

        // 0 previous desktop, 1 next, 2 Mission Control, 3 App Expose, 4 show the desktop, 5 apps
        public void SendDesktopAction(byte action)
        {
            if (action <= 2 || (!IsWindowsHost && HostGestures)) SendSetConfig(0x04, action);
            else if (IsWindowsHost) // The Start menu, or Win+D for the desktop.
            {
                SendKeyRaw(0x5B, 0, true, true);
                if (action != 5) { SendKeyRaw(0x44, 0, true, false); SendKeyRaw(0x44, 0, false, false); }
                SendKeyRaw(0x5B, 0, false, true);
            }
        }

        // Macs and Windows hosts from 5.2 on send BT.709. Windows hosts before that use BT.601
        // and do not say so. What the host offers may be known only after the first picture.
        private void SetColors()
        {
            uint stream = _matrix == 2 || (_matrix == 0 && IsWindowsHost && !HostRec709) ? 16u : 20u, screen = 32;
            GpuShared.VidCtx.VideoProcessorSetStreamColorSpace(_pVp, 0, ref stream);
            GpuShared.VidCtx.VideoProcessorSetOutputColorSpace(_pVp, ref screen);
        }
    }
}

// Opens the app when the user signs in, so that this computer can be reached after a restart.
internal static class LoginItem
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "LanMac Pro";
    private static string Command { get { return "\"" + Process.GetCurrentProcess().MainModule.FileName + "\" --login"; } }
    public static bool IsOn
    {
        get { using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Key)) return k != null && string.Equals(k.GetValue(Name) as string, Command, StringComparison.OrdinalIgnoreCase); }
        set
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Key))
                if (value) k.SetValue(Name, Command); else k.DeleteValue(Name, false);
        }
    }
}
