using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32;

[assembly: AssemblyTitle("LanMac Pro")]
[assembly: AssemblyProduct("LanMac Pro")]
[assembly: AssemblyVersion(LanProto.AppVersion + ".0")]
[assembly: AssemblyFileVersion(LanProto.AppVersion + ".0")]
[assembly: AssemblyInformationalVersion(LanProto.AppVersion)]

// LanMacClient v5.1 - Ultra-lightweight Windows <-> Multi-Device Surveillance Video Wall & Remote Control
// Tailor-made for ThinkPad X250 (i7-5600U + Intel HD Graphics 5500, 8GB RAM)
// Architecture:
//   - Grid Wall Mode (2x2 / 3x3): Up to 9 simultaneous live Macs at 480px @ 5fps (~220kbps each)
//   - Zoom Focus Mode: Double-click any Mac -> instant 1920 @ 60fps DXVA hardware control,
//                      background Macs auto-pause video (0 bps, 0% GPU) while staying connected!
//   - Zero WinForms/WPF/Electron overhead, zero third-party DLLs, strict localhost SOCKS5 gateway.
internal static partial class Program
{
    private const string AppTitle = "LanMac 全平台监控控台";
    private const string RegPath = @"Software\LanMac";
    private const int DefaultPort = 38900;
    private const int DiscoveryPort = 38901;
    private const int MaxTiles = 9;

    // Wire protocol packet types (v5.0.2, aligned with src/macos/*.swift)
    private const byte PKT_HELLO_REQ      = LanProto.PKT_HELLO_REQ;
    private const byte PKT_HELLO_OK       = LanProto.PKT_HELLO_OK;
    private const byte PKT_HELLO_ERR      = LanProto.PKT_HELLO_ERR;
    private const byte PKT_HOST_PROOF     = LanProto.PKT_HOST_PROOF;
    private const byte PKT_H264_AU        = LanProto.PKT_H264_AU;
    private const byte PKT_FRAME_ACK      = LanProto.PKT_FRAME_ACK;
    private const byte PKT_STREAM_INFO    = LanProto.PKT_STREAM_INFO;
    private const byte PKT_CONTROL_STATUS = LanProto.PKT_CONTROL_STATUS;
    private const byte PKT_VIDEO_METRICS  = LanProto.PKT_VIDEO_METRICS;
    private const byte PKT_PRIVACY_STATE  = LanProto.PKT_PRIVACY_STATE;
    private const byte PKT_MOUSE_MOVE     = LanProto.PKT_MOUSE_MOVE;
    private const byte PKT_MOUSE_BTN      = LanProto.PKT_MOUSE_BTN;
    private const byte PKT_MOUSE_WHEEL    = LanProto.PKT_MOUSE_WHEEL;
    private const byte PKT_KEY_EVENT      = LanProto.PKT_KEY_EVENT;
    private const byte PKT_REQ_KEYFRAME   = LanProto.PKT_REQ_KEYFRAME;
    private const byte PKT_SET_CONFIG     = LanProto.PKT_SET_CONFIG;
    private const byte PKT_CLIP_TEXT      = LanProto.PKT_CLIP_TEXT;
    private const byte PKT_FILE           = LanProto.PKT_FILE;
    private const byte PKT_AUDIO          = LanProto.PKT_AUDIO;
    private const byte PKT_DROP           = LanProto.PKT_DROP;
    private const byte PKT_PING           = LanProto.PKT_PING;
    private const byte PKT_PONG           = LanProto.PKT_PONG;
    private const byte PKT_BYE            = LanProto.PKT_BYE;

    // Win32 Messages
    private const uint WM_DESTROY = 0x0002;
    private const uint WM_SIZE = 0x0005;
    private const uint WM_ACTIVATE = 0x0006;
    private const uint WM_KILLFOCUS = 0x0008;
    private const uint WM_PAINT = 0x000F;
    private const uint WM_CLOSE = 0x0010;
    private const uint WM_ERASEBKGND = 0x0014;
    private const uint WM_GETMINMAXINFO = 0x0024;
    private const uint WM_DRAWITEM = 0x002B;
    private const uint WM_SETFONT = 0x0030;
    private const uint WM_SETICON = 0x0080;
    private const uint WM_KEYDOWN = 0x0100;
    private const uint WM_KEYUP = 0x0101;
    private const uint WM_SYSKEYDOWN = 0x0104;
    private const uint WM_SYSKEYUP = 0x0105;
    private const uint WM_COMMAND = 0x0111;
    private const uint WM_TIMER = 0x0113;
    private const uint WM_INPUTLANGCHANGEREQUEST = 0x0050;
    private const uint WM_CTLCOLOREDIT = 0x0133;
    private const uint WM_CTLCOLORLISTBOX = 0x0134;
    private const uint WM_CTLCOLORSTATIC = 0x0138;
    private const uint WM_MOUSEMOVE = 0x0200;
    private const uint WM_MOUSELEAVE = 0x02A3;
    private const uint WM_SETCURSOR = 0x0020;
    private const uint WM_LBUTTONDOWN = 0x0201;
    private const uint WM_LBUTTONUP = 0x0202;
    private const uint WM_LBUTTONDBLCLK = 0x0203;
    private const uint WM_RBUTTONDOWN = 0x0204;
    private const uint WM_RBUTTONUP = 0x0205;
    private const uint WM_MBUTTONDOWN = 0x0207;
    private const uint WM_MBUTTONUP = 0x0208;
    private const uint WM_MOUSEWHEEL = 0x020A;
    private const uint WM_MOUSEHWHEEL = 0x020E;
    private const uint WM_CAPTURECHANGED = 0x0215;
    private const uint WM_POWERBROADCAST = 0x0218;
    private const uint WM_DROPFILES = 0x0233;
    private const uint WM_CLIPBOARDUPDATE = 0x031D;

    private const uint WM_APP_WAN_PEERS    = 0x8020;
    private const uint WM_APP_TILE_CHANGED = 0x8021;
    private const uint WM_APP_SET_CLIP     = 0x8022;
    private const uint WM_APP_LAN_FOUND    = 0x8023;
    private const uint WM_APP_HOST_STATE   = 0x8024;
    private const uint WM_APP_TILE_ALERT   = 0x8025;
    private const uint WM_APP_REPROMPT_PIN = 0x8026;
    private const uint WM_APP_EXIT_FS      = 0x8027;
    private const uint WM_APP_DOCK_TILE    = 0x8028;
    private const uint WM_APP_ASK_PLAIN    = 0x8029;
    private const uint WM_APP_TRANSFER_UI  = 0x802A;
    private const uint WM_APP_UPDATE_INFO  = 0x802B;
    private const uint WM_APP_DELAYED_PASTE = 0x802C;
    private const uint WM_APP_APPLY_FILES  = 0x802D;
    private const uint WM_APP_APPLY_UPDATE = 0x802E;
    private const uint WM_APP_LAN_SCANNED  = 0x802F;

    // Add-Mac Dialog Control IDs
    private const int IDC_ADD_IP   = 101;
    private const int IDC_ADD_PIN  = 102;
    private const int IDC_ADD_CTRL = 103;
    private const int IDC_ADD_WAN  = 104;
    private const int IDC_ADD_OK   = 105;
    private const int IDC_ADD_SCAN = 106;
    private const int IDC_ADD_LBL  = 107;
    private const int IDC_ADD_LIST = 108;
    private const int IDC_ADD_SAVE = 109;

    // Pin / Password Prompt Dialog Control IDs
    private const int IDC_PIN_TITLE  = 120;
    private const int IDC_PIN_EDIT   = 121;
    private const int IDC_PIN_SHOW   = 122;
    private const int IDC_PIN_OK     = 123;
    private const int IDC_PIN_CANCEL = 124;
    private const int IDC_PIN_RANDOM = 125;
    private const int IDC_PIN_COPY   = 126;
    private const int IDC_PIN_SAVE   = 127;

    // Wall Menu IDs
    private const int IDM_GRID_AUTO     = 200;
    private const int IDM_GRID_2X2      = 201;
    private const int IDM_GRID_3X3      = 202;
    private const int IDM_ADD_MAC       = 203;
    private const int IDM_REFRESH_ALL   = 204;
    private const int IDM_REMOVE_SEL    = 205;
    private const int IDM_EXIT_ALL      = 206;
    private const int IDM_TOGGLE_HOST   = 207;
    private const int IDM_EDIT_HOST_PIN = 208;
    private const int IDM_DISCONN_ALL   = 209;
    private const int IDM_DOCK_ALL      = 245;

    private const int IDM_QUAL_AUTO     = 210;
    private const int IDM_QUAL_1920     = 211;
    private const int IDM_QUAL_1600     = 212;
    private const int IDM_QUAL_1280     = 213;
    private const int IDM_QUAL_NATIVE   = 214;
    private const int IDM_QUAL_2560     = 215;

    private const int IDM_DISP_NEXT     = 220;
    private const int IDM_DISP_REFRESH  = 221;
    private const int IDM_SPACE_PREV    = 222;
    private const int IDM_SPACE_NEXT    = 223;
    private const int IDM_SPACE_MC      = 224;
    private const int IDM_ACT_IME       = 225;
    private const int IDM_ACT_CLIP      = 226;
    private const int IDM_ACT_TASKMGR   = 227;
    private const int IDM_ACT_LOCK      = 228;

    private const int IDM_FULLSCREEN    = 230;
    private const int IDM_REFRESH_FRAME = 231;
    private const int IDM_TOGGLE_ZOOM   = 232;
    private const int IDM_CTX_ZOOM      = 233;
    private const int IDM_CTX_DISCONN   = 234;
    private const int IDM_CTX_REMOVE    = 235;
    private const int IDM_HOST_STATUS   = 236;
    private const int IDM_HOST_PIN_BTN  = 237;
    private const int IDM_CTX_FORGETPIN = 238;
    private const int IDM_CTX_DOCK      = 239;
    private const int IDM_TB_GRID_MENU  = 240;
    private const int IDM_TB_QUAL_MENU  = 241;
    private const int IDM_TB_DISP_MENU  = 242;
    private const int IDM_POP_DOCK      = 243;
    private const int IDM_POP_FULL      = 244;
    private const int IDM_FS_PIN        = 246;
    private const int IDM_TB_AUDIO_MENU = 247;
    private const int IDM_AUDIO_PLAY    = 248;
    private const int IDM_AUDIO_MUTE    = 249;
    private const int IDM_DISP_BASE     = 250; // 250..257
    private const int IDM_CHECK_UPDATE  = 260;
    private const int IDM_XFER_FETCH    = 261;
    private const int IDM_XFER_CANCEL   = 262;
    private const int IDM_PRIVACY_TOGGLE = 263;

    private const int IDC_HEADER_BASE   = 400; // 400..408
    private const int IDC_EMPTY_BASE    = 420; // 420..428
    private const int TopBarHeight      = 48;
    private const int PopoutBarHeight   = 40;
    private const int XferBarHeight     = 30;
    private const int TileHeaderHeight  = 30;

    // Embedded Single-File EasyTier Mesh Runtime (loads private mesh credentials from build resource, mesh.conf, or env vars)
    private const string EtMeshRes    = "LanMac.mesh";
    private const string EtBundleRes  = "LanMac.easytier";
    private static string _etDir = "";
    private static Process _etProcess = null;
    private static IntPtr _hEtJob = IntPtr.Zero;
    private static readonly object _etLock = new object();
    private static Mutex _singleInstanceMutex = null;

    // Global App State & Cyber-Obsidian UI Resources
    private static IntPtr _hInst;
    private static IntPtr _hIconLarge = IntPtr.Zero;
    private static IntPtr _hIconSmall = IntPtr.Zero;
    private static IntPtr _hFont;
    private static IntPtr _hFontBold;
    private static IntPtr _hFontTitle;
    private static IntPtr _hFontSmall;
    private static IntPtr _hFontMono;
    private static IntPtr _hBgDark;
    private static IntPtr _hHdrNormal;
    private static IntPtr _hHdrSel;
    private static IntPtr _hSlotBrush;
    private static IntPtr _hDlgBrush;
    private static IntPtr _hEditBrush;
    private static IntPtr _hCurArrow;
    private static IntPtr _hCurHand;

    private static IntPtr _hWallWnd;
    private static IntPtr _hTopBar;
    private static IntPtr _hAddDlg;
    private static IntPtr _hAddSave;
    private static IntPtr _hAddList, _hAddIp, _hAddPin, _hAddCtrl, _hAddWan, _hAddLbl;
    private static IntPtr _hPinDlg, _hPinTitle, _hPinEdit, _hPinShow, _hPinOk, _hPinRandom, _hPinCopy, _hPinSave;
    private static MacTileSession _pinDlgTile = null;
    private static MacTileSession _repromptPinTile = null;
    private static IntPtr _hGridMenu, _hQualityMenu, _hDisplayMenu, _hAudioMenu;
    private static IntPtr[] _emptySlots = new IntPtr[MaxTiles];
    private static int _hoverEmptyIdx = -1;
    private static bool _playRemoteSound = false;
    private static bool _muteRemoteSpeaker = true;
    private static string[] _launchArgs = new string[0];
    private static readonly WinUpdater _winUpdater = new WinUpdater();
    private static WinRelease _availableRelease = null;
    private static WinRelease _pendingPromptRelease = null;
    private static string _pendingUpdateMsg = null;
    private static volatile bool _pendingUpdateOfferBrowser = false;
    private static volatile string _updateStatusLabel = null;
    private static volatile bool _updateCheckBusy = false;
    private static volatile bool _updateInProgress = false;
    private static string _stagedUpdateExe = null;
    private static string _pendingSwapScript = null;
    private static volatile bool _updatingRestart = false;
    private static string _resumeNote; // ResumedScreen, for the new version
    private static readonly object _plainAskLock = new object();
    private static MacTileSession _askPlainTile = null;
    private static bool _askPlainUsedEnc = false;
    private static readonly object _pasteLock = new object();
    private static MacTileSession _pendingPasteTile = null;
    private static readonly object _applyFilesLock = new object();
    private sealed class PendingFileApply { public MacTileSession Tile; public string Purpose; public string[] Paths; public ManualResetEvent Done = new ManualResetEvent(false); public Exception Error; }
    private static readonly Queue<PendingFileApply> _pendingFileApplies = new Queue<PendingFileApply>();

    private struct TopBarButton
    {
        public int Id;
        public string Label;
        public RECT Rect;
        public uint FillCol, HoverFillCol, BorderCol, TextCol, DotCol;
        public bool MonoFont;
    }
    private static TopBarButton[] _topBtns = new TopBarButton[0];
    private static int _hoverTopBtn = -1;
    private static bool _topTracking = false;
    private static long _pinCopiedUntilTick = 0;
    private static MacTileSession _hoverHeaderTile = null;

    private static WndProcDelegate _wallProcDel;
    private static WndProcDelegate _topBarProcDel;
    private static WndProcDelegate _headerProcDel;
    private static WndProcDelegate _emptyProcDel;
    private static WndProcDelegate _tileProcDel;
    private static WndProcDelegate _popoutProcDel;
    private static WndProcDelegate _popoutBarProcDel;
    private static WndProcDelegate _xferBarProcDel;
    private static WndProcDelegate _placeholderProcDel;
    private static WndProcDelegate _fsBarProcDel;
    private static WndProcDelegate _addDlgProcDel;
    private static WndProcDelegate _pinDlgProcDel;
    private static LowLevelKeyboardProc _kbHookDel;
    private static IntPtr _hKbHook = IntPtr.Zero;

    private static volatile bool _running = true;
    private static volatile bool _ctrlAsCmd = true;
    private static volatile bool _wallMinimized = false;
    private static volatile bool _hostAllowed = true;
    private static string _myLocalIp = "";
    private static string _myWanIp = "";
    private static volatile bool _wanGatewayOnline = false;
    private static int _wanFailStreak = 0;
    private static long _lastWanHealTick = 0;
    private static bool _isFullscreen = false;
    private static WINDOWPLACEMENT _savedPlacement;

    private static bool _wanHubMode = false;
    private static string _defaultPin = "";
    private static string _savedHostPin = "";
    private static string _lastHostSetting = "";
    private static bool _lastWanSetting = false;
    private static string _pendingClipText = null;
    private static string _lastRemoteClip = "";
    private static string _pendingAlertText = null;

    private static int _gridLayoutMode = 0; // 0=Auto (2x2 for <=4, 3x2 for 5-6, 3x3 for 7-9), 1=2x2, 2=3x3
    private static readonly object _tilesLock = new object();
    private static readonly List<MacTileSession> _tiles = new List<MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByHwnd = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByHeader = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByPopout = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByPopoutBar = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByXferBar = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, MacTileSession> _tileByPlaceholder = new Dictionary<IntPtr, MacTileSession>();
    private static readonly Dictionary<IntPtr, FsFloatingBar> _fsBarByHwnd = new Dictionary<IntPtr, FsFloatingBar>();
    private static FsFloatingBar _wallFsBar = null;
    private static int _nextHeaderCtrlId = IDC_HEADER_BASE;
    private static int _popoutCascadeIdx = 0;
    private static MacTileSession _selectedTile = null;
    private static MacTileSession _focusedPopoutTile = null;

    // Peer Discovery state
    private struct DiscoveredPeer { public string Name, Ip, Route, Lat; }
    private static readonly object _peerLock = new object();
    private static List<DiscoveredPeer> _latestWanPeers = new List<DiscoveredPeer>();
    private static List<LanHost> _latestLanHosts = new List<LanHost>();
    private static List<LanHost> _dialogHosts = new List<LanHost>(); // as listed in the add dialog
    private static bool _dialogScans = false;
    private static KnownDevices _known = new KnownDevices();
    private static readonly HashSet<string> _removedDevices = new HashSet<string>(); // by the user, until the app starts again
    private static UdpClient _lanScan;
    private static int _lanScanBusy = 0;
    private static int _wanScanBusy = 0;

    [STAThread]
    private static void Main(string[] args)
    {
        List<ResumedScreen> resumed = ResumedScreen.Take();
        _launchArgs = Array.FindAll(args ?? new string[0], a => a != "--login"); // An update opens the window again.
        // Per-Monitor DPI v2 (Windows 10 1703+) for pixel-exact coordinates on mixed-DPI multi-monitor setups!
        try { if (!SetProcessDpiAwarenessContext(new IntPtr(-4))) SetProcessDPIAware(); }
        catch { try { SetProcessDPIAware(); } catch { } }

        string directIp = null;
        bool explicitLan = false;
        bool allowMulti = false;
        if (args != null && args.Length > 0)
        {
            List<string> posArgs = new List<string>();
            for (int i = 0; i < args.Length; i++)
            {
                string a = (args[i] ?? "").Trim();
                if (string.IsNullOrEmpty(a)) continue;
                if (a == "--wan-hub") _wanHubMode = true;
                else if (a == "--lan") explicitLan = true;
                else if (a == "--multi") allowMulti = true;
                else if (a == "--login") _atLogin = true;
                else posArgs.Add(a);
            }
            if (posArgs.Count >= 1)
            {
                if (_wanHubMode)
                {
                    _defaultPin = posArgs[0];
                }
                else
                {
                    directIp = posArgs[0];
                    if (posArgs.Count >= 2) _defaultPin = posArgs[1];
                }
            }
        }
        // Direct desktop double-click (no args): automatically enable silent embedded WAN + LAN unified hub!
        if (!explicitLan && string.IsNullOrEmpty(directIp)) _wanHubMode = true;

        if (!allowMulti && string.IsNullOrEmpty(directIp))
        {
            bool createdNew;
            _singleInstanceMutex = new Mutex(true, "Local\\LanMacPro_SingleInstance_v1", out createdNew);
            if (!createdNew)
            {
                IntPtr existing = FindWindow("LanMacWallClass", null);
                if (existing != IntPtr.Zero)
                {
                    ShowWindow(existing, 9); // SW_RESTORE
                    SetForegroundWindow(existing);
                }
                return;
            }
        }

        int mfHr = MFStartup(0x00020070, 0);
        if (mfHr < 0)
        {
            MessageBox(IntPtr.Zero, "Media Foundation 初始化失败 (0x" + mfHr.ToString("X") + ")", AppTitle, 0x10);
            return;
        }

        // Initialize shared D3D11 + DXVA Device Manager on an MTA thread so ALL MTA worker threads share it cleanly!
        bool gpuOk = false;
        Thread gpuInit = new Thread(() => { gpuOk = GpuShared.Init(); }) { IsBackground = true };
        gpuInit.Start();
        gpuInit.Join();
        if (!gpuOk)
        {
            MessageBox(IntPtr.Zero, "Direct3D 11 硬件解码引擎初始化失败", AppTitle, 0x10);
            MFShutdown();
            return;
        }

        _hInst = GetModuleHandle(null);
        try
        {
            string selfExe = Process.GetCurrentProcess().MainModule.FileName;
            IntPtr hL = IntPtr.Zero, hS = IntPtr.Zero;
            if (ExtractIconEx(selfExe, 0, out hL, out hS, 1) > 0)
            {
                _hIconLarge = hL;
                _hIconSmall = hS;
            }
        }
        catch { }
        _hCurArrow = LoadCursor(IntPtr.Zero, new IntPtr(32512));
        _hCurHand = LoadCursor(IntPtr.Zero, new IntPtr(32649));
        _hFont = CreateFont(-14, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
        _hFontBold = CreateFont(-13, 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
        _hFontTitle = CreateFont(-18, 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
        _hFontSmall = CreateFont(-12, 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
        _hFontMono = CreateFont(-13, 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5, 0, "Consolas");
        _hBgDark = CreateSolidBrush(Rgb(10, 13, 20));      // #0A0D14 deep obsidian canvas
        _hHdrNormal = CreateSolidBrush(Rgb(19, 26, 38));   // #131A26
        _hHdrSel = CreateSolidBrush(Rgb(14, 36, 56));      // #0E2438
        _hSlotBrush = CreateSolidBrush(Rgb(14, 19, 29));   // #0E131D
        _hDlgBrush = CreateSolidBrush(Rgb(17, 22, 33));    // #111621
        _hEditBrush = CreateSolidBrush(Rgb(24, 33, 49));   // #182131

        _wallProcDel = WallWndProc;
        _topBarProcDel = TopBarWndProc;
        _headerProcDel = HeaderWndProc;
        _emptyProcDel = EmptySlotWndProc;
        _tileProcDel = TileWndProc;
        _popoutProcDel = PopoutWndProc;
        _popoutBarProcDel = PopoutBarWndProc;
        _xferBarProcDel = XferBarWndProc;
        _placeholderProcDel = PlaceholderSlotWndProc;
        _fsBarProcDel = FsBarWndProc;
        _addDlgProcDel = AddDlgWndProc;
        _pinDlgProcDel = PinDlgWndProc;
        _meshDlgProcDel = MeshDlgWndProc;
        _kbHookDel = KeyboardHookProc;

        RegisterWindowClass("LanMacWallClass", _wallProcDel, _hBgDark, 0x0003);
        RegisterWindowClass("LanMacTopBarClass", _topBarProcDel, _hBgDark, 0x000B);       // CS_DBLCLKS | CS_HREDRAW | CS_VREDRAW
        RegisterWindowClass("LanMacHeaderClass", _headerProcDel, _hHdrNormal, 0x000B);
        RegisterWindowClass("LanMacEmptyClass", _emptyProcDel, _hSlotBrush, 0x000B);
        RegisterWindowClass("LanMacTileClass", _tileProcDel, _hBgDark, 0x000B);            // CS_DBLCLKS | CS_HREDRAW | CS_VREDRAW
        RegisterWindowClass("LanMacPopoutClass", _popoutProcDel, _hBgDark, 0x0003);        // Independent Big-Screen Popout Window
        RegisterWindowClass("LanMacPopoutBarClass", _popoutBarProcDel, _hBgDark, 0x000B);  // Popout Cyber-Tech 40px TopBar
        RegisterWindowClass("LanMacXferBarClass", _xferBarProcDel, _hBgDark, 0x000B);      // Popout File Transfer Status Strip
        RegisterWindowClass("LanMacPopoutSlotClass", _placeholderProcDel, _hSlotBrush, 0x000B); // Wall Placeholder while Popped Out
        RegisterWindowClass("LanMacFsBarClass", _fsBarProcDel, _hBgDark, 0x000B);          // Auto-Hide Floating Fullscreen Control Pill
        RegisterWindowClass("LanMacAddDlgClass", _addDlgProcDel, _hDlgBrush, 0);
        RegisterWindowClass("LanMacMeshDlgClass", _meshDlgProcDel, _hDlgBrush, 0);
        RegisterWindowClass("LanMacPinDlgClass", _pinDlgProcDel, _hDlgBrush, 0);

        // Crash-safe startup recovery: restore any speaker silenced before a crash + prune stale clipboard transfers
        WinHostSpeaker.RestoreAll();
        ThreadPool.QueueUserWorkItem(_ => FileExchange.RemoveOldFiles());

        LoadSettings();
        KeepOldPin();
        _myLocalIp = WinHostEngine.GetLocalIPv4();
        CreateWallWindow();

        // Automatically start embedded Windows Host (0% GPU while idle; wakes on incoming connection!)
        WinHostEngine.OnBeingControlledChanged = (active, addr) =>
        {
            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_HOST_STATE, new IntPtr(active ? 1 : 0), IntPtr.Zero);
        };
        WinHostEngine.OnChainChanged = NotifyChainChanged;
        // Generate a unique cryptographic password per computer on first run
        if (string.IsNullOrEmpty(_savedHostPin))
        {
            _savedHostPin = WinHostEngine.GenerateUniquePin();
            SaveSettings();
        }
        WinHostEngine.Start(_savedHostPin);
        RefreshWallMenu();
        UpdateWallTitle();

        if (resumed.Exists(s => s.Relay)) _relayOnly = true; // The tunnel can start that way at once.
        _mesh = FindMesh();
        bool isHub = _wanHubMode;
        if (_mesh == null) _wanHubMode = false;
        if (!_wanHubMode && resumed.Exists(s => s.Key.StartsWith("10.126.126.") || s.Key.StartsWith("10.0.0."))) StartManagedEasyTierAsync();
        foreach (ResumedScreen s in resumed) Resume(s);
        foreach (KnownDevice d in _known.List) if (_tiles.Count < MaxTiles && (_wanHubMode || !KnownDevices.IsMesh(d.Key))) ShowKnown(d);

        if (_wanHubMode)
        {
            StartManagedEasyTierAsync();
            SetTimer(_hWallWnd, new IntPtr(2), 3000, IntPtr.Zero); // Discover online peers every 3s (STANDBY ONLY, zero auto-connect!)
        }
        else if (!string.IsNullOrEmpty(directIp))
        {
            bool wan = directIp == "127.0.0.1" || directIp.StartsWith("127.0.0.1:") || directIp.StartsWith("10.126.126.");
            if (directIp.StartsWith("10.126.126.") || directIp.StartsWith("10.0.0.")) StartManagedEasyTierAsync();
            MacTileSession t = AddOrGetTile(directIp, directIp, _defaultPin, wan, wan ? "公网" : "局域网", true, true);
            if (t != null) PopOutTile(t);
        }
        else if (!isHub && resumed.Count == 0 && _known.List.Count == 0)
        {
            // Explicit --lan mode: show surveillance wall + quick Add-Mac dialog
            ShowAddMacDialog();
        }

        StartLanDiscovery();
        SetTimer(_hWallWnd, new IntPtr(4), 5000, IntPtr.Zero); // Computers in the local network, STANDBY ONLY as well

        // Silent background update check shortly after launch (never blocks startup)
        SetTimer(_hWallWnd, new IntPtr(3), 4000, IntPtr.Zero);

        TrimMemory();

        MSG msg;
        while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
        {
            if (_hMeshDlg != IntPtr.Zero && msg.message == WM_KEYDOWN && GetAncestor(msg.hwnd, 2) == _hMeshDlg)
            {
                int k = msg.wParam.ToInt32();
                if (k == 0x0D) { SendMessage(_hMeshDlg, WM_COMMAND, new IntPtr(IDC_MESH_OK), IntPtr.Zero); continue; }
                if (k == 0x1B) { SendMessage(_hMeshDlg, WM_CLOSE, IntPtr.Zero, IntPtr.Zero); continue; }
            }
            if (_hPinDlg != IntPtr.Zero && IsWindowVisible(_hPinDlg) && msg.message == WM_KEYDOWN)
            {
                int k = msg.wParam.ToInt32();
                if (k == 0x0D) { SendMessage(_hPinDlg, WM_COMMAND, new IntPtr(IDC_PIN_OK), IntPtr.Zero); continue; }
                if (k == 0x1B) { SendMessage(_hPinDlg, WM_CLOSE, IntPtr.Zero, IntPtr.Zero); continue; }
            }
            if (_hAddDlg != IntPtr.Zero && IsWindowVisible(_hAddDlg) && msg.message == WM_KEYDOWN)
            {
                int k = msg.wParam.ToInt32();
                if (k == 0x0D) { SendMessage(_hAddDlg, WM_COMMAND, new IntPtr(IDC_ADD_OK), IntPtr.Zero); continue; }
                if (k == 0x1B) { SendMessage(_hAddDlg, WM_CLOSE, IntPtr.Zero, IntPtr.Zero); continue; }
            }
            // Global Fullscreen Escape Interceptor: works regardless of which child control has focus!
            if (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN)
            {
                int k = msg.wParam.ToInt32() & 0xFFFF;
                IntPtr root = GetAncestor(msg.hwnd, 2); // GA_ROOT
                if (root == _hWallWnd && _isFullscreen)
                {
                    bool cHeld = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                    bool aHeld = (GetAsyncKeyState(0x12) & 0x8000) != 0;
                    if (k == 0x1B || k == 0x7A || (cHeld && aHeld && k == 0x46))
                    {
                        ToggleFullscreen(_hWallWnd);
                        continue;
                    }
                }
                else if (root != IntPtr.Zero)
                {
                    MacTileSession popT;
                    if (_tileByPopout.TryGetValue(root, out popT) && popT.PopoutFullscreen)
                    {
                        bool cHeld = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                        bool aHeld = (GetAsyncKeyState(0x12) & 0x8000) != 0;
                        if (cHeld && aHeld && (k == 0x46 || k == 0x1B))
                        {
                            popT.ReleaseModifiers();
                            TogglePopoutFullscreen(popT);
                            continue;
                        }
                        if (cHeld && aHeld && k == 0x47)
                        {
                            DockTileBackToWall(popT);
                            continue;
                        }
                    }
                }
            }
            // Bypass Windows IME translation on ANY live popped-out remote desktop window so Chinese IME never eats keys!
            MacTileSession vidTile;
            bool isVideoMsg = (_tileByHwnd.TryGetValue(msg.hwnd, out vidTile) && vidTile.IsPoppedOut);
            if (!isVideoMsg) TranslateMessage(ref msg);
            DispatchMessage(ref msg);
        }

        _running = false;
        WinHostEngine.Stop(_updatingRestart ? (byte)2 : (byte)1);
        WinHostSpeaker.RestoreAll();
        StopManagedEasyTier();
        UninstallKeyboardHook();
        CloseAllTiles();
        GpuShared.Shutdown();
        if (_hIconLarge != IntPtr.Zero) DestroyIcon(_hIconLarge);
        if (_hIconSmall != IntPtr.Zero) DestroyIcon(_hIconSmall);
        if (_hFont != IntPtr.Zero) DeleteObject(_hFont);
        if (_hFontBold != IntPtr.Zero) DeleteObject(_hFontBold);
        if (_hFontTitle != IntPtr.Zero) DeleteObject(_hFontTitle);
        if (_hFontSmall != IntPtr.Zero) DeleteObject(_hFontSmall);
        if (_hFontMono != IntPtr.Zero) DeleteObject(_hFontMono);
        if (_hBgDark != IntPtr.Zero) DeleteObject(_hBgDark);
        if (_hHdrNormal != IntPtr.Zero) DeleteObject(_hHdrNormal);
        if (_hHdrSel != IntPtr.Zero) DeleteObject(_hHdrSel);
        if (_hSlotBrush != IntPtr.Zero) DeleteObject(_hSlotBrush);
        if (_hDlgBrush != IntPtr.Zero) DeleteObject(_hDlgBrush);
        if (_hEditBrush != IntPtr.Zero) DeleteObject(_hEditBrush);
        MFShutdown();
        if (_singleInstanceMutex != null) { try { _singleInstanceMutex.ReleaseMutex(); _singleInstanceMutex.Close(); } catch { } }
        if (_updatingRestart && !string.IsNullOrEmpty(_pendingSwapScript))
        {
            Environment.SetEnvironmentVariable(ResumedScreen.Variable, _resumeNote);
            try { WinUpdater.StartSwapScript(_pendingSwapScript); }
            catch (Exception ex) { MessageBox(IntPtr.Zero, "启动自动更新替换程序失败：\n\n" + ex.Message, AppTitle, 0x10); }
        }
    }

    #region Shared D3D11 + DXGI Device Manager (Single GPU Instance for All Tiles)
    private static class GpuShared
    {
        public static readonly object GpuLock = new object();
        public static IntPtr pD3dDev, pD3dCtx, pVidDev, pVidCtx, pFactory, pDxgiMgr;
        public static ID3D11VideoDevice VidDev;
        public static ID3D11VideoContext VidCtx;
        public static IDXGIFactory Factory;

        public static bool Init()
        {
            try
            {
                int[] levels = { 0xb100, 0xb000, 0xa100 };
                int fl;
                int hr = D3D11CreateDevice(IntPtr.Zero, 1, IntPtr.Zero, 0x820, levels, (uint)levels.Length, 7,
                    out pD3dDev, out fl, out pD3dCtx);
                if (hr < 0 || pD3dDev == IntPtr.Zero) return false;

                IntPtr pMt;
                Guid gMt = IID_ID3D11Multithread;
                if (Marshal.QueryInterface(pD3dCtx, ref gMt, out pMt) == 0 && pMt != IntPtr.Zero)
                {
                    var mt = (ID3D11Multithread)Marshal.GetObjectForIUnknown(pMt);
                    mt.SetMultithreadProtected(true);
                    Marshal.ReleaseComObject(mt);
                    Marshal.Release(pMt);
                }

                Guid gVD = IID_ID3D11VideoDevice, gVC = IID_ID3D11VideoContext;
                if (Marshal.QueryInterface(pD3dDev, ref gVD, out pVidDev) < 0) return false;
                if (Marshal.QueryInterface(pD3dCtx, ref gVC, out pVidCtx) < 0) return false;
                VidDev = (ID3D11VideoDevice)Marshal.GetObjectForIUnknown(pVidDev);
                VidCtx = (ID3D11VideoContext)Marshal.GetObjectForIUnknown(pVidCtx);

                Guid gFac = IID_IDXGIFactory;
                if (CreateDXGIFactory(ref gFac, out pFactory) < 0 || pFactory == IntPtr.Zero) return false;
                Factory = (IDXGIFactory)Marshal.GetObjectForIUnknown(pFactory);

                uint token;
                if (MFCreateDXGIDeviceManager(out token, out pDxgiMgr) == 0 && pDxgiMgr != IntPtr.Zero)
                {
                    var mgr = (IMFDXGIDeviceManager)Marshal.GetObjectForIUnknown(pDxgiMgr);
                    mgr.ResetDevice(pD3dDev, token);
                    Marshal.ReleaseComObject(mgr);
                }
                return true;
            }
            catch { return false; }
        }

        public static void Shutdown()
        {
            lock (GpuLock)
            {
                ReleaseCom(ref pDxgiMgr);
                if (Factory != null) { try { Marshal.ReleaseComObject(Factory); } catch { } Factory = null; }
                ReleaseCom(ref pFactory);
                if (VidCtx != null) { try { Marshal.ReleaseComObject(VidCtx); } catch { } VidCtx = null; }
                if (VidDev != null) { try { Marshal.ReleaseComObject(VidDev); } catch { } VidDev = null; }
                ReleaseCom(ref pVidCtx);
                ReleaseCom(ref pVidDev);
                ReleaseCom(ref pD3dCtx);
                ReleaseCom(ref pD3dDev);
            }
        }
    }
    #endregion

    #region Per-Mac Tile Session (Independent Network + DXVA Decoder + SwapChain)
    private sealed partial class MacTileSession
    {
        public string Key;          // Unique IP
        public string Host;
        public int Port = DefaultPort;
        public string Pin;
        public string Name;
        public string RouteInfo;
        public bool WanMode;
        public bool UseSocks5;
        public bool StartZoomed;
        public bool IsWindowsHost;
        public bool Discovered;     // Found by a scan, never used. Goes away with the computer.
        public string HostId = "";  // from the local network
        public int Missed = -1;     // How many scans in a row have not found it. -1 if there was none.
        public string PinToRemember; // once it has worked
        public volatile bool JustConnected;

        // Scans cannot find those behind a forwarded port or a name.
        public bool CanBeFound
        {
            get { IPAddress a; return UseSocks5 || (Port == DefaultPort && Host != "127.0.0.1" && IPAddress.TryParse(Host, out a) && a.AddressFamily == AddressFamily.InterNetwork); }
        }
        public bool IsOnline { get { return Connected || (Missed >= 0 && Missed < 3); } }
        public bool IsOffline { get { return !Connected && !Connecting && CanBeFound && Missed >= 3; } }
        public void Miss() { Missed = Missed < 0 ? 3 : Math.Min(Missed + 1, 3); }

        public IntPtr HeaderHwnd;
        public IntPtr VideoHwnd;
        public IntPtr PlaceholderHwnd;
        public IntPtr PopoutHwnd;
        public IntPtr PopoutTopBarHwnd;
        public IntPtr PopoutXferBarHwnd;
        public int HeaderCtrlId;

        // Per-tile independent Big-Screen Popout state
        public volatile bool IsPoppedOut = false;
        public volatile bool PopoutFocused = false;
        public volatile bool PopoutMinimized = false;
        public bool PopoutFullscreen = false;
        public WINDOWPLACEMENT PopoutSavedPlacement;
        public FsFloatingBar PopoutFsBar = null;
        public TopBarButton[] PopoutBtns = new TopBarButton[0];
        public int PopoutHoverBtn = -1;
        public bool PopoutTracking = false;
        public TopBarButton[] XferBtns = new TopBarButton[0];
        public int XferHoverBtn = -1;
        public bool XferTracking = false;

        // v5.0.2 Transfer banner & Clipboard sync state (UI thread)
        public readonly object XferUiLock = new object();
        public FileTransferStatus ActiveTransfer = null;
        public byte ActiveTransferLane = 0;
        public double TransferHideAt = 0;
        public uint LastClipSeq = 0;
        public string LastClipText = "";
        public double LastClipTime = 0;
        public bool ClipLost = false;

        public volatile bool Alive = false;
        public volatile bool Connecting = false;
        public volatile bool Reconnecting = false;
        public volatile bool Connected = false;
        public volatile bool IsEncrypted = false;
        public volatile bool NeedResize = false;
        public volatile bool NeedGpuReset = false;
        public volatile bool IsZoomed = false;
        public volatile bool IsPaused = false;
        public volatile bool UsedSavedPin = false;
        public volatile bool HostSharp = false;
        public volatile bool HostInputBlocked = false;
        public volatile bool RemotePrivacySupported = false;
        public volatile bool RemotePrivacyActive = false;
        public volatile int LatestTargetKbps = 0;
        private volatile bool _leftBtnDown = false, _rightBtnDown = false, _midBtnDown = false;
        private ushort _lastBtnNx = 0, _lastBtnNy = 0;
        public volatile int PreferredQuality = 0; // 0=Auto, 1=1920, 2=1600, 3=1280, 5=2560, 6=Native
        public volatile int QualityMode = 4;      // 4=Grid sub-stream, 0..6=Main stream
        public volatile int ActiveTier = 4;
        public volatile int CurDisplayIdx = 0;
        public volatile int DisplayCount = 1;
        public string[] DisplayNames = new string[] { "屏幕 1" };

        public int StreamW = 480, StreamH = 312;
        public int SurfW = 480, SurfH = 312;
        public int ClientW = 480, ClientH = 312;
        public RECT VideoRect = new RECT { Left = 0, Top = 0, Right = 480, Bottom = 312 };
        public long FrameCount = 0;
        public int LastFps = 0;
        public double LastRttMs = 0;
        public bool DxvaActive = false;
        public string StatusText = "在线待连（双击输入密码连接）";

        // v5.0.2 Encryption, FileExchange, Audio & Reconnect state
        private sealed class OutItem { public byte Type; public byte[] Payload; public bool Uncounted; }
        private long _sessionGen = 0;
        private TcpClient _tcp;
        private PacketChannel _channel;
        private readonly object _sendQLock = new object();
        private readonly Queue<OutItem> _sendQ = new Queue<OutItem>();
        private OutItem _sendTail = null;
        private int _countedPending = 0;
        private readonly object _rectLock = new object();
        private uint _decodedSeq = 0;
        private long _samplePts = 0;
        private long _lastMoveTick = 0;
        private long _lastResizeKeyTick = 0;
        private double _heard = 0;
        private Thread _thread;
        private Thread _sendThread;

        public FileExchange Copies = null;
        public FileExchange Drops = null;
        private WinRemoteAudioPlayer _audioPlayer = null;
        private byte _audioMode = 0;
        private int _pasteSeq = 0;
        private volatile int _waitingPaste = 0;

        // Per-tile D3D11 SwapChain & Media Foundation DXVA Decoder
        private IntPtr _pSwapChain, _pVpEnum, _pVp, _pBackBuf, _pOutView;
        private IDXGISwapChain _swapChain;
        private IMFTransform _h264Dec;

        public bool IsActiveGen(long gen)
        {
            return Alive && Interlocked.Read(ref _sessionGen) == gen;
        }

        // resuming: goes on with a connection from before an update, and is as patient as when one breaks.
        public void ConnectWithPin(string pin, bool usedSavedPin, bool resuming = false)
        {
            if (!ConfirmRoute(this)) return;
            Stop(300);
            long gen = Interlocked.Increment(ref _sessionGen);
            Pin = pin ?? "";
            UsedSavedPin = usedSavedPin;
            Alive = true;
            Connecting = true;
            Reconnecting = resuming;
            Connected = false;
            IsEncrypted = false;
            HostSharp = false;
            ForgetHost();
            HostInputBlocked = false;
            RemotePrivacySupported = false;
            RemotePrivacyActive = false;
            NeedGpuReset = false;
            lock (_sendQLock) { _sendQ.Clear(); _sendTail = null; _countedPending = 0; }
            StatusText = resuming ? "更新完成，正在自动重连..." : usedSavedPin ? "正在使用记住的密码连接..." : "正在验证密码并连接...";
            NotifyWallChanged();
            _thread = new Thread(() => SessionLoop(gen, resuming)) { IsBackground = true, Name = "Tile-" + Key };
            _thread.Start();
        }

        public void ConnectWithPin(string pin) { ConnectWithPin(pin, false); }

        public void Stop(int waitMs)
        {
            Interlocked.Increment(ref _sessionGen);
            Alive = false;
            Connecting = false;
            Reconnecting = false;
            Connected = false;
            IsEncrypted = false;
            RemotePrivacySupported = false;
            RemotePrivacyActive = false;
            StopAudioPlayer();
            lock (_sendQLock) { _sendQ.Clear(); _sendTail = null; _countedPending = 0; Monitor.PulseAll(_sendQLock); }
            try { if (_tcp != null) { try { _tcp.Client.Shutdown(SocketShutdown.Both); } catch { } _tcp.Close(); } } catch { }
            if (waitMs > 0)
            {
                if (_thread != null && _thread.IsAlive && Thread.CurrentThread != _thread)
                {
                    try { _thread.Join(waitMs); } catch { }
                }
                if (_sendThread != null && _sendThread.IsAlive && Thread.CurrentThread != _sendThread)
                {
                    try { _sendThread.Join(Math.Min(waitMs, 150)); } catch { }
                }
            }
        }

        public void DisconnectToStandby()
        {
            Stop(350);
            LastFps = 0;
            LastRttMs = 0;
            StatusText = "在线待连（双击输入密码连接）";
            ClearTransferUi();
            NotifyWallChanged();
        }

        public void StopAudioPlayer()
        {
            WinRemoteAudioPlayer old;
            lock (_sendQLock) { old = _audioPlayer; _audioPlayer = null; _audioMode = 0; }
            if (old != null) old.Stop();
        }

        public void UpdateAudio()
        {
            byte wanted = (Connected && IsEncrypted && IsPoppedOut) ? GetDesiredSoundMode() : (byte)0;
            WinRemoteAudioPlayer oldToStop = null;
            bool changed = false;
            lock (_sendQLock)
            {
                if (wanted == _audioMode) return;
                _audioMode = wanted;
                changed = true;
                if (wanted == 0) { oldToStop = _audioPlayer; _audioPlayer = null; }
                else if (_audioPlayer == null) { _audioPlayer = new WinRemoteAudioPlayer(WanMode ? 120 : 40); }
            }
            if (oldToStop != null) oldToStop.Stop();
            if (changed && Connected) SendSetConfig(0x0A, wanted);
        }

        public void SendQuality()
        {
            if (!Connected) return;
            if (PreferredQuality == 0)
            {
                if (!HostSharp) SendSetConfig(0x01, 1);
                SendSetConfig(0x01, 0);
            }
            else
            {
                byte tier = (byte)((PreferredQuality > 4 && !HostSharp) ? 1 : PreferredQuality);
                SendSetConfig(0x01, tier);
            }
        }

        public void TogglePrivacyShield()
        {
            if (!Connected) return;
            SendSetConfig(0x0B, (byte)(RemotePrivacyActive ? 0 : 1));
        }

        public bool PasteWhenDelivered()
        {
            FileExchange cpy = Copies;
            if (!Connected || cpy == null || !cpy.IsDelivering) return false;
            if (_waitingPaste != 0) return true;
            int mine = ++_pasteSeq;
            _waitingPaste = mine;
            cpy.WhenDelivered(ok =>
            {
                if (_waitingPaste != mine) return;
                _waitingPaste = 0;
                if (!ok || Copies != cpy || !Connected || !IsPoppedOut) return;
                lock (_pasteLock) { _pendingPasteTile = this; }
                if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_DELAYED_PASTE, IntPtr.Zero, IntPtr.Zero);
            });
            return true;
        }

        public void ForgetPaste() { _waitingPaste = 0; }

        public void ClearTransferUi()
        {
            lock (XferUiLock) { ActiveTransfer = null; ActiveTransferLane = 0; TransferHideAt = 0; }
            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_TRANSFER_UI, IntPtr.Zero, IntPtr.Zero);
        }

        public void ShowTransferStatus(FileTransferStatus st, byte lane)
        {
            if (st == null) return;
            lock (XferUiLock)
            {
                if (st.Kind == FileTransferStateKind.Idle)
                {
                    if (ActiveTransferLane == 0 || ActiveTransferLane == lane)
                    {
                        ActiveTransfer = null;
                        ActiveTransferLane = 0;
                        TransferHideAt = 0;
                    }
                }
                else
                {
                    ActiveTransfer = st;
                    ActiveTransferLane = lane;
                    if (st.Kind == FileTransferStateKind.Finished) TransferHideAt = LanProto.SteadyTime() + 3.0;
                    else if (st.Kind == FileTransferStateKind.Failed) TransferHideAt = LanProto.SteadyTime() + 5.0;
                    else TransferHideAt = 0;
                }
            }
            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_TRANSFER_UI, IntPtr.Zero, IntPtr.Zero);
        }

        public void UpdateVideoRect()
        {
            if (VideoHwnd == IntPtr.Zero) return;
            RECT rc;
            GetClientRect(VideoHwnd, out rc);
            int cw = Math.Max(32, rc.Right - rc.Left);
            int ch = Math.Max(32, rc.Bottom - rc.Top);
            int sw = Math.Max(1, StreamW), sh = Math.Max(1, StreamH);
            double winAspect = (double)cw / ch;
            double vidAspect = (double)sw / sh;
            int vw, vh, vx, vy;
            if (winAspect > vidAspect)
            {
                vh = ch;
                vw = (int)Math.Round(vh * vidAspect);
                vx = (cw - vw) / 2;
                vy = 0;
            }
            else
            {
                vw = cw;
                vh = (int)Math.Round(vw / vidAspect);
                vx = 0;
                vy = (ch - vh) / 2;
            }
            lock (_rectLock)
            {
                ClientW = cw;
                ClientH = ch;
                VideoRect = new RECT { Left = vx, Top = vy, Right = vx + vw, Bottom = vy + vh };
            }
            NeedResize = true;
        }

        public bool MapClientToNormalized(IntPtr lParam, out ushort nx, out ushort ny)
        {
            int mx = (short)(lParam.ToInt64() & 0xFFFF);
            int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
            RECT vr;
            lock (_rectLock) { vr = VideoRect; }
            int vw = Math.Max(1, vr.Right - vr.Left);
            int vh = Math.Max(1, vr.Bottom - vr.Top);
            double rx = (mx - vr.Left) / (double)vw;
            double ry = (my - vr.Top) / (double)vh;
            if (rx < 0) rx = 0; if (rx > 1) rx = 1;
            if (ry < 0) ry = 0; if (ry > 1) ry = 1;
            nx = (ushort)Math.Round(rx * 65535.0);
            ny = (ushort)Math.Round(ry * 65535.0);
            return true;
        }

        // Non-blocking async enqueue: NEVER blocks Win32 UI thread or WH_KEYBOARD_LL hook!
        public void SendPacket(byte type, byte[] payload)
        {
            if (!Alive || !Connected) return;
            lock (_sendQLock)
            {
                if (!Alive || _channel == null) return;
                if ((type == PKT_MOUSE_MOVE || type == PKT_FRAME_ACK) && _sendTail != null && _sendTail.Type == type && !_sendTail.Uncounted)
                {
                    _sendTail.Payload = payload;
                    return;
                }
                if (type == PKT_MOUSE_MOVE && _countedPending >= 8) return;
                if (_countedPending >= 128) return;
                var item = new OutItem { Type = type, Payload = payload, Uncounted = false };
                _sendTail = item;
                _countedPending++;
                _sendQ.Enqueue(item);
                Monitor.Pulse(_sendQLock);
            }
        }

        // File chunks self-pace via BDP window; must not be dropped or starve mouse/key budget.
        private void SendUncounted(byte type, byte[] payload, PacketChannel expectedLink)
        {
            lock (_sendQLock)
            {
                if (!Alive || _channel != expectedLink) return;
                var item = new OutItem { Type = type, Payload = payload, Uncounted = true };
                _sendTail = item;
                _sendQ.Enqueue(item);
                Monitor.Pulse(_sendQLock);
            }
        }

        private void SendLoop(PacketChannel link, long gen)
        {
            while (IsActiveGen(gen) && _running)
            {
                OutItem item = null;
                lock (_sendQLock)
                {
                    while (IsActiveGen(gen) && _running && _channel == link && _sendQ.Count == 0)
                        Monitor.Wait(_sendQLock, 100);
                    if (!IsActiveGen(gen) || !_running || _channel != link) break;
                    if (_sendQ.Count > 0)
                    {
                        item = _sendQ.Dequeue();
                        if (_sendTail == item) _sendTail = null;
                        if (!item.Uncounted) _countedPending = Math.Max(0, _countedPending - 1);
                    }
                }
                if (item == null) continue;
                try
                {
                    if (!link.Send(item.Type, item.Payload))
                    {
                        try { link.Socket.Shutdown(SocketShutdown.Both); } catch { }
                        break;
                    }
                }
                catch
                {
                    try { link.Socket.Shutdown(SocketShutdown.Both); } catch { }
                    break;
                }
            }
        }

        public void SendSetConfig(byte action, byte val)
        {
            if (!Connected) return;
            SendPacket(PKT_SET_CONFIG, new byte[] { action, val, 0, 0 });
        }

        public void SendPing()
        {
            if (!Connected) return;
            byte[] p = new byte[8];
            WriteInt64BE(p, 0, Stopwatch.GetTimestamp());
            SendPacket(PKT_PING, p);
        }

        public void SendMouseMove(IntPtr lParam)
        {
            if (!Connected || !IsZoomed) return;
            long now = Stopwatch.GetTimestamp();
            if ((now - _lastMoveTick) * 1000 / Stopwatch.Frequency >= 6)
            {
                _lastMoveTick = now;
                ushort nx, ny;
                if (MapClientToNormalized(lParam, out nx, out ny))
                {
                    byte[] p = new byte[4];
                    WriteUInt16BE(p, 0, nx);
                    WriteUInt16BE(p, 2, ny);
                    SendPacket(PKT_MOUSE_MOVE, p);
                }
            }
        }

        public void SendMouseBtn(byte btn, bool down, IntPtr lParam)
        {
            if (!Connected || !IsZoomed) return;
            ushort nx, ny;
            if (!MapClientToNormalized(lParam, out nx, out ny)) return;
            _lastBtnNx = nx; _lastBtnNy = ny;
            if (btn == 0) _leftBtnDown = down;
            else if (btn == 1) _rightBtnDown = down;
            else _midBtnDown = down;
            if (down) ForgetPaste();
            byte[] p = new byte[6];
            p[0] = btn; p[1] = (byte)(down ? 1 : 0);
            WriteUInt16BE(p, 2, nx);
            WriteUInt16BE(p, 4, ny);
            SendPacket(PKT_MOUSE_BTN, p);
        }

        public void SendWheel(short dy, short dx)
        {
            if (!Connected || !IsZoomed) return;
            byte[] p = new byte[4];
            WriteInt16BE(p, 0, dy);
            WriteInt16BE(p, 2, dx);
            SendPacket(PKT_MOUSE_WHEEL, p);
        }

        public void SendKey(ushort vk, ushort scan, bool down, bool ext)
        {
            if (!Connected || !IsZoomed) return;
            ushort outVk = vk;
            if (!IsWindowsHost && _ctrlAsCmd && (vk == 0x11 || vk == 0xA2 || vk == 0xA3)) outVk = 0x5B;
            SendKeyRaw(outVk, scan, down, ext);
        }

        public void SendKeyRaw(ushort vk, ushort scan, bool down, bool ext)
        {
            if (!Connected) return;
            byte[] p = new byte[6];
            WriteUInt16BE(p, 0, vk);
            WriteUInt16BE(p, 2, scan);
            p[4] = (byte)(down ? 1 : 0);
            p[5] = (byte)((ext ? 1 : 0) | 2);
            SendPacket(PKT_KEY_EVENT, p);
        }

        // On the window's thread only, so that the latest one is the last to arrive.
        public void SendChain()
        {
            if (Connected && IsEncrypted) SendPacket(LanProto.PKT_CONTROL_CHAIN, WinHostEngine.ChainPayload);
        }

        public void ReleaseModifiers()
        {
            EndPinch();
            WinHeld = false;
            if (!Connected) return;
            SendKeyRaw(0x10, 0, false, false);
            SendKeyRaw(0x11, 0, false, false);
            SendKeyRaw(0x12, 0, false, false);
            SendKeyRaw(0x5B, 0, false, true);
            // Also release any held mouse buttons so focus loss never leaves dragging stuck on remote PC!
            if (_leftBtnDown) { _leftBtnDown = false; SendMouseBtnRaw(0, false, _lastBtnNx, _lastBtnNy); }
            if (_rightBtnDown) { _rightBtnDown = false; SendMouseBtnRaw(1, false, _lastBtnNx, _lastBtnNy); }
            if (_midBtnDown) { _midBtnDown = false; SendMouseBtnRaw(2, false, _lastBtnNx, _lastBtnNy); }
        }

        private void SendMouseBtnRaw(byte btn, bool down, ushort nx, ushort ny)
        {
            byte[] p = new byte[6];
            p[0] = btn; p[1] = (byte)(down ? 1 : 0);
            WriteUInt16BE(p, 2, nx);
            WriteUInt16BE(p, 4, ny);
            SendPacket(PKT_MOUSE_BTN, p);
        }

        private FileExchange MakeExchange(byte pktType, long gen, PacketChannel link)
        {
            return new FileExchange(
                slow: WanMode,
                send: data => SendUncounted(pktType, data, link),
                deliver: (purpose, paths) =>
                {
                    if (!IsActiveGen(gen)) throw new TransferException("连接已断开。");
                    ApplyRemoteFilesOnUiThread(this, purpose, paths);
                    return "已复制到本机，可以粘贴";
                },
                status: st =>
                {
                    if (IsActiveGen(gen)) ShowTransferStatus(st, pktType);
                },
                accepts: purpose => pktType == PKT_FILE && purpose != "drop" && IsPoppedOut && (_focusedPopoutTile == this || _focusedPopoutTile == null)
            );
        }

        private TcpClient OpenSocket()
        {
            TcpClient tcp = new TcpClient();
            WinHostEngine.KeepToItself(tcp.Client);
            tcp.NoDelay = true;
            tcp.ReceiveBufferSize = 1024 * 1024;
            tcp.SendBufferSize = 128 * 1024;
            try { tcp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.KeepAlive, true); } catch { }
            if (UseSocks5)
            {
                ConnectViaSocks5(tcp, "127.0.0.1", 10880, Host, Port);
            }
            else
            {
                var ar = tcp.BeginConnect(Host, Port, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(5000)) { try { tcp.Close(); } catch { } throw new Exception("连接超时"); }
                tcp.EndConnect(ar);
            }
            tcp.Client.ReceiveTimeout = 5000;
            tcp.Client.SendTimeout = 5000;
            return tcp;
        }

        // ReconnectPolicy loop: auto-reconnects smoothly after encrypted v5.0+ connections drop,
        // while keeping single-shot fail-fast behavior for wrong PINs, mutual blocks, or legacy hosts.
        private void SessionLoop(long gen, bool resuming)
        {
            if (!PrepareRoute(gen)) return;
            var policy = new ReconnectPolicy();
            if (resuming) policy.Resume();
            byte[] viewerId = new byte[8];
            using (var rng = new System.Security.Cryptography.RNGCryptoServiceProvider()) rng.GetBytes(viewerId);
            uint attempt = 0;
            while (IsActiveGen(gen) && _running)
            {
                attempt++;
                byte[] mark = new byte[12];
                Buffer.BlockCopy(viewerId, 0, mark, 0, 8);
                mark[8] = (byte)((attempt >> 24) & 0xFF);
                mark[9] = (byte)((attempt >> 16) & 0xFF);
                mark[10] = (byte)((attempt >> 8) & 0xFF);
                mark[11] = (byte)(attempt & 0xFF);

                string endStatus, refusal;
                LinkEnd end = RunConnection(gen, mark, canReconnect => { if (canReconnect) policy.Connected(LanProto.SteadyTime()); }, out endStatus, out refusal);

                double? delay = IsActiveGen(gen) && _running ? policy.Wait(end, LanProto.SteadyTime(), _heard > 0 ? (double?)_heard : null) : null;
                bool again = IsActiveGen(gen) && _running && delay.HasValue;
                lock (_sendQLock)
                {
                    if (Interlocked.Read(ref _sessionGen) != gen) return;
                    Connected = false;
                    Connecting = again;
                    Reconnecting = again;
                    if (!again) Alive = false;
                }
                LastFps = 0;
                if (!again)
                {
                    if (_running && Interlocked.Read(ref _sessionGen) == gen && !string.IsNullOrEmpty(endStatus))
                        StatusText = endStatus;
                    NotifyWallChanged();
                    return;
                }
                StatusText = end == LinkEnd.Restarting
                    ? "对方正在重新启动，稍后自动连接..."
                    : (!string.IsNullOrEmpty(refusal) ? (refusal + "，稍后自动重试...") : "连接中断，正在自动重连...");
                NotifyWallChanged();
                double resumeAt = LanProto.SteadyTime() + delay.Value;
                while (LanProto.SteadyTime() < resumeAt && IsActiveGen(gen) && _running) Thread.Sleep(50);
            }
        }

        private LinkEnd RunConnection(long gen, byte[] mark, Action<bool> onConnected, out string endStatus, out string refusal)
        {
            endStatus = "已断开（双击输入密码重连）";
            refusal = null;
            TcpClient tcp = null;
            PacketChannel link = null;
            FileExchange copies = null, drops = null;
            Thread sendThr = null;
            bool pipelineInited = false;
            try
            {
                if (!Reconnecting) { StatusText = "正在验证密码并连接..."; NotifyWallChanged(); }

                Func<bool> openFresh = () =>
                {
                    try { if (tcp != null) tcp.Close(); } catch { }
                    tcp = OpenSocket();
                    if (!IsActiveGen(gen)) return false;
                    lock (_sendQLock) { _tcp = tcp; }
                    return true;
                };

                if (!openFresh()) { endStatus = UseSocks5 ? "连接失败：通道未就绪（双击重试）" : "连接失败（双击重试）"; return LinkEnd.Lost; }

                // Step 1: Offer X25519 + AES-256-GCM encryption (matches macOS v5.0 SecureLink.swift)
                bool mustEncrypt = LinkMemory.MustEncrypt(Key, Name);
                LinkOfferResult offer = SecureHandshake.OfferEncryption(tcp.Client);
                if (offer.Kind == LinkOfferKind.Unsupported)
                {
                    Thread.Sleep(300);
                    if (!IsActiveGen(gen) || !openFresh()) { endStatus = "连接失败（双击重试）"; return LinkEnd.Lost; }
                    offer = SecureHandshake.OfferEncryption(tcp.Client);
                }

                LinkProofs proofs = null;
                if (offer.Kind == LinkOfferKind.Ready)
                {
                    link = offer.Channel;
                    proofs = offer.Keys.Proofs(Pin ?? "");
                }
                else if (offer.Kind == LinkOfferKind.Refused)
                {
                    return HandleRefused(offer.RefusedReason, false, out endStatus, out refusal);
                }
                else if (offer.Kind == LinkOfferKind.Failed)
                {
                    endStatus = "连接失败：对方没有响应（双击重试）";
                    return LinkEnd.Lost;
                }
                else // Unsupported (legacy v4.0 peer)
                {
                    if (Reconnecting) { endStatus = "连接失败：对方没有响应（双击重试）"; return LinkEnd.Lost; }
                    if (!LinkMemory.MayUsePlain(Key, Name))
                    {
                        lock (_plainAskLock) { _askPlainTile = this; _askPlainUsedEnc = mustEncrypt; }
                        if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_ASK_PLAIN, IntPtr.Zero, IntPtr.Zero);
                        endStatus = "连接失败：对方不支持加密（双击重试）";
                        return LinkEnd.Final;
                    }
                    if (!openFresh()) { endStatus = "连接失败（双击重试）"; return LinkEnd.Lost; }
                    link = new PacketChannel(tcp.Client, null);
                }

                // Step 2: Send PKT_HELLO_REQ (with PIN proof + reconnect metadata when encrypted)
                bool wantMain = IsZoomed || StartZoomed;
                ushort reqW = (ushort)(wantMain ? 1920 : 480);
                ushort reqH = (ushort)(wantMain ? 1080 : 320);
                byte reqFps = 60;
                ushort reqBps = (ushort)(WanMode ? 2600 : 9000);

                byte[] secret;
                if (proofs != null) secret = proofs.Own;
                else
                {
                    byte[] rawPin = Encoding.UTF8.GetBytes(Pin ?? "");
                    int take = Math.Min(64, rawPin.Length);
                    secret = new byte[take];
                    if (take > 0) Buffer.BlockCopy(rawPin, 0, secret, 0, take);
                }

                byte[] chain = WinHostEngine.ChainPayload;
                int extraLen = (proofs != null) ? 13 + chain.Length : 0; // flags(1) + viewerId(8) + attempt(4), ControlChain
                byte[] hello = new byte[1 + secret.Length + 7 + extraLen];
                hello[0] = (byte)secret.Length;
                if (secret.Length > 0) Buffer.BlockCopy(secret, 0, hello, 1, secret.Length);
                int off = 1 + secret.Length;
                WriteUInt16BE(hello, off, reqW);
                WriteUInt16BE(hello, off + 2, reqH);
                hello[off + 4] = reqFps;
                WriteUInt16BE(hello, off + 5, reqBps);
                if (proofs != null)
                {
                    hello[off + 7] = (byte)(Reconnecting ? 1 : 0);
                    Buffer.BlockCopy(mark, 0, hello, off + 8, 12);
                    Buffer.BlockCopy(chain, 0, hello, off + 20, chain.Length);
                }

                if (!link.Send(PKT_HELLO_REQ, hello))
                {
                    endStatus = "连接失败：发送认证请求失败（双击重试）";
                    return LinkEnd.Lost;
                }

                byte ht; byte[] hp;
                if (!link.Read(out ht, out hp))
                {
                    endStatus = "连接失败：对方没有响应（双击重试）";
                    return LinkEnd.Lost;
                }

                bool proven = false;
                if (proofs != null && ht != PKT_HELLO_ERR)
                {
                    if (ht != PKT_HOST_PROOF || !proofs.Accepts(hp))
                    {
                        endStatus = "连接失败：对方无法证明身份，可能有人冒充";
                        return LinkEnd.Final;
                    }
                    if (!link.Read(out ht, out hp))
                    {
                        endStatus = "连接失败：对方没有响应（双击重试）";
                        return LinkEnd.Lost;
                    }
                    proven = true;
                }

                if (ht == PKT_HELLO_ERR)
                {
                    string reason = (hp != null && hp.Length > 0) ? Encoding.UTF8.GetString(hp) : "密码不正确";
                    return HandleRefused(reason, proven || proofs == null, out endStatus, out refusal);
                }
                if (ht != PKT_HELLO_OK || hp == null || hp.Length < 4)
                {
                    endStatus = "连接失败：协议异常（双击重试）";
                    return LinkEnd.Final;
                }

                if (proofs != null) LinkMemory.UsedEncryption(Key, Name);

                tcp.Client.ReceiveTimeout = (proofs == null) ? 15000 : (WanMode ? 10000 : 5000);
                StreamW = ReadUInt16BE(hp, 0);
                StreamH = ReadUInt16BE(hp, 2);
                SurfW = StreamW; SurfH = StreamH;
                if (hp.Length > 8)
                {
                    string rn = Encoding.UTF8.GetString(hp, 8, hp.Length - 8);
                    if (rn.StartsWith("WIN|"))
                    {
                        IsWindowsHost = true;
                        string clean = LanProto.OneLine(rn.Substring(4));
                        if (!string.IsNullOrEmpty(clean)) Name = clean;
                    }
                    else if (rn.StartsWith("MAC|"))
                    {
                        IsWindowsHost = false;
                        string clean = LanProto.OneLine(rn.Substring(4));
                        if (!string.IsNullOrEmpty(clean)) Name = clean;
                    }
                    else if (!string.IsNullOrEmpty(rn) && string.IsNullOrEmpty(Name))
                    {
                        Name = LanProto.OneLine(rn);
                    }
                }
                if (proofs != null) LinkMemory.UsedEncryption("", Name);
                else LinkMemory.AllowPlain(Key, Name);

                if (!IsActiveGen(gen)) return LinkEnd.Final;
                UpdateVideoRect();
                if (!InitTilePipeline()) { endStatus = "硬件渲染初始化失败"; return LinkEnd.Final; }
                pipelineInited = true;

                if (link.IsEncrypted)
                {
                    copies = MakeExchange(PKT_FILE, gen, link);
                    drops = MakeExchange(PKT_DROP, gen, link);
                }

                lock (_sendQLock)
                {
                    if (!IsActiveGen(gen)) return LinkEnd.Final;
                    _channel = link;
                    _sendQ.Clear(); _sendTail = null; _countedPending = 0;
                    Copies = copies;
                    Drops = drops;
                    IsEncrypted = link.IsEncrypted;
                    HostSharp = false;
                    ForgetHost();
                    HostInputBlocked = false;
                    RemotePrivacySupported = false;
                    RemotePrivacyActive = false;
                    _audioMode = 0;
                    _decodedSeq = 0;
                    Connecting = false;
                    Reconnecting = false;
                    Connected = true;
                    JustConnected = true;
                    StatusText = "在线";
                }
                _heard = LanProto.SteadyTime();
                sendThr = new Thread(() => SendLoop(link, gen)) { IsBackground = true, Name = "TileSend-" + Key };
                _sendThread = sendThr;
                sendThr.Start();
                NotifyWallChanged();

                // Opt in to v5.0 video metrics & feedback ACK gating
                SendSetConfig(0x09, 1);

                NotifyChainChanged(); // It may have changed since the greeting.

                if (IsPoppedOut)
                {
                    if (PopoutMinimized) { IsPaused = true; SendSetConfig(0x06, 1); }
                    else if (!wantMain) { SendQuality(); SendSetConfig(0x06, 0); }
                    else if (PreferredQuality >= 1 && PreferredQuality <= 3) { SendQuality(); }
                    else { SendPacket(PKT_REQ_KEYFRAME, null); }
                    UpdateAudio();
                }
                else if (_wallMinimized)
                {
                    IsPaused = true;
                    SendSetConfig(0x06, 1);
                }
                else
                {
                    SendPacket(PKT_REQ_KEYFRAME, null);
                }

                double since = _heard;
                bool useful = false;
                byte[] ack = new byte[4];
                while (IsActiveGen(gen) && _running && Connected)
                {
                    if (NeedGpuReset)
                    {
                        NeedGpuReset = false;
                        ReleaseTilePipeline();
                        if (!InitTilePipeline())
                        {
                            GpuShared.Shutdown();
                            GpuShared.Init();
                            InitTilePipeline();
                        }
                        SendPacket(PKT_REQ_KEYFRAME, null);
                    }
                    if (NeedResize) { NeedResize = false; ResizeTileSwapChain(); }
                    byte pktType; byte[] payload;
                    if (!link.Read(out pktType, out payload)) break;
                    _heard = LanProto.SteadyTime();
                    if (!useful && (pktType == PKT_H264_AU || _heard - since > 10.0))
                    {
                        useful = true;
                        onConnected(link.IsEncrypted);
                    }
                    if (NeedResize) { NeedResize = false; ResizeTileSwapChain(); }

                    if (pktType == PKT_H264_AU)
                    {
                        if (payload.Length > 1)
                        {
                            Interlocked.Increment(ref Incoming);
                            _displayTicks = 0;
                            long began = Stopwatch.GetTimestamp();
                            DecodeAndRender(payload, 1, payload.Length - 1);
                            DecodeTimes.Add(Stopwatch.GetTimestamp() - began - _displayTicks);
                            _decodedSeq++;
                            ack[0] = (byte)(_decodedSeq >> 24);
                            ack[1] = (byte)(_decodedSeq >> 16);
                            ack[2] = (byte)(_decodedSeq >> 8);
                            ack[3] = (byte)(_decodedSeq & 0xFF);
                            SendPacket(PKT_FRAME_ACK, ack);
                        }
                    }
                    else if (pktType == PKT_FILE)
                    {
                        if (copies != null && !copies.Handle(payload)) break;
                    }
                    else if (pktType == PKT_DROP)
                    {
                        if (drops != null && !drops.Handle(payload)) break;
                    }
                    else if (pktType == PKT_AUDIO)
                    {
                        WinRemoteAudioPlayer pl;
                        lock (_sendQLock) { pl = _audioPlayer; }
                        if (pl != null) pl.Play(payload);
                    }
                    else if (pktType == PKT_BYE)
                    {
                        byte reason = payload.Length > 0 ? payload[0] : (byte)1;
                        if (reason == 2) { endStatus = "对方已退出（双击重新连接）"; return LinkEnd.Restarting; }
                        if (reason == 3) { endStatus = "对方停止了屏幕录制，或没有屏幕录制权限（双击重试）"; return LinkEnd.Final; }
                        endStatus = "对方已断开连接（双击重新连接）";
                        return LinkEnd.Final;
                    }
                    else if (pktType == PKT_CONTROL_STATUS)
                    {
                        HostControlStatus hcs;
                        if (HostControlStatus.TryParse(payload, out hcs))
                        {
                            bool learnedSharp = hcs.Sharp && !HostSharp;
                            HostSharp = hcs.Sharp;
                            HostInputBlocked = !hcs.InputAllowed;
                            HostGestures = hcs.Gestures;
                            HostRec709 = hcs.Rec709;
                            if (!hcs.Sharp && PreferredQuality > 4) PreferredQuality = 1;
                            if (learnedSharp && PreferredQuality > 4 && IsPoppedOut && !IsPaused) SendQuality();
                            NotifyWallChanged();
                        }
                    }
                    else if (pktType == PKT_VIDEO_METRICS && payload.Length <= 1024)
                    {
                        string mj = Encoding.UTF8.GetString(payload);
                        Match m = Regex.Match(mj, "\"targetKbps\"\\s*:\\s*(\\d+)");
                        int kb;
                        if (m.Success && int.TryParse(m.Groups[1].Value, out kb)) LatestTargetKbps = kb;
                        Metrics = HostMetrics.Parse(payload, payload.Length);
                        MetricsTime = LanProto.SteadyTime();
                    }
                    else if (pktType == PKT_PRIVACY_STATE)
                    {
                        HostPrivacyState ps;
                        if (HostPrivacyState.TryParse(payload, out ps))
                        {
                            RemotePrivacySupported = ps.Supported;
                            RemotePrivacyActive = ps.Active;
                            NotifyWallChanged();
                        }
                    }
                    else if (pktType == PKT_STREAM_INFO && payload.Length >= 8)
                    {
                        int dIdx = payload[0];
                        int dCnt = Math.Max(1, (int)payload[1]);
                        int nw = ReadUInt16BE(payload, 2);
                        int nh = ReadUInt16BE(payload, 4);
                        int qm = payload[6];
                        int at = payload[7];
                        string nr = payload.Length > 8 ? Encoding.UTF8.GetString(payload, 8, payload.Length - 8) : "屏幕 1";
                        CurDisplayIdx = dIdx;
                        DisplayCount = dCnt;
                        QualityMode = qm;
                        ActiveTier = at;
                        string[] split = nr.Split(new char[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
                        DisplayNames = split.Length > 0 ? split : new string[] { "屏幕 1" };

                        if (nw >= 240 && nh >= 160 && (nw != StreamW || nh != StreamH))
                        {
                            ReconfigureDecoder(nw, nh);
                        }
                        NotifyWallChanged();
                    }
                    else if (pktType == PKT_CLIP_TEXT && IsPoppedOut && (_focusedPopoutTile == this || _focusedPopoutTile == null))
                    {
                        string txt = Encoding.UTF8.GetString(payload);
                        if (txt != _lastRemoteClip)
                        {
                            _pendingClipText = txt;
                            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_SET_CLIP, IntPtr.Zero, IntPtr.Zero);
                        }
                    }
                    else if (pktType == PKT_PONG && payload.Length >= 8)
                    {
                        long sent = ReadInt64BE(payload, 0);
                        LastRttMs = (Stopwatch.GetTimestamp() - sent) * 1000.0 / Stopwatch.Frequency;
                    }
                }
                return LinkEnd.Lost;
            }
            catch (Exception ex)
            {
                if (IsActiveGen(gen) && _running) endStatus = "连接失败: " + ex.Message + "（双击重试）";
                return LinkEnd.Lost;
            }
            finally
            {
                bool lostCopy = copies != null && copies.IsDelivering;
                if (lostCopy || (LastClipTime > 0 && LastClipTime > _heard - 1.0)) ClipLost = true;
                if (copies != null) copies.Close();
                if (drops != null) drops.Close();
                StopAudioPlayer();
                lock (_sendQLock)
                {
                    if (_channel == link) { _channel = null; _sendQ.Clear(); _sendTail = null; _countedPending = 0; }
                    if (Copies == copies) Copies = null;
                    if (Drops == drops) Drops = null;
                    Connected = false;
                    Monitor.PulseAll(_sendQLock);
                }
                try { if (tcp != null) { try { tcp.Client.Shutdown(SocketShutdown.Both); } catch { } tcp.Close(); } } catch { }
                if (sendThr != null && sendThr.IsAlive && Thread.CurrentThread != sendThr)
                {
                    try { sendThr.Join(250); } catch { }
                }
                if (pipelineInited) ReleaseTilePipeline();
                try { if (link != null) link.Dispose(); } catch { }
            }
        }

        private LinkEnd HandleRefused(string said, bool proven, out string endStatus, out string refusal)
        {
            refusal = null;
            said = said ?? "";
            if (said.IndexOf("互控") >= 0 || said.IndexOf("正在控制") >= 0)
            {
                if (proven && said == LanProto.HostTakenReason)
                {
                    endStatus = LanProto.HostTakenReason + "（双击重新连接）";
                    return LinkEnd.Final;
                }
                string reasonShown = said == LanProto.LoopReason ? LanProto.LoopReason : LanProto.OldHostBusyReason;
                if (proven && !Reconnecting)
                {
                    _pendingAlertText = "「" + Name + "」拒绝了本次连接：\n\n" + reasonShown;
                    if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_TILE_ALERT, IntPtr.Zero, IntPtr.Zero);
                }
                endStatus = "已拦截: " + reasonShown;
                return LinkEnd.Final;
            }
            if (said.IndexOf("不正确") >= 0 || said.IndexOf("密码错误") >= 0)
            {
                if (said.IndexOf("次数过多") >= 0)
                {
                    refusal = "密码错误次数过多，请一分钟后再试";
                    endStatus = "连接失败: " + refusal + "（双击重试）";
                    return LinkEnd.Lost;
                }
                if (UsedSavedPin && !Reconnecting)
                {
                    ClearTrustedPin(Key, Name);
                    endStatus = "已记住的密码已失效，请重新输入对方最新密码";
                    _repromptPinTile = this;
                    if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_REPROMPT_PIN, IntPtr.Zero, IntPtr.Zero);
                    return LinkEnd.Final;
                }
                endStatus = "认证失败: 密码不正确（双击重输密码）";
                return LinkEnd.Final;
            }
            string reason = said.IndexOf("次数过多") >= 0
                ? "密码错误次数过多，请一分钟后再试"
                : (proven ? LanProto.OneLine(said, 120) : "对方拒绝了连接");
            refusal = reason;
            endStatus = "连接失败: " + reason + "（双击重试）";
            return LinkEnd.Lost;
        }

        private void NotifyWallChanged()
        {
            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_TILE_CHANGED, IntPtr.Zero, IntPtr.Zero);
        }

        #region Tile DXVA & SwapChain Pipeline
        private bool InitTilePipeline()
        {
            lock (GpuShared.GpuLock)
            {
                ReleaseTilePipelineUnlocked();
                if (GpuShared.pD3dDev == IntPtr.Zero || VideoHwnd == IntPtr.Zero) return false;

                DXGI_SWAP_CHAIN_DESC scd = new DXGI_SWAP_CHAIN_DESC();
                scd.BufferDesc.Width = (uint)Math.Max(32, ClientW);
                scd.BufferDesc.Height = (uint)Math.Max(32, ClientH);
                scd.BufferDesc.Format = 87; // BGRA8
                scd.SampleDesc.Count = 1;
                scd.BufferUsage = 0x20;
                scd.BufferCount = 2;
                scd.OutputWindow = VideoHwnd;
                scd.Windowed = 1;
                scd.SwapEffect = 0;
                if (GpuShared.Factory.CreateSwapChain(GpuShared.pD3dDev, ref scd, out _pSwapChain) < 0 || _pSwapChain == IntPtr.Zero)
                    return false;

                _swapChain = (IDXGISwapChain)Marshal.GetObjectForIUnknown(_pSwapChain);
                if (!RebuildVideoProcessorUnlocked(SurfW, SurfH, ClientW, ClientH)) return false;

                Type t = Type.GetTypeFromCLSID(CLSID_CMSH264DecoderMFT);
                _h264Dec = (IMFTransform)Activator.CreateInstance(t);
                IMFAttributes attrs;
                if (_h264Dec.GetAttributes(out attrs) == 0 && attrs != null)
                {
                    Guid gLL = MF_LOW_LATENCY;
                    attrs.SetUINT32(ref gLL, 1);
                    Marshal.ReleaseComObject(attrs);
                }
                DxvaActive = (GpuShared.pDxgiMgr != IntPtr.Zero && _h264Dec.ProcessMessage(2, GpuShared.pDxgiMgr) >= 0);
                if (!ConfigureDecoderUnlocked(StreamW, StreamH)) return false;
                _h264Dec.ProcessMessage(0x10000000, IntPtr.Zero);
                _h264Dec.ProcessMessage(0x10000003, IntPtr.Zero);
                return true;
            }
        }

        private bool ConfigureDecoderUnlocked(int w, int h)
        {
            IMFMediaType inType;
            if (MFCreateMediaType(out inType) < 0) return false;
            try
            {
                Guid kMaj = MF_MT_MAJOR_TYPE, vVid = MFMediaType_Video;
                Guid kSub = MF_MT_SUBTYPE, vH264 = MFVideoFormat_H264;
                Guid kSz = MF_MT_FRAME_SIZE;
                inType.SetGUID(ref kMaj, ref vVid);
                inType.SetGUID(ref kSub, ref vH264);
                inType.SetUINT64(ref kSz, ((ulong)(uint)w << 32) | (uint)h);
                if (_h264Dec.SetInputType(0, inType, 0) < 0) return false;
            }
            finally { Marshal.ReleaseComObject(inType); }
            return SelectNv12OutputUnlocked();
        }

        private bool SelectNv12OutputUnlocked()
        {
            Guid kSub = MF_MT_SUBTYPE, kSz = MF_MT_FRAME_SIZE;
            for (uint i = 0; i < 16; i++)
            {
                IMFMediaType outType;
                if (_h264Dec.GetOutputAvailableType(0, i, out outType) < 0) break;
                try
                {
                    Guid sub;
                    outType.GetGUID(ref kSub, out sub);
                    if (sub == MFVideoFormat_NV12)
                    {
                        if (_h264Dec.SetOutputType(0, outType, 0) >= 0)
                        {
                            Guid kMatrix = MF_MT_YUV_MATRIX;
                            if (outType.GetUINT32(ref kMatrix, out _matrix) < 0) _matrix = 0;
                            ulong sz;
                            if (outType.GetUINT64(ref kSz, out sz) == 0)
                            {
                                int nw = (int)(sz >> 32);
                                int nh = (int)(sz & 0xFFFFFFFF);
                                if (nw > 0 && nh > 0 && (nw != SurfW || nh != SurfH))
                                {
                                    SurfW = nw; SurfH = nh;
                                    RebuildVideoProcessorUnlocked(SurfW, SurfH, ClientW, ClientH);
                                }
                            }
                            return true;
                        }
                    }
                }
                finally { Marshal.ReleaseComObject(outType); }
            }
            return false;
        }

        private bool RebuildVideoProcessorUnlocked(int inW, int inH, int outW, int outH)
        {
            ReleaseCom(ref _pOutView);
            ReleaseCom(ref _pBackBuf);
            ReleaseCom(ref _pVp);
            ReleaseCom(ref _pVpEnum);
            if (_swapChain == null) return false;

            Guid gTex = IID_ID3D11Texture2D;
            if (_swapChain.GetBuffer(0, ref gTex, out _pBackBuf) < 0) return false;

            var cdesc = new D3D11_VIDEO_PROCESSOR_CONTENT_DESC
            {
                InputFrameFormat = 0,
                InputFrameRateNum = 60, InputFrameRateDen = 1,
                InputWidth = (uint)Math.Max(16, inW), InputHeight = (uint)Math.Max(16, inH),
                OutputFrameRateNum = 60, OutputFrameRateDen = 1,
                OutputWidth = (uint)Math.Max(16, outW), OutputHeight = (uint)Math.Max(16, outH),
                Usage = 0
            };
            if (GpuShared.VidDev.CreateVideoProcessorEnumerator(ref cdesc, out _pVpEnum) < 0) return false;
            if (GpuShared.VidDev.CreateVideoProcessor(_pVpEnum, 0, out _pVp) < 0) return false;
            var outDesc = new D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { ViewDimension = 1, MipSlice = 0 };
            if (GpuShared.VidDev.CreateVideoProcessorOutputView(_pBackBuf, _pVpEnum, ref outDesc, out _pOutView) < 0) return false;
            return true;
        }

        private void ResizeTileSwapChain()
        {
            int cw, ch;
            lock (_rectLock) { cw = ClientW; ch = ClientH; }
            bool resized = false;
            lock (GpuShared.GpuLock)
            {
                if (_swapChain == null) return;
                ReleaseCom(ref _pOutView);
                ReleaseCom(ref _pBackBuf);
                if (_swapChain.ResizeBuffers(0, (uint)Math.Max(32, cw), (uint)Math.Max(32, ch), 87, 0) >= 0)
                {
                    RebuildVideoProcessorUnlocked(SurfW, SurfH, cw, ch);
                    resized = true;
                }
            }
            // Request an immediate fresh frame (throttled 250ms) so static remote desktops NEVER show black after resize/dock/fullscreen!
            if (resized && Connected && !IsPaused)
            {
                long now = Stopwatch.GetTimestamp();
                if ((now - _lastResizeKeyTick) * 1000 / Stopwatch.Frequency >= 250)
                {
                    _lastResizeKeyTick = now;
                    SendPacket(PKT_REQ_KEYFRAME, null);
                }
            }
        }

        private void ReconfigureDecoder(int newW, int newH)
        {
            lock (GpuShared.GpuLock)
            {
                StreamW = newW; StreamH = newH;
                SurfW = newW; SurfH = newH;
                UpdateVideoRect();
                if (_h264Dec != null)
                {
                    _h264Dec.ProcessMessage(0x00000000, IntPtr.Zero); // FLUSH
                    ConfigureDecoderUnlocked(StreamW, StreamH);
                    _h264Dec.ProcessMessage(0x10000000, IntPtr.Zero);
                    _h264Dec.ProcessMessage(0x10000003, IntPtr.Zero);
                }
                if (_swapChain != null)
                    RebuildVideoProcessorUnlocked(SurfW, SurfH, ClientW, ClientH);
            }
        }

        private void DecodeAndRender(byte[] data, int offset, int length)
        {
            if (_h264Dec == null || _swapChain == null) return;
            IMFSample inSample;
            IMFMediaBuffer inBuf;
            if (MFCreateSample(out inSample) < 0) return;
            if (MFCreateMemoryBuffer((uint)length, out inBuf) < 0) { Marshal.ReleaseComObject(inSample); return; }

            IntPtr ptr; uint maxLen, curLen;
            if (inBuf.Lock(out ptr, out maxLen, out curLen) == 0)
            {
                Marshal.Copy(data, offset, ptr, length);
                inBuf.Unlock();
                inBuf.SetCurrentLength((uint)length);
            }
            inSample.AddBuffer(inBuf);
            inSample.SetSampleTime(_samplePts);
            inSample.SetSampleDuration(166667);
            _samplePts += 166667;

            int hrIn = _h264Dec.ProcessInput(0, inSample, 0);
            if (hrIn == unchecked((int)0xC00D36B5))
            {
                DrainOutputs();
                hrIn = _h264Dec.ProcessInput(0, inSample, 0);
            }
            Marshal.ReleaseComObject(inBuf);
            Marshal.ReleaseComObject(inSample);
            if (hrIn < 0) return;

            DrainOutputs();
        }

        private void DrainOutputs()
        {
            MFT_OUTPUT_DATA_BUFFER outBuf = new MFT_OUTPUT_DATA_BUFFER();
            while (true)
            {
                outBuf.dwStreamID = 0; outBuf.pSample = IntPtr.Zero; outBuf.dwStatus = 0; outBuf.pEvents = IntPtr.Zero;
                uint status;
                int hrOut = _h264Dec.ProcessOutput(0, 1, ref outBuf, out status);
                if (hrOut == unchecked((int)0xC00D6D61))
                {
                    if (outBuf.pEvents != IntPtr.Zero) Marshal.Release(outBuf.pEvents);
                    lock (GpuShared.GpuLock) { SelectNv12OutputUnlocked(); }
                    continue;
                }
                if (hrOut == unchecked((int)0xC00D6D72) || hrOut < 0)
                {
                    if (outBuf.pEvents != IntPtr.Zero) Marshal.Release(outBuf.pEvents);
                    break;
                }
                if (outBuf.pSample != IntPtr.Zero)
                {
                    long began = Stopwatch.GetTimestamp();
                    RenderSample(outBuf.pSample);
                    long spent = Stopwatch.GetTimestamp() - began;
                    _displayTicks += spent;
                    DisplayTimes.Add(spent);
                    Marshal.Release(outBuf.pSample);
                    Interlocked.Increment(ref FrameCount);
                }
                if (outBuf.pEvents != IntPtr.Zero) Marshal.Release(outBuf.pEvents);
            }
        }

        private void RenderSample(IntPtr pSample)
        {
            IMFSample sample = null;
            IMFDXGIBuffer dxgiBuf = null;
            IntPtr pBuf = IntPtr.Zero, pDxgiBuf = IntPtr.Zero, pTex = IntPtr.Zero, pInView = IntPtr.Zero;
            try
            {
                sample = (IMFSample)Marshal.GetObjectForIUnknown(pSample);
                if (sample.GetBufferByIndex(0, out pBuf) < 0 || pBuf == IntPtr.Zero) return;
                Guid gDxgi = IID_IMFDXGIBuffer;
                if (Marshal.QueryInterface(pBuf, ref gDxgi, out pDxgiBuf) == 0 && pDxgiBuf != IntPtr.Zero)
                {
                    dxgiBuf = (IMFDXGIBuffer)Marshal.GetObjectForIUnknown(pDxgiBuf);
                    Guid gTex = IID_ID3D11Texture2D;
                    uint subIdx = 0;
                    if (dxgiBuf.GetResource(ref gTex, out pTex) == 0 && pTex != IntPtr.Zero)
                    {
                        dxgiBuf.GetSubresourceIndex(out subIdx);
                        var inDesc = new D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { FourCC = 0, ViewDimension = 1, MipSlice = 0, ArraySlice = subIdx };
                        lock (GpuShared.GpuLock)
                        {
                            if (_pVp == IntPtr.Zero || _pOutView == IntPtr.Zero || _swapChain == null) return;
                            if (GpuShared.VidDev.CreateVideoProcessorInputView(pTex, _pVpEnum, ref inDesc, out pInView) == 0 && pInView != IntPtr.Zero)
                            {
                                RECT srcR = new RECT { Left = 0, Top = 0, Right = Math.Min(StreamW, SurfW), Bottom = Math.Min(StreamH, SurfH) };
                                RECT dstR;
                                int cw, ch;
                                lock (_rectLock) { dstR = VideoRect; cw = ClientW; ch = ClientH; }
                                RECT outR = new RECT { Left = 0, Top = 0, Right = cw, Bottom = ch };
                                GpuShared.VidCtx.VideoProcessorSetStreamSourceRect(_pVp, 0, true, ref srcR);
                                GpuShared.VidCtx.VideoProcessorSetStreamDestRect(_pVp, 0, true, ref dstR);
                                GpuShared.VidCtx.VideoProcessorSetOutputTargetRect(_pVp, true, ref outR);
                                GpuShared.VidCtx.VideoProcessorSetStreamAutoProcessingMode(_pVp, 0, false);
                                SetColors();

                                var st = new D3D11_VIDEO_PROCESSOR_STREAM { Enable = 1, OutputIndex = 0, InputFrameOrField = 0, pInputSurface = pInView };
                                int hrBlt = GpuShared.VidCtx.VideoProcessorBlt(_pVp, _pOutView, 0, 1, ref st);
                                if (hrBlt == 0)
                                {
                                    int hrPres = _swapChain.Present(0, 0);
                                    if (hrPres == unchecked((int)0x887A0005) || hrPres == unchecked((int)0x887A0007))
                                        NeedGpuReset = true;
                                }
                                else if (hrBlt == unchecked((int)0x887A0005) || hrBlt == unchecked((int)0x887A0007))
                                {
                                    NeedGpuReset = true;
                                }
                            }
                        }
                    }
                }
            }
            finally
            {
                ReleaseCom(ref pInView);
                ReleaseCom(ref pTex);
                if (dxgiBuf != null) { try { Marshal.ReleaseComObject(dxgiBuf); } catch { } }
                ReleaseCom(ref pDxgiBuf);
                ReleaseCom(ref pBuf);
                if (sample != null) { try { Marshal.ReleaseComObject(sample); } catch { } }
            }
        }

        private void ReleaseTilePipeline()
        {
            lock (GpuShared.GpuLock) { ReleaseTilePipelineUnlocked(); }
        }

        private void ReleaseTilePipelineUnlocked()
        {
            if (_h264Dec != null) { try { Marshal.ReleaseComObject(_h264Dec); } catch { } _h264Dec = null; }
            ReleaseCom(ref _pOutView);
            ReleaseCom(ref _pBackBuf);
            ReleaseCom(ref _pVp);
            ReleaseCom(ref _pVpEnum);
            if (_swapChain != null) { try { Marshal.ReleaseComObject(_swapChain); } catch { } _swapChain = null; }
            ReleaseCom(ref _pSwapChain);
        }
        #endregion
    }
    #endregion

    #region Main Surveillance Wall Window, Cyber-Tech Top Bar, Grid Layout & Zoom Control
    private static uint Rgb(int r, int g, int b) { return (uint)((r & 0xFF) | ((g & 0xFF) << 8) | ((b & 0xFF) << 16)); }

    private static void EnableDarkTitleBar(IntPtr hWnd)
    {
        if (hWnd == IntPtr.Zero) return;
        try { SetPreferredAppMode(2); FlushMenuThemes(); } catch { } // Native Win10/11 dark titlebars & dark popup menus!
        try
        {
            int dark = 1;
            DwmSetWindowAttribute(hWnd, 20, ref dark, 4); // DWMWA_USE_IMMERSIVE_DARK_MODE (Win10 2004+ / Win11)
            DwmSetWindowAttribute(hWnd, 19, ref dark, 4); // Win10 1809-1909 fallback
            uint borderCol = Rgb(30, 42, 63);
            int bc = unchecked((int)borderCol);
            DwmSetWindowAttribute(hWnd, 34, ref bc, 4);   // DWMWA_BORDER_COLOR (Win11)
            SetWindowPos(hWnd, IntPtr.Zero, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0004 | 0x0020); // SWP_FRAMECHANGED
        }
        catch { }
    }

    private static void FillRoundPill(IntPtr hdc, int l, int t, int r, int b, int radius, uint fillCol, uint borderCol, int borderW)
    {
        IntPtr br = CreateSolidBrush(fillCol);
        IntPtr pen = borderW > 0 ? CreatePen(0, borderW, borderCol) : GetStockObject(8); // NULL_PEN = 8
        IntPtr oldBr = SelectObject(hdc, br);
        IntPtr oldPen = SelectObject(hdc, pen);
        try { RoundRect(hdc, l, t, r, b, radius, radius); }
        finally
        {
            SelectObject(hdc, oldBr);
            SelectObject(hdc, oldPen);
            DeleteObject(br);
            if (borderW > 0) DeleteObject(pen);
        }
    }

    private static void DrawDot(IntPtr hdc, int cx, int cy, int rad, uint col)
    {
        IntPtr br = CreateSolidBrush(col);
        IntPtr pen = GetStockObject(8);
        IntPtr oldBr = SelectObject(hdc, br);
        IntPtr oldPen = SelectObject(hdc, pen);
        try { Ellipse(hdc, cx - rad, cy - rad, cx + rad + 1, cy + rad + 1); }
        finally { SelectObject(hdc, oldBr); SelectObject(hdc, oldPen); DeleteObject(br); }
    }

    private static void DrawTechCorners(IntPtr hdc, int l, int t, int r, int b, int arm, uint col, int thick)
    {
        IntPtr pen = CreatePen(0, thick, col);
        IntPtr oldPen = SelectObject(hdc, pen);
        try
        {
            POINT pt;
            MoveToEx(hdc, l, t + arm, out pt); LineTo(hdc, l, t); LineTo(hdc, l + arm, t);
            MoveToEx(hdc, r - arm, t, out pt); LineTo(hdc, r, t); LineTo(hdc, r, t + arm);
            MoveToEx(hdc, l, b - arm, out pt); LineTo(hdc, l, b); LineTo(hdc, l + arm, b);
            MoveToEx(hdc, r - arm, b, out pt); LineTo(hdc, r, b); LineTo(hdc, r, b - arm);
        }
        finally { SelectObject(hdc, oldPen); DeleteObject(pen); }
    }

    private static void DrawMonitorGlyph(IntPtr hdc, int cx, int cy, bool active, bool selected)
    {
        uint frameCol = selected ? Rgb(0, 210, 255) : (active ? Rgb(16, 185, 129) : Rgb(71, 93, 125));
        uint screenFill = selected ? Rgb(14, 34, 52) : Rgb(17, 24, 38);
        FillRoundPill(hdc, cx - 28, cy - 20, cx + 28, cy + 14, 8, screenFill, frameCol, 2);
        IntPtr pen = CreatePen(0, 1, Rgb(30, 50, 74));
        IntPtr oldPen = SelectObject(hdc, pen);
        try
        {
            POINT pt;
            MoveToEx(hdc, cx - 20, cy - 8, out pt); LineTo(hdc, cx + 20, cy - 8);
            MoveToEx(hdc, cx - 14, cy + 2, out pt); LineTo(hdc, cx + 14, cy + 2);
        }
        finally { SelectObject(hdc, oldPen); DeleteObject(pen); }
        DrawDot(hdc, cx, cy - 3, 4, selected ? Rgb(0, 210, 255) : (active ? Rgb(16, 185, 129) : Rgb(90, 115, 150)));
        IntPtr sp = CreatePen(0, 2, frameCol);
        IntPtr osp = SelectObject(hdc, sp);
        try
        {
            POINT pt;
            MoveToEx(hdc, cx, cy + 14, out pt); LineTo(hdc, cx, cy + 21);
            MoveToEx(hdc, cx - 12, cy + 22, out pt); LineTo(hdc, cx + 13, cy + 22);
        }
        finally { SelectObject(hdc, osp); DeleteObject(sp); }
    }

    private static int MeasureTextWidth(IntPtr hdc, IntPtr font, string txt)
    {
        if (string.IsNullOrEmpty(txt)) return 0;
        IntPtr old = SelectObject(hdc, font);
        SIZE sz;
        GetTextExtentPoint32(hdc, txt, txt.Length, out sz);
        SelectObject(hdc, old);
        return sz.cx;
    }

    private static void ApplyWindowIcons(IntPtr hWnd)
    {
        if (hWnd == IntPtr.Zero) return;
        if (_hIconLarge != IntPtr.Zero) SendMessage(hWnd, WM_SETICON, new IntPtr(1), _hIconLarge);
        if (_hIconSmall != IntPtr.Zero) SendMessage(hWnd, WM_SETICON, IntPtr.Zero, _hIconSmall);
    }

    private static int GetPopoutCount()
    {
        int cnt = 0;
        foreach (MacTileSession t in _tiles) if (t.IsPoppedOut) cnt++;
        return cnt;
    }

    private static void CreateWallWindow()
    {
        RECT wa;
        SystemParametersInfo(0x0030, 0, out wa, 0);
        int w = Math.Min(1380, wa.Right - wa.Left - 30);
        int h = Math.Min(820, wa.Bottom - wa.Top - 30);
        int x = (wa.Left + wa.Right - w) / 2;
        int y = (wa.Top + wa.Bottom - h) / 2;

        _hWallWnd = CreateWindowEx(0, "LanMacWallClass", AppTitle,
            0x02CF0000, // WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN (enable dark titlebar BEFORE first show on Win10!)
            x, y, w, h, IntPtr.Zero, IntPtr.Zero, _hInst, IntPtr.Zero);

        EnableDarkTitleBar(_hWallWnd);
        ApplyWindowIcons(_hWallWnd);
        BuildWallMenu(_hWallWnd);
        AddClipboardFormatListener(_hWallWnd);

        // Modern Cyber-Tech 48px Top Command Bar (replaces retro Win98 gray menu bar!)
        _hTopBar = CreateWindowEx(0, "LanMacTopBarClass", "",
            0x50000000, 0, 0, w, TopBarHeight, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);

        // Pre-create 9 modern custom-drawn dark cyber-tech empty monitoring bays (0 VRAM, 0% idle CPU!)
        for (int i = 0; i < MaxTiles; i++)
        {
            _emptySlots[i] = CreateWindowEx(0, "LanMacEmptyClass", "",
                0x50000000, 0, 0, 100, 100, _hWallWnd, new IntPtr(IDC_EMPTY_BASE + i), _hInst, IntPtr.Zero);
        }

        SetTimer(_hWallWnd, new IntPtr(1), 1000, IntPtr.Zero); // 1Hz stats + ping across connected tiles
        LayoutWall();
        UpdateWallTitle();
        ShowWindow(_hWallWnd, _atLogin ? 7 : 5); // 7: minimized, without taking the keyboard
    }

    private static void BuildWallMenu(IntPtr hWnd)
    {
        _hGridMenu = CreatePopupMenu();
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_GRID_AUTO), "自动宫格布局 (推荐)");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_GRID_2X2), "2×2 监控墙 (4 画面)");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_GRID_3X3), "3×3 监控墙 (9 画面)");
        AppendMenu(_hGridMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_REFRESH_ALL), "立即扫描上线的新设备 (Win/Mac)");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_MESH), "🌐 公网组网设置…");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_ADD_MAC), "+ 手动添加局域网设备 (输入 IP/PIN)...");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_REMOVE_SEL), "移除当前选中设备");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_DOCK_ALL), "⊞ 将所有独立大屏缩回宫格");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_DISCONN_ALL), "⏏ 断开所有远程连接（恢复待连）");
        AppendMenu(_hGridMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_TOGGLE_HOST), "允许其他设备控制本机（需输入本机密码）");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_EDIT_HOST_PIN), "🔑 查看 / 复制 / 修改本机密码...");
        AppendMenu(_hGridMenu, 0x0800, IntPtr.Zero, null);
        AppendGlobalItems(_hGridMenu);
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_CHECK_UPDATE), "🔄 检查自动更新...");
        AppendMenu(_hGridMenu, 0x0000, new IntPtr(IDM_EXIT_ALL), "退出 LanMac");

        _hQualityMenu = CreatePopupMenu();
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_AUTO), "自动切换画质 (推荐)\tCtrl+Alt+0");
        AppendMenu(_hQualityMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_NATIVE), "原生画质 (最高 4K)\tCtrl+Alt+6");
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_2560), "2560 2K 超清\tCtrl+Alt+5");
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_1920), "1920 超清 (1920×1080)\tCtrl+Alt+1");
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_1600), "1600 高清 (平衡流畅)\tCtrl+Alt+2");
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_QUAL_1280), "1280 流畅 (弱网/热点)\tCtrl+Alt+3");
        AppendMenu(_hQualityMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hQualityMenu, 0x0000, new IntPtr(IDM_REFRESH_FRAME), "强制刷新关键帧\tCtrl+Alt+R");

        _hAudioMenu = CreatePopupMenu();
        AppendMenu(_hAudioMenu, 0x0000, new IntPtr(IDM_AUDIO_PLAY), "🔊 播放远端声音\tCtrl+Alt+S");
        AppendMenu(_hAudioMenu, 0x0000, new IntPtr(IDM_AUDIO_MUTE), "🔇 播放时静音对方扬声器\tCtrl+Alt+U");

        _hDisplayMenu = CreatePopupMenu();
        RefreshWallMenu();
    }

    private static byte GetDesiredSoundMode()
    {
        return _playRemoteSound ? (_muteRemoteSpeaker ? (byte)1 : (byte)2) : (byte)0;
    }

    private static void UpdateAllTileAudio()
    {
        foreach (MacTileSession t in _tiles) t.UpdateAudio();
    }

    private static void RefreshTileMenusFor(MacTileSession t)
    {
        if (_hQualityMenu == IntPtr.Zero || _hDisplayMenu == IntPtr.Zero) return;
        int qm = (t != null) ? t.PreferredQuality : 0;
        bool sharp = (t != null && t.HostSharp);
        EnableMenuItem(_hQualityMenu, IDM_QUAL_NATIVE, sharp ? 0x0000u : 0x0003u);
        EnableMenuItem(_hQualityMenu, IDM_QUAL_2560, sharp ? 0x0000u : 0x0003u);
        CheckMenuItem(_hQualityMenu, IDM_QUAL_AUTO, (uint)(qm == 0 ? 0x0008 : 0x0000));
        CheckMenuItem(_hQualityMenu, IDM_QUAL_NATIVE, (uint)(qm == 6 ? 0x0008 : 0x0000));
        CheckMenuItem(_hQualityMenu, IDM_QUAL_2560, (uint)(qm == 5 ? 0x0008 : 0x0000));
        CheckMenuItem(_hQualityMenu, IDM_QUAL_1920, (uint)(qm == 1 ? 0x0008 : 0x0000));
        CheckMenuItem(_hQualityMenu, IDM_QUAL_1600, (uint)(qm == 2 ? 0x0008 : 0x0000));
        CheckMenuItem(_hQualityMenu, IDM_QUAL_1280, (uint)(qm == 3 ? 0x0008 : 0x0000));

        if (_hAudioMenu != IntPtr.Zero)
        {
            bool enc = (t != null && t.IsEncrypted);
            EnableMenuItem(_hAudioMenu, IDM_AUDIO_PLAY, enc ? 0x0000u : 0x0003u);
            EnableMenuItem(_hAudioMenu, IDM_AUDIO_MUTE, (enc && _playRemoteSound) ? 0x0000u : 0x0003u);
            CheckMenuItem(_hAudioMenu, IDM_AUDIO_PLAY, (uint)(_playRemoteSound ? 0x0008 : 0x0000));
            CheckMenuItem(_hAudioMenu, IDM_AUDIO_MUTE, (uint)(_muteRemoteSpeaker ? 0x0008 : 0x0000));
        }

        while (GetMenuItemCount(_hDisplayMenu) > 0) RemoveMenu(_hDisplayMenu, 0, 0x0400);
        string[] names = (t != null && t.DisplayNames != null) ? t.DisplayNames : new string[] { "屏幕 1" };
        int curD = (t != null) ? t.CurDisplayIdx : 0;
        for (int i = 0; i < names.Length && i < 8; i++)
            AppendMenu(_hDisplayMenu, (uint)(i == curD ? 0x0008 : 0x0000), new IntPtr(IDM_DISP_BASE + i), names[i]);
        AppendMenu(_hDisplayMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_DISP_NEXT), "切换下一块物理屏幕\tCtrl+Alt+M");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_DISP_REFRESH), "重新检测外接屏幕");
        AppendMenu(_hDisplayMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_PREV), "← 上一个虚拟桌面\tCtrl+Alt+[");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_NEXT), "→ 下一个虚拟桌面\tCtrl+Alt+]");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_MC), "↑ 调度中心 / 任务视图\tCtrl+Alt+↑");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_EXPOSE), "↓ App Exposé / 显示桌面\tCtrl+Alt+↓");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_DESKTOP), "显示远端桌面");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_SPACE_APPS), "打开远端「应用程序」/ 开始菜单");
        AppendMenu(_hDisplayMenu, 0x0800, IntPtr.Zero, null);
        AppendRemoteItems(_hDisplayMenu, t);
        bool privOn = (t != null && t.RemotePrivacyActive);
        AppendMenu(_hDisplayMenu, (uint)(privOn ? 0x0008 : 0x0000), new IntPtr(IDM_PRIVACY_TOGGLE), "🛡 开启/关闭远端隐私保护屏保\tCtrl+Alt+P");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_ACT_IME), "🌐 切换远端输入法\tCtrl+Alt+Space");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_ACT_CLIP), "📋 立即同步本机剪贴板到远端");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_ACT_TASKMGR), "⚡ 打开远端任务管理器 / 强制退出");
        AppendMenu(_hDisplayMenu, 0x0000, new IntPtr(IDM_ACT_LOCK), "🔒 锁定远端电脑屏幕...");
    }

    private static void RefreshWallMenu()
    {
        if (_hWallWnd == IntPtr.Zero || _hGridMenu == IntPtr.Zero) return;
        CheckMenuItem(_hGridMenu, IDM_GRID_AUTO, (uint)(_gridLayoutMode == 0 ? 0x0008 : 0x0000));
        CheckMenuItem(_hGridMenu, IDM_GRID_2X2, (uint)(_gridLayoutMode == 1 ? 0x0008 : 0x0000));
        CheckMenuItem(_hGridMenu, IDM_GRID_3X3, (uint)(_gridLayoutMode == 2 ? 0x0008 : 0x0000));
        CheckMenuItem(_hGridMenu, IDM_LOGIN, (uint)(LoginItem.IsOn ? 0x0008 : 0x0000));
        CheckMenuItem(_hGridMenu, IDM_TOGGLE_HOST, (uint)(_hostAllowed && WinHostEngine.IsEnabled ? 0x0008 : 0x0000));

        RefreshTileMenusFor(_selectedTile);

        if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
        foreach (MacTileSession pt in _tiles)
        {
            if (pt.IsPoppedOut && pt.PopoutTopBarHwnd != IntPtr.Zero)
                InvalidateRect(pt.PopoutTopBarHwnd, IntPtr.Zero, false);
        }
    }

    private static void RebuildTopBarButtons(IntPtr hdc, int barW)
    {
        List<TopBarButton> list = new List<TopBarButton>();
        bool controlled = WinHostEngine.IsBeingControlled;
        bool hostReady = _hostAllowed && WinHostEngine.IsEnabled;
        bool showPinCopied = (Stopwatch.GetTimestamp() < _pinCopiedUntilTick);
        bool compact = (barW < 880);

        // 1. Rightmost: Local PIN Chip (click to edit/copy, right-click for instant 1-click copy!)
        list.Add(new TopBarButton
        {
            Id = IDM_HOST_PIN_BTN,
            Label = showPinCopied ? "✓ 已复制 PIN" : ("PIN " + WinHostEngine.CurrentPin),
            FillCol = showPinCopied ? Rgb(13, 44, 36) : Rgb(16, 35, 54),
            HoverFillCol = Rgb(22, 48, 74),
            BorderCol = showPinCopied ? Rgb(16, 185, 129) : Rgb(14, 165, 233),
            TextCol = showPinCopied ? Rgb(110, 231, 183) : Rgb(125, 211, 252),
            DotCol = 0, MonoFont = true
        });
        // 2. Host Status Pill
        bool hostEnc = WinHostEngine.IsEncryptedSession;
        list.Add(new TopBarButton
        {
            Id = IDM_HOST_STATUS,
            Label = controlled ? (hostEnc ? "🔒 正在被控 · 断开" : "⚠ 明文被控 · 断开") : (hostReady ? (compact ? "可被控" : "本机可被控") : (compact ? "仅主控" : "仅主控模式")),
            FillCol = controlled ? Rgb(58, 18, 32) : (hostReady ? Rgb(13, 44, 36) : Rgb(24, 32, 44)),
            HoverFillCol = controlled ? Rgb(84, 24, 44) : (hostReady ? Rgb(18, 62, 50) : Rgb(34, 45, 62)),
            BorderCol = controlled ? Rgb(244, 63, 94) : (hostReady ? Rgb(16, 185, 129) : Rgb(71, 85, 105)),
            TextCol = controlled ? Rgb(253, 164, 175) : (hostReady ? Rgb(110, 231, 183) : Rgb(148, 163, 184)),
            DotCol = controlled ? Rgb(244, 63, 94) : (hostReady ? Rgb(16, 185, 129) : Rgb(100, 116, 139)),
            MonoFont = false
        });
        // 2b. Version & In-App Auto-Update Pill
        string updStatus = _updateStatusLabel;
        WinRelease availRel = _availableRelease;
        bool isBusyUpd = !string.IsNullOrEmpty(updStatus);
        bool hasUpd = (availRel != null);
        string verLabel = isBusyUpd ? updStatus : (hasUpd ? ("⬆ v" + availRel.Version) : ("v" + LanProto.AppVersion));
        list.Add(new TopBarButton
        {
            Id = IDM_CHECK_UPDATE,
            Label = verLabel,
            FillCol = isBusyUpd ? Rgb(14, 42, 62) : (hasUpd ? Rgb(48, 34, 12) : Rgb(18, 25, 38)),
            HoverFillCol = isBusyUpd ? Rgb(18, 54, 78) : (hasUpd ? Rgb(68, 46, 16) : Rgb(28, 38, 56)),
            BorderCol = isBusyUpd ? Rgb(56, 189, 248) : (hasUpd ? Rgb(245, 158, 11) : Rgb(42, 58, 82)),
            TextCol = isBusyUpd ? Rgb(125, 211, 252) : (hasUpd ? Rgb(253, 211, 77) : Rgb(148, 163, 184)),
            DotCol = 0, MonoFont = !isBusyUpd
        });
        // 3. Fullscreen (always keep accessible; compact icon on narrow windows)
        list.Add(new TopBarButton
        {
            Id = IDM_FULLSCREEN,
            Label = compact ? "⛶" : "⛶ 全屏",
            FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
            BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
        });
        // 4-5. Secondary dropdowns (auto-hide smoothly on very narrow half-screen windows to prevent brand overlap!)
        if (!compact)
        {
            list.Add(new TopBarButton
            {
                Id = IDM_TB_DISP_MENU,
                Label = "多屏/操作 ▾",
                FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
                BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
            });
            MacTileSession actT = _selectedTile;
            string qLbl = (actT != null && actT.PreferredQuality == 6) ? "原生 ▾"
                : ((actT != null && actT.PreferredQuality == 5) ? "2560 ▾"
                : ((actT != null && actT.PreferredQuality == 1) ? "1920 ▾"
                : ((actT != null && actT.PreferredQuality == 2) ? "1600 ▾"
                : ((actT != null && actT.PreferredQuality == 3) ? "1280 ▾" : "画质 ▾"))));
            list.Add(new TopBarButton
            {
                Id = IDM_TB_QUAL_MENU,
                Label = qLbl,
                FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
                BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
            });
        }
        // 6. Grid Layout & Device Menu dropdown
        string gLbl = _gridLayoutMode == 1 ? "2×2 ▾" : (_gridLayoutMode == 2 ? "3×3 ▾" : (compact ? "菜单 ▾" : "布局/设备 ▾"));
        list.Add(new TopBarButton
        {
            Id = IDM_TB_GRID_MENU,
            Label = gLbl,
            FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
            BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
        });
        // 7. Primary Action Pill (Electric Cyan!)
        string priLbl = (_selectedTile != null && _selectedTile.IsPoppedOut) ? "📺 置顶大屏"
            : ((_selectedTile != null && _selectedTile.Connected) ? "▶ 打开大屏" : "⚡ 连接设备");
        list.Add(new TopBarButton
        {
            Id = IDM_TOGGLE_ZOOM,
            Label = priLbl,
            FillCol = Rgb(0, 128, 176), HoverFillCol = Rgb(0, 165, 220),
            BorderCol = Rgb(0, 216, 255), TextCol = Rgb(255, 255, 255), DotCol = 0, MonoFont = false
        });

        int rightX = barW - 10;
        int btnH = 28;
        int topY = (TopBarHeight - btnH) / 2;
        List<TopBarButton> placed = new List<TopBarButton>(list.Count);
        for (int i = 0; i < list.Count; i++)
        {
            TopBarButton b = list[i];
            int tw = MeasureTextWidth(hdc, b.MonoFont ? _hFontMono : _hFontBold, b.Label);
            int pad = b.DotCol != 0 ? 28 : 18;
            int bw = tw + pad;
            if (rightX - bw < 148 && placed.Count >= 2) continue; // Strict anti-overlap guard with LANMAC PRO brand!
            b.Rect = new RECT { Left = rightX - bw, Top = topY, Right = rightX, Bottom = topY + btnH };
            rightX -= (bw + 6);
            placed.Add(b);
        }
        _topBtns = placed.ToArray();
    }

    private static IntPtr TopBarWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR:
                SetCursor(_hoverTopBtn != -1 ? _hCurHand : _hCurArrow);
                return new IntPtr(1);
            case WM_MOUSEMOVE:
            {
                if (!_topTracking)
                {
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    _topTracking = true;
                }
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                int hit = -1;
                for (int i = 0; i < _topBtns.Length; i++)
                {
                    RECT r = _topBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom) { hit = i; break; }
                }
                if (hit < 0 && IsOnNetPill(mx, my)) hit = -2;
                if (hit != _hoverTopBtn) { _hoverTopBtn = hit; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            }
            case WM_MOUSELEAVE:
                _topTracking = false;
                if (_hoverTopBtn != -1) { _hoverTopBtn = -1; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            case WM_LBUTTONDOWN:
            {
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                for (int i = 0; i < _topBtns.Length; i++)
                {
                    RECT r = _topBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom)
                    {
                        int id = _topBtns[i].Id;
                        if (id == IDM_TB_GRID_MENU || id == IDM_TB_QUAL_MENU || id == IDM_TB_DISP_MENU)
                        {
                            POINT pt = new POINT { X = r.Left, Y = r.Bottom + 4 };
                            ClientToScreen(hWnd, ref pt);
                            if (id != IDM_TB_GRID_MENU) RefreshTileMenusFor(_selectedTile);
                            IntPtr menu = (id == IDM_TB_GRID_MENU) ? _hGridMenu : ((id == IDM_TB_QUAL_MENU) ? _hQualityMenu : _hDisplayMenu);
                            SetForegroundWindow(_hWallWnd);
                            TrackPopupMenu(menu, 0x0002, pt.X, pt.Y, 0, _hWallWnd, IntPtr.Zero);
                        }
                        else
                        {
                            HandleWallMenuCommand(_hWallWnd, id);
                        }
                        return IntPtr.Zero;
                    }
                }
                if (IsOnNetPill(mx, my)) ShowMeshDialog();
                return IntPtr.Zero;
            }
            case WM_RBUTTONDOWN:
            {
                // Right-click PIN chip -> instant 1-click copy local PIN to clipboard!
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                for (int i = 0; i < _topBtns.Length; i++)
                {
                    RECT r = _topBtns[i].Rect;
                    if (_topBtns[i].Id == IDM_HOST_PIN_BTN && mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom)
                    {
                        string pin = WinHostEngine.CurrentPin;
                        if (!string.IsNullOrEmpty(pin))
                        {
                            SetWindowsClipboardText(_hWallWnd, pin);
                            _pinCopiedUntilTick = Stopwatch.GetTimestamp() + Stopwatch.Frequency * 16 / 10;
                            InvalidateRect(hWnd, IntPtr.Zero, false);
                        }
                        return IntPtr.Zero;
                    }
                }
                return IntPtr.Zero;
            }
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        IntPtr bgBr = CreateSolidBrush(Rgb(15, 20, 31));
                        FillRect(memDc, ref cr, bgBr);
                        DeleteObject(bgBr);

                        RECT lineR = new RECT { Left = 0, Top = h - 1, Right = w, Bottom = h };
                        IntPtr lnBr = CreateSolidBrush(Rgb(30, 42, 63));
                        FillRect(memDc, ref lineR, lnBr);
                        DeleteObject(lnBr);

                        RECT glowR = new RECT { Left = 0, Top = 0, Right = 148, Bottom = 2 };
                        IntPtr glBr = CreateSolidBrush(Rgb(0, 210, 255));
                        FillRect(memDc, ref glowR, glBr);
                        DeleteObject(glBr);

                        RebuildTopBarButtons(memDc, w);
                        int maxLeftX = (_topBtns.Length > 0 ? _topBtns[_topBtns.Length - 1].Rect.Left : w) - 12;

                        SetBkMode(memDc, 1);
                        DrawDot(memDc, 22, h / 2, 5, Rgb(0, 210, 255));
                        IntPtr oldF = SelectObject(memDc, _hFontBold);
                        SetTextColor(memDc, Rgb(240, 246, 255));
                        RECT brandR = new RECT { Left = 34, Top = 0, Right = 108, Bottom = h };
                        DrawText(memDc, "LANMAC", -1, ref brandR, 0x0024);

                        FillRoundPill(memDc, 102, 14, 138, 33, 8, Rgb(12, 42, 62), Rgb(0, 195, 240), 1);
                        SelectObject(memDc, _hFontSmall);
                        SetTextColor(memDc, Rgb(56, 224, 255));
                        RECT proR = new RECT { Left = 102, Top = 14, Right = 138, Bottom = 33 };
                        DrawText(memDc, "PRO", -1, ref proR, 0x0025);

                        _netPill = new RECT();
                        if (maxLeftX > 250)
                        {
                            string netTxt;
                            uint nFill, nBorder, nText, nDot;
                            int popCnt = GetPopoutCount();
                            string popSuffix = popCnt > 0 ? string.Format(" · {0}个大屏", popCnt) : "";
                            if (_wanHubMode)
                            {
                                netTxt = (_wanGatewayOnline
                                    ? ("公网加密网 · " + (string.IsNullOrEmpty(_myWanIp) ? "在线" : _myWanIp))
                                    : "公网通道连接中...") + popSuffix;
                                nFill = _wanGatewayOnline ? Rgb(12, 34, 42) : Rgb(44, 30, 12);
                                nBorder = _wanGatewayOnline ? Rgb(20, 120, 140) : Rgb(217, 119, 6);
                                nText = _wanGatewayOnline ? Rgb(125, 211, 252) : Rgb(253, 211, 77);
                                nDot = _wanGatewayOnline ? Rgb(16, 185, 129) : Rgb(245, 158, 11);
                            }
                            else
                            {
                                netTxt = (_mesh == null ? "公网未设置，点此设置 · 局域网 " : "局域网直连 · ") + _myLocalIp + popSuffix;
                                nFill = Rgb(18, 28, 42); nBorder = Rgb(42, 62, 92); nText = Rgb(165, 185, 210); nDot = Rgb(56, 189, 248);
                            }
                            int nw = Math.Min(maxLeftX - 150, MeasureTextWidth(memDc, _hFontSmall, netTxt) + 30);
                            if (nw > 80)
                            {
                                _netPill = new RECT { Left = 148, Top = 12, Right = 148 + nw, Bottom = 36 };
                                FillRoundPill(memDc, 148, 12, 148 + nw, 36, 10, nFill, _hoverTopBtn == -2 ? Rgb(56, 224, 255) : nBorder, 1);
                                DrawDot(memDc, 160, 24, 3, nDot);
                                SelectObject(memDc, _hFontSmall);
                                SetTextColor(memDc, nText);
                                RECT nr = new RECT { Left = 170, Top = 12, Right = 148 + nw - 6, Bottom = 36 };
                                DrawText(memDc, netTxt, -1, ref nr, 0x00008024);
                            }
                        }

                        for (int i = 0; i < _topBtns.Length; i++)
                        {
                            TopBarButton b = _topBtns[i];
                            bool hov = (i == _hoverTopBtn);
                            FillRoundPill(memDc, b.Rect.Left, b.Rect.Top, b.Rect.Right, b.Rect.Bottom, 12,
                                hov ? b.HoverFillCol : b.FillCol, hov ? Rgb(56, 224, 255) : b.BorderCol, 1);
                            int txLeft = b.Rect.Left;
                            if (b.DotCol != 0)
                            {
                                DrawDot(memDc, b.Rect.Left + 13, (b.Rect.Top + b.Rect.Bottom) / 2, 4, b.DotCol);
                                txLeft += 14;
                            }
                            SelectObject(memDc, b.MonoFont ? _hFontMono : _hFontBold);
                            SetTextColor(memDc, b.TextCol);
                            RECT tr = new RECT { Left = txLeft, Top = b.Rect.Top, Right = b.Rect.Right, Bottom = b.Rect.Bottom };
                            DrawText(memDc, b.Label, -1, ref tr, 0x0025);
                        }
                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static IntPtr HeaderWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByHeader.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR: SetCursor(_hCurHand); return new IntPtr(1);
            case WM_MOUSEMOVE:
                if (_hoverHeaderTile != tile)
                {
                    MacTileSession old = _hoverHeaderTile;
                    _hoverHeaderTile = tile;
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    if (old != null && old.HeaderHwnd != IntPtr.Zero) InvalidateRect(old.HeaderHwnd, IntPtr.Zero, false);
                    InvalidateRect(hWnd, IntPtr.Zero, false);
                }
                return IntPtr.Zero;
            case WM_MOUSELEAVE:
                if (_hoverHeaderTile == tile) { _hoverHeaderTile = null; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            case WM_LBUTTONDOWN:
                SelectTile(tile);
                SetFocus(_hWallWnd);
                return IntPtr.Zero;
            case WM_LBUTTONDBLCLK:
                ActivateTile(tile);
                return IntPtr.Zero;
            case WM_RBUTTONDOWN:
                SelectTile(tile);
                ShowTileContextMenu(tile);
                return IntPtr.Zero;
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        bool sel = (tile == _selectedTile);
                        bool hov = (tile == _hoverHeaderTile);
                        IntPtr bg = CreateSolidBrush(sel ? Rgb(14, 34, 54) : (hov ? Rgb(24, 34, 50) : Rgb(19, 26, 38)));
                        FillRect(memDc, ref cr, bg);
                        DeleteObject(bg);

                        uint bCol = sel ? Rgb(0, 210, 255) : (hov ? Rgb(44, 96, 132) : Rgb(30, 42, 63));
                        IntPtr pen = CreatePen(0, sel ? 2 : 1, bCol);
                        IntPtr oldPen = SelectObject(memDc, pen);
                        POINT pt;
                        MoveToEx(memDc, 0, h - 1, out pt); LineTo(memDc, 0, 0); LineTo(memDc, w - 1, 0); LineTo(memDc, w - 1, h);
                        SelectObject(memDc, oldPen); DeleteObject(pen);

                        if (sel)
                        {
                            RECT bar = new RECT { Left = 0, Top = 0, Right = 4, Bottom = h };
                            IntPtr ab = CreateSolidBrush(Rgb(0, 210, 255));
                            FillRect(memDc, ref bar, ab);
                            DeleteObject(ab);
                        }

                        uint dotCol = tile.Connected ? Rgb(16, 185, 129) : (tile.Connecting ? Rgb(0, 210, 255) : Rgb(100, 116, 139));
                        DrawDot(memDc, 14, h / 2, 4, dotCol);

                        SetBkMode(memDc, 1);
                        IntPtr oldF = SelectObject(memDc, _hFontSmall);
                        int curX = 25;

                        string tag = tile.Connected ? (tile.IsWindowsHost ? "WIN" : "MAC") : (tile.WanMode ? "WAN" : "LAN");
                        uint tFill = tile.Connected ? (tile.IsWindowsHost ? Rgb(17, 42, 74) : Rgb(42, 28, 72)) : Rgb(26, 36, 52);
                        uint tTxt = tile.Connected ? (tile.IsWindowsHost ? Rgb(56, 189, 248) : Rgb(196, 181, 253)) : Rgb(148, 163, 184);
                        FillRoundPill(memDc, curX, 6, curX + 36, h - 6, 6, tFill, tTxt, 1);
                        SetTextColor(memDc, tTxt);
                        RECT tagR = new RECT { Left = curX, Top = 6, Right = curX + 36, Bottom = h - 6 };
                        DrawText(memDc, tag, -1, ref tagR, 0x0025);
                        curX += 43;

                        string metricTxt;
                        uint mFill, mTxt, mBorder;
                        if (tile.Connected && tile.IsPoppedOut)
                        {
                            string sec = (tile.IsEncrypted ? "🔒" : "⚠") + (tile.RemotePrivacyActive ? "🛡 " : " ");
                            metricTxt = string.Format("{0}大屏 · {1} FPS", sec, tile.LastFps);
                            mFill = Rgb(12, 42, 62); mBorder = Rgb(0, 210, 255); mTxt = Rgb(125, 224, 255);
                        }
                        else if (tile.Connected)
                        {
                            string sec = (tile.IsEncrypted ? "🔒" : "⚠") + (tile.RemotePrivacyActive ? "🛡 " : " ");
                            metricTxt = string.Format("{0}{1} FPS · {2:F0} ms", sec, tile.LastFps, tile.LastRttMs);
                            mFill = Rgb(12, 40, 34); mBorder = Rgb(16, 185, 129); mTxt = Rgb(110, 231, 183);
                        }
                        else if (tile.Reconnecting)
                        {
                            metricTxt = "自动重连中...";
                            mFill = Rgb(44, 30, 12); mBorder = Rgb(245, 158, 11); mTxt = Rgb(253, 211, 77);
                        }
                        else if (tile.Connecting)
                        {
                            metricTxt = "连接中...";
                            mFill = Rgb(12, 38, 56); mBorder = Rgb(0, 210, 255); mTxt = Rgb(125, 211, 252);
                        }
                        else
                        {
                            bool hasSaved = !string.IsNullOrEmpty(LoadTrustedPin(tile.Key, tile.Name));
                            metricTxt = tile.IsOffline ? ("离线" + (hasSaved ? " · ⚡" : "")) : !string.IsNullOrEmpty(tile.RouteInfo)
                                ? (tile.RouteInfo + (hasSaved ? " · ⚡直连" : ""))
                                : (hasSaved ? "⚡ 已记密码" : "待连接");
                            mFill = hasSaved ? Rgb(14, 36, 54) : Rgb(24, 32, 46);
                            mBorder = hasSaved ? Rgb(14, 165, 233) : Rgb(48, 64, 88);
                            mTxt = hasSaved ? Rgb(125, 211, 252) : Rgb(148, 163, 184);
                        }
                        int mw = Math.Min(w / 2, MeasureTextWidth(memDc, _hFontMono, metricTxt) + 18);
                        int mxLeft = w - mw - 8;
                        if (mxLeft > curX + 40)
                        {
                            FillRoundPill(memDc, mxLeft, 5, w - 8, h - 5, 8, mFill, mBorder, 1);
                            SelectObject(memDc, _hFontMono);
                            SetTextColor(memDc, mTxt);
                            RECT mr = new RECT { Left = mxLeft + 4, Top = 5, Right = w - 12, Bottom = h - 5 };
                            DrawText(memDc, metricTxt, -1, ref mr, 0x00008025);
                        }
                        else mxLeft = w - 8;

                        SelectObject(memDc, _hFontBold);
                        SetTextColor(memDc, sel ? Rgb(255, 255, 255) : Rgb(226, 232, 240));
                        RECT nameR = new RECT { Left = curX, Top = 0, Right = mxLeft - 8, Bottom = h };
                        string titleDisp = string.Equals(tile.Name, tile.Host, StringComparison.OrdinalIgnoreCase)
                            ? tile.Name : (tile.Name + "  (" + tile.Host + ")");
                        DrawText(memDc, titleDisp, -1, ref nameR, 0x00008024);

                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static IntPtr EmptySlotWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        int slotIdx = -1;
        for (int i = 0; i < MaxTiles; i++) if (_emptySlots[i] == hWnd) { slotIdx = i; break; }
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR: SetCursor(_hCurHand); return new IntPtr(1);
            case WM_MOUSEMOVE:
                if (_hoverEmptyIdx != slotIdx)
                {
                    int old = _hoverEmptyIdx;
                    _hoverEmptyIdx = slotIdx;
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    if (old >= 0 && old < MaxTiles) InvalidateRect(_emptySlots[old], IntPtr.Zero, false);
                    InvalidateRect(hWnd, IntPtr.Zero, false);
                }
                return IntPtr.Zero;
            case WM_MOUSELEAVE:
                if (_hoverEmptyIdx == slotIdx) { _hoverEmptyIdx = -1; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            case WM_LBUTTONDBLCLK:
                ShowAddMacDialog();
                return IntPtr.Zero;
            case WM_RBUTTONDOWN:
            {
                POINT pt;
                GetCursorPos(out pt);
                SetForegroundWindow(_hWallWnd);
                TrackPopupMenu(_hGridMenu, 0x0002, pt.X, pt.Y, 0, _hWallWnd, IntPtr.Zero);
                return IntPtr.Zero;
            }
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        bool hov = (slotIdx >= 0 && slotIdx == _hoverEmptyIdx);
                        IntPtr bg = CreateSolidBrush(hov ? Rgb(16, 23, 35) : Rgb(12, 16, 24));
                        FillRect(memDc, ref cr, bg);
                        DeleteObject(bg);

                        // Transparent background mode BEFORE PS_DASH pen so dashes have clean dark gaps (no white artifacts!)
                        SetBkMode(memDc, 1);
                        IntPtr dPen = CreatePen(1, 1, hov ? Rgb(0, 175, 220) : Rgb(30, 44, 66));
                        IntPtr oldP = SelectObject(memDc, dPen);
                        IntPtr oldB = SelectObject(memDc, GetStockObject(5));
                        RoundRect(memDc, 2, 2, w - 2, h - 2, 10, 10);
                        SelectObject(memDc, oldP); SelectObject(memDc, oldB); DeleteObject(dPen);

                        DrawTechCorners(memDc, 8, 8, w - 9, h - 9, 14, hov ? Rgb(0, 210, 255) : Rgb(38, 56, 82), 2);

                        // Subtle cyber bay index label in top-left corner
                        IntPtr oldF = SelectObject(memDc, _hFontMono);
                        SetTextColor(memDc, hov ? Rgb(0, 210, 255) : Rgb(66, 90, 122));
                        RECT bayR = new RECT { Left = 18, Top = 12, Right = 140, Bottom = 30 };
                        DrawText(memDc, "BAY // 0" + (slotIdx + 1), -1, ref bayR, 0x0024);

                        int cx = w / 2, cy = h / 2 - 18;
                        FillRoundPill(memDc, cx - 20, cy - 20, cx + 20, cy + 20, 40,
                            hov ? Rgb(14, 44, 66) : Rgb(18, 25, 38), hov ? Rgb(0, 210, 255) : Rgb(44, 62, 88), 1);
                        IntPtr pPen = CreatePen(0, 2, hov ? Rgb(56, 224, 255) : Rgb(100, 125, 160));
                        IntPtr op2 = SelectObject(memDc, pPen);
                        POINT pt;
                        MoveToEx(memDc, cx - 7, cy, out pt); LineTo(memDc, cx + 8, cy);
                        MoveToEx(memDc, cx, cy - 7, out pt); LineTo(memDc, cx, cy + 8);
                        SelectObject(memDc, op2); DeleteObject(pPen);

                        SelectObject(memDc, _hFontBold);
                        SetTextColor(memDc, hov ? Rgb(226, 240, 255) : Rgb(130, 148, 175));
                        RECT r1 = new RECT { Left = 12, Top = cy + 28, Right = w - 12, Bottom = cy + 50 };
                        DrawText(memDc, "监控位 #" + (slotIdx + 1) + " · 等待设备上线", -1, ref r1, 0x0025);

                        SelectObject(memDc, _hFontSmall);
                        SetTextColor(memDc, hov ? Rgb(125, 211, 252) : Rgb(80, 98, 124));
                        RECT r2 = new RECT { Left = 12, Top = cy + 52, Right = w - 12, Bottom = cy + 72 };
                        DrawText(memDc, "其他 Win / Mac 打开程序自动出现 · 双击手动添加", -1, ref r2, 0x0025);

                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static MacTileSession AddOrGetTile(string ip, string name, string pin, bool wanMode, string routeInfo, bool startZoomed, bool autoConnect)
    {
        foreach (MacTileSession existing in _tiles)
        {
            if (existing.Key == ip)
            {
                if (!string.IsNullOrEmpty(name) && existing.Name == existing.Host) existing.Name = name;
                if (!string.IsNullOrEmpty(routeInfo)) existing.RouteInfo = routeInfo;
                if (autoConnect) { existing.Discovered = false; _removedDevices.Remove(ip); }
                if (autoConnect && !existing.Connected && !existing.Connecting) { existing.WanMode = wanMode; existing.ConnectWithPin(pin); }
                return existing;
            }
        }
        if (autoConnect) { _removedDevices.Remove(ip); MakeRoom(); }
        if (_tiles.Count >= MaxTiles) return null;

        string host = ip;
        int port = DefaultPort;
        int colon = host.LastIndexOf(':');
        if (colon > 0)
        {
            int parsed;
            if (int.TryParse(host.Substring(colon + 1), out parsed)) { port = parsed; host = host.Substring(0, colon); }
        }

        MacTileSession tile = new MacTileSession
        {
            Key = ip,
            Host = host,
            Port = port,
            Pin = pin ?? "",
            Name = string.IsNullOrEmpty(name) ? host : name,
            RouteInfo = routeInfo ?? "",
            WanMode = wanMode,
            UseSocks5 = host.StartsWith("10.126.126.") || host.StartsWith("10.0.0."),
            StartZoomed = startZoomed,
            Discovered = !autoConnect,
            HeaderCtrlId = _nextHeaderCtrlId++,
            StatusText = autoConnect ? "正在连接..." : "在线待连（双击输入密码连接）"
        };

        // Create custom-drawn modern 30px Cyber-Tech tile header bar!
        tile.HeaderHwnd = CreateWindowEx(0, "LanMacHeaderClass", "",
            0x50000000, 0, 0, 200, TileHeaderHeight, _hWallWnd, new IntPtr(tile.HeaderCtrlId), _hInst, IntPtr.Zero);

        // Create child D3D11 video viewport window (with Windows IME disabled!)
        tile.VideoHwnd = CreateWindowEx(0, "LanMacTileClass", "",
            0x50000000, // WS_CHILD | WS_VISIBLE
            0, 0, 200, 160, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);
        ImmAssociateContext(tile.VideoHwnd, IntPtr.Zero);

        // Create lightweight Cyber-Tech placeholder shown in the Wall slot while this device is popped out into a Big Screen!
        tile.PlaceholderHwnd = CreateWindowEx(0, "LanMacPopoutSlotClass", "",
            0x40000000, // WS_CHILD (hidden initially)
            0, 0, 200, 160, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);

        lock (_tilesLock) { _tiles.Add(tile); }
        _tileByHwnd[tile.VideoHwnd] = tile;
        _tileByHeader[tile.HeaderHwnd] = tile;
        _tileByPlaceholder[tile.PlaceholderHwnd] = tile;
        if (_selectedTile == null) _selectedTile = tile;

        LayoutWall();
        if (autoConnect) tile.ConnectWithPin(pin);
        RefreshWallMenu();
        UpdateWallTitle();
        return tile;
    }

    // Hosts before 5.1 cannot tell a viewer that comes back by itself from a new one.
    private static string NoteConnections()
    {
        List<ResumedScreen> screens = new List<ResumedScreen>();
        foreach (MacTileSession t in _tiles)
            if ((t.Connected && t.IsEncrypted) || t.Reconnecting)
                screens.Add(new ResumedScreen { Key = t.Key, Name = t.Name, Pin = t.Pin, Route = t.RouteInfo, Wan = t.WanMode, Relay = t.RelayOnly, Big = t.IsPoppedOut, Quality = t.PreferredQuality });
        return ResumedScreen.Write(screens, LanProto.SteadyTime());
    }
    // Computers that nobody has used must not keep the user from adding one.
    private static void MakeRoom()
    {
        if (_tiles.Count < MaxTiles) return;
        List<MacTileSession> idle = _tiles.FindAll(t => !t.Connected && !t.Connecting);
        RemoveTile(idle.FindLast(t => t.Discovered) ?? idle.FindLast(t => t.IsOffline) ?? idle.FindLast(t => true));
    }
    // Nor may computers that are off hide one that is on.
    private static void MakeRoomForFound()
    {
        if (_tiles.Count >= MaxTiles) RemoveTile(_tiles.FindLast(t => t.IsOffline));
    }
    private static void ShowKnown(KnownDevice d)
    {
        MacTileSession t = AddOrGetTile(d.Key, d.Name, "", d.Wan, d.Relay ? "公网中继" : (d.Wan || KnownDevices.IsMesh(d.Key) ? "公网" : "局域网"), false, false);
        if (t == null) return;
        t.Discovered = false;
        t.HostId = d.Id;
        if (d.Relay && t.UseSocks5 && !t.Connected && !t.Connecting)
        {
            t.RelayOnly = true;
            if (t.PreferredQuality == 0) t.PreferredQuality = 3;
        }
    }
    private static void SaveKnown()
    {
        try { using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegPath)) if (k != null) k.SetValue("KnownDevices", _known.Write()); }
        catch { }
    }
    // Called once a connection works.
    private static void RememberDevice(MacTileSession t)
    {
        t.JustConnected = false;
        t.Discovered = false;
        // Now it is certain who this is, so the PIN is also found when it is reached another way.
        if (!string.IsNullOrEmpty(t.Pin) && (t.PinToRemember == t.Pin || (t.IsEncrypted && LoadTrustedPin(t.Key, t.Name) == t.Pin))) SaveTrustedPin(t.Key, t.Name, t.Pin);
        t.PinToRemember = null;
        _known.Remember(new KnownDevice { Key = t.Key, Id = t.HostId, Name = t.Name, Windows = t.IsWindowsHost, Wan = t.WanMode, Relay = t.RelayOnly });
        SaveKnown();
    }
    private static void ForgetDevice(MacTileSession t)
    {
        _removedDevices.Add(t.Key);
        if (t.HostId != "") _removedDevices.Add(t.HostId);
        _known.Forget(t.Key);
        SaveKnown();
        RemoveTile(t);
    }

    private static bool IsBusy(string key) { return _tiles.Exists(t => t.Key == key && (t.Connected || t.Connecting)); }
    private static void Relocate(List<KeyValuePair<string, KnownDevice>> moves)
    {
        List<string> pins = moves.ConvertAll(m => LoadTrustedPin(m.Key, m.Value.Name));
        List<KeyValuePair<string, KnownDevice>> shown = moves.FindAll(m => _tiles.Exists(t => t.Key == m.Key));
        foreach (KeyValuePair<string, KnownDevice> m in moves) ClearTrustedPin(m.Key, ""); // Another computer may have that address now.
        foreach (KeyValuePair<string, KnownDevice> m in shown) RemoveTile(_tiles.Find(t => t.Key == m.Key));
        for (int i = 0; i < moves.Count; i++) SaveTrustedPin(moves[i].Value.Key, moves[i].Value.Name, pins[i]);
        foreach (KeyValuePair<string, KnownDevice> m in shown)
        {
            RemoveTile(_tiles.Find(t => t.Key == m.Value.Key));
            ShowKnown(m.Value);
        }
    }
    // Before the peers get their tiles.
    private static void FollowMesh(List<DiscoveredPeer> peers)
    {
        string before = _known.Write();
        Relocate(_known.FollowMesh(peers.ConvertAll(p => new LanHost { Ip = p.Ip, Name = p.Name }), IsBusy));
        if (_known.Write() != before) SaveKnown();
        foreach (MacTileSession t in _tiles.ToArray())
        {
            int i = peers.FindIndex(p => p.Ip == t.Key);
            if (i < 0 || !t.UseSocks5 || t.Name == t.Host || IsBusy(t.Key)) continue;
            string there = peers[i].Name, nameless = "设备-" + t.Key; // It has not told its name yet.
            if (there == nameless || t.Name == nameless || KnownDevices.MeshName(there) == KnownDevices.MeshName(t.Name)) continue;
            ClearTrustedPin(t.Key, "");
            RemoveTile(t);
        }
    }

    // STANDBY ONLY, like the computers in the mesh.
    private static void ShowLanHosts()
    {
        List<LanHost> replies;
        lock (_peerLock) { replies = _latestLanHosts; }
        HashSet<string> keys = new HashSet<string>();
        foreach (MacTileSession t in _tiles) keys.Add(t.Key);
        List<LanHost> hosts = LanHost.Others(replies, WinHostEngine.HostId, _myLocalIp, keys);
        string before = _known.Write();
        Relocate(_known.Follow(hosts, IsBusy));
        if (_known.Write() != before) SaveKnown();
        foreach (LanHost h in hosts)
        {
            if (KnownDevices.IsMesh(h.Ip) || _removedDevices.Contains(h.Ip) || (h.Id != "" && _removedDevices.Contains(h.Id)) || _tiles.Exists(t => t.Key == h.Ip)) continue;
            MakeRoomForFound();
            AddOrGetTile(h.Ip, h.Name, "", false, "局域网", false, false);
        }
        foreach (MacTileSession t in _tiles.ToArray())
        {
            if (t.UseSocks5 || !t.CanBeFound) continue;
            LanHost h = replies.Find(o => o.Ip == t.Host);
            if (h == null) t.Miss();
            else
            {
                t.Missed = 0; t.HostId = h.Id;
                if (t.Name == t.Host) t.Name = LanProto.OneLine(h.Name);
            }
            if (t.Discovered && t.IsOffline) RemoveTile(t);
        }
        UpdateTileHeadersAndTitle();
        if (_dialogScans && _hAddDlg != IntPtr.Zero && IsWindow(_hAddDlg))
        {
            _dialogScans = false;
            _dialogHosts = hosts;
            SendMessage(_hAddDlg, WM_APP_LAN_FOUND, IntPtr.Zero, IntPtr.Zero);
        }
    }

    private static void Resume(ResumedScreen s)
    {
        MacTileSession t = AddOrGetTile(s.Key, s.Name, s.Pin, s.Wan, s.Route, s.Big, false);
        if (t == null) return;
        t.Discovered = false;
        t.RelayOnly = s.Relay;
        t.PreferredQuality = s.Quality;
        t.ConnectWithPin(s.Pin, false, true);
        if (s.Big) PopOutTile(t);
    }

    private static void NotifyChainChanged()
    {
        if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_HOST_STATE, IntPtr.Zero, IntPtr.Zero);
    }

    private static void DisconnectAllTiles()
    {
        DockAllPopouts();
        foreach (MacTileSession t in _tiles)
        {
            if (t.Connected || t.Connecting) t.DisconnectToStandby();
        }
        RefreshWallMenu();
        UpdateWallTitle();
    }

    private static void ActivateTile(MacTileSession tile)
    {
        if (tile == null) return;
        SelectTile(tile);
        if (tile.Connected) PopOutTile(tile);
        else if (!tile.Connecting)
        {
            string savedPin = LoadTrustedPin(tile.Key, tile.Name);
            if (!string.IsNullOrEmpty(savedPin)) tile.ConnectWithPin(savedPin, true);
            else ShowConnectPinDialog(tile);
        }
    }

    private static void RemoveTile(MacTileSession tile)
    {
        if (tile == null) return;
        if (tile.IsPoppedOut) DockTileBackToWall(tile);
        tile.Stop(450);
        lock (_tilesLock) { _tiles.Remove(tile); }
        if (tile.VideoHwnd != IntPtr.Zero)
        {
            _tileByHwnd.Remove(tile.VideoHwnd);
            DestroyWindow(tile.VideoHwnd);
        }
        if (tile.HeaderHwnd != IntPtr.Zero)
        {
            _tileByHeader.Remove(tile.HeaderHwnd);
            DestroyWindow(tile.HeaderHwnd);
        }
        if (tile.PlaceholderHwnd != IntPtr.Zero)
        {
            _tileByPlaceholder.Remove(tile.PlaceholderHwnd);
            DestroyWindow(tile.PlaceholderHwnd);
        }
        if (_selectedTile == tile) _selectedTile = _tiles.Count > 0 ? _tiles[0] : null;
        LayoutWall();
        RefreshWallMenu();
        UpdateWallTitle();
    }

    private static void CloseAllTiles()
    {
        DockAllPopouts();
        foreach (MacTileSession t in _tiles) t.Stop(0);
        foreach (MacTileSession t in _tiles) t.Stop(300);
        lock (_tilesLock) { _tiles.Clear(); }
        _tileByHwnd.Clear();
        _tileByHeader.Clear();
        _tileByPlaceholder.Clear();
        _tileByPopout.Clear();
        _tileByPopoutBar.Clear();
        _tileByXferBar.Clear();
        _focusedPopoutTile = null;
        _selectedTile = null;
    }

    private static void SelectTile(MacTileSession tile)
    {
        if (tile == null || _selectedTile == tile) return;
        MacTileSession old = _selectedTile;
        _selectedTile = tile;
        if (old != null)
        {
            if (old.HeaderHwnd != IntPtr.Zero) InvalidateRect(old.HeaderHwnd, IntPtr.Zero, false);
            if (old.IsPoppedOut && old.PlaceholderHwnd != IntPtr.Zero) InvalidateRect(old.PlaceholderHwnd, IntPtr.Zero, false);
            else if (!old.Connected && old.VideoHwnd != IntPtr.Zero) InvalidateRect(old.VideoHwnd, IntPtr.Zero, false);
        }
        if (tile.HeaderHwnd != IntPtr.Zero) InvalidateRect(tile.HeaderHwnd, IntPtr.Zero, false);
        if (tile.IsPoppedOut && tile.PlaceholderHwnd != IntPtr.Zero) InvalidateRect(tile.PlaceholderHwnd, IntPtr.Zero, false);
        else if (!tile.Connected && tile.VideoHwnd != IntPtr.Zero) InvalidateRect(tile.VideoHwnd, IntPtr.Zero, false);
        RefreshWallMenu();
        UpdateWallTitle();
    }

    // Open an independent Big-Screen window for this device (supports MULTIPLE Big Screens simultaneously!)
    private static void PopOutTile(MacTileSession tile)
    {
        if (tile == null) return;
        SelectTile(tile);

        // If already popped out: restore & focus that Big-Screen window!
        if (tile.IsPoppedOut && tile.PopoutHwnd != IntPtr.Zero && IsWindow(tile.PopoutHwnd))
        {
            if (tile.PopoutMinimized) ShowWindow(tile.PopoutHwnd, 9); // SW_RESTORE
            SetForegroundWindow(tile.PopoutHwnd);
            SetFocus(tile.VideoHwnd);
            return;
        }

        RECT wa;
        SystemParametersInfo(0x0030, 0, out wa, 0);
        int workW = Math.Max(640, wa.Right - wa.Left);
        int workH = Math.Max(480, wa.Bottom - wa.Top);
        int pw = Math.Min(1280, workW - 60);
        int ph = Math.Min(760, workH - 60);
        int step = (_popoutCascadeIdx++) % 6;
        int px = wa.Left + Math.Max(20, (workW - pw) / 2 - 70 + step * 36);
        int py = wa.Top + Math.Max(20, (workH - ph) / 2 - 50 + step * 30);
        if (px + pw > wa.Right) px = Math.Max(wa.Left + 16, wa.Right - pw - 16);
        if (py + ph > wa.Bottom) py = Math.Max(wa.Top + 16, wa.Bottom - ph - 16);

        IntPtr hPop = CreateWindowEx(0, "LanMacPopoutClass", "LanMac Pro - " + tile.Name,
            0x02CF0000, // WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN (enable dark titlebar BEFORE first ShowWindow on Win10!)
            px, py, pw, ph, IntPtr.Zero, IntPtr.Zero, _hInst, IntPtr.Zero);
        if (hPop == IntPtr.Zero) return;

        EnableDarkTitleBar(hPop);
        ApplyWindowIcons(hPop);
        DragAcceptFiles(hPop, true);
        ShowWindow(hPop, 5);

        IntPtr hBar = CreateWindowEx(0, "LanMacPopoutBarClass", "",
            0x50000000, 0, 0, pw, PopoutBarHeight, hPop, IntPtr.Zero, _hInst, IntPtr.Zero);
        IntPtr hXfer = CreateWindowEx(0, "LanMacXferBarClass", "",
            0x40000000, 0, PopoutBarHeight, pw, XferBarHeight, hPop, IntPtr.Zero, _hInst, IntPtr.Zero);

        tile.PopoutHwnd = hPop;
        tile.PopoutTopBarHwnd = hBar;
        tile.PopoutXferBarHwnd = hXfer;
        tile.IsPoppedOut = true;
        tile.IsZoomed = true;
        tile.PopoutMinimized = false;
        tile.PopoutFullscreen = false;
        tile.IsPaused = false;
        tile.PopoutHoverBtn = -1;
        tile.PopoutTracking = false;
        tile.XferHoverBtn = -1;
        tile.XferTracking = false;
        _tileByPopout[hPop] = tile;
        if (hBar != IntPtr.Zero) _tileByPopoutBar[hBar] = tile;
        if (hXfer != IntPtr.Zero) _tileByXferBar[hXfer] = tile;

        // Zero-flash live D3D11 SwapChain reparenting into the new Big-Screen window!
        SetParent(tile.VideoHwnd, hPop);
        ShowWindow(tile.VideoHwnd, 5);
        LayoutPopoutWindow(tile);

        // Upgrade ONLY this device from 480px@5fps grid sub-stream -> full main stream (NEVER pauses other Big Screens!)
        if (tile.Connected)
        {
            tile.SendQuality();
            tile.SendSetConfig(0x06, 0);
            tile.UpdateAudio();
            SyncLocalClipboardToTile(tile);
        }

        LayoutWall();
        UpdatePopoutTitle(tile);
        SetForegroundWindow(hPop);
        SetFocus(tile.VideoHwnd);
        RefreshWallMenu();
        UpdateWallTitle();
    }

    // Shrink ONLY this Big-Screen window back into its Grid slot in the Surveillance Wall (NEVER disconnects!)
    private static void DockTileBackToWall(MacTileSession tile)
    {
        if (tile == null || !tile.IsPoppedOut) return;
        DestroyFsBar(ref tile.PopoutFsBar);
        tile.ReleaseModifiers();
        if (_focusedPopoutTile == tile)
        {
            _focusedPopoutTile = null;
            UninstallKeyboardHook();
        }
        ReleaseCapture();

        tile.IsPoppedOut = false;
        tile.IsZoomed = false;
        tile.PopoutFocused = false;
        tile.PopoutMinimized = false;
        tile.PopoutFullscreen = false;
        tile.PopoutHoverBtn = -1;
        tile.PopoutTracking = false;
        tile.XferHoverBtn = -1;
        tile.XferTracking = false;
        tile.UpdateAudio();

        // CRITICAL: Reparent live VideoHwnd back to _hWallWnd BEFORE destroying PopoutHwnd!
        if (tile.VideoHwnd != IntPtr.Zero && IsWindow(tile.VideoHwnd) && _hWallWnd != IntPtr.Zero && IsWindow(_hWallWnd))
        {
            SetParent(tile.VideoHwnd, _hWallWnd);
        }

        IntPtr hBar = tile.PopoutTopBarHwnd;
        IntPtr hXfer = tile.PopoutXferBarHwnd;
        IntPtr hPop = tile.PopoutHwnd;
        tile.PopoutTopBarHwnd = IntPtr.Zero;
        tile.PopoutXferBarHwnd = IntPtr.Zero;
        tile.PopoutHwnd = IntPtr.Zero;
        if (hBar != IntPtr.Zero) { _tileByPopoutBar.Remove(hBar); if (IsWindow(hBar)) DestroyWindow(hBar); }
        if (hXfer != IntPtr.Zero) { _tileByXferBar.Remove(hXfer); if (IsWindow(hXfer)) DestroyWindow(hXfer); }
        if (hPop != IntPtr.Zero) { _tileByPopout.Remove(hPop); if (IsWindow(hPop)) DestroyWindow(hPop); }

        // Downgrade ONLY this tile back to 480px@5fps grid thumbnail (other open Big Screens stay untouched!)
        ApplyAutoPausePolicyForTile(tile);

        LayoutWall();
        RefreshWallMenu();
        UpdateWallTitle();
        if (GetPopoutCount() == 0 && _hWallWnd != IntPtr.Zero && IsWindow(_hWallWnd) && !_wallMinimized)
        {
            SetForegroundWindow(_hWallWnd);
            SetFocus(_hWallWnd);
        }
    }

    private static void DockAllPopouts()
    {
        List<MacTileSession> popped = new List<MacTileSession>();
        foreach (MacTileSession t in _tiles) if (t.IsPoppedOut) popped.Add(t);
        foreach (MacTileSession t in popped) DockTileBackToWall(t);
    }

    private static void LayoutPopoutWindow(MacTileSession tile)
    {
        if (tile == null || !tile.IsPoppedOut || tile.PopoutHwnd == IntPtr.Zero || !IsWindow(tile.PopoutHwnd)) return;
        RECT rc;
        GetClientRect(tile.PopoutHwnd, out rc);
        int cw = Math.Max(64, rc.Right - rc.Left);
        int ch = Math.Max(64, rc.Bottom - rc.Top);
        int topOff = tile.PopoutFullscreen ? 0 : PopoutBarHeight;
        if (tile.PopoutTopBarHwnd != IntPtr.Zero)
        {
            if (tile.PopoutFullscreen) ShowWindow(tile.PopoutTopBarHwnd, 0);
            else
            {
                ShowWindow(tile.PopoutTopBarHwnd, 5);
                MoveWindow(tile.PopoutTopBarHwnd, 0, 0, cw, PopoutBarHeight, true);
                InvalidateRect(tile.PopoutTopBarHwnd, IntPtr.Zero, false);
            }
        }
        bool showXfer = false;
        lock (tile.XferUiLock) { showXfer = (tile.ActiveTransfer != null && tile.ActiveTransfer.Kind != FileTransferStateKind.Idle); }
        if (tile.PopoutXferBarHwnd != IntPtr.Zero)
        {
            if (showXfer && !tile.PopoutFullscreen)
            {
                ShowWindow(tile.PopoutXferBarHwnd, 5);
                MoveWindow(tile.PopoutXferBarHwnd, 0, topOff, cw, XferBarHeight, true);
                InvalidateRect(tile.PopoutXferBarHwnd, IntPtr.Zero, false);
                topOff += XferBarHeight;
            }
            else ShowWindow(tile.PopoutXferBarHwnd, 0);
        }
        if (tile.VideoHwnd != IntPtr.Zero)
        {
            ShowWindow(tile.VideoHwnd, 5);
            MoveWindow(tile.VideoHwnd, 0, topOff, cw, Math.Max(32, ch - topOff), true);
            tile.UpdateVideoRect();
        }
    }

    private static void UpdatePopoutTitle(MacTileSession tile)
    {
        if (tile == null || !tile.IsPoppedOut || tile.PopoutHwnd == IntPtr.Zero) return;
        string osTag = tile.IsWindowsHost ? "[WIN] " : "[MAC] ";
        string secTag = !tile.Connected ? "" : (tile.IsEncrypted ? "🔒" : "⚠明文") + (tile.RemotePrivacyActive ? " 🛡隐私屏 " : " ");
        string dispTag = tile.DisplayCount > 1 ? string.Format(" [屏{0}/{1}]", tile.CurDisplayIdx + 1, tile.DisplayCount) : "";
        string qTag = tile.QualityMode == 0 ? "自动" : (tile.QualityMode == 4 ? "缩略" : "手动");
        string mode = (tile.DxvaActive ? "DXVA硬解" : "软解") + (tile.WanMode ? "|公网" : "");
        string state = tile.Connected
            ? string.Format("{0}×{1} | {2} | {3} fps | {4:F1} ms | {5}", tile.StreamW, tile.StreamH, qTag, tile.LastFps, tile.LastRttMs, mode)
            : tile.StatusText;
        SetWindowText(tile.PopoutHwnd, string.Format("LanMac Pro - {0}{1}{2}{3} ({4} | 点×缩回宫格)",
            secTag, osTag, tile.Name, dispTag, state));
    }

    private sealed class FsFloatingBar
    {
        public IntPtr Hwnd;
        public IntPtr OwnerHwnd;
        public MacTileSession Tile; // null = Main Surveillance Wall
        public RECT MonRect;
        public bool Expanded = true;
        public bool Pinned = false;
        public bool MouseInside = false;
        public bool Tracking = false;
        public int HoverBtn = -1;
        public TopBarButton[] Btns = new TopBarButton[0];
    }

    private static FsFloatingBar CreateFsBar(IntPtr ownerHwnd, MacTileSession tile, RECT monRect)
    {
        FsFloatingBar bar = new FsFloatingBar { OwnerHwnd = ownerHwnd, Tile = tile, MonRect = monRect, Expanded = true, Pinned = false };
        int monW = Math.Max(400, monRect.Right - monRect.Left);
        int bw = Math.Min(monW - 20, tile != null ? 620 : 390);
        int bh = 38;
        int bx = monRect.Left + (monW - bw) / 2;
        int by = monRect.Top;

        bar.Hwnd = CreateWindowEx(
            0x08080088u, // WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TOPMOST
            "LanMacFsBarClass", "",
            0x90000000u, // WS_POPUP | WS_VISIBLE
            bx, by, bw, bh, ownerHwnd, IntPtr.Zero, _hInst, IntPtr.Zero);
        if (bar.Hwnd == IntPtr.Zero) return null;

        SetLayeredWindowAttributes(bar.Hwnd, 0, 238, 2); // LWA_ALPHA = 2
        _fsBarByHwnd[bar.Hwnd] = bar;
        SetTimer(bar.Hwnd, new IntPtr(1), 3500, IntPtr.Zero); // Auto-collapse to top pull-handle after 3.5s
        InvalidateRect(bar.Hwnd, IntPtr.Zero, false);
        return bar;
    }

    private static void DestroyFsBar(ref FsFloatingBar bar)
    {
        if (bar == null) return;
        IntPtr h = bar.Hwnd;
        bar.Hwnd = IntPtr.Zero;
        bar = null;
        if (h != IntPtr.Zero)
        {
            _fsBarByHwnd.Remove(h);
            KillTimer(h, new IntPtr(1));
            if (IsWindow(h)) DestroyWindow(h);
        }
    }

    private static void SetFsBarExpanded(FsFloatingBar bar, bool expand)
    {
        if (bar == null || bar.Hwnd == IntPtr.Zero || !IsWindow(bar.Hwnd)) return;
        bar.Expanded = expand;
        int monW = Math.Max(400, bar.MonRect.Right - bar.MonRect.Left);
        int bw = expand ? Math.Min(monW - 20, bar.Tile != null ? 620 : 390) : 164;
        int bh = expand ? 38 : 7;
        int bx = bar.MonRect.Left + (monW - bw) / 2;
        int by = bar.MonRect.Top;
        SetWindowPos(bar.Hwnd, new IntPtr(-1), bx, by, bw, bh, 0x0010 | 0x0040); // SWP_NOACTIVATE | SWP_SHOWWINDOW
        InvalidateRect(bar.Hwnd, IntPtr.Zero, false);
    }

    private static void UpdateFsBarVisibility(FsFloatingBar bar, bool ownerActive)
    {
        if (bar == null || bar.Hwnd == IntPtr.Zero || !IsWindow(bar.Hwnd)) return;
        if (ownerActive)
        {
            ShowWindow(bar.Hwnd, 4); // SW_SHOWNOACTIVATE
            SetWindowPos(bar.Hwnd, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
        }
        else
        {
            ShowWindow(bar.Hwnd, 0); // SW_HIDE when user switches to another app!
        }
    }

    private static void RebuildFsBarButtons(FsFloatingBar bar, IntPtr hdc, int barW)
    {
        List<TopBarButton> list = new List<TopBarButton>();
        list.Add(new TopBarButton
        {
            Id = IDM_FS_PIN,
            Label = bar.Pinned ? "📌 已固定" : "📌",
            FillCol = bar.Pinned ? Rgb(14, 48, 68) : Rgb(20, 28, 42),
            HoverFillCol = Rgb(28, 52, 76),
            BorderCol = bar.Pinned ? Rgb(0, 210, 255) : Rgb(44, 60, 86),
            TextCol = bar.Pinned ? Rgb(125, 224, 255) : Rgb(180, 198, 220),
            DotCol = 0, MonoFont = false
        });
        list.Add(new TopBarButton
        {
            Id = IDM_POP_FULL,
            Label = bar.Tile != null ? "⤢ 退出全屏 (Ctrl+Alt+F)" : "⤢ 退出全屏 (Esc)",
            FillCol = Rgb(0, 128, 176), HoverFillCol = Rgb(0, 165, 220),
            BorderCol = Rgb(0, 216, 255), TextCol = Rgb(255, 255, 255),
            DotCol = 0, MonoFont = false
        });
        if (bar.Tile != null)
        {
            list.Add(new TopBarButton
            {
                Id = IDM_POP_DOCK,
                Label = "⊞ 缩回宫格",
                FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
                BorderCol = Rgb(44, 62, 88), TextCol = Rgb(220, 232, 245),
                DotCol = 0, MonoFont = false
            });
            if (bar.Tile.IsEncrypted)
            {
                list.Add(new TopBarButton
                {
                    Id = IDM_AUDIO_PLAY,
                    Label = _playRemoteSound ? "🔊" : "🔇",
                    FillCol = _playRemoteSound ? Rgb(13, 44, 36) : Rgb(20, 28, 42),
                    HoverFillCol = _playRemoteSound ? Rgb(18, 62, 50) : Rgb(30, 42, 62),
                    BorderCol = _playRemoteSound ? Rgb(16, 185, 129) : Rgb(44, 62, 88),
                    TextCol = _playRemoteSound ? Rgb(110, 231, 183) : Rgb(180, 198, 220),
                    DotCol = 0, MonoFont = false
                });
            }
            bool fsPriv = bar.Tile.RemotePrivacyActive;
            list.Add(new TopBarButton
            {
                Id = IDM_PRIVACY_TOGGLE,
                Label = "🛡",
                FillCol = fsPriv ? Rgb(44, 22, 68) : Rgb(20, 28, 42),
                HoverFillCol = fsPriv ? Rgb(62, 30, 96) : Rgb(30, 42, 62),
                BorderCol = fsPriv ? Rgb(168, 85, 247) : Rgb(44, 62, 88),
                TextCol = fsPriv ? Rgb(216, 180, 254) : Rgb(180, 198, 220),
                DotCol = 0, MonoFont = false
            });
        }
        int rightX = barW - 10;
        int btnH = 26;
        int topY = 6;
        TopBarButton[] arr = new TopBarButton[list.Count];
        for (int i = 0; i < list.Count; i++)
        {
            TopBarButton b = list[i];
            int tw = MeasureTextWidth(hdc, _hFontBold, b.Label);
            int bw = tw + 16;
            b.Rect = new RECT { Left = rightX - bw, Top = topY, Right = rightX, Bottom = topY + btnH };
            rightX -= (bw + 6);
            arr[i] = b;
        }
        bar.Btns = arr;
    }

    private static IntPtr FsBarWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        FsFloatingBar bar;
        if (!_fsBarByHwnd.TryGetValue(hWnd, out bar)) return DefWindowProc(hWnd, msg, wParam, lParam);
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR:
                SetCursor((!bar.Expanded || bar.HoverBtn >= 0) ? _hCurHand : _hCurArrow);
                return new IntPtr(1);
            case WM_TIMER:
                if (wParam.ToInt32() == 1)
                {
                    KillTimer(hWnd, new IntPtr(1));
                    if (!bar.Pinned && !bar.MouseInside && bar.Expanded)
                        SetFsBarExpanded(bar, false);
                }
                return IntPtr.Zero;
            case WM_MOUSEMOVE:
            {
                bar.MouseInside = true;
                KillTimer(hWnd, new IntPtr(1));
                if (!bar.Tracking)
                {
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    bar.Tracking = true;
                }
                if (!bar.Expanded)
                {
                    SetFsBarExpanded(bar, true);
                    return IntPtr.Zero;
                }
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                int hit = -1;
                for (int i = 0; i < bar.Btns.Length; i++)
                {
                    RECT r = bar.Btns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom) { hit = i; break; }
                }
                if (hit != bar.HoverBtn) { bar.HoverBtn = hit; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            }
            case WM_MOUSELEAVE:
                bar.Tracking = false;
                bar.MouseInside = false;
                if (bar.HoverBtn != -1) { bar.HoverBtn = -1; InvalidateRect(hWnd, IntPtr.Zero, false); }
                if (!bar.Pinned && bar.Expanded) SetTimer(hWnd, new IntPtr(1), 1200, IntPtr.Zero);
                return IntPtr.Zero;
            case WM_LBUTTONDOWN:
            {
                if (!bar.Expanded) { SetFsBarExpanded(bar, true); return IntPtr.Zero; }
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                for (int i = 0; i < bar.Btns.Length; i++)
                {
                    RECT r = bar.Btns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom)
                    {
                        int id = bar.Btns[i].Id;
                        if (id == IDM_FS_PIN)
                        {
                            bar.Pinned = !bar.Pinned;
                            if (bar.Pinned) KillTimer(hWnd, new IntPtr(1));
                            InvalidateRect(hWnd, IntPtr.Zero, false);
                        }
                        else if (id == IDM_POP_FULL)
                        {
                            if (bar.Tile != null) TogglePopoutFullscreen(bar.Tile);
                            else ToggleFullscreen(_hWallWnd);
                        }
                        else if (id == IDM_POP_DOCK && bar.Tile != null)
                        {
                            DockTileBackToWall(bar.Tile);
                        }
                        else if (id == IDM_AUDIO_PLAY && bar.Tile != null)
                        {
                            TogglePlayRemoteSound();
                            InvalidateRect(hWnd, IntPtr.Zero, false);
                        }
                        else if (id == IDM_PRIVACY_TOGGLE && bar.Tile != null)
                        {
                            bar.Tile.TogglePrivacyShield();
                            InvalidateRect(hWnd, IntPtr.Zero, false);
                        }
                        return IntPtr.Zero;
                    }
                }
                return IntPtr.Zero;
            }
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        if (!bar.Expanded)
                        {
                            // Sleek 7px glowing cyan pull-handle at top-center (hover to expand!)
                            FillRoundPill(memDc, 0, -4, w, h, 8, Rgb(14, 34, 52), Rgb(0, 210, 255), 1);
                            RECT glow = new RECT { Left = w / 4, Top = h - 3, Right = w * 3 / 4, Bottom = h - 1 };
                            IntPtr gb = CreateSolidBrush(Rgb(0, 224, 255));
                            FillRect(memDc, ref glow, gb);
                            DeleteObject(gb);
                        }
                        else
                        {
                            FillRoundPill(memDc, 0, -6, w, h, 14, Rgb(13, 19, 31), Rgb(0, 195, 240), 1);
                            RebuildFsBarButtons(bar, memDc, w);
                            int maxLeft = (bar.Btns.Length > 0 ? bar.Btns[bar.Btns.Length - 1].Rect.Left : w) - 10;

                            SetBkMode(memDc, 1);
                            DrawDot(memDc, 16, h / 2, 4, Rgb(0, 216, 255));
                            IntPtr oldF = SelectObject(memDc, _hFontBold);
                            SetTextColor(memDc, Rgb(232, 242, 255));
                            string lbl = bar.Tile != null ? bar.Tile.Name : "LANMAC PRO 全屏监控";
                            RECT lr = new RECT { Left = 28, Top = 0, Right = Math.Max(40, maxLeft), Bottom = h };
                            DrawText(memDc, lbl, -1, ref lr, 0x00008024);

                            for (int i = 0; i < bar.Btns.Length; i++)
                            {
                                TopBarButton b = bar.Btns[i];
                                bool hov = (i == bar.HoverBtn);
                                FillRoundPill(memDc, b.Rect.Left, b.Rect.Top, b.Rect.Right, b.Rect.Bottom, 10,
                                    hov ? b.HoverFillCol : b.FillCol, hov ? Rgb(56, 224, 255) : b.BorderCol, 1);
                                SelectObject(memDc, _hFontBold);
                                SetTextColor(memDc, b.TextCol);
                                RECT tr = b.Rect;
                                DrawText(memDc, b.Label, -1, ref tr, 0x0025);
                            }
                            SelectObject(memDc, oldF);
                        }
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void TogglePopoutFullscreen(MacTileSession tile)
    {
        if (tile == null || !tile.IsPoppedOut || tile.PopoutHwnd == IntPtr.Zero) return;
        IntPtr hWnd = tile.PopoutHwnd;
        tile.ReleaseModifiers();
        ReleaseCapture();
        uint style = (uint)GetWindowLong(hWnd, -16);
        if (!tile.PopoutFullscreen)
        {
            tile.PopoutSavedPlacement.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
            GetWindowPlacement(hWnd, ref tile.PopoutSavedPlacement);
            MONITORINFO mi = new MONITORINFO { cbSize = Marshal.SizeOf(typeof(MONITORINFO)) };
            if (GetMonitorInfo(MonitorFromWindow(hWnd, 1), ref mi))
            {
                // Use HWND_TOP (not HWND_TOPMOST) so borderless fullscreen covers taskbar cleanly WITHOUT trapping Alt+Tab!
                SetWindowLong(hWnd, -16, (int)(style & ~0x00CF0000u));
                SetWindowPos(hWnd, IntPtr.Zero, mi.rcMonitor.Left, mi.rcMonitor.Top,
                    mi.rcMonitor.Right - mi.rcMonitor.Left, mi.rcMonitor.Bottom - mi.rcMonitor.Top, 0x0020 | 0x0040);
                tile.PopoutFullscreen = true;
                DestroyFsBar(ref tile.PopoutFsBar);
                tile.PopoutFsBar = CreateFsBar(hWnd, tile, mi.rcMonitor);
            }
        }
        else
        {
            DestroyFsBar(ref tile.PopoutFsBar);
            SetWindowLong(hWnd, -16, (int)(style | 0x00CF0000u));
            SetWindowPlacement(hWnd, ref tile.PopoutSavedPlacement);
            SetWindowPos(hWnd, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0020 | 0x0040);
            tile.PopoutFullscreen = false;
        }
        LayoutPopoutWindow(tile);
        SetForegroundWindow(hWnd);
        SetFocus(tile.VideoHwnd);
    }

    private static IntPtr PopoutWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByPopout.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);

        switch (msg)
        {
            case WM_GETMINMAXINFO:
            {
                if (!tile.PopoutFullscreen && lParam != IntPtr.Zero)
                {
                    MINMAXINFO mmi = (MINMAXINFO)Marshal.PtrToStructure(lParam, typeof(MINMAXINFO));
                    mmi.ptMinTrackSize.X = 680;
                    mmi.ptMinTrackSize.Y = 360;
                    Marshal.StructureToPtr(mmi, lParam, false);
                    return IntPtr.Zero;
                }
                break;
            }
            case WM_DROPFILES:
            {
                string[] dropped = WinClipboardFiles.ReadDropHandle(wParam);
                DragFinish(wParam);
                if (dropped.Length > 0)
                {
                    if (tile.Connected && tile.IsEncrypted && tile.Drops != null)
                        tile.Drops.Offer(dropped, "drop");
                    else
                        tile.ShowTransferStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = "拖放传文件需要双方支持加密连接 (v5.0+)" }, PKT_DROP);
                }
                return IntPtr.Zero;
            }
            case WM_ACTIVATE:
            {
                bool active = (wParam.ToInt32() & 0xFFFF) != 0;
                if (active)
                {
                    if (_focusedPopoutTile != null && _focusedPopoutTile != tile)
                    {
                        _focusedPopoutTile.PopoutFocused = false;
                        _focusedPopoutTile.ReleaseModifiers();
                    }
                    tile.PopoutFocused = true;
                    _focusedPopoutTile = tile;
                    SelectTile(tile);
                    if (tile.VideoHwnd != IntPtr.Zero) SetFocus(tile.VideoHwnd);
                    InstallKeyboardHook();
                    SyncLocalClipboardToTile(tile);
                    if (tile.PopoutFullscreen) UpdateFsBarVisibility(tile.PopoutFsBar, true);
                }
                else
                {
                    tile.PopoutFocused = false;
                    tile.ReleaseModifiers();
                    if (_focusedPopoutTile == tile)
                    {
                        _focusedPopoutTile = null;
                        UninstallKeyboardHook();
                    }
                    if (tile.PopoutFullscreen) UpdateFsBarVisibility(tile.PopoutFsBar, false);
                }
                return DefWindowProc(hWnd, msg, wParam, lParam);
            }

            case WM_SIZE:
            {
                int st = wParam.ToInt32();
                if (st == 1) // SIZE_MINIMIZED -> pause ONLY this Big Screen!
                {
                    tile.PopoutMinimized = true;
                    ApplyAutoPausePolicyForTile(tile);
                }
                else
                {
                    bool wasMin = tile.PopoutMinimized;
                    tile.PopoutMinimized = false;
                    LayoutPopoutWindow(tile);
                    if (wasMin) ApplyAutoPausePolicyForTile(tile);
                }
                return IntPtr.Zero;
            }

            case WM_KEYDOWN:
            case WM_SYSKEYDOWN:
            {
                ushort vk = (ushort)(wParam.ToInt32() & 0xFFFF);
                bool ctrl = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                bool alt = (GetAsyncKeyState(0x12) & 0x8000) != 0;
                if (ctrl && alt && vk == 0x46) { TogglePopoutFullscreen(tile); return IntPtr.Zero; }
                if (ctrl && alt && vk == 0x1B && tile.PopoutFullscreen) { TogglePopoutFullscreen(tile); return IntPtr.Zero; }
                if (ctrl && alt && vk == 0x47) { DockTileBackToWall(tile); return IntPtr.Zero; }
                return IntPtr.Zero;
            }

            case WM_COMMAND:
            {
                int id = wParam.ToInt32() & 0xFFFF;
                HandleTileCommand(hWnd, id, tile);
                return IntPtr.Zero;
            }

            case WM_APP_EXIT_FS:
                tile.ReleaseModifiers();
                if (tile.PopoutFullscreen) TogglePopoutFullscreen(tile);
                return IntPtr.Zero;

            case WM_APP_DOCK_TILE:
                DockTileBackToWall(tile);
                return IntPtr.Zero;

            case WM_CLOSE:
                // Closing any Big-Screen window shrinks ONLY that device back into the Grid Wall (NEVER disconnects!)
                DockTileBackToWall(tile);
                return IntPtr.Zero;
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void RebuildPopoutBarButtons(MacTileSession tile, IntPtr hdc, int barW)
    {
        List<TopBarButton> list = new List<TopBarButton>();
        // Right-to-left pill buttons
        list.Add(new TopBarButton
        {
            Id = IDM_POP_FULL,
            Label = tile.PopoutFullscreen ? "⤢ 退出全屏" : "⛶ 全屏",
            FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
            BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
        });
        list.Add(new TopBarButton
        {
            Id = IDM_TB_DISP_MENU,
            Label = "多屏/操作 ▾",
            FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
            BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
        });
        string qLbl = tile.PreferredQuality == 6 ? "原生 ▾"
            : (tile.PreferredQuality == 5 ? "2560 ▾"
            : (tile.PreferredQuality == 1 ? "1920 ▾"
            : (tile.PreferredQuality == 2 ? "1600 ▾"
            : (tile.PreferredQuality == 3 ? "1280 ▾" : "画质 ▾"))));
        list.Add(new TopBarButton
        {
            Id = IDM_TB_QUAL_MENU,
            Label = qLbl,
            FillCol = Rgb(20, 28, 42), HoverFillCol = Rgb(30, 42, 62),
            BorderCol = Rgb(38, 53, 77), TextCol = Rgb(203, 213, 225), DotCol = 0, MonoFont = false
        });
        bool audioOn = tile.IsEncrypted && _playRemoteSound;
        list.Add(new TopBarButton
        {
            Id = IDM_TB_AUDIO_MENU,
            Label = audioOn ? (_muteRemoteSpeaker ? "🔊 静音远端 ▾" : "🔊 声音开 ▾") : "🔇 声音 ▾",
            FillCol = audioOn ? Rgb(13, 44, 36) : Rgb(20, 28, 42),
            HoverFillCol = audioOn ? Rgb(18, 62, 50) : Rgb(30, 42, 62),
            BorderCol = audioOn ? Rgb(16, 185, 129) : Rgb(38, 53, 77),
            TextCol = audioOn ? Rgb(110, 231, 183) : Rgb(203, 213, 225),
            DotCol = 0, MonoFont = false
        });
        bool privOn = tile.RemotePrivacyActive;
        list.Add(new TopBarButton
        {
            Id = IDM_PRIVACY_TOGGLE,
            Label = privOn ? "🛡 隐私中" : "🛡 隐私屏",
            FillCol = privOn ? Rgb(44, 22, 68) : Rgb(20, 28, 42),
            HoverFillCol = privOn ? Rgb(62, 30, 96) : Rgb(30, 42, 62),
            BorderCol = privOn ? Rgb(168, 85, 247) : Rgb(38, 53, 77),
            TextCol = privOn ? Rgb(216, 180, 254) : Rgb(203, 213, 225),
            DotCol = 0, MonoFont = false
        });
        list.Add(new TopBarButton
        {
            Id = IDM_POP_DOCK,
            Label = "⊞ 缩回宫格",
            FillCol = Rgb(0, 128, 176), HoverFillCol = Rgb(0, 165, 220),
            BorderCol = Rgb(0, 216, 255), TextCol = Rgb(255, 255, 255), DotCol = 0, MonoFont = false
        });

        int rightX = barW - 10;
        int btnH = 26;
        int topY = (PopoutBarHeight - btnH) / 2;
        TopBarButton[] arr = new TopBarButton[list.Count];
        for (int i = 0; i < list.Count; i++)
        {
            TopBarButton b = list[i];
            int tw = MeasureTextWidth(hdc, _hFontBold, b.Label);
            int bw = tw + 18;
            b.Rect = new RECT { Left = rightX - bw, Top = topY, Right = rightX, Bottom = topY + btnH };
            rightX -= (bw + 6);
            arr[i] = b;
        }
        tile.PopoutBtns = arr;
    }

    private static IntPtr PopoutBarWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByPopoutBar.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);

        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR:
                SetCursor(tile.PopoutHoverBtn >= 0 ? _hCurHand : _hCurArrow);
                return new IntPtr(1);
            case WM_MOUSEMOVE:
            {
                if (!tile.PopoutTracking)
                {
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    tile.PopoutTracking = true;
                }
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                int hit = -1;
                for (int i = 0; i < tile.PopoutBtns.Length; i++)
                {
                    RECT r = tile.PopoutBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom) { hit = i; break; }
                }
                if (hit != tile.PopoutHoverBtn) { tile.PopoutHoverBtn = hit; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            }
            case WM_MOUSELEAVE:
                tile.PopoutTracking = false;
                if (tile.PopoutHoverBtn != -1) { tile.PopoutHoverBtn = -1; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            case WM_LBUTTONDOWN:
            {
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                for (int i = 0; i < tile.PopoutBtns.Length; i++)
                {
                    RECT r = tile.PopoutBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom)
                    {
                        int id = tile.PopoutBtns[i].Id;
                        if (id == IDM_POP_DOCK) DockTileBackToWall(tile);
                        else if (id == IDM_POP_FULL) TogglePopoutFullscreen(tile);
                        else if (id == IDM_PRIVACY_TOGGLE) tile.TogglePrivacyShield();
                        else if (id == IDM_TB_QUAL_MENU || id == IDM_TB_DISP_MENU || id == IDM_TB_AUDIO_MENU)
                        {
                            POINT pt = new POINT { X = r.Left, Y = r.Bottom + 4 };
                            ClientToScreen(hWnd, ref pt);
                            RefreshTileMenusFor(tile);
                            IntPtr menu = (id == IDM_TB_QUAL_MENU) ? _hQualityMenu : ((id == IDM_TB_AUDIO_MENU) ? _hAudioMenu : _hDisplayMenu);
                            SetForegroundWindow(tile.PopoutHwnd);
                            TrackPopupMenu(menu, 0x0002, pt.X, pt.Y, 0, tile.PopoutHwnd, IntPtr.Zero);
                        }
                        return IntPtr.Zero;
                    }
                }
                return IntPtr.Zero;
            }
            case WM_LBUTTONDBLCLK:
            {
                // Double-clicking empty area of Popout topbar maximizes / restores the Big-Screen window cleanly!
                if (tile.PopoutHwnd != IntPtr.Zero)
                    ShowWindow(tile.PopoutHwnd, IsZoomedWin(tile.PopoutHwnd) ? 9 : 3);
                return IntPtr.Zero;
            }
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        IntPtr bgBr = CreateSolidBrush(Rgb(14, 19, 30));
                        FillRect(memDc, ref cr, bgBr);
                        DeleteObject(bgBr);

                        RECT lineR = new RECT { Left = 0, Top = h - 1, Right = w, Bottom = h };
                        IntPtr lnBr = CreateSolidBrush(Rgb(30, 42, 63));
                        FillRect(memDc, ref lineR, lnBr);
                        DeleteObject(lnBr);

                        RECT glowR = new RECT { Left = 0, Top = 0, Right = 110, Bottom = 2 };
                        IntPtr glBr = CreateSolidBrush(tile.PopoutFocused ? Rgb(0, 210, 255) : Rgb(42, 68, 96));
                        FillRect(memDc, ref glowR, glBr);
                        DeleteObject(glBr);

                        RebuildPopoutBarButtons(tile, memDc, w);
                        int maxLeftX = (tile.PopoutBtns.Length > 0 ? tile.PopoutBtns[tile.PopoutBtns.Length - 1].Rect.Left : w) - 12;

                        SetBkMode(memDc, 1);
                        DrawDot(memDc, 16, h / 2, 4, tile.Connected ? Rgb(16, 185, 129) : Rgb(245, 158, 11));
                        int cx = 28;

                        string osTag = tile.IsWindowsHost ? "WIN" : "MAC";
                        uint tFill = tile.IsWindowsHost ? Rgb(17, 42, 74) : Rgb(42, 28, 72);
                        uint tTxt = tile.IsWindowsHost ? Rgb(56, 189, 248) : Rgb(196, 181, 253);
                        FillRoundPill(memDc, cx, 10, cx + 38, h - 10, 6, tFill, tTxt, 1);
                        IntPtr oldF = SelectObject(memDc, _hFontSmall);
                        SetTextColor(memDc, tTxt);
                        RECT tagR = new RECT { Left = cx, Top = 10, Right = cx + 38, Bottom = h - 10 };
                        DrawText(memDc, osTag, -1, ref tagR, 0x0025);
                        cx += 46;

                        int availName = maxLeftX - cx;
                        if (availName > 24)
                        {
                            int nameW = Math.Min(availName, MeasureTextWidth(memDc, _hFontBold, tile.DisplayName) + 12);
                            SelectObject(memDc, _hFontBold);
                            SetTextColor(memDc, Rgb(240, 246, 255));
                            RECT nameR = new RECT { Left = cx, Top = 0, Right = cx + nameW, Bottom = h };
                            DrawText(memDc, tile.DisplayName, -1, ref nameR, 0x00008024);
                            cx += nameW + 6;
                        }

                        if (cx + 120 < maxLeftX)
                        {
                            string secS = tile.IsEncrypted ? "🔒 " : "⚠明文 ";
                            string dispS = tile.DisplayCount > 1 ? string.Format(" · 屏{0}/{1}", tile.CurDisplayIdx + 1, tile.DisplayCount) : "";
                            string stat = tile.Connected
                                ? string.Format("{0}{1}×{2} · {3}fps · {4:F0}ms{5}", secS, tile.StreamW, tile.StreamH, tile.LastFps, tile.LastRttMs, dispS)
                                : tile.StatusText;
                            int sw = Math.Min(maxLeftX - cx, MeasureTextWidth(memDc, _hFontMono, stat) + 22);
                            if (sw > 80)
                            {
                                uint sFill = tile.Connected ? (tile.IsEncrypted ? Rgb(12, 34, 48) : Rgb(48, 32, 12)) : Rgb(44, 30, 12);
                                uint sBdr = tile.Connected ? (tile.IsEncrypted ? Rgb(18, 120, 152) : Rgb(217, 119, 6)) : Rgb(245, 158, 11);
                                uint sTxt = tile.Connected ? (tile.IsEncrypted ? Rgb(125, 211, 252) : Rgb(253, 211, 77)) : Rgb(253, 211, 77);
                                FillRoundPill(memDc, cx, 8, cx + sw, h - 8, 9, sFill, sBdr, 1);
                                SelectObject(memDc, _hFontMono);
                                SetTextColor(memDc, sTxt);
                                RECT sr = new RECT { Left = cx + 8, Top = 8, Right = cx + sw - 8, Bottom = h - 8 };
                                DrawText(memDc, stat, -1, ref sr, 0x00008025);
                            }
                        }

                        for (int i = 0; i < tile.PopoutBtns.Length; i++)
                        {
                            TopBarButton b = tile.PopoutBtns[i];
                            bool hov = (i == tile.PopoutHoverBtn);
                            FillRoundPill(memDc, b.Rect.Left, b.Rect.Top, b.Rect.Right, b.Rect.Bottom, 11,
                                hov ? b.HoverFillCol : b.FillCol, hov ? Rgb(56, 224, 255) : b.BorderCol, 1);
                            SelectObject(memDc, _hFontBold);
                            SetTextColor(memDc, b.TextCol);
                            RECT tr = b.Rect;
                            DrawText(memDc, b.Label, -1, ref tr, 0x0025);
                        }
                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static string FormatByteSize(long bytes)
    {
        if (bytes < 1024) return bytes + " B";
        if (bytes < 1024 * 1024) return string.Format("{0:F1} KB", bytes / 1024.0);
        if (bytes < 1024L * 1024 * 1024) return string.Format("{0:F1} MB", bytes / (1024.0 * 1024.0));
        return string.Format("{0:F2} GB", bytes / (1024.0 * 1024.0 * 1024.0));
    }

    private static IntPtr XferBarWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByXferBar.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR: SetCursor(tile.XferHoverBtn >= 0 ? _hCurHand : _hCurArrow); return new IntPtr(1);
            case WM_MOUSEMOVE:
            {
                if (!tile.XferTracking)
                {
                    TRACKMOUSEEVENT tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf(typeof(TRACKMOUSEEVENT)), dwFlags = 2, hwndTrack = hWnd };
                    TrackMouseEvent(ref tme);
                    tile.XferTracking = true;
                }
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                int hit = -1;
                for (int i = 0; i < tile.XferBtns.Length; i++)
                {
                    RECT r = tile.XferBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom) { hit = i; break; }
                }
                if (hit != tile.XferHoverBtn) { tile.XferHoverBtn = hit; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            }
            case WM_MOUSELEAVE:
                tile.XferTracking = false;
                if (tile.XferHoverBtn != -1) { tile.XferHoverBtn = -1; InvalidateRect(hWnd, IntPtr.Zero, false); }
                return IntPtr.Zero;
            case WM_LBUTTONDOWN:
            {
                int mx = (short)(lParam.ToInt64() & 0xFFFF);
                int my = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                for (int i = 0; i < tile.XferBtns.Length; i++)
                {
                    RECT r = tile.XferBtns[i].Rect;
                    if (mx >= r.Left && mx <= r.Right && my >= r.Top && my <= r.Bottom)
                    {
                        int id = tile.XferBtns[i].Id;
                        byte lane;
                        FileTransferStatus st;
                        lock (tile.XferUiLock) { lane = tile.ActiveTransferLane; st = tile.ActiveTransfer; }
                        FileExchange ex = (lane == PKT_DROP) ? tile.Drops : tile.Copies;
                        if (id == IDM_XFER_FETCH && ex != null) ex.Fetch();
                        else if (id == IDM_XFER_CANCEL)
                        {
                            if (st != null && (st.Kind == FileTransferStateKind.Sending || st.Kind == FileTransferStateKind.Receiving || st.Kind == FileTransferStateKind.Waiting) && ex != null)
                                ex.Cancel();
                            else
                                tile.ClearTransferUi();
                        }
                        return IntPtr.Zero;
                    }
                }
                return IntPtr.Zero;
            }
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        FileTransferStatus st;
                        lock (tile.XferUiLock) { st = tile.ActiveTransfer; }
                        bool isErr = st != null && st.Kind == FileTransferStateKind.Failed;
                        bool isOk = st != null && st.Kind == FileTransferStateKind.Finished;
                        uint bgCol = isErr ? Rgb(44, 16, 24) : (isOk ? Rgb(12, 36, 30) : Rgb(14, 26, 40));
                        IntPtr bgBr = CreateSolidBrush(bgCol);
                        FillRect(memDc, ref cr, bgBr);
                        DeleteObject(bgBr);

                        if (st != null && (st.Kind == FileTransferStateKind.Sending || st.Kind == FileTransferStateKind.Receiving))
                        {
                            int pw = (int)Math.Round(w * Math.Max(0.0, Math.Min(1.0, st.Progress)));
                            if (pw > 0)
                            {
                                RECT pr = new RECT { Left = 0, Top = h - 3, Right = pw, Bottom = h };
                                IntPtr pBr = CreateSolidBrush(Rgb(0, 210, 255));
                                FillRect(memDc, ref pr, pBr);
                                DeleteObject(pBr);
                            }
                        }

                        var btns = new List<TopBarButton>();
                        int rightX = w - 10;
                        if (st != null)
                        {
                            string cancelLbl = (st.Kind == FileTransferStateKind.Finished || st.Kind == FileTransferStateKind.Failed) ? "×" : "取消";
                            btns.Add(new TopBarButton
                            {
                                Id = IDM_XFER_CANCEL, Label = cancelLbl,
                                FillCol = Rgb(24, 34, 50), HoverFillCol = Rgb(38, 52, 74),
                                BorderCol = Rgb(54, 72, 98), TextCol = Rgb(203, 213, 225)
                            });
                            if (st.Kind == FileTransferStateKind.Waiting)
                            {
                                btns.Add(new TopBarButton
                                {
                                    Id = IDM_XFER_FETCH, Label = "立即获取",
                                    FillCol = Rgb(0, 128, 176), HoverFillCol = Rgb(0, 165, 220),
                                    BorderCol = Rgb(0, 216, 255), TextCol = Rgb(255, 255, 255)
                                });
                            }
                        }
                        TopBarButton[] arr = new TopBarButton[btns.Count];
                        for (int i = 0; i < btns.Count; i++)
                        {
                            TopBarButton b = btns[i];
                            int bw = MeasureTextWidth(memDc, _hFontSmall, b.Label) + 16;
                            b.Rect = new RECT { Left = rightX - bw, Top = 4, Right = rightX, Bottom = h - 4 };
                            rightX -= (bw + 6);
                            arr[i] = b;
                        }
                        tile.XferBtns = arr;

                        string text = "";
                        if (st != null)
                        {
                            switch (st.Kind)
                            {
                                case FileTransferStateKind.Ready: text = string.Format("📦 已复制{0} ({1})，在对方粘贴时开始传送", st.Title, FormatByteSize(st.TotalBytes)); break;
                                case FileTransferStateKind.Waiting: text = string.Format("📥 对方复制了{0} ({1})", st.Title, FormatByteSize(st.TotalBytes)); break;
                                case FileTransferStateKind.Sending: text = string.Format("⬆ 正在发送{0} · {1:F0}%", st.Title, st.Progress * 100.0); break;
                                case FileTransferStateKind.Receiving: text = string.Format("⬇ 正在接收{0} · {1:F0}%", st.Title, st.Progress * 100.0); break;
                                case FileTransferStateKind.Finished: text = "✓ " + st.Message; break;
                                case FileTransferStateKind.Failed: text = "⚠ " + st.Message; break;
                            }
                        }

                        SetBkMode(memDc, 1);
                        IntPtr oldF = SelectObject(memDc, _hFontSmall);
                        SetTextColor(memDc, isErr ? Rgb(253, 164, 175) : (isOk ? Rgb(110, 231, 183) : Rgb(186, 230, 253)));
                        RECT tr = new RECT { Left = 14, Top = 0, Right = Math.Max(40, rightX - 6), Bottom = h };
                        DrawText(memDc, text, -1, ref tr, 0x00008024);

                        for (int i = 0; i < arr.Length; i++)
                        {
                            TopBarButton b = arr[i];
                            bool hov = (i == tile.XferHoverBtn);
                            FillRoundPill(memDc, b.Rect.Left, b.Rect.Top, b.Rect.Right, b.Rect.Bottom, 8,
                                hov ? b.HoverFillCol : b.FillCol, hov ? Rgb(56, 224, 255) : b.BorderCol, 1);
                            SetTextColor(memDc, b.TextCol);
                            RECT br = b.Rect;
                            DrawText(memDc, b.Label, -1, ref br, 0x0025);
                        }
                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static IntPtr PlaceholderSlotWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByPlaceholder.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);
        switch (msg)
        {
            case WM_ERASEBKGND: return new IntPtr(1);
            case WM_SETCURSOR: SetCursor(_hCurHand); return new IntPtr(1);
            case WM_LBUTTONDOWN:
                SelectTile(tile);
                SetFocus(_hWallWnd);
                return IntPtr.Zero;
            case WM_LBUTTONDBLCLK:
                PopOutTile(tile); // Restores & focuses the open Big-Screen window!
                return IntPtr.Zero;
            case WM_RBUTTONDOWN:
                SelectTile(tile);
                ShowTileContextMenu(tile);
                return IntPtr.Zero;
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        bool sel = (tile == _selectedTile);
                        IntPtr bg = CreateSolidBrush(Rgb(12, 18, 28));
                        FillRect(memDc, ref cr, bg);
                        DeleteObject(bg);

                        int pad = Math.Min(14, Math.Min(w, h) / 10);
                        FillRoundPill(memDc, pad, pad, w - pad, h - pad, 12, Rgb(14, 28, 44), Rgb(0, 175, 225), 1);
                        DrawTechCorners(memDc, pad + 6, pad + 6, w - pad - 7, h - pad - 7, 14, Rgb(0, 210, 255), 2);
                        SetBkMode(memDc, 1);

                        IntPtr oldF = SelectObject(memDc, _hFontMono);
                        SetTextColor(memDc, Rgb(0, 210, 255));
                        RECT tagR = new RECT { Left = pad + 18, Top = pad + 10, Right = w - pad - 18, Bottom = pad + 28 };
                        DrawText(memDc, "NODE // BIG SCREEN", -1, ref tagR, 0x0024);

                        IntPtr bPen = CreatePen(0, sel ? 2 : 1, sel ? Rgb(0, 210, 255) : Rgb(20, 96, 128));
                        IntPtr oldBP = SelectObject(memDc, bPen);
                        POINT pt;
                        MoveToEx(memDc, 0, 0, out pt); LineTo(memDc, 0, h - 1); LineTo(memDc, w - 1, h - 1); LineTo(memDc, w - 1, 0);
                        SelectObject(memDc, oldBP); DeleteObject(bPen);

                        int cx = w / 2, cy = h / 2 - 22;
                        DrawMonitorGlyph(memDc, cx, cy - 18, true, true);

                        SelectObject(memDc, _hFontTitle);
                        SetTextColor(memDc, Rgb(240, 246, 255));
                        RECT rName = new RECT { Left = pad + 12, Top = cy + 12, Right = w - pad - 12, Bottom = cy + 38 };
                        DrawText(memDc, tile.Name, -1, ref rName, 0x00008025);

                        SelectObject(memDc, _hFontMono);
                        SetTextColor(memDc, Rgb(110, 231, 183));
                        string tele = string.Format("{0}×{1} · {2} FPS · {3:F0} ms", tile.StreamW, tile.StreamH, tile.LastFps, tile.LastRttMs);
                        RECT rSub = new RECT { Left = pad + 12, Top = cy + 40, Right = w - pad - 12, Bottom = cy + 60 };
                        DrawText(memDc, tele, -1, ref rSub, 0x00008025);

                        string pillTxt = "📺 独立大屏运行中 · 双击置顶聚焦";
                        int pw = Math.Min(w - pad * 2 - 24, MeasureTextWidth(memDc, _hFontSmall, pillTxt) + 28);
                        int pl = cx - pw / 2, ptTop = cy + 68;
                        if (ptTop + 26 < h - pad)
                        {
                            FillRoundPill(memDc, pl, ptTop, pl + pw, ptTop + 26, 13, Rgb(10, 52, 76), Rgb(0, 210, 255), 1);
                            SelectObject(memDc, _hFontSmall);
                            SetTextColor(memDc, Rgb(186, 236, 255));
                            RECT pr = new RECT { Left = pl + 8, Top = ptTop, Right = pl + pw - 8, Bottom = ptTop + 26 };
                            DrawText(memDc, pillTxt, -1, ref pr, 0x00008025);
                        }

                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void ApplyAutoPausePolicyForTile(MacTileSession t)
    {
        if (t == null || !t.Connected) return;
        if (t.IsPoppedOut)
        {
            if (t.PopoutMinimized)
            {
                if (!t.IsPaused) { t.IsPaused = true; t.SendSetConfig(0x06, 1); }
            }
            else if (t.IsPaused)
            {
                t.IsPaused = false;
                t.SendSetConfig(0x06, 0);
            }
        }
        else
        {
            if (_wallMinimized)
            {
                if (!t.IsPaused) { t.IsPaused = true; t.SendSetConfig(0x06, 1); }
            }
            else
            {
                t.IsPaused = false;
                t.SendSetConfig(0x01, 4); // Tier 4 Grid Sub-Stream (480px @ 5fps)
                t.SendSetConfig(0x06, 0);
            }
        }
    }

    private static void ApplyAutoPausePolicy()
    {
        foreach (MacTileSession t in _tiles) ApplyAutoPausePolicyForTile(t);
    }

    private static void LayoutWall()
    {
        if (_hWallWnd == IntPtr.Zero) return;
        RECT rc;
        GetClientRect(_hWallWnd, out rc);
        int cw = Math.Max(64, rc.Right - rc.Left);
        int ch = Math.Max(64, rc.Bottom - rc.Top);

        int topOffset = _isFullscreen ? 0 : TopBarHeight;
        if (_hTopBar != IntPtr.Zero)
        {
            if (_isFullscreen) ShowWindow(_hTopBar, 0);
            else { ShowWindow(_hTopBar, 5); MoveWindow(_hTopBar, 0, 0, cw, TopBarHeight, true); InvalidateRect(_hTopBar, IntPtr.Zero, false); }
        }
        int bodyH = Math.Max(64, ch - topOffset);

        // Main Window is ALWAYS the Surveillance Video Wall (popped-out devices live in independent Big-Screen windows!)
        int n = _tiles.Count;
        int cols, rows;
        if (_gridLayoutMode == 1) { cols = 2; rows = 2; }
        else if (_gridLayoutMode == 2) { cols = 3; rows = 3; }
        else
        {
            if (n <= 4) { cols = 2; rows = 2; }
            else if (n <= 6) { cols = 3; rows = 2; }
            else { cols = 3; rows = 3; }
        }
        int totalSlots = cols * rows;
        int gap = 10;
        int hdrH = TileHeaderHeight;
        int cellW = Math.Max(80, (cw - gap * (cols + 1)) / cols);
        int cellH = Math.Max(80, (bodyH - gap * (rows + 1)) / rows);

        for (int idx = 0; idx < MaxTiles; idx++)
        {
            if (idx < _tiles.Count)
            {
                MacTileSession t = _tiles[idx];
                ShowWindow(_emptySlots[idx], 0);
                if (idx < totalSlots)
                {
                    int r = idx / cols, c = idx % cols;
                    int x = gap + c * (cellW + gap);
                    int y = topOffset + gap + r * (cellH + gap);
                    ShowWindow(t.HeaderHwnd, 5);
                    MoveWindow(t.HeaderHwnd, x, y, cellW, hdrH, true);
                    InvalidateRect(t.HeaderHwnd, IntPtr.Zero, false);

                    if (t.IsPoppedOut)
                    {
                        // VideoHwnd is live inside its own Big-Screen window; show glowing placeholder card here!
                        if (t.PlaceholderHwnd != IntPtr.Zero)
                        {
                            ShowWindow(t.PlaceholderHwnd, 5);
                            MoveWindow(t.PlaceholderHwnd, x, y + hdrH, cellW, Math.Max(32, cellH - hdrH), true);
                            InvalidateRect(t.PlaceholderHwnd, IntPtr.Zero, false);
                        }
                    }
                    else
                    {
                        if (t.PlaceholderHwnd != IntPtr.Zero) ShowWindow(t.PlaceholderHwnd, 0);
                        ShowWindow(t.VideoHwnd, 5);
                        MoveWindow(t.VideoHwnd, x, y + hdrH, cellW, Math.Max(32, cellH - hdrH), true);
                        if (!t.Connected) InvalidateRect(t.VideoHwnd, IntPtr.Zero, false);
                        t.UpdateVideoRect();
                    }
                }
                else
                {
                    ShowWindow(t.HeaderHwnd, 0);
                    if (t.PlaceholderHwnd != IntPtr.Zero) ShowWindow(t.PlaceholderHwnd, 0);
                    if (!t.IsPoppedOut) ShowWindow(t.VideoHwnd, 0);
                }
            }
            else if (idx < totalSlots)
            {
                int r = idx / cols, c = idx % cols;
                int x = gap + c * (cellW + gap);
                int y = topOffset + gap + r * (cellH + gap);
                ShowWindow(_emptySlots[idx], 5);
                MoveWindow(_emptySlots[idx], x, y, cellW, cellH, true);
                InvalidateRect(_emptySlots[idx], IntPtr.Zero, false);
            }
            else
            {
                ShowWindow(_emptySlots[idx], 0);
            }
        }
    }

    private static void UpdateTileHeadersAndTitle()
    {
        foreach (MacTileSession t in _tiles)
        {
            if (t.HeaderHwnd != IntPtr.Zero) InvalidateRect(t.HeaderHwnd, IntPtr.Zero, false);
            if (t.IsPoppedOut)
            {
                if (t.PlaceholderHwnd != IntPtr.Zero) InvalidateRect(t.PlaceholderHwnd, IntPtr.Zero, false);
                if (t.PopoutTopBarHwnd != IntPtr.Zero) InvalidateRect(t.PopoutTopBarHwnd, IntPtr.Zero, false);
                UpdatePopoutTitle(t);
            }
            else if (!t.Connected && t.VideoHwnd != IntPtr.Zero)
            {
                InvalidateRect(t.VideoHwnd, IntPtr.Zero, false);
            }
        }
        if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
        UpdateWallTitle();
    }

    private static void UpdateWallTitle()
    {
        if (_hWallWnd == IntPtr.Zero) return;
        int conn = 0, pops = 0, online = 0, offline = 0;
        foreach (MacTileSession t in _tiles) { if (t.Connected) conn++; if (t.IsPoppedOut) pops++; if (t.IsOnline) online++; if (t.IsOffline) offline++; }
        string wanTag = _mesh == null ? " | 公网未设置" : "";
        if (_wanHubMode)
            wanTag = _wanGatewayOnline ? (" | 公网 " + (string.IsNullOrEmpty(_myWanIp) ? "在线" : _myWanIp)) : " | 公网连接中...";
        string popTag = pops > 0 ? string.Format(" | {0}个独立大屏", pops) : "";
        string roleTag = WinHostEngine.IsBeingControlled ? "正在被控"
            : ((_hostAllowed && WinHostEngine.IsEnabled) ? "本机可被控 | PIN: " + WinHostEngine.CurrentPin : "仅主控模式");
        SetWindowText(_hWallWnd, string.Format("LanMac Pro - 全平台监控控台（已连 {0}/在线 {1}{2}{3}{4} | {5}）",
            conn, online, offline > 0 ? "/离线 " + offline : "", popTag, wanTag, roleTag));
    }

    private static IntPtr WallWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case WM_GETMINMAXINFO:
            {
                if (!_isFullscreen && lParam != IntPtr.Zero)
                {
                    MINMAXINFO mmi = (MINMAXINFO)Marshal.PtrToStructure(lParam, typeof(MINMAXINFO));
                    mmi.ptMinTrackSize.X = 760;
                    mmi.ptMinTrackSize.Y = 440;
                    Marshal.StructureToPtr(mmi, lParam, false);
                    return IntPtr.Zero;
                }
                break;
            }

            case WM_POWERBROADCAST:
            {
                int ev = wParam.ToInt32();
                if (ev == 0x0012 || ev == 0x0007) // PBT_APMRESUMEAUTOMATIC / PBT_APMRESUMESUSPEND
                {
                    _myLocalIp = WinHostEngine.GetLocalIPv4();
                    if (_wanHubMode) StartWanPeerRefresh();
                    foreach (MacTileSession t in _tiles) if (t.Connected) t.SendPing();
                    UpdateTileHeadersAndTitle();
                }
                return new IntPtr(1);
            }

            case WM_CTLCOLORSTATIC:
            {
                IntPtr ctrl = lParam;
                if (_selectedTile != null && ctrl == _selectedTile.HeaderHwnd)
                {
                    SetTextColor(wParam, 0x00FFFFFF);
                    SetBkColor(wParam, 0x00B86600);
                    return _hHdrSel;
                }
                foreach (MacTileSession t in _tiles)
                {
                    if (ctrl == t.HeaderHwnd)
                    {
                        SetTextColor(wParam, t.Connected ? 0x00D8FFD8u : 0x00AAAAAAu);
                        SetBkColor(wParam, 0x0026262A);
                        return _hHdrNormal;
                    }
                }
                SetTextColor(wParam, 0x00777780);
                SetBkColor(wParam, 0x0019191D);
                return _hSlotBrush;
            }

            case WM_ACTIVATE:
            {
                bool active = (wParam.ToInt32() & 0xFFFF) != 0;
                if (active)
                {
                    // Main Wall activated: ensure no stray popout holds the keyboard hook
                    if (_focusedPopoutTile != null)
                    {
                        _focusedPopoutTile.PopoutFocused = false;
                        _focusedPopoutTile.ReleaseModifiers();
                        _focusedPopoutTile = null;
                    }
                    UninstallKeyboardHook();
                    if (_isFullscreen) UpdateFsBarVisibility(_wallFsBar, true);
                }
                else
                {
                    if (_isFullscreen) UpdateFsBarVisibility(_wallFsBar, false);
                }
                return DefWindowProc(hWnd, msg, wParam, lParam);
            }

            case WM_SIZE:
            {
                int st = wParam.ToInt32();
                if (st == 1) // SIZE_MINIMIZED -> auto-standby Grid tiles (open Big Screens stay live!)
                {
                    _wallMinimized = true;
                    ApplyAutoPausePolicy();
                }
                else
                {
                    bool wasMin = _wallMinimized;
                    _wallMinimized = false;
                    LayoutWall();
                    if (wasMin) ApplyAutoPausePolicy();
                }
                return IntPtr.Zero;
            }

            case WM_TIMER:
            {
                int tid = wParam.ToInt32();
                if (tid == 1)
                {
                    double nowSec = LanProto.SteadyTime();
                    foreach (MacTileSession t in _tiles)
                    {
                        t.LastFps = (int)Interlocked.Exchange(ref t.FrameCount, 0);
                        t.Tick();
                        t.SendPing();
                        t.UpdateAudio();
                        bool expired = false;
                        lock (t.XferUiLock)
                        {
                            if (t.ActiveTransfer != null && t.TransferHideAt > 0 && nowSec >= t.TransferHideAt)
                            {
                                t.ActiveTransfer = null; t.ActiveTransferLane = 0; t.TransferHideAt = 0;
                                expired = true;
                            }
                        }
                        if (expired && t.IsPoppedOut) LayoutPopoutWindow(t);
                    }
                    UpdateTileHeadersAndTitle();
                    UpdatePerformance();
                }
                else if (tid == 2 && _wanHubMode && !_wallMinimized)
                {
                    StartWanPeerRefresh();
                }
                else if (tid == 4 && !_wallMinimized)
                {
                    StartLanDiscovery();
                }
                else if (tid == 3)
                {
                    KillTimer(hWnd, new IntPtr(3));
                    StartUpdateCheckAsync(false);
                }
                return IntPtr.Zero;
            }

            case WM_APP_LAN_SCANNED:
                ShowLanHosts();
                return IntPtr.Zero;

            case WM_APP_WAN_PEERS:
                SyncWanPeersToWall();
                return IntPtr.Zero;

            case WM_APP_TILE_CHANGED:
            {
                List<MacTileSession> deadPopouts = new List<MacTileSession>();
                foreach (MacTileSession t in _tiles)
                {
                    if (t.IsPoppedOut && !t.Connected && !t.Connecting) deadPopouts.Add(t);
                    if (t.JustConnected && t.Connected) RememberDevice(t);
                }
                foreach (MacTileSession d in deadPopouts) DockTileBackToWall(d);
                UpdateTileHeadersAndTitle();
                RefreshWallMenu();
                return IntPtr.Zero;
            }

            case WM_APP_HOST_STATE:
                // Whoever controls this computer may go on working with the screens it shows.
                foreach (MacTileSession t in _tiles) t.SendChain();
                RefreshWallMenu();
                UpdateWallTitle();
                return IntPtr.Zero;

            case WM_APP_TILE_ALERT:
            {
                string msgTxt = Interlocked.Exchange(ref _pendingAlertText, null);
                if (!string.IsNullOrEmpty(msgTxt))
                    MessageBox(hWnd, msgTxt, AppTitle, 0x30);
                return IntPtr.Zero;
            }

            case WM_APP_REPROMPT_PIN:
            {
                MacTileSession rt = Interlocked.Exchange(ref _repromptPinTile, null);
                if (rt != null) ShowConnectPinDialog(rt, true);
                return IntPtr.Zero;
            }

            case WM_APP_ASK_PLAIN:
            {
                MacTileSession pt; bool usedEnc;
                lock (_plainAskLock) { pt = _askPlainTile; usedEnc = _askPlainUsedEnc; _askPlainTile = null; }
                if (pt != null && !pt.Connected)
                {
                    string prompt = usedEnc
                        ? ("【安全警告】\n\n「" + pt.Name + "」之前使用过端到端加密，但本次对方拒绝加密。\n这可能是对方重装了旧版，也可能是网络中存在拦截。\n\n是否确认这是一台未加密设备，并允许明文连接？")
                        : ("「" + pt.Name + "」运行旧版 LanMac，不支持端到端加密（密码将明文传输，且不支持传文件和远端声音）。\n\n是否允许以明文方式连接此设备？");
                    if (MessageBox(hWnd, prompt, AppTitle + " - 加密安全确认", 0x0134) == 6)
                    {
                        if (usedEnc) LinkMemory.Forget(pt.Key, pt.Name);
                        LinkMemory.AllowPlain(pt.Key, pt.Name);
                        pt.ConnectWithPin(pt.Pin, pt.UsedSavedPin);
                    }
                }
                return IntPtr.Zero;
            }

            case WM_APP_TRANSFER_UI:
            {
                foreach (MacTileSession t in _tiles)
                {
                    if (t.IsPoppedOut) LayoutPopoutWindow(t);
                }
                return IntPtr.Zero;
            }

            case WM_APP_DELAYED_PASTE:
            {
                MacTileSession pt;
                lock (_pasteLock) { pt = _pendingPasteTile; _pendingPasteTile = null; }
                if (pt != null && pt.Connected && pt.IsPoppedOut)
                {
                    ushort modVk = (!pt.IsWindowsHost && _ctrlAsCmd) ? (ushort)0x5B : (ushort)0x11;
                    bool modExt = (modVk == 0x5B);
                    pt.SendKeyRaw(modVk, 0, true, modExt);
                    pt.SendKeyRaw(0x56, 0, true, false);
                    pt.SendKeyRaw(0x56, 0, false, false);
                    if ((GetAsyncKeyState(0x11) & 0x8000) == 0) pt.SendKeyRaw(modVk, 0, false, modExt);
                }
                return IntPtr.Zero;
            }

            case WM_APP_APPLY_FILES:
            {
                while (true)
                {
                    PendingFileApply job = null;
                    lock (_applyFilesLock) { if (_pendingFileApplies.Count > 0) job = _pendingFileApplies.Dequeue(); }
                    if (job == null) break;
                    try
                    {
                        uint seq = WinClipboardFiles.WriteFilesOrImage(hWnd, job.Purpose, job.Paths);
                        job.Tile.LastClipSeq = seq;
                        job.Tile.LastClipText = "";
                        _lastRemoteClip = "";
                    }
                    catch (Exception ex) { job.Error = ex; }
                    finally { job.Done.Set(); }
                }
                return IntPtr.Zero;
            }

            case WM_APP_UPDATE_INFO:
            {
                if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
                WinRelease promptRel = Interlocked.Exchange(ref _pendingPromptRelease, null);
                if (promptRel != null)
                {
                    PromptInstallRelease(hWnd, promptRel);
                    return IntPtr.Zero;
                }
                string msgTxt = Interlocked.Exchange(ref _pendingUpdateMsg, null);
                if (!string.IsNullOrEmpty(msgTxt))
                {
                    bool offerBrowser = _pendingUpdateOfferBrowser;
                    _pendingUpdateOfferBrowser = false;
                    if (offerBrowser)
                    {
                        if (MessageBox(hWnd, msgTxt, AppTitle + " - 自动更新", 0x0034) == 6)
                        {
                            try { Process.Start(WinUpdater.ReleasePageUrl); } catch { }
                        }
                    }
                    else
                    {
                        MessageBox(hWnd, msgTxt, AppTitle + " - 检查更新", 0x0040);
                    }
                }
                return IntPtr.Zero;
            }

            case WM_APP_APPLY_UPDATE:
            {
                string staged = Interlocked.Exchange(ref _stagedUpdateExe, null);
                if (string.IsNullOrEmpty(staged)) return IntPtr.Zero;
                try
                {
                    if (MeshChoice() != 1) _winUpdater.ExportEmbeddedMeshIfNeeded();
                    _pendingSwapScript = _winUpdater.PrepareSwapScript(Process.GetCurrentProcess().Id, staged, _launchArgs, 8);
                    _updatingRestart = true;
                    _resumeNote = NoteConnections();
                    ExitApplication(hWnd, 2); // Send PKT_BYE(2=restarting) so remote viewers auto-reconnect!
                }
                catch (Exception ex)
                {
                    _updateInProgress = false;
                    _updateStatusLabel = null;
                    if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
                    MessageBox(hWnd, "准备重启安装更新失败：\n\n" + ex.Message, AppTitle + " - 自动更新", 0x0030);
                }
                return IntPtr.Zero;
            }

            case WM_APP_SET_CLIP:
                if (_pendingClipText != null)
                {
                    _lastRemoteClip = _pendingClipText;
                    SetWindowsClipboardText(hWnd, _pendingClipText);
                    uint seq = GetClipboardSequenceNumber();
                    if (_focusedPopoutTile != null) { _focusedPopoutTile.LastClipSeq = seq; _focusedPopoutTile.LastClipText = _pendingClipText; }
                }
                return IntPtr.Zero;

            case WM_CLIPBOARDUPDATE:
                if (_focusedPopoutTile != null && _focusedPopoutTile.Connected)
                    SyncLocalClipboardToTile(_focusedPopoutTile);
                return IntPtr.Zero;

            case WM_KEYDOWN:
            case WM_SYSKEYDOWN:
            {
                ushort vk = (ushort)(wParam.ToInt32() & 0xFFFF);
                bool ctrl = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                bool alt = (GetAsyncKeyState(0x12) & 0x8000) != 0;
                if (ctrl && alt && vk == 0x46) { ToggleFullscreen(hWnd); return IntPtr.Zero; }
                if (ctrl && alt && vk == 0x1B && _isFullscreen) { ToggleFullscreen(hWnd); return IntPtr.Zero; }
                if (ctrl && alt && vk == 0x47) { DockAllPopouts(); return IntPtr.Zero; }
                if (vk == 0x1B && _isFullscreen) { ToggleFullscreen(hWnd); return IntPtr.Zero; }
                if (vk == 0x0D && _selectedTile != null) { ActivateTile(_selectedTile); return IntPtr.Zero; }
                if ((vk == 0x27 || vk == 0x28 || vk == 0x09) && _tiles.Count > 1)
                {
                    int cur = _tiles.IndexOf(_selectedTile);
                    SelectTile(_tiles[(cur + 1) % _tiles.Count]);
                    return IntPtr.Zero;
                }
                if ((vk == 0x25 || vk == 0x26) && _tiles.Count > 1)
                {
                    int cur = _tiles.IndexOf(_selectedTile);
                    SelectTile(_tiles[(cur - 1 + _tiles.Count) % _tiles.Count]);
                    return IntPtr.Zero;
                }
                return IntPtr.Zero;
            }

            case WM_COMMAND:
            {
                int id = wParam.ToInt32() & 0xFFFF;
                int notif = (wParam.ToInt32() >> 16) & 0xFFFF;
                // Click or double-click on a tile's header bar (lookup by HWND, immune to tile removal)!
                MacTileSession hdrTile;
                if (lParam != IntPtr.Zero && _tileByHeader.TryGetValue(lParam, out hdrTile))
                {
                    SelectTile(hdrTile);
                    if (notif == 1) ActivateTile(hdrTile);
                    return IntPtr.Zero;
                }
                // Double-click on an empty slot -> open manual Add Mac dialog
                if (id >= IDC_EMPTY_BASE && id < IDC_EMPTY_BASE + MaxTiles && notif == 1)
                {
                    ShowAddMacDialog();
                    return IntPtr.Zero;
                }
                HandleWallMenuCommand(hWnd, id);
                return IntPtr.Zero;
            }

            case WM_CLOSE:
                ExitApplication(hWnd);
                return IntPtr.Zero;

            case WM_DESTROY:
                RemoveClipboardFormatListener(hWnd);
                return IntPtr.Zero;
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void ExitApplication(IntPtr hWnd, byte hostByeReason = 1)
    {
        DestroyFsBar(ref _wallFsBar);
        WinHostEngine.Stop(hostByeReason);
        WinHostSpeaker.RestoreAll();
        StopManagedEasyTier();
        KillTimer(hWnd, new IntPtr(1));
        KillTimer(hWnd, new IntPtr(2));
        KillTimer(hWnd, new IntPtr(3));
        KillTimer(hWnd, new IntPtr(4));
        CloseAllTiles();
        PostQuitMessage(0);
    }

    private static void ToggleLocalHost()
    {
        _hostAllowed = !_hostAllowed;
        if (_hostAllowed)
        {
            if (string.IsNullOrEmpty(_savedHostPin)) { _savedHostPin = WinHostEngine.GenerateUniquePin(); SaveSettings(); }
            WinHostEngine.Start(_savedHostPin);
        }
        else
        {
            WinHostEngine.Stop();
        }
        ApplyAutoPausePolicy();
        RefreshWallMenu();
        UpdateWallTitle();
    }

    private static void HandleWallMenuCommand(IntPtr hWnd, int id)
    {
        if (id == IDM_GRID_AUTO) { _gridLayoutMode = 0; LayoutWall(); RefreshWallMenu(); }
        else if (id == IDM_GRID_2X2) { _gridLayoutMode = 1; LayoutWall(); RefreshWallMenu(); }
        else if (id == IDM_GRID_3X3) { _gridLayoutMode = 2; LayoutWall(); RefreshWallMenu(); }
        else if (id == IDM_ADD_MAC) ShowAddMacDialog();
        else if (id == IDM_REFRESH_ALL) { StartLanDiscovery(); if (_wanHubMode) StartWanPeerRefresh(); else ShowAddMacDialog(); }
        else if (id == IDM_REMOVE_SEL && _selectedTile != null) ForgetDevice(_selectedTile);
        else if (id == IDM_DOCK_ALL) DockAllPopouts();
        else if (id == IDM_DISCONN_ALL) DisconnectAllTiles();
        else if (id == IDM_TOGGLE_HOST) ToggleLocalHost();
        else if (id == IDM_HOST_STATUS)
        {
            // Clicking red badge while controlled kicks ONLY the current remote controller (keeps Host ready!)
            if (WinHostEngine.IsBeingControlled)
            {
                WinHostEngine.DisconnectActiveSession();
                RefreshWallMenu();
                UpdateWallTitle();
            }
            else ToggleLocalHost();
        }
        else if (id == IDM_EDIT_HOST_PIN || id == IDM_HOST_PIN_BTN) ShowHostPinDialog();
        else if (id == IDM_EXIT_ALL) ExitApplication(hWnd);
        else if (id == IDM_TOGGLE_ZOOM)
        {
            if (_selectedTile != null) ActivateTile(_selectedTile);
            else ShowAddMacDialog();
        }
        else if (id == IDM_CTX_ZOOM && _selectedTile != null) ActivateTile(_selectedTile);
        else if (id == IDM_CTX_DOCK && _selectedTile != null) DockTileBackToWall(_selectedTile);
        else if (id == IDM_CTX_FORGETPIN && _selectedTile != null)
        {
            ClearTrustedPin(_selectedTile.Key, _selectedTile.Name);
            if (!_selectedTile.Connected && !_selectedTile.Connecting) ShowConnectPinDialog(_selectedTile);
        }
        else if (id == IDM_CTX_DISCONN && _selectedTile != null)
        {
            if (_selectedTile.IsPoppedOut) DockTileBackToWall(_selectedTile);
            _selectedTile.DisconnectToStandby();
        }
        else if (id == IDM_CTX_REMOVE && _selectedTile != null) ForgetDevice(_selectedTile);
        else if (id == IDM_FULLSCREEN) ToggleFullscreen(hWnd);
        else if (id == IDM_CHECK_UPDATE) HandleCheckUpdateClick(hWnd);
        else if (id == IDM_AUDIO_PLAY) TogglePlayRemoteSound();
        else if (id == IDM_AUDIO_MUTE) ToggleMuteRemoteSpeaker();
        else HandleTileCommand(hWnd, id, _selectedTile);
    }

    private static void TogglePlayRemoteSound()
    {
        _playRemoteSound = !_playRemoteSound;
        SaveSettings();
        UpdateAllTileAudio();
        RefreshWallMenu();
    }

    private static void ToggleMuteRemoteSpeaker()
    {
        _muteRemoteSpeaker = !_muteRemoteSpeaker;
        SaveSettings();
        UpdateAllTileAudio();
        RefreshWallMenu();
    }

    private static void HandleTileCommand(IntPtr ownerHwnd, int id, MacTileSession t)
    {
        if (HandleFeatureCommand(ownerHwnd, id, t) || t == null) return;
        if (id == IDM_POP_DOCK) { DockTileBackToWall(t); return; }
        if (id == IDM_POP_FULL) { TogglePopoutFullscreen(t); return; }
        if (id == IDM_AUDIO_PLAY) { TogglePlayRemoteSound(); return; }
        if (id == IDM_AUDIO_MUTE) { ToggleMuteRemoteSpeaker(); return; }
        if (id == IDM_PRIVACY_TOGGLE) { t.TogglePrivacyShield(); return; }
        if (id == IDM_REFRESH_FRAME) { t.SendPacket(PKT_REQ_KEYFRAME, null); return; }
        if (!t.Connected) return;

        if (id == IDM_QUAL_AUTO) { t.PreferredQuality = 0; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_QUAL_NATIVE) { t.PreferredQuality = 6; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_QUAL_2560) { t.PreferredQuality = 5; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_QUAL_1920) { t.PreferredQuality = 1; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_QUAL_1600) { t.PreferredQuality = 2; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_QUAL_1280) { t.PreferredQuality = 3; if (t.IsPoppedOut) t.SendQuality(); RefreshWallMenu(); }
        else if (id == IDM_DISP_NEXT) t.SendSetConfig(0x03, 0);
        else if (id == IDM_DISP_REFRESH) t.SendSetConfig(0x05, 0);
        else if (id == IDM_SPACE_PREV) t.SendSetConfig(0x04, 0);
        else if (id == IDM_SPACE_NEXT) t.SendSetConfig(0x04, 1);
        else if (id == IDM_SPACE_MC) t.SendDesktopAction(2);
        else if (id == IDM_SPACE_EXPOSE) t.SendDesktopAction(3);
        else if (id == IDM_SPACE_DESKTOP) t.SendDesktopAction(4);
        else if (id == IDM_SPACE_APPS) t.SendDesktopAction(5);
        else if (id == IDM_ACT_IME) t.SendSetConfig(0x07, 2);
        else if (id == IDM_ACT_CLIP) ForceSyncLocalClipboardToTile(t);
        else if (id == IDM_ACT_TASKMGR) t.SendSetConfig(0x07, 1);
        else if (id == IDM_ACT_LOCK)
        {
            if (MessageBox(ownerHwnd, "确定要锁定远程设备「" + t.Name + "」的屏幕吗？", AppTitle, 0x0124) == 6)
                t.SendSetConfig(0x07, 0);
        }
        else if (id >= IDM_DISP_BASE && id < IDM_DISP_BASE + 8) t.SendSetConfig(0x02, (byte)(id - IDM_DISP_BASE));
    }

    // Child Video Viewport WndProc (handles Grid click/dblclick AND independent Big-Screen interactive input!)
    private static IntPtr TileWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession tile;
        if (!_tileByHwnd.TryGetValue(hWnd, out tile)) return DefWindowProc(hWnd, msg, wParam, lParam);

        switch (msg)
        {
            case WM_SETCURSOR:
                SetCursor(!tile.IsPoppedOut ? _hCurHand : _hCurArrow);
                return new IntPtr(1);

            case WM_CAPTURECHANGED:
            case WM_KILLFOCUS:
                if (tile.IsPoppedOut) tile.ReleaseModifiers();
                return IntPtr.Zero;

            case WM_LBUTTONDBLCLK:
                if (!tile.IsPoppedOut)
                {
                    ActivateTile(tile);
                    return IntPtr.Zero;
                }
                if (GetFocus() != hWnd) SetFocus(hWnd);
                tile.SendMouseBtn(0, true, lParam);
                SetCapture(hWnd);
                return IntPtr.Zero;

            case WM_LBUTTONDOWN:
                if (!tile.IsPoppedOut)
                {
                    SelectTile(tile);
                    SetFocus(_hWallWnd);
                    return IntPtr.Zero;
                }
                if (GetFocus() != hWnd) SetFocus(hWnd);
                tile.SendMouseBtn(0, true, lParam);
                SetCapture(hWnd);
                return IntPtr.Zero;

            case WM_LBUTTONUP:
                if (tile.IsPoppedOut) { tile.SendMouseBtn(0, false, lParam); ReleaseCapture(); }
                return IntPtr.Zero;

            case WM_RBUTTONDOWN:
                if (!tile.IsPoppedOut)
                {
                    SelectTile(tile);
                    ShowTileContextMenu(tile);
                    return IntPtr.Zero;
                }
                if (GetFocus() != hWnd) SetFocus(hWnd);
                tile.SendMouseBtn(1, true, lParam);
                SetCapture(hWnd);
                return IntPtr.Zero;

            case WM_RBUTTONUP:
                if (tile.IsPoppedOut) { tile.SendMouseBtn(1, false, lParam); ReleaseCapture(); }
                return IntPtr.Zero;

            case WM_MBUTTONDOWN:
                if (tile.IsPoppedOut) { if (GetFocus() != hWnd) SetFocus(hWnd); tile.SendMouseBtn(2, true, lParam); SetCapture(hWnd); }
                return IntPtr.Zero;

            case WM_MBUTTONUP:
                if (tile.IsPoppedOut) { tile.SendMouseBtn(2, false, lParam); ReleaseCapture(); }
                return IntPtr.Zero;

            case WM_MOUSEMOVE:
                if (tile.IsPoppedOut && tile.PopoutFocused) tile.SendMouseMove(lParam);
                return IntPtr.Zero;

            case WM_MOUSEWHEEL:
                if (tile.IsPoppedOut)
                {
                    short delta = unchecked((short)((wParam.ToInt64() >> 16) & 0xFFFF));
                    // Windows reports a pinch as Ctrl and the wheel, although nobody holds the key.
                    if ((wParam.ToInt64() & 0x0008) != 0 && !IsKeyHeld(0x11))
                    {
                        tile.SendPinch(delta);
                        SetTimer(hWnd, new IntPtr(PINCH_TIMER), 200, IntPtr.Zero); // It does not say when it is over.
                    }
                    else tile.SendWheel(delta, 0);
                }
                return IntPtr.Zero;

            case WM_INPUTLANGCHANGEREQUEST: // Alt+Shift or Ctrl+Shift. The keys themselves are on their way to the remote.
                if (!_forwardShortcuts || !tile.IsPoppedOut || !tile.Connected || !tile.PopoutFocused) break;
                if (!tile.IsWindowsHost) tile.SendSetConfig(0x07, 2); // macOS does not know them.
                return IntPtr.Zero;

            case WM_TIMER:
                if (wParam.ToInt64() != PINCH_TIMER) break;
                KillTimer(hWnd, wParam);
                tile.EndPinch();
                return IntPtr.Zero;

            case WM_MOUSEHWHEEL:
                if (tile.IsPoppedOut) tile.SendWheel(0, (short)((wParam.ToInt64() >> 16) & 0xFFFF));
                return IntPtr.Zero;

            case WM_KEYDOWN:
            case WM_SYSKEYDOWN:
                if (tile.IsPoppedOut)
                {
                    ushort vk = (ushort)(wParam.ToInt32() & 0xFFFF);
                    ushort scan = (ushort)((lParam.ToInt64() >> 16) & 0xFF);
                    bool ext = ((lParam.ToInt64() >> 24) & 1) != 0;
                    if (vk == 0xE5) vk = (ushort)MapVirtualKey(scan, 1);
                    if (vk == 0) return IntPtr.Zero;

                    bool ctrl = IsKeyHeld(0x11);
                    bool alt = IsKeyHeld(0x12);
                    if (ctrl && alt)
                    {
                        if (vk == 0x26 || vk == 0x28) // Ctrl+Alt+Up / Down -> Mission Control / App Expose
                        {
                            if (((lParam.ToInt64() >> 30) & 1) == 0) { tile.ReleaseModifiers(); tile.SendDesktopAction((byte)(vk == 0x26 ? 2 : 3)); }
                            return IntPtr.Zero;
                        }
                        if (vk == 0x47) { DockTileBackToWall(tile); return IntPtr.Zero; } // Ctrl+Alt+G -> Dock THIS Big Screen back to Grid!
                        if (vk == 0x46) { tile.ReleaseModifiers(); TogglePopoutFullscreen(tile); return IntPtr.Zero; }
                        if (vk == 0x1B && tile.PopoutFullscreen) { tile.ReleaseModifiers(); TogglePopoutFullscreen(tile); return IntPtr.Zero; }
                        if (vk == 0x30) { tile.ReleaseModifiers(); tile.PreferredQuality = 0; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x31) { tile.ReleaseModifiers(); tile.PreferredQuality = 1; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x32) { tile.ReleaseModifiers(); tile.PreferredQuality = 2; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x33) { tile.ReleaseModifiers(); tile.PreferredQuality = 3; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x35 && tile.HostSharp) { tile.ReleaseModifiers(); tile.PreferredQuality = 5; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x36 && tile.HostSharp) { tile.ReleaseModifiers(); tile.PreferredQuality = 6; tile.SendQuality(); RefreshWallMenu(); return IntPtr.Zero; }
                        if (vk == 0x53 && tile.IsEncrypted) { tile.ReleaseModifiers(); TogglePlayRemoteSound(); return IntPtr.Zero; }
                        if (vk == 0x55 && tile.IsEncrypted) { tile.ReleaseModifiers(); ToggleMuteRemoteSpeaker(); return IntPtr.Zero; }
                        if (vk == 0x50) { tile.ReleaseModifiers(); tile.TogglePrivacyShield(); return IntPtr.Zero; } // Ctrl+Alt+P -> Toggle Remote Privacy Shield!
                        if (vk == 0x4D) { tile.ReleaseModifiers(); tile.SendSetConfig(0x03, 0); return IntPtr.Zero; }
                        if (vk == 0xDB) { tile.ReleaseModifiers(); tile.SendSetConfig(0x04, 0); return IntPtr.Zero; }
                        if (vk == 0xDD) { tile.ReleaseModifiers(); tile.SendSetConfig(0x04, 1); return IntPtr.Zero; }
                        if (vk == 0x52) { tile.ReleaseModifiers(); tile.SendPacket(PKT_REQ_KEYFRAME, null); return IntPtr.Zero; }
                        if (vk == 0x20) { tile.ReleaseModifiers(); tile.SendSetConfig(0x07, 2); return IntPtr.Zero; } // Ctrl+Alt+Space -> Switch Remote IME!
                    }
                    // Hold Ctrl+V briefly if copied files/image are still arriving on remote machine
                    if (ctrl && !alt && vk == 0x56 && tile.PasteWhenDelivered()) return IntPtr.Zero;
                    if (vk != 0x10 && vk != 0x11 && vk != 0x12 && vk != 0x5B && vk != 0x5C) tile.ForgetPaste();
                    tile.SendKey(vk, scan, true, ext);
                }
                return IntPtr.Zero;

            case WM_KEYUP:
            case WM_SYSKEYUP:
                if (tile.IsPoppedOut)
                {
                    ushort vk = (ushort)(wParam.ToInt32() & 0xFFFF);
                    ushort scan = (ushort)((lParam.ToInt64() >> 16) & 0xFF);
                    bool ext = ((lParam.ToInt64() >> 24) & 1) != 0;
                    if (vk == 0xE5) vk = (ushort)MapVirtualKey(scan, 1);
                    if (vk == 0) return IntPtr.Zero;
                    tile.SendKey(vk, scan, false, ext);
                }
                return IntPtr.Zero;

            case WM_ERASEBKGND:
                return new IntPtr(1);

            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (!tile.Connected && hdc != IntPtr.Zero)
                {
                    RECT cr; GetClientRect(hWnd, out cr);
                    int w = Math.Max(1, cr.Right - cr.Left), h = Math.Max(1, cr.Bottom - cr.Top);
                    IntPtr memDc = CreateCompatibleDC(hdc);
                    IntPtr memBmp = CreateCompatibleBitmap(hdc, w, h);
                    IntPtr oldBmp = SelectObject(memDc, memBmp);
                    try
                    {
                        bool sel = (tile == _selectedTile);
                        IntPtr bg = CreateSolidBrush(Rgb(13, 18, 28));
                        FillRect(memDc, ref cr, bg);
                        DeleteObject(bg);

                        int pad = Math.Min(14, Math.Min(w, h) / 10);
                        FillRoundPill(memDc, pad, pad, w - pad, h - pad, 12, Rgb(17, 23, 35), sel ? Rgb(0, 120, 165) : Rgb(26, 36, 54), 1);
                        DrawTechCorners(memDc, pad + 6, pad + 6, w - pad - 7, h - pad - 7, 14, sel ? Rgb(0, 210, 255) : Rgb(36, 52, 76), 2);
                        SetBkMode(memDc, 1);
                        IntPtr oldTagF = SelectObject(memDc, _hFontMono);
                        SetTextColor(memDc, sel ? Rgb(0, 195, 240) : Rgb(54, 74, 102));
                        RECT nodeR = new RECT { Left = pad + 18, Top = pad + 10, Right = w - pad - 18, Bottom = pad + 28 };
                        DrawText(memDc, tile.Connecting ? "NODE // LINKING" : "NODE // STANDBY", -1, ref nodeR, 0x0024);
                        SelectObject(memDc, oldTagF);

                        IntPtr bPen = CreatePen(0, sel ? 2 : 1, sel ? Rgb(0, 210, 255) : Rgb(30, 42, 63));
                        IntPtr oldBP = SelectObject(memDc, bPen);
                        POINT pt;
                        MoveToEx(memDc, 0, 0, out pt); LineTo(memDc, 0, h - 1); LineTo(memDc, w - 1, h - 1); LineTo(memDc, w - 1, 0);
                        SelectObject(memDc, oldBP); DeleteObject(bPen);

                        int cx = w / 2, cy = h / 2 - 22;
                        DrawMonitorGlyph(memDc, cx, cy - 18, tile.Connecting, sel);

                        SetBkMode(memDc, 1);
                        IntPtr oldF = SelectObject(memDc, _hFontTitle);
                        SetTextColor(memDc, Rgb(240, 246, 255));
                        RECT rName = new RECT { Left = pad + 12, Top = cy + 12, Right = w - pad - 12, Bottom = cy + 38 };
                        DrawText(memDc, tile.Name, -1, ref rName, 0x00008025);

                        SelectObject(memDc, _hFontMono);
                        SetTextColor(memDc, Rgb(124, 148, 178));
                        string subLine = tile.Host + (!string.IsNullOrEmpty(tile.RouteInfo) ? ("  ·  " + tile.RouteInfo) : "");
                        RECT rSub = new RECT { Left = pad + 12, Top = cy + 40, Right = w - pad - 12, Bottom = cy + 60 };
                        DrawText(memDc, subLine, -1, ref rSub, 0x00008025);

                        bool hasSaved = !string.IsNullOrEmpty(LoadTrustedPin(tile.Key, tile.Name));
                        bool isErr = tile.StatusText.IndexOf("失败") >= 0 || tile.StatusText.IndexOf("拦截") >= 0 || tile.StatusText.IndexOf("失效") >= 0;
                        string pillTxt = tile.Connecting ? "◌ 正在建立加密视频通道..."
                            : (isErr ? tile.StatusText : tile.IsOffline ? "○ 离线 · 双击仍可尝试连接" : (hasSaved ? "⚡ 双击直连（已记住安全密码）" : "🔑 双击输入密码连接"));
                        uint pFill = isErr ? Rgb(54, 18, 28) : (tile.Connecting || hasSaved ? Rgb(12, 42, 62) : Rgb(22, 31, 46));
                        uint pBdr = isErr ? Rgb(244, 63, 94) : (tile.Connecting || hasSaved ? Rgb(0, 195, 240) : Rgb(52, 70, 96));
                        uint pTxt = isErr ? Rgb(253, 164, 175) : (tile.Connecting || hasSaved ? Rgb(125, 224, 255) : Rgb(190, 206, 226));
                        int pw = Math.Min(w - pad * 2 - 24, MeasureTextWidth(memDc, _hFontSmall, pillTxt) + 28);
                        int pl = cx - pw / 2, ptTop = cy + 68;
                        if (ptTop + 26 < h - pad)
                        {
                            FillRoundPill(memDc, pl, ptTop, pl + pw, ptTop + 26, 13, pFill, pBdr, 1);
                            SelectObject(memDc, _hFontSmall);
                            SetTextColor(memDc, pTxt);
                            RECT pr = new RECT { Left = pl + 8, Top = ptTop, Right = pl + pw - 8, Bottom = ptTop + 26 };
                            DrawText(memDc, pillTxt, -1, ref pr, 0x00008025);
                        }

                        SelectObject(memDc, oldF);
                        BitBlt(hdc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020u);
                    }
                    finally { SelectObject(memDc, oldBmp); DeleteObject(memBmp); DeleteDC(memDc); }
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void ShowTileContextMenu(MacTileSession tile)
    {
        IntPtr hMenu = CreatePopupMenu();
        if (tile.Connected)
        {
            if (tile.IsPoppedOut)
            {
                AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_ZOOM), "📺 置顶大屏窗口 " + tile.Name + " (双击/Enter)");
                AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_DOCK), "⊞ 缩回监控宫格");
            }
            else
            {
                AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_ZOOM), "📺 打开独立大屏操控 " + tile.Name + " (双击/Enter)");
            }
            AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_DISCONN), "⏏ 断开连接（回到在线待连）");
        }
        else if (tile.Connecting)
        {
            AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_DISCONN), tile.Reconnecting ? "⏏ 停止自动重连" : "⏏ 取消连接");
        }
        else
        {
            bool hasSaved = !string.IsNullOrEmpty(LoadTrustedPin(tile.Key, tile.Name));
            AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_ZOOM), hasSaved ? ("⚡ 使用已记住密码连接 " + tile.Name) : ("🔑 输入密码连接 " + tile.Name + " (双击/Enter)"));
            if (tile.UseSocks5) AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_RELAY), tile.RelayOnly ? "↩ 改用自动线路连接" : "🌐 改用公网中继连接（不走局域网）");
            AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_FORGETPIN), hasSaved ? "🔑 重新输入 / 清除记住的密码..." : "🔑 手动输入连接密码...");
        }
        AppendMenu(hMenu, 0x0800, IntPtr.Zero, null);
        AppendMenu(hMenu, 0x0000, new IntPtr(IDM_CTX_REMOVE), "✕ 从监控墙移除此设备");
        POINT pt;
        GetCursorPos(out pt);
        SetForegroundWindow(_hWallWnd);
        TrackPopupMenu(hMenu, 0x0002, pt.X, pt.Y, 0, _hWallWnd, IntPtr.Zero);
        DestroyMenu(hMenu);
    }

    private static void ShowConnectPinDialog(MacTileSession tile) { ShowConnectPinDialog(tile, false); }

    private static void ShowConnectPinDialog(MacTileSession tile, bool expiredSaved)
    {
        _pinDlgTile = tile;
        EnsurePinDialog();
        SetWindowText(_hPinDlg, "密码验证 - 连接到 " + tile.Name);
        SetWindowText(_hPinTitle, expiredSaved
            ? ("已记住的密码已失效，请输入「" + tile.Name + "」最新密码：")
            : ("请输入「" + tile.Name + " (" + tile.Host + ")」屏幕顶栏显示的密码："));
        SetWindowText(_hPinEdit, "");
        SetWindowText(_hPinOk, "立即连接 (Enter)");
        ShowWindow(_hPinRandom, 0);
        ShowWindow(_hPinCopy, 0);
        ShowWindow(_hPinSave, 5);
        SendMessage(_hPinSave, 0x00F1, new IntPtr(1), IntPtr.Zero); // Remember trusted device PIN by default
        // Default visible (so user never blind-typos; can uncheck to mask with *)
        SendMessage(_hPinShow, 0x00F1, new IntPtr(1), IntPtr.Zero);
        SendMessage(_hPinEdit, 0x00CC, IntPtr.Zero, IntPtr.Zero);
        InvalidateRect(_hPinEdit, IntPtr.Zero, true);
        ShowWindow(_hPinDlg, 5);
        SetForegroundWindow(_hPinDlg);
        SetFocus(_hPinEdit);
    }

    private static void ShowHostPinDialog()
    {
        _pinDlgTile = null;
        EnsurePinDialog();
        SetWindowText(_hPinDlg, "本机专属被控密码");
        string addrInfo = "局域网: " + _myLocalIp + (!string.IsNullOrEmpty(_myWanIp) ? (" | 公网: " + _myWanIp) : "");
        SetWindowText(_hPinTitle, Environment.MachineName + "（" + addrInfo + "）被控密码：");
        SetWindowText(_hPinEdit, WinHostEngine.CurrentPin);
        SetWindowText(_hPinOk, "保存本机密码 (Enter)");
        SetWindowText(_hPinCopy, "📋 复制密码");
        InvalidateRect(_hPinOk, IntPtr.Zero, false);
        InvalidateRect(_hPinCopy, IntPtr.Zero, false);
        ShowWindow(_hPinRandom, 5);
        ShowWindow(_hPinCopy, 5);
        ShowWindow(_hPinSave, 0);
        SendMessage(_hPinShow, 0x00F1, new IntPtr(1), IntPtr.Zero);
        SendMessage(_hPinEdit, 0x00CC, IntPtr.Zero, IntPtr.Zero);
        InvalidateRect(_hPinEdit, IntPtr.Zero, true);
        ShowWindow(_hPinDlg, 5);
        SetForegroundWindow(_hPinDlg);
        SetFocus(_hPinEdit);
    }

    private static void EnsurePinDialog()
    {
        if (_hPinDlg != IntPtr.Zero && IsWindow(_hPinDlg)) return;
        RECT wa;
        SystemParametersInfo(0x0030, 0, out wa, 0);
        int w = 446, h = 204;
        int x = (wa.Left + wa.Right - w) / 2;
        int y = (wa.Top + wa.Bottom - h) / 2;

        _hPinDlg = CreateWindowEx(0, "LanMacPinDlgClass", "连接密码",
            0x00CA0000, x, y, w, h, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);
        EnableDarkTitleBar(_hPinDlg);
        ApplyWindowIcons(_hPinDlg);

        _hPinTitle = CreateWindowEx(0, "STATIC", "请输入连接密码：", 0x50000000, 18, 16, 404, 22, _hPinDlg, new IntPtr(IDC_PIN_TITLE), _hInst, IntPtr.Zero);
        SendMessage(_hPinTitle, WM_SETFONT, _hFont, new IntPtr(1));

        _hPinEdit = CreateWindowEx(0x00000200, "EDIT", "", 0x50010080, // ES_AUTOHSCROLL (IME disabled below!)
            18, 46, 404, 28, _hPinDlg, new IntPtr(IDC_PIN_EDIT), _hInst, IntPtr.Zero);
        SendMessage(_hPinEdit, WM_SETFONT, _hFont, new IntPtr(1));
        ImmAssociateContext(_hPinEdit, IntPtr.Zero); // Force pure ASCII input even when Windows is in Chinese IME!

        _hPinShow = CreateWindowEx(0, "BUTTON", "显示密码", 0x50010003, 18, 84, 86, 22, _hPinDlg, new IntPtr(IDC_PIN_SHOW), _hInst, IntPtr.Zero);
        SendMessage(_hPinShow, WM_SETFONT, _hFont, new IntPtr(1));

        _hPinSave = CreateWindowEx(0, "BUTTON", "记住此设备密码（下次双击免重输）", 0x50010003, 114, 84, 308, 22, _hPinDlg, new IntPtr(IDC_PIN_SAVE), _hInst, IntPtr.Zero);
        SendMessage(_hPinSave, WM_SETFONT, _hFont, new IntPtr(1));

        _hPinCopy = CreateWindowEx(0, "BUTTON", "📋 复制密码", 0x5001000B, 146, 80, 118, 28, _hPinDlg, new IntPtr(IDC_PIN_COPY), _hInst, IntPtr.Zero);
        SendMessage(_hPinCopy, WM_SETFONT, _hFontBold, new IntPtr(1));

        _hPinRandom = CreateWindowEx(0, "BUTTON", "🎲 随机换新密码", 0x5001000B, 272, 80, 150, 28, _hPinDlg, new IntPtr(IDC_PIN_RANDOM), _hInst, IntPtr.Zero);
        SendMessage(_hPinRandom, WM_SETFONT, _hFontBold, new IntPtr(1));

        _hPinOk = CreateWindowEx(0, "BUTTON", "确定 (Enter)", 0x5001000B, 18, 120, 286, 34, _hPinDlg, new IntPtr(IDC_PIN_OK), _hInst, IntPtr.Zero);
        SendMessage(_hPinOk, WM_SETFONT, _hFontBold, new IntPtr(1));

        IntPtr bCancel = CreateWindowEx(0, "BUTTON", "取消 (Esc)", 0x5001000B, 314, 120, 108, 34, _hPinDlg, new IntPtr(IDC_PIN_CANCEL), _hInst, IntPtr.Zero);
        SendMessage(bCancel, WM_SETFONT, _hFontBold, new IntPtr(1));
    }

    private static void HandleOwnerDrawButton(IntPtr lParam)
    {
        if (lParam == IntPtr.Zero) return;
        DRAWITEMSTRUCT dis = (DRAWITEMSTRUCT)Marshal.PtrToStructure(lParam, typeof(DRAWITEMSTRUCT));
        if (dis.hDC == IntPtr.Zero) return;
        int id = (int)dis.CtlID;
        bool pressed = (dis.itemState & 0x0001u) != 0;
        bool focused = (dis.itemState & 0x0010u) != 0;
        bool primary = (id == IDC_PIN_OK || id == IDC_ADD_OK || id == IDC_MESH_OK);

        // Erase button background cleanly to match dark obsidian dialog canvas
        RECT r = dis.rcItem;
        FillRect(dis.hDC, ref r, _hDlgBrush);

        uint fillCol = primary
            ? (pressed ? Rgb(0, 102, 146) : Rgb(0, 134, 186))
            : (pressed ? Rgb(30, 44, 66) : Rgb(22, 31, 47));
        uint bdrCol = primary
            ? (focused ? Rgb(125, 232, 255) : Rgb(0, 212, 255))
            : (focused ? Rgb(0, 195, 240) : Rgb(48, 66, 94));
        uint txtCol = primary ? Rgb(255, 255, 255) : Rgb(220, 232, 246);

        FillRoundPill(dis.hDC, r.Left + 1, r.Top + 1, r.Right - 1, r.Bottom - 1, 10, fillCol, bdrCol, 1);
        SetBkMode(dis.hDC, 1);
        IntPtr oldF = SelectObject(dis.hDC, _hFontBold);
        SetTextColor(dis.hDC, txtCol);
        string txt = GetCtrlText(dis.hwndItem);
        RECT tr = r;
        if (pressed) { tr.Left += 1; tr.Top += 1; }
        DrawText(dis.hDC, txt, -1, ref tr, 0x0025);
        SelectObject(dis.hDC, oldF);
    }

    private static IntPtr PinDlgWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case WM_DRAWITEM:
                HandleOwnerDrawButton(lParam);
                return new IntPtr(1);

            case WM_CTLCOLORSTATIC:
                SetTextColor(wParam, Rgb(226, 232, 240));
                SetBkColor(wParam, Rgb(17, 22, 33));
                return _hDlgBrush;

            case WM_CTLCOLOREDIT:
                SetTextColor(wParam, Rgb(125, 224, 255));
                SetBkColor(wParam, Rgb(24, 33, 49));
                return _hEditBrush;

            case WM_COMMAND:
            {
                int id = wParam.ToInt32() & 0xFFFF;
                if (id == IDC_PIN_SHOW)
                {
                    bool show = SendMessage(_hPinShow, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt32() == 1;
                    SendMessage(_hPinEdit, 0x00CC, show ? IntPtr.Zero : new IntPtr('*'), IntPtr.Zero);
                    InvalidateRect(_hPinEdit, IntPtr.Zero, true);
                }
                else if (id == IDC_PIN_COPY)
                {
                    string cur = GetCtrlText(_hPinEdit).Trim();
                    if (!string.IsNullOrEmpty(cur))
                    {
                        SetWindowsClipboardText(hWnd, cur);
                        SetWindowText(_hPinCopy, "✓ 已复制!");
                        InvalidateRect(_hPinCopy, IntPtr.Zero, false);
                    }
                }
                else if (id == IDC_PIN_RANDOM)
                {
                    SetWindowText(_hPinEdit, WinHostEngine.GenerateUniquePin());
                    SetWindowText(_hPinCopy, "📋 复制密码");
                    InvalidateRect(_hPinCopy, IntPtr.Zero, false);
                    SetFocus(_hPinEdit);
                }
                else if (id == IDC_PIN_OK)
                {
                    string pin = GetCtrlText(_hPinEdit).Trim();
                    if (string.IsNullOrEmpty(pin)) { SetFocus(_hPinEdit); return IntPtr.Zero; }
                    if (_pinDlgTile != null)
                    {
                        MacTileSession target = _pinDlgTile;
                        bool savePin = SendMessage(_hPinSave, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt32() == 1;
                        _pinDlgTile = null;
                        ShowWindow(hWnd, 0);
                        SetForegroundWindow(_hWallWnd);
                        target.PinToRemember = savePin ? pin : null;
                        target.ConnectWithPin(pin, false);
                    }
                    else
                    {
                        _savedHostPin = pin;
                        WinHostEngine.UpdatePin(pin);
                        SaveSettings();
                        ShowWindow(hWnd, 0);
                        SetForegroundWindow(_hWallWnd);
                        RefreshWallMenu();
                        UpdateWallTitle();
                    }
                }
                else if (id == IDC_PIN_CANCEL)
                {
                    ShowWindow(hWnd, 0);
                    SetForegroundWindow(_hWallWnd);
                }
                return IntPtr.Zero;
            }

            case WM_CLOSE:
                ShowWindow(hWnd, 0);
                SetForegroundWindow(_hWallWnd);
                return IntPtr.Zero;
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private static void ToggleFullscreen(IntPtr hWnd)
    {
        uint style = (uint)GetWindowLong(hWnd, -16);
        if (!_isFullscreen)
        {
            _savedPlacement.length = Marshal.SizeOf(_savedPlacement);
            GetWindowPlacement(hWnd, ref _savedPlacement);
            MONITORINFO mi = new MONITORINFO { cbSize = Marshal.SizeOf(typeof(MONITORINFO)) };
            if (GetMonitorInfo(MonitorFromWindow(hWnd, 1), ref mi))
            {
                // Use HWND_TOP (not HWND_TOPMOST) + auto-hide floating exit pill + SetFocus(_hWallWnd) so Esc/F11/mouse ALWAYS exit cleanly!
                SetWindowLong(hWnd, -16, (int)(style & ~0x00CF0000u));
                SetWindowPos(hWnd, IntPtr.Zero, mi.rcMonitor.Left, mi.rcMonitor.Top,
                    mi.rcMonitor.Right - mi.rcMonitor.Left, mi.rcMonitor.Bottom - mi.rcMonitor.Top, 0x0020 | 0x0040);
                _isFullscreen = true;
                DestroyFsBar(ref _wallFsBar);
                _wallFsBar = CreateFsBar(hWnd, null, mi.rcMonitor);
            }
        }
        else
        {
            DestroyFsBar(ref _wallFsBar);
            SetWindowLong(hWnd, -16, (int)(style | 0x00CF0000u));
            SetWindowPlacement(hWnd, ref _savedPlacement);
            SetWindowPos(hWnd, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0020 | 0x0040);
            _isFullscreen = false;
        }
        LayoutWall();
        SetForegroundWindow(hWnd);
        SetFocus(hWnd);
    }
    #endregion

    #region Embedded Single-File EasyTier Runtime, WAN & LAN Discovery + Manual Add Dialog
    private static void KillOrphanEasyTier()
    {
        try
        {
            int ownPid = (_etProcess != null && !_etProcess.HasExited) ? _etProcess.Id : -1;
            foreach (Process p in Process.GetProcessesByName("easytier-core"))
            {
                try
                {
                    if (p.Id != ownPid) p.Kill();
                }
                catch { }
                finally { try { p.Dispose(); } catch { } }
            }
        }
        catch { }
    }

    private static string EnsureEmbeddedEasyTier()
    {
        lock (_etLock)
        {
            if (!string.IsNullOrEmpty(_etDir) && File.Exists(Path.Combine(_etDir, "easytier-core.exe")))
                return _etDir;

            Assembly asm = Assembly.GetExecutingAssembly();
            Stream res = asm.GetManifestResourceStream(EtBundleRes);
            if (res != null)
            {
                string cacheDir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    @"LanMac\et_v264");
                string stampPath = Path.Combine(cacheDir, "bundle_v264.ok");
                try
                {
                    if (File.Exists(stampPath) &&
                        File.Exists(Path.Combine(cacheDir, "easytier-core.exe")) &&
                        File.Exists(Path.Combine(cacheDir, "easytier-cli.exe")) &&
                        File.Exists(Path.Combine(cacheDir, "Packet.dll")) &&
                        File.Exists(Path.Combine(cacheDir, "wintun.dll")) &&
                        File.Exists(Path.Combine(cacheDir, "WinDivert64.sys")))
                    {
                        res.Dispose();
                        _etDir = cacheDir;
                        return _etDir;
                    }

                    Directory.CreateDirectory(cacheDir);
                    using (res)
                    using (GZipStream gz = new GZipStream(res, CompressionMode.Decompress))
                    using (BinaryReader br = new BinaryReader(gz, Encoding.UTF8))
                    {
                        int count = br.ReadInt32();
                        bool killedOrphans = false;
                        for (int i = 0; i < count; i++)
                        {
                            int nameLen = br.ReadInt32();
                            string fileName = Encoding.UTF8.GetString(br.ReadBytes(nameLen));
                            int dataLen = br.ReadInt32();
                            string outPath = Path.Combine(cacheDir, Path.GetFileName(fileName));

                            bool alreadyOk = false;
                            if (File.Exists(outPath))
                            {
                                try { alreadyOk = (new FileInfo(outPath).Length == dataLen); } catch { }
                            }
                            if (alreadyOk)
                            {
                                byte[] skipBuf = new byte[Math.Min(dataLen, 65536)];
                                int rem = dataLen;
                                while (rem > 0)
                                {
                                    int n = br.Read(skipBuf, 0, Math.Min(rem, skipBuf.Length));
                                    if (n <= 0) break;
                                    rem -= n;
                                }
                            }
                            else
                            {
                                if (!killedOrphans) { KillOrphanEasyTier(); Thread.Sleep(120); killedOrphans = true; }
                                byte[] cpBuf = new byte[65536];
                                using (FileStream outFs = File.Create(outPath))
                                {
                                    int rem = dataLen;
                                    while (rem > 0)
                                    {
                                        int n = br.Read(cpBuf, 0, Math.Min(rem, cpBuf.Length));
                                        if (n <= 0) break;
                                        outFs.Write(cpBuf, 0, n);
                                        rem -= n;
                                    }
                                }
                            }
                        }
                    }
                    File.WriteAllText(stampPath, "et_v264_ok");
                    _etDir = cacheDir;
                    TrimMemory();
                    return _etDir;
                }
                catch { }
            }

            // Fallback to local easytier\ subfolder next to EXE (for dev builds without embedded resource)
            string localDir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "easytier");
            if (File.Exists(Path.Combine(localDir, "easytier-core.exe")))
            {
                _etDir = localDir;
                return _etDir;
            }
            return "";
        }
    }

    private static string WriteEasyTierConfig(string dir, MeshIdentity mesh)
    {
        string tomlPath = Path.Combine(dir, "win_unified_wan.toml");
        string safeHost = (Environment.MachineName ?? "WinPC").Replace("\\", "").Replace("\"", "");
        StringBuilder sb = new StringBuilder();
        sb.AppendLine("hostname = \"" + safeHost + "\"");
        sb.AppendLine("dhcp = true");
        sb.AppendLine("listeners = [\"udp://0.0.0.0:0\", \"tcp://0.0.0.0:0\"]");
        sb.AppendLine("socks5_proxy = \"socks5://127.0.0.1:10880\"");
        // They tell the public address, which a direct way needs. The first two are always asked and one of the
        // others, and two have to answer. Addresses, as a proxy may make up what a name stands for.
        sb.AppendLine("stun_servers = [\"43.136.19.48:8000\", \"211.159.178.231:8489\", \"162.159.207.0:3478\", \"46.225.95.169:443\", \"111.206.174.3:3478\", \"106.12.251.193:3478\"]");
        sb.AppendLine();
        sb.AppendLine("[network_identity]");
        sb.AppendLine("network_name = \"" + mesh.Name + "\"");
        sb.AppendLine("network_secret = \"" + mesh.Secret + "\"");
        sb.AppendLine();
        // The virtual network card of a proxy accepts every TCP connection at once, also one that it
        // cannot make, and so gets ahead of the real one. With UDP only a server that answers counts.
        foreach (string server in new string[] { "43.228.79.100", "183.230.36.171", "47.103.35.100", "121.41.118.2" })
        {
            foreach (string protocol in new string[] { "tcp", "udp" })
            {
                sb.AppendLine("[[peer]]");
                sb.AppendLine("uri = \"" + protocol + "://" + server + ":11010\"");
                sb.AppendLine();
            }
        }
        sb.AppendLine("[flags]");
        sb.AppendLine("no_tun = true");
        sb.AppendLine("disable_p2p = " + (_relayOnly ? "true" : "false"));
        sb.AppendLine("use_smoltcp = true");
        sb.AppendLine("encryption_algorithm = \"aes-256-gcm\"");
        sb.AppendLine("latency_first = true");
        sb.AppendLine("private_mode = true");
        sb.AppendLine("bind_device = true");
        sb.AppendLine("accept_dns = false");
        sb.AppendLine("relay_network_whitelist = \"" + mesh.Name + "\"");
        File.WriteAllText(tomlPath, sb.ToString(), new UTF8Encoding(false));
        return tomlPath;
    }

    private static void StartManagedEasyTierAsync()
    {
        if (_mesh == null) return;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            StartManagedEasyTier();
            if (_running)
            {
                Thread.Sleep(900);
                if (_running) StartWanPeerRefresh();
            }
        });
    }

    private static void StartManagedEasyTier()
    {
        lock (_etLock)
        {
            MeshIdentity mesh = _mesh;
            if (!_running || mesh == null) return;
            try
            {
                if (_etProcess != null && !_etProcess.HasExited) return;
            }
            catch { }

            string dir = EnsureEmbeddedEasyTier();
            if (string.IsNullOrEmpty(dir)) return;
            string etCore = Path.Combine(dir, "easytier-core.exe");
            if (!File.Exists(etCore)) return;

            try
            {
                KillOrphanEasyTier();
                string tomlPath = WriteEasyTierConfig(dir, mesh);

                if (_hEtJob == IntPtr.Zero)
                {
                    _hEtJob = CreateJobObject(IntPtr.Zero, null);
                    if (_hEtJob != IntPtr.Zero)
                    {
                        JOBOBJECT_EXTENDED_LIMIT_INFORMATION jinfo = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
                        jinfo.BasicLimitInformation.LimitFlags = 0x00002000u; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                        SetInformationJobObject(_hEtJob, 9, ref jinfo, (uint)Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION)));
                    }
                }

                ProcessStartInfo psi = new ProcessStartInfo
                {
                    FileName = etCore,
                    Arguments = "-c \"" + tomlPath + "\" -r 127.0.0.1:15888 --tcp-whitelist 38900 --console-log-level off",
                    WorkingDirectory = dir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                _etProcess = Process.Start(psi);
                if (_etProcess != null && _hEtJob != IntPtr.Zero)
                {
                    AssignProcessToJobObject(_hEtJob, _etProcess.Handle);
                }
            }
            catch { }
        }
    }

    private static void StopManagedEasyTier()
    {
        lock (_etLock)
        {
            try
            {
                if (_etProcess != null)
                {
                    if (!_etProcess.HasExited) { _etProcess.Kill(); _etProcess.WaitForExit(3000); } // It holds its ports until it is gone.
                    _etProcess.Dispose();
                    _etProcess = null;
                }
            }
            catch { _etProcess = null; }
            if (_hEtJob != IntPtr.Zero)
            {
                try { CloseHandle(_hEtJob); } catch { }
                _hEtJob = IntPtr.Zero;
            }
        }
    }

    private static void StartWanPeerRefresh()
    {
        if (Interlocked.CompareExchange(ref _wanScanBusy, 1, 0) != 0) return;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try
            {
                int generation;
                lock (_peerLock)
                {
                    if (_mesh == null || _meshSwitching > 0) return; // The old one still answers.
                    generation = _meshGeneration;
                }
                string dir = EnsureEmbeddedEasyTier();
                if (string.IsNullOrEmpty(dir)) return;
                string cli = Path.Combine(dir, "easytier-cli.exe");
                if (!File.Exists(cli)) return;
                ProcessStartInfo psi = new ProcessStartInfo
                {
                    FileName = cli,
                    Arguments = "-p 127.0.0.1:15888 -o json peer",
                    WorkingDirectory = dir,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8
                };
                string json = "";
                bool cliOk = false;
                using (Process p = Process.Start(psi))
                {
                    json = p.StandardOutput.ReadToEnd();
                    if (p.WaitForExit(2000) && p.ExitCode == 0 && json.TrimStart().StartsWith("[")) cliOk = true;
                }
                if (!cliOk)
                {
                    lock (_peerLock)
                    {
                        if (generation != _meshGeneration) return;
                        _latestWanPeers = new List<DiscoveredPeer>();
                        _wanGatewayOnline = false;
                    }
                    if (++_wanFailStreak >= 2) TryHealEasyTierCore();
                    if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_WAN_PEERS, IntPtr.Zero, IntPtr.Zero);
                    return;
                }
                _wanFailStreak = 0;
                string myIp = "";
                List<DiscoveredPeer> found = new List<DiscoveredPeer>();
                foreach (Match m in Regex.Matches(json, @"\{[^{}]+\}"))
                {
                    string obj = m.Value;
                    string ip = ExtractJsonStr(obj, "ipv4");
                    string host = ExtractJsonStr(obj, "hostname");
                    string cost = ExtractJsonStr(obj, "cost");
                    string lat = ExtractJsonStr(obj, "lat_ms");
                    if (string.IsNullOrEmpty(ip)) continue;
                    int slash = ip.IndexOf('/');
                    if (slash > 0) ip = ip.Substring(0, slash);
                    if (cost == "Local") { myIp = ip; continue; }
                    if (string.IsNullOrEmpty(host)) host = "设备-" + ip;
                    found.Add(new DiscoveredPeer { Name = host, Ip = ip, Route = cost, Lat = lat });
                }
                // Until they have agreed on who has which address, some have the same.
                found = found.FindAll(p => p.Ip != myIp && found.FindAll(o => o.Ip == p.Ip).Count == 1);
                found.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));
                lock (_peerLock)
                {
                    if (generation != _meshGeneration) return;
                    _latestWanPeers = found;
                    _wanGatewayOnline = true;
                    if (myIp != "") _myWanIp = myIp;
                }
                if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_WAN_PEERS, IntPtr.Zero, IntPtr.Zero);
            }
            catch { }
            finally { Interlocked.Exchange(ref _wanScanBusy, 0); }
        });
    }

    // Auto-heal EasyTier tunnel if easytier-core exited unexpectedly (e.g. after laptop sleep/wake!)
    private static void TryHealEasyTierCore()
    {
        long now = Stopwatch.GetTimestamp();
        if ((now - _lastWanHealTick) < Stopwatch.Frequency * 12) return;
        _lastWanHealTick = now;
        try
        {
            if (Process.GetProcessesByName("easytier-core").Length > 0) return;
            StartManagedEasyTier();
        }
        catch { }
    }

    private static void SyncWanPeersToWall()
    {
        List<DiscoveredPeer> snap;
        lock (_peerLock) { snap = new List<DiscoveredPeer>(_latestWanPeers); }
        FollowMesh(snap);
        // One that is also on the local network is better reached there.
        HashSet<string> onlineIps = new HashSet<string>(), twins = new HashSet<string>();
        foreach (DiscoveredPeer p in snap)
        {
            string name = KnownDevices.MeshName(p.Name);
            if (snap.FindAll(o => KnownDevices.MeshName(o.Name) == name).Count == 1
                && _tiles.Exists(t => !t.UseSocks5 && t.IsOnline && KnownDevices.MeshName(t.Name) == name)) twins.Add(p.Ip);
        }
        foreach (DiscoveredPeer p in snap)
        {
            onlineIps.Add(p.Ip);
            bool shown = _tiles.Exists(t => t.Key == p.Ip);
            if (_removedDevices.Contains(p.Ip) || (!shown && twins.Contains(p.Ip))) continue;
            if (!shown) MakeRoomForFound();
            // STANDBY ONLY (autoConnect = false): show online card, connect ONLY when user manually enters password!
            AddOrGetTile(p.Ip, p.Name, "", true, p.Route + " " + p.Lat + "ms", false, false);
        }
        // Cleanly remove offline unconnected WAN standby cards so stale/closed machines vanish!
        List<MacTileSession> toRemove = new List<MacTileSession>();
        foreach (MacTileSession t in _tiles)
        {
            if (!t.UseSocks5) continue;
            if (onlineIps.Contains(t.Key)) t.Missed = 0;
            else if (_wanGatewayOnline) t.Missed = 3;
            else t.Miss();
            if (t.Discovered && !t.Connected && !t.Connecting && (t.IsOffline || twins.Contains(t.Key))) toRemove.Add(t);
        }
        foreach (MacTileSession r in toRemove) RemoveTile(r);
        UpdateTileHeadersAndTitle();
        ShowMeshStatus();
    }

    private static string ExtractJsonStr(string obj, string key)
    {
        Match m = Regex.Match(obj, "\"" + key + "\"\\s*:\\s*\"([^\"]*)\"");
        return m.Success ? m.Groups[1].Value : "";
    }

    private static void ShowAddMacDialog()
    {
        if (_hAddDlg != IntPtr.Zero && IsWindow(_hAddDlg))
        {
            ShowWindow(_hAddDlg, 5);
            SetForegroundWindow(_hAddDlg);
            _dialogScans = true;
            StartLanDiscovery();
            return;
        }
        RECT wa;
        SystemParametersInfo(0x0030, 0, out wa, 0);
        int w = 440, h = 396;
        int x = (wa.Left + wa.Right - w) / 2;
        int y = (wa.Top + wa.Bottom - h) / 2;

        _hAddDlg = CreateWindowEx(0, "LanMacAddDlgClass", "添加 Windows / Mac 到监控墙",
            0x00CA0000, x, y, w, h, _hWallWnd, IntPtr.Zero, _hInst, IntPtr.Zero);
        EnableDarkTitleBar(_hAddDlg);
        ApplyWindowIcons(_hAddDlg);

        AddStatic(_hAddDlg, "局域网扫描到的设备 (Win/Mac，单击选中)：", 18, 14, 295, 20);
        IntPtr bScan = CreateWindowEx(0, "BUTTON", "重新扫描", 0x5001000B, 326, 10, 86, 26, _hAddDlg, new IntPtr(IDC_ADD_SCAN), _hInst, IntPtr.Zero);
        SendMessage(bScan, WM_SETFONT, _hFontBold, new IntPtr(1));

        _hAddList = CreateWindowEx(0x00000200, "LISTBOX", "", 0x50A00001, 18, 40, 394, 96, _hAddDlg, new IntPtr(IDC_ADD_LIST), _hInst, IntPtr.Zero);
        SendMessage(_hAddList, WM_SETFONT, _hFont, new IntPtr(1));

        AddStatic(_hAddDlg, "目标设备 IP 地址：", 18, 146, 180, 20);
        _hAddIp = CreateWindowEx(0x00000200, "EDIT", _lastHostSetting, 0x50010080, 18, 168, 198, 26, _hAddDlg, new IntPtr(IDC_ADD_IP), _hInst, IntPtr.Zero);
        SendMessage(_hAddIp, WM_SETFONT, _hFont, new IntPtr(1));
        ImmAssociateContext(_hAddIp, IntPtr.Zero); // Pure ASCII input for IP address!

        AddStatic(_hAddDlg, "PIN（已记住可留空）：", 226, 146, 186, 20);
        _hAddPin = CreateWindowEx(0x00000200, "EDIT", _defaultPin ?? "",
            0x50010080, 226, 168, 186, 26, _hAddDlg, new IntPtr(IDC_ADD_PIN), _hInst, IntPtr.Zero);
        SendMessage(_hAddPin, WM_SETFONT, _hFont, new IntPtr(1));
        ImmAssociateContext(_hAddPin, IntPtr.Zero); // Pure ASCII input for PIN!

        _hAddSave = CreateWindowEx(0, "BUTTON", "记住此设备密码（下次双击免重输）",
            0x50010003, 18, 204, 394, 24, _hAddDlg, new IntPtr(IDC_ADD_SAVE), _hInst, IntPtr.Zero);
        SendMessage(_hAddSave, WM_SETFONT, _hFont, new IntPtr(1));
        SendMessage(_hAddSave, 0x00F1, new IntPtr(1), IntPtr.Zero);

        _hAddCtrl = CreateWindowEx(0, "BUTTON", "控制 Mac 时 Ctrl 映射为 ⌘（控制 Windows 自动保持原键位）",
            0x50010003, 18, 232, 394, 24, _hAddDlg, new IntPtr(IDC_ADD_CTRL), _hInst, IntPtr.Zero);
        SendMessage(_hAddCtrl, WM_SETFONT, _hFont, new IntPtr(1));
        SendMessage(_hAddCtrl, 0x00F1, new IntPtr(_ctrlAsCmd ? 1 : 0), IntPtr.Zero);

        _hAddWan = CreateWindowEx(0, "BUTTON", "公网省流模式（外网/热点推荐）",
            0x50010003, 18, 260, 394, 24, _hAddDlg, new IntPtr(IDC_ADD_WAN), _hInst, IntPtr.Zero);
        SendMessage(_hAddWan, WM_SETFONT, _hFont, new IntPtr(1));
        SendMessage(_hAddWan, 0x00F1, new IntPtr((_wanHubMode || _lastWanSetting) ? 1 : 0), IntPtr.Zero);

        IntPtr bOk = CreateWindowEx(0, "BUTTON", "添加到监控墙并连接 (Enter)", 0x5001000B, 18, 294, 258, 34, _hAddDlg, new IntPtr(IDC_ADD_OK), _hInst, IntPtr.Zero);
        SendMessage(bOk, WM_SETFONT, _hFontBold, new IntPtr(1));
        IntPtr bMesh = CreateWindowEx(0, "BUTTON", "公网组网设置…", 0x5001000B, 284, 294, 128, 34, _hAddDlg, new IntPtr(IDC_ADD_MESH), _hInst, IntPtr.Zero);
        SendMessage(bMesh, WM_SETFONT, _hFontBold, new IntPtr(1));

        _hAddLbl = AddStatic(_hAddDlg, "正在扫描局域网设备 (Win/Mac)...", 18, 336, 394, 20);
        ShowWindow(_hAddDlg, 5);
        SetForegroundWindow(_hAddDlg);
        SetFocus(_hAddIp);
        _dialogScans = true;
        StartLanDiscovery();
    }

    private static IntPtr AddStatic(IntPtr p, string text, int x, int y, int w, int h)
    {
        IntPtr s = CreateWindowEx(0, "STATIC", text, 0x50000000, x, y, w, h, p, new IntPtr(IDC_ADD_LBL), _hInst, IntPtr.Zero);
        SendMessage(s, WM_SETFONT, _hFont, new IntPtr(1));
        return s;
    }

    private static void StartLanDiscovery()
    {
        if (Interlocked.CompareExchange(ref _lanScanBusy, 1, 0) != 0) return;
        List<string> known = new List<string>();
        foreach (MacTileSession t in _tiles) if (!t.UseSocks5 && t.CanBeFound) known.Add(t.Host);
        ThreadPool.QueueUserWorkItem(_ =>
        {
            List<LanHost> found = new List<LanHost>();
            HashSet<string> seen = new HashSet<string>();
            try
            {
                // It stays open: hosts before 5.2.4 may never answer again after one of their answers
                // has found it closed.
                if (_lanScan == null)
                {
                    _lanScan = new UdpClient(new IPEndPoint(IPAddress.Any, 0));
                    WinHostEngine.KeepToItself(_lanScan.Client);
                    WinHostEngine.IgnoreUnreachable(_lanScan.Client);
                }
                UdpClient udp = _lanScan;
                udp.EnableBroadcast = true;
                udp.Client.ReceiveTimeout = 600;
                byte[] req = Encoding.UTF8.GetBytes("LANMAC_DISCOVER");
                // VPN-Safe Multi-NIC Discovery: broadcast on EVERY active real LAN subnet + global broadcast!
                HashSet<string> bcastTargets = new HashSet<string> { "255.255.255.255" };
                try
                {
                    foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                    {
                        if (ni.OperationalStatus != OperationalStatus.Up) continue;
                        if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                        foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                        {
                            if (ua.Address.AddressFamily != AddressFamily.InterNetwork || ua.IPv4Mask == null) continue;
                            byte[] ipb = ua.Address.GetAddressBytes();
                            byte[] mb = ua.IPv4Mask.GetAddressBytes();
                            // Skip Clash/TUN fake-IP range (198.18.x.x) & loopback
                            if (ipb[0] == 127 || (ipb[0] == 198 && ipb[1] == 18)) continue;
                            byte[] bc = new byte[4];
                            for (int i = 0; i < 4; i++) bc[i] = (byte)(ipb[i] | ~mb[i]);
                            bcastTargets.Add(new IPAddress(bc).ToString());
                        }
                    }
                }
                catch { }
                // Broadcasts stay in this network. Known computers may be in another one.
                foreach (string ip in known) bcastTargets.Add(ip);
                foreach (string bt in bcastTargets)
                {
                    try { udp.Send(req, req.Length, new IPEndPoint(IPAddress.Parse(bt), DiscoveryPort)); } catch { }
                }
                long deadline = Stopwatch.GetTimestamp() + Stopwatch.Frequency * 12 / 10;
                while (Stopwatch.GetTimestamp() < deadline)
                {
                    try
                    {
                        IPEndPoint remote = new IPEndPoint(IPAddress.Any, 0);
                        byte[] resp = udp.Receive(ref remote);
                        string ip = remote.Address.ToString();
                        LanHost host = LanHost.Parse(Encoding.UTF8.GetString(resp), ip);
                        if (host != null && seen.Add(ip)) found.Add(host);
                    }
                    catch { break; }
                }
            }
            catch { }
            lock (_peerLock) { _latestLanHosts = found; }
            Interlocked.Exchange(ref _lanScanBusy, 0);
            if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_LAN_SCANNED, IntPtr.Zero, IntPtr.Zero);
        });
    }

    private static IntPtr AddDlgWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case WM_DRAWITEM:
                HandleOwnerDrawButton(lParam);
                return new IntPtr(1);

            case WM_CTLCOLORSTATIC:
                SetTextColor(wParam, Rgb(226, 232, 240));
                SetBkColor(wParam, Rgb(17, 22, 33));
                return _hDlgBrush;

            case WM_CTLCOLOREDIT:
                SetTextColor(wParam, Rgb(125, 224, 255));
                SetBkColor(wParam, Rgb(24, 33, 49));
                return _hEditBrush;

            case WM_CTLCOLORLISTBOX:
                SetTextColor(wParam, Rgb(226, 232, 240));
                SetBkColor(wParam, Rgb(14, 19, 29));
                return _hSlotBrush;

            case WM_APP_LAN_FOUND:
            {
                List<LanHost> snap = _dialogHosts;
                SendMessage(_hAddList, 0x0184, IntPtr.Zero, IntPtr.Zero);
                foreach (LanHost p in snap)
                    SendMessage(_hAddList, 0x0180, IntPtr.Zero, string.Format("  [{0}] {1}   ({2})   |  局域网", p.Windows ? "Win" : "Mac", p.Name, p.Ip));
                if (snap.Count > 0)
                {
                    SendMessage(_hAddList, 0x0186, IntPtr.Zero, IntPtr.Zero);
                    if (string.IsNullOrEmpty(GetCtrlText(_hAddIp).Trim())) SetWindowText(_hAddIp, snap[0].Ip);
                    SetWindowText(_hAddLbl, string.Format("发现 {0} 台局域网设备 (Win/Mac)，选择并输入密码即可加入", snap.Count));
                }
                else SetWindowText(_hAddLbl, "未发现局域网设备，可手动输入 IP 地址和 PIN 码");
                return IntPtr.Zero;
            }

            case WM_COMMAND:
            {
                int id = wParam.ToInt32() & 0xFFFF;
                int notif = (wParam.ToInt32() >> 16) & 0xFFFF;
                if (id == IDC_ADD_LIST && (notif == 1 || notif == 2))
                {
                    int idx = SendMessage(_hAddList, 0x0188, IntPtr.Zero, IntPtr.Zero).ToInt32();
                    if (idx >= 0 && idx < _dialogHosts.Count) SetWindowText(_hAddIp, _dialogHosts[idx].Ip);
                    if (notif == 2) SendMessage(hWnd, WM_COMMAND, new IntPtr(IDC_ADD_OK), IntPtr.Zero);
                }
                else if (id == IDC_ADD_MESH) { ShowWindow(hWnd, 0); ShowMeshDialog(); }
                else if (id == IDC_ADD_SCAN)
                {
                    SetWindowText(_hAddLbl, "正在扫描局域网...");
                    _dialogScans = true;
                    StartLanDiscovery();
                }
                else if (id == IDC_ADD_OK)
                {
                    string ip = GetCtrlText(_hAddIp).Trim();
                    string pin = GetCtrlText(_hAddPin).Trim();
                    _ctrlAsCmd = SendMessage(_hAddCtrl, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt32() == 1;
                    bool wan = SendMessage(_hAddWan, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt32() == 1;
                    if (string.IsNullOrEmpty(ip)) { SetWindowText(_hAddLbl, "请输入 Mac IP 地址！"); return IntPtr.Zero; }
                    _lastHostSetting = ip; _lastWanSetting = wan;
                    SaveSettings();
                    LanHost listed = _dialogHosts.Find(p => p.Ip == ip);
                    MacTileSession shown = _tiles.Find(t => t.Key == ip);
                    string dispName = listed != null ? listed.Name : ip;
                    bool typed = pin != "";
                    if (!typed) pin = LoadTrustedPin(ip, shown != null ? shown.Name : listed != null ? listed.Name : "");
                    bool save = SendMessage(_hAddSave, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt32() == 1;
                    MacTileSession added = AddOrGetTile(ip, dispName, pin, wan, wan ? "公网" : "局域网", false, true);
                    if (added != null && typed) added.PinToRemember = save ? pin : null;
                    SetWindowText(_hAddPin, ""); // It belongs to this device only.
                    ShowWindow(hWnd, 0);
                    SetForegroundWindow(_hWallWnd);
                }
                return IntPtr.Zero;
            }

            case WM_CLOSE:
                ShowWindow(hWnd, 0);
                return IntPtr.Zero;
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }
    #endregion

    #region Low-Level Keyboard Hook, SOCKS5, Clipboard & Helpers
    private static void InstallKeyboardHook()
    {
        if (_hKbHook == IntPtr.Zero)
            _hKbHook = SetWindowsHookEx(13, _kbHookDel, _hInst, 0);
    }

    private static void UninstallKeyboardHook()
    {
        if (_hKbHook != IntPtr.Zero)
        {
            UnhookWindowsHookEx(_hKbHook);
            _hKbHook = IntPtr.Zero;
        }
    }

    private static IntPtr KeyboardHookProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        MacTileSession z = _focusedPopoutTile;
        if (nCode >= 0 && z != null && z.Connected && z.PopoutFocused)
        {
            // Leave synthetic keys of other programs alone. Those of whoever controls this computer go on to the remote.
            int flags = Marshal.ReadInt32(lParam, 8);
            IntPtr extra = Marshal.ReadIntPtr(lParam, 16);
            if ((flags & 0x12) != 0 && extra != WinHostEngine.INJECTED_EXTRA_INFO)
                return CallNextHookEx(_hKbHook, nCode, wParam, lParam);

            int vk = Marshal.ReadInt32(lParam);
            uint m = (uint)wParam.ToInt32();
            bool down = (m == WM_KEYDOWN || m == WM_SYSKEYDOWN);
            ushort scan = (ushort)Marshal.ReadInt32(lParam, 4);
            // Intercept local fullscreen exit / dock hotkeys BEFORE Windows hijacks Ctrl+Alt+Esc!
            if (down && (GetAsyncKeyState(0x11) & 0x8000) != 0 && (GetAsyncKeyState(0x12) & 0x8000) != 0)
            {
                if (z.PopoutFullscreen && (vk == 0x46 || vk == 0x1B))
                {
                    if (z.PopoutHwnd != IntPtr.Zero) PostMessage(z.PopoutHwnd, WM_APP_EXIT_FS, IntPtr.Zero, IntPtr.Zero);
                    return new IntPtr(1);
                }
                if (vk == 0x47)
                {
                    if (z.PopoutHwnd != IntPtr.Zero) PostMessage(z.PopoutHwnd, WM_APP_DOCK_TILE, IntPtr.Zero, IntPtr.Zero);
                    return new IntPtr(1);
                }
            }
            if (!_forwardShortcuts) return CallNextHookEx(_hKbHook, nCode, wParam, lParam);
            if (vk == 0x5B || vk == 0x5C)
            {
                z.WinHeld = down;
                ushort outVk = (!z.IsWindowsHost && _ctrlAsCmd) ? (ushort)0x11 : (ushort)vk;
                z.SendKeyRaw(outVk, scan, down, true);
                return new IntPtr(1);
            }
            // In Fullscreen mode controlling Windows, forward Alt+Tab to remote Windows instead of switching local apps!
            if (z.PopoutFullscreen && z.IsWindowsHost && vk == 0x09 && (GetAsyncKeyState(0x12) & 0x8000) != 0)
            {
                z.SendKeyRaw(0x09, scan, down, false);
                return new IntPtr(1);
            }
        }
        return CallNextHookEx(_hKbHook, nCode, wParam, lParam);
    }

    private static void ConnectViaSocks5(TcpClient tcp, string proxyHost, int proxyPort, string targetIp, int targetPort)
    {
        var ar = tcp.BeginConnect(proxyHost, proxyPort, null, null);
        if (!ar.AsyncWaitHandle.WaitOne(4000)) throw new Exception("本地加密网关未就绪");
        tcp.EndConnect(ar);
        NetworkStream s = tcp.GetStream();
        s.ReadTimeout = 6000; s.WriteTimeout = 5000;
        s.Write(new byte[] { 5, 1, 0 }, 0, 3);
        byte[] r1 = new byte[2];
        if (!ReadExact(s, r1, 2) || r1[0] != 5 || r1[1] != 0) throw new Exception("SOCKS5握手失败");

        IPAddress ipObj;
        byte[] req;
        if (IPAddress.TryParse(targetIp, out ipObj) && ipObj.AddressFamily == AddressFamily.InterNetwork)
        {
            byte[] ipb = ipObj.GetAddressBytes();
            req = new byte[] { 5, 1, 0, 1, ipb[0], ipb[1], ipb[2], ipb[3], (byte)(targetPort >> 8), (byte)(targetPort & 0xFF) };
        }
        else
        {
            byte[] db = Encoding.UTF8.GetBytes(targetIp);
            req = new byte[7 + db.Length];
            req[0] = 5; req[1] = 1; req[2] = 0; req[3] = 3; req[4] = (byte)db.Length;
            Buffer.BlockCopy(db, 0, req, 5, db.Length);
            req[5 + db.Length] = (byte)(targetPort >> 8);
            req[6 + db.Length] = (byte)(targetPort & 0xFF);
        }
        s.Write(req, 0, req.Length);
        byte[] rh = new byte[4];
        if (!ReadExact(s, rh, 4) || rh[0] != 5 || rh[1] != 0) throw new Exception("通道未就绪");
        int skip = (rh[3] == 1) ? 6 : (rh[3] == 4 ? 18 : 0);
        if (rh[3] == 3) { byte[] bl = new byte[1]; if (ReadExact(s, bl, 1)) skip = bl[0] + 2; }
        if (skip > 0) { byte[] junk = new byte[skip]; ReadExact(s, junk, skip); }
    }

    private static bool ReadExact(Stream s, byte[] buf, int count)
    {
        int read = 0;
        while (read < count)
        {
            int n = s.Read(buf, read, count - read);
            if (n <= 0) return false;
            read += n;
        }
        return true;
    }

    private static void ApplyRemoteFilesOnUiThread(MacTileSession tile, string purpose, string[] paths)
    {
        if (_hWallWnd == IntPtr.Zero) throw new TransferException("窗口未就绪。");
        var job = new PendingFileApply { Tile = tile, Purpose = purpose, Paths = paths };
        lock (_applyFilesLock) { _pendingFileApplies.Enqueue(job); }
        PostMessage(_hWallWnd, WM_APP_APPLY_FILES, IntPtr.Zero, IntPtr.Zero);
        if (!job.Done.WaitOne(10000)) throw new TransferException("写入剪贴板超时。");
        if (job.Error != null) throw job.Error;
    }

    private static void SyncLocalClipboardToTile(MacTileSession tile)
    {
        if (tile == null || !tile.Connected) return;
        uint seq = GetClipboardSequenceNumber();
        if (!tile.ClipLost && tile.LastClipSeq == seq) return;
        if (!WinClipboardFiles.IsFree(_hWallWnd)) return; // Another program is using it. Tick tries again.
        tile.ClipLost = false;
        tile.LastClipSeq = seq;
        tile.LastClipTime = LanProto.SteadyTime();

        FileExchange cpy = tile.Copies;
        if (cpy != null)
        {
            string purpose; Func<string[]> factory;
            if (WinClipboardFiles.TryReadFilesOrImage(_hWallWnd, out purpose, out factory))
            {
                tile.LastClipText = "";
                cpy.Offer(purpose, factory);
                return;
            }
            if (WinClipboardFiles.HasTextOnly()) cpy.Withdraw();
        }
        if (!WinClipboardFiles.HasTextOnly()) return;
        string txt = GetWindowsClipboardText(_hWallWnd);
        if (!string.IsNullOrEmpty(txt) && txt != tile.LastClipText && txt != _lastRemoteClip && txt.Length <= 131072)
        {
            tile.LastClipText = txt;
            _lastRemoteClip = txt;
            tile.SendPacket(PKT_CLIP_TEXT, Encoding.UTF8.GetBytes(txt));
        }
    }

    private static void ForceSyncLocalClipboardToTile(MacTileSession tile)
    {
        if (tile == null || !tile.Connected) return;
        tile.LastClipSeq = 0;
        tile.LastClipText = "";
        _lastRemoteClip = "";
        SyncLocalClipboardToTile(tile);
    }

    private static void HandleCheckUpdateClick(IntPtr hWnd)
    {
        if (_updateInProgress) return;
        WinRelease ready = _availableRelease;
        if (ready != null)
        {
            PromptInstallRelease(hWnd, ready);
            return;
        }
        StartUpdateCheckAsync(true);
    }

    private static void PromptInstallRelease(IntPtr hWnd, WinRelease rel)
    {
        if (rel == null || _updateInProgress) return;
        StringBuilder sb = new StringBuilder();
        sb.AppendFormat("发现新版本 v{0}（当前版本 v{1}）。\n", rel.Version, LanProto.AppVersion);
        if (!string.IsNullOrEmpty(rel.Notes))
        {
            string notes = rel.Notes;
            if (notes.Length > 600) notes = notes.Substring(0, 600) + "...";
            sb.Append("\n").Append(notes).Append("\n");
        }
        sb.Append("\n是否立即下载并自动更新？\n（更新完成会自动重启，远端连接将自动重连；如新版异常将自动回滚）");
        if (MessageBox(hWnd, sb.ToString(), AppTitle + " - 发现新版本", 0x0044) == 6)
        {
            StartDownloadAndInstallAsync(rel);
        }
    }

    private static void StartUpdateCheckAsync(bool userInitiated)
    {
        if (_updateCheckBusy || _updateInProgress) return;
        _updateCheckBusy = true;
        if (userInitiated)
        {
            _updateStatusLabel = "检查中...";
            if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
        }
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try
            {
                WinRelease rel = _winUpdater.CheckForUpdate();
                _availableRelease = rel;
                if (userInitiated) _updateStatusLabel = null;
                if (rel != null)
                {
                    if (userInitiated) _pendingPromptRelease = rel;
                }
                else if (userInitiated)
                {
                    _pendingUpdateOfferBrowser = false;
                    _pendingUpdateMsg = string.Format("当前已是最新版本（v{0}）。", LanProto.AppVersion);
                }
                if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_UPDATE_INFO, IntPtr.Zero, IntPtr.Zero);
            }
            catch (Exception ex)
            {
                if (userInitiated)
                {
                    _updateStatusLabel = null;
                    _pendingUpdateOfferBrowser = false;
                    _pendingUpdateMsg = "检查更新失败：" + ex.Message;
                    if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_UPDATE_INFO, IntPtr.Zero, IntPtr.Zero);
                }
            }
            finally { _updateCheckBusy = false; }
        });
    }

    private static void StartDownloadAndInstallAsync(WinRelease rel)
    {
        if (rel == null || _updateInProgress) return;
        _updateInProgress = true;
        _updateStatusLabel = "⬇ 0%";
        if (_hTopBar != IntPtr.Zero) InvalidateRect(_hTopBar, IntPtr.Zero, false);
        ThreadPool.QueueUserWorkItem(_ =>
        {
            try
            {
                string staged = _winUpdater.DownloadAndStage(rel, (frac, label) =>
                {
                    _updateStatusLabel = label;
                    if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_UPDATE_INFO, IntPtr.Zero, IntPtr.Zero);
                });
                _updateStatusLabel = "重启更新...";
                _stagedUpdateExe = staged;
                if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_APPLY_UPDATE, IntPtr.Zero, IntPtr.Zero);
            }
            catch (Exception ex)
            {
                _updateInProgress = false;
                _updateStatusLabel = null;
                _pendingUpdateOfferBrowser = true;
                _pendingUpdateMsg = "自动更新失败：\n\n" + ex.Message + "\n\n是否打开 GitHub 发布页手动下载？";
                if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_UPDATE_INFO, IntPtr.Zero, IntPtr.Zero);
            }
        });
    }

    // DPAPI-encrypted per-device trusted PIN storage (keyed by Hostname AND IP so EasyTier DHCP IP changes never break!)
    private static string ProtectPinBase64(string plain)
    {
        byte[] raw = Encoding.UTF8.GetBytes(plain);
        DATA_BLOB inB = new DATA_BLOB(), outB = new DATA_BLOB();
        inB.cbData = raw.Length;
        inB.pbData = Marshal.AllocHGlobal(raw.Length);
        try
        {
            Marshal.Copy(raw, 0, inB.pbData, raw.Length);
            if (!CryptProtectData(ref inB, null, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0x01, out outB)) return "";
            try
            {
                byte[] enc = new byte[outB.cbData];
                Marshal.Copy(outB.pbData, enc, 0, outB.cbData);
                return Convert.ToBase64String(enc);
            }
            finally { if (outB.pbData != IntPtr.Zero) LocalFree(outB.pbData); }
        }
        finally { Marshal.FreeHGlobal(inB.pbData); }
    }

    private static string UnprotectPinBase64(string b64)
    {
        if (string.IsNullOrEmpty(b64)) return "";
        try
        {
            byte[] enc = Convert.FromBase64String(b64);
            DATA_BLOB inB = new DATA_BLOB(), outB = new DATA_BLOB();
            inB.cbData = enc.Length;
            inB.pbData = Marshal.AllocHGlobal(enc.Length);
            try
            {
                Marshal.Copy(enc, 0, inB.pbData, enc.Length);
                if (!CryptUnprotectData(ref inB, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0x01, out outB)) return "";
                try
                {
                    byte[] raw = new byte[outB.cbData];
                    Marshal.Copy(outB.pbData, raw, 0, outB.cbData);
                    return Encoding.UTF8.GetString(raw);
                }
                finally { if (outB.pbData != IntPtr.Zero) LocalFree(outB.pbData); }
            }
            finally { Marshal.FreeHGlobal(inB.pbData); }
        }
        catch { return ""; }
    }

    // The mesh spells some names differently.
    private static string[] PinNames(string name)
    {
        name = (name ?? "").Trim();
        return name == "" ? new string[0] : new string[] { "name:" + name.ToLowerInvariant(), "name:" + KnownDevices.MeshName(name) };
    }

    private static void SaveTrustedPin(string key, string name, string pin)
    {
        if (string.IsNullOrEmpty(pin)) return;
        try
        {
            string enc = ProtectPinBase64(pin);
            if (string.IsNullOrEmpty(enc)) return;
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegPath + @"\DevicePins"))
            {
                if (k == null) return;
                foreach (string n in PinNames(name)) k.SetValue(n, enc);
                if (!string.IsNullOrEmpty(key)) k.SetValue("ip:" + key.Trim().ToLowerInvariant(), enc);
            }
        }
        catch { }
    }

    private static string LoadTrustedPin(string key, string name)
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath + @"\DevicePins"))
            {
                if (k == null) return "";
                foreach (string n in PinNames(name))
                {
                    string v = k.GetValue(n) as string;
                    string p = UnprotectPinBase64(v);
                    if (!string.IsNullOrEmpty(p)) return p;
                }
                if (!string.IsNullOrEmpty(key))
                {
                    string v = k.GetValue("ip:" + key.Trim().ToLowerInvariant()) as string;
                    string p = UnprotectPinBase64(v);
                    if (!string.IsNullOrEmpty(p)) return p;
                }
            }
        }
        catch { }
        return "";
    }

    private static void ClearTrustedPin(string key, string name)
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath + @"\DevicePins", true))
            {
                if (k == null) return;
                foreach (string n in PinNames(name)) try { k.DeleteValue(n, false); } catch { }
                if (!string.IsNullOrEmpty(key)) try { k.DeleteValue("ip:" + key.Trim().ToLowerInvariant(), false); } catch { }
            }
        }
        catch { }
    }

    private static bool OpenClipboardRetry(IntPtr hWnd)
    {
        for (int i = 0; i < 6; i++) { if (OpenClipboard(hWnd)) return true; Thread.Sleep(10); }
        return false;
    }

    private static string GetWindowsClipboardText(IntPtr hWnd)
    {
        if (!IsClipboardFormatAvailable(13)) return null;
        if (!OpenClipboardRetry(hWnd)) return null;
        try
        {
            IntPtr hData = GetClipboardData(13);
            if (hData == IntPtr.Zero) return null;
            IntPtr ptr = GlobalLock(hData);
            if (ptr == IntPtr.Zero) return null;
            try { return Marshal.PtrToStringUni(ptr); }
            finally { GlobalUnlock(hData); }
        }
        finally { CloseClipboard(); }
    }

    private static void SetWindowsClipboardText(IntPtr hWnd, string text)
    {
        if (!OpenClipboardRetry(hWnd)) return;
        try
        {
            EmptyClipboard();
            IntPtr hMem = GlobalAlloc(0x0002, (UIntPtr)((text.Length + 1) * 2));
            if (hMem != IntPtr.Zero)
            {
                IntPtr ptr = GlobalLock(hMem);
                if (ptr != IntPtr.Zero)
                {
                    Marshal.Copy(text.ToCharArray(), 0, ptr, text.Length);
                    Marshal.WriteInt16(ptr, text.Length * 2, 0);
                    GlobalUnlock(hMem);
                    SetClipboardData(13, hMem);
                }
            }
        }
        finally { CloseClipboard(); }
    }

    private static void LoadSettings()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath))
            {
                if (k != null)
                {
                    _lastHostSetting = (k.GetValue("LastHost") as string) ?? "";
                    _known = KnownDevices.Read(k.GetValue("KnownDevices") as string);
                    _savedHostPin = (k.GetValue("HostPin") as string) ?? "";
                    object cc = k.GetValue("CtrlAsCmd"); if (cc is int) _ctrlAsCmd = ((int)cc) != 0;
                    object wm = k.GetValue("WanMode"); if (wm is int) _lastWanSetting = ((int)wm) != 0;
                    object ps = k.GetValue("PlayRemoteSound"); if (ps is int) _playRemoteSound = ((int)ps) != 0;
                    object ms = k.GetValue("MuteRemoteSpeaker"); if (ms is int) _muteRemoteSpeaker = ((int)ms) != 0;
                    object fs = k.GetValue("ForwardShortcuts"); if (fs is int) _forwardShortcuts = ((int)fs) != 0;
                }
            }
        }
        catch { }
    }

    // Before 5.2.4 the add dialog kept the last PIN in the clear.
    private static void KeepOldPin()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath, true))
            {
                string pin = k == null ? null : k.GetValue("LastPin") as string;
                if (pin == null) return;
                if (_lastHostSetting != "" && LoadTrustedPin(_lastHostSetting, "") == "") SaveTrustedPin(_lastHostSetting, "", pin);
                k.DeleteValue("LastPin", false);
            }
        }
        catch { }
    }

    private static void SaveSettings()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegPath))
            {
                if (k != null)
                {
                    k.SetValue("LastHost", _lastHostSetting ?? "");
                    if (!string.IsNullOrEmpty(_savedHostPin)) k.SetValue("HostPin", _savedHostPin);
                    k.SetValue("CtrlAsCmd", _ctrlAsCmd ? 1 : 0, RegistryValueKind.DWord);
                    k.SetValue("WanMode", _lastWanSetting ? 1 : 0, RegistryValueKind.DWord);
                    k.SetValue("PlayRemoteSound", _playRemoteSound ? 1 : 0, RegistryValueKind.DWord);
                    k.SetValue("MuteRemoteSpeaker", _muteRemoteSpeaker ? 1 : 0, RegistryValueKind.DWord);
                    k.SetValue("ForwardShortcuts", _forwardShortcuts ? 1 : 0, RegistryValueKind.DWord);
                }
            }
        }
        catch { }
    }

    private static string GetCtrlText(IntPtr hWnd)
    {
        int len = GetWindowTextLength(hWnd);
        StringBuilder sb = new StringBuilder(len + 2);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    private static void RegisterWindowClass(string name, WndProcDelegate proc, IntPtr hbr, uint style)
    {
        WNDCLASSEX wc = new WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX)),
            style = style,
            lpfnWndProc = proc,
            hInstance = _hInst,
            hIcon = _hIconLarge,
            hIconSm = _hIconSmall,
            hCursor = LoadCursor(IntPtr.Zero, new IntPtr(32512)),
            hbrBackground = hbr,
            lpszClassName = name
        };
        RegisterClassEx(ref wc);
    }

    private static void ReleaseCom(ref IntPtr ptr)
    {
        if (ptr != IntPtr.Zero) { try { Marshal.Release(ptr); } catch { } ptr = IntPtr.Zero; }
    }

    private static void TrimMemory()
    {
        try { SetProcessWorkingSetSize(GetCurrentProcess(), new IntPtr(-1), new IntPtr(-1)); } catch { }
    }

    private static void WriteUInt16BE(byte[] b, int o, ushort v) { b[o] = (byte)(v >> 8); b[o + 1] = (byte)(v & 0xFF); }
    private static void WriteInt16BE(byte[] b, int o, short v) { WriteUInt16BE(b, o, unchecked((ushort)v)); }
    private static ushort ReadUInt16BE(byte[] b, int o) { return (ushort)((b[o] << 8) | b[o + 1]); }
    private static void WriteInt64BE(byte[] b, int o, long v) { for (int i = 7; i >= 0; i--) { b[o + i] = (byte)(v & 0xFF); v >>= 8; } }
    private static long ReadInt64BE(byte[] b, int o) { long v = 0; for (int i = 0; i < 8; i++) v = (v << 8) | b[o + i]; return v; }
    #endregion

    #region GUIDs, COM & Win32 Interop
    private static readonly Guid CLSID_CMSH264DecoderMFT = new Guid("62CE7E72-4C71-4D20-B15D-452831A87D9D");
    private static readonly Guid MF_MT_MAJOR_TYPE = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid MF_MT_SUBTYPE = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid MF_MT_FRAME_SIZE = new Guid("1652c33d-d6b2-4012-b834-72030849a37d");
    private static readonly Guid MFMediaType_Video = new Guid("73646976-0000-0010-8000-00AA00389B71");
    private static readonly Guid MFVideoFormat_H264 = new Guid("34363248-0000-0010-8000-00AA00389B71");
    private static readonly Guid MFVideoFormat_NV12 = new Guid("3231564E-0000-0010-8000-00AA00389B71");
    private static readonly Guid MF_LOW_LATENCY = new Guid("9c27891a-ed7a-40e1-88e8-b22727a024ee");
    private static readonly Guid IID_IDXGIFactory = new Guid("7b7166ec-21c7-44ae-b21a-c9ae321ae369");
    private static readonly Guid IID_ID3D11Texture2D = new Guid("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
    private static readonly Guid IID_ID3D11VideoDevice = new Guid("10EC4D5B-975A-4689-B9E4-D0AAC30FE333");
    private static readonly Guid IID_ID3D11VideoContext = new Guid("61F21C45-3C0E-4a74-9CEA-67100D9AD5E4");
    private static readonly Guid IID_ID3D11Multithread = new Guid("9B7E4E00-342C-4106-A19F-4F2704F689F0");
    private static readonly Guid IID_IMFDXGIBuffer = new Guid("e7174cfa-1c9e-48b1-8866-626226bfc258");

    private delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEX { public uint cbSize, style; public WndProcDelegate lpfnWndProc; public int cbClsExtra, cbWndExtra; public IntPtr hInstance, hIcon, hCursor, hbrBackground; public string lpszMenuName, lpszClassName; public IntPtr hIconSm; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct SIZE { public int cx, cy; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MINMAXINFO { public POINT ptReserved, ptMaxSize, ptMaxPosition, ptMinTrackSize, ptMaxTrackSize; }
    [StructLayout(LayoutKind.Sequential)] private struct DRAWITEMSTRUCT { public uint CtlType, CtlID, itemID, itemAction, itemState; public IntPtr hwndItem, hDC; public RECT rcItem; public UIntPtr itemData; }
    [StructLayout(LayoutKind.Sequential)] private struct TRACKMOUSEEVENT { public uint cbSize, dwFlags; public IntPtr hwndTrack; public uint dwHoverTime; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr hdc; public bool fErase; public RECT rcPaint; public bool fRestore, fIncUpdate; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved; }
    [StructLayout(LayoutKind.Sequential)] private struct WINDOWPLACEMENT { public int length, flags, showCmd; public POINT ptMinPosition, ptMaxPosition; public RECT rcNormalPosition; }
    [StructLayout(LayoutKind.Sequential)] private struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
    [StructLayout(LayoutKind.Sequential)] private struct DATA_BLOB { public int cbData; public IntPtr pbData; }
    [StructLayout(LayoutKind.Sequential)] private struct JOBOBJECT_BASIC_LIMIT_INFORMATION { public long PerProcessUserTimeLimit, PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass, SchedulingClass; }
    [StructLayout(LayoutKind.Sequential)] private struct IO_COUNTERS { public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount; }
    [StructLayout(LayoutKind.Sequential)] private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION { public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation; public IO_COUNTERS IoInfo; public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed; }

    [StructLayout(LayoutKind.Sequential)] private struct DXGI_RATIONAL { public uint Numerator, Denominator; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_MODE_DESC { public uint Width, Height; public DXGI_RATIONAL RefreshRate; public int Format, ScanlineOrdering, Scaling; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_SAMPLE_DESC { public uint Count, Quality; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_SWAP_CHAIN_DESC { public DXGI_MODE_DESC BufferDesc; public DXGI_SAMPLE_DESC SampleDesc; public uint BufferUsage, BufferCount; public IntPtr OutputWindow; public int Windowed, SwapEffect; public uint Flags; }

    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_CONTENT_DESC { public int InputFrameFormat; public uint InputFrameRateNum, InputFrameRateDen, InputWidth, InputHeight, OutputFrameRateNum, OutputFrameRateDen, OutputWidth, OutputHeight; public int Usage; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { public uint FourCC; public int ViewDimension; public uint MipSlice, ArraySlice; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { public int ViewDimension; public uint MipSlice, FirstArraySlice, ArraySize; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_STREAM { public int Enable; public uint OutputIndex, InputFrameOrField, PastFrames, FutureFrames; public IntPtr ppPastSurfaces, pInputSurface, ppFutureSurfaces, ppPastSurfacesRight, pInputSurfaceRight, ppFutureSurfacesRight; }

    [StructLayout(LayoutKind.Sequential)] private struct MFT_INPUT_STREAM_INFO { public long hnsMaxLatency; public uint dwFlags, cbSize, cbMaxLookahead, cbAlignment; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUTPUT_STREAM_INFO { public uint dwFlags, cbSize, cbAlignment; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUTPUT_DATA_BUFFER { public uint dwStreamID; public IntPtr pSample; public uint dwStatus; public IntPtr pEvents; }

    [ComImport, Guid("2cd2d921-c447-44a7-a13c-4adabfc247e3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFAttributes
    {
        [PreserveSig] int GetItem(ref Guid k, IntPtr v); [PreserveSig] int GetItemType(ref Guid k, out int t); [PreserveSig] int CompareItem(ref Guid k, IntPtr v, out bool r);
        [PreserveSig] int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] int GetUINT32(ref Guid k, out uint v); [PreserveSig] int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] int GetDouble(ref Guid k, out double v); [PreserveSig] int GetGUID(ref Guid k, out Guid v); [PreserveSig] int GetStringLength(ref Guid k, out uint l);
        [PreserveSig] int GetString(ref Guid k, IntPtr s, uint b, out uint l); [PreserveSig] int GetAllocatedString(ref Guid k, out IntPtr s, out uint l);
        [PreserveSig] int GetBlobSize(ref Guid k, out uint l); [PreserveSig] int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] int SetItem(ref Guid k, IntPtr v); [PreserveSig] int DeleteItem(ref Guid k); [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid k, uint v); [PreserveSig] int SetUINT64(ref Guid k, ulong v); [PreserveSig] int SetDouble(ref Guid k, double v); [PreserveSig] int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] int LockStore(); [PreserveSig] int UnlockStore(); [PreserveSig] int GetCount(out uint c); [PreserveSig] int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] int CopyAllItems(IMFAttributes d);
    }

    [ComImport, Guid("44ae0fa8-ea31-4109-8d2e-4cae4997c555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaType : IMFAttributes
    {
        [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r);
        [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l);
        [PreserveSig] new int GetString(ref Guid k, IntPtr s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l);
        [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems();
        [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d);
    }

    [ComImport, Guid("045FA593-8799-42b8-BC8D-8968C6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaBuffer
    {
        [PreserveSig] int Lock(out IntPtr ppbBuffer, out uint pcbMaxLength, out uint pcbCurrentLength);
        [PreserveSig] int Unlock();
        [PreserveSig] int GetCurrentLength(out uint pcbCurrentLength);
        [PreserveSig] int SetCurrentLength(uint cbCurrentLength);
        [PreserveSig] int GetMaxLength(out uint pcbMaxLength);
    }

    [ComImport, Guid("e7174cfa-1c9e-48b1-8866-626226bfc258"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFDXGIBuffer
    {
        [PreserveSig] int GetResource(ref Guid riid, out IntPtr ppvObject);
        [PreserveSig] int GetSubresourceIndex(out uint puSubresource);
        [PreserveSig] int GetUnknown(ref Guid guid, ref Guid riid, out IntPtr ppvObject);
        [PreserveSig] int SetUnknown(ref Guid guid, IntPtr pUnkData);
    }

    [ComImport, Guid("c40a00f2-b93a-4d80-ae8c-5a1c634f58e4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFSample : IMFAttributes
    {
        [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r);
        [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l);
        [PreserveSig] new int GetString(ref Guid k, IntPtr s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l);
        [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems();
        [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d);
        [PreserveSig] int GetSampleFlags(out uint pdwSampleFlags); [PreserveSig] int SetSampleFlags(uint dwSampleFlags);
        [PreserveSig] int GetSampleTime(out long phnsSampleTime); [PreserveSig] int SetSampleTime(long hnsSampleTime);
        [PreserveSig] int GetSampleDuration(out long phnsSampleDuration); [PreserveSig] int SetSampleDuration(long hnsSampleDuration);
        [PreserveSig] int GetBufferCount(out uint pdwBufferCount); [PreserveSig] int GetBufferByIndex(uint dwIndex, out IntPtr ppBuffer);
        [PreserveSig] int ConvertToContiguousBuffer(out IMFMediaBuffer ppBuffer); [PreserveSig] int AddBuffer(IMFMediaBuffer pBuffer);
    }

    [ComImport, Guid("bf94c121-5b05-4e6f-8000-ba598961414d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFTransform
    {
        [PreserveSig] int GetStreamLimits(out uint a, out uint b, out uint c, out uint d);
        [PreserveSig] int GetStreamCount(out uint a, out uint b);
        [PreserveSig] int GetStreamIDs(uint a, uint[] b, uint c, uint[] d);
        [PreserveSig] int GetInputStreamInfo(uint id, out MFT_INPUT_STREAM_INFO i);
        [PreserveSig] int GetOutputStreamInfo(uint id, out MFT_OUTPUT_STREAM_INFO i);
        [PreserveSig] int GetAttributes(out IMFAttributes p);
        [PreserveSig] int GetInputStreamAttributes(uint id, out IMFAttributes p);
        [PreserveSig] int GetOutputStreamAttributes(uint id, out IMFAttributes p);
        [PreserveSig] int DeleteInputStream(uint id);
        [PreserveSig] int AddInputStreams(uint c, uint[] ids);
        [PreserveSig] int GetInputAvailableType(uint id, uint idx, out IMFMediaType t);
        [PreserveSig] int GetOutputAvailableType(uint id, uint idx, out IMFMediaType t);
        [PreserveSig] int SetInputType(uint id, IMFMediaType t, uint f);
        [PreserveSig] int SetOutputType(uint id, IMFMediaType t, uint f);
        [PreserveSig] int GetInputCurrentType(uint id, out IMFMediaType t);
        [PreserveSig] int GetOutputCurrentType(uint id, out IMFMediaType t);
        [PreserveSig] int GetInputStatus(uint id, out uint f);
        [PreserveSig] int GetOutputStatus(out uint f);
        [PreserveSig] int SetOutputBounds(long a, long b);
        [PreserveSig] int ProcessEvent(uint id, IntPtr e);
        [PreserveSig] int ProcessMessage(int eMessage, IntPtr ulParam);
        [PreserveSig] int ProcessInput(uint dwInputStreamID, IMFSample pSample, uint dwFlags);
        [PreserveSig] int ProcessOutput(uint dwFlags, uint cOutputBufferCount, ref MFT_OUTPUT_DATA_BUFFER pOutputSamples, out uint pdwStatus);
    }

    [ComImport, Guid("eb533d5d-2db6-40f8-97a9-494692014f07"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFDXGIDeviceManager
    {
        [PreserveSig] int CloseDeviceHandle(IntPtr h); [PreserveSig] int GetVideoService(IntPtr h, ref Guid r, out IntPtr s);
        [PreserveSig] int LockDevice(IntPtr h, ref Guid r, out IntPtr d, bool b); [PreserveSig] int OpenDeviceHandle(out IntPtr h);
        [PreserveSig] int ResetDevice(IntPtr pUnkDevice, uint resetToken);
    }

    [ComImport, Guid("9B7E4E00-342C-4106-A19F-4F2704F689F0"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11Multithread
    {
        [PreserveSig] void Enter(); [PreserveSig] void Leave();
        [PreserveSig] [return: MarshalAs(UnmanagedType.Bool)] bool SetMultithreadProtected([MarshalAs(UnmanagedType.Bool)] bool bMTProtect);
        [PreserveSig] [return: MarshalAs(UnmanagedType.Bool)] bool GetMultithreadProtected();
    }

    [ComImport, Guid("7b7166ec-21c7-44ae-b21a-c9ae321ae369"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIFactory
    {
        [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p);
        [PreserveSig] int EnumAdapters(uint i, out IntPtr a); [PreserveSig] int MakeWindowAssociation(IntPtr h, uint f); [PreserveSig] int GetWindowAssociation(out IntPtr h);
        [PreserveSig] int CreateSwapChain(IntPtr pDevice, ref DXGI_SWAP_CHAIN_DESC pDesc, out IntPtr ppSwapChain);
    }

    [ComImport, Guid("310d36a0-d2e7-4c0a-aa04-6a9d23b8886a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGISwapChain
    {
        [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p);
        [PreserveSig] int GetDevice(ref Guid r, out IntPtr d);
        [PreserveSig] int Present(uint SyncInterval, uint Flags);
        [PreserveSig] int GetBuffer(uint Buffer, ref Guid riid, out IntPtr ppSurface);
        [PreserveSig] int SetFullscreenState(int Fullscreen, IntPtr pTarget);
        [PreserveSig] int GetFullscreenState(out int pFullscreen, out IntPtr ppTarget);
        [PreserveSig] int GetDesc(out DXGI_SWAP_CHAIN_DESC pDesc);
        [PreserveSig] int ResizeBuffers(uint BufferCount, uint Width, uint Height, int NewFormat, uint SwapChainFlags);
    }

    [ComImport, Guid("10EC4D5B-975A-4689-B9E4-D0AAC30FE333"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11VideoDevice
    {
        [PreserveSig] int CreateVideoDecoder(IntPtr a, IntPtr b, out IntPtr c);
        [PreserveSig] int CreateVideoProcessor(IntPtr pEnum, uint RateConversionIndex, out IntPtr ppVideoProcessor);
        [PreserveSig] int CreateAuthenticatedChannel(int a, out IntPtr b);
        [PreserveSig] int CreateCryptoSession(IntPtr a, IntPtr b, IntPtr c, out IntPtr d);
        [PreserveSig] int CreateVideoDecoderOutputView(IntPtr a, IntPtr b, out IntPtr c);
        [PreserveSig] int CreateVideoProcessorInputView(IntPtr pResource, IntPtr pEnum, ref D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC pDesc, out IntPtr ppVPIView);
        [PreserveSig] int CreateVideoProcessorOutputView(IntPtr pResource, IntPtr pEnum, ref D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC pDesc, out IntPtr ppVPOView);
        [PreserveSig] int CreateVideoProcessorEnumerator(ref D3D11_VIDEO_PROCESSOR_CONTENT_DESC pDesc, out IntPtr ppEnum);
    }

    [ComImport, Guid("61F21C45-3C0E-4a74-9CEA-67100D9AD5E4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11VideoContext
    {
        [PreserveSig] void GetDevice(out IntPtr d); [PreserveSig] int GetPrivateData(ref Guid g, ref uint s, IntPtr d); [PreserveSig] int SetPrivateData(ref Guid g, uint s, IntPtr d); [PreserveSig] int SetPrivateDataInterface(ref Guid g, IntPtr d);
        [PreserveSig] int GetDecoderBuffer(IntPtr a, int b, out uint c, out IntPtr d); [PreserveSig] int ReleaseDecoderBuffer(IntPtr a, int b); [PreserveSig] int DecoderBeginFrame(IntPtr a, IntPtr b, uint c, IntPtr d);
        [PreserveSig] int DecoderEndFrame(IntPtr a); [PreserveSig] int SubmitDecoderBuffers(IntPtr a, uint b, IntPtr c); [PreserveSig] int DecoderExtension(IntPtr a, IntPtr b);
        [PreserveSig] void VideoProcessorSetOutputTargetRect(IntPtr pVP, bool Enable, ref RECT pRect);
        [PreserveSig] void VideoProcessorSetOutputBackgroundColor(IntPtr pVP, bool YCbCr, IntPtr pColor);
        [PreserveSig] void VideoProcessorSetOutputColorSpace(IntPtr pVP, ref uint pColorSpace);
        [PreserveSig] void VideoProcessorSetOutputAlphaFillMode(IntPtr pVP, int m, uint s);
        [PreserveSig] void VideoProcessorSetOutputConstriction(IntPtr pVP, bool e, long sz);
        [PreserveSig] void VideoProcessorSetOutputStereoMode(IntPtr pVP, bool e);
        [PreserveSig] int VideoProcessorSetOutputExtension(IntPtr pVP, ref Guid g, uint s, IntPtr d);
        [PreserveSig] void VideoProcessorGetOutputTargetRect(IntPtr pVP, out bool e, out RECT r);
        [PreserveSig] void VideoProcessorGetOutputBackgroundColor(IntPtr pVP, out bool y, IntPtr c);
        [PreserveSig] void VideoProcessorGetOutputColorSpace(IntPtr pVP, IntPtr c);
        [PreserveSig] void VideoProcessorGetOutputAlphaFillMode(IntPtr pVP, out int m, out uint s);
        [PreserveSig] void VideoProcessorGetOutputConstriction(IntPtr pVP, out bool e, out long sz);
        [PreserveSig] void VideoProcessorGetOutputStereoMode(IntPtr pVP, out bool e);
        [PreserveSig] int VideoProcessorGetOutputExtension(IntPtr pVP, ref Guid g, uint s, IntPtr d);
        [PreserveSig] void VideoProcessorSetStreamFrameFormat(IntPtr pVP, uint s, int f);
        [PreserveSig] void VideoProcessorSetStreamColorSpace(IntPtr pVP, uint s, ref uint c);
        [PreserveSig] void VideoProcessorSetStreamOutputRate(IntPtr pVP, uint s, int r, bool rep, IntPtr cr);
        [PreserveSig] void VideoProcessorSetStreamSourceRect(IntPtr pVP, uint StreamIndex, bool Enable, ref RECT pRect);
        [PreserveSig] void VideoProcessorSetStreamDestRect(IntPtr pVP, uint StreamIndex, bool Enable, ref RECT pRect);
        [PreserveSig] void VideoProcessorSetStreamAlpha(IntPtr pVP, uint s, bool e, float a);
        [PreserveSig] void VideoProcessorSetStreamPalette(IntPtr pVP, uint s, uint c, IntPtr e);
        [PreserveSig] void VideoProcessorSetStreamPixelAspectRatio(IntPtr pVP, uint s, bool e, IntPtr a, IntPtr b);
        [PreserveSig] void VideoProcessorSetStreamLumaKey(IntPtr pVP, uint s, bool e, float l, float u);
        [PreserveSig] void VideoProcessorSetStreamStereoFormat(IntPtr pVP, uint s, bool e, int f, bool a, bool b, int c, int d);
        [PreserveSig] void VideoProcessorSetStreamAutoProcessingMode(IntPtr pVP, uint StreamIndex, bool Enable);
        [PreserveSig] void VideoProcessorSetStreamFilter(IntPtr pVP, uint s, int f, bool e, int l);
        [PreserveSig] int VideoProcessorSetStreamExtension(IntPtr pVP, uint s, ref Guid g, uint sz, IntPtr d);
        [PreserveSig] void VideoProcessorGetStreamFrameFormat(IntPtr pVP, uint s, out int f);
        [PreserveSig] void VideoProcessorGetStreamColorSpace(IntPtr pVP, uint s, IntPtr c);
        [PreserveSig] void VideoProcessorGetStreamOutputRate(IntPtr pVP, uint s, out int r, out bool rep, IntPtr cr);
        [PreserveSig] void VideoProcessorGetStreamSourceRect(IntPtr pVP, uint s, out bool e, out RECT r);
        [PreserveSig] void VideoProcessorGetStreamDestRect(IntPtr pVP, uint s, out bool e, out RECT r);
        [PreserveSig] void VideoProcessorGetStreamAlpha(IntPtr pVP, uint s, out bool e, out float a);
        [PreserveSig] void VideoProcessorGetStreamPalette(IntPtr pVP, uint s, uint c, IntPtr e);
        [PreserveSig] void VideoProcessorGetStreamPixelAspectRatio(IntPtr pVP, uint s, out bool e, IntPtr a, IntPtr b);
        [PreserveSig] void VideoProcessorGetStreamLumaKey(IntPtr pVP, uint s, out bool e, out float l, out float u);
        [PreserveSig] void VideoProcessorGetStreamStereoFormat(IntPtr pVP, uint s, out bool e, out int f, out bool a, out bool b, out int c, out int d);
        [PreserveSig] void VideoProcessorGetStreamAutoProcessingMode(IntPtr pVP, uint s, out bool e);
        [PreserveSig] void VideoProcessorGetStreamFilter(IntPtr pVP, uint s, int f, out bool e, out int l);
        [PreserveSig] int VideoProcessorGetStreamExtension(IntPtr pVP, uint s, ref Guid g, uint sz, IntPtr d);
        [PreserveSig] int VideoProcessorBlt(IntPtr pVP, IntPtr pView, uint OutputFrame, uint StreamCount, ref D3D11_VIDEO_PROCESSOR_STREAM pStreams);
    }

    [DllImport("d3d11.dll")] static extern int D3D11CreateDevice(IntPtr a, int dt, IntPtr sw, uint fl, int[] lv, uint n, uint sdk, out IntPtr dev, out int ofl, out IntPtr ctx);
    [DllImport("dxgi.dll")] static extern int CreateDXGIFactory(ref Guid riid, out IntPtr ppFactory);
    [DllImport("mfplat.dll")] static extern int MFStartup(uint version, uint dwFlags);
    [DllImport("mfplat.dll")] static extern int MFShutdown();
    [DllImport("mfplat.dll")] static extern int MFCreateDXGIDeviceManager(out uint resetToken, out IntPtr ppDeviceManager);
    [DllImport("mfplat.dll")] static extern int MFCreateMediaType(out IMFMediaType ppMFType);
    [DllImport("mfplat.dll")] static extern int MFCreateSample(out IMFSample ppIMFSample);
    [DllImport("mfplat.dll")] static extern int MFCreateMemoryBuffer(uint cbMaxLength, out IMFMediaBuffer ppBuffer);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string n);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool SetProcessWorkingSetSize(IntPtr p, IntPtr min, IntPtr max);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr hJob, int infoType, ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION lpJobObjectInfo, uint cbJobObjectInfoLength);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr hObject);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern uint ExtractIconEx(string lpszFile, int nIconIndex, out IntPtr phiconLarge, out IntPtr phiconSmall, uint nIcons);
    [DllImport("shell32.dll")] static extern void DragAcceptFiles(IntPtr hWnd, bool fAccept);
    [DllImport("shell32.dll")] static extern void DragFinish(IntPtr hDrop);
    [DllImport("user32.dll")] static extern bool EnableMenuItem(IntPtr hMenu, int uIDEnableItem, uint uEnable);
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr hIcon);
    [DllImport("user32.dll")] static extern IntPtr SetParent(IntPtr hWndChild, IntPtr hWndNewParent);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint gaFlags);
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint crKey, byte bAlpha, uint dwFlags);
    [DllImport("user32.dll", EntryPoint = "IsZoomed")] static extern bool IsZoomedWin(IntPtr hwnd);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr hMem);
    [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr hMem);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr hMem);
    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CryptProtectData(ref DATA_BLOB pDataIn, string szDataDescr, IntPtr pOptionalEntropy, IntPtr pvReserved, IntPtr pPromptStruct, uint dwFlags, out DATA_BLOB pDataOut);
    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CryptUnprotectData(ref DATA_BLOB pDataIn, IntPtr ppszDataDescr, IntPtr pOptionalEntropy, IntPtr pvReserved, IntPtr pPromptStruct, uint dwFlags, out DATA_BLOB pDataOut);

    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassEx(ref WNDCLASSEX wc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowEx(uint ex, string cls, string name, uint st, int x, int y, int w, int h, IntPtr p, IntPtr m, IntPtr i, IntPtr lp);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr h, int x, int y, int w, int ht, bool repaint);
    [DllImport("user32.dll")] static extern bool InvalidateRect(IntPtr h, IntPtr r, bool erase);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr DefWindowProc(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG m);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG m);
    [DllImport("user32.dll")] static extern void PostQuitMessage(int c);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, string l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool SetWindowText(IntPtr h, string s);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SetFocus(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetFocus();
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint uCode, uint uMapType);
    [DllImport("imm32.dll")] static extern IntPtr ImmAssociateContext(IntPtr hWnd, IntPtr hIMC);
    [DllImport("user32.dll")] static extern IntPtr SetCapture(IntPtr h);
    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern IntPtr CreateMenu();
    [DllImport("user32.dll")] static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool AppendMenu(IntPtr hMenu, uint uFlags, IntPtr uIDNewItem, string lpNewItem);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool ModifyMenu(IntPtr hMenu, int uPosition, uint uFlags, IntPtr uIDNewItem, string lpNewItem);
    [DllImport("user32.dll")] static extern bool SetMenu(IntPtr hWnd, IntPtr hMenu);
    [DllImport("user32.dll")] static extern bool DrawMenuBar(IntPtr hWnd);
    [DllImport("user32.dll")] static extern uint CheckMenuItem(IntPtr hMenu, int uIDCheckItem, uint uCheck);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr hMenu);
    [DllImport("user32.dll")] static extern bool RemoveMenu(IntPtr hMenu, uint uPosition, uint uFlags);
    [DllImport("user32.dll")] static extern bool DestroyMenu(IntPtr hMenu);
    [DllImport("user32.dll")] static extern bool TrackPopupMenu(IntPtr hMenu, uint uFlags, int x, int y, int nReserved, IntPtr hWnd, IntPtr prcRect);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] static extern int FillRect(IntPtr hDC, ref RECT lprc, IntPtr hbr);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int DrawText(IntPtr hDC, string lpString, int nCount, ref RECT lpRect, uint uFormat);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(int a, int b, out RECT r, int c);
    [DllImport("user32.dll")] static extern IntPtr SetTimer(IntPtr h, IntPtr id, uint ms, IntPtr f);
    [DllImport("user32.dll")] static extern bool KillTimer(IntPtr h, IntPtr id);
    [DllImport("user32.dll")] static extern IntPtr BeginPaint(IntPtr h, out PAINTSTRUCT ps);
    [DllImport("user32.dll")] static extern bool EndPaint(IntPtr h, ref PAINTSTRUCT ps);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern IntPtr LoadCursor(IntPtr hInst, IntPtr name);
    [DllImport("user32.dll")] static extern IntPtr SetCursor(IntPtr hCursor);
    [DllImport("user32.dll")] static extern bool TrackMouseEvent(ref TRACKMOUSEEVENT lpEventTrack);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int MessageBox(IntPtr h, string t, string c, uint type);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int idx, int val);
    [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
    [DllImport("user32.dll")] static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int ht, uint flags);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO mi);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, LowLevelKeyboardProc fn, IntPtr hMod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool AddClipboardFormatListener(IntPtr h);
    [DllImport("user32.dll")] static extern bool RemoveClipboardFormatListener(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsClipboardFormatAvailable(uint fmt);
    [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr h);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint fmt);
    [DllImport("user32.dll")] static extern IntPtr SetClipboardData(uint fmt, IntPtr hMem);

    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
    [DllImport("uxtheme.dll", EntryPoint = "#135")] static extern int SetPreferredAppMode(int preferredAppMode);
    [DllImport("uxtheme.dll", EntryPoint = "#136")] static extern void FlushMenuThemes();
    [DllImport("gdi32.dll")] static extern IntPtr CreateSolidBrush(uint c);
    [DllImport("gdi32.dll")] static extern IntPtr CreatePen(int fnPenStyle, int nWidth, uint crColor);
    [DllImport("gdi32.dll")] static extern IntPtr GetStockObject(int fnObject);
    [DllImport("gdi32.dll")] static extern bool RoundRect(IntPtr hdc, int l, int t, int r, int b, int rw, int rh);
    [DllImport("gdi32.dll")] static extern bool Ellipse(IntPtr hdc, int l, int t, int r, int b);
    [DllImport("gdi32.dll")] static extern bool MoveToEx(IntPtr hdc, int x, int y, out POINT lppt);
    [DllImport("gdi32.dll")] static extern bool LineTo(IntPtr hdc, int x, int y);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr hdc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr hdc, int cx, int cy);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int w, int h, IntPtr hdcSrc, int xSrc, int ySrc, uint rop);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern bool GetTextExtentPoint32(IntPtr hdc, string lpString, int c, out SIZE lpSize);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateFont(int h, int w, int e, int o, int wt, uint it, uint u, uint st, uint cs, uint op, uint cp, uint q, uint pf, string face);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);
    [DllImport("gdi32.dll")] static extern uint SetTextColor(IntPtr hdc, uint c);
    [DllImport("gdi32.dll")] static extern uint SetBkColor(IntPtr hdc, uint c);
    [DllImport("gdi32.dll")] static extern int SetBkMode(IntPtr hdc, int iBkMode);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr hdc, IntPtr hgdiobj);
    #endregion
}
