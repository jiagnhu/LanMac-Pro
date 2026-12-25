using System;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

// The updater against a small web server, up to the program that it would start.
internal static class UpdateTests
{
    private static void Refused(Action work, string what)
    {
        try { work(); } catch (WinUpdateException) { LinkTests.Check(true, what); return; }
        LinkTests.Check(false, what);
    }
    private static byte[] Package(params object[] files)
    {
        MemoryStream s = new MemoryStream();
        using (ZipArchive zip = new ZipArchive(s, ZipArchiveMode.Create, true))
            for (int i = 0; i < files.Length; i += 2) using (Stream e = zip.CreateEntry((string)files[i]).Open()) e.Write((byte[])files[i + 1], 0, ((byte[])files[i + 1]).Length);
        return s.ToArray();
    }
    private static AppVersion V(string text) { AppVersion v; LinkTests.Check(AppVersion.TryParse(text, out v), "version " + text); return v; }

    // app is a program for x64 with the version 5.2.7, other is one with another version.
    public static void Run(string folder, byte[] app, byte[] other)
    {
        folder = Path.Combine(folder, "update"); Directory.CreateDirectory(folder);
        string exe = Path.Combine(folder, "LanMacPro.exe"), data = Path.Combine(folder, "data");
        File.WriteAllText(exe, "old");
        string site = "http://127.0.0.1:18931/", feed = null;
        byte[] package = Package("LanMacPro.exe", app, "licenses/EasyTier.txt", new byte[9]);
        HttpListener server = new HttpListener(); server.Prefixes.Add(site); server.Start();
        new Thread(() =>
        {
            while (true)
            {
                HttpListenerContext c; try { c = server.GetContext(); } catch (Exception) { return; }
                byte[] answer = c.Request.Url.AbsolutePath == "/app.zip" ? package : (feed != null ? Encoding.UTF8.GetBytes(feed) : null);
                try { if (answer == null) c.Response.StatusCode = 404; else c.Response.OutputStream.Write(answer, 0, answer.Length); c.Response.Close(); } catch (Exception) { } // It may hang up early.
            }
        }) { IsBackground = true }.Start();
        WinUpdater updater = new WinUpdater(exe, site + "feed", data, V("5.2.0"), true);
        Func<string> sum = () => BitConverter.ToString(SHA256.Create().ComputeHash(package)).Replace("-", "").ToLowerInvariant();
        Func<string, string, string, long, string> make = (version, url, sha, size) =>
            "{\"version\":\"" + version + "\",\"minimumSystem\":\"1.0\",\"notes\":\"新功能\\n\",\"files\":{\"x64\":{\"url\":\"" + url + "\",\"size\":" + size + ",\"sha256\":\"" + sha + "\"}}}";
        string good = site + "app.zip", none = new string('0', 64);

        LinkTests.Check(updater.CheckForUpdate() == null, "nothing published");
        foreach (string same in new string[] { "5.2", "v5.2.0", "5.1.9", "4.10" }) { feed = make(same, good, none, 9); LinkTests.Check(updater.CheckForUpdate() == null, same + " is not newer"); }
        foreach (string bad in new string[] { make("5.x", good, none, 9), make("5.3", "http://example.com/app.zip", none, 9), make("5.3", "https://github.com/someone/else/app.zip", none, 9), make("5.3", good, "", 9), make("5.3", good, none, 0), make("5.3", good, none, 9).Replace("\"1.0\"", "\"99.0\""), "{}", "<html>" })
        { feed = bad; Refused(() => updater.CheckForUpdate(), "refuses " + bad); }

        Action<string, string> fails = (what, text) =>
        {
            feed = text; WinRelease r = updater.CheckForUpdate();
            Refused(() => updater.DownloadAndStage(r, null), what);
            LinkTests.Check(File.ReadAllText(exe) == "old" && Directory.GetFiles(folder, "*", SearchOption.AllDirectories).Length == 1, "nothing left of " + what);
        };
        fails("another sum", make("5.2.7", good, none, package.Length));
        fails("too long", make("5.2.7", good, sum(), package.Length - 1));
        fails("too short", make("5.2.7", good, sum(), package.Length + 1));
        fails("another version", make("5.2.8", good, sum(), package.Length));
        foreach (byte[] broken in new byte[][] { Package("other.exe", app), Package("LanMacPro.exe", app, "../x", new byte[1]), Package("LanMacPro.exe", new byte[5000]), Package("LanMacPro.exe", other), new byte[300] })
        { package = broken; fails("a broken package", make("5.2.7", good, sum(), package.Length)); }

        package = Package("LanMacPro.exe", app);
        feed = make("5.2.7", good, sum(), package.Length);
        WinRelease release = updater.CheckForUpdate();
        LinkTests.Check(release != null && release.Version.ToString() == "5.2.7" && release.Notes == "新功能", "5.2.7 is newer than 5.2.0");
        double last = 0;
        string staged = updater.DownloadAndStage(release, (part, text) => last = part);
        LinkTests.Check(last == 1 && Convert.ToBase64String(File.ReadAllBytes(staged)) == Convert.ToBase64String(app), "ready to install");
        string script = File.ReadAllText(updater.PrepareSwapScript(4242, staged, new string[] { "it's" }, 8));
        LinkTests.Check(script.Contains("$oldPid = 4242") && script.Contains("@('it''s')") && File.ReadAllText(exe) == "old", "the script waits for this program");
        server.Stop();
    }
}
