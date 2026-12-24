using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Threading;

// Copies files and pictures between two computers, for the clipboard and for files dropped
// on the remote screen. Only used on encrypted connections. The same protocol as
// FileExchange.swift.
//
// The sender first offers names and sizes. Small offers are fetched right away, large ones
// when they are needed. Data travels in small pieces, with little under way at any time,
// because the picture and the mouse share the connection.
[DataContract]
internal sealed class FileItem
{
    [DataMember(Name = "path")] public string Path;             // relative, with "/" between folders
    [DataMember(Name = "size")] public long Size;
    [DataMember(Name = "mode")] public ushort Mode = 0x1A4;     // rw-r--r--
    [DataMember(Name = "folder")] public bool Folder;
    [DataMember(Name = "link", EmitDefaultValue = false)] public string Link = null; // Left out on Windows.
}

[DataContract]
internal sealed class FileOffer
{
    public const string Clipboard = "clipboard", Picture = "picture", Drop = "drop";
    public const int MaxItems = 20000, MaxListBytes = 4000000; // A longer packet would end the connection.

    [DataMember(Name = "purpose")] public string Purpose;
    [DataMember(Name = "items")] public List<FileItem> Items = new List<FileItem>();

    public long Total { get { long n = 0; foreach (FileItem i in Items) n += i.Size; return n; } }
    public string Title
    {
        get
        {
            if (Purpose == Picture) return "图片";
            int top = 0; string name = "";
            foreach (FileItem i in Items) if (i.Path.IndexOf('/') < 0) { top++; name = i.Path; }
            return top == 1 ? "「" + name + "」" : top + " 个项目";
        }
    }

    // Everything here comes from the other computer. Refuse names that could leave the folder.
    public bool IsSafe
    {
        get
        {
            if ((Purpose != Clipboard && Purpose != Picture && Purpose != Drop) || Items == null || Items.Count < 1 || Items.Count > MaxItems) return false;
            long sum = 0;
            HashSet<string> folders = new HashSet<string>();
            foreach (FileItem i in Items)
            {
                if (i == null || !IsSafePath(i.Path) || i.Size < 0 || (i.Folder && i.Link != null) || (i.Size > 0 && (i.Folder || i.Link != null))) return false;
                int last = i.Path.LastIndexOf('/');
                if (last >= 0 && !folders.Contains(i.Path.Substring(0, last))) return false;
                if (i.Size > long.MaxValue - sum) return false;
                sum += i.Size;
                if (i.Folder) folders.Add(i.Path);
            }
            return true;
        }
    }
    public static bool IsSafePath(string path)
    {
        if (path == null || Encoding.UTF8.GetByteCount(path) > 2048) return false;
        string[] parts = path.Split('/');
        if (parts.Length > 64) return false;
        foreach (string p in parts)
            if (p.Length == 0 || p == "." || p == ".." || p.IndexOf('\0') >= 0 || Encoding.UTF8.GetByteCount(p) > 255) return false;
        return true;
    }

    public byte[] ToJson()
    {
        using (MemoryStream m = new MemoryStream()) { new DataContractJsonSerializer(typeof(FileOffer)).WriteObject(m, this); return m.ToArray(); }
    }
    public static FileOffer FromJson(byte[] data)
    {
        try { using (MemoryStream m = new MemoryStream(data)) return new DataContractJsonSerializer(typeof(FileOffer)).ReadObject(m) as FileOffer; }
        catch (Exception) { return null; }
    }
}

internal sealed class TransferException : Exception { public TransferException(string message) : base(message) { } }

// Reads the offered files in order.
internal sealed class FileSource : IDisposable
{
    public readonly FileOffer Offer;
    private readonly List<string> _files = new List<string>();
    private int _index;
    private long _position;
    private FileStream _open;

    public FileSource(IEnumerable<string> roots, string purpose)
    {
        Offer = new FileOffer { Purpose = purpose };
        HashSet<string> used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (string root in roots)
        {
            string trimmed = root.TrimEnd('\\', '/'), first = Path.GetFileName(trimmed);
            if (string.IsNullOrEmpty(first)) first = trimmed.TrimEnd(':'); // a whole drive
            string name = first;
            for (int n = 2; !used.Add(name); n++) name = Numbered(first, n);
            Add(root, name);
        }
        if (Offer.Items.Count == 0) throw new TransferException("没有可以传送的文件。");
    }
    public static string Numbered(string name, int n) { return Path.GetFileNameWithoutExtension(name) + " " + n + Path.GetExtension(name); }

    private void Add(string file, string path)
    {
        if (Offer.Items.Count >= FileOffer.MaxItems) throw new TransferException("文件太多，一次最多 " + FileOffer.MaxItems + " 个。");
        if (!FileOffer.IsSafePath(path)) throw new TransferException("「" + Path.GetFileName(file) + "」的名称或路径太长。");
        FileAttributes kind = File.GetAttributes(file);
        if ((kind & FileAttributes.Directory) != 0)
        {
            if ((kind & FileAttributes.ReparsePoint) != 0) return; // It may lead in a circle.
            Offer.Items.Add(new FileItem { Path = path, Mode = 0x1ED, Folder = true }); _files.Add(file);
            string[] children = Directory.GetFileSystemEntries(file);
            Array.Sort(children, StringComparer.Ordinal);
            foreach (string child in children) Add(child, path + "/" + Path.GetFileName(child));
        }
        else { Offer.Items.Add(new FileItem { Path = path, Size = new FileInfo(file).Length }); _files.Add(file); }
    }

    public void Rewind() { Dispose(); _index = 0; _position = 0; }

    // The next piece, or null at the end.
    public byte[] Next(int limit, out int file)
    {
        for (file = _index; _index < Offer.Items.Count; file = ++_index)
        {
            FileItem item = Offer.Items[_index];
            if (_position == item.Size) { Dispose(); _position = 0; continue; }
            if (_open == null) _open = new FileStream(_files[_index], FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            byte[] data = new byte[(int)Math.Min(limit, item.Size - _position)];
            if (!Packets.ReadExact(_open, data, 0, data.Length)) throw new TransferException("「" + item.Path + "」在传送时发生了变化。");
            _position += data.Length;
            return data;
        }
        return null;
    }
    public void Dispose() { if (_open != null) { _open.Dispose(); _open = null; } }
}

// Writes what arrives into a folder of its own.
internal sealed class FileSink
{
    public readonly FileOffer Offer;
    public readonly string Folder;
    public long Received { get; private set; }
    private readonly string[] _places;
    private int _index;
    private long _position;
    private FileStream _open;

    public FileSink(FileOffer offer, string folder)
    {
        if (!offer.IsSafe) throw new TransferException("对方发来的文件清单不正确。");
        Offer = offer; Folder = folder;
        _places = Places(offer, folder);
        Directory.CreateDirectory(folder);
        try
        {
            long free = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(folder))).AvailableFreeSpace;
            if (offer.Total >= Math.Max(0, free - 1000000000)) throw new TransferException("磁盘空间不够。");
            Advance();
        }
        catch { Discard(); throw; }
    }

    // Names that are fine on a Mac may be impossible here, or differ only in case. A name
    // never contains a separator afterwards, so nothing can leave the folder.
    private static string[] Places(FileOffer offer, string folder)
    {
        Dictionary<string, string> folders = new Dictionary<string, string>();
        HashSet<string> used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        string[] places = new string[offer.Items.Count];
        for (int i = 0; i < places.Length; i++)
        {
            string path = offer.Items[i].Path;
            int last = path.LastIndexOf('/');
            string parent = last < 0 ? folder : folders[path.Substring(0, last)], first = LocalName(path.Substring(last + 1));
            string place = Path.Combine(parent, first);
            for (int n = 2; !used.Add(place); n++) place = Path.Combine(parent, FileSource.Numbered(first, n));
            places[i] = place;
            if (offer.Items[i].Folder) folders[path] = place;
        }
        return places;
    }
    public static string LocalName(string name)
    {
        StringBuilder s = new StringBuilder();
        foreach (char c in name) s.Append(c < 32 || "<>:\"/\\|?*".IndexOf(c) >= 0 ? '_' : c);
        try { s = new StringBuilder(s.ToString().Normalize()); } catch (ArgumentException) { }
        string clean = s.ToString().TrimEnd('.', ' ');
        if (clean.Length == 0) return "_";
        string stem = clean.Split('.')[0].TrimEnd(' ').ToUpperInvariant();
        bool device = stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL" || stem == "CONIN$" || stem == "CONOUT$"
            || (stem.Length == 4 && (stem.StartsWith("COM") || stem.StartsWith("LPT")) && "0123456789¹²³".IndexOf(stem[3]) >= 0);
        return device ? "_" + clean : clean;
    }

    public void Write(int file, byte[] data, int offset)
    {
        int count = data.Length - offset;
        if (file != _index || _index >= Offer.Items.Count || _open == null || count <= 0 || count > Offer.Items[_index].Size - _position) throw new TransferException("收到的文件内容不完整。");
        _open.Write(data, offset, count);
        _position += count;
        Received += count;
        if (_position == Offer.Items[_index].Size) Advance();
    }

    // Creates folders and empty files on the way to the next file with content.
    private void Advance()
    {
        if (_open != null) { _open.Dispose(); _open = null; _index++; }
        _position = 0;
        for (; _index < Offer.Items.Count; _index++)
        {
            FileItem item = Offer.Items[_index];
            if (item.Folder) Directory.CreateDirectory(_places[_index]);
            else if (item.Link == null)
            {
                _open = new FileStream(_places[_index], FileMode.CreateNew, FileAccess.Write, FileShare.None); // Never replaces a file.
                if (item.Size > 0) return;
                _open.Dispose(); _open = null;
            }
        }
    }

    // The finished files at the top level. Links need special rights on Windows, so they are left out.
    public List<string> Finish()
    {
        if (_index != Offer.Items.Count || Received != Offer.Total) throw new TransferException("收到的文件内容不完整。");
        List<string> top = new List<string>();
        for (int i = 0; i < _places.Length; i++) if (Offer.Items[i].Path.IndexOf('/') < 0 && Offer.Items[i].Link == null) top.Add(_places[i]);
        if (top.Count == 0) throw new TransferException("没有可以传送的文件。");
        return top;
    }
    public void Discard()
    {
        if (_open != null) { _open.Dispose(); _open = null; }
        try { Directory.Delete(Folder, true); } catch (Exception) { }
    }
}

internal enum TransferState
{
    Idle,
    Ready,    // Something large was copied here. Sent when it is pasted.
    Waiting,  // Something large was copied on the other side.
    Sending, Receiving, Finished, Failed
}
internal sealed class TransferStatus
{
    public TransferState State;
    public string Text = "";
    public long Bytes;
    public double Part;
}

// Both directions of one connection, for the clipboard or for dropped files.
internal sealed class FileExchange
{
    public const byte PktFile = 0x32; // the clipboard
    public const byte PktDrop = 0x34; // dropped files, independent of what is copied meanwhile

    // Sent by the side that has the files: offer, data, end, withdraw. The rest answers.
    private enum Kind : byte { Offer = 1, Request, Data, End, Received, Done, Withdraw, Refuse }

    public static string Store = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LanMac", "Transfers");
    private static readonly HashSet<string> Arriving = new HashSet<string>();

    // What was copied stays for pasting, but only the last few times and for a day.
    public static void RemoveOldFiles(string store)
    {
        try
        {
            DirectoryInfo folder = new DirectoryInfo(store);
            if (!folder.Exists) return;
            List<DirectoryInfo> all = new List<DirectoryInfo>(folder.GetDirectories());
            lock (Arriving) all.RemoveAll(d => Arriving.Contains(d.FullName));
            all.Sort((a, b) => b.LastWriteTimeUtc.CompareTo(a.LastWriteTimeUtc));
            for (int i = 0; i < all.Count; i++)
                if (i >= 5 || all[i].LastWriteTimeUtc < DateTime.UtcNow.AddDays(-1)) { try { all[i].Delete(true); } catch (Exception) { } }
        }
        catch (Exception) { }
    }

    private readonly Action<byte[]> _send;
    private readonly Func<string, bool> _accepts;
    private readonly Func<string, List<string>, string> _deliver; // Returns what to tell the sender.
    private readonly Action<TransferStatus> _status;
    private readonly string _folder;
    private readonly long _automatic, _widest, _narrowest;
    private readonly int _piece;

    // Everything below runs one step at a time, on a thread of the pool.
    private readonly Queue<Action> _steps = new Queue<Action>();
    private bool _stepping;

    private uint _lastId, _sourceId, _offeredId;
    private FileSource _source;
    private bool _sending, _sentAll, _closed, _failed; // _failed: the last copy could not be read.
    private long _sent, _confirmed;
    private List<Action<bool>> _waiters = new List<Action<bool>>();
    private readonly Queue<Action> _later = new Queue<Action>();
    // How much may be under way: what the connection carries in the shortest time that a
    // confirmation took, plus 30 ms. More would only make the mouse and the picture wait.
    private struct Piece { public long End, Before; public double Time; }
    private long _window;
    private double _quickest;
    private readonly Queue<Piece> _underWay = new Queue<Piece>();
    private FileOffer _offered;
    private FileSink _sink;
    // The newest offer of this side, until the other side has it.
    private readonly object _flag = new object();
    private int _newest, _serial;
    private bool _undelivered;
    private long _queued;

    public FileExchange(bool slow, string folder, Func<string, bool> accepts, Action<byte[]> send, Func<string, List<string>, string> deliver, Action<TransferStatus> status, long automatic = 0)
    {
        _folder = folder; _accepts = accepts; _send = send; _deliver = deliver; _status = status;
        _automatic = automatic > 0 ? automatic : (slow ? 5000000 : 50000000);
        _widest = slow ? 65536 : 262144;
        _piece = slow ? 8192 : 32768;
        _narrowest = slow ? 16384 : 131072; // A busy computer may answer late as well.
    }

    public bool IsDelivering { get { lock (_flag) return _undelivered; } }

    private void Run(Action step)
    {
        lock (_steps)
        {
            _steps.Enqueue(step);
            if (_stepping) return;
            _stepping = true;
        }
        ThreadPool.QueueUserWorkItem(ignored =>
        {
            while (true)
            {
                Action next;
                lock (_steps)
                {
                    if (_steps.Count == 0) { _stepping = false; return; }
                    next = _steps.Dequeue();
                }
                try { next(); } catch (Exception) { }
            }
        });
    }
    private static double Now() { return Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency; }
    private void Show(TransferState state, string text = "", long bytes = 0, double part = 0) { _status(new TransferStatus { State = state, Text = text, Bytes = bytes, Part = part }); }
    private static string Explain(Exception e) { return e.Message; }

    // Sending

    // A copy replaces the one before. Dropped files start at once, one drop after another.
    public void Offer(string purpose, Func<List<string>> files)
    {
        int mine;
        lock (_flag) { mine = ++_newest; _undelivered = true; }
        Run(() =>
        {
            if (_closed) return;
            if (purpose == FileOffer.Drop && _source != null) { _later.Enqueue(() => Begin(mine, purpose, files)); return; }
            CancelSending(true);
            Begin(mine, purpose, files);
        });
    }
    private void Begin(int mine, string purpose, Func<List<string>> files)
    {
        _serial = mine; _failed = false;
        try
        {
            FileSource source = new FileSource(files(), purpose);
            byte[] list = source.Offer.ToJson();
            if (list.Length > FileOffer.MaxListBytes) throw new TransferException("文件太多，请先压缩成一个文件再传。");
            _source = source; _sourceId = ++_lastId;
            Post(Kind.Offer, _sourceId, list);
            if (purpose == FileOffer.Drop) Start();
            else if (source.Offer.Total > _automatic) Show(TransferState.Ready, source.Offer.Title, source.Offer.Total);
        }
        catch (Exception e)
        {
            _failed = true;
            EndSending(false);
            Show(TransferState.Failed, Explain(e));
        }
    }
    // Something else was copied on this side.
    public void Withdraw()
    {
        Run(() =>
        {
            bool shown = _source != null && (_sending || _source.Offer.Total > _automatic), waited = _waiters.Count > 0;
            _failed = false;
            CancelSending(true);
            if (waited) Show(TransferState.Failed, "复制了别的内容，已取消粘贴。"); else if (shown) Show(TransferState.Idle);
            if (_offered != null && _sink == null) { Post(Kind.Refuse, _offeredId, null); DropIncoming(); Show(TransferState.Idle); }
        });
    }
    // Calls back once the other side has the current offer, starting it if necessary.
    public void WhenDelivered(Action<bool> then)
    {
        Run(() =>
        {
            if (_closed || _source == null) { then(!_closed && !_failed); return; }
            _waiters.Add(then);
            Start();
        });
    }

    private void Start()
    {
        if (_source == null || _sending) return;
        _source.Rewind();
        _sending = true; _sentAll = false; _sent = 0; _confirmed = 0;
        _window = _narrowest; _quickest = double.PositiveInfinity; _underWay.Clear();
        Pump();
    }
    private void Pump()
    {
        if (_source == null || !_sending || _sentAll) return;
        try
        {
            while (_sent - _confirmed < _window)
            {
                int file;
                byte[] data = _source.Next(_piece, out file);
                if (data == null) { _sentAll = true; Post(Kind.End, _sourceId, null); break; }
                _sent += data.Length;
                _underWay.Enqueue(new Piece { End = _sent, Before = _confirmed, Time = Now() });
                Post(Kind.Data, _sourceId, Packets.Join(Big((uint)file), data));
            }
            long total = _source.Offer.Total;
            Show(TransferState.Sending, _source.Offer.Title, total, total == 0 ? 1 : _confirmed / (double)total);
        }
        catch (Exception e)
        {
            CancelSending(true);
            Show(TransferState.Failed, Explain(e));
        }
    }
    private void CancelSending(bool tell)
    {
        if (_source != null && tell) Post(Kind.Withdraw, _sourceId, null);
        EndSending(false);
    }
    private void EndSending(bool ok)
    {
        if (_source != null) _source.Dispose();
        _source = null; _sending = false; _underWay.Clear();
        lock (_flag) { if (_serial == _newest) _undelivered = false; }
        List<Action<bool>> calls = _waiters;
        _waiters = new List<Action<bool>>();
        foreach (Action<bool> call in calls) call(ok);
        if (!_closed && _later.Count > 0) _later.Dequeue()();
    }

    // Receiving

    public void Fetch() { Run(() => { if (_offered != null && _sink == null) Post(Kind.Request, _offeredId, null); }); }
    public void Cancel()
    {
        Run(() =>
        {
            _later.Clear();
            if (_sink != null || _offered != null) { Post(Kind.Refuse, _offeredId, null); DropIncoming(); }
            if (_sending) CancelSending(true);
            Show(TransferState.Idle);
        });
    }
    private void DropIncoming()
    {
        if (_sink != null) { _sink.Discard(); lock (Arriving) Arriving.Remove(_sink.Folder); }
        _sink = null; _offered = null;
    }
    public void Close()
    {
        Run(() =>
        {
            _closed = true;
            _later.Clear();
            EndSending(false);
            DropIncoming();
            Show(TransferState.Idle);
        });
    }

    // False once far more is waiting than an honest sender would have under way.
    public bool Handle(byte[] buf, int count)
    {
        if (count < 5 || buf[0] < 1 || buf[0] > 8) return true;
        lock (_flag) { if (_queued + count > 16000000) return false; _queued += count; }
        Kind kind = (Kind)buf[0];
        uint id = ((uint)buf[1] << 24) | ((uint)buf[2] << 16) | ((uint)buf[3] << 8) | buf[4];
        byte[] body = Packets.Slice(buf, 5, count - 5);
        Run(() =>
        {
            try { if (!_closed) Receive(kind, id, body); }
            finally { lock (_flag) _queued -= count; }
        });
        return true;
    }

    private void Receive(Kind kind, uint id, byte[] body)
    {
        bool mine = _source != null && id == _sourceId, theirs = _offered != null && id == _offeredId;
        switch (kind)
        {
            // From the sender
            case Kind.Offer:
            {
                DropIncoming();
                FileOffer offer = body.Length <= FileOffer.MaxListBytes ? FileOffer.FromJson(body) : null;
                if (offer == null || !offer.IsSafe) { Post(Kind.Refuse, id, Encoding.UTF8.GetBytes("对方不接受这些文件。")); return; }
                if (!_accepts(offer.Purpose)) { Post(Kind.Refuse, id, null); return; }
                _offered = offer; _offeredId = id;
                if (offer.Purpose == FileOffer.Drop) return;
                // The newest copy wins, whichever side it was made on.
                if (_source != null && _source.Offer.Purpose != FileOffer.Drop) CancelSending(true);
                if (offer.Total <= _automatic) Post(Kind.Request, id, null); else Show(TransferState.Waiting, offer.Title, offer.Total);
                break;
            }
            case Kind.Data:
                if (!theirs || body.Length <= 4) return;
                Attempt(() =>
                {
                    if (_sink == null) NewSink();
                    _sink.Write((int)(((uint)body[0] << 24) | ((uint)body[1] << 16) | ((uint)body[2] << 8) | body[3]), body, 4);
                    Post(Kind.Received, id, Packets.Join(Big((uint)(_sink.Received >> 32)), Big((uint)_sink.Received)));
                    Show(TransferState.Receiving, _offered.Title, _offered.Total, _sink.Received / (double)Math.Max(1, _offered.Total));
                });
                break;
            case Kind.End:
                if (!theirs) return;
                Attempt(() =>
                {
                    if (_sink == null) NewSink(); // nothing but empty files
                    string text = _deliver(_offered.Purpose, _sink.Finish());
                    string place = _sink.Folder;
                    _sink = null; _offered = null; // The files stay for the clipboard.
                    try { Directory.Delete(place, false); } catch (Exception) { } // Dropped files have been moved away.
                    lock (Arriving) Arriving.Remove(place);
                    RemoveOldFiles(_folder);
                    Post(Kind.Done, id, Encoding.UTF8.GetBytes(text));
                    Show(TransferState.Finished, text);
                });
                break;
            case Kind.Withdraw:
                if (theirs) { DropIncoming(); Show(TransferState.Idle); }
                break;
            // From the receiver
            case Kind.Request: if (mine) Start(); break;
            case Kind.Received:
            {
                if (!mine || body.Length != 8) return;
                long total = 0;
                foreach (byte b in body) total = (total << 8) | b;
                if (total <= _confirmed || total > _sent) return;
                _confirmed = total;
                Piece item = new Piece(); bool found = false;
                while (_underWay.Count > 0 && _underWay.Peek().End <= total) { item = _underWay.Dequeue(); found = true; }
                if (found)
                {
                    double delay = Math.Max(0.0001, Now() - item.Time);
                    _quickest = Math.Min(_quickest, delay);
                    double fitting = (total - item.Before) / delay * (_quickest + 0.03);
                    _window = Math.Min(_widest, Math.Max(_narrowest, (_window * 3 + (long)Math.Min(fitting, 1e9)) / 4));
                }
                Pump();
                break;
            }
            case Kind.Done:
                if (!mine || !_sentAll) return;
                Show(TransferState.Finished, Text(body));
                EndSending(true);
                break;
            case Kind.Refuse:
                if (!mine) return;
                EndSending(false);
                if (body.Length == 0) Show(TransferState.Idle); else Show(TransferState.Failed, Text(body));
                break;
        }
    }
    private void NewSink()
    {
        string place = Path.Combine(_folder, Guid.NewGuid().ToString());
        place = new DirectoryInfo(place).FullName;
        lock (Arriving) Arriving.Add(place);
        try { _sink = new FileSink(_offered, place); } catch { lock (Arriving) Arriving.Remove(place); throw; }
    }
    private void Attempt(Action work)
    {
        try { work(); }
        catch (Exception e)
        {
            Post(Kind.Refuse, _offeredId, Encoding.UTF8.GetBytes(Explain(e)));
            DropIncoming();
            Show(TransferState.Failed, Explain(e));
        }
    }
    private static string Text(byte[] body)
    {
        StringBuilder s = new StringBuilder();
        foreach (char c in Encoding.UTF8.GetString(body, 0, Math.Min(300, body.Length))) s.Append(char.IsControl(c) ? ' ' : c);
        return s.ToString();
    }
    private static byte[] Big(uint n) { return new byte[] { (byte)(n >> 24), (byte)(n >> 16), (byte)(n >> 8), (byte)n }; }
    private void Post(Kind kind, uint id, byte[] body) { _send(Packets.Join(new byte[] { (byte)kind }, Big(id), body ?? new byte[0])); }
}
