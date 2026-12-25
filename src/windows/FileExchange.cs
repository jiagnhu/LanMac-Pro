using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// FileExchange.cs - v5.0.2 Wire-Compatible File & Image Clipboard Sync + Drag-and-Drop File Transfer
// Exact wire compatibility with src/macos/FileExchange.swift (PKT_FILE = 0x32, PKT_DROP = 0x34).
// Only active on encrypted v5.0+ connections.
internal sealed class FileOffer
{
    public const int MaxItems = 20000;
    public const int MaxListBytes = 4000000;

    public sealed class Item
    {
        public string Path = "";
        public long Size = 0;
        public ushort Mode = 0x1A4; // 0o644
        public bool Folder = false;
        public string Link = null;
    }

    public string Purpose = "clipboard"; // "clipboard", "picture", "drop"
    public List<Item> Items = new List<Item>();

    public long Total
    {
        get
        {
            long sum = 0;
            for (int i = 0; i < Items.Count; i++) sum += Items[i].Size;
            return sum;
        }
    }

    public string Title
    {
        get
        {
            if (Purpose == "picture") return "图片";
            List<Item> top = new List<Item>();
            for (int i = 0; i < Items.Count; i++)
                if (Items[i].Path.IndexOf('/') < 0) top.Add(Items[i]);
            if (top.Count == 1) return "「" + top[0].Path + "」";
            return top.Count + " 个项目";
        }
    }

    public bool IsSafe
    {
        get
        {
            if (Purpose != "clipboard" && Purpose != "picture" && Purpose != "drop") return false;
            if (Items == null || Items.Count < 1 || Items.Count > MaxItems) return false;
            long sum = 0;
            HashSet<string> folders = new HashSet<string>(StringComparer.Ordinal);
            HashSet<string> seenLower = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < Items.Count; i++)
            {
                Item item = Items[i];
                if (item == null) return false;
                string[] parts = SplitSafeParts(item.Path);
                if (parts == null) return false;
                if (parts.Length > 1)
                {
                    string parent = string.Join("/", parts, 0, parts.Length - 1);
                    if (!folders.Contains(parent)) return false;
                }
                if (!seenLower.Add(item.Path)) return false;
                if (item.Size < 0) return false;
                if (item.Folder && item.Link != null) return false;
                if (item.Size != 0 && (item.Folder || item.Link != null)) return false;
                if (item.Link != null && !StaysInside(item.Link, item.Path)) return false;
                if (long.MaxValue - sum < item.Size) return false;
                sum += item.Size;
                if (item.Folder) folders.Add(item.Path);
            }
            return true;
        }
    }

    private static readonly HashSet<string> ReservedWinNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };

    // Macs allow names that are impossible here, or that differ only in case. Those are
    // changed instead of refusing everything. IsSafe still has the last word.
    public void UseLocalNames()
    {
        var folders = new Dictionary<string, string>(StringComparer.Ordinal); // as offered, and here
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (Item item in Items)
        {
            int last = item.Path.LastIndexOf('/');
            string parent = "", offered = item.Path, name = offered.Substring(last + 1);
            if (name == "" || name == "." || name == "..") return;
            if (last >= 0)
            {
                if (!folders.TryGetValue(offered.Substring(0, last), out parent)) return;
                parent += "/";
            }
            string first = LocalName(name), place = parent + first;
            for (int n = 2; !used.Add(place); n++) place = parent + Path.GetFileNameWithoutExtension(first) + " " + n + Path.GetExtension(first);
            if (item.Folder) folders[offered] = place;
            item.Path = place;
        }
    }
    public static string LocalName(string name)
    {
        StringBuilder s = new StringBuilder();
        foreach (char c in name) s.Append(c < 32 || "<>:\"/\\|?*".IndexOf(c) >= 0 ? '_' : c);
        try { s = new StringBuilder(s.ToString().Normalize()); } catch (ArgumentException) { }
        string clean = s.ToString().TrimEnd('.', ' ');
        if (clean.Length == 0) return "_";
        return ReservedWinNames.Contains(clean.Split('.')[0].TrimEnd(' ')) ? "_" + clean : clean;
    }

    public static string[] SplitSafeParts(string path)
    {
        if (string.IsNullOrEmpty(path) || Encoding.UTF8.GetByteCount(path) > 2048) return null;
        string[] parts = path.Split('/');
        if (parts.Length < 1 || parts.Length > 64) return null;
        for (int i = 0; i < parts.Length; i++)
        {
            string seg = parts[i];
            if (string.IsNullOrEmpty(seg) || seg == "." || seg == "..") return null;
            if (Encoding.UTF8.GetByteCount(seg) > 255) return null;
            if (seg.EndsWith(".") || seg.EndsWith(" ")) return null;
            for (int c = 0; c < seg.Length; c++)
            {
                char ch = seg[c];
                if (ch < 0x20 || ch == '\\' || ch == ':' || ch == '*' || ch == '?' || ch == '"' || ch == '<' || ch == '>' || ch == '|')
                    return null;
            }
            string baseName = seg;
            int dot = seg.IndexOf('.');
            if (dot > 0) baseName = seg.Substring(0, dot);
            if (ReservedWinNames.Contains(baseName)) return null;
        }
        return parts;
    }

    public static bool StaysInside(string link, string atPath)
    {
        if (string.IsNullOrEmpty(link) || link.StartsWith("/") || link.IndexOf('\0') >= 0 || link.IndexOf('\\') >= 0) return false;
        string[] parts = SplitSafeParts(atPath);
        if (parts == null) return false;
        int depth = parts.Length - 1;
        bool named = false;
        string[] steps = link.Split('/');
        for (int i = 0; i < steps.Length; i++)
        {
            string step = steps[i];
            if (step.Length == 0 || step == ".") continue;
            if (step == ".." && named) return false;
            if (step != "..") named = true;
            depth += (step == "..") ? -1 : 1;
            if (depth < 1) return false;
        }
        return true;
    }

    // Strict RFC 8259 JSON serializer matching Swift Codable FileOffer exactly
    public byte[] ToJsonBytes()
    {
        StringBuilder sb = new StringBuilder(256 + Items.Count * 64);
        sb.Append("{\"purpose\":");
        AppendJsonString(sb, Purpose);
        sb.Append(",\"items\":[");
        for (int i = 0; i < Items.Count; i++)
        {
            if (i > 0) sb.Append(',');
            Item it = Items[i];
            sb.Append("{\"path\":");
            AppendJsonString(sb, it.Path);
            sb.Append(",\"size\":");
            sb.Append(it.Size.ToString(CultureInfo.InvariantCulture));
            sb.Append(",\"mode\":");
            sb.Append(it.Mode.ToString(CultureInfo.InvariantCulture));
            sb.Append(",\"folder\":");
            sb.Append(it.Folder ? "true" : "false");
            if (it.Link != null)
            {
                sb.Append(",\"link\":");
                AppendJsonString(sb, it.Link);
            }
            sb.Append('}');
        }
        sb.Append("]}");
        return Encoding.UTF8.GetBytes(sb.ToString());
    }

    public static FileOffer FromJsonBytes(byte[] data)
    {
        if (data == null || data.Length == 0 || data.Length > MaxListBytes) return null;
        try
        {
            string json = Encoding.UTF8.GetString(data);
            var parser = new SimpleJsonParser(json);
            object rootObj = parser.ParseValue();
            parser.SkipWs();
            if (!parser.AtEnd) return null;
            var root = rootObj as Dictionary<string, object>;
            if (root == null) return null;
            object pObj, itemsObj;
            if (!root.TryGetValue("purpose", out pObj) || !(pObj is string)) return null;
            if (!root.TryGetValue("items", out itemsObj) || !(itemsObj is List<object>)) return null;
            var rawItems = (List<object>)itemsObj;
            var offer = new FileOffer { Purpose = (string)pObj, Items = new List<Item>(rawItems.Count) };
            for (int i = 0; i < rawItems.Count; i++)
            {
                var dict = rawItems[i] as Dictionary<string, object>;
                if (dict == null) return null;
                object vPath;
                if (!dict.TryGetValue("path", out vPath) || !(vPath is string)) return null;
                var item = new Item { Path = (string)vPath };
                object v;
                if (dict.TryGetValue("size", out v) && v is long) item.Size = (long)v;
                if (dict.TryGetValue("mode", out v) && v is long)
                {
                    long mv = (long)v;
                    if (mv < 0 || mv > 65535) return null;
                    item.Mode = (ushort)mv;
                }
                if (dict.TryGetValue("folder", out v) && v is bool) item.Folder = (bool)v;
                if (dict.TryGetValue("link", out v))
                {
                    if (v is string) item.Link = (string)v;
                    else if (v != null) return null;
                }
                offer.Items.Add(item);
            }
            return offer;
        }
        catch { return null; }
    }

    private static void AppendJsonString(StringBuilder sb, string s)
    {
        sb.Append('"');
        if (s != null)
        {
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                switch (c)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\b': sb.Append("\\b"); break;
                    case '\f': sb.Append("\\f"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (c < 0x20) sb.AppendFormat(CultureInfo.InvariantCulture, "\\u{0:x4}", (int)c);
                        else sb.Append(c);
                        break;
                }
            }
        }
        sb.Append('"');
    }

    private sealed class SimpleJsonParser
    {
        private readonly string _s;
        private int _i = 0;
        public SimpleJsonParser(string s) { _s = s ?? ""; }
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
            if (c == '-' || (c >= '0' && c <= '9')) return ParseInt64();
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
            _i++; // '{'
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
            _i++; // '['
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
            StringBuilder sb = new StringBuilder();
            while (_i < _s.Length)
            {
                char c = _s[_i++];
                if (c == '"') return sb.ToString();
                if (c == '\\')
                {
                    if (_i >= _s.Length) throw new FormatException();
                    char e = _s[_i++];
                    switch (e)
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
                            int hex = int.Parse(_s.Substring(_i, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
                            _i += 4;
                            sb.Append((char)hex);
                            break;
                        default: throw new FormatException();
                    }
                }
                else sb.Append(c);
            }
            throw new FormatException();
        }

        private long ParseInt64()
        {
            int start = _i;
            if (_s[_i] == '-') _i++;
            if (_i >= _s.Length || _s[_i] < '0' || _s[_i] > '9') throw new FormatException();
            while (_i < _s.Length && _s[_i] >= '0' && _s[_i] <= '9') _i++;
            return long.Parse(_s.Substring(start, _i - start), CultureInfo.InvariantCulture);
        }
    }
}

internal sealed class TransferException : Exception
{
    public TransferException(string message) : base(message) { }
}

internal enum FileTransferStateKind { Idle, Ready, Waiting, Sending, Receiving, Finished, Failed }

internal sealed class FileTransferStatus
{
    public FileTransferStateKind Kind = FileTransferStateKind.Idle;
    public string Title = "";
    public long TotalBytes = 0;
    public double Progress = 0.0;
    public string Message = "";
}

internal sealed class FileSource : IDisposable
{
    public readonly FileOffer Offer;
    private readonly List<string> _paths = new List<string>();
    private int _index = 0;
    private long _position = 0;
    private FileStream _stream = null;

    public FileSource(string[] roots, string purpose)
    {
        var items = new List<FileOffer.Item>();
        if (roots == null || roots.Length == 0) throw new TransferException("没有可以传送的文件。");

        HashSet<string> used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < roots.Length; i++)
        {
            string root = roots[i];
            if (string.IsNullOrEmpty(root)) continue;
            string clean = root.TrimEnd('\\', '/');
            string baseName = Path.GetFileName(clean);
            if (string.IsNullOrEmpty(baseName)) continue;
            string name = baseName;
            int n = 2;
            while (!used.Add(name))
            {
                string stem = Path.GetFileNameWithoutExtension(baseName);
                string ext = Path.GetExtension(baseName);
                name = stem + " " + n + ext;
                n++;
            }
            AddEntry(clean, name, items);
        }

        if (items.Count == 0) throw new TransferException("没有可以传送的文件。");
        Offer = new FileOffer { Purpose = purpose, Items = items };
    }

    private void AddEntry(string fullPath, string relPath, List<FileOffer.Item> items)
    {
        if (items.Count >= FileOffer.MaxItems)
            throw new TransferException("文件太多，一次最多 " + FileOffer.MaxItems + " 个。");

        FileAttributes attr;
        try { attr = File.GetAttributes(fullPath); }
        catch { return; }

        // Never follow NTFS reparse points / junctions outside the dropped tree
        if ((attr & FileAttributes.ReparsePoint) != 0) return;

        if ((attr & FileAttributes.Directory) != 0)
        {
            items.Add(new FileOffer.Item { Path = relPath, Size = 0, Mode = 0x1ED, Folder = true }); // 0o755
            _paths.Add(fullPath);
            string[] children;
            try { children = Directory.GetFileSystemEntries(fullPath); }
            catch { return; }
            Array.Sort(children, StringComparer.Ordinal);
            for (int i = 0; i < children.Length; i++)
            {
                string child = children[i];
                string cname = Path.GetFileName(child);
                if (!string.IsNullOrEmpty(cname)) AddEntry(child, relPath + "/" + cname, items);
            }
        }
        else
        {
            FileInfo fi = new FileInfo(fullPath);
            if (!fi.Exists) return;
            items.Add(new FileOffer.Item { Path = relPath, Size = fi.Length, Mode = 0x1A4, Folder = false }); // 0o644
            _paths.Add(fullPath);
        }
    }

    public void Rewind()
    {
        CloseStream();
        _index = 0;
        _position = 0;
    }

    public bool Next(int limit, out int fileIndex, out byte[] chunk)
    {
        fileIndex = 0; chunk = null;
        while (_index < Offer.Items.Count)
        {
            FileOffer.Item item = Offer.Items[_index];
            if (item.Folder || item.Link != null || _position == item.Size)
            {
                CloseStream();
                _index++;
                _position = 0;
                continue;
            }
            if (_stream == null)
            {
                _stream = new FileStream(_paths[_index], FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            }
            int want = (int)Math.Min((long)limit, item.Size - _position);
            byte[] buf = new byte[want];
            int got = 0;
            while (got < want)
            {
                int r = _stream.Read(buf, got, want - got);
                if (r <= 0) throw new TransferException("「" + item.Path + "」在传送时发生了变化。");
                got += r;
            }
            _position += want;
            fileIndex = _index;
            chunk = buf;
            return true;
        }
        return false;
    }

    private void CloseStream()
    {
        if (_stream != null) { try { _stream.Dispose(); } catch { } _stream = null; }
    }

    public void Dispose() { CloseStream(); }
}

internal sealed class FileSink : IDisposable
{
    public readonly FileOffer Offer;
    public readonly string Folder;
    public long Received { get; private set; }

    private int _index = 0;
    private long _position = 0;
    private FileStream _stream = null;

    public FileSink(FileOffer offer, string folder)
    {
        if (offer == null || !offer.IsSafe) throw new TransferException("对方发来的文件清单不正确。");
        Offer = offer;
        Folder = folder;
        Directory.CreateDirectory(folder);
        try
        {
            string root = Path.GetPathRoot(Path.GetFullPath(folder));
            if (!string.IsNullOrEmpty(root))
            {
                long free = new DriveInfo(root).AvailableFreeSpace;
                if (offer.Total >= Math.Max(0L, free - 1000000000L))
                {
                    Discard();
                    throw new TransferException("磁盘空间不够。");
                }
            }
        }
        catch (TransferException) { throw; }
        catch { }

        try { Advance(); }
        catch { Discard(); throw; }
    }

    public void Write(int fileIndex, byte[] data, int offset, int count)
    {
        if (fileIndex != _index || _index >= Offer.Items.Count || _stream == null || count <= 0 || _position + count > Offer.Items[_index].Size)
            throw new TransferException("收到的文件内容不完整。");
        _stream.Write(data, offset, count);
        _position += count;
        Received += count;
        if (_position == Offer.Items[_index].Size) Advance();
    }

    private void Advance()
    {
        if (_stream != null) { _stream.Dispose(); _stream = null; _index++; }
        _position = 0;
        while (_index < Offer.Items.Count)
        {
            FileOffer.Item item = Offer.Items[_index];
            string full = FullPath(item);
            if (item.Folder)
            {
                if (Directory.Exists(full) || File.Exists(full)) throw new TransferException("无法创建「" + item.Path + "」。");
                Directory.CreateDirectory(full);
            }
            else if (item.Link == null)
            {
                _stream = new FileStream(full, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                if (item.Size > 0) return;
                _stream.Dispose();
                _stream = null;
            }
            _index++;
        }
    }

    private string FullPath(FileOffer.Item item)
    {
        return Path.Combine(Folder, item.Path.Replace('/', Path.DirectorySeparatorChar));
    }

    public string[] Finish()
    {
        if (_index != Offer.Items.Count || Received != Offer.Total)
            throw new TransferException("收到的文件内容不完整。");

        List<string> top = new List<string>();
        for (int i = 0; i < Offer.Items.Count; i++)
        {
            FileOffer.Item item = Offer.Items[i];
            if (item.Link == null && item.Path.IndexOf('/') < 0)
                top.Add(FullPath(item));
        }
        return top.ToArray();
    }

    public void Discard()
    {
        if (_stream != null) { try { _stream.Dispose(); } catch { } _stream = null; }
        try { if (Directory.Exists(Folder)) Directory.Delete(Folder, true); } catch { }
    }

    public void Dispose()
    {
        if (_stream != null) { try { _stream.Dispose(); } catch { } _stream = null; }
    }
}

// Both directions of one connection, for clipboard (PKT_FILE=0x32) or dropped files (PKT_DROP=0x34).
internal sealed class FileExchange
{
    private const byte KindOffer    = 1;
    private const byte KindRequest  = 2;
    private const byte KindData     = 3;
    private const byte KindEnd      = 4;
    private const byte KindReceived = 5;
    private const byte KindDone     = 6;
    private const byte KindWithdraw = 7;
    private const byte KindRefuse   = 8;

    public static readonly string StoreFolder = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LanMac", "Transfers");

    private static readonly object _arrivingLock = new object();
    private static readonly HashSet<string> _arriving = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

    private static void SetArriving(string folder, bool on)
    {
        string name = Path.GetFileName(folder.TrimEnd('\\', '/'));
        lock (_arrivingLock)
        {
            if (on) _arriving.Add(name);
            else _arriving.Remove(name);
        }
    }

    public static void RemoveOldFiles(string folder = null, int keep = 5)
    {
        string dir = folder ?? StoreFolder;
        if (!Directory.Exists(dir)) return;
        HashSet<string> busy;
        lock (_arrivingLock) { busy = new HashSet<string>(_arriving, StringComparer.OrdinalIgnoreCase); }
        try
        {
            var entries = new List<DirectoryInfo>();
            foreach (string sub in Directory.GetDirectories(dir))
            {
                var di = new DirectoryInfo(sub);
                if (!busy.Contains(di.Name)) entries.Add(di);
            }
            entries.Sort((a, b) => b.LastWriteTimeUtc.CompareTo(a.LastWriteTimeUtc));
            DateTime cutoff = DateTime.UtcNow.AddDays(-1);
            for (int i = 0; i < entries.Count; i++)
            {
                if (i >= keep || entries[i].LastWriteTimeUtc < cutoff)
                {
                    try { entries[i].Delete(true); } catch { }
                }
            }
        }
        catch { }
    }

    private struct InFlight { public long End; public long Before; public double Time; }
    private struct QueuedOffer { public int Serial; public string Purpose; public Func<string[]> Files; }

    private readonly object _qLock = new object();
    private readonly Queue<Action> _workQ = new Queue<Action>();
    private readonly Thread _worker;
    private bool _workerAlive = true;

    private readonly Action<byte[]> _send;
    private readonly string _folder;
    private readonly long _automatic, _widest, _narrowest;
    private readonly int _piece;
    private readonly Func<string, bool> _accepts;
    private readonly Func<string, string[], string> _deliver;
    private readonly Action<FileTransferStatus> _status;

    private uint _lastId = 0;
    private FileSource _source = null;
    private uint _sourceId = 0;
    private bool _sending = false, _sentAll = false;
    private long _sent = 0, _confirmed = 0;
    private readonly List<Action<bool>> _waiters = new List<Action<bool>>();
    private readonly Queue<QueuedOffer> _later = new Queue<QueuedOffer>();

    private long _window = 0;
    private double _quickest = double.PositiveInfinity;
    private readonly List<InFlight> _underWay = new List<InFlight>();

    private readonly object _flagLock = new object();
    private int _newest = 0, _serial = 0, _queuedBytes = 0;
    private bool _undelivered = false;

    private FileOffer _offered = null;
    private uint _offeredId = 0;
    private FileSink _sink = null;
    private bool _closed = false, _failed = false;

    public bool IsDelivering { get { lock (_flagLock) return _undelivered; } }

    public FileExchange(bool slow, Action<byte[]> send, Func<string, string[], string> deliver, Action<FileTransferStatus> status,
                        Func<string, bool> accepts = null, string folder = null, long? automatic = null)
    {
        _send = send;
        _deliver = deliver;
        _status = status ?? (_ => { });
        _accepts = accepts ?? (_ => true);
        _folder = folder ?? StoreFolder;
        _automatic = automatic ?? (slow ? 5000000L : 50000000L);
        _widest = slow ? 65536L : 262144L;
        _piece = slow ? 8192 : 32768;
        _narrowest = slow ? 16384L : 131072L;

        _worker = new Thread(WorkLoop) { IsBackground = true, Name = "LanMacFiles" };
        _worker.Start();
    }

    private void PostWork(Action act)
    {
        lock (_qLock)
        {
            if (!_workerAlive) return;
            _workQ.Enqueue(act);
            Monitor.Pulse(_qLock);
        }
    }

    private void WorkLoop()
    {
        while (true)
        {
            Action act = null;
            lock (_qLock)
            {
                while (_workerAlive && _workQ.Count == 0) Monitor.Wait(_qLock, 250);
                if (_workQ.Count > 0) act = _workQ.Dequeue();
                else if (!_workerAlive) return;
            }
            if (act != null)
            {
                try { act(); } catch { }
            }
        }
    }

    public void Offer(string[] paths, string purpose) { Offer(purpose, () => paths); }

    public void Offer(string purpose, Func<string[]> files)
    {
        int mine;
        lock (_flagLock)
        {
            _newest++;
            _undelivered = true;
            mine = _newest;
        }
        PostWork(() =>
        {
            if (_closed) return;
            if (purpose == "drop" && _source != null)
            {
                _later.Enqueue(new QueuedOffer { Serial = mine, Purpose = purpose, Files = files });
                return;
            }
            CancelSending(true);
            BeginOffer(mine, purpose, files);
        });
    }

    private void BeginOffer(int mine, string purpose, Func<string[]> files)
    {
        _serial = mine;
        _failed = false;
        try
        {
            FileSource src = new FileSource(files(), purpose);
            _lastId = unchecked(_lastId + 1);
            _source = src;
            _sourceId = _lastId;
            byte[] list = src.Offer.ToJsonBytes();
            if (list.Length > FileOffer.MaxListBytes)
                throw new TransferException("文件太多，请先压缩成一个文件再传。");
            PostPacket(KindOffer, _lastId, list);
            if (purpose == "drop") StartSending();
            else if (src.Offer.Total > _automatic)
                EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Ready, Title = src.Offer.Title, TotalBytes = src.Offer.Total });
        }
        catch (Exception ex)
        {
            _failed = true;
            EndSending(false);
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = ex.Message });
        }
    }

    public void Withdraw()
    {
        PostWork(() =>
        {
            bool shown = _source != null && (_sending || _source.Offer.Total > _automatic);
            bool waited = _waiters.Count > 0;
            _failed = false;
            CancelSending(true);
            if (waited) EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = "复制了别的内容，已取消粘贴。" });
            else if (shown) EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
            if (_offered != null && _sink == null)
            {
                PostPacket(KindRefuse, _offeredId, null);
                DropIncoming();
                EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
            }
        });
    }

    public void WhenDelivered(Action<bool> then)
    {
        PostWork(() =>
        {
            if (_closed || _source == null) { then(!_closed && !_failed); return; }
            _waiters.Add(then);
            StartSending();
        });
    }

    private void StartSending()
    {
        if (_source == null || _sending) return;
        _source.Rewind();
        _sending = true;
        _sentAll = false;
        _sent = 0;
        _confirmed = 0;
        _window = _narrowest;
        _quickest = double.PositiveInfinity;
        _underWay.Clear();
        Pump();
    }

    private void Pump()
    {
        if (_source == null || !_sending || _sentAll) return;
        try
        {
            while (_sent - _confirmed < _window)
            {
                int fileIdx; byte[] chunk;
                if (!_source.Next(_piece, out fileIdx, out chunk))
                {
                    _sentAll = true;
                    PostPacket(KindEnd, _sourceId, null);
                    break;
                }
                _sent += chunk.Length;
                _underWay.Add(new InFlight { End = _sent, Before = _confirmed, Time = LanProto.SteadyTime() });
                byte[] body = new byte[4 + chunk.Length];
                body[0] = (byte)((fileIdx >> 24) & 0xFF);
                body[1] = (byte)((fileIdx >> 16) & 0xFF);
                body[2] = (byte)((fileIdx >> 8) & 0xFF);
                body[3] = (byte)(fileIdx & 0xFF);
                Buffer.BlockCopy(chunk, 0, body, 4, chunk.Length);
                PostPacket(KindData, _sourceId, body);
            }
            double prog = _source.Offer.Total == 0 ? 1.0 : (double)_confirmed / _source.Offer.Total;
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Sending, Title = _source.Offer.Title, Progress = prog, TotalBytes = _source.Offer.Total });
        }
        catch (Exception ex)
        {
            CancelSending(true);
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = ex.Message });
        }
    }

    private void CancelSending(bool tell)
    {
        if (_source != null && tell) PostPacket(KindWithdraw, _sourceId, null);
        EndSending(false);
    }

    private void EndSending(bool ok)
    {
        if (_source != null) { _source.Dispose(); _source = null; }
        _sending = false;
        _underWay.Clear();
        lock (_flagLock)
        {
            if (_serial == _newest) _undelivered = false;
        }
        var calls = new List<Action<bool>>(_waiters);
        _waiters.Clear();
        for (int i = 0; i < calls.Count; i++) calls[i](ok);
        if (!_closed && _later.Count > 0)
        {
            var next = _later.Dequeue();
            BeginOffer(next.Serial, next.Purpose, next.Files);
        }
    }

    public void Fetch()
    {
        PostWork(() =>
        {
            if (!_closed && _offered != null && _sink == null) PostPacket(KindRequest, _offeredId, null);
        });
    }

    public void Cancel()
    {
        PostWork(() =>
        {
            _later.Clear();
            if (_sink != null || _offered != null)
            {
                PostPacket(KindRefuse, _offeredId, null);
                DropIncoming();
            }
            if (_sending) CancelSending(true);
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
        });
    }

    private void DropIncoming()
    {
        if (_sink != null)
        {
            string f = _sink.Folder;
            _sink.Discard();
            _sink = null;
            SetArriving(f, false);
        }
        _offered = null;
    }

    public void Close()
    {
        PostWork(() =>
        {
            _closed = true;
            _later.Clear();
            EndSending(false);
            DropIncoming();
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
            lock (_qLock) { _workerAlive = false; Monitor.PulseAll(_qLock); }
        });
    }

    // Returns false if peer floods more than 16 MB of unconsumed packets.
    public bool Handle(byte[] packet)
    {
        if (packet == null || packet.Length < 5) return true;
        byte kind = packet[0];
        if (kind < KindOffer || kind > KindRefuse) return true;
        lock (_flagLock)
        {
            if (_queuedBytes + packet.Length > 16000000) return false;
            _queuedBytes += packet.Length;
        }
        uint id = ((uint)packet[1] << 24) | ((uint)packet[2] << 16) | ((uint)packet[3] << 8) | packet[4];
        byte[] body = new byte[packet.Length - 5];
        if (body.Length > 0) Buffer.BlockCopy(packet, 5, body, 0, body.Length);
        int pktLen = packet.Length;
        PostWork(() =>
        {
            try { if (!_closed) Receive(kind, id, body); }
            finally { lock (_flagLock) { _queuedBytes -= pktLen; } }
        });
        return true;
    }

    private void Receive(byte kind, uint id, byte[] body)
    {
        switch (kind)
        {
            case KindOffer:
                DropIncoming();
                FileOffer offer = FileOffer.FromJsonBytes(body);
                if (offer != null) offer.UseLocalNames();
                if (offer == null || !offer.IsSafe)
                {
                    PostPacket(KindRefuse, id, Encoding.UTF8.GetBytes("对方不接受这些文件。"));
                    return;
                }
                if (!_accepts(offer.Purpose))
                {
                    PostPacket(KindRefuse, id, null);
                    return;
                }
                _offered = offer;
                _offeredId = id;
                if (offer.Purpose != "drop" && _source != null && _source.Offer.Purpose != "drop")
                    CancelSending(true);
                if (offer.Purpose == "drop") return;
                if (offer.Total <= _automatic) PostPacket(KindRequest, id, null);
                else EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Waiting, Title = offer.Title, TotalBytes = offer.Total });
                break;

            case KindData:
                if (_offered == null || id != _offeredId || body.Length <= 4) return;
                AttemptReceive(() =>
                {
                    FileSink sink = _sink ?? CreateSink(_offered);
                    int fileIdx = (body[0] << 24) | (body[1] << 16) | (body[2] << 8) | body[3];
                    sink.Write(fileIdx, body, 4, body.Length - 4);
                    byte[] ack = new byte[8];
                    long r = sink.Received;
                    for (int i = 7; i >= 0; i--) { ack[i] = (byte)(r & 0xFF); r >>= 8; }
                    PostPacket(KindReceived, id, ack);
                    double prog = (double)sink.Received / Math.Max(1L, _offered.Total);
                    EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Receiving, Title = _offered.Title, Progress = prog, TotalBytes = _offered.Total });
                });
                break;

            case KindEnd:
                if (_offered == null || id != _offeredId) return;
                AttemptReceive(() =>
                {
                    FileSink sink = _sink ?? CreateSink(_offered);
                    string[] urls = sink.Finish();
                    string text = _deliver(_offered.Purpose, urls);
                    string sinkFolder = sink.Folder;
                    _sink = null;
                    _offered = null;
                    try { if (Directory.Exists(sinkFolder) && Directory.GetFileSystemEntries(sinkFolder).Length == 0) Directory.Delete(sinkFolder); } catch { }
                    SetArriving(sinkFolder, false);
                    RemoveOldFiles(_folder);
                    PostPacket(KindDone, id, Encoding.UTF8.GetBytes(text ?? ""));
                    EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Finished, Message = text ?? "" });
                });
                break;

            case KindWithdraw:
                if (id == _offeredId && _offered != null)
                {
                    DropIncoming();
                    EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
                }
                break;

            case KindRequest:
                if (id == _sourceId) StartSending();
                break;

            case KindReceived:
                if (id == _sourceId && body.Length == 8)
                {
                    long total = 0;
                    for (int i = 0; i < 8; i++) total = (total << 8) | body[i];
                    if (total <= _confirmed || total > _sent) return;
                    _confirmed = total;
                    int lastIdx = -1;
                    for (int i = _underWay.Count - 1; i >= 0; i--)
                        if (_underWay[i].End <= total) { lastIdx = i; break; }
                    if (lastIdx >= 0)
                    {
                        InFlight item = _underWay[lastIdx];
                        _underWay.RemoveRange(0, lastIdx + 1);
                        double delay = Math.Max(0.0001, LanProto.SteadyTime() - item.Time);
                        if (delay < _quickest) _quickest = delay;
                        double fitting = (total - item.Before) / delay * (_quickest + 0.03);
                        long capped = (long)Math.Min(fitting, 1e9);
                        _window = Math.Min(_widest, Math.Max(_narrowest, (_window * 3 + capped) / 4));
                    }
                    Pump();
                }
                break;

            case KindDone:
                if (id == _sourceId && _sentAll)
                {
                    int take = Math.Min(300, body.Length);
                    string msg = take > 0 ? Encoding.UTF8.GetString(body, 0, take) : "传送完成";
                    EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Finished, Message = msg });
                    EndSending(true);
                }
                break;

            case KindRefuse:
                if (id == _sourceId && _source != null)
                {
                    EndSending(false);
                    if (body.Length == 0) EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Idle });
                    else
                    {
                        int take = Math.Min(300, body.Length);
                        EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = Encoding.UTF8.GetString(body, 0, take) });
                    }
                }
                break;
        }
    }

    private FileSink CreateSink(FileOffer offer)
    {
        string place = Path.Combine(_folder, Guid.NewGuid().ToString("N"));
        SetArriving(place, true);
        try
        {
            _sink = new FileSink(offer, place);
            return _sink;
        }
        catch
        {
            SetArriving(place, false);
            throw;
        }
    }

    private void AttemptReceive(Action work)
    {
        try { work(); }
        catch (Exception ex)
        {
            PostPacket(KindRefuse, _offeredId, Encoding.UTF8.GetBytes(ex.Message));
            DropIncoming();
            EmitStatus(new FileTransferStatus { Kind = FileTransferStateKind.Failed, Message = ex.Message });
        }
    }

    private void PostPacket(byte kind, uint id, byte[] body)
    {
        int bLen = body == null ? 0 : body.Length;
        byte[] pkt = new byte[5 + bLen];
        pkt[0] = kind;
        pkt[1] = (byte)((id >> 24) & 0xFF);
        pkt[2] = (byte)((id >> 16) & 0xFF);
        pkt[3] = (byte)((id >> 8) & 0xFF);
        pkt[4] = (byte)(id & 0xFF);
        if (bLen > 0) Buffer.BlockCopy(body, 0, pkt, 5, bLen);
        _send(pkt);
    }

    private void EmitStatus(FileTransferStatus st)
    {
        try { _status(st); } catch { }
    }
}

// Native Win32 Clipboard Files (CF_HDROP) & PNG/DIB Image + Downloads helper (zero WinForms dependency!)
internal static class WinClipboardFiles
{
    private const uint CF_BITMAP = 2;
    private const uint CF_DIB = 8;
    private const uint CF_UNICODETEXT = 13;
    private const uint CF_HDROP = 15;
    private static readonly uint CF_PNG = RegisterClipboardFormat("PNG");
    private static readonly Guid FOLDERID_Downloads = new Guid("374DE290-123F-4565-9164-39C4925E467B");

    [StructLayout(LayoutKind.Sequential)]
    private struct DROPFILES
    {
        public int pFiles;
        public int ptX;
        public int ptY;
        public int fNC;
        public int fWide;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint RegisterClipboardFormat(string lpszFormat);
    [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
    [DllImport("user32.dll")] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] private static extern bool EmptyClipboard();
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardData(uint uFormat);
    [DllImport("user32.dll")] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr hMem);
    [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr hMem);
    [DllImport("kernel32.dll")] private static extern UIntPtr GlobalSize(IntPtr hMem);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalFree(IntPtr hMem);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern uint DragQueryFile(IntPtr hDrop, uint iFile, StringBuilder lpszFile, uint cch);
    [DllImport("shell32.dll")] private static extern int SHGetKnownFolderPath(ref Guid rfid, uint dwFlags, IntPtr hToken, out IntPtr ppszPath);

    private static bool OpenRetry(IntPtr owner)
    {
        for (int i = 0; i < 8; i++)
        {
            if (OpenClipboard(owner)) return true;
            Thread.Sleep(10);
        }
        return false;
    }

    // False while another program has it open. What was copied should then be read later.
    public static bool IsFree(IntPtr owner) { if (!OpenRetry(owner)) return false; CloseClipboard(); return true; }

    // Writing needs a window, and the threads of the host have none. It gets no messages from
    // others and is only there while something is written.
    public sealed class Owner : IDisposable
    {
        public readonly IntPtr Window = CreateWindowEx(0, "Static", "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        public void Dispose() { if (Window != IntPtr.Zero) DestroyWindow(Window); }
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowEx(int extra, string type, string title, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr parameter);
        [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr window);
    }

    public static bool HasTextOnly()
    {
        return IsClipboardFormatAvailable(CF_UNICODETEXT) && !IsClipboardFormatAvailable(CF_HDROP);
    }

    public static bool TryReadFilesOrImage(IntPtr owner, out string purpose, out Func<string[]> filesFactory)
    {
        purpose = null; filesFactory = null;
        if (IsClipboardFormatAvailable(CF_HDROP))
        {
            if (!OpenRetry(owner)) return false;
            try
            {
                IntPtr hDrop = GetClipboardData(CF_HDROP);
                if (hDrop == IntPtr.Zero) return false;
                uint count = DragQueryFile(hDrop, 0xFFFFFFFFu, null, 0);
                if (count == 0) return false;
                var list = new List<string>((int)Math.Min(count, 4096));
                for (uint i = 0; i < count; i++)
                {
                    uint len = DragQueryFile(hDrop, i, null, 0);
                    if (len == 0) continue;
                    var sb = new StringBuilder((int)len + 2);
                    if (DragQueryFile(hDrop, i, sb, len + 1) > 0)
                    {
                        string p = sb.ToString();
                        if (File.Exists(p) || Directory.Exists(p)) list.Add(p);
                    }
                }
                if (list.Count == 0) return false;
                string[] snap = list.ToArray();
                purpose = "clipboard";
                filesFactory = () => snap;
                return true;
            }
            finally { CloseClipboard(); }
        }

        if (IsClipboardFormatAvailable(CF_UNICODETEXT)) return false;

        bool hasPng = CF_PNG != 0 && IsClipboardFormatAvailable(CF_PNG);
        bool hasDib = IsClipboardFormatAvailable(CF_DIB);
        bool hasBmp = IsClipboardFormatAvailable(CF_BITMAP);
        if (!hasPng && !hasDib && !hasBmp) return false;

        byte[] rawPng = null;
        Bitmap bmpCopy = null;
        if (!OpenRetry(owner)) return false;
        try
        {
            if (hasPng)
            {
                IntPtr hPng = GetClipboardData(CF_PNG);
                if (hPng != IntPtr.Zero)
                {
                    int sz = (int)GlobalSize(hPng).ToUInt64();
                    if (sz > 8 && sz <= 128 * 1024 * 1024)
                    {
                        IntPtr ptr = GlobalLock(hPng);
                        if (ptr != IntPtr.Zero)
                        {
                            try { rawPng = new byte[sz]; Marshal.Copy(ptr, rawPng, 0, sz); }
                            finally { GlobalUnlock(hPng); }
                        }
                    }
                }
            }
            if (rawPng == null && hasBmp)
            {
                IntPtr hBmp = GetClipboardData(CF_BITMAP);
                if (hBmp != IntPtr.Zero)
                {
                    try { using (var tmp = Image.FromHbitmap(hBmp)) bmpCopy = new Bitmap(tmp); }
                    catch { }
                }
            }
            if (rawPng == null && bmpCopy == null && hasDib)
            {
                IntPtr hDib = GetClipboardData(CF_DIB);
                if (hDib != IntPtr.Zero)
                {
                    int sz = (int)GlobalSize(hDib).ToUInt64();
                    if (sz > 40 && sz <= 256 * 1024 * 1024)
                    {
                        IntPtr ptr = GlobalLock(hDib);
                        if (ptr != IntPtr.Zero)
                        {
                            try
                            {
                                byte[] dib = new byte[sz];
                                Marshal.Copy(ptr, dib, 0, sz);
                                bmpCopy = BitmapFromDib(dib);
                            }
                            finally { GlobalUnlock(hDib); }
                        }
                    }
                }
            }
        }
        finally { CloseClipboard(); }

        if (rawPng == null && bmpCopy == null) return false;
        purpose = "picture";
        filesFactory = () =>
        {
            byte[] png = rawPng;
            if (png == null && bmpCopy != null)
            {
                try
                {
                    using (var ms = new MemoryStream())
                    {
                        bmpCopy.Save(ms, ImageFormat.Png);
                        png = ms.ToArray();
                    }
                }
                finally { bmpCopy.Dispose(); bmpCopy = null; }
            }
            if (png == null || png.Length == 0) throw new TransferException("复制的图片无法读取。");
            string dir = Path.Combine(FileExchange.StoreFolder, Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            string file = Path.Combine(dir, "图片.png");
            File.WriteAllBytes(file, png);
            return new string[] { file };
        };
        return true;
    }

    public static uint WriteFilesOrImage(IntPtr owner, string purpose, string[] paths)
    {
        if (paths == null || paths.Length == 0) throw new TransferException("没有可写入剪贴板的项目。");

        if (purpose == "picture")
        {
            byte[] png = File.ReadAllBytes(paths[0]);
            if (!ValidatePngBounds(png)) throw new TransferException("收到的图片无效或尺寸过大。");
            byte[] dib;
            using (var ms = new MemoryStream(png))
            using (var img = Image.FromStream(ms, true, true))
            using (var bmp = new Bitmap(img.Width, img.Height, PixelFormat.Format32bppArgb))
            {
                using (var g = Graphics.FromImage(bmp)) g.DrawImage(img, 0, 0, img.Width, img.Height);
                dib = BitmapToDib32(bmp);
            }
            if (!OpenRetry(owner)) throw new TransferException("无法打开系统剪贴板。");
            try
            {
                EmptyClipboard();
                if (CF_PNG != 0) SetGlobalClipboardBytes(CF_PNG, png);
                if (dib != null) SetGlobalClipboardBytes(CF_DIB, dib);
            }
            finally { CloseClipboard(); }
            return GetClipboardSequenceNumber();
        }
        else
        {
            // Build Unicode CF_HDROP (DROPFILES + path1\0path2\0\0)
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < paths.Length; i++)
            {
                sb.Append(Path.GetFullPath(paths[i]));
                sb.Append('\0');
            }
            sb.Append('\0');
            byte[] chars = Encoding.Unicode.GetBytes(sb.ToString());
            int hdrSize = Marshal.SizeOf(typeof(DROPFILES));
            byte[] blob = new byte[hdrSize + chars.Length];
            DROPFILES df = new DROPFILES { pFiles = hdrSize, fWide = 1 };
            GCHandle h = GCHandle.Alloc(blob, GCHandleType.Pinned);
            try { Marshal.StructureToPtr(df, h.AddrOfPinnedObject(), false); }
            finally { h.Free(); }
            Buffer.BlockCopy(chars, 0, blob, hdrSize, chars.Length);

            if (!OpenRetry(owner)) throw new TransferException("无法打开系统剪贴板。");
            try
            {
                EmptyClipboard();
                if (!SetGlobalClipboardBytes(CF_HDROP, blob)) throw new TransferException("无法将文件放入剪贴板。");
            }
            finally { CloseClipboard(); }
            return GetClipboardSequenceNumber();
        }
    }

    public static string[] ReadDropHandle(IntPtr hDrop)
    {
        if (hDrop == IntPtr.Zero) return new string[0];
        uint count = DragQueryFile(hDrop, 0xFFFFFFFFu, null, 0);
        var list = new List<string>((int)Math.Min(count, 4096));
        for (uint i = 0; i < count; i++)
        {
            uint len = DragQueryFile(hDrop, i, null, 0);
            if (len == 0) continue;
            var sb = new StringBuilder((int)len + 2);
            if (DragQueryFile(hDrop, i, sb, len + 1) > 0)
            {
                string p = sb.ToString();
                if (File.Exists(p) || Directory.Exists(p)) list.Add(p);
            }
        }
        return list.ToArray();
    }

    public static string GetDownloadsFolder()
    {
        try
        {
            Guid g = FOLDERID_Downloads;
            IntPtr pPath;
            if (SHGetKnownFolderPath(ref g, 0, IntPtr.Zero, out pPath) == 0 && pPath != IntPtr.Zero)
            {
                try
                {
                    string s = Marshal.PtrToStringUni(pPath);
                    if (!string.IsNullOrEmpty(s)) return s;
                }
                finally { Marshal.FreeCoTaskMem(pPath); }
            }
        }
        catch { }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    public static void MoveToDownloads(string[] paths, string targetFolder = null)
    {
        string dstDir = targetFolder ?? GetDownloadsFolder();
        Directory.CreateDirectory(dstDir);
        for (int i = 0; i < paths.Length; i++)
        {
            string src = paths[i];
            if (string.IsNullOrEmpty(src)) continue;
            string name = Path.GetFileName(src.TrimEnd('\\', '/'));
            string target = Path.Combine(dstDir, name);
            int n = 2;
            while (File.Exists(target) || Directory.Exists(target))
            {
                string stem = Path.GetFileNameWithoutExtension(name);
                string ext = Path.GetExtension(name);
                target = Path.Combine(dstDir, stem + " " + n + ext);
                n++;
            }
            try
            {
                if (Directory.Exists(src))
                {
                    try { Directory.Move(src, target); }
                    catch (IOException) { CopyDirectoryRecursive(src, target); Directory.Delete(src, true); }
                }
                else if (File.Exists(src))
                {
                    try { File.Move(src, target); }
                    catch (IOException) { File.Copy(src, target, false); File.Delete(src); }
                }
            }
            catch
            {
                throw new TransferException("无法存到「下载」文件夹。");
            }
        }
    }

    private static void CopyDirectoryRecursive(string src, string dst)
    {
        Directory.CreateDirectory(dst);
        foreach (string f in Directory.GetFiles(src))
            File.Copy(f, Path.Combine(dst, Path.GetFileName(f)), false);
        foreach (string d in Directory.GetDirectories(src))
            CopyDirectoryRecursive(d, Path.Combine(dst, Path.GetFileName(d)));
    }

    private static bool SetGlobalClipboardBytes(uint format, byte[] data)
    {
        IntPtr hMem = GlobalAlloc(0x0002, (UIntPtr)data.Length);
        if (hMem == IntPtr.Zero) return false;
        IntPtr ptr = GlobalLock(hMem);
        if (ptr == IntPtr.Zero) { GlobalFree(hMem); return false; }
        Marshal.Copy(data, 0, ptr, data.Length);
        GlobalUnlock(hMem);
        if (SetClipboardData(format, hMem) == IntPtr.Zero) { GlobalFree(hMem); return false; }
        return true;
    }

    private static bool ValidatePngBounds(byte[] png)
    {
        if (png == null || png.Length < 24) return false;
        if (png[0] != 0x89 || png[1] != 0x50 || png[2] != 0x4E || png[3] != 0x47 ||
            png[4] != 0x0D || png[5] != 0x0A || png[6] != 0x1A || png[7] != 0x0A) return false;
        if (png[12] != 'I' || png[13] != 'H' || png[14] != 'D' || png[15] != 'R') return false;
        uint w = ((uint)png[16] << 24) | ((uint)png[17] << 16) | ((uint)png[18] << 8) | png[19];
        uint h = ((uint)png[20] << 24) | ((uint)png[21] << 16) | ((uint)png[22] << 8) | png[23];
        if (w < 1 || h < 1 || w > 32768 || h > 32768) return false;
        return (ulong)w * h <= 100000000UL;
    }

    private static Bitmap BitmapFromDib(byte[] dib)
    {
        try
        {
            int hdrLen = BitConverter.ToInt32(dib, 0);
            if (hdrLen < 40 || hdrLen > dib.Length) return null;
            int bpp = BitConverter.ToUInt16(dib, 14);
            int comp = BitConverter.ToInt32(dib, 16);
            int clrUsed = BitConverter.ToInt32(dib, 32);
            int paletteBytes = (bpp <= 8) ? ((clrUsed > 0 ? clrUsed : (1 << bpp)) * 4) : ((comp == 3 && hdrLen == 40) ? 12 : 0);
            int pixelOffset = 14 + hdrLen + paletteBytes;
            byte[] bmpFile = new byte[14 + dib.Length];
            bmpFile[0] = (byte)'B'; bmpFile[1] = (byte)'M';
            Buffer.BlockCopy(BitConverter.GetBytes(bmpFile.Length), 0, bmpFile, 2, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(pixelOffset), 0, bmpFile, 10, 4);
            Buffer.BlockCopy(dib, 0, bmpFile, 14, dib.Length);
            using (var ms = new MemoryStream(bmpFile))
            using (var tmp = Image.FromStream(ms))
                return new Bitmap(tmp);
        }
        catch { return null; }
    }

    private static byte[] BitmapToDib32(Bitmap bmp)
    {
        int w = bmp.Width, h = bmp.Height;
        int stride = w * 4;
        byte[] dib = new byte[40 + stride * h];
        Buffer.BlockCopy(BitConverter.GetBytes(40), 0, dib, 0, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(w), 0, dib, 4, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(h), 0, dib, 8, 4); // bottom-up positive height
        Buffer.BlockCopy(BitConverter.GetBytes((short)1), 0, dib, 12, 2);
        Buffer.BlockCopy(BitConverter.GetBytes((short)32), 0, dib, 14, 2);
        Buffer.BlockCopy(BitConverter.GetBytes(0), 0, dib, 16, 4); // BI_RGB
        Buffer.BlockCopy(BitConverter.GetBytes(stride * h), 0, dib, 20, 4);

        BitmapData bd = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            for (int y = 0; y < h; y++)
            {
                IntPtr srcRow = new IntPtr(bd.Scan0.ToInt64() + (long)(h - 1 - y) * bd.Stride);
                Marshal.Copy(srcRow, dib, 40 + y * stride, stride);
            }
        }
        finally { bmp.UnlockBits(bd); }
        return dib;
    }
}
