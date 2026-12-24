using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

// Sound of the remote computer. Macs use Opus among themselves, which Windows cannot
// encode, so everything to and from Windows uses plain packets of 10 ms in stereo:
//   1, then 480 frames of 16 bit little endian samples at 48 kHz, for local networks
//   2, then 16 bit big endian start value and step index for left and right, then 240
//      frames of IMA ADPCM at 24 kHz, one byte each, left in the lower half
// Every packet stands by itself. The same as PlainAudio in RemoteAudio.swift.
internal static class PlainAudio
{
    public const byte Packet = 0x35;
    public const byte Wanted = 0x10; // Added to the sound mode by viewers that understand it.
    public const int Frames = 480;

    private static readonly int[] Steps = {
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493,
        10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767 };
    private static readonly int[] Moves = { -1, -1, -1, -1, 2, 4, 6, 8 };

    private struct Voice
    {
        public int Value, Index;
        public void Step(int code)
        {
            int step = Steps[Index], change = step >> 3;
            if ((code & 4) != 0) change += step;
            if ((code & 2) != 0) change += step >> 1;
            if ((code & 1) != 0) change += step >> 2;
            Value = Math.Max(-32768, Math.Min(32767, (code & 8) != 0 ? Value - change : Value + change));
            Index = Math.Max(0, Math.Min(88, Index + Moves[code & 7]));
        }
        public int Encode(int sample)
        {
            int step = Steps[Index], off = sample - Value, code = 0;
            if (off < 0) { code = 8; off = -off; }
            if (off >= step) { code |= 4; off -= step; }
            if (off >= step >> 1) { code |= 2; off -= step >> 1; }
            if (off >= step >> 2) code |= 1;
            Step(code);
            return code;
        }
    }

    public sealed class Packer
    {
        private readonly bool _slow;
        private Voice _left, _right;
        public Packer(bool slow) { _slow = slow; }
        // 480 frames, left and right in turn.
        public byte[] Pack(short[] pcm)
        {
            if (!_slow)
            {
                byte[] all = new byte[1 + Frames * 4];
                all[0] = 1;
                Buffer.BlockCopy(pcm, 0, all, 1, Frames * 4);
                return all;
            }
            byte[] p = new byte[7 + Frames / 2];
            p[0] = 2;
            p[1] = (byte)(_left.Value >> 8); p[2] = (byte)_left.Value; p[3] = (byte)_left.Index;
            p[4] = (byte)(_right.Value >> 8); p[5] = (byte)_right.Value; p[6] = (byte)_right.Index;
            for (int i = 0; i < Frames / 2; i++)
                p[7 + i] = (byte)(_left.Encode((pcm[4 * i] + pcm[4 * i + 2]) >> 1) | _right.Encode((pcm[4 * i + 1] + pcm[4 * i + 3]) >> 1) << 4);
            return p;
        }
    }

    public sealed class Unpacker
    {
        private int _left, _right; // the last frame, to draw a line from
        public short[] Unpack(byte[] p, int count)
        {
            short[] pcm = new short[Frames * 2];
            if (count == 1 + Frames * 4 && p[0] == 1) { Buffer.BlockCopy(p, 1, pcm, 0, Frames * 4); return pcm; }
            if (count != 7 + Frames / 2 || p[0] != 2 || p[3] > 88 || p[6] > 88) return null;
            Voice l = new Voice { Value = (short)(p[1] << 8 | p[2]), Index = p[3] }, r = new Voice { Value = (short)(p[4] << 8 | p[5]), Index = p[6] };
            for (int i = 0; i < Frames / 2; i++)
            {
                l.Step(p[7 + i] & 15); r.Step(p[7 + i] >> 4);
                pcm[4 * i] = (short)((_left + l.Value) >> 1); pcm[4 * i + 1] = (short)((_right + r.Value) >> 1);
                pcm[4 * i + 2] = (short)(_left = l.Value); pcm[4 * i + 3] = (short)(_right = r.Value);
            }
            return pcm;
        }
    }

    // Turns whatever the sound card uses into packets. Half a second of silence stops the flow.
    public sealed class Collector
    {
        private readonly Packer _packer;
        private readonly short[] _pcm = new short[Frames * 2];
        private int _filled, _quiet;
        private double _at; // where the next output frame lies between the last two input frames
        private float _lastLeft, _lastRight;
        public Collector(bool slow) { _packer = new Packer(slow); }

        public void Add(float left, float right, int rate, Action<byte[]> emit)
        {
            if (rate == 48000) Put(left, right, emit);
            else
            {
                double step = rate / 48000.0;
                for (; _at < 1; _at += step) Put((float)(_lastLeft + (left - _lastLeft) * _at), (float)(_lastRight + (right - _lastRight) * _at), emit);
                _at -= 1;
                _lastLeft = left; _lastRight = right;
            }
        }
        private static short Clip(float v) { return (short)Math.Max(-32768, Math.Min(32767, (int)Math.Round(v * 32767f))); }
        private void Put(float left, float right, Action<byte[]> emit)
        {
            _pcm[_filled++] = Clip(left); _pcm[_filled++] = Clip(right);
            if (_filled < _pcm.Length) return;
            _filled = 0;
            bool silent = true;
            foreach (short s in _pcm) if (s != 0) { silent = false; break; }
            _quiet = silent ? _quiet + 1 : 0;
            if (_quiet < 50) emit(_packer.Pack(_pcm));
        }
    }
}

// Plays the sound of a remote computer here. Waits for a small reserve before playing, and
// drops a packet now and then when the other clock runs faster or a backlog arrives.
internal sealed class SoundPlayer
{
    private readonly int _wanted, _most;
    private readonly object _lock = new object();
    private readonly PlainAudio.Unpacker _unpacker = new PlainAudio.Unpacker();
    private readonly Queue<IntPtr> _queued = new Queue<IntPtr>(), _free = new Queue<IntPtr>();
    private IntPtr _device;
    private bool _playing, _closed;
    private long _retry;
    private const int Size = PlainAudio.Frames * 4;
    private static readonly int Header = Marshal.SizeOf(typeof(WaveHeader));

    public SoundPlayer(int reserveMs) { _wanted = Math.Max(2, reserveMs / 10); _most = _wanted * 2 + 6; }

    public void Play(byte[] packet, int count)
    {
        lock (_lock)
        {
            if (_closed) return;
            short[] pcm = _unpacker.Unpack(packet, count);
            if (pcm == null || !Open()) return;
            while (_queued.Count > 0 && (Marshal.ReadInt32(_queued.Peek(), FlagsAt) & 1) != 0) _free.Enqueue(_queued.Dequeue()); // played
            if (_queued.Count == 0 && _playing) { waveOutPause(_device); _playing = false; }
            if (_queued.Count >= _most) return;
            IntPtr block = _free.Count > 0 ? _free.Dequeue() : NewBlock();
            Marshal.Copy(pcm, 0, IntPtr.Add(block, Header), pcm.Length);
            if (waveOutWrite(_device, block, Header) != 0) { _free.Enqueue(block); Release(); return; } // The device is gone.
            _queued.Enqueue(block);
            if (!_playing && _queued.Count >= _wanted) { waveOutRestart(_device); _playing = true; }
        }
    }
    private bool Open()
    {
        if (_device != IntPtr.Zero) return true;
        if (Stopwatch.GetTimestamp() < _retry) return false;
        WaveFormat f = new WaveFormat { Tag = 1, Channels = 2, Rate = 48000, BytesPerSecond = 192000, Block = 4, Bits = 16 };
        if (waveOutOpen(out _device, 0xFFFFFFFF, ref f, IntPtr.Zero, IntPtr.Zero, 0) != 0)
        {
            _device = IntPtr.Zero;
            _retry = Stopwatch.GetTimestamp() + Stopwatch.Frequency * 2;
            return false;
        }
        waveOutPause(_device);
        _playing = false;
        return true;
    }
    private IntPtr NewBlock()
    {
        IntPtr block = Marshal.AllocHGlobal(Header + Size);
        Marshal.StructureToPtr(new WaveHeader { Data = IntPtr.Add(block, Header), Length = Size }, block, false);
        waveOutPrepareHeader(_device, block, Header);
        return block;
    }
    private void Release()
    {
        if (_device == IntPtr.Zero) return;
        waveOutReset(_device);
        foreach (Queue<IntPtr> all in new Queue<IntPtr>[] { _queued, _free })
            while (all.Count > 0) { IntPtr b = all.Dequeue(); if (waveOutUnprepareHeader(_device, b, Header) != 33) Marshal.FreeHGlobal(b); } // 33: still playing
        waveOutClose(_device);
        _device = IntPtr.Zero;
    }
    public void Stop() { lock (_lock) { _closed = true; Release(); } }

    [StructLayout(LayoutKind.Sequential, Pack = 2)] private struct WaveFormat { public ushort Tag, Channels; public uint Rate, BytesPerSecond; public ushort Block, Bits, Extra; }
    [StructLayout(LayoutKind.Sequential)] private struct WaveHeader { public IntPtr Data; public int Length, Recorded; public IntPtr User; public int Flags, Loops; public IntPtr Next, Reserved; }
    private static readonly int FlagsAt = Marshal.OffsetOf(typeof(WaveHeader), "Flags").ToInt32();
    [DllImport("winmm.dll")] private static extern int waveOutOpen(out IntPtr device, uint id, ref WaveFormat format, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern int waveOutPrepareHeader(IntPtr device, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveOutUnprepareHeader(IntPtr device, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveOutWrite(IntPtr device, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveOutPause(IntPtr device);
    [DllImport("winmm.dll")] private static extern int waveOutRestart(IntPtr device);
    [DllImport("winmm.dll")] private static extern int waveOutReset(IntPtr device);
    [DllImport("winmm.dll")] private static extern int waveOutClose(IntPtr device);
}

// Captures everything this computer plays (WASAPI loopback), and silences its own speakers
// meanwhile if the viewer wants that.
internal sealed class HostSound
{
    private readonly bool _slow;
    private readonly Action<byte[]> _send;
    private readonly Thread _thread;
    private volatile bool _stopped, _mute;

    public HostSound(bool slow, bool mute, Action<byte[]> send)
    {
        _slow = slow; _mute = mute; _send = send;
        _thread = new Thread(Work) { IsBackground = true, Name = "WinHostSound", Priority = ThreadPriority.AboveNormal };
        _thread.SetApartmentState(ApartmentState.MTA);
        _thread.Start();
    }
    public bool Mute { set { _mute = value; } }
    // Also waits until the speakers are back on.
    public void Stop() { _stopped = true; if (Thread.CurrentThread != _thread) _thread.Join(1000); }

    private void Work()
    {
        try
        {
            while (!_stopped)
            {
                try { Capture(); } catch (Exception) { } // The device is gone, or another one was chosen.
                for (int i = 0; i < 10 && !_stopped; i++) Thread.Sleep(50);
            }
        }
        finally { Speakers.Restore(); }
    }

    private void Capture()
    {
        IMMDeviceEnumerator all = (IMMDeviceEnumerator)new DeviceEnumerator();
        IMMDevice device; string id; object made;
        Check(all.GetDefaultAudioEndpoint(0, 0, out device));
        Check(device.GetId(out id));
        Guid client = typeof(IAudioClient).GUID, capture = typeof(IAudioCaptureClient).GUID;
        Check(device.Activate(ref client, 23, IntPtr.Zero, out made));
        IAudioClient audio = (IAudioClient)made;
        IntPtr format;
        Check(audio.GetMixFormat(out format));
        int channels, rate, bits, kind;
        try
        {
            kind = (ushort)Marshal.ReadInt16(format); channels = Marshal.ReadInt16(format, 2); rate = Marshal.ReadInt32(format, 4); bits = Marshal.ReadInt16(format, 14);
            if (kind == 0xFFFE) kind = Marshal.ReadInt32(format, 24); // the start of the GUID
            Check(audio.Initialize(0, 0x00020000, 2000000, 0, format, IntPtr.Zero)); // loopback, 200 ms
        }
        finally { Marshal.FreeCoTaskMem(format); }
        if (channels < 1 || rate < 8000 || !((kind == 3 && bits == 32) || (kind == 1 && (bits == 16 || bits == 32)))) throw new NotSupportedException();
        Check(audio.GetService(ref capture, out made));
        IAudioCaptureClient source = (IAudioCaptureClient)made;
        PlainAudio.Collector collector = new PlainAudio.Collector(_slow);
        byte[] raw = new byte[0];
        Check(audio.Start());
        try
        {
            long check = 0;
            while (!_stopped)
            {
                if (Stopwatch.GetTimestamp() >= check)
                {
                    check = Stopwatch.GetTimestamp() + Stopwatch.Frequency;
                    IMMDevice now; string current;
                    Check(all.GetDefaultAudioEndpoint(0, 0, out now));
                    Check(now.GetId(out current));
                    if (current != id) return;
                    if (_mute) Speakers.Silence(now, id); else Speakers.Restore();
                }
                uint waiting;
                Check(source.GetNextPacketSize(out waiting));
                if (waiting == 0) { Thread.Sleep(5); continue; }
                IntPtr data; uint frames, flags;
                Check(source.GetBuffer(out data, out frames, out flags, IntPtr.Zero, IntPtr.Zero));
                int bytes = (int)frames * channels * bits / 8;
                if (raw.Length < bytes) raw = new byte[bytes];
                if ((flags & 2) != 0) Array.Clear(raw, 0, bytes); else Marshal.Copy(data, raw, 0, bytes); // 2: silent
                Check(source.ReleaseBuffer(frames));
                for (int i = 0; i < frames; i++)
                {
                    float left = Sample(raw, i * channels, kind, bits), right = channels > 1 ? Sample(raw, i * channels + 1, kind, bits) : left;
                    if (channels >= 6) { float center = Sample(raw, i * channels + 2, kind, bits) * 0.7f; left += center; right += center; }
                    collector.Add(left, right, rate, _send);
                }
            }
        }
        finally { audio.Stop(); }
    }
    private static float Sample(byte[] raw, int n, int kind, int bits)
    {
        if (kind == 3) return BitConverter.ToSingle(raw, n * 4);
        return bits == 16 ? BitConverter.ToInt16(raw, n * 2) / 32768f : BitConverter.ToInt32(raw, n * 4) / 2147483648f;
    }
    private static void Check(int result) { if (result < 0) Marshal.ThrowExceptionForHR(result); }

    // A note of each silenced device is kept until its sound is back on, also when it was
    // unplugged meanwhile or the app crashed.
    public static class Speakers
    {
        private const string Note = @"Software\LanMac\SilencedOutputs";
        private static readonly object Lock = new object();

        internal static void Silence(IMMDevice device, string id)
        {
            lock (Lock)
            {
                IAudioEndpointVolume volume = Volume(device);
                bool silent; Guid none = Guid.Empty;
                // One that the user has silenced stays that way afterwards.
                if (volume.GetMute(out silent) < 0 || silent) return;
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Note)) k.SetValue(id, 1, RegistryValueKind.DWord);
                volume.SetMute(true, ref none);
            }
        }
        // Not from the window's thread.
        public static void Restore()
        {
            lock (Lock)
            {
                try
                {
                    using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Note, true))
                    {
                        if (k == null || k.ValueCount == 0) return;
                        IMMDeviceEnumerator all = (IMMDeviceEnumerator)new DeviceEnumerator();
                        foreach (string id in k.GetValueNames())
                        {
                            IMMDevice device; Guid none = Guid.Empty;
                            try { if (all.GetDevice(id, out device) >= 0 && Volume(device).SetMute(false, ref none) >= 0) k.DeleteValue(id, false); } catch (Exception) { }
                        }
                    }
                }
                catch (Exception) { }
            }
        }
        private static IAudioEndpointVolume Volume(IMMDevice device)
        {
            object made; Guid iid = typeof(IAudioEndpointVolume).GUID;
            Check(device.Activate(ref iid, 23, IntPtr.Zero, out made));
            return (IAudioEndpointVolume)made;
        }
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] private class DeviceEnumerator { }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int flow, int states, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object made);
        [PreserveSig] int OpenPropertyStore(int access, out IntPtr store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }
    [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        [PreserveSig] int Initialize(int mode, uint flags, long buffer, long period, IntPtr format, IntPtr session);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint frames);
        [PreserveSig] int IsFormatSupported(int mode, IntPtr format, out IntPtr closest);
        [PreserveSig] int GetMixFormat(out IntPtr format);
        [PreserveSig] int GetDevicePeriod(out long usual, out long least);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr handle);
        [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object made);
    }
    [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, IntPtr position, IntPtr time);
        [PreserveSig] int ReleaseBuffer(uint frames);
        [PreserveSig] int GetNextPacketSize(out uint frames);
    }
    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioEndpointVolume
    {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid context);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(uint channel, float level, ref Guid context);
        [PreserveSig] int SetChannelVolumeLevelScalar(uint channel, float level, ref Guid context);
        [PreserveSig] int GetChannelVolumeLevel(uint channel, out float level);
        [PreserveSig] int GetChannelVolumeLevelScalar(uint channel, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid context);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
    }
}
