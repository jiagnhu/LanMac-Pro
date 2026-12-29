using System;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

// The private network that the computers of one user share over the internet. Whoever knows
// it can join, so it is only shown to the user, as a pairing code for the other computers.
// The Mac has the same in MeshRoute.swift.
internal sealed class MeshIdentity
{
    public readonly string Name, Secret;
    private MeshIdentity(string name, string secret) { Name = name; Secret = secret; }

    // null for what the settings of the tunnel cannot hold. Both go into them in quotes.
    public static MeshIdentity From(string name, string secret)
    {
        return Fits(name) && Fits(secret) ? new MeshIdentity(name, secret) : null;
    }
    private static bool Fits(string text)
    {
        if (string.IsNullOrEmpty(text) || text.Length > 256 || text.StartsWith("YOUR_", StringComparison.Ordinal)) return false;
        foreach (char c in text) if (c < 32 || c == 127 || c == '"' || c == '\\') return false;
        return true;
    }
    public static MeshIdentity Create()
    {
        byte[] random = new byte[20];
        using (RNGCryptoServiceProvider rng = new RNGCryptoServiceProvider()) rng.GetBytes(random);
        string hex = BitConverter.ToString(random).Replace("-", "").ToLowerInvariant();
        return new MeshIdentity("lanmac-" + hex.Substring(0, 8), hex.Substring(8));
    }

    // mesh.conf
    public static MeshIdentity Read(string conf)
    {
        string name = "", secret = "";
        foreach (string raw in (conf ?? "").Split('\r', '\n'))
        {
            string line = raw.Trim();
            int equals = line.IndexOf('=');
            if (line.StartsWith("#", StringComparison.Ordinal) || equals <= 0) continue;
            string value = line.Substring(equals + 1).Trim(' ', '\t', '"', '\'');
            switch (line.Substring(0, equals).Trim().ToLowerInvariant())
            {
                case "network_name": case "net_name": name = value; break;
                case "network_secret": case "net_secret": secret = value; break;
            }
        }
        return From(name, secret);
    }
    public string Write() { return "network_name = " + Name + "\nnetwork_secret = " + Secret + "\n"; }

    // LMESH- and, in base64url: name, line feed, secret, the first four bytes of their SHA-256
    public string Code
    {
        get
        {
            byte[] text = Encoding.UTF8.GetBytes(Name + "\n" + Secret), all = new byte[text.Length + 4];
            text.CopyTo(all, 0);
            using (SHA256 sha = SHA256.Create()) Array.Copy(sha.ComputeHash(text), 0, all, text.Length, 4);
            return "LMESH-" + Convert.ToBase64String(all).Replace('+', '-').Replace('/', '_').TrimEnd('=');
        }
    }
    // Also finds it in a message, or broken into lines.
    public static MeshIdentity FromCode(string text)
    {
        text = text ?? "";
        foreach (string part in new string[] { text, Regex.Replace(text, @"\s+", "") })
        {
            Match m = Regex.Match(part, "LMESH-([A-Za-z0-9_-]+)");
            if (!m.Success) continue;
            string body = m.Groups[1].Value.Replace('-', '+').Replace('_', '/');
            byte[] all;
            try { all = Convert.FromBase64String(body + new string('=', (4 - body.Length % 4) % 4)); }
            catch (FormatException) { continue; }
            if (all.Length <= 4) continue;
            bool whole = true;
            using (SHA256 sha = SHA256.Create())
            {
                byte[] sum = sha.ComputeHash(all, 0, all.Length - 4);
                for (int i = 0; i < 4; i++) whole &= sum[i] == all[all.Length - 4 + i];
            }
            string[] parts = Encoding.UTF8.GetString(all, 0, all.Length - 4).Split('\n');
            MeshIdentity found = whole && parts.Length == 2 ? From(parts[0], parts[1]) : null;
            if (found != null) return found;
        }
        return null;
    }
}
