using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// The viewer's clipboard, dropped files and the line that shows how a transfer is going.
// Everything here runs on the window's thread unless it says otherwise.
internal static partial class Program
{
    private const uint WM_APP_RUN = 0x802B, WM_DROPFILES = 0x0233, WM_MOVE = 0x0003;
    private static readonly Queue<Action> _uiWork = new Queue<Action>();
    private static WndProcDelegate _transferProcDel;
    private static readonly Dictionary<IntPtr, TransferLine> _transferByHwnd = new Dictionary<IntPtr, TransferLine>();

    private static bool _playSound = true, _muteRemote = true;

    private static double Clock() { return Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency; }

    // From any thread.
    private static void RunOnUi(Action work)
    {
        lock (_uiWork) _uiWork.Enqueue(work);
        if (_hWallWnd != IntPtr.Zero) PostMessage(_hWallWnd, WM_APP_RUN, IntPtr.Zero, IntPtr.Zero);
    }
    // From any other thread. Waits until it is done and passes on what went wrong.
    private static void InvokeOnUi(Action work)
    {
        Exception problem = new TransferException("连接已断开。");
        ManualResetEvent done = new ManualResetEvent(false);
        lock (_uiWork) _uiWork.Enqueue(() => { try { work(); problem = null; } catch (Exception e) { problem = e; } finally { done.Set(); } });
        SendMessage(_hWallWnd, WM_APP_RUN, IntPtr.Zero, IntPtr.Zero);
        // An earlier message may have begun the work, and still be at it.
        while (!done.WaitOne(200) && _running && IsWindow(_hWallWnd)) { }
        if (problem != null) throw problem;
    }
    private static void RunUiWork()
    {
        while (true)
        {
            Action next;
            lock (_uiWork) { if (_uiWork.Count == 0) return; next = _uiWork.Dequeue(); }
            try { next(); } catch (Exception) { }
        }
    }

    private static void SyncLocalClipboardToTile(MacTileSession tile)
    {
        if (tile == null || !tile.Connected) return;
        uint number = GetClipboardSequenceNumber();
        if (tile.ClipNumber == number || !WinClipboard.IsFree(_hWallWnd)) return; // Tick() tries again.
        tile.ClipNumber = number; tile.ClipTime = Clock();
        if (tile.Copies != null)
        {
            WinClipboard.Found found = WinClipboard.Read(_hWallWnd);
            if (found != null)
            {
                tile.ClipText = ""; // The same text may be copied again afterwards.
                tile.Copies.Offer(found.Purpose, found.Files);
                return;
            }
            tile.Copies.Withdraw();
        }
        string text = GetWindowsClipboardText(_hWallWnd);
        if (string.IsNullOrEmpty(text) || text == tile.ClipText || text.Length > 131072) return;
        tile.ClipText = text;
        tile.SendPacket(PKT_CLIP_TEXT, Encoding.UTF8.GetBytes(text));
    }
    private static void ForceSyncLocalClipboardToTile(MacTileSession tile)
    {
        if (tile == null || !tile.Connected) return;
        tile.ClipNumber = 0; tile.ClipText = "";
        SyncLocalClipboardToTile(tile);
    }

    private static void HandleDroppedFiles(MacTileSession tile, IntPtr drop)
    {
        List<string> files;
        try { files = WinClipboard.DroppedFiles(drop); } finally { DragFinish(drop); }
        if (files.Count == 0 || !tile.IsPoppedOut || !tile.Connected || WinHostEngine.IsBeingControlled) return;
        if (tile.Drops != null) tile.Drops.Offer(FileOffer.Drop, () => files);
        else tile.ShowTransfer(FileExchange.PktDrop, new TransferStatus { State = TransferState.Failed, Text = "连接没有加密，不能传送文件。请先更新对方的 LanMac Pro。" });
    }

    // A line at the bottom of the big window. A click cancels or fetches.
    private sealed class TransferLine
    {
        public IntPtr Hwnd;
        public MacTileSession Tile;
        public byte Lane;
        public TransferStatus Status;
        public string Text = "";
        public bool Error;
    }

    private static string SizeText(long bytes)
    {
        if (bytes < 1000000) return Math.Max(1, bytes / 1000) + " KB";
        return bytes < 1000000000 ? (bytes / 1e6).ToString("0.#") + " MB" : (bytes / 1e9).ToString("0.##") + " GB";
    }

    private static void PlaceTransferLine(MacTileSession tile)
    {
        TransferLine line = tile.Line;
        if (line == null || tile.PopoutHwnd == IntPtr.Zero || !IsWindow(line.Hwnd)) return;
        IntPtr hdc = GetDC(line.Hwnd);
        int wanted = MeasureTextWidth(hdc, _hFontBold, line.Text) + 36;
        ReleaseDC(line.Hwnd, hdc);
        RECT area;
        GetWindowRect(tile.VideoHwnd, out area);
        int width = Math.Max(120, Math.Min(area.Right - area.Left - 24, wanted));
        SetWindowPos(line.Hwnd, IntPtr.Zero, area.Left + (area.Right - area.Left - width) / 2, area.Bottom - 48, width, 30, 0x0010 | 0x0004 | (tile.PopoutMinimized ? 0x0080u : 0x0040u));
        InvalidateRect(line.Hwnd, IntPtr.Zero, false);
    }

    private static IntPtr TransferWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        TransferLine line;
        if (!_transferByHwnd.TryGetValue(hWnd, out line)) return DefWindowProc(hWnd, msg, wParam, lParam);
        switch (msg)
        {
            case WM_SETCURSOR:
                SetCursor(_hCurHand);
                return new IntPtr(1);
            case WM_TIMER:
                line.Tile.HideTransfer();
                return IntPtr.Zero;
            case 0x0021: // WM_MOUSEACTIVATE: the keyboard stays with the remote screen.
                return new IntPtr(3);
            case WM_LBUTTONDOWN:
            {
                MacTileSession tile = line.Tile;
                FileExchange exchange = line.Lane == FileExchange.PktDrop ? tile.Drops : tile.Copies;
                TransferState state = line.Status.State;
                if (exchange != null && state == TransferState.Waiting) exchange.Fetch();
                else if (exchange != null && (state == TransferState.Sending || state == TransferState.Receiving)) exchange.Cancel();
                tile.HideTransfer();
                return IntPtr.Zero;
            }
            case WM_ERASEBKGND:
                return new IntPtr(1);
            case WM_PAINT:
            {
                PAINTSTRUCT ps;
                IntPtr hdc = BeginPaint(hWnd, out ps);
                if (hdc != IntPtr.Zero)
                {
                    RECT r; GetClientRect(hWnd, out r);
                    FillRoundPill(hdc, r.Left, r.Top, r.Right, r.Bottom, 3, line.Error ? Rgb(54, 18, 28) : Rgb(12, 42, 62), line.Error ? Rgb(244, 63, 94) : Rgb(0, 195, 240), 1);
                    SetBkMode(hdc, 1);
                    IntPtr old = SelectObject(hdc, _hFontBold);
                    SetTextColor(hdc, line.Error ? Rgb(253, 164, 175) : Rgb(226, 240, 255));
                    r.Left += 12; r.Right -= 12;
                    DrawText(hdc, line.Text, -1, ref r, 0x00008025);
                    SelectObject(hdc, old);
                }
                EndPaint(hWnd, ref ps);
                return IntPtr.Zero;
            }
        }
        return DefWindowProc(hWnd, msg, wParam, lParam);
    }

    private sealed partial class MacTileSession
    {
        public FileExchange Copies, Drops;
        public uint ClipNumber = 0; // The clipboard's number when it was last looked at.
        public string ClipText = "";
        public double ClipTime = 0;
        public bool WinHeld = false; // The keyboard hook keeps the Windows key from Windows.
        private volatile bool _clipLost = false;
        private int _pastes = 0, _waitingPaste = 0;
        public TransferLine Line;
        private readonly Dictionary<byte, double> _transferBegan = new Dictionary<byte, double>();

        // Any thread.
        private FileExchange MakeExchange(byte type, int run, PacketChannel channel)
        {
            // Only what was copied over there may arrive here, never dropped files.
            return new FileExchange(WanMode, FileExchange.Store,
                purpose => type == FileExchange.PktFile && purpose != FileOffer.Drop && TakesClipboard,
                packet => SendUncounted(channel, type, packet),
                (purpose, files) =>
                {
                    InvokeOnUi(() =>
                    {
                        if (!IsMine(run)) throw new TransferException("连接已断开。");
                        WinClipboard.Write(_hWallWnd, purpose, files);
                        ClipNumber = GetClipboardSequenceNumber();
                        ClipText = "";
                    });
                    return "已复制到本机，可以粘贴";
                },
                status => RunOnUi(() => { if (IsMine(run)) ShowTransfer(type, status); }));
        }
        // Files limit themselves. They must not be left out, nor count against the mouse.
        private void SendUncounted(PacketChannel channel, byte type, byte[] payload)
        {
            lock (_sendQLock)
            {
                if (_channel != channel) return;
                _sendQ.Enqueue(new KeyValuePair<byte, byte[]>(type, payload));
                System.Threading.Monitor.Pulse(_sendQLock);
            }
        }
        private bool TakesClipboard { get { return IsPoppedOut && (_focusedPopoutTile == this || _focusedPopoutTile == null); } }

        // When the connection is up, and when it is over.
        private void Attach(int run, FileExchange copies, FileExchange drops)
        {
            RunOnUi(() =>
            {
                if (!IsMine(run)) return;
                Copies = copies; Drops = drops;
                _soundMode = 0; // What the other side knew about this connection is gone.
                UpdateSound();
                if (_clipLost) { _clipLost = false; ClipNumber = 0; ClipText = ""; }
                if (_focusedPopoutTile == this) SyncLocalClipboardToTile(this);
            });
        }
        private void Detach(FileExchange copies, FileExchange drops, double heard)
        {
            // Something that was copied just before the end may not have arrived.
            if ((copies != null && copies.IsDelivering) || ClipTime > heard - 1) _clipLost = true;
            if (copies != null) { copies.Close(); drops.Close(); }
            RunOnUi(() =>
            {
                if (Copies != copies) return;
                Copies = null; Drops = null; _waitingPaste = 0;
                HideTransfer();
            });
            RunOnUi(UpdateSound);
        }

        // Follows the state of the window and the settings. Called at least once a second.
        private volatile SoundPlayer _player;
        private byte _soundMode = 0;
        public void UpdateSound()
        {
            byte wanted = Connected && IsEncrypted && IsPoppedOut && _playSound ? (byte)(PlainAudio.Wanted | (_muteRemote ? 1 : 2)) : (byte)0;
            if (wanted == _soundMode) return;
            _soundMode = wanted;
            SendSetConfig(0x0A, wanted);
            SoundPlayer old = _player;
            if (wanted == 0) { _player = null; if (old != null) old.Stop(); }
            else if (old == null) _player = new SoundPlayer(WanMode ? 120 : 50);
        }

        // Holds back the paste keys while the copied files are still on their way. Returns
        // false if there is nothing to wait for.
        public bool PasteWhenDelivered()
        {
            FileExchange copies = Copies;
            if (!Connected || copies == null || !copies.IsDelivering) return false;
            if (_waitingPaste != 0) return true; // Pressed again, or held down.
            int mine = ++_pastes;
            _waitingPaste = mine;
            copies.WhenDelivered(ok => RunOnUi(() =>
            {
                if (_waitingPaste != mine) return;
                _waitingPaste = 0;
                if (!ok || Copies != copies || !Connected || !IsPoppedOut || !PopoutFocused) return;
                // The key may have been released meanwhile.
                ushort key = IsWindowsHost ? (ushort)0x11 : (ushort)0x5B;
                SendKeyRaw(key, 0, true, key == 0x5B);
                SendKeyRaw(0x56, 0, true, false); SendKeyRaw(0x56, 0, false, false);
                if (!PasteKeyHeld) SendKeyRaw(key, 0, false, key == 0x5B);
            }));
            return true;
        }
        // Clicking or typing elsewhere meanwhile would make the paste land in the wrong place.
        public void ForgetPaste() { _waitingPaste = 0; }
        // The key that pastes on the other side, as it is mapped here.
        public bool PasteKeyHeld { get { return IsWindowsHost || _ctrlAsCmd ? IsKeyHeld(0x11) : WinHeld; } }

        public void ShowTransfer(byte lane, TransferStatus s)
        {
            bool visible = Line != null && Line.Lane == lane, drop = lane == FileExchange.PktDrop;
            if (s.State == TransferState.Sending || s.State == TransferState.Receiving)
            {
                double began;
                if (!_transferBegan.TryGetValue(lane, out began)) _transferBegan[lane] = began = Clock();
                if (visible || drop || Clock() - began > 0.4)
                    Present(lane, s, (s.State == TransferState.Sending ? "正在传送" : "正在接收") + s.Text + " " + (int)(s.Part * 100) + "% · 点击取消", 0);
                return;
            }
            _transferBegan.Remove(lane);
            string paste = IsWindowsHost || _ctrlAsCmd ? "Ctrl+V" : "Win+V";
            if (s.State == TransferState.Idle) { if (visible) HideTransfer(); }
            else if (s.State == TransferState.Ready) Present(lane, s, "已复制" + s.Text + "（" + SizeText(s.Bytes) + "），在远端按 " + paste + " 时开始传送", 5);
            else if (s.State == TransferState.Waiting) Present(lane, s, "⬇ 对方复制了" + s.Text + "（" + SizeText(s.Bytes) + "），点击传到本机", 30);
            else if (s.State == TransferState.Finished) { if (visible || drop) Present(lane, s, "✓ " + s.Text, 3); }
            else Present(lane, s, "没有传送成功：" + s.Text, 8);
        }
        private void Present(byte lane, TransferStatus s, string text, int seconds)
        {
            if (!IsPoppedOut || PopoutHwnd == IntPtr.Zero) return;
            if (Line == null)
            {
                IntPtr h = CreateWindowEx(0x08000080u, "LanMacTransferClass", "", 0x80000000u, 0, 0, 200, 30, PopoutHwnd, IntPtr.Zero, _hInst, IntPtr.Zero); // no focus, no taskbar button
                if (h == IntPtr.Zero) return;
                Line = new TransferLine { Hwnd = h, Tile = this };
                _transferByHwnd[h] = Line;
            }
            Line.Lane = lane; Line.Status = s; Line.Text = text; Line.Error = s.State == TransferState.Failed;
            KillTimer(Line.Hwnd, new IntPtr(1));
            if (seconds > 0) SetTimer(Line.Hwnd, new IntPtr(1), (uint)seconds * 1000, IntPtr.Zero);
            PlaceTransferLine(this);
        }
        public void HideTransfer()
        {
            TransferLine line = Line;
            Line = null;
            if (line == null) return;
            _transferByHwnd.Remove(line.Hwnd);
            if (IsWindow(line.Hwnd)) DestroyWindow(line.Hwnd);
        }
    }

    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hWnd, IntPtr hdc);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("shell32.dll")] private static extern void DragAcceptFiles(IntPtr hWnd, bool accept);
    [DllImport("shell32.dll")] private static extern void DragFinish(IntPtr drop);
}
