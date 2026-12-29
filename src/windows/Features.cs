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
        IDM_SHORTCUTS = 275, IDM_LOGIN = 276, IDM_LICENSE = 277, IDM_CTX_RELAY = 278, IDM_MESH = 279;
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
            case IDM_MESH: ShowMeshDialog(); return true;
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
        if (_mesh == null) return "连接失败：还没有设置公网组网";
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

    #region Mesh
    private const int IDC_ADD_MESH = 110, IDC_MESH_CODE = 140, IDC_MESH_OK = 141, IDC_MESH_OTHER = 142, IDC_MESH_CLOSE = 143;
    private static volatile MeshIdentity _mesh; // null without one. Changes on the window's thread.
    private static int _meshGeneration, _meshSwitching; // protected by _peerLock
    private static double _meshSince = LanProto.SteadyTime();
    private static IntPtr _hMeshDlg, _hMeshText, _hMeshCode, _hMeshStatus, _hMeshOk, _hMeshOther, _hMeshClose;
    private static WndProcDelegate _meshDlgProcDel;
    private static RECT _netPill;

    private static bool IsOnNetPill(int x, int y) { return x >= _netPill.Left && x < _netPill.Right && y >= _netPill.Top && y < _netPill.Bottom; }

    private static string MeshFolder { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LanMac"); } }
    private static MeshIdentity MeshFromEnvironment()
    {
        return MeshIdentity.From((Environment.GetEnvironmentVariable("LANMAC_MESH_NAME") ?? "").Trim(), (Environment.GetEnvironmentVariable("LANMAC_MESH_SECRET") ?? "").Trim());
    }
    // What the user did here last: 1 left, 0 joined, -1 neither.
    private static int MeshChoice()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath))
            {
                object left = k == null ? null : k.GetValue("MeshLeft");
                return left is int ? (int)left : -1;
            }
        }
        catch (Exception) { return -1; }
    }
    // What the user has set up here comes first. Who never did keeps the order there was before.
    private static MeshIdentity FindMesh()
    {
        MeshIdentity found = MeshFromEnvironment();
        if (found != null) return found;
        int choice = MeshChoice();
        string own = Path.Combine(MeshFolder, "mesh.conf"), beside = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "mesh.conf");
        foreach (string file in choice == 1 ? new string[] { own } : choice == 0 ? new string[] { own, beside } : new string[] { beside, own })
        {
            try { if (File.Exists(file)) found = MeshIdentity.Read(File.ReadAllText(file)); } catch (Exception) { }
            if (found != null) return found;
        }
        if (choice == 1) return null;
        try
        {
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(EtMeshRes))
                if (s != null) using (StreamReader r = new StreamReader(s)) return MeshIdentity.Read(r.ReadToEnd());
        }
        catch (Exception) { }
        return null;
    }

    // Joins a mesh, or leaves it with null. Connections through the old one end.
    private static void UseMesh(MeshIdentity mesh)
    {
        string file = Path.Combine(MeshFolder, "mesh.conf");
        if (mesh != null)
        {
            Directory.CreateDirectory(MeshFolder);
            File.WriteAllText(file + ".tmp", mesh.Write());
            File.Copy(file + ".tmp", file, true);
            File.Delete(file + ".tmp");
        }
        else if (File.Exists(file)) File.Delete(file);
        using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegPath)) k.SetValue("MeshLeft", mesh == null ? 1 : 0, RegistryValueKind.DWord);

        foreach (MacTileSession t in _tiles.ToArray()) if (t.UseSocks5) RemoveTile(t);
        lock (_peerLock) // What was true in the old one must not show up any more.
        {
            _mesh = mesh; _meshGeneration++; _meshSwitching++;
            _latestWanPeers = new List<DiscoveredPeer>();
            _wanGatewayOnline = false; _myWanIp = "";
        }
        _wanHubMode = mesh != null;
        _relayOnly = false;
        _meshSince = LanProto.SteadyTime();
        if (mesh != null)
        {
            foreach (KnownDevice d in _known.List) if (_tiles.Count < MaxTiles && KnownDevices.IsMesh(d.Key)) ShowKnown(d);
            SetTimer(_hWallWnd, new IntPtr(2), 3000, IntPtr.Zero);
        }
        ThreadPool.QueueUserWorkItem(_ =>
        {
            lock (_etLock)
            {
                StopManagedEasyTier();
                lock (_peerLock) _meshSwitching--;
                StartManagedEasyTier();
                if (_mesh == null && !string.IsNullOrEmpty(_etDir)) try { File.Delete(Path.Combine(_etDir, "win_unified_wan.toml")); } catch (Exception) { }
            }
        });
        UpdateTileHeadersAndTitle();
        RefreshWallMenu();
    }

    private static string MeshStatus()
    {
        if (Assembly.GetExecutingAssembly().GetManifestResourceInfo(EtBundleRes) == null && !File.Exists(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, @"easytier\easytier-core.exe")))
            return "这份 LanMac Pro 缺少组网组件，请重新下载安装。";
        if (!_wanHubMode) return "这次以纯局域网方式打开，没有启动组网。";
        lock (_peerLock)
        {
            if (!_wanGatewayOnline || string.IsNullOrEmpty(_myWanIp))
                return LanProto.SteadyTime() - _meshSince < 30 ? "正在启动组网，通常需要几秒…" : "组网还没有启动。请检查网络，代理或安全软件也可能拦截了它。";
            int others = _latestWanPeers.Count;
            return "组网已启动，本机地址 " + _myWanIp + "。" + (others == 0 ? "还没有发现其他在线的电脑。" : "其他在线的电脑：" + others + " 台。");
        }
    }
    private static void ShowMeshStatus()
    {
        if (_hMeshDlg == IntPtr.Zero || !IsWindowVisible(_hMeshDlg) || _mesh == null) return;
        string status = MeshStatus();
        if (GetCtrlText(_hMeshStatus) != status) SetWindowText(_hMeshStatus, status);
    }

    private static void ShowMeshDialog()
    {
        if (MeshFromEnvironment() != null)
        {
            MessageBox(_hWallWnd, "公网组网由环境变量设置。要在这里更改，请先去掉 LANMAC_MESH_NAME 和 LANMAC_MESH_SECRET，再重新打开 LanMac Pro。", AppTitle, 0x40);
            return;
        }
        if (_hMeshDlg == IntPtr.Zero || !IsWindow(_hMeshDlg))
        {
            RECT wa;
            SystemParametersInfo(0x0030, 0, out wa, 0);
            const int w = 446, h = 372;
            _hMeshDlg = CreateWindowEx(0, "LanMacMeshDlgClass", "公网组网设置", 0x00CA0000, (wa.Left + wa.Right - w) / 2, (wa.Top + wa.Bottom - h) / 2, w, h, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);
            EnableDarkTitleBar(_hMeshDlg);
            ApplyWindowIcons(_hMeshDlg);
            _hMeshText = AddStatic(_hMeshDlg, "", 18, 14, 404, 146);
            // Several lines, only for what a pairing code is made of
            _hMeshCode = CreateWindowEx(0x00000200, "EDIT", "", 0x50010044, 18, 166, 404, 50, _hMeshDlg, new IntPtr(IDC_MESH_CODE), _hInst, IntPtr.Zero);
            SendMessage(_hMeshCode, WM_SETFONT, _hFont, new IntPtr(1));
            ImmAssociateContext(_hMeshCode, IntPtr.Zero);
            _hMeshStatus = AddStatic(_hMeshDlg, "", 18, 226, 404, 42);
            _hMeshOk = AddMeshButton(IDC_MESH_OK, 18, 160);
            _hMeshOther = AddMeshButton(IDC_MESH_OTHER, 188, 130);
            _hMeshClose = AddMeshButton(IDC_MESH_CLOSE, 328, 94);
        }
        FillMeshDialog("", "");
        ShowWindow(_hMeshDlg, 5);
        SetForegroundWindow(_hMeshDlg);
        SetFocus(_hMeshCode);
    }
    private static IntPtr AddMeshButton(int id, int x, int w)
    {
        IntPtr button = CreateWindowEx(0, "BUTTON", "", 0x5001000B, x, 280, w, 34, _hMeshDlg, new IntPtr(id), _hInst, IntPtr.Zero);
        SendMessage(button, WM_SETFONT, _hFontBold, new IntPtr(1));
        return button;
    }
    // Without a mesh the field takes the code of another computer, otherwise it shows ours.
    private static void FillMeshDialog(string typed, string note)
    {
        MeshIdentity mesh = _mesh;
        SetWindowText(_hMeshText, mesh == null
            ? "让不在同一个局域网里的电脑也能互相找到。\n\n第一台电脑：点「创建新组网」，会得到一个配对码。\n其他电脑：把配对码粘贴到下面，点「加入」。\n\n所有电脑要用同一个配对码，不要各自创建。"
            : "公网组网已设置。在其他电脑上打开「公网组网设置」，粘贴下面的配对码，它们就会互相出现在监控墙上。\n\n配对码相当于组网的钥匙，只用在自己的电脑上，不要发到公开的地方。连接时仍然需要对方的密码 (PIN)。");
        SendMessage(_hMeshCode, 0x00CF, new IntPtr(mesh == null ? 0 : 1), IntPtr.Zero); // EM_SETREADONLY
        SetWindowText(_hMeshCode, mesh == null ? typed : mesh.Code);
        SetWindowText(_hMeshStatus, mesh == null ? note : MeshStatus());
        SetWindowText(_hMeshOk, mesh == null ? "加入 (Enter)" : "📋 复制配对码");
        SetWindowText(_hMeshOther, mesh == null ? "创建新组网" : "退出组网…");
        SetWindowText(_hMeshClose, mesh == null ? "取消" : "完成");
        InvalidateRect(_hMeshDlg, IntPtr.Zero, true);
    }
    private static void ChangeMesh(MeshIdentity mesh)
    {
        try { UseMesh(mesh); }
        catch (Exception e) { MessageBox(_hMeshDlg, "没能保存公网组网设置：" + e.Message, AppTitle, 0x30); return; }
        FillMeshDialog("", "");
    }

    private static IntPtr MeshDlgWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case WM_DRAWITEM:
                HandleOwnerDrawButton(lParam);
                return new IntPtr(1);
            case WM_CTLCOLORSTATIC: // also of the field while it is read-only
                bool isCode = lParam == _hMeshCode;
                SetTextColor(wParam, isCode ? Rgb(125, 224, 255) : lParam == _hMeshStatus ? (_mesh == null ? Rgb(253, 186, 116) : Rgb(125, 211, 252)) : Rgb(226, 232, 240));
                SetBkColor(wParam, isCode ? Rgb(24, 33, 49) : Rgb(17, 22, 33));
                return isCode ? _hEditBrush : _hDlgBrush;
            case WM_CTLCOLOREDIT:
                SetTextColor(wParam, Rgb(125, 224, 255));
                SetBkColor(wParam, Rgb(24, 33, 49));
                return _hEditBrush;
            case WM_COMMAND:
                int id = wParam.ToInt32() & 0xFFFF;
                MeshIdentity mesh = _mesh;
                if (id == IDC_MESH_CLOSE) SendMessage(hWnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                else if (id == IDC_MESH_OK && mesh != null)
                {
                    SetWindowsClipboardText(hWnd, mesh.Code);
                    SetWindowText(_hMeshOk, "✓ 已复制");
                    InvalidateRect(_hMeshOk, IntPtr.Zero, false);
                }
                else if (id == IDC_MESH_OK)
                {
                    string typed = GetCtrlText(_hMeshCode);
                    MeshIdentity found = MeshIdentity.FromCode(typed);
                    if (found != null) ChangeMesh(found);
                    else FillMeshDialog(typed, typed.Trim() == "" ? "请先粘贴其他电脑上的配对码。如果这是第一台，请点「创建新组网」。" : "配对码不完整或有误，请在另一台电脑上重新复制。");
                }
                else if (id == IDC_MESH_OTHER && mesh == null) ChangeMesh(MeshIdentity.Create());
                else if (id == IDC_MESH_OTHER && MessageBox(hWnd, "退出公网组网？\n\n经公网的连接会断开，本机不再出现在其他电脑上。本机保存的配对码会删除，要重新加入，需要从其他电脑复制。局域网不受影响。", AppTitle, 0x134) == 6) ChangeMesh(null);
                return IntPtr.Zero;
            case WM_CLOSE:
                ShowWindow(hWnd, 0);
                SetForegroundWindow(_hWallWnd);
                return IntPtr.Zero;
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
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
            if (_focusedPopoutTile == this) SyncLocalClipboardToTile(this);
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
