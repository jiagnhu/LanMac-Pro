using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32;

// Encrypts everything between two computers, on every route. The same protocol as
// SecureLink.swift, which explains why it is safe. Older versions close the connection on
// the first packet, and the viewer then decides whether going without is acceptable.
internal static class Packets
{
    public const byte KeyReq = 0x04, KeyOk = 0x05, HostProof = 0x06, HelloErr = 0x03, Sealed = 0x50;
    public const int MaxBytes = 8 * 1024 * 1024;

    // False if the other side closed the connection. Errors are thrown.
    public static bool ReadExact(Stream s, byte[] buf, int offset, int count)
    {
        while (count > 0)
        {
            int n = s.Read(buf, offset, count);
            if (n <= 0) return false;
            offset += n; count -= n;
        }
        return true;
    }

    public static byte[] Join(params byte[][] parts)
    {
        int total = 0, at = 0;
        foreach (byte[] p in parts) total += p.Length;
        byte[] all = new byte[total];
        foreach (byte[] p in parts) { Buffer.BlockCopy(p, 0, all, at, p.Length); at += p.Length; }
        return all;
    }

    public static byte[] Slice(byte[] from, int offset, int count)
    {
        byte[] part = new byte[count];
        Buffer.BlockCopy(from, offset, part, 0, count);
        return part;
    }
}

// AES-256-GCM with one key. Works in place, with the 16 byte tag after the text.
internal interface ISealer
{
    void Seal(byte[] nonce, byte[] buf, int offset, int count);
    bool Open(byte[] nonce, byte[] buf, int offset, int count); // count without the tag
}

// One connection. Send from one thread and read from one thread.
internal sealed class PacketChannel
{
    private readonly Stream _stream;
    private readonly ISealer _sealer, _opener;
    private readonly byte[] _header = new byte[5];
    private ulong _sent, _received;

    public PacketChannel(Stream stream) { _stream = stream; }
    public PacketChannel(Stream stream, LinkKeys keys)
    {
        _stream = stream;
        _sealer = LinkCrypto.NewSealer(keys.Sending);
        _opener = LinkCrypto.NewSealer(keys.Receiving);
    }

    public bool IsEncrypted { get { return _sealer != null; } }

    public void Send(byte type, byte[] payload)
    {
        int count = payload == null ? 0 : payload.Length;
        int body = _sealer == null ? count : count + 17;
        byte[] packet = new byte[5 + body];
        packet[0] = _sealer == null ? type : Packets.Sealed;
        packet[1] = (byte)(body >> 24); packet[2] = (byte)(body >> 16); packet[3] = (byte)(body >> 8); packet[4] = (byte)body;
        if (_sealer == null)
        {
            if (count > 0) Buffer.BlockCopy(payload, 0, packet, 5, count);
        }
        else
        {
            packet[5] = type;
            if (count > 0) Buffer.BlockCopy(payload, 0, packet, 6, count);
            _sealer.Seal(Nonce(_sent++), packet, 5, count + 1);
        }
        _stream.Write(packet, 0, packet.Length);
    }

    // The payload ends up at the start of buf, which grows as needed. False ends the
    // connection. A packet that was altered, repeated, dropped, reordered or not encrypted
    // does not open with the expected number.
    public bool Read(ref byte[] buf, int limit, out byte type, out int count)
    {
        type = 0; count = 0;
        if (!Packets.ReadExact(_stream, _header, 0, 5)) return false;
        int body = (_header[1] << 24) | (_header[2] << 16) | (_header[3] << 8) | _header[4];
        if (body < 0 || body > limit) return false;
        if (_opener != null && (_header[0] != Packets.Sealed || body <= 16)) return false;
        if (buf == null || body > buf.Length) buf = new byte[Math.Max(body, buf == null ? 0 : Math.Min(limit, buf.Length * 2))];
        if (!Packets.ReadExact(_stream, buf, 0, body)) return false;
        if (_opener == null) { type = _header[0]; count = body; return true; }
        if (!_opener.Open(Nonce(_received), buf, 0, body - 16)) return false;
        _received++;
        type = buf[0];
        count = body - 17;
        Buffer.BlockCopy(buf, 1, buf, 0, count);
        return true;
    }

    public bool Read(int limit, out byte type, out byte[] payload)
    {
        byte[] buf = null; int count;
        payload = null;
        if (!Read(ref buf, limit, out type, out count)) return false;
        payload = Packets.Slice(buf, 0, count);
        return true;
    }

    private static byte[] Nonce(ulong number)
    {
        byte[] nonce = new byte[12];
        for (int i = 11; i >= 4; i--) { nonce[i] = (byte)number; number >>= 8; }
        return nonce;
    }
}

internal sealed class LinkKeys
{
    public readonly byte[] Sending, Receiving;
    private readonly byte[] _session;
    private readonly bool _isHost;

    // Throws if the other side's key is unusable.
    public LinkKeys(byte[] ownPrivate, byte[] ownPublic, byte[] peerPublic, bool isHost)
    {
        byte[] secret = X25519.Multiply(ownPrivate, peerPublic);
        int any = 0;
        foreach (byte b in secret) any |= b;
        if (any == 0) throw new CryptographicException("unusable key");
        using (SHA256 sha = SHA256.Create())
            _session = sha.ComputeHash(Packets.Join(Encoding.UTF8.GetBytes("LanMac link 1"), isHost ? peerPublic : ownPublic, isHost ? ownPublic : peerPublic));
        byte[] toHost = Derive(secret, "viewer to host"), toViewer = Derive(secret, "host to viewer");
        Sending = isHost ? toViewer : toHost;
        Receiving = isHost ? toHost : toViewer;
        _isHost = isHost;
    }

    // HKDF-SHA256 for one block.
    private byte[] Derive(byte[] secret, string name)
    {
        return LinkCrypto.Hmac(LinkCrypto.Hmac(_session, secret), Packets.Join(Encoding.UTF8.GetBytes(name), new byte[] { 1 }));
    }

    // Slow on purpose. Takes a fraction of a second.
    public LinkProofs Proofs(string pin)
    {
        return new LinkProofs(LinkCrypto.Pbkdf2(Encoding.UTF8.GetBytes(pin ?? ""), _session, 600000), _isHost);
    }
}

internal sealed class LinkProofs
{
    private readonly byte[] _key;
    private readonly bool _isHost;
    public LinkProofs(byte[] key, bool isHost) { _key = key; _isHost = isHost; }

    private byte[] For(bool host) { return LinkCrypto.Hmac(_key, Encoding.UTF8.GetBytes(host ? "host" : "viewer")); }
    public byte[] Own { get { return For(_isHost); } }
    public bool Accepts(byte[] peer)
    {
        byte[] right = For(!_isHost);
        if (peer == null || peer.Length != right.Length) return false;
        int different = 0;
        for (int i = 0; i < right.Length; i++) different |= right[i] ^ peer[i];
        return different == 0;
    }
}

internal enum LinkAnswer
{
    Ready,
    Unsupported, // The other side hung up on the first packet.
    Refused,     // It answered with a reason.
    Failed
}

internal sealed class LinkOffer
{
    public LinkAnswer Answer = LinkAnswer.Failed;
    public PacketChannel Channel;
    public LinkKeys Keys;
    public string Reason = "";

    public static LinkOffer Send(Stream stream)
    {
        LinkOffer offer = new LinkOffer();
        byte[] own = X25519.NewPrivate(), ownPublic = X25519.Public(own);
        PacketChannel plain = new PacketChannel(new FirstByte(stream, offer));
        try
        {
            plain.Send(Packets.KeyReq, Packets.Join(new byte[] { 1 }, ownPublic));
            byte type; byte[] body;
            if (!plain.Read(Packets.MaxBytes, out type, out body)) return offer;
            if (type == Packets.HelloErr)
            {
                offer.Answer = LinkAnswer.Refused;
                offer.Reason = Encoding.UTF8.GetString(body, 0, Math.Min(400, body.Length));
            }
            else if (type == Packets.KeyOk && body.Length == 33 && body[0] == 1)
            {
                offer.Keys = new LinkKeys(own, ownPublic, Packets.Slice(body, 1, 32), false);
                offer.Channel = new PacketChannel(stream, offer.Keys);
                offer.Answer = LinkAnswer.Ready;
            }
        }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
        catch (CryptographicException) { }
        return offer;
    }

    // The host's half, after it has read a KeyReq. Null if that made no sense.
    public static LinkOffer Accept(Stream stream, byte[] request)
    {
        if (request == null || request.Length != 33 || request[0] != 1) return null;
        byte[] own = X25519.NewPrivate(), ownPublic = X25519.Public(own);
        LinkOffer offer = new LinkOffer();
        try { offer.Keys = new LinkKeys(own, ownPublic, Packets.Slice(request, 1, 32), true); }
        catch (CryptographicException) { return null; }
        new PacketChannel(stream).Send(Packets.KeyOk, Packets.Join(new byte[] { 1 }, ownPublic));
        offer.Channel = new PacketChannel(stream, offer.Keys);
        offer.Answer = LinkAnswer.Ready;
        return offer;
    }

    // Notices whether the other side hung up before it said anything at all.
    private sealed class FirstByte : Stream
    {
        private readonly Stream _inner;
        private readonly LinkOffer _offer;
        private bool _heard;
        public FirstByte(Stream inner, LinkOffer offer) { _inner = inner; _offer = offer; }
        public override int Read(byte[] buffer, int offset, int count)
        {
            try
            {
                int n = _inner.Read(buffer, offset, count);
                if (n <= 0 && !_heard) _offer.Answer = LinkAnswer.Unsupported;
                if (n > 0) _heard = true;
                return n;
            }
            catch (IOException e)
            {
                SocketException reason = e.InnerException as SocketException;
                if (!_heard && reason != null && reason.SocketErrorCode == SocketError.ConnectionReset) _offer.Answer = LinkAnswer.Unsupported;
                throw;
            }
        }
        public override void Write(byte[] buffer, int offset, int count) { _inner.Write(buffer, offset, count); }
        public override void Flush() { _inner.Flush(); }
        public override bool CanRead { get { return true; } }
        public override bool CanWrite { get { return true; } }
        public override bool CanSeek { get { return false; } }
        public override long Length { get { throw new NotSupportedException(); } }
        public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
        public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
        public override void SetLength(long value) { throw new NotSupportedException(); }
    }
}

// Remembers how each device connected. One that has ever used encryption is never
// contacted without it again, or anyone on the network could switch it off.
internal static class LinkMemory
{
    private const string Root = @"Software\LanMac\Links";
    private static readonly object Lock = new object();

    private static string[] Names(string key, string name)
    {
        string address = (key ?? "").Trim().ToLowerInvariant(), known = (name ?? "").Trim().ToLowerInvariant();
        if (address.EndsWith(":38900")) address = address.Substring(0, address.Length - 6); // the usual port
        List<string> all = new List<string>();
        if (address.Length > 0) all.Add("ip:" + address);
        if (known.Length > 0) all.Add("name:" + known);
        return all.ToArray();
    }
    private static bool Has(string list, string entry)
    {
        using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Root + "\\" + list)) return k != null && k.GetValue(entry) != null;
    }
    private static void Set(string list, string entry, bool on)
    {
        using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Root + "\\" + list))
        {
            if (on) k.SetValue(entry, 1, RegistryValueKind.DWord); else k.DeleteValue(entry, false);
        }
    }

    // Either one is enough to insist on encryption. Consent to go without it only counts
    // for the same name at the same address. If the notes cannot be read, the user is asked.
    public static bool MustEncrypt(string key, string name)
    {
        try { lock (Lock) { foreach (string n in Names(key, name)) if (Has("Encrypted", n)) return true; } return false; }
        catch { return true; }
    }
    public static bool MayUsePlain(string key, string name)
    {
        try { return !MustEncrypt(key, name) && Has("Plain", string.Join("|", Names(key, name))); }
        catch { return false; }
    }
    public static void UsedEncryption(string key, string name) { try { lock (Lock) foreach (string n in Names(key, name)) Set("Encrypted", n, true); } catch { } }
    public static void AllowPlain(string key, string name) { try { lock (Lock) Set("Plain", string.Join("|", Names(key, name)), true); } catch { } }
    // Only when the user says that this is another computer now.
    public static void Forget(string key, string name) { try { lock (Lock) foreach (string n in Names(key, name)) Set("Encrypted", n, false); } catch { } }
}

// What Windows brings along. Tests on other systems replace these two.
internal static class LinkCrypto
{
    public static Func<byte[], ISealer> NewSealer = key => new WindowsSealer(key);
    public static Func<byte[], byte[], int, byte[]> Pbkdf2 = WindowsPbkdf2; // SHA-256, 32 bytes

    public static byte[] Hmac(byte[] key, byte[] text) { using (HMACSHA256 h = new HMACSHA256(key)) return h.ComputeHash(text); }

    private static void Check(int status) { if (status != 0) throw new CryptographicException("bcrypt 0x" + status.ToString("X8")); }

    private static byte[] WindowsPbkdf2(byte[] password, byte[] salt, int rounds)
    {
        IntPtr hmac;
        Check(BCryptOpenAlgorithmProvider(out hmac, "SHA256", null, 8)); // for HMAC
        try
        {
            byte[] key = new byte[32];
            Check(BCryptDeriveKeyPBKDF2(hmac, password, password.Length, salt, salt.Length, (ulong)rounds, key, key.Length, 0));
            return key;
        }
        finally { BCryptCloseAlgorithmProvider(hmac, 0); }
    }

    private sealed class WindowsSealer : ISealer
    {
        private readonly IntPtr _aes, _key;

        public WindowsSealer(byte[] key)
        {
            Check(BCryptOpenAlgorithmProvider(out _aes, "AES", null, 0));
            byte[] gcm = Encoding.Unicode.GetBytes("ChainingModeGCM\0");
            Check(BCryptSetProperty(_aes, "ChainingMode", gcm, gcm.Length, 0));
            Check(BCryptGenerateSymmetricKey(_aes, out _key, IntPtr.Zero, 0, key, key.Length, 0));
        }
        ~WindowsSealer()
        {
            if (_key != IntPtr.Zero) BCryptDestroyKey(_key);
            if (_aes != IntPtr.Zero) BCryptCloseAlgorithmProvider(_aes, 0);
        }

        public void Seal(byte[] nonce, byte[] buf, int offset, int count) { Check(Run(true, nonce, buf, offset, count)); }
        public bool Open(byte[] nonce, byte[] buf, int offset, int count) { return Run(false, nonce, buf, offset, count) == 0; }

        private int Run(bool seal, byte[] nonce, byte[] buf, int offset, int count)
        {
            GCHandle n = GCHandle.Alloc(nonce, GCHandleType.Pinned), b = GCHandle.Alloc(buf, GCHandleType.Pinned);
            try
            {
                IntPtr text = IntPtr.Add(b.AddrOfPinnedObject(), offset);
                CipherInfo info = new CipherInfo();
                info.Size = Marshal.SizeOf(typeof(CipherInfo));
                info.Version = 1;
                info.Nonce = n.AddrOfPinnedObject(); info.NonceSize = nonce.Length;
                info.Tag = IntPtr.Add(text, count); info.TagSize = 16;
                int done;
                int status = seal ? BCryptEncrypt(_key, text, count, ref info, IntPtr.Zero, 0, text, count, out done, 0)
                                  : BCryptDecrypt(_key, text, count, ref info, IntPtr.Zero, 0, text, count, out done, 0);
                return status == 0 && done != count ? -1 : status;
            }
            finally { n.Free(); b.Free(); GC.KeepAlive(this); }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CipherInfo // BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
    {
        public int Size, Version;
        public IntPtr Nonce; public int NonceSize;
        public IntPtr AuthData; public int AuthDataSize;
        public IntPtr Tag; public int TagSize;
        public IntPtr MacContext; public int MacContextSize;
        public int AADSize; public long DataSize; public int Flags;
    }
    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)] private static extern int BCryptOpenAlgorithmProvider(out IntPtr alg, string id, string provider, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptCloseAlgorithmProvider(IntPtr alg, int flags);
    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)] private static extern int BCryptSetProperty(IntPtr obj, string name, byte[] value, int size, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptGenerateSymmetricKey(IntPtr alg, out IntPtr key, IntPtr obj, int objSize, byte[] secret, int secretSize, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptDestroyKey(IntPtr key);
    [DllImport("bcrypt.dll")] private static extern int BCryptEncrypt(IntPtr key, IntPtr input, int inputSize, ref CipherInfo info, IntPtr iv, int ivSize, IntPtr output, int outputSize, out int done, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptDecrypt(IntPtr key, IntPtr input, int inputSize, ref CipherInfo info, IntPtr iv, int ivSize, IntPtr output, int outputSize, out int done, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptDeriveKeyPBKDF2(IntPtr prf, byte[] password, int passwordSize, byte[] salt, int saltSize, ulong rounds, byte[] key, int keySize, int flags);
}

// Curve25519 key agreement (RFC 7748), after TweetNaCl. The .NET Framework has none.
// No branch or index depends on a secret.
internal static class X25519
{
    private static readonly byte[] Base = { 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };

    public static byte[] NewPrivate()
    {
        byte[] key = new byte[32];
        using (RandomNumberGenerator random = RandomNumberGenerator.Create()) random.GetBytes(key);
        return key;
    }
    public static byte[] Public(byte[] own) { return Multiply(own, Base); }

    public static byte[] Multiply(byte[] scalar, byte[] point)
    {
        byte[] z = (byte[])scalar.Clone();
        z[31] = (byte)((z[31] & 127) | 64);
        z[0] &= 248;
        long[] x = Unpack(point), a = new long[16], b = (long[])x.Clone(), c = new long[16], d = new long[16], e = new long[16], f = new long[16];
        long[] k121665 = new long[16];
        k121665[0] = 0xDB41; k121665[1] = 1;
        a[0] = d[0] = 1;
        for (int i = 254; i >= 0; i--)
        {
            int r = (z[i >> 3] >> (i & 7)) & 1;
            Swap(a, b, r); Swap(c, d, r);
            Add(e, a, c); Sub(a, a, c);
            Add(c, b, d); Sub(b, b, d);
            Mul(d, e, e); Mul(f, a, a);
            Mul(a, c, a); Mul(c, b, e);
            Add(e, a, c); Sub(a, a, c);
            Mul(b, a, a);
            Sub(c, d, f);
            Mul(a, c, k121665); Add(a, a, d);
            Mul(c, c, a); Mul(a, d, f);
            Mul(d, b, x); Mul(b, e, e);
            Swap(a, b, r); Swap(c, d, r);
        }
        // a / c
        long[] inverse = (long[])c.Clone();
        for (int i = 253; i >= 0; i--) { Mul(inverse, inverse, inverse); if (i != 2 && i != 4) Mul(inverse, inverse, c); }
        Mul(a, a, inverse);
        return Pack(a);
    }

    private static void Add(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] + b[i]; }
    private static void Sub(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] - b[i]; }
    private static void Mul(long[] o, long[] a, long[] b)
    {
        long[] t = new long[31];
        for (int i = 0; i < 16; i++) for (int j = 0; j < 16; j++) t[i + j] += a[i] * b[j];
        for (int i = 0; i < 15; i++) t[i] += 38 * t[i + 16];
        Buffer.BlockCopy(t, 0, o, 0, 16 * 8);
        Carry(o); Carry(o);
    }
    private static void Carry(long[] o)
    {
        for (int i = 0; i < 16; i++)
        {
            o[i] += 1L << 16;
            long c = o[i] >> 16;
            if (i < 15) o[i + 1] += c - 1; else o[0] += 38 * (c - 1);
            o[i] -= c << 16;
        }
    }
    private static void Swap(long[] p, long[] q, int on)
    {
        long mask = -(long)on;
        for (int i = 0; i < 16; i++) { long t = mask & (p[i] ^ q[i]); p[i] ^= t; q[i] ^= t; }
    }
    private static long[] Unpack(byte[] n)
    {
        long[] o = new long[16];
        for (int i = 0; i < 16; i++) o[i] = n[2 * i] + ((long)n[2 * i + 1] << 8);
        o[15] &= 0x7fff;
        return o;
    }
    private static byte[] Pack(long[] n)
    {
        long[] t = (long[])n.Clone(), m = new long[16];
        Carry(t); Carry(t); Carry(t);
        for (int j = 0; j < 2; j++)
        {
            m[0] = t[0] - 0xffed;
            for (int i = 1; i < 15; i++) { m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1); m[i - 1] &= 0xffff; }
            m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
            int below = (int)((m[15] >> 16) & 1);
            m[14] &= 0xffff;
            Swap(t, m, 1 - below);
        }
        byte[] o = new byte[32];
        for (int i = 0; i < 16; i++) { o[2 * i] = (byte)t[i]; o[2 * i + 1] = (byte)(t[i] >> 8); }
        return o;
    }
}
