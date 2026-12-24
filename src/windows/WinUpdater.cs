using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

// WinUpdater.cs - Windows In-App Automatic Self-Updater with SHA-256, Version Verification,
// Private Mesh Credential Preservation, and Automatic Crash-Rollback Watchdog.
// Mirrors src/macos/AppInstall.swift and reads latest-win.json from GitHub Releases.

internal sealed class WinUpdateException : Exception
{
    public WinUpdateException(string message) : base(message) { }
    public WinUpdateException(string message, Exception inner) : base(message, inner) { }
}

internal struct AppVersion : IComparable<AppVersion>, IEquatable<AppVersion>
{
    public readonly string Text;
    private readonly int _p0, _p1, _p2, _p3;

    private AppVersion(string text, int p0, int p1, int p2, int p3)
    {
        Text = text;
        _p0 = p0; _p1 = p1; _p2 = p2; _p3 = p3;
    }

    public static bool TryParse(string text, out AppVersion version)
    {
        version = default(AppVersion);
        if (string.IsNullOrWhiteSpace(text)) return false;
        string plain = text.Trim();
        if (plain.StartsWith("v", StringComparison.OrdinalIgnoreCase))
            plain = plain.Substring(1);
        // Strip optional prerelease/build metadata (e.g. 5.1.0+abc) only if strict numeric base precedes '+'
        int plusIdx = plain.IndexOf('+');
        if (plusIdx > 0) plain = plain.Substring(0, plusIdx);

        string[] fields = plain.Split('.');
        if (fields.Length < 1 || fields.Length > 4) return false;
        int[] nums = new int[4];
        for (int i = 0; i < fields.Length; i++)
        {
            string f = fields[i];
            if (f.Length < 1 || f.Length > 6) return false;
            for (int j = 0; j < f.Length; j++)
            {
                if (f[j] < '0' || f[j] > '9') return false;
            }
            int val;
            if (!int.TryParse(f, NumberStyles.None, CultureInfo.InvariantCulture, out val)) return false;
            nums[i] = val;
        }
        version = new AppVersion(plain, nums[0], nums[1], nums[2], nums[3]);
        return true;
    }

    public int CompareTo(AppVersion other)
    {
        int c = _p0.CompareTo(other._p0); if (c != 0) return c;
        c = _p1.CompareTo(other._p1); if (c != 0) return c;
        c = _p2.CompareTo(other._p2); if (c != 0) return c;
        return _p3.CompareTo(other._p3);
    }

    public bool Equals(AppVersion other)
    {
        return _p0 == other._p0 && _p1 == other._p1 && _p2 == other._p2 && _p3 == other._p3;
    }

    public override bool Equals(object obj) { return obj is AppVersion && Equals((AppVersion)obj); }
    public override int GetHashCode() { return (_p0 << 24) ^ (_p1 << 16) ^ (_p2 << 8) ^ _p3; }
    public override string ToString() { return Text ?? "0.0.0"; }

    public static bool operator ==(AppVersion a, AppVersion b) { return a.Equals(b); }
    public static bool operator !=(AppVersion a, AppVersion b) { return !a.Equals(b); }
    public static bool operator <(AppVersion a, AppVersion b) { return a.CompareTo(b) < 0; }
    public static bool operator >(AppVersion a, AppVersion b) { return a.CompareTo(b) > 0; }
    public static bool operator <=(AppVersion a, AppVersion b) { return a.CompareTo(b) <= 0; }
    public static bool operator >=(AppVersion a, AppVersion b) { return a.CompareTo(b) >= 0; }
}

internal sealed class WinRelease
{
    public const long MaxPackageBytes = 256L * 1024 * 1024;

    public AppVersion Version { get; private set; }
    public string Notes { get; private set; }
    public AppVersion MinimumSystem { get; private set; }
    public string Url { get; private set; }
    public long Size { get; private set; }
    public string Sha256 { get; private set; }

    public static WinRelease ParseJson(byte[] jsonBytes, string architecture = "x64", AppVersion? currentOsVersion = null, bool allowLocalTestUrl = false)
    {
        if (jsonBytes == null || jsonBytes.Length == 0 || jsonBytes.Length > 1024 * 1024)
            throw new WinUpdateException("没有读懂 GitHub 上的版本信息，请稍后再试。");

        string text = Encoding.UTF8.GetString(jsonBytes);
        if (text.Length > 0 && text[0] == '\uFEFF') text = text.Substring(1);

        Dictionary<string, object> root;
        try
        {
            var parser = new UpdateJsonParser(text);
            object obj = parser.ParseValue();
            parser.SkipWs();
            if (!parser.AtEnd) throw new FormatException();
            root = obj as Dictionary<string, object>;
        }
        catch
        {
            throw new WinUpdateException("没有读懂 GitHub 上的版本信息，请稍后再试。");
        }
        if (root == null) throw new WinUpdateException("没有读懂 GitHub 上的版本信息，请稍后再试。");

        string verStr = GetString(root, "version");
        string minSysStr = GetString(root, "minimumSystem");
        AppVersion ver, minSys;
        if (!AppVersion.TryParse(verStr, out ver) || !AppVersion.TryParse(minSysStr, out minSys))
            throw new WinUpdateException("没有读懂 GitHub 上的版本信息，请稍后再试。");

        AppVersion osVer = currentOsVersion ?? WinUpdater.GetRealWindowsVersion();
        if (osVer < minSys)
            throw new WinUpdateException(ver + " 版需要 Windows " + minSys + " 或更新版本（当前系统 " + osVer + "）。");

        object filesObj;
        Dictionary<string, object> files;
        if (!root.TryGetValue("files", out filesObj) || (files = filesObj as Dictionary<string, object>) == null)
            throw new WinUpdateException(ver + " 版没有适合这台 Windows 电脑的安装包。");

        object archObj;
        Dictionary<string, object> file;
        if (!files.TryGetValue(architecture, out archObj) || (file = archObj as Dictionary<string, object>) == null)
            throw new WinUpdateException(ver + " 版没有适合这台 Windows 电脑的安装包。");

        string urlStr = GetString(file, "url");
        string shaStr = (GetString(file, "sha256") ?? "").Trim().ToLowerInvariant();
        long size = GetInt64(file, "size");

        Uri uri;
        if (string.IsNullOrEmpty(urlStr) || !Uri.TryCreate(urlStr, UriKind.Absolute, out uri) ||
            !WinUpdater.IsTrustedReleaseUrl(uri, allowLocalTestUrl))
            throw new WinUpdateException("更新包下载地址不受信任，已拒绝安装。");

        if (size <= 0 || size > MaxPackageBytes)
            throw new WinUpdateException("更新包大小异常，已拒绝安装。");

        if (!IsValidSha256Hex(shaStr))
            throw new WinUpdateException("更新包校验摘要格式异常，已拒绝安装。");

        return new WinRelease
        {
            Version = ver,
            Notes = (GetString(root, "notes") ?? "").Trim(),
            MinimumSystem = minSys,
            Url = urlStr,
            Size = size,
            Sha256 = shaStr
        };
    }

    private static string GetString(Dictionary<string, object> dict, string key)
    {
        object v;
        if (dict != null && dict.TryGetValue(key, out v) && v is string) return (string)v;
        return null;
    }

    private static long GetInt64(Dictionary<string, object> dict, string key)
    {
        object v;
        if (dict != null && dict.TryGetValue(key, out v) && v is long) return (long)v;
        return -1;
    }

    private static bool IsValidSha256Hex(string s)
    {
        if (s == null || s.Length != 64) return false;
        for (int i = 0; i < 64; i++)
        {
            char c = s[i];
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    private sealed class UpdateJsonParser
    {
        private readonly string _s;
        private int _i;

        public UpdateJsonParser(string s) { _s = s ?? ""; }
        public bool AtEnd { get { return _i >= _s.Length; } }

        public void SkipWs()
        {
            while (_i < _s.Length)
            {
                char c = _s[_i];
                if (c == ' ' || c == '\t' || c == '\r' || c == '\n') _i++;
                else break;
            }
        }

        public object ParseValue()
        {
            SkipWs();
            if (_i >= _s.Length) throw new FormatException();
            char c = _s[_i];
            if (c == '{') return ParseObject();
            if (c == '[') return ParseArray();
            if (c == '"') return ParseString();
            if (c == 't') { Expect("true"); return true; }
            if (c == 'f') { Expect("false"); return false; }
            if (c == 'n') { Expect("null"); return null; }
            if (c == '-' || (c >= '0' && c <= '9')) return ParseNumber();
            throw new FormatException();
        }

        private void Expect(string lit)
        {
            if (_i + lit.Length > _s.Length || string.CompareOrdinal(_s, _i, lit, 0, lit.Length) != 0)
                throw new FormatException();
            _i += lit.Length;
        }

        private Dictionary<string, object> ParseObject()
        {
            _i++;
            var dict = new Dictionary<string, object>(StringComparer.Ordinal);
            SkipWs();
            if (_i < _s.Length && _s[_i] == '}') { _i++; return dict; }
            while (true)
            {
                SkipWs();
                string key = ParseString();
                SkipWs();
                if (_i >= _s.Length || _s[_i] != ':') throw new FormatException();
                _i++;
                dict[key] = ParseValue();
                SkipWs();
                if (_i >= _s.Length) throw new FormatException();
                if (_s[_i] == '}') { _i++; return dict; }
                if (_s[_i] != ',') throw new FormatException();
                _i++;
            }
        }

        private List<object> ParseArray()
        {
            _i++;
            var list = new List<object>();
            SkipWs();
            if (_i < _s.Length && _s[_i] == ']') { _i++; return list; }
            while (true)
            {
                list.Add(ParseValue());
                SkipWs();
                if (_i >= _s.Length) throw new FormatException();
                if (_s[_i] == ']') { _i++; return list; }
                if (_s[_i] != ',') throw new FormatException();
                _i++;
            }
        }

        private string ParseString()
        {
            if (_i >= _s.Length || _s[_i] != '"') throw new FormatException();
            _i++;
            var sb = new StringBuilder();
            while (_i < _s.Length)
            {
                char c = _s[_i++];
                if (c == '"') return sb.ToString();
                if (c == '\\')
                {
                    if (_i >= _s.Length) throw new FormatException();
                    char esc = _s[_i++];
                    switch (esc)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (_i + 4 > _s.Length) throw new FormatException();
                            ushort code = ushort.Parse(_s.Substring(_i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
                            sb.Append((char)code);
                            _i += 4;
                            break;
                        default: throw new FormatException();
                    }
                }
                else
                {
                    if (c < 0x20) throw new FormatException();
                    sb.Append(c);
                }
            }
            throw new FormatException();
        }

        private object ParseNumber()
        {
            int start = _i;
            bool isFloat = false;
            if (_s[_i] == '-') _i++;
            while (_i < _s.Length && _s[_i] >= '0' && _s[_i] <= '9') _i++;
            if (_i < _s.Length && _s[_i] == '.')
            {
                isFloat = true; _i++;
                while (_i < _s.Length && _s[_i] >= '0' && _s[_i] <= '9') _i++;
            }
            if (_i < _s.Length && (_s[_i] == 'e' || _s[_i] == 'E'))
            {
                isFloat = true; _i++;
                if (_i < _s.Length && (_s[_i] == '+' || _s[_i] == '-')) _i++;
                while (_i < _s.Length && _s[_i] >= '0' && _s[_i] <= '9') _i++;
            }
            string slice = _s.Substring(start, _i - start);
            if (!isFloat) return long.Parse(slice, NumberStyles.Integer, CultureInfo.InvariantCulture);
            return double.Parse(slice, NumberStyles.Float, CultureInfo.InvariantCulture);
        }
    }
}

internal sealed class WinUpdater
{
    public const string ReleasePageUrl = "https://github.com/jiagnhu/LanMac-Pro/releases/latest";
    public const string DefaultFeedUrl = "https://github.com/jiagnhu/LanMac-Pro/releases/latest/download/latest-win.json";
    public const string MeshResourceName = "LanMac.mesh";
    public const string ExeEntryName = "LanMacPro.exe";

    public AppVersion CurrentVersion { get; private set; }
    public string TargetExePath { get; private set; }
    public string FeedUrl { get; private set; }
    public string DataRootDir { get; private set; }
    public bool AllowLocalTestUrls { get; private set; }

    public WinUpdater(string targetExePath = null, string feedUrl = null, string dataRootDir = null, AppVersion? currentVersionOverride = null, bool allowLocalTestUrls = false)
    {
        TargetExePath = !string.IsNullOrEmpty(targetExePath)
            ? Path.GetFullPath(targetExePath)
            : Process.GetCurrentProcess().MainModule.FileName;
        FeedUrl = string.IsNullOrEmpty(feedUrl) ? DefaultFeedUrl : feedUrl;
        DataRootDir = !string.IsNullOrEmpty(dataRootDir)
            ? Path.GetFullPath(dataRootDir)
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LanMac");
        AllowLocalTestUrls = allowLocalTestUrls;

        if (currentVersionOverride.HasValue)
        {
            CurrentVersion = currentVersionOverride.Value;
        }
        else
        {
            AppVersion v;
            if (!AppVersion.TryParse(LanProto.AppVersion, out v))
                TryReadExeVersion(TargetExePath, out v);
            CurrentVersion = v;
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct RTL_OSVERSIONINFOW
    {
        public uint dwOSVersionInfoSize;
        public uint dwMajorVersion;
        public uint dwMinorVersion;
        public uint dwBuildNumber;
        public uint dwPlatformId;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szCSDVersion;
    }

    [DllImport("ntdll.dll", CharSet = CharSet.Unicode)]
    private static extern int RtlGetVersion(ref RTL_OSVERSIONINFOW versionInfo);

    // RtlGetVersion returns the true Windows 10/11 build number even without an application manifest.
    public static AppVersion GetRealWindowsVersion()
    {
        try
        {
            var info = new RTL_OSVERSIONINFOW();
            info.dwOSVersionInfoSize = (uint)Marshal.SizeOf(typeof(RTL_OSVERSIONINFOW));
            if (RtlGetVersion(ref info) == 0 && info.dwMajorVersion > 0)
            {
                AppVersion v;
                if (AppVersion.TryParse(info.dwMajorVersion + "." + info.dwMinorVersion + "." + info.dwBuildNumber, out v))
                    return v;
            }
        }
        catch { }

        Version ev = Environment.OSVersion.Version;
        AppVersion fallback;
        AppVersion.TryParse(ev.Major + "." + ev.Minor + "." + ev.Build, out fallback);
        return fallback;
    }

    public static bool IsTrustedReleaseUrl(Uri uri, bool allowLocalTestUrl)
    {
        if (uri == null || !uri.IsAbsoluteUri) return false;
        if (allowLocalTestUrl && uri.Scheme == Uri.UriSchemeHttp &&
            (uri.Host == "127.0.0.1" || uri.Host.Equals("localhost", StringComparison.OrdinalIgnoreCase)))
        {
            return true;
        }
        if (!uri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return false;

        string host = uri.Host.ToLowerInvariant();
        if (host == "github.com")
            return uri.AbsolutePath.StartsWith("/jiagnhu/LanMac-Pro/", StringComparison.OrdinalIgnoreCase);
        if (host == "objects.githubusercontent.com" || host == "release-assets.githubusercontent.com")
            return true;
        return false;
    }

    public static bool TryReadExeVersion(string exePath, out AppVersion version)
    {
        version = default(AppVersion);
        if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath)) return false;
        try
        {
            FileVersionInfo fvi = FileVersionInfo.GetVersionInfo(exePath);
            if (!string.IsNullOrEmpty(fvi.ProductVersion) && AppVersion.TryParse(fvi.ProductVersion, out version))
                return true;
            if (!string.IsNullOrEmpty(fvi.FileVersion) && AppVersion.TryParse(fvi.FileVersion, out version))
                return true;
        }
        catch { }
        return false;
    }

    private static void ConfigureTls()
    {
        try { ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; } catch { } // TLS 1.2
        try { ServicePointManager.SecurityProtocol |= (SecurityProtocolType)12288; } catch { } // TLS 1.3 if available
    }

    // Returns null when no newer Windows release is published (including HTTP 404).
    public WinRelease CheckForUpdate()
    {
        ConfigureTls();
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(FeedUrl);
        req.Method = "GET";
        req.AllowAutoRedirect = true;
        req.Timeout = 20000;
        req.ReadWriteTimeout = 20000;
        req.UserAgent = "LanMacPro/" + CurrentVersion;
        req.CachePolicy = new System.Net.Cache.RequestCachePolicy(System.Net.Cache.RequestCacheLevel.Reload);

        byte[] data;
        try
        {
            using (var resp = (HttpWebResponse)req.GetResponse())
            {
                if (resp.StatusCode != HttpStatusCode.OK)
                    throw new WinUpdateException("GitHub 没有正常响应，请稍后再试。");
                using (Stream s = resp.GetResponseStream())
                using (var ms = new MemoryStream())
                {
                    if (s == null) throw new WinUpdateException("GitHub 返回了空响应，请稍后再试。");
                    byte[] buf = new byte[16384];
                    int n;
                    while ((n = s.Read(buf, 0, buf.Length)) > 0)
                    {
                        if (ms.Length + n > 1024 * 1024)
                            throw new WinUpdateException("版本信息体积过大，已拒绝解析。");
                        ms.Write(buf, 0, n);
                    }
                    data = ms.ToArray();
                }
            }
        }
        catch (WebException wex)
        {
            var httpResp = wex.Response as HttpWebResponse;
            if (httpResp != null && httpResp.StatusCode == HttpStatusCode.NotFound)
                return null; // No Windows feed published yet.
            throw new WinUpdateException("无法连接 GitHub，请稍后再试。", wex);
        }

        WinRelease release = WinRelease.ParseJson(data, "x64", null, AllowLocalTestUrls);
        return release.Version > CurrentVersion ? release : null;
    }

    public void EnsureTargetDirectoryWritable()
    {
        string dir = Path.GetDirectoryName(TargetExePath);
        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir))
            throw new WinUpdateException("找不到当前程序所在目录，无法自动更新。");
        string probe = Path.Combine(dir, ".lanmac_upd_probe_" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            File.WriteAllBytes(probe, new byte[] { 0x4C });
            File.Delete(probe);
        }
        catch (Exception ex)
        {
            throw new WinUpdateException("没有权限写入「" + dir + "」。请将 LanMacPro.exe 移到桌面或用户目录，或以管理员身份运行后再更新。", ex);
        }
    }

    // Downloads, verifies exact byte length + SHA-256, validates Zip-Slip, extracts LanMacPro.exe,
    // verifies x64 PE header & embedded version == release.Version > CurrentVersion.
    public string DownloadAndStage(WinRelease release, Action<double, string> onProgress)
    {
        if (release == null) throw new WinUpdateException("缺少更新包信息。");
        EnsureTargetDirectoryWritable();

        string updateDir = Path.Combine(DataRootDir, "Update");
        Directory.CreateDirectory(updateDir);
        string zipPath = Path.Combine(updateDir, "update.zip");
        string extractDir = Path.Combine(updateDir, "stage_" + Guid.NewGuid().ToString("N"));
        string stagedExe = Path.Combine(updateDir, "LanMacPro.new.exe");

        try { if (File.Exists(zipPath)) File.Delete(zipPath); } catch { }
        try { if (File.Exists(stagedExe)) File.Delete(stagedExe); } catch { }

        try
        {
            if (onProgress != null) onProgress(0.0, "正在连接下载...");
            DownloadAndVerifyHash(release, zipPath, onProgress);

            if (onProgress != null) onProgress(1.0, "正在解压并校验...");
            Directory.CreateDirectory(extractDir);
            string extractedExe = UnpackSafeExe(zipPath, extractDir);

            VerifyPeX64(extractedExe);
            AppVersion newVer;
            if (!TryReadExeVersion(extractedExe, out newVer) || newVer != release.Version || newVer <= CurrentVersion)
                throw new WinUpdateException("安装包的版本号和发布的不一致，没有安装。");

            if (File.Exists(stagedExe)) File.Delete(stagedExe);
            File.Move(extractedExe, stagedExe);
            return stagedExe;
        }
        finally
        {
            try { if (Directory.Exists(extractDir)) Directory.Delete(extractDir, true); } catch { }
            try { if (File.Exists(zipPath)) File.Delete(zipPath); } catch { }
        }
    }

    private void DownloadAndVerifyHash(WinRelease release, string destZip, Action<double, string> onProgress)
    {
        ConfigureTls();
        Uri initUri = new Uri(release.Url);
        if (!IsTrustedReleaseUrl(initUri, AllowLocalTestUrls))
            throw new WinUpdateException("更新包下载地址不受信任，已拒绝安装。");

        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(initUri);
        req.Method = "GET";
        req.AllowAutoRedirect = true;
        req.Timeout = 30000;
        req.ReadWriteTimeout = 60000;
        req.UserAgent = "LanMacPro/" + CurrentVersion;
        req.CachePolicy = new System.Net.Cache.RequestCachePolicy(System.Net.Cache.RequestCacheLevel.Reload);

        long totalRead = 0;
        string actualHash;
        try
        {
            using (var resp = (HttpWebResponse)req.GetResponse())
            {
                if (resp.StatusCode != HttpStatusCode.OK)
                    throw new WinUpdateException("安装包下载失败（HTTP " + (int)resp.StatusCode + "），请稍后再试。");
                if (resp.ResponseUri != null && !IsTrustedReleaseUrl(resp.ResponseUri, AllowLocalTestUrls))
                    throw new WinUpdateException("下载跳转到了不受信任的地址，已中止安装。");

                using (Stream netStream = resp.GetResponseStream())
                using (FileStream fs = new FileStream(destZip, FileMode.Create, FileAccess.Write, FileShare.None))
                using (SHA256 sha = SHA256.Create())
                {
                    if (netStream == null) throw new WinUpdateException("安装包下载流为空，请重试。");
                    byte[] buf = new byte[65536];
                    int n;
                    long lastReportTick = 0;
                    while ((n = netStream.Read(buf, 0, buf.Length)) > 0)
                    {
                        totalRead += n;
                        if (totalRead > release.Size)
                            throw new WinUpdateException("安装包大小超出预期，已中止安装。");
                        fs.Write(buf, 0, n);
                        sha.TransformBlock(buf, 0, n, null, 0);

                        long nowTick = Stopwatch.GetTimestamp();
                        if (onProgress != null && (nowTick - lastReportTick > Stopwatch.Frequency / 10 || totalRead == release.Size))
                        {
                            lastReportTick = nowTick;
                            double frac = release.Size > 0 ? Math.Min(1.0, (double)totalRead / release.Size) : 0.0;
                            onProgress(frac, string.Format("⬇ {0}%", (int)Math.Round(frac * 100.0)));
                        }
                    }
                    sha.TransformFinalBlock(new byte[0], 0, 0);
                    actualHash = ToLowerHex(sha.Hash);
                }
            }
        }
        catch (WinUpdateException) { throw; }
        catch (Exception ex)
        {
            throw new WinUpdateException("安装包下载失败，请检查网络后重试。", ex);
        }

        if (totalRead != release.Size || !string.Equals(actualHash, release.Sha256, StringComparison.Ordinal))
            throw new WinUpdateException("安装包校验未通过（可能未下载完整或已被篡改），没有安装。");
    }

    private static string UnpackSafeExe(string zipPath, string extractDir)
    {
        string fullRoot = Path.GetFullPath(extractDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
        string foundExePath = null;
        int exeCount = 0;

        try
        {
            using (ZipArchive archive = ZipFile.OpenRead(zipPath))
            {
                if (archive.Entries.Count == 0 || archive.Entries.Count > 256)
                    throw new WinUpdateException("安装包内容异常，没有安装。");

                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    string rawName = entry.FullName ?? "";
                    if (string.IsNullOrEmpty(rawName)) continue;
                    // Strict Zip-Slip validation on every entry in the archive
                    if (rawName.StartsWith("/") || rawName.StartsWith("\\") || rawName.IndexOf(':') >= 0 || rawName.IndexOf('\0') >= 0)
                        throw new WinUpdateException("安装包包含非法路径，已拒绝安装。");
                    string normalized = rawName.Replace('/', Path.DirectorySeparatorChar);
                    string[] segs = normalized.Split(new char[] { Path.DirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries);
                    for (int i = 0; i < segs.Length; i++)
                    {
                        if (segs[i] == "." || segs[i] == "..")
                            throw new WinUpdateException("安装包包含路径穿越条目，已拒绝安装。");
                    }
                    string candidateDest = Path.GetFullPath(Path.Combine(extractDir, normalized));
                    if (!candidateDest.StartsWith(fullRoot, StringComparison.OrdinalIgnoreCase))
                        throw new WinUpdateException("安装包包含越界路径，已拒绝安装。");

                    if (string.Equals(rawName, ExeEntryName, StringComparison.OrdinalIgnoreCase))
                    {
                        exeCount++;
                        if (exeCount > 1)
                            throw new WinUpdateException("安装包内包含重复程序文件，已拒绝安装。");
                        if (entry.Length < 4096 || entry.Length > WinRelease.MaxPackageBytes)
                            throw new WinUpdateException("安装包内程序文件大小异常，没有安装。");
                        entry.ExtractToFile(candidateDest, true);
                        foundExePath = candidateDest;
                    }
                }
            }
        }
        catch (WinUpdateException) { throw; }
        catch (Exception ex)
        {
            throw new WinUpdateException("解压安装包时出错，请稍后再试。", ex);
        }

        if (exeCount != 1 || string.IsNullOrEmpty(foundExePath) || !File.Exists(foundExePath))
            throw new WinUpdateException("安装包里缺少 " + ExeEntryName + "，没有安装。");

        return foundExePath;
    }

    private static void VerifyPeX64(string exePath)
    {
        try
        {
            using (FileStream fs = File.OpenRead(exePath))
            using (BinaryReader br = new BinaryReader(fs))
            {
                if (fs.Length < 128) throw new WinUpdateException("新程序文件已损坏，没有安装。");
                if (br.ReadByte() != (byte)'M' || br.ReadByte() != (byte)'Z')
                    throw new WinUpdateException("新程序不是有效的 Windows 可执行文件，没有安装。");
                fs.Seek(0x3C, SeekOrigin.Begin);
                int peOffset = br.ReadInt32();
                if (peOffset < 0x40 || peOffset + 6 > fs.Length)
                    throw new WinUpdateException("新程序文件头损坏，没有安装。");
                fs.Seek(peOffset, SeekOrigin.Begin);
                uint sig = br.ReadUInt32();
                ushort machine = br.ReadUInt16();
                // 0x00004550 = "PE\0\0"; 0x8664 = AMD64 (x64)
                if (sig != 0x00004550u || machine != 0x8664)
                    throw new WinUpdateException("新程序架构不匹配（需要 x64），没有安装。");
            }
        }
        catch (WinUpdateException) { throw; }
        catch (Exception ex)
        {
            throw new WinUpdateException("校验新程序文件失败，没有安装。", ex);
        }
    }

    // Preserves private EasyTier credentials from a personal pre-configured EXE across public GitHub updates:
    // ResolveMeshIdentity() reads %LOCALAPPDATA%\LanMac\mesh.conf before embedded resources.
    public bool ExportEmbeddedMeshIfNeeded(Assembly asm = null)
    {
        string confPath = Path.Combine(DataRootDir, "mesh.conf");
        try
        {
            if (File.Exists(confPath) && new FileInfo(confPath).Length > 0)
                return false;
            Assembly targetAsm = asm ?? Assembly.GetExecutingAssembly();
            using (Stream ms = targetAsm.GetManifestResourceStream(MeshResourceName))
            {
                if (ms == null) return false;
                Directory.CreateDirectory(DataRootDir);
                string tmp = confPath + ".tmp";
                using (FileStream fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    ms.CopyTo(fs);
                    fs.Flush(true);
                }
                if (File.Exists(confPath)) File.Delete(confPath);
                File.Move(tmp, confPath);
                return true;
            }
        }
        catch (Exception ex)
        {
            throw new WinUpdateException("无法保存当前私有组网配置，已取消自动更新以免丢失连接。", ex);
        }
    }

    // Generates a hidden UTF-8-with-BOM PowerShell 5.1 watchdog script that:
    //   1. Waits for the old PID to exit
    //   2. Backs up TargetExePath -> <DataRootDir>\Previous\LanMacPro.exe
    //   3. Atomically swaps stagedExe into TargetExePath (same-directory rename, cross-drive safe)
    //   4. Launches TargetExePath and verifies it stays running for verifySeconds (default 8s), trying twice
    //   5. If the new EXE crashes within verifySeconds on both attempts, restores the backup and relaunches it!
    public string PrepareSwapScript(int currentPid, string stagedExe, string[] originalArgs, int verifySeconds = 8)
    {
        if (string.IsNullOrEmpty(stagedExe) || !File.Exists(stagedExe))
            throw new WinUpdateException("找不到待安装的更新文件。");

        string updateDir = Path.Combine(DataRootDir, "Update");
        string prevDir = Path.Combine(DataRootDir, "Previous");
        Directory.CreateDirectory(updateDir);
        Directory.CreateDirectory(prevDir);

        string backupExe = Path.Combine(prevDir, Path.GetFileName(TargetExePath));
        string scriptPath = Path.Combine(updateDir, "apply_update.ps1");
        string logPath = Path.Combine(updateDir, "last_update.log");

        var argsBuilder = new StringBuilder();
        argsBuilder.Append("@(");
        if (originalArgs != null)
        {
            for (int i = 0; i < originalArgs.Length; i++)
            {
                if (i > 0) argsBuilder.Append(", ");
                argsBuilder.Append(PsQuote(originalArgs[i] ?? ""));
            }
        }
        argsBuilder.Append(")");

        var sb = new StringBuilder();
        sb.AppendLine("$ErrorActionPreference = 'Stop'");
        sb.AppendLine("$oldPid = " + currentPid.ToString(CultureInfo.InvariantCulture));
        sb.AppendLine("$targetExe = " + PsQuote(TargetExePath));
        sb.AppendLine("$stagedExe = " + PsQuote(stagedExe));
        sb.AppendLine("$backupExe = " + PsQuote(backupExe));
        sb.AppendLine("$logFile = " + PsQuote(logPath));
        sb.AppendLine("$verifySec = " + Math.Max(1, verifySeconds).ToString(CultureInfo.InvariantCulture));
        sb.AppendLine("$launchArgs = " + argsBuilder.ToString());
        sb.AppendLine("$scriptSelf = $MyInvocation.MyCommand.Path");
        sb.AppendLine();
        sb.AppendLine("function Write-Log([string]$m) {");
        sb.AppendLine("    try { Add-Content -LiteralPath $logFile -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch { }");
        sb.AppendLine("}");
        sb.AppendLine();
        sb.AppendLine("function Build-ArgLine([string[]]$arr) {");
        sb.AppendLine("    if ($null -eq $arr -or $arr.Count -eq 0) { return '' }");
        sb.AppendLine("    $parts = @()");
        sb.AppendLine("    foreach ($a in $arr) {");
        sb.AppendLine("        if ($a -match '[\\s\"]' -or $a.Length -eq 0) { $parts += ('\"' + ($a -replace '\"', '\\\"') + '\"') }");
        sb.AppendLine("        else { $parts += $a }");
        sb.AppendLine("    }");
        sb.AppendLine("    return ($parts -join ' ')");
        sb.AppendLine("}");
        sb.AppendLine();
        sb.AppendLine("function Start-AndVerify([string]$exe, [string[]]$arr, [int]$holdSec) {");
        sb.AppendLine("    try {");
        sb.AppendLine("        $psi = New-Object System.Diagnostics.ProcessStartInfo");
        sb.AppendLine("        $psi.FileName = $exe");
        sb.AppendLine("        $psi.WorkingDirectory = Split-Path -Parent $exe");
        sb.AppendLine("        $psi.UseShellExecute = $false");
        sb.AppendLine("        $psi.Arguments = Build-ArgLine $arr");
        sb.AppendLine("        $p = [System.Diagnostics.Process]::Start($psi)");
        sb.AppendLine("        if ($null -eq $p) { return $false }");
        sb.AppendLine("        $deadline = (Get-Date).AddSeconds($holdSec)");
        sb.AppendLine("        while ((Get-Date) -lt $deadline) {");
        sb.AppendLine("            Start-Sleep -Milliseconds 200");
        sb.AppendLine("            if ($p.HasExited) { Write-Log ('Process exited early with code ' + $p.ExitCode); return $false }");
        sb.AppendLine("        }");
        sb.AppendLine("        return (-not $p.HasExited)");
        sb.AppendLine("    } catch {");
        sb.AppendLine("        Write-Log ('Start failed: ' + $_.Exception.Message)");
        sb.AppendLine("        return $false");
        sb.AppendLine("    }");
        sb.AppendLine("}");
        sb.AppendLine();
        sb.AppendLine("try {");
        sb.AppendLine("    Write-Log ('Waiting for old PID ' + $oldPid)");
        sb.AppendLine("    for ($i = 0; $i -lt 200; $i++) {");
        sb.AppendLine("        $oldProc = Get-Process -Id $oldPid -ErrorAction SilentlyContinue");
        sb.AppendLine("        if ($null -eq $oldProc) { break }");
        sb.AppendLine("        Start-Sleep -Milliseconds 100");
        sb.AppendLine("    }");
        sb.AppendLine("    Start-Sleep -Milliseconds 250");
        sb.AppendLine();
        sb.AppendLine("    $prevDir = Split-Path -Parent $backupExe");
        sb.AppendLine("    if (-not (Test-Path -LiteralPath $prevDir)) { New-Item -ItemType Directory -Force -Path $prevDir | Out-Null }");
        sb.AppendLine();
        sb.AppendLine("    $oldTmp = $targetExe + '.old'");
        sb.AppendLine("    $newTmp = $targetExe + '.new'");
        sb.AppendLine("    $swapped = $false");
        sb.AppendLine("    for ($attempt = 0; $attempt -lt 25; $attempt++) {");
        sb.AppendLine("        try {");
        sb.AppendLine("            if (Test-Path -LiteralPath $oldTmp) { Remove-Item -LiteralPath $oldTmp -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("            if (Test-Path -LiteralPath $newTmp) { Remove-Item -LiteralPath $newTmp -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("            if (Test-Path -LiteralPath $targetExe) {");
        sb.AppendLine("                Copy-Item -LiteralPath $targetExe -Destination ($backupExe + '.tmp') -Force");
        sb.AppendLine("                Move-Item -LiteralPath ($backupExe + '.tmp') -Destination $backupExe -Force");
        sb.AppendLine("                Copy-Item -LiteralPath $stagedExe -Destination $newTmp -Force");
        sb.AppendLine("                Move-Item -LiteralPath $targetExe -Destination $oldTmp -Force");
        sb.AppendLine("                try {");
        sb.AppendLine("                    Move-Item -LiteralPath $newTmp -Destination $targetExe -Force");
        sb.AppendLine("                } catch {");
        sb.AppendLine("                    if (Test-Path -LiteralPath $oldTmp) { Move-Item -LiteralPath $oldTmp -Destination $targetExe -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("                    throw");
        sb.AppendLine("                }");
        sb.AppendLine("                Remove-Item -LiteralPath $oldTmp -Force -ErrorAction SilentlyContinue");
        sb.AppendLine("            } else {");
        sb.AppendLine("                Copy-Item -LiteralPath $stagedExe -Destination $newTmp -Force");
        sb.AppendLine("                Move-Item -LiteralPath $newTmp -Destination $targetExe -Force");
        sb.AppendLine("            }");
        sb.AppendLine("            Remove-Item -LiteralPath $stagedExe -Force -ErrorAction SilentlyContinue");
        sb.AppendLine("            try { Unblock-File -LiteralPath $targetExe -ErrorAction SilentlyContinue } catch { }");
        sb.AppendLine("            $swapped = $true");
        sb.AppendLine("            break");
        sb.AppendLine("        } catch {");
        sb.AppendLine("            Write-Log ('Swap retry ' + $attempt + ': ' + $_.Exception.Message)");
        sb.AppendLine("            Start-Sleep -Milliseconds 200");
        sb.AppendLine("        }");
        sb.AppendLine("    }");
        sb.AppendLine("    if (-not $swapped) {");
        sb.AppendLine("        Write-Log 'Swap failed after retries; relaunching existing exe'");
        sb.AppendLine("        Start-AndVerify $targetExe $launchArgs 1 | Out-Null");
        sb.AppendLine("        exit 1");
        sb.AppendLine("    }");
        sb.AppendLine();
        sb.AppendLine("    Write-Log 'Swapped binary; verifying new version launch'");
        sb.AppendLine("    if (Start-AndVerify $targetExe $launchArgs $verifySec) { Write-Log 'Update succeeded'; exit 0 }");
        sb.AppendLine("    Write-Log 'First launch failed; retrying once'");
        sb.AppendLine("    if (Start-AndVerify $targetExe $launchArgs $verifySec) { Write-Log 'Update succeeded on retry'; exit 0 }");
        sb.AppendLine();
        sb.AppendLine("    if (Test-Path -LiteralPath $backupExe) {");
        sb.AppendLine("        Write-Log 'New version crashed twice; rolling back to Previous backup'");
        sb.AppendLine("        $failedTmp = $targetExe + '.failed'");
        sb.AppendLine("        $restoreTmp = $targetExe + '.restoring'");
        sb.AppendLine("        for ($r = 0; $r -lt 15; $r++) {");
        sb.AppendLine("            try {");
        sb.AppendLine("                if (Test-Path -LiteralPath $failedTmp) { Remove-Item -LiteralPath $failedTmp -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("                if (Test-Path -LiteralPath $restoreTmp) { Remove-Item -LiteralPath $restoreTmp -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("                Copy-Item -LiteralPath $backupExe -Destination $restoreTmp -Force");
        sb.AppendLine("                if (Test-Path -LiteralPath $targetExe) { Move-Item -LiteralPath $targetExe -Destination $failedTmp -Force }");
        sb.AppendLine("                try {");
        sb.AppendLine("                    Move-Item -LiteralPath $restoreTmp -Destination $targetExe -Force");
        sb.AppendLine("                } catch {");
        sb.AppendLine("                    if (Test-Path -LiteralPath $failedTmp) { Move-Item -LiteralPath $failedTmp -Destination $targetExe -Force -ErrorAction SilentlyContinue }");
        sb.AppendLine("                    throw");
        sb.AppendLine("                }");
        sb.AppendLine("                Remove-Item -LiteralPath $failedTmp -Force -ErrorAction SilentlyContinue");
        sb.AppendLine("                break");
        sb.AppendLine("            } catch {");
        sb.AppendLine("                Start-Sleep -Milliseconds 200");
        sb.AppendLine("            }");
        sb.AppendLine("        }");
        sb.AppendLine("        Start-AndVerify $targetExe $launchArgs 2 | Out-Null");
        sb.AppendLine("        Write-Log 'Rollback completed'");
        sb.AppendLine("    }");
        sb.AppendLine("} finally {");
        sb.AppendLine("    try { if ($scriptSelf -and (Test-Path -LiteralPath $scriptSelf)) { Remove-Item -LiteralPath $scriptSelf -Force -ErrorAction SilentlyContinue } } catch { }");
        sb.AppendLine("}");

        // UTF-8 with BOM ensures Windows PowerShell 5.1 parses Chinese/Unicode paths faithfully.
        File.WriteAllText(scriptPath, sb.ToString(), new UTF8Encoding(true));
        return scriptPath;
    }

    public static void StartSwapScript(string scriptPath)
    {
        if (string.IsNullOrEmpty(scriptPath) || !File.Exists(scriptPath))
            throw new WinUpdateException("找不到更新替换脚本。");
        string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(psExe)) psExe = "powershell.exe";
        var psi = new ProcessStartInfo
        {
            FileName = psExe,
            Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + scriptPath + "\"",
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden
        };
        Process.Start(psi);
    }

    private static string PsQuote(string s)
    {
        return "'" + (s ?? "").Replace("'", "''") + "'";
    }

    private static string ToLowerHex(byte[] bytes)
    {
        var sb = new StringBuilder(bytes.Length * 2);
        for (int i = 0; i < bytes.Length; i++) sb.Append(bytes[i].ToString("x2"));
        return sb.ToString();
    }
}
