using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32;

// WinHostEngine - Embeddable native Windows Remote Host module (0% GPU when idle!)
// Compiled directly into the unified LanMacClient.exe so ONE single app acts as BOTH Controller AND Host.
internal static class WinHostEngine
{
    private const int TcpPort = 38900;
    private const int UdpDiscoveryPort = 38901;

    private const byte PKT_HELLO_REQ      = LanProto.PKT_HELLO_REQ;
    private const byte PKT_HELLO_OK       = LanProto.PKT_HELLO_OK;
    private const byte PKT_HELLO_ERR      = LanProto.PKT_HELLO_ERR;
    private const byte PKT_KEY_REQ        = LanProto.PKT_KEY_REQ;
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

    private static readonly object _lock = new object();
    private static volatile bool _enabled = false;
    private static volatile bool _beingControlled = false;
    private static volatile bool _encryptedSession = false;
    private static string _controllerAddr = "";
    private static string _pin = "";
    private static string _hostName = Environment.MachineName;
    // Identifies this computer on every network it is reachable on. Not a secret.
    internal static readonly string HostId = LoadHostId();
    private static string LoadHostId()
    {
        string made = Guid.NewGuid().ToString("N").Substring(0, 16);
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(@"Software\LanMac"))
            {
                string id = k.GetValue("HostId") as string;
                if (!string.IsNullOrEmpty(id)) return id;
                k.SetValue("HostId", made);
            }
        }
        catch (Exception) { }
        return made;
    }
    private static TcpListener _listener;
    private static UdpClient _udp;
    private static WinClientSession _activeSession;
    private static WinClientSession _lastStoppingSession;
    private static byte[] _activeViewer = null;
    private static uint _activeAttempt = 0;

    // Magic dwExtraInfo marker for all SendInput calls so our own Controller ignores synthetic echo!
    public static readonly IntPtr INJECTED_EXTRA_INFO = new IntPtr(0x4C414E4D);

    public static Action<bool, string> OnBeingControlledChanged;
    public static Action OnChainChanged;
    private static readonly ControlChain _chain = new ControlChain();
    public static byte[] ChainPayload { get { return _chain.Payload; } }
    public static bool IsEnabled { get { return _enabled; } }
    public static bool IsBeingControlled { get { return _beingControlled; } }
    public static bool IsEncryptedSession { get { return _encryptedSession; } }
    public static string ControllerAddr { get { return _controllerAddr; } }
    public static string CurrentPin { get { return _pin; } }

    // Unambiguous lowercase + digits (no 0/o/1/l/i confusion, zero Shift/CapsLock mistakes!)
    public static string GenerateUniquePin()
    {
        const string chars = "abcdefghjkmnpqrstuvwxyz23456789";
        byte[] rnd = new byte[8];
        using (var rng = new System.Security.Cryptography.RNGCryptoServiceProvider())
        {
            rng.GetBytes(rnd);
        }
        char[] outChars = new char[8];
        for (int i = 0; i < 8; i++) outChars[i] = chars[rnd[i] % chars.Length];
        return new string(outChars);
    }

    public static void UpdatePin(string newPin)
    {
        if (string.IsNullOrEmpty(newPin)) return;
        string trimmed = newPin.Trim();
        bool changed;
        lock (_lock)
        {
            changed = (_pin != trimmed);
            _pin = trimmed;
        }
        // Security: changing local Host PIN immediately revokes any active remote control session!
        if (changed && _beingControlled) DisconnectActiveSession();
    }

    public static string GetLocalIPv4()
    {
        try
        {
            using (Socket s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
            {
                s.Connect("223.5.5.5", 53);
                return ((IPEndPoint)s.LocalEndPoint).Address.ToString();
            }
        }
        catch { return "127.0.0.1"; }
    }

    public static void Start(string pin)
    {
        lock (_lock)
        {
            if (_enabled) return;
            _pin = string.IsNullOrEmpty(pin) ? GenerateUniquePin() : pin;
            _hostName = Environment.MachineName;
            _enabled = true;
            new Thread(AcceptLoop) { IsBackground = true, Name = "WinHostAccept" }.Start();
            new Thread(UdpDiscoveryLoop) { IsBackground = true, Name = "WinHostUdp" }.Start();
        }
    }

    public static void Stop(byte byeReason = 1)
    {
        WinClientSession sess;
        lock (_lock)
        {
            _enabled = false;
            sess = _activeSession;
            _activeSession = null;
            _activeViewer = null;
            _activeAttempt = 0;
            _encryptedSession = false;
            if (sess != null) _lastStoppingSession = sess;
            try { if (_listener != null) _listener.Stop(); } catch { }
            _listener = null;
            try { if (_udp != null) _udp.Close(); } catch { }
            _udp = null;
        }
        if (sess != null) sess.End(byeReason);
        WinHostSpeaker.RestoreAll();
        SetControlledState(false, "");
    }

    // Cleanly drop ONLY the active incoming controller (keeping TCP 38900 listening for future idle use)
    public static void DisconnectActiveSession()
    {
        WinClientSession sess;
        lock (_lock)
        {
            sess = _activeSession;
            _activeSession = null;
            _activeViewer = null;
            _activeAttempt = 0;
            _encryptedSession = false;
            if (sess != null) _lastStoppingSession = sess;
        }
        if (sess != null) sess.End(1);
        SetControlledState(false, "");
    }

    private static void SetControlledState(bool active, string addr)
    {
        bool changed = (_beingControlled != active) || (_controllerAddr != addr);
        _beingControlled = active;
        _controllerAddr = addr ?? "";
        if (!active) { _encryptedSession = false; _chain.SetAbove(new byte[0]); }
        if (changed)
        {
            Action<bool, string> cb = OnBeingControlledChanged;
            if (cb != null) cb(active, _controllerAddr);
        }
    }

    // The viewer has got a controller of its own, or lost it. False if that closes a circle.
    private static bool UpdateChain(WinClientSession sess, byte[] above)
    {
        if (_chain.IsClosedBy(above)) return false;
        lock (_lock)
        {
            if (_activeSession != sess) return true;
            _chain.SetAbove(above);
        }
        Action cb = OnChainChanged;
        if (cb != null) cb();
        return true;
    }

    // Otherwise programs started here, like the tunnel, keep the port open after this one ends.
    internal static void KeepToItself(Socket socket) { try { SetHandleInformation(socket.Handle, 1, 0); } catch (Exception) { } }
    [DllImport("kernel32.dll")] private static extern bool SetHandleInformation(IntPtr handle, uint mask, uint flags);

    // Windows reports that an earlier answer found nobody (SIO_UDP_CONNRESET) as an error of
    // the next Receive.
    internal static void IgnoreUnreachable(Socket socket) { try { socket.IOControl(unchecked((int)0x9800000C), new byte[4], null); } catch (Exception) { } }

    private static void UdpDiscoveryLoop()
    {
        try
        {
            UdpClient udp = new UdpClient();
            KeepToItself(udp.Client);
            IgnoreUnreachable(udp.Client);
            udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            udp.Client.Bind(new IPEndPoint(IPAddress.Any, UdpDiscoveryPort));
            lock (_lock) { _udp = udp; }
            string safeName = (_hostName ?? "Windows").Replace('|', ' ');
            byte[] reply = Encoding.UTF8.GetBytes("LANMAC_HOST|[Win] " + safeName + "|" + TcpPort + "|" + HostId);
            while (_enabled)
            {
                IPEndPoint remote = new IPEndPoint(IPAddress.Any, 0);
                byte[] data = udp.Receive(ref remote);
                if (Encoding.UTF8.GetString(data).StartsWith("LANMAC_DISCOVER"))
                    try { udp.Send(reply, reply.Length, remote); } catch (SocketException) { } // e.g. it has left the network
            }
        }
        catch { }
    }

    // Send a rejection reason before closing so an encrypted viewer sees Refused instead of Unsupported.
    private static void TurnAway(Socket sock, string reason)
    {
        try
        {
            if (!LanProto.SendAll(sock, LanProto.BuildPacket(PKT_HELLO_ERR, Encoding.UTF8.GetBytes(reason ?? "")))) return;
            sock.Shutdown(SocketShutdown.Send);
            double deadline = LanProto.SteadyTime() + 1.0;
            byte[] drain = new byte[64];
            for (int i = 0; i < 16; i++)
            {
                if (!LanProto.RecvExact(sock, drain, 0, 1, deadline)) return;
            }
        }
        catch { }
    }

    private static bool BytesEqual(byte[] a, byte[] b)
    {
        if (a == null || b == null || a.Length != b.Length) return false;
        for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    private static void AcceptLoop()
    {
        TcpListener listener = null;
        bool bound = false;
        for (int attempt = 0; attempt < 4 && _enabled; attempt++)
        {
            try
            {
                listener = new TcpListener(IPAddress.Any, TcpPort);
                KeepToItself(listener.Server);
                listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                listener.Start(4);
                lock (_lock) { _listener = listener; }
                bound = true;
                break;
            }
            catch
            {
                try { if (listener != null) listener.Stop(); } catch { }
                listener = null;
                if (attempt < 3) Thread.Sleep(300);
            }
        }
        if (!bound)
        {
            lock (_lock) { _enabled = false; }
            Action<bool, string> cb = OnBeingControlledChanged;
            if (cb != null) cb(false, "");
            return;
        }

        int failedAuth = 0;
        double lockoutUntil = 0.0;
        // Standby Anti-Sleep (per-thread): allow screen to turn off for low power, keep system/network awake 24/7!
        try { SetThreadExecutionState(0x80000000u | 0x00000001u); } catch { }

        try
        {
        while (_enabled)
        {
            TcpClient tcp = null;
            PacketChannel channel = null;
            try
            {
                tcp = listener.AcceptTcpClient();
                KeepToItself(tcp.Client);
                if (!_enabled) { tcp.Close(); break; }

                tcp.NoDelay = true;
                tcp.SendBufferSize = 512 * 1024;
                tcp.ReceiveBufferSize = 256 * 1024;
                Socket sock = tcp.Client;
                sock.ReceiveTimeout = 10000;
                sock.SendTimeout = 5000;
                try { sock.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.KeepAlive, true); } catch { }

                double nowSec = LanProto.SteadyTime();
                if (nowSec < lockoutUntil)
                {
                    int remain = (int)Math.Ceiling(lockoutUntil - nowSec);
                    TurnAway(sock, "密码错误次数过多，请 " + remain + " 秒后再试");
                    tcp.Close();
                    continue;
                }

                double deadline = nowSec + 10.0;
                string pin = _pin;
                byte pktType;
                byte[] payload;
                if (!LanProto.ReadPacket(sock, out pktType, out payload, 1024, deadline))
                {
                    tcp.Close();
                    continue;
                }

                LinkKeys keys = null;
                if (pktType == PKT_KEY_REQ)
                {
                    if (!SecureHandshake.AcceptEncryption(sock, payload, out channel, out keys))
                    {
                        tcp.Close();
                        continue;
                    }
                    if (!channel.Read(out pktType, out payload, 1024, deadline))
                    {
                        channel.Dispose();
                        tcp.Close();
                        continue;
                    }
                }
                else
                {
                    channel = new PacketChannel(sock, null);
                }

                if (pktType != PKT_HELLO_REQ || payload == null || payload.Length < 6)
                {
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }

                int pinLen = payload[0];
                if (payload.Length < 1 + pinLen + 5) { channel.Dispose(); tcp.Close(); continue; }
                byte[] secret = new byte[pinLen];
                if (pinLen > 0) Buffer.BlockCopy(payload, 1, secret, 0, pinLen);

                LinkProofs proofs = (keys != null) ? keys.Proofs(pin) : null;
                bool right = (proofs != null)
                    ? proofs.Accepts(secret)
                    : (Encoding.UTF8.GetString(secret) == pin);

                nowSec = LanProto.SteadyTime();
                if (nowSec < lockoutUntil)
                {
                    int remain = (int)Math.Ceiling(lockoutUntil - nowSec);
                    channel.Send(PKT_HELLO_ERR, Encoding.UTF8.GetBytes("密码错误次数过多，请 " + remain + " 秒后再试"));
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }

                if (!right)
                {
                    failedAuth++;
                    if (failedAuth >= 5)
                    {
                        lockoutUntil = LanProto.SteadyTime() + 60.0;
                        failedAuth = 0;
                    }
                    Thread.Sleep(300);
                    channel.Send(PKT_HELLO_ERR, Encoding.UTF8.GetBytes("密码 (PIN) 不正确"));
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }
                failedAuth = 0;

                // Prove knowledge of PIN back to the viewer before any refusal or session setup (matches macOS v5.0)
                if (proofs != null && !channel.Send(PKT_HOST_PROOF, proofs.Own))
                {
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }

                int off = 1 + pinLen;
                int rem = payload.Length - off;
                byte[] viewerId = null;
                uint attemptNum = 0;
                bool isAutoReconnect = false;
                if (rem >= 20)
                {
                    isAutoReconnect = (payload[off + 7] & 1) == 1;
                    viewerId = new byte[8];
                    Buffer.BlockCopy(payload, off + 8, viewerId, 0, 8);
                    attemptNum = ((uint)payload[off + 16] << 24) | ((uint)payload[off + 17] << 16) | ((uint)payload[off + 18] << 8) | payload[off + 19];
                }

                byte[] above = ControlChain.Read(payload, off + 20);
                if (_chain.IsClosedBy(above))
                {
                    channel.Send(PKT_HELLO_ERR, Encoding.UTF8.GetBytes(LanProto.LoopReason));
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }

                WinClientSession prev, stopping;
                bool staleAttempt = false;
                bool taken = false;
                lock (_lock)
                {
                    prev = _activeSession;
                    stopping = _lastStoppingSession;
                    if (prev != null && viewerId != null && BytesEqual(viewerId, _activeViewer) && attemptNum <= _activeAttempt)
                    {
                        staleAttempt = true;
                    }
                    else
                    {
                        taken = prev != null && isAutoReconnect && (viewerId == null || !BytesEqual(viewerId, _activeViewer));
                        if (!taken) { _activeSession = null; _lastStoppingSession = null; }
                    }
                }
                if (staleAttempt) { channel.Dispose(); tcp.Close(); continue; }
                if (taken)
                {
                    channel.Send(PKT_HELLO_ERR, Encoding.UTF8.GetBytes(LanProto.HostTakenReason));
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }
                if (prev != null) { prev.End(1); prev.WaitCaptureStopped(600); }
                else if (stopping != null) { stopping.WaitCaptureStopped(600); }

                sock.ReceiveTimeout = 12000;
                int reqW = (payload[off] << 8) | payload[off + 1];
                int reqFps = Math.Max(5, Math.Min(60, (int)payload[off + 4]));
                int reqBpsKbps = 8000;
                if (rem >= 7)
                {
                    int kb = (payload[off + 5] << 8) | payload[off + 6];
                    if (kb >= 150 && kb <= 16000) reqBpsKbps = kb;
                }
                bool isWan = reqBpsKbps <= 4500;
                bool isFast = reqBpsKbps >= 16000;
                if (isWan) { try { tcp.SendBufferSize = 64 * 1024; } catch { } }

                byte initialTier = (reqW > 0 && reqW <= 640) ? (byte)4
                    : ((reqW > 0 && reqW <= 1280) ? (byte)3
                    : ((reqW > 0 && reqW <= 1600) ? (byte)2 : (isFast ? (byte)5 : (byte)1)));
                int baseFps = (initialTier == 4) ? 60 : reqFps;

                List<MonitorDesc> mons = EnumerateMonitors();
                if (mons.Count == 0)
                {
                    channel.Send(PKT_HELLO_ERR, Encoding.UTF8.GetBytes("未检测到可用显示器"));
                    channel.Dispose();
                    tcp.Close();
                    continue;
                }

                if (!_enabled || _pin != pin) { channel.Dispose(); tcp.Close(); continue; }

                MonitorDesc m0 = mons[0];
                int outW, outH;
                ComputeStreamSize(m0.Width, m0.Height, initialTier, out outW, out outH);

                byte[] nameBytes = Encoding.UTF8.GetBytes("WIN|" + _hostName);
                byte[] okP = new byte[8 + nameBytes.Length];
                WriteUInt16BE(okP, 0, (ushort)outW);
                WriteUInt16BE(okP, 2, (ushort)outH);
                WriteUInt16BE(okP, 4, (ushort)m0.Width);
                WriteUInt16BE(okP, 6, (ushort)m0.Height);
                Buffer.BlockCopy(nameBytes, 0, okP, 8, nameBytes.Length);
                if (!channel.Send(PKT_HELLO_OK, okP)) { channel.Dispose(); tcp.Close(); continue; }

                string remoteIp = "";
                try { remoteIp = ((IPEndPoint)sock.RemoteEndPoint).Address.ToString(); } catch { }

                WinClientSession sess = new WinClientSession(tcp, channel, mons, outW, outH, baseFps, isWan, isFast, initialTier);
                lock (_lock)
                {
                    _activeSession = sess;
                    _chain.SetAbove(above);
                    _activeViewer = viewerId;
                    _activeAttempt = attemptNum;
                    _encryptedSession = channel.IsEncrypted;
                }
                channel = null; // Ownership transferred to sess
                SetControlledState(true, remoteIp);
                Action chainChanged = OnChainChanged; // Through the tunnel every viewer has the same address.
                if (chainChanged != null) chainChanged();
                sess.StartAsync(() =>
                {
                    bool cleared = false;
                    lock (_lock)
                    {
                        if (_activeSession == sess) { _activeSession = null; _activeViewer = null; _activeAttempt = 0; _encryptedSession = false; cleared = true; }
                    }
                    if (cleared) SetControlledState(false, "");
                });
            }
            catch
            {
                try { if (channel != null) channel.Dispose(); } catch { }
                try { if (tcp != null) tcp.Close(); } catch { }
                if (!_enabled) break;
            }
        }
        }
        finally
        {
            try { SetThreadExecutionState(0x80000000u); } catch { }
        }
    }

    #region Display, Tiers & Input Injection
    private struct MonitorDesc
    {
        public int Index;
        public int Left, Top, Right, Bottom;
        public int Width { get { return Math.Max(1, Right - Left); } }
        public int Height { get { return Math.Max(1, Bottom - Top); } }
        public bool IsPrimary;
        public string Label;
    }

    private static List<MonitorDesc> EnumerateMonitors()
    {
        List<MonitorDesc> list = new List<MonitorDesc>();
        int idx = 0;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data) =>
        {
            MONITORINFOEX mi = new MONITORINFOEX { cbSize = Marshal.SizeOf(typeof(MONITORINFOEX)) };
            if (GetMonitorInfo(hMon, ref mi))
            {
                bool prim = (mi.dwFlags & 1) != 0;
                int w = mi.rcMonitor.Right - mi.rcMonitor.Left;
                int h = mi.rcMonitor.Bottom - mi.rcMonitor.Top;
                list.Add(new MonitorDesc
                {
                    Index = idx++, Left = mi.rcMonitor.Left, Top = mi.rcMonitor.Top,
                    Right = mi.rcMonitor.Right, Bottom = mi.rcMonitor.Bottom,
                    IsPrimary = prim, Label = string.Format("屏幕 {0}{1} ({2}x{3})", idx, prim ? " [主屏]" : "", w, h)
                });
            }
            return true;
        }, IntPtr.Zero);
        list.Sort((a, b) => a.IsPrimary != b.IsPrimary ? (a.IsPrimary ? -1 : 1) : (a.Left != b.Left ? a.Left.CompareTo(b.Left) : a.Top.CompareTo(b.Top)));
        for (int i = 0; i < list.Count; i++)
        {
            MonitorDesc m = list[i];
            m.Index = i;
            m.Label = string.Format("屏幕 {0}{1} ({2}x{3})", i + 1, m.IsPrimary ? " [主屏]" : "", m.Width, m.Height);
            list[i] = m;
        }
        return list;
    }

    private static void ComputeStreamSize(int srcW, int srcH, byte tier, out int outW, out int outH)
    {
        int targetW, maxH, minW, minH;
        switch (tier)
        {
            case 2: targetW = 1600; maxH = 1200; minW = 640; minH = 480; break;
            case 3: targetW = 1280; maxH = 960;  minW = 640; minH = 480; break;
            case 4: targetW = 480;  maxH = 360;  minW = 320; minH = 200; break;
            case 5: targetW = Math.Min(2560, Math.Max(1920, srcW)); maxH = 1920; minW = 640; minH = 480; break;
            case 6: targetW = Math.Min(3840, Math.Max(1920, srcW)); maxH = 2304; minW = 640; minH = 480; break;
            default: targetW = 1920; maxH = 1440; minW = 640; minH = 480; break;
        }
        int capW = tier == 4 ? targetW : Math.Min(targetW, Math.Max(minW, srcW));
        double aspect = srcW / (double)Math.Max(1, srcH);
        outW = capW;
        outH = (int)Math.Round(outW / aspect);
        if (outH > maxH) { outH = maxH; outW = (int)Math.Round(outH * aspect); }
        outW = Math.Max(minW, outW & ~1);
        outH = Math.Max(minH, outH & ~1);
    }

    private static int TierFps(byte tier, int baseFps) { return tier == 4 ? 5 : Math.Max(30, Math.Min(60, baseFps)); }

    private static int TierBitrate(byte tier, bool isWan, bool isFast = false)
    {
        if (tier == 4) return 220000;
        switch (tier)
        {
            case 6: return isFast ? 70000000 : (isWan ? 4400000 : 22000000);
            case 5: return isFast ? 45000000 : (isWan ? 3600000 : 14000000);
            case 3: return isFast ? 16000000 : (isWan ? 1100000 : 3500000);
            case 2: return isFast ? 24000000 : (isWan ? 1800000 : 6000000);
            default: return isFast ? 30000000 : (isWan ? 2600000 : 9000000);
        }
    }

    private static void InjectMouse(MonitorDesc mon, ushort nx, ushort ny, uint extraFlags, int mouseData)
    {
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77);
        int vw = Math.Max(1, GetSystemMetrics(78)), vh = Math.Max(1, GetSystemMetrics(79));
        double px = mon.Left + (nx / 65535.0) * (mon.Width - 1);
        double py = mon.Top + (ny / 65535.0) * (mon.Height - 1);
        int absX = (int)Math.Round((px - vx) * 65535.0 / Math.Max(1, vw - 1));
        int absY = (int)Math.Round((py - vy) * 65535.0 / Math.Max(1, vh - 1));
        INPUT inp = new INPUT
        {
            type = 0,
            u = new INPUTUNION { mi = new MOUSEINPUT { dx = absX, dy = absY, mouseData = mouseData, dwFlags = 0x8000u | 0x4000u | 0x0001u | extraFlags, dwExtraInfo = INJECTED_EXTRA_INFO } }
        };
        SendInput(1, ref inp, Marshal.SizeOf(typeof(INPUT)));
    }

    private static void InjectWheel(short dy, short dx)
    {
        if (dy != 0)
        {
            INPUT inp = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { mouseData = dy, dwFlags = 0x0800u, dwExtraInfo = INJECTED_EXTRA_INFO } } };
            SendInput(1, ref inp, Marshal.SizeOf(typeof(INPUT)));
        }
        if (dx != 0)
        {
            INPUT inp = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { mouseData = dx, dwFlags = 0x1000u, dwExtraInfo = INJECTED_EXTRA_INFO } } };
            SendInput(1, ref inp, Marshal.SizeOf(typeof(INPUT)));
        }
    }

    private static void InjectKey(ushort vk, ushort scan, bool down, bool ext)
    {
        if (vk == 0) return;
        ushort hwScan = scan != 0 ? scan : (ushort)MapVirtualKey(vk, 0);
        bool isExt = ext || vk == 0x5B || vk == 0x5C || (vk >= 0x21 && vk <= 0x28) || vk == 0x2D || vk == 0x2E || vk == 0xA3 || vk == 0xA5;
        uint flags = (down ? 0u : 0x0002u) | (isExt ? 0x0001u : 0u);
        INPUT inp = new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = vk, wScan = hwScan, dwFlags = flags, dwExtraInfo = INJECTED_EXTRA_INFO } } };
        SendInput(1, ref inp, Marshal.SizeOf(typeof(INPUT)));
    }

    private static void TriggerWindowsVirtualDesktop(byte action)
    {
        if (action == 2)
        {
            InjectKey(0x5B, 0, true, true); InjectKey(0x09, 0, true, false);
            Thread.Sleep(20);
            InjectKey(0x09, 0, false, false); InjectKey(0x5B, 0, false, true);
            return;
        }
        ushort arrow = (action == 0) ? (ushort)0x25 : (ushort)0x27;
        InjectKey(0x5B, 0, true, true); InjectKey(0x11, 0, true, false); InjectKey(arrow, 0, true, true);
        Thread.Sleep(25);
        InjectKey(arrow, 0, false, true); InjectKey(0x11, 0, false, false); InjectKey(0x5B, 0, false, true);
    }

    private static void TriggerRemoteSystemAction(byte action)
    {
        if (action == 0)
        {
            try { LockWorkStation(); } catch { }
        }
        else if (action == 1)
        {
            // Ctrl+Shift+Esc -> Windows Task Manager
            InjectKey(0x11, 0, true, false); InjectKey(0x10, 0, true, false); InjectKey(0x1B, 0, true, false);
            Thread.Sleep(25);
            InjectKey(0x1B, 0, false, false); InjectKey(0x10, 0, false, false); InjectKey(0x11, 0, false, false);
        }
        else if (action == 2)
        {
            // Win+Space -> Switch Windows Input Method (IME)
            InjectKey(0x5B, 0, true, true); InjectKey(0x20, 0, true, false);
            Thread.Sleep(25);
            InjectKey(0x20, 0, false, false); InjectKey(0x5B, 0, false, true);
        }
    }

    private static void WakeDisplayNudge()
    {
        try
        {
            INPUT inp = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dx = 0, dy = 0, dwFlags = 0x0001u, dwExtraInfo = INJECTED_EXTRA_INFO } } };
            SendInput(1, ref inp, Marshal.SizeOf(typeof(INPUT)));
        }
        catch { }
    }
    #endregion

    #region Hardware + Fallback H.264 Encoder (QuickSync / NVENC / AMF / SW MFT)
    private sealed class H264Encoder : IDisposable
    {
        private IntPtr _pD3dDev, _pD3dCtx, _pVidDev, _pVidCtx, _pDxgiMgr;
        private ID3D11Device _d3dDev;
        private ID3D11DeviceContext _d3dCtx;
        private ID3D11VideoDevice _vidDev;
        private ID3D11VideoContext _vidCtx;

        private IntPtr _pVpEnum, _pVp, _pNv12Tex, _pNv12OutView, _pStagingNv12;
        private readonly IntPtr[] _nv12Pool = new IntPtr[4];
        private int _nv12PoolIdx = 0;
        private int _srcW, _srcH, _outW, _outH, _fps, _bitrate;

        private IMFTransform _encMft;
        private ICodecAPI _codecApi;
        private IMFMediaEventGenerator _eventGen;
        private bool _isAsync = false;
        private bool _useDxgiInput = false;
        private volatile bool _alive = true;
        private volatile bool _forceKeyNext = true;
        private readonly object _encLock = new object();
        private readonly Queue<IntPtr> _pendingInputSamples = new Queue<IntPtr>();
        private long _pts = 0;
        private long _frameDur = 166667;
        private Thread _asyncEventThread;
        private Action<byte[], bool> _onAnnexB;
        public VideoMean Times;
        private readonly Dictionary<long, long> _began = new Dictionary<long, long>(); // by time stamp

        public bool Init(IntPtr pD3dDev, IntPtr pD3dCtx, IntPtr pDxgiMgr, int srcW, int srcH, int outW, int outH, int fps, int bitrate, Action<byte[], bool> onAnnexB)
        {
            _pD3dDev = pD3dDev; _pD3dCtx = pD3dCtx; _pDxgiMgr = pDxgiMgr;
            _srcW = srcW; _srcH = srcH; _outW = outW; _outH = outH;
            _fps = Math.Max(5, fps); _bitrate = Math.Max(150000, bitrate);
            _frameDur = 10000000L / _fps; _onAnnexB = onAnnexB;

            _d3dDev = (ID3D11Device)Marshal.GetObjectForIUnknown(_pD3dDev);
            _d3dCtx = (ID3D11DeviceContext)Marshal.GetObjectForIUnknown(_pD3dCtx);
            Guid gVD = IID_ID3D11VideoDevice, gVC = IID_ID3D11VideoContext;
            if (Marshal.QueryInterface(_pD3dDev, ref gVD, out _pVidDev) < 0) return false;
            if (Marshal.QueryInterface(_pD3dCtx, ref gVC, out _pVidCtx) < 0) return false;
            _vidDev = (ID3D11VideoDevice)Marshal.GetObjectForIUnknown(_pVidDev);
            _vidCtx = (ID3D11VideoContext)Marshal.GetObjectForIUnknown(_pVidCtx);

            if (!CreateColorConvertResources()) return false;
            if (!TryInitEncoder(true)) { if (!TryInitEncoder(false)) return false; }
            return true;
        }

        private bool CreateColorConvertResources()
        {
            var td = new D3D11_TEXTURE2D_DESC
            {
                Width = (uint)_outW, Height = (uint)_outH, MipLevels = 1, ArraySize = 1, Format = 103,
                SampleDesc = new DXGI_SAMPLE_DESC { Count = 1, Quality = 0 }, Usage = 0, BindFlags = 0x20 | 0x08
            };
            if (_d3dDev.CreateTexture2D(ref td, IntPtr.Zero, out _pNv12Tex) < 0 || _pNv12Tex == IntPtr.Zero) return false;

            var stg = new D3D11_TEXTURE2D_DESC
            {
                Width = (uint)_outW, Height = (uint)_outH, MipLevels = 1, ArraySize = 1, Format = 103,
                SampleDesc = new DXGI_SAMPLE_DESC { Count = 1, Quality = 0 }, Usage = 3, CPUAccessFlags = 0x20000
            };
            _d3dDev.CreateTexture2D(ref stg, IntPtr.Zero, out _pStagingNv12);

            // Pre-allocate 4-slot NV12 texture ring pool to avoid 60/sec GPU allocation churn on Intel HD 5500!
            var ptd = new D3D11_TEXTURE2D_DESC
            {
                Width = (uint)_outW, Height = (uint)_outH, MipLevels = 1, ArraySize = 1, Format = 103,
                SampleDesc = new DXGI_SAMPLE_DESC { Count = 1, Quality = 0 }, Usage = 0, BindFlags = 0x08
            };
            for (int i = 0; i < _nv12Pool.Length; i++)
                _d3dDev.CreateTexture2D(ref ptd, IntPtr.Zero, out _nv12Pool[i]);
            _nv12PoolIdx = 0;

            var cdesc = new D3D11_VIDEO_PROCESSOR_CONTENT_DESC
            {
                InputFrameFormat = 0, InputFrameRateNum = (uint)_fps, InputFrameRateDen = 1,
                InputWidth = (uint)_srcW, InputHeight = (uint)_srcH,
                OutputFrameRateNum = (uint)_fps, OutputFrameRateDen = 1,
                OutputWidth = (uint)_outW, OutputHeight = (uint)_outH, Usage = 0
            };
            if (_vidDev.CreateVideoProcessorEnumerator(ref cdesc, out _pVpEnum) < 0) return false;
            if (_vidDev.CreateVideoProcessor(_pVpEnum, 0, out _pVp) < 0) return false;
            var ovd = new D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { ViewDimension = 1, MipSlice = 0 };
            return _vidDev.CreateVideoProcessorOutputView(_pNv12Tex, _pVpEnum, ref ovd, out _pNv12OutView) >= 0;
        }

        private bool TryInitEncoder(bool hardware)
        {
            ReleaseEncoderOnly();
            IntPtr ppAct = IntPtr.Zero; uint count = 0;
            try
            {
                var outInfo = new MFT_REGISTER_TYPE_INFO { guidMajorType = MFMediaType_Video, guidSubtype = MFVideoFormat_H264 };
                uint flags = hardware ? (0x00000004u | 0x00000040u) : (0x00000001u | 0x00000002u | 0x00000040u);
                if (MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, flags, IntPtr.Zero, ref outInfo, out ppAct, out count) < 0 || count == 0)
                    return false;

                for (int i = 0; i < count; i++)
                {
                    IntPtr pAct = Marshal.ReadIntPtr(ppAct, i * IntPtr.Size);
                    try
                    {
                        var act = (IMFActivate)Marshal.GetObjectForIUnknown(pAct);
                        Guid gMft = typeof(IMFTransform).GUID;
                        IntPtr pMft;
                        if (act.ActivateObject(ref gMft, out pMft) == 0 && pMft != IntPtr.Zero)
                        {
                            _encMft = (IMFTransform)Marshal.GetObjectForIUnknown(pMft);
                            Marshal.Release(pMft);
                            if (ConfigureMft(hardware)) { Marshal.ReleaseComObject(act); return true; }
                            ReleaseEncoderOnly();
                        }
                        Marshal.ReleaseComObject(act);
                    }
                    catch { ReleaseEncoderOnly(); }
                }
                return false;
            }
            finally
            {
                if (ppAct != IntPtr.Zero)
                {
                    for (int i = 0; i < count; i++) { IntPtr p = Marshal.ReadIntPtr(ppAct, i * IntPtr.Size); if (p != IntPtr.Zero) Marshal.Release(p); }
                    CoTaskMemFree(ppAct);
                }
            }
        }

        // sRGB in BT.709, as the Mac sends it. Encoders write this into the stream.
        private static void DescribeColors(IMFMediaType type)
        {
            Guid primaries = MF_MT_VIDEO_PRIMARIES, transfer = MF_MT_TRANSFER_FUNCTION, matrix = MF_MT_YUV_MATRIX, range = MF_MT_VIDEO_NOMINAL_RANGE;
            type.SetUINT32(ref primaries, 2); type.SetUINT32(ref transfer, 7); type.SetUINT32(ref matrix, 1); type.SetUINT32(ref range, 2);
        }

        private bool ConfigureMft(bool hardware)
        {
            _isAsync = false; _useDxgiInput = false;
            IMFAttributes attrs;
            if (_encMft.GetAttributes(out attrs) == 0 && attrs != null)
            {
                try
                {
                    uint isAsync = 0;
                    Guid kAsync = MF_TRANSFORM_ASYNC, kUnlock = MF_TRANSFORM_ASYNC_UNLOCK, kD3d = MF_SA_D3D11_AWARE;
                    if (attrs.GetUINT32(ref kAsync, out isAsync) == 0 && isAsync != 0)
                    {
                        _isAsync = true;
                        attrs.SetUINT32(ref kUnlock, 1);
                    }
                    uint d3d11Aware = 0;
                    if (hardware && _pDxgiMgr != IntPtr.Zero && attrs.GetUINT32(ref kD3d, out d3d11Aware) == 0 && d3d11Aware != 0)
                    {
                        if (_encMft.ProcessMessage(2, _pDxgiMgr) >= 0) _useDxgiInput = true;
                    }
                }
                finally { Marshal.ReleaseComObject(attrs); }
            }

            _codecApi = _encMft as ICodecAPI;
            if (_codecApi != null)
            {
                SetCodecUInt32(CODECAPI_AVEncCommonRateControlMode, 0);
                SetCodecUInt32(CODECAPI_AVEncCommonMeanBitRate, (uint)_bitrate);
                SetCodecBool(CODECAPI_AVEncCommonLowLatency, true);
                SetCodecUInt32(CODECAPI_AVEncMPVGOPSize, (uint)(_fps * 5));
                SetCodecUInt32(CODECAPI_AVEncMPVDefaultBPictureCount, 0);
            }

            IMFMediaType outType;
            if (MFCreateMediaType(out outType) < 0) return false;
            try
            {
                Guid kMaj = MF_MT_MAJOR_TYPE, vVid = MFMediaType_Video, kSub = MF_MT_SUBTYPE, vH264 = MFVideoFormat_H264;
                Guid kSz = MF_MT_FRAME_SIZE, kFr = MF_MT_FRAME_RATE, kBr = MF_MT_AVG_BITRATE, kInt = MF_MT_INTERLACE_MODE, kProf = MF_MT_MPEG2_PROFILE;
                outType.SetGUID(ref kMaj, ref vVid); outType.SetGUID(ref kSub, ref vH264);
                outType.SetUINT64(ref kSz, ((ulong)(uint)_outW << 32) | (uint)_outH);
                outType.SetUINT64(ref kFr, ((ulong)(uint)_fps << 32) | 1u);
                outType.SetUINT32(ref kBr, (uint)_bitrate); outType.SetUINT32(ref kInt, 2); outType.SetUINT32(ref kProf, 77);
                DescribeColors(outType);
                if (_encMft.SetOutputType(0, outType, 0) < 0)
                {
                    outType.SetUINT32(ref kProf, 66);
                    if (_encMft.SetOutputType(0, outType, 0) < 0) return false;
                }
            }
            finally { Marshal.ReleaseComObject(outType); }

            IMFMediaType inType;
            if (MFCreateMediaType(out inType) < 0) return false;
            try
            {
                Guid kMaj = MF_MT_MAJOR_TYPE, vVid = MFMediaType_Video, kSub = MF_MT_SUBTYPE, vNv12 = MFVideoFormat_NV12;
                Guid kSz = MF_MT_FRAME_SIZE, kFr = MF_MT_FRAME_RATE, kInt = MF_MT_INTERLACE_MODE;
                inType.SetGUID(ref kMaj, ref vVid); inType.SetGUID(ref kSub, ref vNv12);
                inType.SetUINT64(ref kSz, ((ulong)(uint)_outW << 32) | (uint)_outH);
                inType.SetUINT64(ref kFr, ((ulong)(uint)_fps << 32) | 1u);
                inType.SetUINT32(ref kInt, 2);
                DescribeColors(inType);
                if (_encMft.SetInputType(0, inType, 0) < 0) return false;
            }
            finally { Marshal.ReleaseComObject(inType); }

            if (_codecApi != null)
            {
                SetCodecUInt32(CODECAPI_AVEncCommonMeanBitRate, (uint)_bitrate);
                SetCodecBool(CODECAPI_AVEncCommonLowLatency, true);
                SetCodecUInt32(CODECAPI_AVEncMPVGOPSize, (uint)(_fps * 5));
            }
            if (_encMft.ProcessMessage(0x10000000, IntPtr.Zero) < 0) return false;
            if (_encMft.ProcessMessage(0x10000003, IntPtr.Zero) < 0) return false;

            if (_isAsync)
            {
                _eventGen = _encMft as IMFMediaEventGenerator;
                if (_eventGen == null) return false;
                _asyncEventThread = new Thread(AsyncEventLoop) { IsBackground = true, Name = "WinHostEncAsync" };
                _asyncEventThread.Start();
            }
            return true;
        }

        public void RequestKeyframe() { _forceKeyNext = true; }
        public bool HasPendingKeyframe { get { return _forceKeyNext; } }
        public void UpdateBitrate(int bps) { _bitrate = Math.Max(150000, bps); if (_codecApi != null) SetCodecUInt32(CODECAPI_AVEncCommonMeanBitRate, (uint)_bitrate); }

        public void EncodeBgraTexture(IntPtr pBgraTex)
        {
            if (!_alive || _encMft == null || pBgraTex == IntPtr.Zero) return;
            IntPtr pInView = IntPtr.Zero;
            try
            {
                var ivd = new D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { FourCC = 0, ViewDimension = 1 };
                if (_vidDev.CreateVideoProcessorInputView(pBgraTex, _pVpEnum, ref ivd, out pInView) < 0 || pInView == IntPtr.Zero) return;
                RECT srcR = new RECT { Right = _srcW, Bottom = _srcH }, dstR = new RECT { Right = _outW, Bottom = _outH };
                _vidCtx.VideoProcessorSetStreamSourceRect(_pVp, 0, true, ref srcR);
                _vidCtx.VideoProcessorSetStreamDestRect(_pVp, 0, true, ref dstR);
                _vidCtx.VideoProcessorSetOutputTargetRect(_pVp, true, ref dstR);
                _vidCtx.VideoProcessorSetStreamAutoProcessingMode(_pVp, 0, false);
                uint screen = 32, stream = 20; // full range RGB, and BT.709 from 16 to 235
                _vidCtx.VideoProcessorSetStreamColorSpace(_pVp, 0, ref screen);
                _vidCtx.VideoProcessorSetOutputColorSpace(_pVp, ref stream);
                var st = new D3D11_VIDEO_PROCESSOR_STREAM { Enable = 1, pInputSurface = pInView };
                if (_vidCtx.VideoProcessorBlt(_pVp, _pNv12OutView, 0, 1, ref st) < 0) return;
            }
            finally { ReleaseCom(ref pInView); }

            IMFSample sample;
            if (MFCreateSample(out sample) < 0) return;
            IMFMediaBuffer buf = null;
            IntPtr pCloneTex = IntPtr.Zero;
            try
            {
                if (_useDxgiInput)
                {
                    IntPtr pSlotTex = _nv12Pool[_nv12PoolIdx];
                    _nv12PoolIdx = (_nv12PoolIdx + 1) % _nv12Pool.Length;
                    if (pSlotTex == IntPtr.Zero)
                    {
                        var td = new D3D11_TEXTURE2D_DESC { Width = (uint)_outW, Height = (uint)_outH, MipLevels = 1, ArraySize = 1, Format = 103, SampleDesc = new DXGI_SAMPLE_DESC { Count = 1 }, BindFlags = 0x08 };
                        if (_d3dDev.CreateTexture2D(ref td, IntPtr.Zero, out pCloneTex) < 0) { Marshal.ReleaseComObject(sample); return; }
                        pSlotTex = pCloneTex;
                    }
                    _d3dCtx.CopyResource(pSlotTex, _pNv12Tex);
                    _d3dCtx.Flush();
                    Guid gTex = IID_ID3D11Texture2D;
                    if (MFCreateDXGISurfaceBuffer(ref gTex, pSlotTex, 0, false, out buf) < 0) { Marshal.ReleaseComObject(sample); return; }
                    IMF2DBuffer b2d = buf as IMF2DBuffer;
                    if (b2d != null) { uint cl; if (b2d.GetContiguousLength(out cl) == 0) buf.SetCurrentLength(cl); }
                }
                else
                {
                    if (_pStagingNv12 == IntPtr.Zero) { Marshal.ReleaseComObject(sample); return; }
                    _d3dCtx.CopyResource(_pStagingNv12, _pNv12Tex);
                    D3D11_MAPPED_SUBRESOURCE map;
                    if (_d3dCtx.Map(_pStagingNv12, 0, 1, 0, out map) < 0) { Marshal.ReleaseComObject(sample); return; }
                    try
                    {
                        int nv12Size = _outW * _outH * 3 / 2;
                        if (MFCreateMemoryBuffer((uint)nv12Size, out buf) < 0) { Marshal.ReleaseComObject(sample); return; }
                        IntPtr dstPtr; uint maxL, curL;
                        if (buf.Lock(out dstPtr, out maxL, out curL) == 0)
                        {
                            int rows = _outH + _outH / 2;
                            byte[] rowTmp = new byte[_outW];
                            for (int r = 0; r < rows; r++)
                            {
                                Marshal.Copy(new IntPtr(map.pData.ToInt64() + (long)r * map.RowPitch), rowTmp, 0, _outW);
                                Marshal.Copy(rowTmp, 0, new IntPtr(dstPtr.ToInt64() + (long)r * _outW), _outW);
                            }
                            buf.Unlock();
                            buf.SetCurrentLength((uint)nv12Size);
                        }
                    }
                    finally { _d3dCtx.Unmap(_pStagingNv12, 0); }
                }

                sample.AddBuffer(buf);
                sample.SetSampleTime(_pts);
                sample.SetSampleDuration(_frameDur);
                lock (_began) { if (_began.Count > 60) _began.Clear(); _began[_pts] = Stopwatch.GetTimestamp(); }
                _pts += _frameDur;
                Marshal.ReleaseComObject(buf); buf = null;
                ReleaseCom(ref pCloneTex);

                if (_isAsync)
                {
                    IntPtr pSample = Marshal.GetIUnknownForObject(sample);
                    Marshal.ReleaseComObject(sample);
                    lock (_encLock)
                    {
                        while (_pendingInputSamples.Count >= 2) Marshal.Release(_pendingInputSamples.Dequeue());
                        _pendingInputSamples.Enqueue(pSample);
                        Monitor.Pulse(_encLock);
                    }
                }
                else
                {
                    FeedSyncEncoder(sample);
                    Marshal.ReleaseComObject(sample);
                }
            }
            catch
            {
                if (buf != null) try { Marshal.ReleaseComObject(buf); } catch { }
                ReleaseCom(ref pCloneTex);
                try { Marshal.ReleaseComObject(sample); } catch { }
            }
        }

        private void FeedSyncEncoder(IMFSample sample)
        {
            if (_forceKeyNext) { _forceKeyNext = false; if (_codecApi != null) SetCodecUInt32(CODECAPI_AVEncVideoForceKeyFrame, 1); }
            int hrIn = _encMft.ProcessInput(0, sample, 0);
            if (hrIn == unchecked((int)0xC00D36B5)) { DrainSyncOutput(); _encMft.ProcessInput(0, sample, 0); }
            DrainSyncOutput();
        }

        private void DrainSyncOutput()
        {
            MFT_OUTPUT_STREAM_INFO osi;
            if (_encMft.GetOutputStreamInfo(0, out osi) < 0) return;
            bool mftProvides = (osi.dwFlags & 0x100u) != 0 || (osi.dwFlags & 0x200u) != 0;
            while (_alive)
            {
                IMFSample outSamp = null; IMFMediaBuffer outBuf = null;
                MFT_OUTPUT_DATA_BUFFER odb = new MFT_OUTPUT_DATA_BUFFER { dwStreamID = 0 };
                if (!mftProvides)
                {
                    if (MFCreateSample(out outSamp) < 0) break;
                    if (MFCreateMemoryBuffer(Math.Max(256u * 1024u, osi.cbSize), out outBuf) < 0) { Marshal.ReleaseComObject(outSamp); break; }
                    outSamp.AddBuffer(outBuf);
                    odb.pSample = Marshal.GetIUnknownForObject(outSamp);
                }
                uint status;
                int hr = _encMft.ProcessOutput(0, 1, ref odb, out status);
                if (odb.pEvents != IntPtr.Zero) Marshal.Release(odb.pEvents);
                if (hr == unchecked((int)0xC00D6D61))
                {
                    if (!mftProvides) { if (odb.pSample != IntPtr.Zero) Marshal.Release(odb.pSample); if (outBuf != null) Marshal.ReleaseComObject(outBuf); if (outSamp != null) Marshal.ReleaseComObject(outSamp); }
                    AcceptOutputStreamChange();
                    continue;
                }
                if (hr == unchecked((int)0xC00D6D72) || hr < 0)
                {
                    if (!mftProvides) { if (odb.pSample != IntPtr.Zero) Marshal.Release(odb.pSample); if (outBuf != null) Marshal.ReleaseComObject(outBuf); if (outSamp != null) Marshal.ReleaseComObject(outSamp); }
                    break;
                }
                if (odb.pSample != IntPtr.Zero) { EmitEncodedSample(odb.pSample); Marshal.Release(odb.pSample); }
                if (!mftProvides) { if (outBuf != null) Marshal.ReleaseComObject(outBuf); if (outSamp != null) Marshal.ReleaseComObject(outSamp); }
            }
        }

        private void AsyncEventLoop()
        {
            while (_alive)
            {
                IMFMediaEvent ev = null;
                try
                {
                    int hr = _eventGen.GetEvent(0, out ev);
                    if (hr < 0 || ev == null) break;
                    uint evType; ev.GetType(out evType);
                    Marshal.ReleaseComObject(ev); ev = null;

                    if (evType == 601) // METransformNeedInput
                    {
                        IntPtr pSamp = IntPtr.Zero;
                        lock (_encLock)
                        {
                            while (_alive && _pendingInputSamples.Count == 0) Monitor.Wait(_encLock, 50);
                            if (!_alive) break;
                            if (_pendingInputSamples.Count > 0) pSamp = _pendingInputSamples.Dequeue();
                        }
                        if (pSamp != IntPtr.Zero)
                        {
                            IMFSample s = (IMFSample)Marshal.GetObjectForIUnknown(pSamp);
                            try
                            {
                                if (_forceKeyNext) { _forceKeyNext = false; if (_codecApi != null) SetCodecUInt32(CODECAPI_AVEncVideoForceKeyFrame, 1); }
                                _encMft.ProcessInput(0, s, 0);
                            }
                            finally { Marshal.ReleaseComObject(s); Marshal.Release(pSamp); }
                        }
                    }
                    else if (evType == 602) // METransformHaveOutput
                    {
                        for (int attempt = 0; attempt < 2; attempt++)
                        {
                            MFT_OUTPUT_STREAM_INFO osi;
                            bool mftProvides = true;
                            if (_encMft.GetOutputStreamInfo(0, out osi) == 0)
                                mftProvides = (osi.dwFlags & 0x100u) != 0 || (osi.dwFlags & 0x200u) != 0;
                            IMFSample outSamp = null; IMFMediaBuffer outBuf = null;
                            MFT_OUTPUT_DATA_BUFFER odb = new MFT_OUTPUT_DATA_BUFFER { dwStreamID = 0 };
                            if (!mftProvides && MFCreateSample(out outSamp) == 0 && MFCreateMemoryBuffer(Math.Max(256u * 1024u, osi.cbSize), out outBuf) == 0)
                            {
                                outSamp.AddBuffer(outBuf);
                                odb.pSample = Marshal.GetIUnknownForObject(outSamp);
                            }
                            uint status;
                            int hrOut = _encMft.ProcessOutput(0, 1, ref odb, out status);
                            if (odb.pEvents != IntPtr.Zero) Marshal.Release(odb.pEvents);
                            if (hrOut == unchecked((int)0xC00D6D61))
                            {
                                if (!mftProvides && odb.pSample != IntPtr.Zero) Marshal.Release(odb.pSample);
                                if (outBuf != null) Marshal.ReleaseComObject(outBuf);
                                if (outSamp != null) Marshal.ReleaseComObject(outSamp);
                                AcceptOutputStreamChange();
                                continue;
                            }
                            if (hrOut == 0 && odb.pSample != IntPtr.Zero) { EmitEncodedSample(odb.pSample); Marshal.Release(odb.pSample); }
                            else if (!mftProvides && odb.pSample != IntPtr.Zero) Marshal.Release(odb.pSample);
                            if (outBuf != null) Marshal.ReleaseComObject(outBuf);
                            if (outSamp != null) Marshal.ReleaseComObject(outSamp);
                            break;
                        }
                    }
                }
                catch { if (ev != null) try { Marshal.ReleaseComObject(ev); } catch { } if (!_alive) break; }
            }
        }

        private void AcceptOutputStreamChange()
        {
            try
            {
                IMFMediaType newOut;
                if (_encMft.GetOutputAvailableType(0, 0, out newOut) == 0 && newOut != null)
                {
                    _encMft.SetOutputType(0, newOut, 0);
                    Marshal.ReleaseComObject(newOut);
                }
            }
            catch { }
        }

        private void EmitEncodedSample(IntPtr pSample)
        {
            IMFSample samp = null; IMFMediaBuffer buf = null;
            try
            {
                samp = (IMFSample)Marshal.GetObjectForIUnknown(pSample);
                long stamp, began;
                if (samp.GetSampleTime(out stamp) == 0) lock (_began) if (_began.TryGetValue(stamp, out began)) { _began.Remove(stamp); Times.Add(Stopwatch.GetTimestamp() - began); }
                uint isClean = 0; Guid kClean = MFSampleExtension_CleanPoint;
                bool isKey = (samp.GetUINT32(ref kClean, out isClean) == 0 && isClean != 0);
                if (samp.ConvertToContiguousBuffer(out buf) == 0 && buf != null)
                {
                    IntPtr ptr; uint maxL, curL;
                    if (buf.Lock(out ptr, out maxL, out curL) == 0)
                    {
                        try
                        {
                            if (curL > 0)
                            {
                                byte[] au = new byte[curL];
                                Marshal.Copy(ptr, au, 0, (int)curL);
                                Action<byte[], bool> cb = _onAnnexB;
                                if (cb != null) cb(au, isKey);
                            }
                        }
                        finally { buf.Unlock(); }
                    }
                }
            }
            catch { }
            finally
            {
                if (buf != null) try { Marshal.ReleaseComObject(buf); } catch { }
                if (samp != null) try { Marshal.ReleaseComObject(samp); } catch { }
            }
        }

        private void SetCodecUInt32(Guid id, uint val) { try { object o = val; _codecApi.SetValue(ref id, ref o); } catch { } }
        private void SetCodecBool(Guid id, bool val) { try { object o = val; _codecApi.SetValue(ref id, ref o); } catch { } }

        private void ReleaseEncoderOnly()
        {
            if (_encMft != null)
            {
                try { _encMft.ProcessMessage(0x10000004, IntPtr.Zero); } catch { }
                try { IMFShutdown sh = _encMft as IMFShutdown; if (sh != null) sh.Shutdown(); } catch { }
                try { Marshal.ReleaseComObject(_encMft); } catch { }
                _encMft = null;
            }
            _codecApi = null; _eventGen = null;
        }

        public void Dispose()
        {
            _alive = false;
            lock (_encLock) { while (_pendingInputSamples.Count > 0) Marshal.Release(_pendingInputSamples.Dequeue()); Monitor.PulseAll(_encLock); }
            ReleaseEncoderOnly();
            if (_asyncEventThread != null && _asyncEventThread.IsAlive) { try { _asyncEventThread.Join(300); } catch { } }
            for (int i = 0; i < _nv12Pool.Length; i++) ReleaseCom(ref _nv12Pool[i]);
            ReleaseCom(ref _pNv12OutView); ReleaseCom(ref _pVp); ReleaseCom(ref _pVpEnum); ReleaseCom(ref _pStagingNv12); ReleaseCom(ref _pNv12Tex);
            if (_vidCtx != null) { try { Marshal.ReleaseComObject(_vidCtx); } catch { } _vidCtx = null; }
            if (_vidDev != null) { try { Marshal.ReleaseComObject(_vidDev); } catch { } _vidDev = null; }
            ReleaseCom(ref _pVidCtx); ReleaseCom(ref _pVidDev);
            if (_d3dCtx != null) { try { Marshal.ReleaseComObject(_d3dCtx); } catch { } _d3dCtx = null; }
            if (_d3dDev != null) { try { Marshal.ReleaseComObject(_d3dDev); } catch { } _d3dDev = null; }
        }
    }
    #endregion

    #region Active Remote Host Session
    private sealed class WinClientSession
    {
        private struct OutPacket { public byte Type; public byte[] Payload; public byte Kind; public long At; } // Kind: 0=ctrl, 1=video, 2=audio

        private readonly TcpClient _tcp;
        private readonly PacketChannel _channel;
        private readonly object _stateLock = new object();
        private readonly object _qLock = new object();
        private readonly Queue<OutPacket> _sendQ = new Queue<OutPacket>();

        private List<MonitorDesc> _monitors;
        private int _curMonIdx = 0, _streamW, _streamH, _maxBitrate, _curBitrate;
        private readonly int _baseFps;
        private readonly bool _isWan;
        private readonly bool _isFast;
        private byte _qualityMode, _activeTier;
        private volatile bool _alive = true, _ending = false, _videoPaused = false, _reconfigNeeded = false, _refreshMonitors = false, _reportMetrics = false;
        private volatile int _targetMonIdx = 0;
        private volatile byte _targetTier = 1;

        private uint _sentFrames = 0, _ackedFrames = 0, _maxInFlightInSec = 0;
        private ushort _receivedClicks = 0;
        private bool _clientSupportsAck = false;
        private long _lastFrameSentTick = 0, _lastSwitchTick = 0;
        private int _pendingVideoFrames = 0, _pendingAudio = 0, _congestedStreak = 0, _clearStreak = 0, _droppedInSec = 0, _sentInSec = 0, _autoCongestSecs = 0, _autoClearSecs = 0;
        private readonly VideoMean _captureTimes = new VideoMean(), _encodeTimes = new VideoMean(), _writeTimes = new VideoMean(), _ackTimes = new VideoMean();
        private readonly Queue<KeyValuePair<uint, long>> _sentAt = new Queue<KeyValuePair<uint, long>>(); // not confirmed yet
        private string _lastClipText = "";
        private uint _lastClipSeq = 0;
        private H264Encoder _encoder;
        private FileExchange _copies, _drops;
        private WinHostAudioCapture _audioCapture;
        private readonly WinPrivacyShield _privacyShield = new WinPrivacyShield(INJECTED_EXTRA_INFO);
        private Action _onDone;
        private readonly ManualResetEvent _capDone = new ManualResetEvent(false);
        private Thread _capThread;

        public WinClientSession(TcpClient tcp, PacketChannel channel, List<MonitorDesc> mons, int outW, int outH, int baseFps, bool isWan, bool isFast, byte initialTier)
        {
            _tcp = tcp; _channel = channel; _monitors = mons; _streamW = outW; _streamH = outH;
            _baseFps = baseFps; _isWan = isWan; _isFast = isFast; _activeTier = initialTier; _targetTier = initialTier;
            _qualityMode = (initialTier == 4) ? (byte)4 : (byte)0;
            _maxBitrate = TierBitrate(initialTier, isWan, isFast); _curBitrate = _maxBitrate;
            _lastClipSeq = GetClipboardSequenceNumber();
        }

        public void StartAsync(Action onDone)
        {
            _onDone = onDone;
            if (_channel.IsEncrypted)
            {
                _copies = CreateExchange(PKT_FILE);
                _drops = CreateExchange(PKT_DROP);
            }
            WakeDisplayNudge();
            new Thread(SendLoop) { IsBackground = true, Name = "WinHostSend" }.Start();
            _capThread = new Thread(CaptureAndEncodeLoop) { IsBackground = true, Name = "WinHostCap" };
            _capThread.Start();
            new Thread(ClipboardAndAutoLoop) { IsBackground = true, Name = "WinHostAux" }.Start();
            new Thread(ReceiveLoop) { IsBackground = true, Name = "WinHostRecv" }.Start();
            ReportControlStatus();
            SendPrivacyState();
        }

        private void SendPrivacyState()
        {
            var st = new HostPrivacyState { Supported = _privacyShield.IsSupported, Active = _privacyShield.IsActive };
            EnqueuePacket(PKT_PRIVACY_STATE, st.ToPayload(), 0);
        }

        private void SetPrivacyShield(bool enable)
        {
            if (enable)
            {
                _privacyShield.Enable(() => { if (_alive) SendPrivacyState(); });
            }
            else
            {
                _privacyShield.Disable();
            }
            SendPrivacyState();
        }

        private FileExchange CreateExchange(byte pktType)
        {
            return new FileExchange(
                slow: _isWan,
                send: data => EnqueuePacket(pktType, data, 0),
                deliver: (purpose, paths) =>
                {
                    if (!_alive) throw new TransferException("连接已断开。");
                    if (purpose == "drop")
                    {
                        WinClipboardFiles.MoveToDownloads(paths);
                        return "已存到对方的「下载」";
                    }
                    uint seq;
                    using (var owner = new WinClipboardFiles.Owner()) seq = WinClipboardFiles.WriteFilesOrImage(owner.Window, purpose, paths);
                    lock (_stateLock) { _lastClipSeq = seq; _lastClipText = ""; }
                    return "已放入对方的剪贴板";
                },
                status: _ => { },
                accepts: purpose => (purpose == "drop") == (pktType == PKT_DROP)
            );
        }

        private void SetAudio(byte mode)
        {
            if (!_channel.IsEncrypted || mode < 1 || mode > 2)
            {
                WinHostAudioCapture old;
                lock (_stateLock) { old = _audioCapture; _audioCapture = null; }
                if (old != null) old.Stop();
                WinHostSpeaker.RestoreFor(this);
                return;
            }
            lock (_stateLock)
            {
                if (_alive && _audioCapture == null)
                {
                    _audioCapture = new WinHostAudioCapture(_isWan, pkt => SendAudioPacket(pkt));
                }
            }
            if (mode == 1) WinHostSpeaker.MuteFor(this);
            else WinHostSpeaker.RestoreFor(this);
            if (!_alive) WinHostSpeaker.RestoreFor(this);
        }

        private void SendAudioPacket(byte[] pkt)
        {
            if (!_alive || _ending || pkt == null || pkt.Length == 0) return;
            lock (_qLock)
            {
                if (_pendingAudio >= 10) return; // Drop stale audio if socket is congested
                _pendingAudio++;
                _sendQ.Enqueue(new OutPacket { Type = PKT_AUDIO, Payload = pkt, Kind = 2 });
                Monitor.Pulse(_qLock);
            }
        }

        private void ReportControlStatus()
        {
            bool isMain; ushort clicks;
            lock (_stateLock)
            {
                isMain = (_curMonIdx >= 0 && _curMonIdx < _monitors.Count) ? _monitors[_curMonIdx].IsPrimary : true;
                clicks = _receivedClicks;
            }
            var st = new HostControlStatus
            {
                CanPost = true,
                Accessibility = true,
                Virtual = false,
                Main = isMain,
                Clicks = clicks,
                Sharp = true,
                Rec709 = true
            };
            EnqueuePacket(PKT_CONTROL_STATUS, st.ToPayload(), 0);
        }

        public void WaitCaptureStopped(int timeoutMs)
        {
            if (_capThread != null && Thread.CurrentThread != _capThread)
            {
                try { _capDone.WaitOne(timeoutMs); } catch { }
            }
        }

        // Politely send PKT_BYE (1=replaced/stopped, 2=restarting) so v5.0 viewers know whether to auto-reconnect!
        public void End(byte reason)
        {
            if (!_alive) return;
            _ending = true;
            try
            {
                _channel.Send(PKT_BYE, new byte[] { reason });
                _tcp.Client.Shutdown(SocketShutdown.Send);
                double limit = LanProto.SteadyTime() + 0.3;
                while (_alive && LanProto.SteadyTime() < limit) Thread.Sleep(5);
            }
            catch { }
            Stop();
        }

        public void Stop()
        {
            if (!_alive) return;
            _alive = false;
            WinHostAudioCapture audio;
            FileExchange cpy, drp;
            lock (_stateLock)
            {
                audio = _audioCapture; _audioCapture = null;
                cpy = _copies; _copies = null;
                drp = _drops; _drops = null;
            }
            if (audio != null) audio.Stop();
            WinHostSpeaker.RestoreFor(this);
            try { _privacyShield.Disable(); } catch { }
            if (cpy != null) cpy.Close();
            if (drp != null) drp.Close();

            // Safety: release any modifiers/mouse buttons held if controller drops mid-drag or mid-shortcut!
            try
            {
                InjectKey(0x10, 0, false, false);
                InjectKey(0x11, 0, false, false);
                InjectKey(0x12, 0, false, false);
                InjectKey(0x5B, 0, false, true);
                INPUT mu = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = 0x0004u | 0x0010u | 0x0040u, dwExtraInfo = INJECTED_EXTRA_INFO } } };
                SendInput(1, ref mu, Marshal.SizeOf(typeof(INPUT)));
            }
            catch { }
            lock (_qLock) { _sendQ.Clear(); Monitor.PulseAll(_qLock); }
            try { _tcp.Client.Shutdown(SocketShutdown.Both); } catch { }
            try { _tcp.Close(); } catch { }
            try { _channel.Dispose(); } catch { }
            Action cb = _onDone; if (cb != null) cb();
        }

        private void EnqueuePacket(byte type, byte[] payload, byte kind)
        {
            if (!_alive || _ending) return;
            lock (_qLock)
            {
                if (kind == 1) { _pendingVideoFrames++; _sentFrames++; _sentInSec++; _lastFrameSentTick = Stopwatch.GetTimestamp(); if (_sentAt.Count < 240) _sentAt.Enqueue(new KeyValuePair<uint, long>(_sentFrames, _lastFrameSentTick)); }
                _sendQ.Enqueue(new OutPacket { Type = type, Payload = payload, Kind = kind, At = Stopwatch.GetTimestamp() });
                Monitor.Pulse(_qLock);
            }
        }

        private void SendLoop()
        {
            while (_alive)
            {
                OutPacket item;
                bool hasItem = false;
                lock (_qLock)
                {
                    while (_alive && _sendQ.Count == 0) Monitor.Wait(_qLock, 100);
                    if (!_alive) break;
                    if (_sendQ.Count > 0) { item = _sendQ.Dequeue(); hasItem = true; }
                    else item = default(OutPacket);
                }
                if (!hasItem || _ending) continue;
                try
                {
                    if (!_channel.Send(item.Type, item.Payload)) { Stop(); break; }
                }
                catch { Stop(); break; }
                finally
                {
                    if (item.Kind == 1) { lock (_qLock) { _pendingVideoFrames--; } _writeTimes.Add(Stopwatch.GetTimestamp() - item.At); }
                    else if (item.Kind == 2) lock (_qLock) { _pendingAudio = Math.Max(0, _pendingAudio - 1); }
                }
            }
        }

        private void SendStreamInfo()
        {
            StringBuilder sb = new StringBuilder();
            List<MonitorDesc> snap; int idx, w, h; byte qm, at;
            lock (_stateLock) { snap = new List<MonitorDesc>(_monitors); idx = _curMonIdx; w = _streamW; h = _streamH; qm = _qualityMode; at = _activeTier; }
            for (int i = 0; i < snap.Count; i++) { if (i > 0) sb.Append('\n'); sb.Append(snap[i].Label); }
            byte[] nb = Encoding.UTF8.GetBytes(sb.ToString());
            byte[] p = new byte[8 + nb.Length];
            p[0] = (byte)idx; p[1] = (byte)snap.Count; WriteUInt16BE(p, 2, (ushort)w); WriteUInt16BE(p, 4, (ushort)h); p[6] = qm; p[7] = at;
            Buffer.BlockCopy(nb, 0, p, 8, nb.Length);
            EnqueuePacket(PKT_STREAM_INFO, p, 0);
        }

        private void CaptureAndEncodeLoop()
        {
            IntPtr pD3dDev = IntPtr.Zero, pD3dCtx = IntPtr.Zero, pDxgiMgr = IntPtr.Zero, pDupl = IntPtr.Zero, pCleanDesktop = IntPtr.Zero, pCursorDesktop = IntPtr.Zero;
            ID3D11Device d3dDev = null; ID3D11DeviceContext d3dCtx = null; IDXGIOutputDuplication dupl = null;
            // Keep display awake while an active remote control session is running!
            try { SetThreadExecutionState(0x80000000u | 0x00000001u | 0x00000002u); } catch { }
            try
            {
                int[] levels = { 0xb100, 0xb000, 0xa100 }; int fl;
                if (D3D11CreateDevice(IntPtr.Zero, 1, IntPtr.Zero, 0x820, levels, (uint)levels.Length, 7, out pD3dDev, out fl, out pD3dCtx) < 0) { Stop(); return; }
                d3dDev = (ID3D11Device)Marshal.GetObjectForIUnknown(pD3dDev);
                d3dCtx = (ID3D11DeviceContext)Marshal.GetObjectForIUnknown(pD3dCtx);

                IntPtr pMt; Guid gMt = IID_ID3D11Multithread;
                if (Marshal.QueryInterface(pD3dCtx, ref gMt, out pMt) == 0 && pMt != IntPtr.Zero)
                {
                    var mt = (ID3D11Multithread)Marshal.GetObjectForIUnknown(pMt); mt.SetMultithreadProtected(true);
                    Marshal.ReleaseComObject(mt); Marshal.Release(pMt);
                }
                uint token;
                if (MFCreateDXGIDeviceManager(out token, out pDxgiMgr) == 0 && pDxgiMgr != IntPtr.Zero)
                {
                    var mgr = (IMFDXGIDeviceManager)Marshal.GetObjectForIUnknown(pDxgiMgr); mgr.ResetDevice(pD3dDev, token);
                    Marshal.ReleaseComObject(mgr);
                }

                int activeMonW = 0, activeMonH = 0, activeFps = TierFps(_activeTier, _baseFps), duplFailCount = 0;
                MonitorDesc curMon = _monitors[0];
                bool needInit = true, useBitBlt = false, haveInitial = false;
                long lastCapTick = 0;

                while (_alive)
                {
                    if (_reconfigNeeded || needInit)
                    {
                        _reconfigNeeded = false; needInit = false;
                        if (_refreshMonitors) { _refreshMonitors = false; var nm = EnumerateMonitors(); if (nm.Count > 0) lock (_stateLock) { _monitors = nm; } }
                        lock (_stateLock)
                        {
                            int mIdx = ((_targetMonIdx % _monitors.Count) + _monitors.Count) % _monitors.Count;
                            byte tier = Math.Max((byte)1, Math.Min((byte)6, _targetTier));
                            _curMonIdx = mIdx; _activeTier = tier; curMon = _monitors[mIdx];
                            ComputeStreamSize(curMon.Width, curMon.Height, tier, out _streamW, out _streamH);
                            activeFps = TierFps(tier, _baseFps);
                            _maxBitrate = TierBitrate(tier, _isWan, _isFast); _curBitrate = _maxBitrate;
                            _congestedStreak = 0; _clearStreak = 0; _autoCongestSecs = 0; _autoClearSecs = 0;
                            _droppedInSec = 0; _sentInSec = 0; _maxInFlightInSec = 0; _lastSwitchTick = Stopwatch.GetTimestamp();
                        }

                        if (dupl != null) { try { Marshal.ReleaseComObject(dupl); } catch { } dupl = null; }
                        ReleaseCom(ref pDupl); ReleaseCom(ref pCleanDesktop); ReleaseCom(ref pCursorDesktop);
                        if (_encoder != null) { _encoder.Dispose(); _encoder = null; }

                        activeMonW = curMon.Width; activeMonH = curMon.Height;
                        var cleanDesc = new D3D11_TEXTURE2D_DESC
                        {
                            Width = (uint)activeMonW, Height = (uint)activeMonH, MipLevels = 1, ArraySize = 1, Format = 87,
                            SampleDesc = new DXGI_SAMPLE_DESC { Count = 1 }, BindFlags = 0x20 | 0x08
                        };
                        var cursorDesc = new D3D11_TEXTURE2D_DESC
                        {
                            Width = (uint)activeMonW, Height = (uint)activeMonH, MipLevels = 1, ArraySize = 1, Format = 87,
                            SampleDesc = new DXGI_SAMPLE_DESC { Count = 1 }, BindFlags = 0x20 | 0x08, MiscFlags = 0x200
                        };
                        if (d3dDev.CreateTexture2D(ref cleanDesc, IntPtr.Zero, out pCleanDesktop) < 0) { Stop(); break; }
                        if (d3dDev.CreateTexture2D(ref cursorDesc, IntPtr.Zero, out pCursorDesktop) < 0) { Stop(); break; }

                        useBitBlt = !TryCreateDuplication(pD3dDev, curMon, out pDupl, out dupl);
                        haveInitial = CaptureViaBitBlt(pCursorDesktop, curMon, false);
                        if (haveInitial) d3dCtx.CopyResource(pCleanDesktop, pCursorDesktop);
                        duplFailCount = 0;

                        _encoder = new H264Encoder { Times = _encodeTimes };
                        if (!_encoder.Init(pD3dDev, pD3dCtx, pDxgiMgr, activeMonW, activeMonH, _streamW, _streamH, activeFps, _curBitrate, OnEncodedAU))
                        {
                            if (_activeTier < 5) { Stop(); break; }
                            // This encoder cannot do as much.
                            lock (_stateLock) { if (_targetTier == _activeTier) { _targetTier = 1; if (_qualityMode > 4) _qualityMode = 1; } }
                            needInit = true;
                            continue;
                        }
                        SendStreamInfo();
                        ReportControlStatus();
                        _encoder.RequestKeyframe();
                    }

                    if (_videoPaused) { Thread.Sleep(50); continue; }

                    long now = Stopwatch.GetTimestamp();
                    long interval = Stopwatch.Frequency / Math.Max(5, activeFps);
                    if (now - lastCapTick < interval)
                    {
                        int waitMs = (int)((interval - (now - lastCapTick)) * 1000 / Stopwatch.Frequency);
                        if (waitMs > 1) Thread.Sleep(Math.Min(waitMs, 40));
                        continue;
                    }

                    bool skip = false; int newBps = 0;
                    lock (_qLock)
                    {
                        uint inFlight = _sentFrames - _ackedFrames;
                        if (inFlight > _maxInFlightInSec) _maxInFlightInSec = inFlight;
                        bool useAck = _isWan && _clientSupportsAck;
                        bool stalled = (now - _lastFrameSentTick) > Stopwatch.Frequency * 12 / 10;
                        if (_pendingVideoFrames >= 2 || (useAck && inFlight >= 6 && !stalled))
                        {
                            _droppedInSec++; skip = true;
                            if (useAck && inFlight >= 6)
                            {
                                _congestedStreak++; _clearStreak = 0;
                                int minBps = (_activeTier == 3) ? 650000 : 1100000;
                                if (_congestedStreak >= 12 && _curBitrate > minBps)
                                {
                                    _congestedStreak = 0; _curBitrate = Math.Max(minBps, (int)(_curBitrate * 0.75)); newBps = _curBitrate;
                                }
                            }
                        }
                        else if (useAck && inFlight <= 2)
                        {
                            _clearStreak++; _congestedStreak = 0;
                            if (_clearStreak >= 75 && _curBitrate < _maxBitrate)
                            {
                                _clearStreak = 0; _curBitrate = Math.Min(_maxBitrate, _curBitrate + 300000); newBps = _curBitrate;
                            }
                        }
                    }
                    if (newBps > 0 && _encoder != null) _encoder.UpdateBitrate(newBps);
                    if (skip) { Thread.Sleep(4); continue; }

                    lastCapTick = Stopwatch.GetTimestamp();
                    bool gotFrame = false;
                    long captured = lastCapTick;

                    if (!useBitBlt && dupl != null)
                    {
                        DXGI_OUTDUPL_FRAME_INFO fi; IntPtr pRes = IntPtr.Zero;
                        int hr = dupl.AcquireNextFrame(16, out fi, out pRes);
                        captured = Stopwatch.GetTimestamp();
                        if (hr == 0 && pRes != IntPtr.Zero)
                        {
                            IntPtr pTex = IntPtr.Zero;
                            try
                            {
                                Guid gTex = IID_ID3D11Texture2D;
                                if (Marshal.QueryInterface(pRes, ref gTex, out pTex) == 0 && pTex != IntPtr.Zero)
                                {
                                    d3dCtx.CopyResource(pCleanDesktop, pTex); gotFrame = true; haveInitial = true;
                                }
                            }
                            finally { ReleaseCom(ref pTex); ReleaseCom(ref pRes); try { dupl.ReleaseFrame(); } catch { } }
                            duplFailCount = 0;
                        }
                        else if (hr == unchecked((int)0x887A0027))
                        {
                            if (!haveInitial)
                            {
                                haveInitial = CaptureViaBitBlt(pCursorDesktop, curMon, false);
                                if (haveInitial) d3dCtx.CopyResource(pCleanDesktop, pCursorDesktop);
                            }
                            bool needKeyNow = (_encoder != null && _encoder.HasPendingKeyframe);
                            gotFrame = haveInitial && (needKeyNow || (lastCapTick - _lastFrameSentTick) >= (Stopwatch.Frequency / Math.Max(2, Math.Min(15, activeFps))));
                        }
                        else if (++duplFailCount >= 3)
                        {
                            if (dupl != null) { try { Marshal.ReleaseComObject(dupl); } catch { } dupl = null; }
                            ReleaseCom(ref pDupl);
                            useBitBlt = !TryCreateDuplication(pD3dDev, curMon, out pDupl, out dupl);
                        }
                    }

                    if (useBitBlt)
                    {
                        gotFrame = CaptureViaBitBlt(pCursorDesktop, curMon, true);
                        if (++duplFailCount >= activeFps * 4)
                        {
                            duplFailCount = 0;
                            if (TryCreateDuplication(pD3dDev, curMon, out pDupl, out dupl)) useBitBlt = false;
                        }
                    }

                    if (gotFrame && _encoder != null)
                    {
                        if (useBitBlt) captured = lastCapTick;
                        if (!useBitBlt)
                        {
                            // Always copy from spotless clean desktop BEFORE drawing cursor -> ZERO cursor ghosting/trails!
                            d3dCtx.CopyResource(pCursorDesktop, pCleanDesktop);
                            OverlayCursorOnTexture(pCursorDesktop, curMon);
                        }
                        _captureTimes.Add(Stopwatch.GetTimestamp() - captured);
                        _encoder.EncodeBgraTexture(pCursorDesktop);
                    }
                }
            }
            catch { }
            finally
            {
                try { SetThreadExecutionState(0x80000000u); } catch { }
                if (_encoder != null) { _encoder.Dispose(); _encoder = null; }
                if (dupl != null) { try { Marshal.ReleaseComObject(dupl); } catch { } }
                ReleaseCom(ref pDupl); ReleaseCom(ref pCleanDesktop); ReleaseCom(ref pCursorDesktop); ReleaseCom(ref pDxgiMgr);
                if (d3dCtx != null) { try { Marshal.ReleaseComObject(d3dCtx); } catch { } }
                if (d3dDev != null) { try { Marshal.ReleaseComObject(d3dDev); } catch { } }
                ReleaseCom(ref pD3dCtx); ReleaseCom(ref pD3dDev);
                try { _capDone.Set(); } catch { }
            }
        }

        private static bool TryCreateDuplication(IntPtr pD3dDev, MonitorDesc mon, out IntPtr pDupl, out IDXGIOutputDuplication dupl)
        {
            pDupl = IntPtr.Zero; dupl = null; IntPtr pDxgiDev = IntPtr.Zero, pAdapter = IntPtr.Zero;
            try
            {
                Guid gDev = IID_IDXGIDevice;
                if (Marshal.QueryInterface(pD3dDev, ref gDev, out pDxgiDev) < 0) return false;
                var dxgiDev = (IDXGIDevice)Marshal.GetObjectForIUnknown(pDxgiDev);
                try { if (dxgiDev.GetAdapter(out pAdapter) < 0 || pAdapter == IntPtr.Zero) return false; }
                finally { Marshal.ReleaseComObject(dxgiDev); }
                var adapter = (IDXGIAdapter)Marshal.GetObjectForIUnknown(pAdapter);
                try
                {
                    for (uint i = 0; i < 8; i++)
                    {
                        IntPtr pOut;
                        if (adapter.EnumOutputs(i, out pOut) < 0 || pOut == IntPtr.Zero) break;
                        try
                        {
                            var o = (IDXGIOutput)Marshal.GetObjectForIUnknown(pOut);
                            DXGI_OUTPUT_DESC od; int hrD = o.GetDesc(out od); Marshal.ReleaseComObject(o);
                            if (hrD == 0 && od.DesktopCoordinates.Left == mon.Left && od.DesktopCoordinates.Top == mon.Top)
                            {
                                IntPtr pOut1; Guid gOut1 = IID_IDXGIOutput1;
                                if (Marshal.QueryInterface(pOut, ref gOut1, out pOut1) == 0 && pOut1 != IntPtr.Zero)
                                {
                                    var o1 = (IDXGIOutput1)Marshal.GetObjectForIUnknown(pOut1);
                                    int hrDup = o1.DuplicateOutput(pD3dDev, out pDupl);
                                    Marshal.ReleaseComObject(o1); Marshal.Release(pOut1);
                                    if (hrDup == 0 && pDupl != IntPtr.Zero) { dupl = (IDXGIOutputDuplication)Marshal.GetObjectForIUnknown(pDupl); return true; }
                                }
                            }
                        }
                        finally { Marshal.Release(pOut); }
                    }
                }
                finally { Marshal.ReleaseComObject(adapter); }
            }
            catch { }
            finally { ReleaseCom(ref pAdapter); ReleaseCom(ref pDxgiDev); }
            return false;
        }

        private static bool CaptureViaBitBlt(IntPtr pGdiTex, MonitorDesc mon, bool drawCursor)
        {
            IntPtr pSurf = IntPtr.Zero;
            try
            {
                Guid gSurf = IID_IDXGISurface1;
                if (Marshal.QueryInterface(pGdiTex, ref gSurf, out pSurf) < 0) return false;
                var surf = (IDXGISurface1)Marshal.GetObjectForIUnknown(pSurf);
                try
                {
                    IntPtr dstDc;
                    if (surf.GetDC(true, out dstDc) == 0 && dstDc != IntPtr.Zero)
                    {
                        try
                        {
                            IntPtr scrDc = GetDC(IntPtr.Zero);
                            if (scrDc != IntPtr.Zero) { BitBlt(dstDc, 0, 0, mon.Width, mon.Height, scrDc, mon.Left, mon.Top, 0x40CC0020u); ReleaseDC(IntPtr.Zero, scrDc); }
                            if (drawCursor) DrawLiveCursor(dstDc, mon);
                            return true;
                        }
                        finally { surf.ReleaseDC(IntPtr.Zero); }
                    }
                }
                finally { Marshal.ReleaseComObject(surf); }
            }
            catch { }
            finally { ReleaseCom(ref pSurf); }
            return false;
        }

        private static void OverlayCursorOnTexture(IntPtr pGdiTex, MonitorDesc mon)
        {
            IntPtr pSurf = IntPtr.Zero;
            try
            {
                Guid gSurf = IID_IDXGISurface1;
                if (Marshal.QueryInterface(pGdiTex, ref gSurf, out pSurf) < 0) return;
                var surf = (IDXGISurface1)Marshal.GetObjectForIUnknown(pSurf);
                try
                {
                    IntPtr hdc;
                    if (surf.GetDC(false, out hdc) == 0 && hdc != IntPtr.Zero)
                    {
                        try { DrawLiveCursor(hdc, mon); } finally { surf.ReleaseDC(IntPtr.Zero); }
                    }
                }
                finally { Marshal.ReleaseComObject(surf); }
            }
            catch { }
            finally { ReleaseCom(ref pSurf); }
        }

        private static void DrawLiveCursor(IntPtr hdc, MonitorDesc mon)
        {
            CURSORINFO ci = new CURSORINFO { cbSize = Marshal.SizeOf(typeof(CURSORINFO)) };
            if (!GetCursorInfo(ref ci) || (ci.flags & 1) == 0 || ci.hCursor == IntPtr.Zero) return;
            int cx = ci.ptScreenPos.X - mon.Left, cy = ci.ptScreenPos.Y - mon.Top;
            if (cx < -64 || cy < -64 || cx > mon.Width + 64 || cy > mon.Height + 64) return;
            ICONINFO ii;
            if (GetIconInfo(ci.hCursor, out ii))
            {
                cx -= ii.xHotspot; cy -= ii.yHotspot;
                if (ii.hbmMask != IntPtr.Zero) DeleteObject(ii.hbmMask);
                if (ii.hbmColor != IntPtr.Zero) DeleteObject(ii.hbmColor);
            }
            DrawIconEx(hdc, cx, cy, ci.hCursor, 0, 0, 0, IntPtr.Zero, 0x0003);
        }

        private void OnEncodedAU(byte[] annexB, bool isKey)
        {
            if (!_alive || annexB == null || annexB.Length == 0) return;
            byte[] payload = new byte[1 + annexB.Length];
            payload[0] = (byte)(isKey ? 1 : 0);
            Buffer.BlockCopy(annexB, 0, payload, 1, annexB.Length);
            EnqueuePacket(PKT_H264_AU, payload, 1);
        }

        private void ClipboardAndAutoLoop()
        {
            int halfSec = 0;
            while (_alive)
            {
                Thread.Sleep(500);
                if (!_alive) break;
                try
                {
                    uint seq = GetClipboardSequenceNumber();
                    bool seqChanged;
                    lock (_stateLock) { seqChanged = (seq != _lastClipSeq); }
                    // While another program is using it, leave it for the next time.
                    if (seqChanged && WinClipboardFiles.IsFree(IntPtr.Zero)) lock (_stateLock)
                    {
                        seqChanged = (seq != _lastClipSeq);
                        if (seqChanged) _lastClipSeq = seq;
                    }
                    else seqChanged = false;
                    if (seqChanged)
                    {
                        FileExchange cpy = _copies;
                        string purpose; Func<string[]> factory;
                        if (cpy != null && WinClipboardFiles.TryReadFilesOrImage(IntPtr.Zero, out purpose, out factory))
                        {
                            lock (_stateLock) { _lastClipText = ""; }
                            cpy.Offer(purpose, factory);
                        }
                        else if (WinClipboardFiles.HasTextOnly())
                        {
                            if (cpy != null) cpy.Withdraw();
                            string txt = GetWindowsClipboardText();
                            if (!string.IsNullOrEmpty(txt) && txt != _lastClipText && txt.Length <= 131072)
                            {
                                lock (_stateLock) { _lastClipText = txt; }
                                EnqueuePacket(PKT_CLIP_TEXT, Encoding.UTF8.GetBytes(txt), 0);
                            }
                        }
                    }
                }
                catch { }
                if (++halfSec % 2 == 0) EvaluateAutoQuality();
            }
        }

        private void EvaluateAutoQuality()
        {
            long now = Stopwatch.GetTimestamp();
            int dropped, sent; uint peak; int inFlight;
            lock (_qLock)
            {
                dropped = _droppedInSec; sent = _sentInSec; peak = _maxInFlightInSec;
                inFlight = _clientSupportsAck ? (int)(_sentFrames - _ackedFrames) : _pendingVideoFrames;
                _droppedInSec = 0; _sentInSec = 0; _maxInFlightInSec = 0;
            }
            HostMetrics stats = new HostMetrics { Capture = _captureTimes.Take(), Encode = _encodeTimes.Take(), Write = _writeTimes.Take(), Ack = _ackTimes.Take(), InFlight = Math.Max(0, inFlight), Replaced = dropped };
            lock (_stateLock) { stats.TargetKbps = _curBitrate / 1000; }
            if (_reportMetrics && !_videoPaused) EnqueuePacket(PKT_VIDEO_METRICS, stats.ToBytes(), 0);
            lock (_stateLock)
            {
                if (_qualityMode != 0 || _videoPaused) return;
                double since = (now - _lastSwitchTick) / (double)Stopwatch.Frequency;
                if (dropped >= 12 || (_isWan && peak >= 7))
                {
                    _autoCongestSecs++; _autoClearSecs = 0;
                    if (_autoCongestSecs >= 5 && _activeTier < 3 && since >= 8.0) { _autoCongestSecs = 0; _targetTier = (byte)(_activeTier + 1); _reconfigNeeded = true; }
                }
                else if (dropped == 0 && peak <= 2 && sent >= 2)
                {
                    _autoClearSecs++; _autoCongestSecs = 0;
                    if (_autoClearSecs >= 10 && _activeTier > 1 && _activeTier <= 3 && since >= 10.0) { _autoClearSecs = 0; _targetTier = (byte)(_activeTier - 1); _reconfigNeeded = true; }
                }
                else if (dropped == 0) _autoCongestSecs = Math.Max(0, _autoCongestSecs - 1);
            }
        }

        private void ReceiveLoop()
        {
            try
            {
                while (_alive)
                {
                    byte type; byte[] p;
                    if (!_channel.Read(out type, out p)) break;
                    if (_ending) continue;
                    switch (type)
                    {
                        case PKT_FILE:
                            if (_copies != null && !_copies.Handle(p)) return;
                            break;
                        case PKT_DROP:
                            if (_drops != null && !_drops.Handle(p)) return;
                            break;
                        case PKT_FRAME_ACK:
                            if (p.Length >= 4) { uint seq = ((uint)p[0] << 24) | ((uint)p[1] << 16) | ((uint)p[2] << 8) | p[3]; lock (_qLock)
                                {
                                    _ackedFrames = seq; _clientSupportsAck = true;
                                    while (_sentAt.Count > 0 && _sentAt.Peek().Key <= seq)
                                    {
                                        KeyValuePair<uint, long> sent = _sentAt.Dequeue();
                                        if (sent.Key == seq) _ackTimes.Add(Stopwatch.GetTimestamp() - sent.Value);
                                    }
                                }
                            }
                            break;
                        case PKT_MOUSE_MOVE:
                            if (p.Length >= 4) { MonitorDesc m; lock (_stateLock) { m = _monitors[_curMonIdx]; } InjectMouse(m, ReadUInt16BE(p, 0), ReadUInt16BE(p, 2), 0, 0); }
                            break;
                        case PKT_MOUSE_BTN:
                            if (p.Length >= 6)
                            {
                                MonitorDesc m;
                                lock (_stateLock) { m = _monitors[_curMonIdx]; if (p[1] != 0) _receivedClicks = unchecked((ushort)(_receivedClicks + 1)); }
                                byte btn = p[0]; bool down = p[1] != 0;
                                uint fl = btn == 0 ? (down ? 0x0002u : 0x0004u) : (btn == 1 ? (down ? 0x0008u : 0x0010u) : (down ? 0x0020u : 0x0040u));
                                InjectMouse(m, ReadUInt16BE(p, 2), ReadUInt16BE(p, 4), fl, 0);
                            }
                            break;
                        case PKT_MOUSE_WHEEL:
                            if (p.Length >= 4) InjectWheel(unchecked((short)ReadUInt16BE(p, 0)), unchecked((short)ReadUInt16BE(p, 2)));
                            break;
                        case PKT_KEY_EVENT:
                            if (p.Length >= 6) InjectKey(ReadUInt16BE(p, 0), ReadUInt16BE(p, 2), p[4] != 0, (p[5] & 1) != 0);
                            break;
                        case PKT_REQ_KEYFRAME:
                            if (_encoder != null) _encoder.RequestKeyframe();
                            break;
                        case PKT_SET_CONFIG:
                            if (p.Length >= 2)
                            {
                                byte action = p[0], val = p[1];
                                if (action == 0x01)
                                {
                                    bool sw = false;
                                    lock (_stateLock)
                                    {
                                        _qualityMode = val <= 6 ? val : (byte)0; _videoPaused = false;
                                        byte des = (val == 0 || val > 6) ? (_isFast ? (byte)5 : (byte)1) : val;
                                        if (des != _activeTier) { _targetTier = des; _reconfigNeeded = true; sw = true; }
                                    }
                                    if (!sw) { SendStreamInfo(); if (_encoder != null) _encoder.RequestKeyframe(); }
                                }
                                else if (action == 0x06) { _videoPaused = (val != 0); if (val == 0 && _encoder != null) _encoder.RequestKeyframe(); }
                                else if (action == 0x02) { lock (_stateLock) { _targetMonIdx = val; _refreshMonitors = true; _reconfigNeeded = true; } }
                                else if (action == 0x03) { lock (_stateLock) { _targetMonIdx = _curMonIdx + 1; _refreshMonitors = true; _reconfigNeeded = true; } }
                                else if (action == 0x04) TriggerWindowsVirtualDesktop(val);
                                else if (action == 0x05) { var nm = EnumerateMonitors(); if (nm.Count > 0) lock (_stateLock) { _monitors = nm; } SendStreamInfo(); }
                                else if (action == 0x07) TriggerRemoteSystemAction(val);
                                else if (action == 0x08 && val == 1) ReportControlStatus();
                                else if (action == 0x09 && val == 1) { _reportMetrics = true; lock (_qLock) { _clientSupportsAck = true; } }
                                else if (action == 0x0A) SetAudio(val);
                                else if (action == 0x0B) SetPrivacyShield(val != 0);
                            }
                            break;
                        case PKT_CLIP_TEXT:
                            if (p.Length > 0)
                            {
                                string txt = Encoding.UTF8.GetString(p);
                                if (txt != _lastClipText)
                                {
                                    SetWindowsClipboardText(txt);
                                    lock (_stateLock) { _lastClipText = txt; _lastClipSeq = GetClipboardSequenceNumber(); }
                                }
                            }
                            break;
                        case LanProto.PKT_CONTROL_CHAIN:
                            if (!UpdateChain(this, ControlChain.Read(p, 0))) ThreadPool.QueueUserWorkItem(_ => End(1));
                            break;
                        case PKT_PING:
                            EnqueuePacket(PKT_PONG, p, 0);
                            break;
                    }
                }
            }
            catch { }
            finally { Stop(); }
        }
    }
    #endregion

    #region Helpers & Interop
    private static bool OpenClipboardRetry(IntPtr owner) { for (int i = 0; i < 6; i++) { if (OpenClipboard(owner)) return true; Thread.Sleep(10); } return false; }
    private static string GetWindowsClipboardText()
    {
        if (!IsClipboardFormatAvailable(13) || !OpenClipboardRetry(IntPtr.Zero)) return null;
        try { IntPtr h = GetClipboardData(13); if (h == IntPtr.Zero) return null; IntPtr p = GlobalLock(h); if (p == IntPtr.Zero) return null; try { return Marshal.PtrToStringUni(p); } finally { GlobalUnlock(h); } }
        finally { CloseClipboard(); }
    }
    private static void SetWindowsClipboardText(string text)
    {
        using (var owner = new WinClipboardFiles.Owner())
        {
            if (!OpenClipboardRetry(owner.Window)) return;
            try
            {
                EmptyClipboard(); IntPtr h = GlobalAlloc(0x0002, (UIntPtr)((text.Length + 1) * 2));
                if (h != IntPtr.Zero) { IntPtr p = GlobalLock(h); if (p != IntPtr.Zero) { Marshal.Copy(text.ToCharArray(), 0, p, text.Length); Marshal.WriteInt16(p, text.Length * 2, 0); GlobalUnlock(h); SetClipboardData(13, h); } }
            }
            finally { CloseClipboard(); }
        }
    }
    private static void ReleaseCom(ref IntPtr ptr) { if (ptr != IntPtr.Zero) { try { Marshal.Release(ptr); } catch { } ptr = IntPtr.Zero; } }
    private static void WriteUInt16BE(byte[] b, int o, ushort v) { b[o] = (byte)(v >> 8); b[o + 1] = (byte)(v & 0xFF); }
    private static ushort ReadUInt16BE(byte[] b, int o) { return (ushort)((b[o] << 8) | b[o + 1]); }

    private static readonly Guid MFT_CATEGORY_VIDEO_ENCODER = new Guid("f79eac7d-e545-4387-bdee-d647d7bde42a");
    private static readonly Guid MF_TRANSFORM_ASYNC = new Guid("f81a699a-649a-497d-8c73-29f8fed6ad7a");
    private static readonly Guid MF_TRANSFORM_ASYNC_UNLOCK = new Guid("e5666d6b-3422-4eb6-a421-da7db1f8e207");
    private static readonly Guid MF_SA_D3D11_AWARE = new Guid("206b4fc8-fcf9-4c51-afe3-9764369e33a0");
    private static readonly Guid MFSampleExtension_CleanPoint = new Guid("9cdf01d8-a0f0-43ba-b077-eaa06cbd728a");
    private static readonly Guid MF_MT_MAJOR_TYPE = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid MF_MT_SUBTYPE = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid MF_MT_FRAME_SIZE = new Guid("1652c33d-d6b2-4012-b834-72030849a37d");
    private static readonly Guid MF_MT_FRAME_RATE = new Guid("c459a2e8-3d2c-4e44-b132-fee5156c7bb0");
    private static readonly Guid MF_MT_AVG_BITRATE = new Guid("20332624-fb0d-4d9e-bd0d-cbf6786c102e");
    private static readonly Guid MF_MT_INTERLACE_MODE = new Guid("e2724bb8-e676-4806-b4b2-a8d6efb44ccd");
    private static readonly Guid MF_MT_YUV_MATRIX = new Guid("3e23d450-2c75-4d25-a00e-b91670d12327");
    private static readonly Guid MF_MT_VIDEO_PRIMARIES = new Guid("dbfbe4d7-0740-4ee0-8192-850ab0e21935");
    private static readonly Guid MF_MT_TRANSFER_FUNCTION = new Guid("5fb0fce9-be5c-4935-a811-ec838f8eed93");
    private static readonly Guid MF_MT_VIDEO_NOMINAL_RANGE = new Guid("c21b8ee5-b956-4071-8daf-325edf5cab11");
    private static readonly Guid MF_MT_MPEG2_PROFILE = new Guid("ad76a80b-2d5c-4e0b-b375-64e520137036");
    private static readonly Guid MFMediaType_Video = new Guid("73646976-0000-0010-8000-00AA00389B71");
    private static readonly Guid MFVideoFormat_H264 = new Guid("34363248-0000-0010-8000-00AA00389B71");
    private static readonly Guid MFVideoFormat_NV12 = new Guid("3231564E-0000-0010-8000-00AA00389B71");
    private static readonly Guid CODECAPI_AVEncCommonRateControlMode = new Guid("1c0608e9-370c-4710-8a58-cb6181c42423");
    private static readonly Guid CODECAPI_AVEncCommonMeanBitRate = new Guid("f7222374-2144-4815-b550-a37f8e12ee52");
    private static readonly Guid CODECAPI_AVEncCommonLowLatency = new Guid("9d3ecd55-89e8-490a-970a-0c9548d5a56e");
    private static readonly Guid CODECAPI_AVEncMPVGOPSize = new Guid("95f31b26-95a4-41aa-9303-246a7fc6eef1");
    private static readonly Guid CODECAPI_AVEncMPVDefaultBPictureCount = new Guid("8d390aac-dc5c-4200-b57f-814d04babab2");
    private static readonly Guid CODECAPI_AVEncVideoForceKeyFrame = new Guid("398c1b98-8353-475a-9ef2-8f265d260345");
    private static readonly Guid IID_ID3D11Texture2D = new Guid("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
    private static readonly Guid IID_ID3D11VideoDevice = new Guid("10EC4D5B-975A-4689-B9E4-D0AAC30FE333");
    private static readonly Guid IID_ID3D11VideoContext = new Guid("61F21C45-3C0E-4a74-9CEA-67100D9AD5E4");
    private static readonly Guid IID_ID3D11Multithread = new Guid("9B7E4E00-342C-4106-A19F-4F2704F689F0");
    private static readonly Guid IID_IDXGIDevice = new Guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
    private static readonly Guid IID_IDXGIOutput1 = new Guid("00cddea8-939b-4b83-a340-a685226666cc");
    private static readonly Guid IID_IDXGISurface1 = new Guid("4ae63092-6327-4c1b-80ae-bfe12ea32b86");

    private delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT rc, IntPtr data);
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct MONITORINFOEX { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice; }
    [StructLayout(LayoutKind.Sequential)] private struct CURSORINFO { public int cbSize, flags; public IntPtr hCursor; public POINT ptScreenPos; }
    [StructLayout(LayoutKind.Sequential)] private struct ICONINFO { public bool fIcon; public int xHotspot, yHotspot; public IntPtr hbmMask, hbmColor; }
    [StructLayout(LayoutKind.Sequential)] private struct MOUSEINPUT { public int dx, dy, mouseData; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct HARDWAREINPUT { public uint uMsg; public ushort wParamL, wParamH; }
    [StructLayout(LayoutKind.Explicit)] private struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public INPUTUNION u; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_SAMPLE_DESC { public uint Count, Quality; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_TEXTURE2D_DESC { public uint Width, Height, MipLevels, ArraySize; public int Format; public DXGI_SAMPLE_DESC SampleDesc; public int Usage; public uint BindFlags, CPUAccessFlags, MiscFlags; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_MAPPED_SUBRESOURCE { public IntPtr pData; public uint RowPitch, DepthPitch; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_CONTENT_DESC { public int InputFrameFormat; public uint InputFrameRateNum, InputFrameRateDen, InputWidth, InputHeight, OutputFrameRateNum, OutputFrameRateDen, OutputWidth, OutputHeight; public int Usage; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { public uint FourCC; public int ViewDimension; public uint MipSlice, ArraySlice; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { public int ViewDimension; public uint MipSlice, FirstArraySlice, ArraySize; }
    [StructLayout(LayoutKind.Sequential)] private struct D3D11_VIDEO_PROCESSOR_STREAM { public int Enable; public uint OutputIndex, InputFrameOrField, PastFrames, FutureFrames; public IntPtr ppPastSurfaces, pInputSurface, ppFutureSurfaces, ppPastSurfacesRight, pInputSurfaceRight, ppFutureSurfacesRight; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct DXGI_OUTPUT_DESC { [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName; public RECT DesktopCoordinates; public int AttachedToDesktop, Rotation; public IntPtr Monitor; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_OUTDUPL_POINTER_POSITION { public POINT Position; public int Visible; }
    [StructLayout(LayoutKind.Sequential)] private struct DXGI_OUTDUPL_FRAME_INFO { public long LastPresentTime, LastMouseUpdateTime; public uint AccumulatedFrames; public int RectsCoalesced, ProtectedContentMaskedOut; public DXGI_OUTDUPL_POINTER_POSITION PointerPosition; public uint TotalMetadataBufferSize, PointerShapeBufferSize; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_REGISTER_TYPE_INFO { public Guid guidMajorType, guidSubtype; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_INPUT_STREAM_INFO { public long hnsMaxLatency; public uint dwFlags, cbSize, cbMaxLookahead, cbAlignment; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUTPUT_STREAM_INFO { public uint dwFlags, cbSize, cbAlignment; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUTPUT_DATA_BUFFER { public uint dwStreamID; public IntPtr pSample; public uint dwStatus; public IntPtr pEvents; }

    [ComImport, Guid("2cd2d921-c447-44a7-a13c-4adabfc247e3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFAttributes { [PreserveSig] int GetItem(ref Guid k, IntPtr v); [PreserveSig] int GetItemType(ref Guid k, out int t); [PreserveSig] int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] int GetUINT32(ref Guid k, out uint v); [PreserveSig] int GetUINT64(ref Guid k, out ulong v); [PreserveSig] int GetDouble(ref Guid k, out double v); [PreserveSig] int GetGUID(ref Guid k, out Guid v); [PreserveSig] int GetStringLength(ref Guid k, out uint l); [PreserveSig] int GetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, uint b, out uint l); [PreserveSig] int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] int GetBlobSize(ref Guid k, out uint l); [PreserveSig] int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l); [PreserveSig] int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] int SetItem(ref Guid k, IntPtr v); [PreserveSig] int DeleteItem(ref Guid k); [PreserveSig] int DeleteAllItems(); [PreserveSig] int SetUINT32(ref Guid k, uint v); [PreserveSig] int SetUINT64(ref Guid k, ulong v); [PreserveSig] int SetDouble(ref Guid k, double v); [PreserveSig] int SetGUID(ref Guid k, ref Guid v); [PreserveSig] int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] int SetUnknown(ref Guid k, IntPtr v); [PreserveSig] int LockStore(); [PreserveSig] int UnlockStore(); [PreserveSig] int GetCount(out uint c); [PreserveSig] int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] int CopyAllItems(IMFAttributes d); }
    [ComImport, Guid("7FEE9E9A-4A89-47a6-899C-B6A53A70FB67"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFActivate : IMFAttributes { [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v); [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l); [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems(); [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v); [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v); [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d); [PreserveSig] int ActivateObject(ref Guid riid, out IntPtr ppv); [PreserveSig] int ShutdownObject(); [PreserveSig] int DetachObject(); }
    [ComImport, Guid("44ae0fa8-ea31-4109-8d2e-4cae4997c555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaType : IMFAttributes { [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v); [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l); [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems(); [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v); [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v); [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d); }
    [ComImport, Guid("045FA593-8799-42b8-BC8D-8968C6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaBuffer { [PreserveSig] int Lock(out IntPtr ppbBuffer, out uint pcbMaxLength, out uint pcbCurrentLength); [PreserveSig] int Unlock(); [PreserveSig] int GetCurrentLength(out uint pcbCurrentLength); [PreserveSig] int SetCurrentLength(uint cbCurrentLength); [PreserveSig] int GetMaxLength(out uint pcbMaxLength); }
    [ComImport, Guid("7DC9D5F9-9ED9-44ec-9BBF-0600BB589FBB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMF2DBuffer { [PreserveSig] int Lock2D(out IntPtr pbScanline0, out int plPitch); [PreserveSig] int Unlock2D(); [PreserveSig] int GetScanline0AndPitch(out IntPtr pbScanline0, out int plPitch); [PreserveSig] int IsContiguousFormat(out bool pfIsContiguous); [PreserveSig] int GetContiguousLength(out uint pcbLength); [PreserveSig] int ContiguousCopyTo(IntPtr pbDestBuffer, uint cbDestBuffer); [PreserveSig] int ContiguousCopyFrom(IntPtr pbSrcBuffer, uint cbSrcBuffer); }
    [ComImport, Guid("c40a00f2-b93a-4d80-ae8c-5a1c634f58e4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFSample : IMFAttributes { [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v); [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l); [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems(); [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v); [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v); [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d); [PreserveSig] int GetSampleFlags(out uint pdwSampleFlags); [PreserveSig] int SetSampleFlags(uint dwSampleFlags); [PreserveSig] int GetSampleTime(out long phnsSampleTime); [PreserveSig] int SetSampleTime(long hnsSampleTime); [PreserveSig] int GetSampleDuration(out long phnsSampleDuration); [PreserveSig] int SetSampleDuration(long hnsSampleDuration); [PreserveSig] int GetBufferCount(out uint pdwBufferCount); [PreserveSig] int GetBufferByIndex(uint dwIndex, out IntPtr ppBuffer); [PreserveSig] int ConvertToContiguousBuffer(out IMFMediaBuffer ppBuffer); [PreserveSig] int AddBuffer(IMFMediaBuffer pBuffer); }
    [ComImport, Guid("DF598932-F10C-4E39-BBA2-C308F101DAA3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaEvent : IMFAttributes { [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t); [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IMFAttributes t, int m, out bool r); [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v); [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v); [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] StringBuilder s, uint b, out uint l); [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l); [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l); [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v); [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems(); [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v); [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v); [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v); [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v); [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c); [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IMFAttributes d); [PreserveSig] int GetType(out uint pmet); [PreserveSig] int GetExtendedType(out Guid pguidExtendedType); [PreserveSig] int GetStatus(out int phrStatus); [PreserveSig] int GetValue(IntPtr pvValue); }
    [ComImport, Guid("2CD0BD52-BCD5-4B89-B62C-EADC0C031E7D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFMediaEventGenerator { [PreserveSig] int GetEvent(uint dwFlags, out IMFMediaEvent ppEvent); [PreserveSig] int BeginGetEvent(IntPtr pCallback, IntPtr punkState); [PreserveSig] int EndGetEvent(IntPtr pResult, out IMFMediaEvent ppEvent); [PreserveSig] int QueueEvent(uint met, ref Guid guidExtendedType, int hrStatus, IntPtr pvValue); }
    [ComImport, Guid("97ec2ea4-0e42-4937-97ac-9d6d328824e1"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFShutdown { [PreserveSig] int Shutdown(); [PreserveSig] int GetShutdownStatus(out int pStatus); }
    [ComImport, Guid("901db4c7-31ce-41a2-85dc-8fa0bf41b8da"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ICodecAPI { [PreserveSig] int IsSupported(ref Guid Api); [PreserveSig] int IsModifiable(ref Guid Api); [PreserveSig] int GetParameterRange(ref Guid Api, out object ValueMin, out object ValueMax, out object SteppingDelta); [PreserveSig] int GetParameterValues(ref Guid Api, out IntPtr Values, out uint ValuesCount); [PreserveSig] int GetDefaultValue(ref Guid Api, out object Value); [PreserveSig] int GetValue(ref Guid Api, out object Value); [PreserveSig] int SetValue(ref Guid Api, ref object Value); }
    [ComImport, Guid("bf94c121-5b05-4e6f-8000-ba598961414d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFTransform { [PreserveSig] int GetStreamLimits(out uint a, out uint b, out uint c, out uint d); [PreserveSig] int GetStreamCount(out uint a, out uint b); [PreserveSig] int GetStreamIDs(uint a, uint[] b, uint c, uint[] d); [PreserveSig] int GetInputStreamInfo(uint id, out MFT_INPUT_STREAM_INFO i); [PreserveSig] int GetOutputStreamInfo(uint id, out MFT_OUTPUT_STREAM_INFO i); [PreserveSig] int GetAttributes(out IMFAttributes p); [PreserveSig] int GetInputStreamAttributes(uint id, out IMFAttributes p); [PreserveSig] int GetOutputStreamAttributes(uint id, out IMFAttributes p); [PreserveSig] int DeleteInputStream(uint id); [PreserveSig] int AddInputStreams(uint c, uint[] ids); [PreserveSig] int GetInputAvailableType(uint id, uint idx, out IMFMediaType t); [PreserveSig] int GetOutputAvailableType(uint id, uint idx, out IMFMediaType t); [PreserveSig] int SetInputType(uint id, IMFMediaType t, uint f); [PreserveSig] int SetOutputType(uint id, IMFMediaType t, uint f); [PreserveSig] int GetInputCurrentType(uint id, out IMFMediaType t); [PreserveSig] int GetOutputCurrentType(uint id, out IMFMediaType t); [PreserveSig] int GetInputStatus(uint id, out uint f); [PreserveSig] int GetOutputStatus(out uint f); [PreserveSig] int SetOutputBounds(long a, long b); [PreserveSig] int ProcessEvent(uint id, IntPtr e); [PreserveSig] int ProcessMessage(int eMessage, IntPtr ulParam); [PreserveSig] int ProcessInput(uint dwInputStreamID, IMFSample pSample, uint dwFlags); [PreserveSig] int ProcessOutput(uint dwFlags, uint cOutputBufferCount, ref MFT_OUTPUT_DATA_BUFFER pOutputSamples, out uint pdwStatus); }
    [ComImport, Guid("eb533d5d-2db6-40f8-97a9-494692014f07"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMFDXGIDeviceManager { [PreserveSig] int CloseDeviceHandle(IntPtr h); [PreserveSig] int GetVideoService(IntPtr h, ref Guid r, out IntPtr s); [PreserveSig] int LockDevice(IntPtr h, ref Guid r, out IntPtr d, bool b); [PreserveSig] int OpenDeviceHandle(out IntPtr h); [PreserveSig] int ResetDevice(IntPtr pUnkDevice, uint resetToken); }
    [ComImport, Guid("9B7E4E00-342C-4106-A19F-4F2704F689F0"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11Multithread { [PreserveSig] void Enter(); [PreserveSig] void Leave(); [PreserveSig] [return: MarshalAs(UnmanagedType.Bool)] bool SetMultithreadProtected([MarshalAs(UnmanagedType.Bool)] bool bMTProtect); [PreserveSig] [return: MarshalAs(UnmanagedType.Bool)] bool GetMultithreadProtected(); }
    [ComImport, Guid("db6f6ddb-ac77-4e88-8253-819df9bbf140"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11Device { [PreserveSig] int CreateBuffer(IntPtr a, IntPtr b, out IntPtr c); [PreserveSig] int CreateTexture1D(IntPtr a, IntPtr b, out IntPtr c); [PreserveSig] int CreateTexture2D(ref D3D11_TEXTURE2D_DESC pDesc, IntPtr pInitialData, out IntPtr ppTexture2D); }
    [ComImport, Guid("c0bfa96c-e089-44fb-8eaf-26f8796190da"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11DeviceContext { [PreserveSig] void GetDevice(out IntPtr d); [PreserveSig] int GetPrivateData(ref Guid g, ref uint s, IntPtr d); [PreserveSig] int SetPrivateData(ref Guid g, uint s, IntPtr d); [PreserveSig] int SetPrivateDataInterface(ref Guid g, IntPtr d); [PreserveSig] void VSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void PSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void PSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void PSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void VSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void DrawIndexed(uint a, uint b, int c); [PreserveSig] void Draw(uint a, uint b); [PreserveSig] int Map(IntPtr pResource, uint Subresource, int MapType, uint MapFlags, out D3D11_MAPPED_SUBRESOURCE pMappedResource); [PreserveSig] void Unmap(IntPtr pResource, uint Subresource); [PreserveSig] void PSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void IASetInputLayout(IntPtr a); [PreserveSig] void IASetVertexBuffers(uint a, uint b, IntPtr c, IntPtr d, IntPtr e); [PreserveSig] void IASetIndexBuffer(IntPtr a, int b, uint c); [PreserveSig] void DrawIndexedInstanced(uint a, uint b, uint c, int d, uint e); [PreserveSig] void DrawInstanced(uint a, uint b, uint c, uint d); [PreserveSig] void GSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void GSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void IASetPrimitiveTopology(int a); [PreserveSig] void VSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void VSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void Begin(IntPtr a); [PreserveSig] void End(IntPtr a); [PreserveSig] int GetData(IntPtr a, IntPtr b, uint c, uint d); [PreserveSig] void SetPredication(IntPtr a, bool b); [PreserveSig] void GSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void GSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void OMSetRenderTargets(uint a, IntPtr b, IntPtr c); [PreserveSig] void OMSetRenderTargetsAndUnorderedAccessViews(uint a, IntPtr b, IntPtr c, uint d, uint e, IntPtr f, IntPtr g); [PreserveSig] void OMSetBlendState(IntPtr a, IntPtr b, uint c); [PreserveSig] void OMSetDepthStencilState(IntPtr a, uint b); [PreserveSig] void SOSetTargets(uint a, IntPtr b, IntPtr c); [PreserveSig] void DrawAuto(); [PreserveSig] void DrawIndexedInstancedIndirect(IntPtr a, uint b); [PreserveSig] void DrawInstancedIndirect(IntPtr a, uint b); [PreserveSig] void Dispatch(uint a, uint b, uint c); [PreserveSig] void DispatchIndirect(IntPtr a, uint b); [PreserveSig] void RSSetState(IntPtr a); [PreserveSig] void RSSetViewports(uint a, IntPtr b); [PreserveSig] void RSSetScissorRects(uint a, IntPtr b); [PreserveSig] void CopySubresourceRegion(IntPtr a, uint b, uint c, uint d, uint e, IntPtr f, uint g, IntPtr h); [PreserveSig] void CopyResource(IntPtr pDstResource, IntPtr pSrcResource); [PreserveSig] void UpdateSubresource(IntPtr a, uint b, IntPtr c, IntPtr d, uint e, uint f); [PreserveSig] void CopyStructureCount(IntPtr a, uint b, IntPtr c); [PreserveSig] void ClearRenderTargetView(IntPtr a, IntPtr b); [PreserveSig] void ClearUnorderedAccessViewUint(IntPtr a, IntPtr b); [PreserveSig] void ClearUnorderedAccessViewFloat(IntPtr a, IntPtr b); [PreserveSig] void ClearDepthStencilView(IntPtr a, uint b, float c, byte d); [PreserveSig] void GenerateMips(IntPtr a); [PreserveSig] void SetResourceMinLOD(IntPtr a, float b); [PreserveSig] float GetResourceMinLOD(IntPtr a); [PreserveSig] void ResolveSubresource(IntPtr a, uint b, IntPtr c, uint d, int e); [PreserveSig] void ExecuteCommandList(IntPtr a, bool b); [PreserveSig] void HSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void HSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void HSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void HSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void DSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void DSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void DSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void DSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void CSSetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void CSSetUnorderedAccessViews(uint a, uint b, IntPtr c, IntPtr d); [PreserveSig] void CSSetShader(IntPtr a, IntPtr b, uint c); [PreserveSig] void CSSetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void CSSetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void VSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void PSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void PSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void PSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void VSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void PSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void IAGetInputLayout(IntPtr a); [PreserveSig] void IAGetVertexBuffers(uint a, uint b, IntPtr c, IntPtr d, IntPtr e); [PreserveSig] void IAGetIndexBuffer(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void GSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void GSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void IAGetPrimitiveTopology(IntPtr a); [PreserveSig] void VSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void VSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void GetPredication(IntPtr a, IntPtr b); [PreserveSig] void GSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void GSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void OMGetRenderTargets(uint a, IntPtr b, IntPtr c); [PreserveSig] void OMGetRenderTargetsAndUnorderedAccessViews(uint a, IntPtr b, IntPtr c, uint d, uint e, IntPtr f); [PreserveSig] void OMGetBlendState(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void OMGetDepthStencilState(IntPtr a, IntPtr b); [PreserveSig] void SOGetTargets(uint a, IntPtr b); [PreserveSig] void RSGetState(IntPtr a); [PreserveSig] void RSGetViewports(uint a, IntPtr b); [PreserveSig] void RSGetScissorRects(uint a, IntPtr b); [PreserveSig] void HSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void HSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void HSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void HSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void DSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void DSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void DSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void DSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void CSGetShaderResources(uint a, uint b, IntPtr c); [PreserveSig] void CSGetUnorderedAccessViews(uint a, uint b, IntPtr c); [PreserveSig] void CSGetShader(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] void CSGetSamplers(uint a, uint b, IntPtr c); [PreserveSig] void CSGetConstantBuffers(uint a, uint b, IntPtr c); [PreserveSig] void ClearState(); [PreserveSig] void Flush(); }
    [ComImport, Guid("10EC4D5B-975A-4689-B9E4-D0AAC30FE333"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11VideoDevice { [PreserveSig] int CreateVideoDecoder(IntPtr a, IntPtr b, out IntPtr c); [PreserveSig] int CreateVideoProcessor(IntPtr pEnum, uint RateConversionIndex, out IntPtr ppVideoProcessor); [PreserveSig] int CreateAuthenticatedChannel(int a, out IntPtr b); [PreserveSig] int CreateCryptoSession(IntPtr a, IntPtr b, IntPtr c, out IntPtr d); [PreserveSig] int CreateVideoDecoderOutputView(IntPtr a, IntPtr b, out IntPtr c); [PreserveSig] int CreateVideoProcessorInputView(IntPtr pResource, IntPtr pEnum, ref D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC pDesc, out IntPtr ppVPIView); [PreserveSig] int CreateVideoProcessorOutputView(IntPtr pResource, IntPtr pEnum, ref D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC pDesc, out IntPtr ppVPOView); [PreserveSig] int CreateVideoProcessorEnumerator(ref D3D11_VIDEO_PROCESSOR_CONTENT_DESC pDesc, out IntPtr ppEnum); }
    [ComImport, Guid("61F21C45-3C0E-4a74-9CEA-67100D9AD5E4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ID3D11VideoContext { [PreserveSig] void GetDevice(out IntPtr d); [PreserveSig] int GetPrivateData(ref Guid g, ref uint s, IntPtr d); [PreserveSig] int SetPrivateData(ref Guid g, uint s, IntPtr d); [PreserveSig] int SetPrivateDataInterface(ref Guid g, IntPtr d); [PreserveSig] int GetDecoderBuffer(IntPtr a, int b, out uint c, out IntPtr d); [PreserveSig] int ReleaseDecoderBuffer(IntPtr a, int b); [PreserveSig] int DecoderBeginFrame(IntPtr a, IntPtr b, uint c, IntPtr d); [PreserveSig] int DecoderEndFrame(IntPtr a); [PreserveSig] int SubmitDecoderBuffers(IntPtr a, uint b, IntPtr c); [PreserveSig] int DecoderExtension(IntPtr a, IntPtr b); [PreserveSig] void VideoProcessorSetOutputTargetRect(IntPtr pVP, bool Enable, ref RECT pRect); [PreserveSig] void VideoProcessorSetOutputBackgroundColor(IntPtr pVP, bool YCbCr, IntPtr pColor); [PreserveSig] void VideoProcessorSetOutputColorSpace(IntPtr pVP, ref uint pColorSpace); [PreserveSig] void VideoProcessorSetOutputAlphaFillMode(IntPtr pVP, int m, uint s); [PreserveSig] void VideoProcessorSetOutputConstriction(IntPtr pVP, bool e, long sz); [PreserveSig] void VideoProcessorSetOutputStereoMode(IntPtr pVP, bool e); [PreserveSig] int VideoProcessorSetOutputExtension(IntPtr pVP, ref Guid g, uint s, IntPtr d); [PreserveSig] void VideoProcessorGetOutputTargetRect(IntPtr pVP, out bool e, out RECT r); [PreserveSig] void VideoProcessorGetOutputBackgroundColor(IntPtr pVP, out bool y, IntPtr c); [PreserveSig] void VideoProcessorGetOutputColorSpace(IntPtr pVP, IntPtr c); [PreserveSig] void VideoProcessorGetOutputAlphaFillMode(IntPtr pVP, out int m, out uint s); [PreserveSig] void VideoProcessorGetOutputConstriction(IntPtr pVP, out bool e, out long sz); [PreserveSig] void VideoProcessorGetOutputStereoMode(IntPtr pVP, out bool e); [PreserveSig] int VideoProcessorGetOutputExtension(IntPtr pVP, ref Guid g, uint s, IntPtr d); [PreserveSig] void VideoProcessorSetStreamFrameFormat(IntPtr pVP, uint s, int f); [PreserveSig] void VideoProcessorSetStreamColorSpace(IntPtr pVP, uint s, ref uint c); [PreserveSig] void VideoProcessorSetStreamOutputRate(IntPtr pVP, uint s, int r, bool rep, IntPtr cr); [PreserveSig] void VideoProcessorSetStreamSourceRect(IntPtr pVP, uint StreamIndex, bool Enable, ref RECT pRect); [PreserveSig] void VideoProcessorSetStreamDestRect(IntPtr pVP, uint StreamIndex, bool Enable, ref RECT pRect); [PreserveSig] void VideoProcessorSetStreamAlpha(IntPtr pVP, uint s, bool e, float a); [PreserveSig] void VideoProcessorSetStreamPalette(IntPtr pVP, uint s, uint c, IntPtr e); [PreserveSig] void VideoProcessorSetStreamPixelAspectRatio(IntPtr pVP, uint s, bool e, IntPtr a, IntPtr b); [PreserveSig] void VideoProcessorSetStreamLumaKey(IntPtr pVP, uint s, bool e, float l, float u); [PreserveSig] void VideoProcessorSetStreamStereoFormat(IntPtr pVP, uint s, bool e, int f, bool a, bool b, int c, int d); [PreserveSig] void VideoProcessorSetStreamAutoProcessingMode(IntPtr pVP, uint StreamIndex, bool Enable); [PreserveSig] void VideoProcessorSetStreamFilter(IntPtr pVP, uint s, int f, bool e, int l); [PreserveSig] int VideoProcessorSetStreamExtension(IntPtr pVP, uint s, ref Guid g, uint sz, IntPtr d); [PreserveSig] void VideoProcessorGetStreamFrameFormat(IntPtr pVP, uint s, out int f); [PreserveSig] void VideoProcessorGetStreamColorSpace(IntPtr pVP, uint s, IntPtr c); [PreserveSig] void VideoProcessorGetStreamOutputRate(IntPtr pVP, uint s, out int r, out bool rep, IntPtr cr); [PreserveSig] void VideoProcessorGetStreamSourceRect(IntPtr pVP, uint s, out bool e, out RECT r); [PreserveSig] void VideoProcessorGetStreamDestRect(IntPtr pVP, uint s, out bool e, out RECT r); [PreserveSig] void VideoProcessorGetStreamAlpha(IntPtr pVP, uint s, out bool e, out float a); [PreserveSig] void VideoProcessorGetStreamPalette(IntPtr pVP, uint s, uint c, IntPtr e); [PreserveSig] void VideoProcessorGetStreamPixelAspectRatio(IntPtr pVP, uint s, out bool e, IntPtr a, IntPtr b); [PreserveSig] void VideoProcessorGetStreamLumaKey(IntPtr pVP, uint s, out bool e, out float l, out float u); [PreserveSig] void VideoProcessorGetStreamStereoFormat(IntPtr pVP, uint s, out bool e, out int f, out bool a, out bool b, out int c, out int d); [PreserveSig] void VideoProcessorGetStreamAutoProcessingMode(IntPtr pVP, uint s, out bool e); [PreserveSig] void VideoProcessorGetStreamFilter(IntPtr pVP, uint s, int f, out bool e, out int l); [PreserveSig] int VideoProcessorGetStreamExtension(IntPtr pVP, uint s, ref Guid g, uint sz, IntPtr d); [PreserveSig] int VideoProcessorBlt(IntPtr pVP, IntPtr pView, uint OutputFrame, uint StreamCount, ref D3D11_VIDEO_PROCESSOR_STREAM pStreams); }
    [ComImport, Guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIDevice { [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p); [PreserveSig] int GetAdapter(out IntPtr ppAdapter); }
    [ComImport, Guid("2411e7e1-12ac-4ccf-bd14-9798e8534dc0"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIAdapter { [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p); [PreserveSig] int EnumOutputs(uint Output, out IntPtr ppOutput); }
    [ComImport, Guid("ae02eedb-c735-4690-8d52-5a8dc20213aa"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIOutput { [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p); [PreserveSig] int GetDesc(out DXGI_OUTPUT_DESC pDesc); }
    [ComImport, Guid("00cddea8-939b-4b83-a340-a685226666cc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIOutput1 : IDXGIOutput { [PreserveSig] new int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] new int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] new int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] new int GetParent(ref Guid r, out IntPtr p); [PreserveSig] new int GetDesc(out DXGI_OUTPUT_DESC pDesc); [PreserveSig] int GetDisplayModeList(int a, uint b, ref uint c, IntPtr d); [PreserveSig] int FindClosestMatchingMode(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] int WaitForVBlank(); [PreserveSig] int TakeOwnership(IntPtr a, bool b); [PreserveSig] void ReleaseOwnership(); [PreserveSig] int GetGammaControlCapabilities(IntPtr a); [PreserveSig] int SetGammaControl(IntPtr a); [PreserveSig] int GetGammaControl(IntPtr a); [PreserveSig] int SetDisplaySurface(IntPtr a); [PreserveSig] int GetDisplaySurfaceData(IntPtr a); [PreserveSig] int GetFrameStatistics(IntPtr a); [PreserveSig] int GetDisplayModeList1(int a, uint b, ref uint c, IntPtr d); [PreserveSig] int FindClosestMatchingMode1(IntPtr a, IntPtr b, IntPtr c); [PreserveSig] int GetDisplaySurfaceData1(IntPtr a); [PreserveSig] int DuplicateOutput(IntPtr pDevice, out IntPtr ppOutputDuplication); }
    [ComImport, Guid("191cfac3-a341-470d-b26e-a864f428319c"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIOutputDuplication { [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p); [PreserveSig] void GetDesc(IntPtr pDesc); [PreserveSig] int AcquireNextFrame(uint TimeoutInMilliseconds, out DXGI_OUTDUPL_FRAME_INFO pFrameInfo, out IntPtr ppDesktopResource); [PreserveSig] int GetFrameDirtyRects(uint a, IntPtr b, out uint c); [PreserveSig] int GetFrameMoveRects(uint a, IntPtr b, out uint c); [PreserveSig] int GetFramePointerShape(uint a, IntPtr b, out uint c, IntPtr d); [PreserveSig] int MapDesktopSurface(IntPtr a); [PreserveSig] int UnMapDesktopSurface(); [PreserveSig] int ReleaseFrame(); }
    [ComImport, Guid("4ae63092-6327-4c1b-80ae-bfe12ea32b86"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGISurface1 { [PreserveSig] int SetPrivateData(ref Guid a, uint b, IntPtr c); [PreserveSig] int SetPrivateDataInterface(ref Guid a, IntPtr b); [PreserveSig] int GetPrivateData(ref Guid a, ref uint b, IntPtr c); [PreserveSig] int GetParent(ref Guid r, out IntPtr p); [PreserveSig] int GetDevice(ref Guid r, out IntPtr d); [PreserveSig] int GetDesc(IntPtr a); [PreserveSig] int Map(IntPtr a, uint b); [PreserveSig] int Unmap(); [PreserveSig] int GetDC(bool Discard, out IntPtr phdc); [PreserveSig] int ReleaseDC(IntPtr pDirtyRect); }

    [DllImport("d3d11.dll")] static extern int D3D11CreateDevice(IntPtr a, int dt, IntPtr sw, uint fl, int[] lv, uint n, uint sdk, out IntPtr dev, out int ofl, out IntPtr ctx);
    [DllImport("mfplat.dll")] static extern int MFTEnumEx(Guid cat, uint flags, IntPtr inT, ref MFT_REGISTER_TYPE_INFO outT, out IntPtr ppAct, out uint cnt);
    [DllImport("mfplat.dll")] static extern int MFCreateDXGIDeviceManager(out uint resetToken, out IntPtr ppDeviceManager);
    [DllImport("mfplat.dll")] static extern int MFCreateDXGISurfaceBuffer(ref Guid riid, IntPtr punkSurface, uint uSubresourceIndex, bool fBottomUpWhenLinear, out IMFMediaBuffer ppBuffer);
    [DllImport("mfplat.dll")] static extern int MFCreateMediaType(out IMFMediaType ppMFType);
    [DllImport("mfplat.dll")] static extern int MFCreateSample(out IMFSample ppIMFSample);
    [DllImport("mfplat.dll")] static extern int MFCreateMemoryBuffer(uint cbMaxLength, out IMFMediaBuffer ppBuffer);
    [DllImport("ole32.dll")] static extern void CoTaskMemFree(IntPtr pv);
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint esFlags);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr hMem);
    [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr hMem);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX lpmi);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int nIndex);
    [DllImport("user32.dll")] static extern uint SendInput(uint nInputs, ref INPUT pInputs, int cbSize);
    [DllImport("user32.dll")] static extern bool LockWorkStation();
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint uCode, uint uMapType);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CURSORINFO pci);
    [DllImport("user32.dll")] static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO piconinfo);
    [DllImport("user32.dll")] static extern bool DrawIconEx(IntPtr hdc, int xLeft, int yTop, IntPtr hIcon, int cxWidth, int cyWidth, uint istepIfAniCur, IntPtr hbrFlickerFreeDraw, uint diFlags);
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern bool IsClipboardFormatAvailable(uint fmt);
    [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr h);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint fmt);
    [DllImport("user32.dll")] static extern IntPtr SetClipboardData(uint fmt, IntPtr hMem);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int w, int h, IntPtr hdcSrc, int xSrc, int ySrc, uint rop);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);
    #endregion
}
