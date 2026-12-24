using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;

// Quality, live performance, routes, signing in and updates of the viewer. Everything runs
// on the window's thread unless it says otherwise.
internal static partial class Program
{
    private const byte PKT_VIDEO_METRICS = 0x14;
    private const int IDM_QUAL_2560 = 214, IDM_QUAL_NATIVE = 215, IDM_PERFORMANCE = 262, IDM_PROBE = 263, IDM_SHORTCUTS = 264,
        IDM_UPDATE = 265, IDM_LOGIN = 266, IDM_LICENSE = 267, IDM_CTX_RELAY = 268;
    private static bool _forwardShortcuts = true;

    #region Quality
    private static string QualityLabel(MacTileSession t)
    {
        switch (t == null ? 0 : t.PreferredQuality)
        {
            case 1: return "1920 ▾";
            case 2: return "1600 ▾";
            case 3: return "1280 ▾";
            case 5: return "2560 ▾";
            case 6: return "原生 ▾";
            default: return "画质 ▾";
        }
    }
    private static void SetQuality(IntPtr owner, MacTileSession t, int quality)
    {
        if (quality > 4 && !t.HostSharp)
        {
            MessageBox(owner, "「" + t.Name + "」暂不支持这个画质。\n\n1920 以上的画质需要对方更新 LanMac Pro（Mac 为 4.8，Windows 为 5.0.3 或更新版本）。刚连接时请稍等一秒再试。", AppTitle, 0x40);
            return;
        }
        t.PreferredQuality = quality;
        if (t.IsPoppedOut) t.SendQuality();
        RefreshWallMenu();
    }
    #endregion

    #region Commands and menus
    private static void AppendGlobalItems(IntPtr menu)
    {
        AppendMenu(menu, 0x0000, new IntPtr(IDM_LOGIN), "登录 Windows 时自动打开");
        AppendMenu(menu, 0x0000, new IntPtr(IDM_UPDATE), "检查更新（当前版本 " + AppUpdater.Text(Updater.Current) + "）");
        if (Assembly.GetExecutingAssembly().GetManifestResourceInfo("LanMac.license") != null) AppendMenu(menu, 0x0000, new IntPtr(IDM_LICENSE), "开源软件许可");
        AppendMenu(menu, 0x0800, IntPtr.Zero, null);
    }
    private static void AppendRemoteItems(IntPtr menu, MacTileSession t)
    {
        AppendMenu(menu, (uint)(_forwardShortcuts ? 0x0008 : 0x0000), new IntPtr(IDM_SHORTCUTS), "操作远端时，Win 键等系统快捷键发给远端");
        AppendMenu(menu, 0x0800, IntPtr.Zero, null);
        if (t == null || !t.Connected) return;
        AppendMenu(menu, 0x0000, new IntPtr(IDM_PERFORMANCE), "实时性能…");
        if (!t.IsWindowsHost) AppendMenu(menu, 0x0000, new IntPtr(IDM_PROBE), "被控屏幕自检（5 秒）");
        AppendMenu(menu, 0x0800, IntPtr.Zero, null);
    }
    // True if it was one of the commands here.
    private static bool HandleFeatureCommand(IntPtr owner, int id, MacTileSession t)
    {
        switch (id)
        {
            case IDM_SOUND_PLAY: _playSound = !_playSound; SaveSettings(); break;
            case IDM_SOUND_MUTE: _muteRemote = !_muteRemote; SaveSettings(); break;
            case IDM_SHORTCUTS:
                _forwardShortcuts = !_forwardShortcuts;
                SaveSettings();
                foreach (MacTileSession each in _tiles) if (each.WinHeld) each.ReleaseModifiers();
                break;
            case IDM_UPDATE: if (_newRelease == null) CheckForUpdate(true); else OfferUpdate(); return true;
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
        foreach (MacTileSession each in _tiles) each.UpdateSound();
        RefreshWallMenu();
        return true;
    }
    private static void Open(string target) { try { Process.Start(target); } catch (Exception) { } }
    private static void ShowLicense(IntPtr owner)
    {
        try
        {
            string file = Path.Combine(Path.GetTempPath(), "LanMac-EasyTier-License.txt");
            using (Stream from = Assembly.GetExecutingAssembly().GetManifestResourceStream("LanMac.license"))
            using (FileStream to = File.Create(file)) from.CopyTo(to);
            Open(file);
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
        HostMetrics h = Clock() - t.MetricsTime < 3 ? t.Metrics : null;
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

    #region Updates
    private static AppUpdater _updater;
    private static AppRelease _newRelease;
    private static bool _checking, _updating, _restarting;
    private static string _updateText; // while downloading
    private static double _nextCheck;
    private static string[] _arguments = new string[0];
    private static AppUpdater Updater
    {
        get { return _updater ?? (_updater = new AppUpdater(Process.GetCurrentProcess().MainModule.FileName, Assembly.GetExecutingAssembly().GetName().Version)); }
    }

    // Arguments that concern starting itself. The rest is returned.
    private static string[] StartUp(string[] args, out bool atLogin)
    {
        atLogin = false;
        List<string> rest = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--self-test") Environment.Exit(MFStartup(0x00020070, 0) < 0 ? 1 : 0); // The version before asks whether this one runs.
            else if (args[i] == "--login") atLogin = true;
            else if (args[i] == "--after" && i + 1 < args.Length)
            {
                try { using (Process old = Process.GetProcessById(int.Parse(args[++i]))) old.WaitForExit(20000); } catch (Exception) { } // It is gone.
            }
            else rest.Add(args[i]);
        }
        _arguments = rest.ToArray();
        return _arguments;
    }
    // Called every second.
    private static void TickUpdates()
    {
        double now = Clock();
        if (_nextCheck == 0) { _nextCheck = now + 60; return; }
        if (now < _nextCheck) return;
        if (_newRelease == null) ThreadPool.QueueUserWorkItem(ignored => Updater.RemoveOld()); // This version runs.
        _nextCheck = now + 6 * 3600;
        CheckForUpdate(false);
    }
    private static void ShowUpdateState() { if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false); }
    private static string UpdateLabel
    {
        get { return _updateText ?? (_newRelease != null ? "更新到 " + AppUpdater.Text(_newRelease.Version) : (_checking ? "正在检查…" : "检查更新")); }
    }

    private static void CheckForUpdate(bool manual)
    {
        if (_updating || (manual && _checking)) return;
        if (manual) { _checking = true; ShowUpdateState(); }
        AppUpdater updater = Updater;
        ThreadPool.QueueUserWorkItem(ignored =>
        {
            AppRelease found = null; string problem = null;
            try { found = updater.NewRelease(); }
            catch (UpdateException e) { problem = e.Message; }
            catch (Exception) { problem = "连不上 GitHub，请稍后再试。"; }
            RunOnUi(() =>
            {
                if (manual) _checking = false;
                if (_updating) return;
                if (problem == null) _newRelease = found;
                ShowUpdateState();
                if (!manual) return;
                if (problem != null) OfferPage("没能检查更新。\n\n" + problem);
                else if (found == null) MessageBox(_hWallWnd, "没有找到更新的 Windows 版本。\n\n当前版本是 " + AppUpdater.Text(updater.Current) + "。", AppTitle, 0x40);
                else OfferUpdate();
            });
        });
    }
    private static void OfferPage(string text)
    {
        if (MessageBox(_hWallWnd, text + "\n\n要打开下载页吗？", AppTitle, 0x34) == 6) Open(AppUpdater.Page);
    }
    private static void OfferUpdate()
    {
        AppRelease release = _newRelease;
        if (release == null || _updating) return;
        string text = "更新到 LanMac Pro " + AppUpdater.Text(release.Version) + "？\n\n当前版本是 " + AppUpdater.Text(Updater.Current) + "。需要下载约 " + Math.Max(1, release.File.Size / 1000000) + " MB，装好后会自动重新打开。";
        if (WinHostEngine.IsBeingControlled || HasActiveOutboundSession()) text += "\n\n正在进行的远程连接会断开，重新打开后可以再次连接。";
        if (release.Notes.Length > 0) text += "\n\n更新内容：\n" + (release.Notes.Length > 600 ? release.Notes.Substring(0, 600) : release.Notes);
        if (MessageBox(_hWallWnd, text, AppTitle, 0x24) != 6 || _updating) return;
        _updating = true;
        _updateText = "下载 0%";
        ShowUpdateState();
        AppUpdater updater = Updater;
        ThreadPool.QueueUserWorkItem(ignored =>
        {
            string problem = null; int shown = 0;
            try
            {
                KeepMeshConfig();
                updater.Install(release, part =>
                {
                    int percent = (int)(part * 100);
                    if (percent == shown) return;
                    shown = percent;
                    RunOnUi(() => { _updateText = percent < 100 ? "下载 " + percent + "%" : "正在安装"; ShowUpdateState(); });
                }, updater.Check);
            }
            catch (Exception e) { problem = e.Message; }
            RunOnUi(() =>
            {
                _updateText = null;
                if (problem == null) { Restart(); return; }
                _updating = false;
                ShowUpdateState();
                OfferPage("没有更新成功。\n\n" + problem + "\n\n现在的版本不受影响，可以继续使用。");
            });
        });
    }
    private static void Restart()
    {
        StringBuilder arguments = new StringBuilder("--after " + Process.GetCurrentProcess().Id);
        foreach (string a in _arguments) if (a.IndexOf('"') < 0) arguments.Append(" \"" + a + "\"");
        _restarting = true; // Viewers wait for this computer to come back.
        try { Process.Start(new ProcessStartInfo(Process.GetCurrentProcess().MainModule.FileName, arguments.ToString()) { UseShellExecute = true }); }
        catch (Exception e) { MessageBox(_hWallWnd, "新版本已装好，但没能自动打开：" + e.Message, AppTitle, 0x30); }
        ExitApplication(_hWallWnd);
    }
    // Published versions contain no private network. One that was built in must survive.
    private static void KeepMeshConfig()
    {
        string file = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"LanMac\mesh.conf");
        if (File.Exists(file)) return;
        using (Stream built = Assembly.GetExecutingAssembly().GetManifestResourceStream(EtMeshRes))
        {
            if (built == null) return;
            Directory.CreateDirectory(Path.GetDirectoryName(file));
            using (FileStream to = File.Create(file)) built.CopyTo(to);
        }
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
        double until = Clock() + 25;
        while (Clock() < until && wanted())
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
        public volatile bool HostSharp = false;    // offers the quality levels above 1920
        public volatile bool HostViewOnly = false; // The Mac has not been allowed to control itself.
        public volatile bool RelayOnly = false;    // tunnels only
        public HostMetrics Metrics; public double MetricsTime;
        public int Incoming, LastIncoming;
        public readonly VideoMean DecodeTimes = new VideoMean(), DisplayTimes = new VideoMean();
        public double? LastDecode, LastDisplay;
        private long _displayTicks; // spent on showing pictures since the decoder was last given one
        private double _connectedAt;
        private uint _matrix; // MF_MT_YUV_MATRIX of the stream, 0 if it does not say

        public string DisplayName { get { return Connected && HostViewOnly ? "仅观看 · 对端需授权键鼠控制" : Name; } }

        // Hosts before 4.8 would answer an unknown level with the thumbnail.
        public void SendQuality()
        {
            if (PreferredQuality == 0)
            {
                if (!HostSharp) SendSetConfig(0x01, 1);
                SendSetConfig(0x01, 0);
            }
            else SendSetConfig(0x01, (byte)(PreferredQuality > 4 && !HostSharp ? 1 : PreferredQuality));
        }
        // On the thread that receives.
        private void HandleStatus(int run, byte flags)
        {
            bool learned = (flags & 16) != 0 && !HostSharp;
            HostGestures = (flags & 32) != 0;
            HostSharp = (flags & 16) != 0;
            HostViewOnly = (flags & 1) == 0;
            if (learned && PreferredQuality > 4) RunOnUi(() => { if (IsMine(run) && IsPoppedOut && !IsPaused) SendQuality(); });
        }
        private void ForgetHost()
        {
            HostGestures = false; HostSharp = false; HostViewOnly = false;
            Metrics = null; _connectedAt = Now();
        }
        // Every second.
        public void Tick()
        {
            LastIncoming = Interlocked.Exchange(ref Incoming, 0);
            LastDecode = DecodeTimes.Take(); LastDisplay = DisplayTimes.Take();
            if (_focusedPopoutTile == this && !WinHostEngine.IsBeingControlled) SyncLocalClipboardToTile(this);
            // Older hosts do not say what they offer.
            if (Connected && PreferredQuality > 4 && !HostSharp && Now() - _connectedAt > 3) { PreferredQuality = 1; RefreshWallMenu(); }
        }

        // Every host uses BT.709 now. Windows hosts before 5.0.3 used BT.601 and did not say so.
        private void SetColors()
        {
            uint stream = _matrix == 2 || (_matrix == 0 && IsWindowsHost && !HostSharp) ? 16u : 20u, screen = 32;
            GpuShared.VidCtx.VideoProcessorSetStreamColorSpace(_pVp, 0, ref stream);
            GpuShared.VidCtx.VideoProcessorSetOutputColorSpace(_pVp, ref screen);
        }
    }
}
