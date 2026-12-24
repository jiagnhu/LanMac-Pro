using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Microsoft.Win32;

[assembly: AssemblyTitle("LanMac Pro")]
[assembly: AssemblyProduct("LanMac Pro")]
[assembly: AssemblyVersion("5.0.3.0")]
[assembly: AssemblyFileVersion("5.0.3.0")]

// Updates the app from GitHub releases. build_windows.ps1 -Release writes what is read here.
//
// Packages come from this project's releases only, over HTTPS, and must match the published
// checksum. An app that is signed also accepts nothing from another signer.
internal sealed class UpdateException : Exception { public UpdateException(string message) : base(message) { } }

[DataContract]
internal sealed class AppRelease
{
    [DataContract]
    public sealed class Package
    {
        [DataMember(Name = "url")] public string Url = null;
        [DataMember(Name = "size")] public long Size = 0;
        [DataMember(Name = "sha256")] public string Sha256 = null;
    }
    [DataMember(Name = "version")] private string _version = null;
    [DataMember(Name = "notes")] private string _notes = null;
    [DataMember(Name = "x64")] private Package _package = null;
    public Version Version { get; private set; }
    public string Notes { get { return (_notes ?? "").Trim(); } }
    public Package File { get { return _package; } }

    public static AppRelease Parse(byte[] json, string source)
    {
        AppRelease r = null;
        try { r = (AppRelease)new DataContractJsonSerializer(typeof(AppRelease)).ReadObject(new MemoryStream(json)); } catch (Exception) { }
        Version v;
        if (r == null || r._package == null || !TryVersion(r._version, out v) || r._package.Url == null || !r._package.Url.StartsWith(source, StringComparison.Ordinal) || r._package.Url.Contains("..")
            || r._package.Size <= 0 || r._package.Size > 500000000 || r._package.Sha256 == null || r._package.Sha256.Length != 64)
            throw new UpdateException("没有读懂 GitHub 上的版本信息，请稍后再试。");
        r.Version = v;
        return r;
    }
    // Missing parts count as zero.
    public static bool TryVersion(string text, out Version version)
    {
        version = null;
        if (text == null) return false;
        string[] parts = text.TrimStart('v').Split('.');
        int[] n = new int[4];
        if (parts.Length > 4) return false;
        for (int i = 0; i < parts.Length; i++) if (!int.TryParse(parts[i], System.Globalization.NumberStyles.None, null, out n[i])) return false;
        version = new Version(n[0], n[1], n[2], n[3]);
        return true;
    }
}

internal sealed class AppUpdater
{
    public const string Page = "https://github.com/jiagnhu/LanMac-Pro/releases/latest";
    private readonly string _exe, _feed, _source;
    public readonly Version Current;

    public AppUpdater(string exe, Version current)
        : this(exe, current, Page + "/download/latest-windows.json", "https://github.com/jiagnhu/LanMac-Pro/releases/download/") { }
    public AppUpdater(string exe, Version current, string feed, string source) { _exe = exe; Current = current; _feed = feed; _source = source; }

    public static string Text(Version v) { return v.Revision > 0 ? v.ToString() : v.ToString(3); }

    // Null when nothing newer has been published.
    public AppRelease NewRelease()
    {
        MemoryStream json = new MemoryStream();
        try { Fetch(_feed, json, 1000000, null); }
        catch (WebException e)
        {
            HttpWebResponse answer = e.Response as HttpWebResponse;
            if (answer != null && answer.StatusCode == HttpStatusCode.NotFound) return null; // No release for Windows yet.
            throw new UpdateException("连不上 GitHub，请稍后再试。");
        }
        AppRelease release = AppRelease.Parse(json.ToArray(), _source);
        return release.Version > Current ? release : null;
    }

    private static void Fetch(string url, Stream to, long most, Action<long> progress)
    {
        ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; // TLS 1.2
        HttpWebRequest request = (HttpWebRequest)WebRequest.Create(url);
        request.UserAgent = "LanMacPro";
        request.Timeout = request.ReadWriteTimeout = 20000;
        request.CachePolicy = new System.Net.Cache.RequestCachePolicy(System.Net.Cache.RequestCacheLevel.NoCacheNoStore);
        using (WebResponse response = request.GetResponse())
        using (Stream from = response.GetResponseStream())
        {
            byte[] part = new byte[65536];
            long all = 0; int n;
            while ((n = from.Read(part, 0, part.Length)) > 0)
            {
                all += n;
                if (all > most) throw new UpdateException("下载的内容不对，没有安装。");
                to.Write(part, 0, n);
                if (progress != null) progress(all);
            }
        }
    }

    private string Beside(string kind) { return Path.Combine(Path.GetDirectoryName(_exe), Path.GetFileNameWithoutExtension(_exe) + "." + kind + ".exe"); }

    // Leaves the new version in place of the running one, which Windows allows to be renamed.
    // The caller then starts it.
    public void Install(AppRelease release, Action<double> progress, Action<string, Version> check)
    {
        string fresh = Beside("new"), old = Beside("old");
        try
        {
            using (FileStream file = new FileStream(fresh, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            {
                Fetch(release.File.Url, file, release.File.Size, done => progress(done / (double)release.File.Size));
                file.Position = 0;
                using (SHA256 sha = SHA256.Create())
                    if (file.Length != release.File.Size || BitConverter.ToString(sha.ComputeHash(file)).Replace("-", "").ToLowerInvariant() != release.File.Sha256.ToLowerInvariant())
                        throw new UpdateException("安装包没有下载完整，请重试。");
            }
            check(fresh, release.Version);
            File.Delete(old);
            File.Move(_exe, old);
            try { File.Move(fresh, _exe); } catch (Exception) { File.Move(old, _exe); throw; }
        }
        catch (UnauthorizedAccessException) { throw new UpdateException("没有权限写入「" + Path.GetDirectoryName(_exe) + "」。请从下载页手动更新。"); }
        catch (WebException) { throw new UpdateException("安装包下载失败，请稍后再试。"); }
        catch (IOException e) { throw new UpdateException("更新时出错：" + e.Message); }
        finally { try { File.Delete(fresh); } catch (Exception) { } }
    }
    // Once the new version has proved that it runs.
    public void RemoveOld() { try { File.Delete(Beside("old")); File.Delete(Beside("new")); } catch (Exception) { } }

    // Refuses what is not the announced version, comes from another signer, or does not start here.
    public void Check(string fresh, Version version)
    {
        if (Signature.IsValid(_exe) && !(Signature.IsValid(fresh) && Signature.Signer(fresh) == Signature.Signer(_exe)))
            throw new UpdateException("安装包没有通过签名检查，可能已损坏或来源不对，没有安装。");
        Version found;
        if (!AppRelease.TryVersion(FileVersionInfo.GetVersionInfo(fresh).FileVersion, out found) || found != version)
            throw new UpdateException("安装包的版本号和发布的不一致，没有安装。");
        using (Process p = Process.Start(new ProcessStartInfo(fresh, "--self-test") { UseShellExecute = false }))
        {
            if (p.WaitForExit(30000) && p.ExitCode == 0) return;
            try { p.Kill(); } catch (Exception) { }
        }
        throw new UpdateException("新版本在这台电脑上不能运行，没有安装。");
    }

    private static class Signature
    {
        public static string Signer(string file) { return X509Certificate.CreateFromSignedFile(file).Subject; }
        public static bool IsValid(string file)
        {
            FileInfoData info = new FileInfoData { Path = file };
            info.Size = (uint)Marshal.SizeOf(typeof(FileInfoData));
            IntPtr p = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FileInfoData)));
            try
            {
                Marshal.StructureToPtr(info, p, false);
                TrustData data = new TrustData { Ui = 2, Union = 1, File = p, Flags = 0x10 }; // no windows, no revocation check
                data.Size = (uint)Marshal.SizeOf(typeof(TrustData));
                Guid action = new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");
                return WinVerifyTrust(new IntPtr(-1), ref action, ref data) == 0;
            }
            finally { Marshal.DestroyStructure(p, typeof(FileInfoData)); Marshal.FreeHGlobal(p); }
        }
        [StructLayout(LayoutKind.Sequential)] private struct FileInfoData { public uint Size; [MarshalAs(UnmanagedType.LPWStr)] public string Path; public IntPtr Handle, Known; }
        [StructLayout(LayoutKind.Sequential)]
        private struct TrustData { public uint Size; public IntPtr Policy, Sip; public uint Ui, Revocation, Union; public IntPtr File; public uint Action; public IntPtr State, Url; public uint Flags, Context; public IntPtr Settings; }
        [DllImport("wintrust.dll")] private static extern int WinVerifyTrust(IntPtr window, ref Guid action, ref TrustData data);
    }
}

// Opens the app when the user signs in, so that this computer can be reached after a restart.
internal static class LoginItem
{
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "LanMac Pro";
    private static string Command { get { return "\"" + Process.GetCurrentProcess().MainModule.FileName + "\" --login"; } }
    public static bool IsOn
    {
        get { using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Key)) return k != null && string.Equals(k.GetValue(Name) as string, Command, StringComparison.OrdinalIgnoreCase); }
        set
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Key))
                if (value) k.SetValue(Name, Command); else k.DeleteValue(Name, false);
        }
    }
}
