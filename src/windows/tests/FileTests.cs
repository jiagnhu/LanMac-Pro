using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;

// File transfer between two ends in this process, and with the Mac app's code.
internal static class FileTests
{
    private static void Check(bool ok, string what) { LinkTests.Check(ok, what); }
    private static string _work;

    private sealed class End
    {
        public FileExchange Exchange;
        public readonly List<TransferStatus> States = new List<TransferStatus>();
        public readonly List<KeyValuePair<string, List<string>>> Got = new List<KeyValuePair<string, List<string>>>();
        public End(string name, Action<byte[]> send, long automatic)
        {
            Exchange = new FileExchange(false, Path.Combine(_work, name), p => true, send,
                (purpose, files) => { lock (Got) Got.Add(new KeyValuePair<string, List<string>>(purpose, files)); return "收到"; },
                s => { lock (States) States.Add(s); }, automatic);
        }
        public bool Saw(TransferState state, string text) { lock (States) return States.Exists(s => s.State == state && (text == null || s.Text.Contains(text))); }
        public int Count { get { lock (Got) return Got.Count; } }
    }
    private static void Wait(string what, Func<bool> ok)
    {
        Stopwatch t = Stopwatch.StartNew();
        while (!ok()) { Check(t.Elapsed.TotalSeconds < 15, what); Thread.Sleep(3); }
        Check(true, what);
    }
    private static string Tree(string path, string name = "")
    {
        if (File.Exists(path)) using (var sha = System.Security.Cryptography.SHA256.Create()) return name + "=" + Convert.ToBase64String(sha.ComputeHash(File.ReadAllBytes(path))) + "\n";
        string all = name + "/\n";
        string[] children = Directory.GetFileSystemEntries(path); Array.Sort(children, StringComparer.Ordinal);
        foreach (string c in children) all += Tree(c, name + "/" + Path.GetFileName(c));
        return all;
    }

    public static void Run(string address, int port)
    {
        _work = Path.Combine(Path.GetTempPath(), "lanmac-" + Guid.NewGuid());
        string source = Path.Combine(_work, "from", "资料 夹"), single = Path.Combine(_work, "from", "one.bin");
        Directory.CreateDirectory(Path.Combine(source, "inner", "empty folder"));
        File.WriteAllText(Path.Combine(source, "空.txt"), "");
        File.WriteAllText(Path.Combine(source, "inner", "a 'b' 😀.txt"), "text");
        byte[] big = new byte[3000001]; new Random(3).NextBytes(big);
        File.WriteAllBytes(Path.Combine(source, "inner", "big.bin"), big);
        File.WriteAllBytes(single, new byte[70000]);
        try
        {
            Names(); Bad(); Local(source, single);
            if (address != null) Mac(address, port, source, single);
        }
        finally { Directory.Delete(_work, true); }
    }

    private static void Names()
    {
        string[,] names = { { "a:b?.txt", "a_b_.txt" }, { "..\\x", ".._x" }, { "end. ", "end" }, { "con.txt", "_con.txt" }, { "COM1", "_COM1" }, { "console", "console" }, { "...", "_" }, { "e\u0301", "\u00e9" }, { "tab\t", "tab_" } };
        for (int i = 0; i < names.GetLength(0); i++) Check(FileSink.LocalName(names[i, 0]) == names[i, 1], "name " + names[i, 0] + " became " + FileSink.LocalName(names[i, 0]));
        string text = Encoding.Unicode.GetString(WinClipboard.DropList(new List<string> { "C:\\a", "C:\\b" }), 20, 22);
        Check(text == "C:\\a\0C:\\b\0\0", "list of dropped files");
        Check(WinClipboard.PngPixels(new byte[40]) == 0, "not a picture");
    }

    private static void Bad()
    {
        foreach (string path in new string[] { "", "/etc", "../x", "a/../b", "a//b", ".", "missing/x", new string('x', 256) })
            Check(!new FileOffer { Purpose = "clipboard", Items = { new FileItem { Path = path } } }.IsSafe, "refuses " + path);
        Check(!new FileOffer { Purpose = "clipboard", Items = { new FileItem { Path = "a", Size = long.MaxValue }, new FileItem { Path = "b", Size = 1 } } }.IsSafe, "overflow");
        Check(!new FileOffer { Purpose = "other", Items = { new FileItem { Path = "a" } } }.IsSafe, "unknown purpose");
        FileOffer good = new FileOffer { Purpose = "drop", Items = { new FileItem { Path = "a", Folder = true }, new FileItem { Path = "a/b\"\\😀", Size = 5 } } };
        FileOffer back = FileOffer.FromJson(good.ToJson());
        Check(good.IsSafe && back.IsSafe && back.Items[1].Path == good.Items[1].Path && back.Items[1].Size == 5 && back.Total == 5, "survives JSON");
        Check(FileOffer.FromJson(Encoding.UTF8.GetBytes("{\"purpose\":")) == null, "broken JSON");
    }

    private static void Local(string folder, string single)
    {
        End a = null, b = null;
        a = new End("a", p => b.Exchange.Handle(p, p.Length), 1000000);
        b = new End("b", p => a.Exchange.Handle(p, p.Length), 1000000);
        a.Exchange.Offer("clipboard", () => new List<string> { single });
        Wait("a small copy arrives by itself", () => b.Count == 1 && !a.Exchange.IsDelivering);
        Check(Tree(b.Got[0].Value[0]) == Tree(single), "same content");
        a.Exchange.Offer("clipboard", () => new List<string> { folder });
        Wait("a large one waits", () => a.Saw(TransferState.Ready, "资料 夹") && b.Saw(TransferState.Waiting, "资料 夹"));
        bool? ok = null;
        a.Exchange.WhenDelivered(done => ok = done);
        Wait("until it is pasted", () => ok == true && b.Count == 2);
        Check(Tree(b.Got[1].Value[0]) == Tree(folder), "same folder");
        a.Exchange.Offer("drop", () => new List<string> { folder });
        a.Exchange.Offer("drop", () => new List<string> { single, single });
        Wait("drops one after another", () => b.Count == 4);
        Check(b.Got[3].Value.Count == 2 && Path.GetFileName(b.Got[3].Value[1]) == "one 2.bin", "the same name twice");
        a.Exchange.Offer("clipboard", () => new List<string> { "/does/not/exist" });
        Wait("a missing file", () => a.Saw(TransferState.Failed, null) && !a.Exchange.IsDelivering);
        a.Exchange.Offer("clipboard", () => new List<string> { folder });
        a.Exchange.Withdraw();
        Wait("withdrawn", () => !a.Exchange.IsDelivering);
        Check(a.Exchange.Handle(new byte[] { 99, 0, 0, 0, 0 }, 5) && a.Exchange.Handle(new byte[2], 2), "unknown packets are ignored");
        a.Exchange.Close(); b.Exchange.Close();
        Check(Directory.GetDirectories(Path.Combine(_work, "b")).Length <= 5, "old copies are removed");
        string downloads = Path.Combine(_work, "down");
        foreach (string expected in new string[] { "one.bin", "one 2.bin" })
        {
            string copy = Path.Combine(_work, "one.bin"); File.Copy(single, copy);
            WinClipboard.MoveInto(downloads, new List<string> { copy });
            Check(File.Exists(Path.Combine(downloads, expected)) && !File.Exists(copy), "moved to Downloads as " + expected);
        }
    }

    // LinkPeer.swift sends everything back that it receives, then a few names of its own.
    private static void Mac(string address, int port, string folder, string single)
    {
        TcpClient tcp = new TcpClient(address, port) { NoDelay = true, ReceiveTimeout = 20000, SendTimeout = 10000 };
        Stream s = tcp.GetStream();
        s.WriteByte((byte)'F');
        LinkOffer offer = LinkOffer.Send(s);
        Check(offer.Answer == LinkAnswer.Ready, "keys for files");
        object gate = new object();
        Func<byte, Action<byte[]>> to = type => p => { lock (gate) { try { offer.Channel.Send(type, p); } catch (Exception) { } } };
        End copies = new End("m", to(FileExchange.PktFile), 50000000), drops = new End("d", to(FileExchange.PktDrop), 50000000);
        new Thread(() =>
        {
            byte[] buf = null; byte type; int count;
            try { while (offer.Channel.Read(ref buf, Packets.MaxBytes, out type, out count)) (type == FileExchange.PktFile ? copies : drops).Exchange.Handle(buf, count); }
            catch (Exception) { }
        }) { IsBackground = true }.Start();

        copies.Exchange.Offer("clipboard", () => new List<string> { folder, single });
        Wait("to the Mac and back", () => copies.Count == 1);
        Check(copies.Saw(TransferState.Finished, "Mac 收到"), "the Mac confirms");
        Check(Tree(copies.Got[0].Value[0]) == Tree(folder) && Tree(copies.Got[0].Value[1]) == Tree(single), "nothing changed on the way");
        drops.Exchange.Offer("drop", () => new List<string> { single });
        Wait("dropped on the Mac", () => drops.Saw(TransferState.Finished, "Mac 收到"));
        Wait("names that only a Mac allows", () => copies.Count == 2);
        List<string> names = new List<string>();
        foreach (string f in copies.Got[1].Value) names.Add(Path.GetFileName(f));
        names.Sort(StringComparer.Ordinal);
        Check(string.Join("|", names) == "_con|a_b.txt|a_b 2.txt" || string.Join("|", names) == "_con|a_b 2.txt|a_b.txt", "became " + string.Join("|", names));
        tcp.Close();
    }
}
