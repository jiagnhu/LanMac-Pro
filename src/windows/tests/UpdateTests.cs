using System;
using System.IO;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

// The updater against a small web server, and what the host tells about its video.
internal static class UpdateTests
{
    private static void Refused(Action work, string what)
    {
        try { work(); } catch (UpdateException) { LinkTests.Check(true, what); return; }
        LinkTests.Check(false, what);
    }
    public static void Run(string folder)
    {
        folder = Path.Combine(folder, "update"); Directory.CreateDirectory(folder);
        string exe = Path.Combine(folder, "LanMacPro.exe");
        byte[] package = Encoding.ASCII.GetBytes(new string('n', 300000));
        string sum = BitConverter.ToString(SHA256.Create().ComputeHash(package)).Replace("-", "").ToLowerInvariant();
        string site = "http://127.0.0.1:18931/", feed = null;
        HttpListener server = new HttpListener(); server.Prefixes.Add(site); server.Start();
        new Thread(() =>
        {
            while (true)
            {
                HttpListenerContext c; try { c = server.GetContext(); } catch (Exception) { return; }
                byte[] answer = c.Request.Url.AbsolutePath == "/get/app.exe" ? package : (feed != null ? Encoding.UTF8.GetBytes(feed) : null);
                if (answer == null) c.Response.StatusCode = 404; else c.Response.OutputStream.Write(answer, 0, answer.Length);
                c.Response.Close();
            }
        }) { IsBackground = true }.Start();
        AppUpdater updater = new AppUpdater(exe, new Version(5, 0, 3, 0), site + "feed", site + "get/");
        Func<string, string, string, long, string> make = (version, url, sha, size) =>
            "{\"version\":\"" + version + "\",\"notes\":\"新功能\\n\",\"x64\":{\"url\":\"" + url + "\",\"size\":" + size + ",\"sha256\":\"" + sha + "\"}}";

        LinkTests.Check(updater.NewRelease() == null, "nothing published");
        foreach (string same in new string[] { "5.0.3", "v5.0.3", "5.0.2", "4.9.9" }) { feed = make(same, site + "get/app.exe", sum, package.Length); LinkTests.Check(updater.NewRelease() == null, same + " is not newer"); }
        foreach (string bad in new string[] { make("5.x", site + "get/app.exe", sum, 9), make("5.1", "http://example.com/app.exe", sum, 9), make("5.1", site + "get/../app.exe", sum, 9), make("5.1", site + "get/app.exe", "", 9), make("5.1", site + "get/app.exe", sum, 0), "{}", "<html>" })
        { feed = bad; Refused(() => updater.NewRelease(), "refuses " + bad); }

        Action<string, Version> fine = (file, version) => LinkTests.Check(File.ReadAllBytes(file).Length == package.Length && version == new Version(5, 0, 10, 0), "the package is checked");
        File.WriteAllText(exe, "old");
        foreach (string broken in new string[] { make("5.0.10", site + "get/app.exe", new string('0', 64), package.Length), make("5.0.10", site + "get/app.exe", sum, package.Length + 1), make("5.0.10", site + "get/app.exe", sum, package.Length - 1) })
        {
            feed = broken; AppRelease r = updater.NewRelease();
            Refused(() => updater.Install(r, part => { }, fine), "a package that does not match");
            LinkTests.Check(File.ReadAllText(exe) == "old" && Directory.GetFiles(folder).Length == 1, "nothing changed");
        }
        feed = make("5.0.10", site + "get/app.exe", sum, package.Length);
        AppRelease release = updater.NewRelease();
        LinkTests.Check(release != null && AppUpdater.Text(release.Version) == "5.0.10" && release.Notes == "新功能", "5.0.10 is newer than 5.0.3");
        Refused(() => updater.Install(release, part => { }, (file, version) => { throw new UpdateException("no"); }), "a package that fails its check");
        LinkTests.Check(File.ReadAllText(exe) == "old" && Directory.GetFiles(folder).Length == 1, "nothing changed after the check");
        double last = 0;
        updater.Install(release, part => last = part, fine);
        LinkTests.Check(last == 1 && File.ReadAllText(exe).StartsWith("nnn") && File.ReadAllText(Path.Combine(folder, "LanMacPro.old.exe")) == "old", "installed");
        updater.RemoveOld();
        LinkTests.Check(Directory.GetFiles(folder).Length == 1, "the old version is gone");
        server.Stop();
    }
}
