using System;
using System.Runtime.InteropServices;

// Stands in for bcrypt.dll where the tests run without Windows.
internal static class OpenSslCrypto
{
    public static void Use()
    {
        LinkCrypto.NewSealer = key => new Sealer(key);
        LinkCrypto.Pbkdf2 = (password, salt, rounds) =>
        {
            byte[] key = new byte[32];
            if (PKCS5_PBKDF2_HMAC(password, password.Length, salt, salt.Length, rounds, EVP_sha256(), 32, key) != 1) throw new Exception("pbkdf2");
            return key;
        };
    }

    private sealed class Sealer : ISealer
    {
        private readonly byte[] _key;
        public Sealer(byte[] key) { _key = key; }
        public void Seal(byte[] nonce, byte[] buf, int offset, int count) { if (!Run(true, nonce, buf, offset, count)) throw new Exception("seal"); }
        public bool Open(byte[] nonce, byte[] buf, int offset, int count) { return Run(false, nonce, buf, offset, count); }
        private bool Run(bool seal, byte[] nonce, byte[] buf, int offset, int count)
        {
            IntPtr c = EVP_CIPHER_CTX_new();
            GCHandle pin = GCHandle.Alloc(buf, GCHandleType.Pinned);
            try
            {
                IntPtr text = IntPtr.Add(pin.AddrOfPinnedObject(), offset), tag = IntPtr.Add(text, count);
                int n;
                if (EVP_CipherInit_ex(c, EVP_aes_256_gcm(), IntPtr.Zero, _key, nonce, seal ? 1 : 0) != 1) return false;
                if (EVP_CipherUpdate(c, text, out n, text, count) != 1) return false;
                if (!seal && EVP_CIPHER_CTX_ctrl(c, 0x11, 16, tag) != 1) return false;
                if (EVP_CipherFinal_ex(c, new byte[16], out n) != 1) return false;
                return !seal || EVP_CIPHER_CTX_ctrl(c, 0x10, 16, tag) == 1;
            }
            finally { pin.Free(); EVP_CIPHER_CTX_free(c); }
        }
    }

    private const string Lib = "libcrypto.so.1.1";
    [DllImport(Lib)] private static extern IntPtr EVP_sha256();
    [DllImport(Lib)] private static extern IntPtr EVP_aes_256_gcm();
    [DllImport(Lib)] private static extern IntPtr EVP_CIPHER_CTX_new();
    [DllImport(Lib)] private static extern void EVP_CIPHER_CTX_free(IntPtr c);
    [DllImport(Lib)] private static extern int EVP_CIPHER_CTX_ctrl(IntPtr c, int what, int n, IntPtr p);
    [DllImport(Lib)] private static extern int EVP_CipherInit_ex(IntPtr c, IntPtr type, IntPtr engine, byte[] key, byte[] iv, int enc);
    [DllImport(Lib)] private static extern int EVP_CipherUpdate(IntPtr c, IntPtr output, out int n, IntPtr input, int count);
    [DllImport(Lib)] private static extern int EVP_CipherFinal_ex(IntPtr c, byte[] output, out int n);
    [DllImport(Lib)] private static extern int PKCS5_PBKDF2_HMAC(byte[] pass, int passlen, byte[] salt, int saltlen, int iter, IntPtr digest, int keylen, byte[] output);
}
