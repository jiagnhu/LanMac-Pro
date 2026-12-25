using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

// The few functions of Windows that the tested files need, on top of OpenSSL. link.sh
// compiles the files against these instead of their DllImport lines.
internal static class StandIn
{
    private static readonly List<byte[]> Keys = new List<byte[]> { null };

    public static ulong GetTickCount64() { return (ulong)(Stopwatch.GetTimestamp() * 1000.0 / Stopwatch.Frequency); }
    public static uint RegisterClipboardFormat(string name) { return 0xC001; }

    public static int BCryptOpenAlgorithmProvider(out IntPtr algorithm, string id, string implementation, uint flags) { algorithm = new IntPtr(1); return 0; }
    public static int BCryptCloseAlgorithmProvider(IntPtr algorithm, uint flags) { return 0; }
    public static int BCryptSetProperty(IntPtr o, string property, byte[] input, int count, uint flags)
    {
        return property == "ChainingMode" && System.Text.Encoding.Unicode.GetString(input, 0, count) == "ChainingModeGCM\0" ? 0 : 1;
    }
    public static int BCryptGenerateSymmetricKey(IntPtr algorithm, out IntPtr key, IntPtr o, int size, byte[] secret, int count, uint flags)
    {
        lock (Keys) { Keys.Add((byte[])secret.Clone()); key = new IntPtr(Keys.Count - 1); }
        return 0;
    }
    public static int BCryptDestroyKey(IntPtr key) { return 0; }
    public static int BCryptEncrypt(IntPtr key, byte[] input, int count, ref CngCrypto.BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info, byte[] iv, int ivCount, byte[] output, int size, out int done, uint flags)
    {
        return Run(true, key, input, count, info, output, out done);
    }
    public static int BCryptDecrypt(IntPtr key, byte[] input, int count, ref CngCrypto.BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info, byte[] iv, int ivCount, byte[] output, int size, out int done, uint flags)
    {
        return Run(false, key, input, count, info, output, out done);
    }
    public static int BCryptDeriveKeyPBKDF2(IntPtr prf, byte[] password, int count, byte[] salt, int saltCount, ulong rounds, byte[] key, int size, uint flags)
    {
        return PKCS5_PBKDF2_HMAC(password ?? new byte[0], count, salt, saltCount, (int)rounds, EVP_sha256(), size, key) == 1 ? 0 : 1;
    }

    private static int Run(bool seal, IntPtr key, byte[] input, int count, CngCrypto.BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info, byte[] output, out int done)
    {
        byte[] secret, nonce = new byte[info.cbNonce];
        lock (Keys) secret = Keys[key.ToInt32()];
        Marshal.Copy(info.pbNonce, nonce, 0, nonce.Length);
        IntPtr c = EVP_CIPHER_CTX_new();
        done = 0;
        try
        {
            int n;
            if (EVP_CipherInit_ex(c, EVP_aes_256_gcm(), IntPtr.Zero, secret, nonce, seal ? 1 : 0) != 1) return 1;
            if (count > 0 && EVP_CipherUpdate(c, output, out done, input, count) != 1) return 1;
            if (!seal && EVP_CIPHER_CTX_ctrl(c, 0x11, info.cbTag, info.pbTag) != 1) return 1;
            if (EVP_CipherFinal_ex(c, new byte[16], out n) != 1) return unchecked((int)0xC000A002); // STATUS_AUTH_TAG_MISMATCH
            return !seal || EVP_CIPHER_CTX_ctrl(c, 0x10, info.cbTag, info.pbTag) == 1 ? 0 : 1;
        }
        finally { EVP_CIPHER_CTX_free(c); }
    }

    private const string Lib = "libcrypto.so.1.1";
    [DllImport(Lib)] private static extern IntPtr EVP_sha256();
    [DllImport(Lib)] private static extern IntPtr EVP_aes_256_gcm();
    [DllImport(Lib)] private static extern IntPtr EVP_CIPHER_CTX_new();
    [DllImport(Lib)] private static extern void EVP_CIPHER_CTX_free(IntPtr c);
    [DllImport(Lib)] private static extern int EVP_CIPHER_CTX_ctrl(IntPtr c, int what, int n, IntPtr p);
    [DllImport(Lib)] private static extern int EVP_CipherInit_ex(IntPtr c, IntPtr type, IntPtr engine, byte[] key, byte[] iv, int enc);
    [DllImport(Lib)] private static extern int EVP_CipherUpdate(IntPtr c, byte[] output, out int n, byte[] input, int count);
    [DllImport(Lib)] private static extern int EVP_CipherFinal_ex(IntPtr c, byte[] output, out int n);
    [DllImport(Lib)] private static extern int PKCS5_PBKDF2_HMAC(byte[] pass, int passlen, byte[] salt, int saltlen, int iter, IntPtr digest, int keylen, byte[] output);
}
