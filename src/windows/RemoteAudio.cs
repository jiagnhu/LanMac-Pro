using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

// RemoteAudio.cs - v5.0.2 Wire-Compatible 48kHz Stereo 10ms Opus Audio Streaming & Crash-Safe Host Speaker Mute
// Exact wire compatibility with src/macos/RemoteAudio.swift (PKT_AUDIO = 0x33, PKT_SET_CONFIG 0x0A: 0=off, 1=mute+stream, 2=stream).
internal static class OpusRuntime
{
    public const int SampleRate = 48000;
    public const int Channels = 2;
    public const int FrameSamples = 480; // 10 ms at 48 kHz
    public const int MaxPacketBytes = 1500;
    public const string EmbeddedResName = "LanMac.concentus";

    private static readonly object _loadLock = new object();
    private static bool _attempted = false;
    private static Assembly _asm = null;
    private static Type _encType, _decType, _appType;
    private static MethodInfo _encMethod, _decMethod;
    private static PropertyInfo _bitrateProp;

    public static bool EnsureLoaded()
    {
        if (_attempted) return _asm != null;
        lock (_loadLock)
        {
            if (_attempted) return _asm != null;
            _attempted = true;
            try
            {
                byte[] dllBytes = ReadEmbeddedGzip(EmbeddedResName);
                if (dllBytes == null)
                {
                    string nearby = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Concentus.dll");
                    if (File.Exists(nearby)) dllBytes = File.ReadAllBytes(nearby);
                }
                if (dllBytes == null) return false;
                _asm = Assembly.Load(dllBytes);
                _encType = _asm.GetType("Concentus.Structs.OpusEncoder");
                _decType = _asm.GetType("Concentus.Structs.OpusDecoder");
                _appType = _asm.GetType("Concentus.Enums.OpusApplication");
                if (_encType == null || _decType == null || _appType == null) { _asm = null; return false; }
                _bitrateProp = _encType.GetProperty("Bitrate");
                _encMethod = _encType.GetMethod("Encode", new Type[] { typeof(short[]), typeof(int), typeof(int), typeof(byte[]), typeof(int), typeof(int) });
                _decMethod = _decType.GetMethod("Decode", new Type[] { typeof(byte[]), typeof(int), typeof(int), typeof(short[]), typeof(int), typeof(int), typeof(bool) });
                if (_encMethod == null || _decMethod == null) { _asm = null; return false; }
                return true;
            }
            catch { _asm = null; return false; }
        }
    }

    private static byte[] ReadEmbeddedGzip(string resName)
    {
        try
        {
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(resName))
            {
                if (s == null) return null;
                using (var gz = new GZipStream(s, CompressionMode.Decompress))
                using (var ms = new MemoryStream())
                {
                    gz.CopyTo(ms);
                    return ms.ToArray();
                }
            }
        }
        catch { return null; }
    }

    public static object CreateEncoder(bool slow)
    {
        if (!EnsureLoaded()) return null;
        try
        {
            object app = Enum.Parse(_appType, "OPUS_APPLICATION_AUDIO");
            object enc = Activator.CreateInstance(_encType, new object[] { SampleRate, Channels, app });
            if (_bitrateProp != null) _bitrateProp.SetValue(enc, slow ? 48000 : 160000, null);
            return enc;
        }
        catch { return null; }
    }

    public static int EncodeFrame(object encoder, short[] pcmInterleaved, byte[] outBuf)
    {
        if (encoder == null || _encMethod == null) return 0;
        try
        {
            return (int)_encMethod.Invoke(encoder, new object[] { pcmInterleaved, 0, FrameSamples, outBuf, 0, outBuf.Length });
        }
        catch { return 0; }
    }

    public static object CreateDecoder()
    {
        if (!EnsureLoaded()) return null;
        try { return Activator.CreateInstance(_decType, new object[] { SampleRate, Channels }); }
        catch { return null; }
    }

    public static int DecodeFrame(object decoder, byte[] packet, short[] pcmOut)
    {
        if (decoder == null || _decMethod == null || packet == null || packet.Length == 0 || packet.Length > MaxPacketBytes) return 0;
        try
        {
            return (int)_decMethod.Invoke(decoder, new object[] { packet, 0, packet.Length, pcmOut, 0, pcmOut.Length / Channels, false });
        }
        catch { return 0; }
    }
}

// Fallback Opus decoder using Windows 10/11 built-in Microsoft Opus Audio Decoder MFT (zero external dependencies!)
internal sealed class MfOpusDecoderFallback : IDisposable
{
    private static readonly Guid CAT_AUDIO_DEC = new Guid("9ea73fb4-ef7a-4559-8d5d-719d8f0426c7");
    private static readonly Guid MAJOR_AUDIO   = new Guid("73647561-0000-0010-8000-00aa00389b71");
    private static readonly Guid SUB_OPUS      = new Guid("0000704f-0000-0010-8000-00aa00389b71");
    private static readonly Guid SUB_FLOAT     = new Guid("00000003-0000-0010-8000-00aa00389b71");
    private static readonly Guid SUB_PCM       = new Guid("00000001-0000-0010-8000-00aa00389b71");
    private static readonly Guid MT_MAJOR      = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid MT_SUBTYPE    = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid MT_CHANNELS   = new Guid("37e48bf5-645e-4c5b-89de-ada9e29b696a");
    private static readonly Guid MT_RATE       = new Guid("5faeeae7-0290-4c31-9e8a-c534f68d9dba");
    private static readonly Guid MT_BPS        = new Guid("f2deb57f-40fa-4764-aa33-ed4f2d1ff669");
    private static readonly Guid MT_ALIGN      = new Guid("322de230-9eeb-43bd-ab7a-ff412251541d");
    private static readonly Guid MT_AVG_BPS    = new Guid("1aab75c8-cfef-451c-ab95-ac034b8e1731");
    private static readonly Guid IID_MFT       = new Guid("bf94c121-5b05-4e6f-8000-ba598961414d");

    [StructLayout(LayoutKind.Sequential)] private struct MFT_REG_INFO { public Guid Major; public Guid Sub; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUT_INFO { public uint Flags; public uint Size; public uint Align; }
    [StructLayout(LayoutKind.Sequential)] private struct MFT_OUT_BUF { public uint StreamId; public IntPtr Sample; public uint Status; public IntPtr Events; }

    [ComImport, Guid("2cd2d921-c447-44a7-a13c-4adabfc247e3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAttr
    {
        [PreserveSig] int GetItem(ref Guid k, IntPtr v); [PreserveSig] int GetItemType(ref Guid k, out int t);
        [PreserveSig] int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] int Compare(IAttr t, int m, out bool r);
        [PreserveSig] int GetUINT32(ref Guid k, out uint v); [PreserveSig] int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] int GetDouble(ref Guid k, out double v); [PreserveSig] int GetGUID(ref Guid k, out Guid v);
        [PreserveSig] int GetStringLength(ref Guid k, out uint l); [PreserveSig] int GetString(ref Guid k, IntPtr s, uint b, out uint l);
        [PreserveSig] int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] int GetBlobSize(ref Guid k, out uint l);
        [PreserveSig] int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] int SetItem(ref Guid k, IntPtr v);
        [PreserveSig] int DeleteItem(ref Guid k); [PreserveSig] int DeleteAllItems();
        [PreserveSig] int SetUINT32(ref Guid k, uint v); [PreserveSig] int SetUINT64(ref Guid k, ulong v);
        [PreserveSig] int SetDouble(ref Guid k, double v); [PreserveSig] int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v);
        [PreserveSig] int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] int LockStore(); [PreserveSig] int UnlockStore(); [PreserveSig] int GetCount(out uint c);
        [PreserveSig] int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] int CopyAllItems(IAttr d);
    }

    [ComImport, Guid("7fee9e9a-4a89-47a6-899c-b6a53a70fb67"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAct : IAttr
    {
        [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t);
        [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IAttr t, int m, out bool r);
        [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v);
        [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, IntPtr s, uint b, out uint l);
        [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l);
        [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v);
        [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems();
        [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v);
        [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v);
        [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c);
        [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IAttr d);
        [PreserveSig] int ActivateObject(ref Guid riid, out IntPtr ppv);
        [PreserveSig] int ShutdownObject();
        [PreserveSig] int DetachObject();
    }

    [ComImport, Guid("44ae0fa8-ea31-4109-8d2e-4cae4997c555"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMediaType : IAttr { }

    [ComImport, Guid("045fa593-8799-42b8-bc8d-8968c6453507"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMediaBuf
    {
        [PreserveSig] int Lock(out IntPtr p, out uint maxLen, out uint curLen);
        [PreserveSig] int Unlock();
        [PreserveSig] int GetCurrentLength(out uint len);
        [PreserveSig] int SetCurrentLength(uint len);
        [PreserveSig] int GetMaxLength(out uint maxLen);
    }

    [ComImport, Guid("c40a00f2-b93a-4d80-ae8c-5a1c634f58e4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISample : IAttr
    {
        [PreserveSig] new int GetItem(ref Guid k, IntPtr v); [PreserveSig] new int GetItemType(ref Guid k, out int t);
        [PreserveSig] new int CompareItem(ref Guid k, IntPtr v, out bool r); [PreserveSig] new int Compare(IAttr t, int m, out bool r);
        [PreserveSig] new int GetUINT32(ref Guid k, out uint v); [PreserveSig] new int GetUINT64(ref Guid k, out ulong v);
        [PreserveSig] new int GetDouble(ref Guid k, out double v); [PreserveSig] new int GetGUID(ref Guid k, out Guid v);
        [PreserveSig] new int GetStringLength(ref Guid k, out uint l); [PreserveSig] new int GetString(ref Guid k, IntPtr s, uint b, out uint l);
        [PreserveSig] new int GetAllocatedString(ref Guid k, out IntPtr s, out uint l); [PreserveSig] new int GetBlobSize(ref Guid k, out uint l);
        [PreserveSig] new int GetBlob(ref Guid k, byte[] b, uint c, out uint l); [PreserveSig] new int GetAllocatedBlob(ref Guid k, out IntPtr b, out uint l);
        [PreserveSig] new int GetUnknown(ref Guid k, ref Guid riid, out IntPtr v); [PreserveSig] new int SetItem(ref Guid k, IntPtr v);
        [PreserveSig] new int DeleteItem(ref Guid k); [PreserveSig] new int DeleteAllItems();
        [PreserveSig] new int SetUINT32(ref Guid k, uint v); [PreserveSig] new int SetUINT64(ref Guid k, ulong v);
        [PreserveSig] new int SetDouble(ref Guid k, double v); [PreserveSig] new int SetGUID(ref Guid k, ref Guid v);
        [PreserveSig] new int SetString(ref Guid k, [MarshalAs(UnmanagedType.LPWStr)] string v);
        [PreserveSig] new int SetBlob(ref Guid k, byte[] b, uint c); [PreserveSig] new int SetUnknown(ref Guid k, IntPtr v);
        [PreserveSig] new int LockStore(); [PreserveSig] new int UnlockStore(); [PreserveSig] new int GetCount(out uint c);
        [PreserveSig] new int GetItemByIndex(uint i, out Guid k, IntPtr v); [PreserveSig] new int CopyAllItems(IAttr d);
        [PreserveSig] int GetSampleFlags(out uint f); [PreserveSig] int SetSampleFlags(uint f);
        [PreserveSig] int GetSampleTime(out long t); [PreserveSig] int SetSampleTime(long t);
        [PreserveSig] int GetSampleDuration(out long d); [PreserveSig] int SetSampleDuration(long d);
        [PreserveSig] int GetBufferCount(out uint c); [PreserveSig] int GetBufferByIndex(uint i, out IMediaBuf b);
        [PreserveSig] int ConvertToContiguousBuffer(out IMediaBuf b); [PreserveSig] int AddBuffer(IMediaBuf b);
        [PreserveSig] int RemoveBufferByIndex(uint i); [PreserveSig] int RemoveAllBuffers();
        [PreserveSig] int GetTotalLength(out uint len); [PreserveSig] int CopyToBuffer(IMediaBuf b);
    }

    [ComImport, Guid("bf94c121-5b05-4e6f-8000-ba598961414d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMft
    {
        [PreserveSig] int GetStreamLimits(out uint iMin, out uint iMax, out uint oMin, out uint oMax);
        [PreserveSig] int GetStreamCount(out uint iCnt, out uint oCnt);
        [PreserveSig] int GetStreamIDs(uint iSz, uint[] iIds, uint oSz, uint[] oIds);
        [PreserveSig] int GetInputStreamInfo(uint id, IntPtr info);
        [PreserveSig] int GetOutputStreamInfo(uint id, out MFT_OUT_INFO info);
        [PreserveSig] int GetAttributes(out IAttr a);
        [PreserveSig] int GetInputStreamAttributes(uint id, out IAttr a);
        [PreserveSig] int GetOutputStreamAttributes(uint id, out IAttr a);
        [PreserveSig] int DeleteInputStream(uint id); [PreserveSig] int AddInputStreams(uint c, uint[] ids);
        [PreserveSig] int GetInputAvailableType(uint id, uint idx, out IMediaType t);
        [PreserveSig] int GetOutputAvailableType(uint id, uint idx, out IMediaType t);
        [PreserveSig] int SetInputType(uint id, IMediaType t, uint f);
        [PreserveSig] int SetOutputType(uint id, IMediaType t, uint f);
        [PreserveSig] int GetInputCurrentType(uint id, out IMediaType t);
        [PreserveSig] int GetOutputCurrentType(uint id, out IMediaType t);
        [PreserveSig] int GetInputStatus(uint id, out uint f);
        [PreserveSig] int GetOutputStatus(out uint f);
        [PreserveSig] int SetOutputBounds(long lo, long hi);
        [PreserveSig] int ProcessEvent(uint id, IntPtr ev);
        [PreserveSig] int ProcessMessage(uint msg, IntPtr param);
        [PreserveSig] int ProcessInput(uint id, ISample s, uint f);
        [PreserveSig] int ProcessOutput(uint f, uint cnt, ref MFT_OUT_BUF bufs, out uint status);
    }

    [DllImport("mfplat.dll")] private static extern int MFTEnumEx(Guid cat, uint flags, ref MFT_REG_INFO inType, IntPtr outType, out IntPtr ppAct, out uint count);
    [DllImport("mfplat.dll")] private static extern int MFCreateMediaType(out IMediaType mt);
    [DllImport("mfplat.dll")] private static extern int MFCreateSample(out ISample s);
    [DllImport("mfplat.dll")] private static extern int MFCreateMemoryBuffer(uint cbMax, out IMediaBuf b);

    private IMft _mft;
    private bool _outIsFloat;
    private long _pts = 0;

    public static MfOpusDecoderFallback TryCreate()
    {
        var dec = new MfOpusDecoderFallback();
        if (dec.Init()) return dec;
        dec.Dispose();
        return null;
    }

    private bool Init()
    {
        IntPtr ppAct = IntPtr.Zero;
        try
        {
            var reg = new MFT_REG_INFO { Major = MAJOR_AUDIO, Sub = SUB_OPUS };
            uint count;
            if (MFTEnumEx(CAT_AUDIO_DEC, 0x3F, ref reg, IntPtr.Zero, out ppAct, out count) < 0 || count == 0 || ppAct == IntPtr.Zero) return false;
            IntPtr pFirst = Marshal.ReadIntPtr(ppAct, 0);
            var act = (IAct)Marshal.GetObjectForIUnknown(pFirst);
            IntPtr pMft;
            Guid gMft = IID_MFT;
            int hr = act.ActivateObject(ref gMft, out pMft);
            Marshal.ReleaseComObject(act);
            for (uint i = 0; i < count; i++) Marshal.Release(Marshal.ReadIntPtr(ppAct, (int)(i * IntPtr.Size)));
            Marshal.FreeCoTaskMem(ppAct); ppAct = IntPtr.Zero;
            if (hr < 0 || pMft == IntPtr.Zero) return false;
            _mft = (IMft)Marshal.GetObjectForIUnknown(pMft);
            Marshal.Release(pMft);

            IMediaType inMt;
            if (MFCreateMediaType(out inMt) < 0) return false;
            try
            {
                Guid kMaj = MT_MAJOR, vMaj = MAJOR_AUDIO, kSub = MT_SUBTYPE, vSub = SUB_OPUS, kCh = MT_CHANNELS, kRate = MT_RATE;
                inMt.SetGUID(ref kMaj, ref vMaj);
                inMt.SetGUID(ref kSub, ref vSub);
                inMt.SetUINT32(ref kCh, 2);
                inMt.SetUINT32(ref kRate, 48000);
                if (_mft.SetInputType(0, inMt, 0) < 0) return false;
            }
            finally { Marshal.ReleaseComObject(inMt); }

            bool selected = false;
            for (uint idx = 0; idx < 16; idx++)
            {
                IMediaType outMt;
                if (_mft.GetOutputAvailableType(0, idx, out outMt) < 0 || outMt == null) break;
                try
                {
                    Guid kSub = MT_SUBTYPE, sub;
                    if (outMt.GetGUID(ref kSub, out sub) == 0 && (sub == SUB_PCM || sub == SUB_FLOAT))
                    {
                        Guid kCh = MT_CHANNELS, kRate = MT_RATE, kBps = MT_BPS, kAlign = MT_ALIGN, kAvg = MT_AVG_BPS;
                        outMt.SetUINT32(ref kCh, 2);
                        outMt.SetUINT32(ref kRate, 48000);
                        uint bps = (sub == SUB_FLOAT) ? 32u : 16u;
                        outMt.SetUINT32(ref kBps, bps);
                        outMt.SetUINT32(ref kAlign, bps / 4u);
                        outMt.SetUINT32(ref kAvg, 48000u * (bps / 4u));
                        if (_mft.SetOutputType(0, outMt, 0) == 0)
                        {
                            _outIsFloat = (sub == SUB_FLOAT);
                            selected = true;
                            break;
                        }
                    }
                }
                finally { Marshal.ReleaseComObject(outMt); }
            }
            if (!selected) return false;
            _mft.ProcessMessage(0x10000000, IntPtr.Zero); // NOTIFY_BEGIN_STREAMING
            _mft.ProcessMessage(0x10000003, IntPtr.Zero); // NOTIFY_START_OF_STREAM
            return true;
        }
        catch
        {
            if (ppAct != IntPtr.Zero) Marshal.FreeCoTaskMem(ppAct);
            return false;
        }
    }

    public int Decode(byte[] packet, short[] pcmOut)
    {
        if (_mft == null || packet == null || packet.Length == 0) return 0;
        ISample inS = null; IMediaBuf inB = null;
        try
        {
            if (MFCreateSample(out inS) < 0 || MFCreateMemoryBuffer((uint)packet.Length, out inB) < 0) return 0;
            IntPtr p; uint mx, cur;
            if (inB.Lock(out p, out mx, out cur) == 0)
            {
                Marshal.Copy(packet, 0, p, packet.Length);
                inB.Unlock();
                inB.SetCurrentLength((uint)packet.Length);
            }
            inS.AddBuffer(inB);
            inS.SetSampleTime(_pts);
            inS.SetSampleDuration(100000); // 10 ms in 100ns units
            _pts += 100000;
            if (_mft.ProcessInput(0, inS, 0) < 0) return 0;
        }
        finally
        {
            if (inB != null) Marshal.ReleaseComObject(inB);
            if (inS != null) Marshal.ReleaseComObject(inS);
        }

        MFT_OUT_INFO oi;
        _mft.GetOutputStreamInfo(0, out oi);
        bool mftProvides = (oi.Flags & 0x100u) != 0;
        ISample outS = null; IMediaBuf outB = null;
        try
        {
            var ob = new MFT_OUT_BUF { StreamId = 0 };
            if (!mftProvides)
            {
                if (MFCreateSample(out outS) < 0 || MFCreateMemoryBuffer(Math.Max(oi.Size, 524288u), out outB) < 0) return 0;
                outS.AddBuffer(outB);
                ob.Sample = Marshal.GetIUnknownForObject(outS);
            }
            uint st;
            int hr = _mft.ProcessOutput(0, 1, ref ob, out st);
            if (ob.Events != IntPtr.Zero) Marshal.Release(ob.Events);
            if (hr < 0 || ob.Sample == IntPtr.Zero)
            {
                if (ob.Sample != IntPtr.Zero) Marshal.Release(ob.Sample);
                return 0;
            }
            ISample res = mftProvides ? (ISample)Marshal.GetObjectForIUnknown(ob.Sample) : outS;
            Marshal.Release(ob.Sample);
            IMediaBuf cb = null;
            try
            {
                if (res.ConvertToContiguousBuffer(out cb) < 0 || cb == null) return 0;
                IntPtr p; uint mx, len;
                if (cb.Lock(out p, out mx, out len) < 0) return 0;
                try
                {
                    if (_outIsFloat)
                    {
                        int nFloat = Math.Min((int)(len / 4), pcmOut.Length);
                        float[] tmp = new float[nFloat];
                        Marshal.Copy(p, tmp, 0, nFloat);
                        for (int i = 0; i < nFloat; i++)
                        {
                            float v = tmp[i];
                            if (float.IsNaN(v) || float.IsInfinity(v)) v = 0f;
                            else if (v > 1f) v = 1f;
                            else if (v < -1f) v = -1f;
                            pcmOut[i] = (short)(v * 32767f);
                        }
                        return nFloat / OpusRuntime.Channels;
                    }
                    else
                    {
                        int nShort = Math.Min((int)(len / 2), pcmOut.Length);
                        Marshal.Copy(p, pcmOut, 0, nShort);
                        return nShort / OpusRuntime.Channels;
                    }
                }
                finally { cb.Unlock(); }
            }
            finally
            {
                if (cb != null) Marshal.ReleaseComObject(cb);
                if (mftProvides && res != null) Marshal.ReleaseComObject(res);
            }
        }
        finally
        {
            if (outB != null) Marshal.ReleaseComObject(outB);
            if (outS != null) Marshal.ReleaseComObject(outS);
        }
    }

    public void Dispose()
    {
        if (_mft != null) { try { Marshal.ReleaseComObject(_mft); } catch { } _mft = null; }
    }
}

// Low-latency 48kHz stereo Opus player (exact jitter reserve semantics of RemoteAudio.swift)
internal sealed class WinRemoteAudioPlayer : IDisposable
{
    private const int RingSlots = 28;
    private const int BytesPerFrame = OpusRuntime.FrameSamples * OpusRuntime.Channels * 2; // 1920 bytes = 10 ms

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEFORMATEX
    {
        public ushort wFormatTag, nChannels;
        public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WAVEHDR
    {
        public IntPtr lpData;
        public uint dwBufferLength, dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags, dwLoops;
        public IntPtr lpNext, reserved;
    }

    [DllImport("winmm.dll")] private static extern int waveOutOpen(out IntPtr hwo, uint uDeviceID, ref WAVEFORMATEX fmt, IntPtr cb, IntPtr inst, uint flags);
    [DllImport("winmm.dll")] private static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveOutUnprepareHeader(IntPtr hwo, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveOutWrite(IntPtr hwo, IntPtr hdr, int size);
    [DllImport("winmm.dll")] private static extern int waveOutReset(IntPtr hwo);
    [DllImport("winmm.dll")] private static extern int waveOutClose(IntPtr hwo);

    private readonly int _wanted, _most;
    private readonly object _qLock = new object();
    private readonly Queue<byte[]> _inQ = new Queue<byte[]>();
    private readonly Thread _thread;
    private volatile bool _alive = true;

    public WinRemoteAudioPlayer(int reserveMs)
    {
        _wanted = Math.Max(2, reserveMs / 10);
        _most = Math.Min(RingSlots - 2, _wanted * 2 + 6);
        _thread = new Thread(PlayLoop) { IsBackground = true, Name = "LanMacAudioPlay", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
    }

    public void Play(byte[] opusPacket)
    {
        if (!_alive || opusPacket == null || opusPacket.Length == 0 || opusPacket.Length > OpusRuntime.MaxPacketBytes) return;
        lock (_qLock)
        {
            if (!_alive) return;
            if (_inQ.Count >= _most) return; // Drop burst/clock-drift overflow to stay low-latency
            _inQ.Enqueue(opusPacket);
            Monitor.Pulse(_qLock);
        }
    }

    private void PlayLoop()
    {
        object concentusDec = OpusRuntime.CreateDecoder();
        MfOpusDecoderFallback mfDec = (concentusDec == null) ? MfOpusDecoderFallback.TryCreate() : null;
        if (concentusDec == null && mfDec == null) return;

        IntPtr hwo = IntPtr.Zero;
        IntPtr[] hdrPtrs = new IntPtr[RingSlots];
        IntPtr[] dataPtrs = new IntPtr[RingSlots];
        bool[] prepared = new bool[RingSlots];
        bool[] inUse = new bool[RingSlots];
        int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
        try
        {
            var fmt = new WAVEFORMATEX
            {
                wFormatTag = 1, nChannels = OpusRuntime.Channels, nSamplesPerSec = OpusRuntime.SampleRate,
                wBitsPerSample = 16, nBlockAlign = OpusRuntime.Channels * 2,
                nAvgBytesPerSec = OpusRuntime.SampleRate * OpusRuntime.Channels * 2, cbSize = 0
            };
            if (waveOutOpen(out hwo, 0xFFFFFFFFu, ref fmt, IntPtr.Zero, IntPtr.Zero, 0) != 0 || hwo == IntPtr.Zero) return;

            for (int i = 0; i < RingSlots; i++)
            {
                dataPtrs[i] = Marshal.AllocHGlobal(BytesPerFrame * 2);
                hdrPtrs[i] = Marshal.AllocHGlobal(hdrSize);
                var h = new WAVEHDR { lpData = dataPtrs[i], dwBufferLength = BytesPerFrame };
                Marshal.StructureToPtr(h, hdrPtrs[i], false);
            }

            short[] pcm = new short[OpusRuntime.FrameSamples * OpusRuntime.Channels * 2];
            Queue<byte[]> prebuf = new Queue<byte[]>();
            bool playing = false;
            int nextSlot = 0;

            while (_alive)
            {
                byte[] pkt = null;
                lock (_qLock)
                {
                    while (_alive && _inQ.Count == 0) Monitor.Wait(_qLock, 40);
                    if (!_alive) break;
                    if (_inQ.Count > 0) pkt = _inQ.Dequeue();
                }
                if (pkt == null) continue;

                // Reclaim finished waveOut buffers and detect underrun
                int activeOut = 0;
                for (int i = 0; i < RingSlots; i++)
                {
                    if (!inUse[i]) continue;
                    var wh = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[i], typeof(WAVEHDR));
                    if ((wh.dwFlags & 1u) != 0) // WHDR_DONE
                    {
                        waveOutUnprepareHeader(hwo, hdrPtrs[i], hdrSize);
                        prepared[i] = false;
                        inUse[i] = false;
                    }
                    else activeOut++;
                }
                if (activeOut == 0 && playing && prebuf.Count == 0) playing = false;

                int samples = (concentusDec != null)
                    ? OpusRuntime.DecodeFrame(concentusDec, pkt, pcm)
                    : mfDec.Decode(pkt, pcm);
                if (samples <= 0) continue;
                int bytes = samples * OpusRuntime.Channels * 2;
                if (bytes > BytesPerFrame * 2) bytes = BytesPerFrame * 2;
                byte[] chunk = new byte[bytes];
                Buffer.BlockCopy(pcm, 0, chunk, 0, bytes);

                if (!playing)
                {
                    prebuf.Enqueue(chunk);
                    if (prebuf.Count < _wanted) continue;
                    playing = true;
                }
                else
                {
                    if (activeOut >= _most) continue;
                    prebuf.Enqueue(chunk);
                }

                while (prebuf.Count > 0 && _alive)
                {
                    int slot = -1;
                    for (int k = 0; k < RingSlots; k++)
                    {
                        int idx = (nextSlot + k) % RingSlots;
                        if (!inUse[idx]) { slot = idx; nextSlot = (idx + 1) % RingSlots; break; }
                    }
                    if (slot < 0) { prebuf.Clear(); break; }
                    byte[] toPlay = prebuf.Dequeue();
                    Marshal.Copy(toPlay, 0, dataPtrs[slot], toPlay.Length);
                    var wh = new WAVEHDR { lpData = dataPtrs[slot], dwBufferLength = (uint)toPlay.Length };
                    Marshal.StructureToPtr(wh, hdrPtrs[slot], false);
                    if (waveOutPrepareHeader(hwo, hdrPtrs[slot], hdrSize) == 0)
                    {
                        prepared[slot] = true;
                        if (waveOutWrite(hwo, hdrPtrs[slot], hdrSize) == 0) inUse[slot] = true;
                        else { waveOutUnprepareHeader(hwo, hdrPtrs[slot], hdrSize); prepared[slot] = false; }
                    }
                }
            }
        }
        catch { }
        finally
        {
            if (hwo != IntPtr.Zero)
            {
                try { waveOutReset(hwo); } catch { }
                for (int i = 0; i < RingSlots; i++)
                {
                    if (prepared[i]) try { waveOutUnprepareHeader(hwo, hdrPtrs[i], hdrSize); } catch { }
                }
                try { waveOutClose(hwo); } catch { }
            }
            for (int i = 0; i < RingSlots; i++)
            {
                if (hdrPtrs[i] != IntPtr.Zero) Marshal.FreeHGlobal(hdrPtrs[i]);
                if (dataPtrs[i] != IntPtr.Zero) Marshal.FreeHGlobal(dataPtrs[i]);
            }
            if (mfDec != null) mfDec.Dispose();
        }
    }

    public void Stop()
    {
        if (!_alive) return;
        _alive = false;
        lock (_qLock) { _inQ.Clear(); Monitor.PulseAll(_qLock); }
    }

    public void Dispose() { Stop(); }
}

// CoreAudio WASAPI COM bindings for Loopback Capture + Hardware Speaker Mute
internal static class CoreAudioApi
{
    public static readonly Guid CLSID_MMDeviceEnumerator = new Guid("bcde0395-e52f-467c-8e3d-c4579291692e");
    public static readonly Guid IID_IAudioClient         = new Guid("1cb9ad4c-dbfa-4c32-b178-c2f568a703b2");
    public static readonly Guid IID_IAudioCaptureClient  = new Guid("c8adbd64-e71e-48a0-a4de-185c395cd317");
    public static readonly Guid IID_IAudioEndpointVolume = new Guid("5cdf2c82-841e-4546-9722-0cf74078229a");

    [ComImport, Guid("a95664d2-9614-4f35-a746-de8db63617e6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, uint stateMask, out IMMDeviceCollection col);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice dev);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice dev);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr cb);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr cb);
    }

    [ComImport, Guid("0bd7a1be-7a1a-44db-8397-cc5392387b5e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice dev);
    }

    [ComImport, Guid("d666063f-1587-4e43-81f1-b948e807363f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, uint clsCtx, IntPtr pActParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(uint access, out IntPtr store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out uint state);
    }

    [ComImport, Guid("5cdf2c82-841e-4546-9722-0cf74078229a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioEndpointVolume
    {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr cb);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr cb);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float db, ref Guid ctx);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid ctx);
        [PreserveSig] int GetMasterVolumeLevel(out float db);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(uint ch, float db, ref Guid ctx);
        [PreserveSig] int SetChannelVolumeLevelScalar(uint ch, float level, ref Guid ctx);
        [PreserveSig] int GetChannelVolumeLevel(uint ch, out float db);
        [PreserveSig] int GetChannelVolumeLevelScalar(uint ch, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid ctx);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
        [PreserveSig] int GetVolumeStepInfo(out uint step, out uint stepCount);
        [PreserveSig] int VolumeStepUp(ref Guid ctx);
        [PreserveSig] int VolumeStepDown(ref Guid ctx);
        [PreserveSig] int QueryHardwareSupport(out uint mask);
        [PreserveSig] int GetVolumeRange(out float minDb, out float maxDb, out float incDb);
    }

    [ComImport, Guid("1cb9ad4c-dbfa-4c32-b178-c2f568a703b2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, uint streamFlags, long bufferDuration, long periodicity, IntPtr pFormat, IntPtr sessionGuid);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint padding);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr pFormat, out IntPtr pClosest);
        [PreserveSig] int GetMixFormat(out IntPtr pFormat);
        [PreserveSig] int GetDevicePeriod(out long defPeriod, out long minPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr hEvent);
        [PreserveSig] int GetService(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport, Guid("c8adbd64-e71e-48a0-a4de-185c395cd317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr pData, out uint numFrames, out uint flags, out ulong devPos, out ulong qpcPos);
        [PreserveSig] int ReleaseBuffer(uint numFrames);
        [PreserveSig] int GetNextPacketSize(out uint numFrames);
    }

    public static IMMDeviceEnumerator CreateEnumerator()
    {
        Type t = Type.GetTypeFromCLSID(CLSID_MMDeviceEnumerator);
        return (IMMDeviceEnumerator)Activator.CreateInstance(t);
    }
}

// Crash-safe host speaker muting (persists muted endpoint IDs in Registry so speakers auto-restore even after crash!)
internal static class WinHostSpeaker
{
    private const string RegPath = @"Software\LanMac";
    private const string RegValue = "MutedAudioDevices";
    private static readonly object _lock = new object();
    private static object _owner = null;

    public static void MuteFor(object sessionOwner)
    {
        lock (_lock)
        {
            _owner = sessionOwner;
            ApplyUnlocked();
        }
    }

    public static void RestoreFor(object sessionOwner)
    {
        lock (_lock)
        {
            if (_owner == sessionOwner)
            {
                _owner = null;
                ApplyUnlocked();
            }
        }
    }

    public static void RestoreAll()
    {
        lock (_lock)
        {
            _owner = null;
            ApplyUnlocked();
        }
    }

    private static List<string> ReadPersisted()
    {
        var list = new List<string>();
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegPath))
            {
                string[] arr = k == null ? null : k.GetValue(RegValue) as string[];
                if (arr != null) foreach (string s in arr) if (!string.IsNullOrEmpty(s)) list.Add(s);
            }
        }
        catch { }
        return list;
    }

    private static void WritePersisted(List<string> ids)
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegPath))
            {
                if (k == null) return;
                if (ids.Count == 0) k.DeleteValue(RegValue, false);
                else k.SetValue(RegValue, ids.ToArray(), RegistryValueKind.MultiString);
            }
        }
        catch { }
    }

    private static void ApplyUnlocked()
    {
        List<string> silenced = ReadPersisted();
        CoreAudioApi.IMMDeviceEnumerator en = null;
        try
        {
            en = CoreAudioApi.CreateEnumerator();
            if (_owner != null)
            {
                CoreAudioApi.IMMDevice dev = null;
                try
                {
                    if (en.GetDefaultAudioEndpoint(0, 1, out dev) != 0 || dev == null) return; // eRender, eMultimedia
                    string id;
                    if (dev.GetId(out id) != 0 || string.IsNullOrEmpty(id)) return;
                    bool alreadyMuted;
                    if (!TryGetMute(dev, out alreadyMuted) || alreadyMuted) return; // Respect user's own mute
                    if (!silenced.Contains(id)) { silenced.Add(id); WritePersisted(silenced); }
                    if (!TrySetMute(dev, true)) { silenced.Remove(id); WritePersisted(silenced); }
                }
                finally { if (dev != null) Marshal.ReleaseComObject(dev); }
            }
            else if (silenced.Count > 0)
            {
                List<string> remaining = new List<string>();
                for (int i = 0; i < silenced.Count; i++)
                {
                    string id = silenced[i];
                    bool restored = false;
                    CoreAudioApi.IMMDevice dev = null;
                    try
                    {
                        if (en.GetDevice(id, out dev) == 0 && dev != null)
                            restored = TrySetMute(dev, false);
                    }
                    finally { if (dev != null) Marshal.ReleaseComObject(dev); }
                    if (!restored) remaining.Add(id);
                }
                WritePersisted(remaining);
            }
        }
        catch { }
        finally { if (en != null) try { Marshal.ReleaseComObject(en); } catch { } }
    }

    private static bool TryGetMute(CoreAudioApi.IMMDevice dev, out bool muted)
    {
        muted = false;
        object obj = null;
        try
        {
            Guid iid = CoreAudioApi.IID_IAudioEndpointVolume;
            if (dev.Activate(ref iid, 23, IntPtr.Zero, out obj) != 0 || obj == null) return false;
            var vol = (CoreAudioApi.IAudioEndpointVolume)obj;
            return vol.GetMute(out muted) == 0;
        }
        catch { return false; }
        finally { if (obj != null) Marshal.ReleaseComObject(obj); }
    }

    private static bool TrySetMute(CoreAudioApi.IMMDevice dev, bool mute)
    {
        object obj = null;
        try
        {
            Guid iid = CoreAudioApi.IID_IAudioEndpointVolume;
            if (dev.Activate(ref iid, 23, IntPtr.Zero, out obj) != 0 || obj == null) return false;
            var vol = (CoreAudioApi.IAudioEndpointVolume)obj;
            Guid ctx = Guid.Empty;
            return vol.SetMute(mute, ref ctx) == 0;
        }
        catch { return false; }
        finally { if (obj != null) Marshal.ReleaseComObject(obj); }
    }
}

// WASAPI Loopback system audio capture -> 48kHz stereo 10ms Opus packets (compatible with macOS RemoteAudio.swift)
internal sealed class WinHostAudioCapture : IDisposable
{
    private readonly bool _slow;
    private readonly Action<byte[]> _emit;
    private readonly Thread _thread;
    private volatile bool _alive = true;

    public WinHostAudioCapture(bool slow, Action<byte[]> emit)
    {
        _slow = slow;
        _emit = emit;
        _thread = new Thread(CaptureLoop) { IsBackground = true, Name = "LanMacAudioCap", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
    }

    private void CaptureLoop()
    {
        object encoder = OpusRuntime.CreateEncoder(_slow);
        if (encoder == null) return;

        short[] frameBuf = new short[OpusRuntime.FrameSamples * OpusRuntime.Channels];
        byte[] opusOut = new byte[OpusRuntime.MaxPacketBytes];
        int framePos = 0; // frames accumulated in frameBuf (0..480)
        int quietCount = 0;

        while (_alive)
        {
            CoreAudioApi.IMMDeviceEnumerator en = null;
            CoreAudioApi.IMMDevice dev = null;
            CoreAudioApi.IAudioClient client = null;
            CoreAudioApi.IAudioCaptureClient cap = null;
            IntPtr pFmt = IntPtr.Zero;
            try
            {
                en = CoreAudioApi.CreateEnumerator();
                if (en.GetDefaultAudioEndpoint(0, 1, out dev) != 0 || dev == null) { Thread.Sleep(500); continue; }
                Guid iidCli = CoreAudioApi.IID_IAudioClient;
                object oCli;
                if (dev.Activate(ref iidCli, 23, IntPtr.Zero, out oCli) != 0 || oCli == null) { Thread.Sleep(500); continue; }
                client = (CoreAudioApi.IAudioClient)oCli;
                if (client.GetMixFormat(out pFmt) != 0 || pFmt == IntPtr.Zero) { Thread.Sleep(500); continue; }

                int wTag = Marshal.ReadInt16(pFmt, 0) & 0xFFFF;
                int ch = Marshal.ReadInt16(pFmt, 2) & 0xFFFF;
                int rate = Marshal.ReadInt32(pFmt, 4);
                int bits = Marshal.ReadInt16(pFmt, 14) & 0xFFFF;
                bool isFloat = (wTag == 3);
                if (wTag == 0xFFFE && Marshal.ReadInt16(pFmt, 16) >= 22)
                {
                    // KSDATAFORMAT_SUBTYPE_IEEE_FLOAT starts with 0x00000003
                    isFloat = (Marshal.ReadInt32(pFmt, 24) == 3);
                }
                if (ch < 1 || rate < 8000 || (!isFloat && bits != 16)) { Thread.Sleep(500); continue; }

                // AUDCLNT_SHAREMODE_SHARED = 0, AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000
                if (client.Initialize(0, 0x00020000u, 200000, 0, pFmt, IntPtr.Zero) != 0) { Thread.Sleep(500); continue; }
                Guid iidCap = CoreAudioApi.IID_IAudioCaptureClient;
                object oCap;
                if (client.GetService(ref iidCap, out oCap) != 0 || oCap == null) { Thread.Sleep(500); continue; }
                cap = (CoreAudioApi.IAudioCaptureClient)oCap;
                if (client.Start() != 0) { Thread.Sleep(500); continue; }

                double ratio = (double)rate / OpusRuntime.SampleRate;
                double srcPhase = 0.0;
                float prevL = 0f, prevR = 0f;
                float[] floatTmp = new float[4096];
                short[] shortTmp = new short[4096];

                while (_alive)
                {
                    uint pktFrames;
                    int hr = cap.GetNextPacketSize(out pktFrames);
                    if (hr < 0) break; // Device invalidated -> re-open default endpoint
                    if (pktFrames == 0) { Thread.Sleep(4); continue; }

                    while (pktFrames > 0 && _alive)
                    {
                        IntPtr pData; uint nFrames, flags; ulong devPos, qpc;
                        hr = cap.GetBuffer(out pData, out nFrames, out flags, out devPos, out qpc);
                        if (hr < 0) { pktFrames = 0; break; }
                        try
                        {
                            bool isSilentBuf = (flags & 2u) != 0 || pData == IntPtr.Zero;
                            int totalSamples = (int)nFrames * ch;
                            if (!isSilentBuf)
                            {
                                if (isFloat && floatTmp.Length < totalSamples) floatTmp = new float[totalSamples];
                                else if (!isFloat && shortTmp.Length < totalSamples) shortTmp = new short[totalSamples];
                                if (isFloat) Marshal.Copy(pData, floatTmp, 0, totalSamples);
                                else Marshal.Copy(pData, shortTmp, 0, totalSamples);
                            }

                            if (rate == OpusRuntime.SampleRate)
                            {
                                for (int i = 0; i < (int)nFrames; i++)
                                {
                                    float l = 0f, r = 0f;
                                    if (!isSilentBuf)
                                    {
                                        int b = i * ch;
                                        if (isFloat) { l = floatTmp[b]; r = (ch > 1) ? floatTmp[b + 1] : l; }
                                        else { l = shortTmp[b] / 32768f; r = (ch > 1) ? shortTmp[b + 1] / 32768f : l; }
                                    }
                                    PushSample(l, r, frameBuf, ref framePos, ref quietCount, encoder, opusOut);
                                }
                            }
                            else
                            {
                                while (srcPhase < nFrames)
                                {
                                    int idx = (int)Math.Floor(srcPhase);
                                    double frac = srcPhase - idx;
                                    float l0, r0, l1, r1;
                                    if (isSilentBuf) { l0 = r0 = l1 = r1 = 0f; }
                                    else
                                    {
                                        if (idx < 0) { l0 = prevL; r0 = prevR; }
                                        else ReadStereo(idx, ch, isFloat, floatTmp, shortTmp, out l0, out r0);
                                        int idx1 = Math.Min((int)nFrames - 1, Math.Max(0, idx + 1));
                                        ReadStereo(idx1, ch, isFloat, floatTmp, shortTmp, out l1, out r1);
                                    }
                                    float l = (float)(l0 + (l1 - l0) * frac);
                                    float r = (float)(r0 + (r1 - r0) * frac);
                                    PushSample(l, r, frameBuf, ref framePos, ref quietCount, encoder, opusOut);
                                    srcPhase += ratio;
                                }
                                if (!isSilentBuf && nFrames > 0)
                                    ReadStereo((int)nFrames - 1, ch, isFloat, floatTmp, shortTmp, out prevL, out prevR);
                                else { prevL = 0f; prevR = 0f; }
                                srcPhase -= nFrames;
                            }
                        }
                        finally { cap.ReleaseBuffer(nFrames); }
                        if (cap.GetNextPacketSize(out pktFrames) < 0) { hr = -1; break; }
                    }
                    if (hr < 0) break;
                }
                try { client.Stop(); } catch { }
            }
            catch { Thread.Sleep(400); }
            finally
            {
                if (pFmt != IntPtr.Zero) Marshal.FreeCoTaskMem(pFmt);
                if (cap != null) try { Marshal.ReleaseComObject(cap); } catch { }
                if (client != null) try { Marshal.ReleaseComObject(client); } catch { }
                if (dev != null) try { Marshal.ReleaseComObject(dev); } catch { }
                if (en != null) try { Marshal.ReleaseComObject(en); } catch { }
            }
        }
    }

    private static void ReadStereo(int frameIdx, int ch, bool isFloat, float[] fBuf, short[] sBuf, out float l, out float r)
    {
        int b = frameIdx * ch;
        if (isFloat) { l = fBuf[b]; r = (ch > 1) ? fBuf[b + 1] : l; }
        else { l = sBuf[b] / 32768f; r = (ch > 1) ? sBuf[b + 1] / 32768f : l; }
    }

    private void PushSample(float l, float r, short[] frameBuf, ref int framePos, ref int quietCount, object encoder, byte[] opusOut)
    {
        if (float.IsNaN(l) || float.IsInfinity(l)) l = 0f; else if (l > 1f) l = 1f; else if (l < -1f) l = -1f;
        if (float.IsNaN(r) || float.IsInfinity(r)) r = 0f; else if (r > 1f) r = 1f; else if (r < -1f) r = -1f;
        frameBuf[framePos * 2] = (short)(l * 32767f);
        frameBuf[framePos * 2 + 1] = (short)(r * 32767f);
        framePos++;
        if (framePos == OpusRuntime.FrameSamples)
        {
            framePos = 0;
            bool silent = true;
            for (int i = 0; i < frameBuf.Length; i++)
            {
                int v = frameBuf[i];
                if (v > 1 || v < -1) { silent = false; break; }
            }
            quietCount = silent ? (quietCount + 1) : 0;
            if (quietCount < 50)
            {
                int n = OpusRuntime.EncodeFrame(encoder, frameBuf, opusOut);
                if (n > 0)
                {
                    byte[] pkt = new byte[n];
                    Buffer.BlockCopy(opusOut, 0, pkt, 0, n);
                    _emit(pkt);
                }
            }
        }
    }

    public void Stop() { _alive = false; }
    public void Dispose() { Stop(); }
}
