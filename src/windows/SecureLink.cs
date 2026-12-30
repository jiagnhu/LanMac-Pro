using System;
using System.Collections.Generic;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32;

// SecureLink.cs - v5.1.0 Wire-Compatible End-to-End Encryption, Mutual PIN Proof & Reconnect Policy
// Exact wire compatibility with src/macos/SecureLink.swift & src/macos/Reconnect.swift:
//   - Key agreement: X25519 (RFC 7748 pure C# constant-time Montgomery ladder)
//   - Session transcript: SHA256("LanMac link 1" || viewerPub || hostPub)
//   - Traffic keys: HKDF-SHA256(ikm=shared, salt=session, info="viewer to host" / "host to viewer") -> 32B AES-256
//   - PIN proof key: PBKDF2-HMAC-SHA256(pin, salt=session, 600_000 iterations) -> 32B via Windows CNG bcrypt.dll
//   - Proofs: HMAC-SHA256(proofKey, "viewer") / HMAC-SHA256(proofKey, "host")
//   - Framing: PKT_SEALED (0x50) carrying AES-256-GCM(nonce=0x00000000||BE64(seq), plaintext=[type||payload]) || tag16
internal static class LanProto
{
    public const string AppVersion = "5.2.10";

    public const byte PKT_HELLO_REQ      = 0x01;
    public const byte PKT_HELLO_OK       = 0x02;
    public const byte PKT_HELLO_ERR      = 0x03;
    public const byte PKT_KEY_REQ        = 0x04;
    public const byte PKT_KEY_OK         = 0x05;
    public const byte PKT_HOST_PROOF     = 0x06;
    public const byte PKT_H264_AU        = 0x10;
    public const byte PKT_FRAME_ACK      = 0x11;
    public const byte PKT_STREAM_INFO    = 0x12;
    public const byte PKT_CONTROL_STATUS = 0x13;
    public const byte PKT_VIDEO_METRICS  = 0x14;
    public const byte PKT_PRIVACY_STATE  = 0x15;
    public const byte PKT_MOUSE_MOVE     = 0x20;
    public const byte PKT_MOUSE_BTN      = 0x21;
    public const byte PKT_MOUSE_WHEEL    = 0x22;
    public const byte PKT_KEY_EVENT      = 0x23;
    public const byte PKT_REQ_KEYFRAME   = 0x24;
    public const byte PKT_SET_CONFIG     = 0x25;
    public const byte PKT_CLIP_TEXT      = 0x30;
    public const byte PKT_FILE           = 0x32;
    public const byte PKT_AUDIO          = 0x33;
    public const byte PKT_DROP           = 0x34;
    public const byte PKT_GESTURE        = 0x26; // see TrackpadGestures.swift
    public const byte PKT_CONTROL_CHAIN  = 0x27; // from the viewer, see ControlChain
    public const byte PKT_PING           = 0x40;
    public const byte PKT_PONG           = 0x41;
    public const byte PKT_BYE            = 0x42;
    public const byte PKT_SEALED         = 0x50;

    public const int MaxPacketBytes = 8 * 1024 * 1024;
    public const string HostTakenReason = "另一台电脑正在控制它";
    public const string LoopReason = "对方正在直接或间接控制本机，为防互控死循环已拦截";
    public const string OldHostBusyReason = "对方正在控制其他电脑。它的版本较旧，更新到 5.2.2 后就能同时被控制"; // They say it in other words.

    [DllImport("kernel32.dll")]
    private static extern ulong GetTickCount64();

    // Monotonic clock in seconds that also advances across Windows sleep (matches macOS CLOCK_MONOTONIC_RAW).
    public static double SteadyTime()
    {
        return GetTickCount64() / 1000.0;
    }

    public static byte[] BuildPacket(byte type, byte[] payload)
    {
        int len = payload == null ? 0 : payload.Length;
        byte[] buf = new byte[5 + len];
        buf[0] = type;
        buf[1] = (byte)((len >> 24) & 0xFF);
        buf[2] = (byte)((len >> 16) & 0xFF);
        buf[3] = (byte)((len >> 8) & 0xFF);
        buf[4] = (byte)(len & 0xFF);
        if (len > 0) Buffer.BlockCopy(payload, 0, buf, 5, len);
        return buf;
    }

    public static bool SendAll(Socket sock, byte[] data, int offset, int count)
    {
        if (sock == null || data == null) return false;
        int sent = 0;
        while (sent < count)
        {
            try
            {
                int n = sock.Send(data, offset + sent, count - sent, SocketFlags.None);
                if (n <= 0) return false;
                sent += n;
            }
            catch { return false; }
        }
        return true;
    }

    public static bool SendAll(Socket sock, byte[] data)
    {
        return data != null && SendAll(sock, data, 0, data.Length);
    }

    public static bool RecvExact(Socket sock, byte[] buf, int offset, int count, double deadline = double.PositiveInfinity)
    {
        if (sock == null || buf == null) return false;
        int got = 0;
        while (got < count)
        {
            try
            {
                if (!double.IsInfinity(deadline))
                {
                    double leftSec = deadline - SteadyTime();
                    if (leftSec <= 0) return false;
                    int waitUs = (int)Math.Min(leftSec * 1000000.0, 60000000.0);
                    if (waitUs < 1000) waitUs = 1000;
                    if (!sock.Poll(waitUs, SelectMode.SelectRead)) continue;
                }
                int n = sock.Receive(buf, offset + got, count - got, SocketFlags.None);
                if (n <= 0) return false;
                got += n;
            }
            catch { return false; }
        }
        return true;
    }

    public static bool ReadPacket(Socket sock, out byte type, out byte[] payload, int limit = MaxPacketBytes, double deadline = double.PositiveInfinity)
    {
        type = 0; payload = null;
        byte[] hdr = new byte[5];
        if (!RecvExact(sock, hdr, 0, 5, deadline)) return false;
        type = hdr[0];
        int len = (hdr[1] << 24) | (hdr[2] << 16) | (hdr[3] << 8) | hdr[4];
        if (len < 0 || len > limit) return false;
        payload = len == 0 ? new byte[0] : new byte[len];
        if (len > 0 && !RecvExact(sock, payload, 0, len, deadline)) return false;
        return true;
    }

    public static bool ConstantTimeEquals(byte[] a, byte[] b)
    {
        if (a == null || b == null || a.Length != b.Length) return false;
        int diff = 0;
        for (int i = 0; i < a.Length; i++) diff |= (a[i] ^ b[i]);
        return diff == 0;
    }

    public static string OneLine(string text, int maxLen = 120)
    {
        if (string.IsNullOrEmpty(text)) return "";
        StringBuilder sb = new StringBuilder(Math.Min(text.Length, maxLen));
        bool lastSpace = false;
        for (int i = 0; i < text.Length && sb.Length < maxLen; i++)
        {
            char c = text[i];
            if (char.IsControl(c) || c == '\r' || c == '\n' || c == '\t')
            {
                if (!lastSpace && sb.Length > 0) { sb.Append(' '); lastSpace = true; }
            }
            else { sb.Append(c); lastSpace = false; }
        }
        return sb.ToString().Trim();
    }
}

// RFC 7748 X25519 scalar multiplication (pure C#, zero external dependencies, constant-time Montgomery ladder)
internal static class X25519
{
    private static readonly byte[] BasePoint = new byte[32]
    {
        9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    };

    private static readonly long[] C121665 = new long[16]
    {
        0xDB41, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    };

    public static void GenerateKeyPair(out byte[] privateKey, out byte[] publicKey)
    {
        privateKey = new byte[32];
        using (var rng = new RNGCryptoServiceProvider()) rng.GetBytes(privateKey);
        privateKey[0] &= 248;
        privateKey[31] = (byte)((privateKey[31] & 127) | 64);
        publicKey = ScalarMultBase(privateKey);
    }

    public static byte[] ScalarMultBase(byte[] privateKey)
    {
        return ScalarMult(privateKey, BasePoint);
    }

    public static byte[] ScalarMult(byte[] scalar, byte[] uCoord)
    {
        if (scalar == null || scalar.Length != 32 || uCoord == null || uCoord.Length != 32)
            throw new ArgumentException("X25519 requires 32-byte inputs.");

        byte[] z = new byte[32];
        Buffer.BlockCopy(scalar, 0, z, 0, 32);
        z[0] &= 248;
        z[31] = (byte)((z[31] & 127) | 64);

        long[] x = new long[16];
        Unpack25519(x, uCoord);

        long[] a = new long[16], b = new long[16], c = new long[16], d = new long[16], e = new long[16], f = new long[16];
        a[0] = 1;
        d[0] = 1;
        Array.Copy(x, b, 16);

        for (int i = 254; i >= 0; i--)
        {
            int r = (z[i >> 3] >> (i & 7)) & 1;
            Sel25519(a, b, r);
            Sel25519(c, d, r);
            Add(e, a, c);
            Sub(a, a, c);
            Add(c, b, d);
            Sub(b, b, d);
            Square(d, e);
            Square(f, a);
            Mul(a, c, a);
            Mul(c, b, e);
            Add(e, a, c);
            Sub(a, a, c);
            Square(b, a);
            Sub(c, d, f);
            Mul(a, c, C121665);
            Add(a, a, d);
            Mul(c, c, a);
            Mul(a, d, f);
            Mul(d, b, x);
            Square(b, e);
            Sel25519(a, b, r);
            Sel25519(c, d, r);
        }

        Inv25519(c, c);
        Mul(a, a, c);
        byte[] result = new byte[32];
        Pack25519(result, a);
        return result;
    }

    public static bool IsAllZero(byte[] bytes)
    {
        if (bytes == null) return true;
        int acc = 0;
        for (int i = 0; i < bytes.Length; i++) acc |= bytes[i];
        return acc == 0;
    }

    private static void Unpack25519(long[] o, byte[] n)
    {
        for (int i = 0; i < 16; i++)
            o[i] = n[2 * i] + ((long)n[2 * i + 1] << 8);
        o[15] &= 0x7FFF;
    }

    private static void Car25519(long[] o)
    {
        for (int i = 0; i < 16; i++)
        {
            o[i] += 1L << 16;
            long c = o[i] >> 16;
            if (i < 15) o[i + 1] += c - 1;
            else o[0] += 38 * (c - 1);
            o[i] -= c << 16;
        }
    }

    private static void Sel25519(long[] p, long[] q, int b)
    {
        long c = ~(b - 1L);
        for (int i = 0; i < 16; i++)
        {
            long t = c & (p[i] ^ q[i]);
            p[i] ^= t;
            q[i] ^= t;
        }
    }

    private static void Pack25519(byte[] o, long[] n)
    {
        long[] t = new long[16], m = new long[16];
        Array.Copy(n, t, 16);
        Car25519(t);
        Car25519(t);
        Car25519(t);
        for (int j = 0; j < 2; j++)
        {
            m[0] = t[0] - 0xFFED;
            for (int i = 1; i < 15; i++)
            {
                m[i] = t[i] - 0xFFFF - ((m[i - 1] >> 16) & 1);
                m[i - 1] &= 0xFFFF;
            }
            m[15] = t[15] - 0x7FFF - ((m[14] >> 16) & 1);
            int b = (int)((m[15] >> 16) & 1);
            m[14] &= 0xFFFF;
            Sel25519(t, m, 1 - b);
        }
        for (int i = 0; i < 16; i++)
        {
            o[2 * i] = (byte)(t[i] & 0xFF);
            o[2 * i + 1] = (byte)(t[i] >> 8);
        }
    }

    private static void Add(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] + b[i]; }
    private static void Sub(long[] o, long[] a, long[] b) { for (int i = 0; i < 16; i++) o[i] = a[i] - b[i]; }

    private static void Mul(long[] o, long[] a, long[] b)
    {
        long[] t = new long[31];
        for (int i = 0; i < 16; i++)
            for (int j = 0; j < 16; j++)
                t[i + j] += a[i] * b[j];
        for (int i = 0; i < 15; i++) t[i] += 38 * t[i + 16];
        for (int i = 0; i < 16; i++) o[i] = t[i];
        Car25519(o);
        Car25519(o);
    }

    private static void Square(long[] o, long[] a) { Mul(o, a, a); }

    private static void Inv25519(long[] o, long[] i)
    {
        long[] c = new long[16];
        Array.Copy(i, c, 16);
        for (int a = 253; a >= 0; a--)
        {
            Square(c, c);
            if (a != 2 && a != 4) Mul(c, c, i);
        }
        Array.Copy(c, o, 16);
    }
}

// Windows CNG (bcrypt.dll) AES-256-GCM and PBKDF2-HMAC-SHA256 primitives
internal static class CngCrypto
{
    private const uint BCRYPT_ALG_HANDLE_HMAC_FLAG = 0x00000008;

    [StructLayout(LayoutKind.Sequential)]
    private struct BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
    {
        public int cbSize;
        public int dwInfoVersion;
        public IntPtr pbNonce;
        public int cbNonce;
        public IntPtr pbAuthData;
        public int cbAuthData;
        public IntPtr pbTag;
        public int cbTag;
        public IntPtr pbMacContext;
        public int cbMacContext;
        public int cbAAD;
        public ulong cbData;
        public int dwFlags;
    }

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
    private static extern int BCryptOpenAlgorithmProvider(out IntPtr phAlgorithm, string pszAlgId, string pszImplementation, uint dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptCloseAlgorithmProvider(IntPtr hAlgorithm, uint dwFlags);

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
    private static extern int BCryptSetProperty(IntPtr hObject, string pszProperty, byte[] pbInput, int cbInput, uint dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptGenerateSymmetricKey(IntPtr hAlgorithm, out IntPtr phKey, IntPtr pbKeyObject, int cbKeyObject, byte[] pbSecret, int cbSecret, uint dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptDestroyKey(IntPtr hKey);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptEncrypt(IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo, byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptDecrypt(IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo, byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptDeriveKeyPBKDF2(IntPtr hPrf, byte[] pbPassword, int cbPassword, byte[] pbSalt, int cbSalt, ulong cIterations, byte[] pbDerivedKey, int cbDerivedKey, uint dwFlags);

    public static byte[] Pbkdf2Sha256(byte[] password, byte[] salt, ulong iterations, int outputBytes)
    {
        IntPtr hAlg = IntPtr.Zero;
        int st = BCryptOpenAlgorithmProvider(out hAlg, "SHA256", null, BCRYPT_ALG_HANDLE_HMAC_FLAG);
        if (st != 0) throw new CryptographicException("BCryptOpenAlgorithmProvider(SHA256 HMAC) failed: 0x" + st.ToString("X8"));
        try
        {
            byte[] derived = new byte[outputBytes];
            byte[] pwd = (password == null || password.Length == 0) ? null : password;
            int pwdLen = pwd == null ? 0 : pwd.Length;
            byte[] slt = (salt == null || salt.Length == 0) ? null : salt;
            int sltLen = slt == null ? 0 : slt.Length;
            st = BCryptDeriveKeyPBKDF2(hAlg, pwd, pwdLen, slt, sltLen, iterations, derived, outputBytes, 0);
            if (st != 0) throw new CryptographicException("BCryptDeriveKeyPBKDF2 failed: 0x" + st.ToString("X8"));
            return derived;
        }
        finally { BCryptCloseAlgorithmProvider(hAlg, 0); }
    }

    public static byte[] HkdfSha256(byte[] ikm, byte[] salt, byte[] info, int outputBytes)
    {
        byte[] prk;
        using (var extract = new HMACSHA256(salt ?? new byte[32]))
            prk = extract.ComputeHash(ikm);

        byte[] okm = new byte[outputBytes];
        byte[] prev = new byte[0];
        int written = 0;
        byte counter = 1;
        using (var expand = new HMACSHA256(prk))
        {
            while (written < outputBytes)
            {
                int infoLen = info == null ? 0 : info.Length;
                byte[] blockIn = new byte[prev.Length + infoLen + 1];
                if (prev.Length > 0) Buffer.BlockCopy(prev, 0, blockIn, 0, prev.Length);
                if (infoLen > 0) Buffer.BlockCopy(info, 0, blockIn, prev.Length, infoLen);
                blockIn[blockIn.Length - 1] = counter++;
                prev = expand.ComputeHash(blockIn);
                int take = Math.Min(prev.Length, outputBytes - written);
                Buffer.BlockCopy(prev, 0, okm, written, take);
                written += take;
            }
        }
        Array.Clear(prk, 0, prk.Length);
        return okm;
    }

    public sealed class AesGcmKey : IDisposable
    {
        private IntPtr _hAlg = IntPtr.Zero;
        private IntPtr _hKey = IntPtr.Zero;
        private bool _disposed = false;

        public AesGcmKey(byte[] key32)
        {
            if (key32 == null || key32.Length != 32) throw new ArgumentException("AES-256 key must be 32 bytes.");
            int st = BCryptOpenAlgorithmProvider(out _hAlg, "AES", null, 0);
            if (st != 0) throw new CryptographicException("BCryptOpenAlgorithmProvider(AES) failed: 0x" + st.ToString("X8"));
            byte[] gcmMode = Encoding.Unicode.GetBytes("ChainingModeGCM\0");
            st = BCryptSetProperty(_hAlg, "ChainingMode", gcmMode, gcmMode.Length, 0);
            if (st != 0) { Dispose(); throw new CryptographicException("BCryptSetProperty(GCM) failed: 0x" + st.ToString("X8")); }
            st = BCryptGenerateSymmetricKey(_hAlg, out _hKey, IntPtr.Zero, 0, key32, key32.Length, 0);
            if (st != 0) { Dispose(); throw new CryptographicException("BCryptGenerateSymmetricKey failed: 0x" + st.ToString("X8")); }
        }

        public bool Seal(byte[] nonce12, byte[] plaintext, out byte[] ciphertextAndTag)
        {
            ciphertextAndTag = null;
            if (_disposed || _hKey == IntPtr.Zero || nonce12 == null || nonce12.Length != 12 || plaintext == null) return false;
            byte[] ct = new byte[plaintext.Length];
            byte[] tag = new byte[16];
            GCHandle hNonce = GCHandle.Alloc(nonce12, GCHandleType.Pinned);
            GCHandle hTag = GCHandle.Alloc(tag, GCHandleType.Pinned);
            try
            {
                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
                {
                    cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO)),
                    dwInfoVersion = 1,
                    pbNonce = hNonce.AddrOfPinnedObject(),
                    cbNonce = 12,
                    pbTag = hTag.AddrOfPinnedObject(),
                    cbTag = 16
                };
                int outLen;
                int st = BCryptEncrypt(_hKey, plaintext, plaintext.Length, ref info, null, 0, ct, ct.Length, out outLen, 0);
                if (st != 0 || outLen != plaintext.Length) return false;
                ciphertextAndTag = new byte[ct.Length + 16];
                Buffer.BlockCopy(ct, 0, ciphertextAndTag, 0, ct.Length);
                Buffer.BlockCopy(tag, 0, ciphertextAndTag, ct.Length, 16);
                return true;
            }
            finally { hNonce.Free(); hTag.Free(); }
        }

        public bool Open(byte[] nonce12, byte[] ciphertextAndTag, out byte[] plaintext)
        {
            plaintext = null;
            if (_disposed || _hKey == IntPtr.Zero || nonce12 == null || nonce12.Length != 12 || ciphertextAndTag == null || ciphertextAndTag.Length < 16) return false;
            int ctLen = ciphertextAndTag.Length - 16;
            byte[] ct = new byte[ctLen];
            byte[] tag = new byte[16];
            if (ctLen > 0) Buffer.BlockCopy(ciphertextAndTag, 0, ct, 0, ctLen);
            Buffer.BlockCopy(ciphertextAndTag, ctLen, tag, 0, 16);
            byte[] pt = new byte[ctLen];
            GCHandle hNonce = GCHandle.Alloc(nonce12, GCHandleType.Pinned);
            GCHandle hTag = GCHandle.Alloc(tag, GCHandleType.Pinned);
            try
            {
                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
                {
                    cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO)),
                    dwInfoVersion = 1,
                    pbNonce = hNonce.AddrOfPinnedObject(),
                    cbNonce = 12,
                    pbTag = hTag.AddrOfPinnedObject(),
                    cbTag = 16
                };
                int outLen;
                int st = BCryptDecrypt(_hKey, ct, ctLen, ref info, null, 0, pt, pt.Length, out outLen, 0);
                if (st != 0 || outLen != ctLen) return false;
                plaintext = pt;
                return true;
            }
            finally { hNonce.Free(); hTag.Free(); }
        }

        public void Dispose()
        {
            _disposed = true;
            if (_hKey != IntPtr.Zero) { BCryptDestroyKey(_hKey); _hKey = IntPtr.Zero; }
            if (_hAlg != IntPtr.Zero) { BCryptCloseAlgorithmProvider(_hAlg, 0); _hAlg = IntPtr.Zero; }
        }
    }
}

internal sealed class LinkProofs
{
    private readonly byte[] _key;
    private readonly bool _isHost;

    public LinkProofs(byte[] key32, bool isHost)
    {
        _key = key32;
        _isHost = isHost;
    }

    private static byte[] Label(bool host) { return Encoding.UTF8.GetBytes(host ? "host" : "viewer"); }

    public byte[] Own
    {
        get
        {
            using (var hmac = new HMACSHA256(_key))
                return hmac.ComputeHash(Label(_isHost));
        }
    }

    public bool Accepts(byte[] peerProof)
    {
        if (peerProof == null || peerProof.Length != 32) return false;
        byte[] expected;
        using (var hmac = new HMACSHA256(_key))
            expected = hmac.ComputeHash(Label(!_isHost));
        return LanProto.ConstantTimeEquals(peerProof, expected);
    }
}

internal sealed class LinkKeys : IDisposable
{
    public readonly CngCrypto.AesGcmKey Sending;
    public readonly CngCrypto.AesGcmKey Receiving;
    private readonly byte[] _session;
    private readonly bool _isHost;

    private LinkKeys(CngCrypto.AesGcmKey sending, CngCrypto.AesGcmKey receiving, byte[] session, bool isHost)
    {
        Sending = sending;
        Receiving = receiving;
        _session = session;
        _isHost = isHost;
    }

    public static LinkKeys Derive(byte[] ownPrivate, byte[] ownPublic, byte[] peerPublic, bool isHost)
    {
        if (ownPrivate == null || ownPrivate.Length != 32 || ownPublic == null || ownPublic.Length != 32 || peerPublic == null || peerPublic.Length != 32)
            return null;
        byte[] shared = X25519.ScalarMult(ownPrivate, peerPublic);
        if (X25519.IsAllZero(shared)) return null;

        byte[] prefix = Encoding.UTF8.GetBytes("LanMac link 1");
        byte[] transcript = new byte[prefix.Length + 64];
        Buffer.BlockCopy(prefix, 0, transcript, 0, prefix.Length);
        if (isHost)
        {
            Buffer.BlockCopy(peerPublic, 0, transcript, prefix.Length, 32);
            Buffer.BlockCopy(ownPublic, 0, transcript, prefix.Length + 32, 32);
        }
        else
        {
            Buffer.BlockCopy(ownPublic, 0, transcript, prefix.Length, 32);
            Buffer.BlockCopy(peerPublic, 0, transcript, prefix.Length + 32, 32);
        }

        byte[] session;
        using (var sha = SHA256.Create()) session = sha.ComputeHash(transcript);

        byte[] toHost = CngCrypto.HkdfSha256(shared, session, Encoding.UTF8.GetBytes("viewer to host"), 32);
        byte[] toViewer = CngCrypto.HkdfSha256(shared, session, Encoding.UTF8.GetBytes("host to viewer"), 32);
        Array.Clear(shared, 0, shared.Length);

        var sendKey = new CngCrypto.AesGcmKey(isHost ? toViewer : toHost);
        var recvKey = new CngCrypto.AesGcmKey(isHost ? toHost : toViewer);
        Array.Clear(toHost, 0, toHost.Length);
        Array.Clear(toViewer, 0, toViewer.Length);
        return new LinkKeys(sendKey, recvKey, session, isHost);
    }

    // Intentionally 600,000 PBKDF2-HMAC-SHA256 rounds (exact parity with macOS v5.0 SecureLink.swift).
    public LinkProofs Proofs(string pin)
    {
        byte[] pwd = Encoding.UTF8.GetBytes(pin ?? "");
        byte[] derived = CngCrypto.Pbkdf2Sha256(pwd, _session, 600000UL, 32);
        return new LinkProofs(derived, _isHost);
    }

    public void Dispose()
    {
        Sending.Dispose();
        Receiving.Dispose();
    }
}

internal sealed class PacketChannel : IDisposable
{
    public readonly Socket Socket;
    private readonly LinkKeys _keys;
    private readonly object _sendLock = new object();
    private ulong _sent = 0;
    private ulong _received = 0;

    public bool IsEncrypted { get { return _keys != null; } }

    public PacketChannel(Socket socket, LinkKeys keys = null)
    {
        Socket = socket;
        _keys = keys;
    }

    public bool Send(byte type, byte[] payload = null)
    {
        int pLen = payload == null ? 0 : payload.Length;
        lock (_sendLock)
        {
            if (_keys == null)
            {
                return LanProto.SendAll(Socket, LanProto.BuildPacket(type, payload));
            }
            byte[] plain = new byte[1 + pLen];
            plain[0] = type;
            if (pLen > 0) Buffer.BlockCopy(payload, 0, plain, 1, pLen);
            byte[] sealedBody;
            if (!_keys.Sending.Seal(MakeNonce(_sent), plain, out sealedBody)) return false;
            _sent++;
            return LanProto.SendAll(Socket, LanProto.BuildPacket(LanProto.PKT_SEALED, sealedBody));
        }
    }

    public bool Read(out byte type, out byte[] payload, int limit = LanProto.MaxPacketBytes, double deadline = double.PositiveInfinity)
    {
        type = 0; payload = null;
        byte wireType;
        byte[] wireBody;
        if (!LanProto.ReadPacket(Socket, out wireType, out wireBody, limit, deadline)) return false;
        if (_keys == null)
        {
            type = wireType;
            payload = wireBody;
            return true;
        }
        if (wireType != LanProto.PKT_SEALED || wireBody == null || wireBody.Length <= 16) return false;
        byte[] plain;
        if (!_keys.Receiving.Open(MakeNonce(_received), wireBody, out plain) || plain == null || plain.Length < 1) return false;
        _received++;
        type = plain[0];
        int bodyLen = plain.Length - 1;
        payload = bodyLen == 0 ? new byte[0] : new byte[bodyLen];
        if (bodyLen > 0) Buffer.BlockCopy(plain, 1, payload, 0, bodyLen);
        return true;
    }

    private static byte[] MakeNonce(ulong counter)
    {
        byte[] n = new byte[12];
        n[4]  = (byte)((counter >> 56) & 0xFF);
        n[5]  = (byte)((counter >> 48) & 0xFF);
        n[6]  = (byte)((counter >> 40) & 0xFF);
        n[7]  = (byte)((counter >> 32) & 0xFF);
        n[8]  = (byte)((counter >> 24) & 0xFF);
        n[9]  = (byte)((counter >> 16) & 0xFF);
        n[10] = (byte)((counter >> 8) & 0xFF);
        n[11] = (byte)(counter & 0xFF);
        return n;
    }

    public void Dispose()
    {
        if (_keys != null) _keys.Dispose();
    }
}

internal enum LinkOfferKind { Ready, Unsupported, Refused, Failed }

internal sealed class LinkOfferResult
{
    public LinkOfferKind Kind;
    public PacketChannel Channel;
    public LinkKeys Keys;
    public string RefusedReason;
}

internal static class SecureHandshake
{
    public static LinkOfferResult OfferEncryption(Socket sock)
    {
        byte[] ownPriv, ownPub;
        X25519.GenerateKeyPair(out ownPriv, out ownPub);
        byte[] req = new byte[33];
        req[0] = 1;
        Buffer.BlockCopy(ownPub, 0, req, 1, 32);
        if (!LanProto.SendAll(sock, LanProto.BuildPacket(LanProto.PKT_KEY_REQ, req)))
            return new LinkOfferResult { Kind = LinkOfferKind.Failed };

        byte[] peek = new byte[1];
        try
        {
            int n = sock.Receive(peek, 0, 1, SocketFlags.Peek);
            if (n == 0) return new LinkOfferResult { Kind = LinkOfferKind.Unsupported };
        }
        catch (SocketException se)
        {
            if (se.SocketErrorCode == SocketError.ConnectionReset || se.SocketErrorCode == SocketError.ConnectionAborted)
                return new LinkOfferResult { Kind = LinkOfferKind.Unsupported };
            return new LinkOfferResult { Kind = LinkOfferKind.Failed };
        }
        catch { return new LinkOfferResult { Kind = LinkOfferKind.Failed }; }

        byte type; byte[] body;
        if (!LanProto.ReadPacket(sock, out type, out body, 4096))
            return new LinkOfferResult { Kind = LinkOfferKind.Failed };
        if (type == LanProto.PKT_HELLO_ERR)
        {
            int take = Math.Min(400, body == null ? 0 : body.Length);
            string reason = take > 0 ? Encoding.UTF8.GetString(body, 0, take) : "";
            return new LinkOfferResult { Kind = LinkOfferKind.Refused, RefusedReason = reason };
        }
        if (type != LanProto.PKT_KEY_OK || body == null || body.Length != 33 || body[0] != 1)
            return new LinkOfferResult { Kind = LinkOfferKind.Failed };

        byte[] peerPub = new byte[32];
        Buffer.BlockCopy(body, 1, peerPub, 0, 32);
        LinkKeys keys = LinkKeys.Derive(ownPriv, ownPub, peerPub, false);
        Array.Clear(ownPriv, 0, ownPriv.Length);
        if (keys == null) return new LinkOfferResult { Kind = LinkOfferKind.Failed };
        return new LinkOfferResult { Kind = LinkOfferKind.Ready, Channel = new PacketChannel(sock, keys), Keys = keys };
    }

    public static bool AcceptEncryption(Socket sock, byte[] request, out PacketChannel channel, out LinkKeys keys)
    {
        channel = null; keys = null;
        if (request == null || request.Length != 33 || request[0] != 1) return false;
        byte[] ownPriv, ownPub;
        X25519.GenerateKeyPair(out ownPriv, out ownPub);
        byte[] peerPub = new byte[32];
        Buffer.BlockCopy(request, 1, peerPub, 0, 32);
        keys = LinkKeys.Derive(ownPriv, ownPub, peerPub, true);
        Array.Clear(ownPriv, 0, ownPriv.Length);
        if (keys == null) return false;

        byte[] reply = new byte[33];
        reply[0] = 1;
        Buffer.BlockCopy(ownPub, 0, reply, 1, 32);
        if (!LanProto.SendAll(sock, LanProto.BuildPacket(LanProto.PKT_KEY_OK, reply)))
        {
            keys.Dispose(); keys = null;
            return false;
        }
        channel = new PacketChannel(sock, keys);
        return true;
    }
}

// Anti-downgrade memory: once a device has ever connected with encryption, never silently downgrade to plaintext.
internal static class LinkMemory
{
    private const string RegSubPath = @"Software\LanMac\LinkMemory";
    private static readonly object _lock = new object();

    private static List<string> Names(string key, string name)
    {
        string addr = (key ?? "").Trim().ToLowerInvariant();
        if (addr.EndsWith(":38900")) addr = addr.Substring(0, addr.Length - 6);
        string known = (name ?? "").Trim().ToLowerInvariant();
        var list = new List<string>(2);
        if (!string.IsNullOrEmpty(known)) list.Add("name:" + known);
        if (!string.IsNullOrEmpty(addr)) list.Add("ip:" + addr);
        return list;
    }

    private static HashSet<string> ReadSet(string valueName)
    {
        var set = new HashSet<string>(StringComparer.Ordinal);
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegSubPath))
            {
                if (k != null)
                {
                    string[] arr = k.GetValue(valueName) as string[];
                    if (arr != null) foreach (string s in arr) if (!string.IsNullOrEmpty(s)) set.Add(s);
                }
            }
        }
        catch { }
        return set;
    }

    private static void WriteSet(string valueName, HashSet<string> set)
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegSubPath))
            {
                if (k == null) return;
                string[] arr = new string[set.Count];
                set.CopyTo(arr);
                Array.Sort(arr, StringComparer.Ordinal);
                k.SetValue(valueName, arr, RegistryValueKind.MultiString);
            }
        }
        catch { }
    }

    public static bool MustEncrypt(string key, string name)
    {
        lock (_lock)
        {
            var enc = ReadSet("encryptedHosts");
            foreach (string id in Names(key, name)) if (enc.Contains(id)) return true;
            return false;
        }
    }

    public static bool MayUsePlain(string key, string name)
    {
        if (MustEncrypt(key, name)) return false;
        lock (_lock)
        {
            var plain = ReadSet("plainHosts");
            return plain.Contains(string.Join("\n", Names(key, name).ToArray()));
        }
    }

    public static void UsedEncryption(string key, string name)
    {
        lock (_lock)
        {
            var enc = ReadSet("encryptedHosts");
            foreach (string id in Names(key, name)) enc.Add(id);
            WriteSet("encryptedHosts", enc);
        }
    }

    public static void AllowPlain(string key, string name)
    {
        lock (_lock)
        {
            var plain = ReadSet("plainHosts");
            string joined = string.Join("\n", Names(key, name).ToArray());
            if (!string.IsNullOrEmpty(joined)) plain.Add(joined);
            WriteSet("plainHosts", plain);
        }
    }

    public static void Forget(string key, string name)
    {
        lock (_lock)
        {
            var enc = ReadSet("encryptedHosts");
            foreach (string id in Names(key, name)) enc.Remove(id);
            WriteSet("encryptedHosts", enc);
        }
    }
}

// Reconnect policy (exact parity with src/macos/Reconnect.swift)
internal enum LinkEnd { Lost, Restarting, Rerouting, Final }

internal sealed class ReconnectPolicy
{
    public const double LimitSec = 600.0;
    private static readonly double[] Waits = new double[] { 0.5, 1.0, 2.0, 4.0, 8.0, 15.0 };

    private double? _began;
    private double? _lost;
    private int _tries = 0;
    private bool _worked = false;

    // After an update of this app. The connection worked until then.
    public void Resume() { _worked = true; }

    public void Connected(double now)
    {
        _worked = true;
        _began = now;
    }

    public double? Wait(LinkEnd end, double now, double? heard = null)
    {
        if (_began.HasValue && now - _began.Value >= 10.0)
        {
            _lost = null;
            _tries = 0;
        }
        _began = null;
        if (end == LinkEnd.Rerouting) _worked = true;
        if (!_worked || end == LinkEnd.Final) return null;

        double since = _lost ?? Math.Min(now, heard ?? now);
        _lost = since;
        if (now - since >= LimitSec) return null;

        int attemptIdx = _tries;
        _tries++;
        if (end == LinkEnd.Rerouting && attemptIdx == 0) return 0.0;
        return Waits[Math.Min(attemptIdx, Waits.Length - 1)];
    }
}

// Host control status packet (PKT_CONTROL_STATUS = 0x13, exact 4-byte wire match to CapturePolicy.swift)
internal struct HostControlStatus
{
    public bool CanPost;
    public bool Accessibility;
    public bool Virtual;
    public bool Main;
    public ushort Clicks;
    public bool Sharp;
    public bool Gestures; // understands PKT_GESTURE and every desktop action
    public bool Rec709;   // a Windows host whose colours are BT.709, as from a Mac

    public bool InputAllowed { get { return CanPost; } }

    public byte[] ToPayload()
    {
        byte flags = 0;
        if (CanPost) flags |= 1;
        if (Accessibility) flags |= 2;
        if (Virtual) flags |= 4;
        if (Main) flags |= 8;
        if (Sharp) flags |= 16;
        if (Gestures) flags |= 32;
        if (Rec709) flags |= 64;
        return new byte[] { 1, flags, (byte)(Clicks >> 8), (byte)(Clicks & 0xFF) };
    }

    public static bool TryParse(byte[] payload, out HostControlStatus status)
    {
        status = new HostControlStatus();
        if (payload == null || payload.Length != 4 || payload[0] != 1) return false;
        byte f = payload[1];
        status.CanPost = (f & 1) != 0;
        status.Accessibility = (f & 2) != 0;
        status.Virtual = (f & 4) != 0;
        status.Main = (f & 8) != 0;
        status.Sharp = (f & 16) != 0;
        status.Gestures = (f & 32) != 0;
        status.Rec709 = (f & 64) != 0;
        status.Clicks = (ushort)((payload[2] << 8) | payload[3]);
        return true;
    }
}

// Host privacy curtain status packet (PKT_PRIVACY_STATE = 0x15, non-conflicting v5.0.2 extension)
internal struct HostPrivacyState
{
    public bool Supported;
    public bool Active;

    public byte[] ToPayload()
    {
        byte flags = 0;
        if (Supported) flags |= 1;
        if (Active) flags |= 2;
        return new byte[] { 1, flags };
    }

    public static bool TryParse(byte[] payload, out HostPrivacyState state)
    {
        state = new HostPrivacyState();
        if (payload == null || payload.Length < 2 || payload[0] != 1) return false;
        state.Supported = (payload[1] & 1) != 0;
        state.Active = (payload[1] & 2) != 0;
        return true;
    }
}

// Computers may control one another in a row, but never in a circle. See SecureLink.swift.
public sealed class ControlChain
{
    public const int Limit = 16;
    private readonly object _lock = new object();
    private readonly byte[] _me;
    private byte[] _above = new byte[0]; // whoever controls this computer, nearest first

    public ControlChain() { _me = new byte[8]; using (var rng = new RNGCryptoServiceProvider()) rng.GetBytes(_me); }
    public ControlChain(byte[] me) { _me = me; }

    public byte[] Payload
    {
        get
        {
            byte[] above; lock (_lock) above = _above;
            byte[] all = new byte[8 + above.Length];
            Buffer.BlockCopy(_me, 0, all, 0, 8);
            Buffer.BlockCopy(above, 0, all, 8, above.Length);
            return all;
        }
    }
    // Whole names only.
    public static byte[] Read(byte[] p, int from)
    {
        int count = p == null ? 0 : Math.Max(0, p.Length - from) / 8 * 8;
        byte[] ids = new byte[count];
        if (count > 0) Buffer.BlockCopy(p, from, ids, 0, count);
        return ids;
    }
    public bool IsClosedBy(byte[] others)
    {
        for (int i = 0; i + 8 <= others.Length; i += 8)
        {
            int same = 0;
            while (same < 8 && others[i + same] == _me[same]) same++;
            if (same == 8) return true;
        }
        return others.Length / 8 >= Limit;
    }
    public void SetAbove(byte[] others) { lock (_lock) _above = others; }
}

// A screen that this app was connected to when it restarted for an update.
internal sealed class ResumedScreen
{
    public string Key = "", Name = "", Pin = "", Route = "";
    public bool Wan, Relay, Big;
    public int Quality;

    // Passed on through the environment of the programs that restart this app. The PINs may
    // be ones that the user did not want to be remembered, so they never reach the disk.
    public const string Variable = "LANMAC_RESUME";

    private static string Pack(string s) { return Convert.ToBase64String(Encoding.UTF8.GetBytes(s ?? "")); }
    private static string Unpack(string s) { return Encoding.UTF8.GetString(Convert.FromBase64String(s)); }

    public static string Write(List<ResumedScreen> screens, double now)
    {
        if (screens.Count == 0) return null;
        StringBuilder all = new StringBuilder(((long)now).ToString());
        foreach (ResumedScreen s in screens)
            all.Append(';').Append(string.Join(",", new string[] { Pack(s.Key), Pack(s.Name), Pack(s.Pin), Pack(s.Route), s.Wan ? "1" : "0", s.Relay ? "1" : "0", s.Big ? "1" : "0", s.Quality.ToString() }));
        return all.ToString();
    }
    // Nothing if the restart was long ago.
    public static List<ResumedScreen> Read(string text, double now)
    {
        List<ResumedScreen> screens = new List<ResumedScreen>();
        try
        {
            string[] parts = (text ?? "").Split(';');
            long time;
            if (!long.TryParse(parts[0], out time) || now < time || now - time >= ReconnectPolicy.LimitSec) return screens;
            for (int i = 1; i < parts.Length; i++)
            {
                string[] f = parts[i].Split(',');
                screens.Add(new ResumedScreen { Key = Unpack(f[0]), Name = Unpack(f[1]), Pin = Unpack(f[2]), Route = Unpack(f[3]), Wan = f[4] == "1", Relay = f[5] == "1", Big = f[6] == "1", Quality = int.Parse(f[7]) });
            }
        }
        catch (Exception) { screens.Clear(); }
        return screens;
    }
    // Only once. Programs started from here must not see it.
    public static List<ResumedScreen> Take()
    {
        string text = Environment.GetEnvironmentVariable(Variable);
        Environment.SetEnvironmentVariable(Variable, null);
        return Read(text, LanProto.SteadyTime());
    }
}
