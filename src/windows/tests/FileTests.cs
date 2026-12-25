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
        public readonly List<FileTransferStatus> States = new List<FileTransferStatus>();
        public readonly List<KeyValuePair<string, string[]>> Got = new List<KeyValuePair<string, string[]>>();
        public End(string name, Action<byte[]> send, long automatic)
        {
            Exchange = new FileExchange(false, send,
                (purpose, files) => { lock (Got) Got.Add(new KeyValuePair<string, string[]>(purpose, files)); return "收到"; },
                s => { lock (States) States.Add(s); }, null, Path.Combine(_work, name), automatic);
        }
        public bool Saw(FileTransferStateKind state, string text) { lock (States) return States.Exists(s => s.Kind == state && (text == null || (s.Title + s.Message).Contains(text))); }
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
        for (int i = 0; i < names.GetLength(0); i++) Check(FileOffer.LocalName(names[i, 0]) == names[i, 1], "name " + names[i, 0] + " became " + FileOffer.LocalName(names[i, 0]));
    }

    private static void Bad()
    {
        foreach (string path in new string[] { "", "/etc", "../x", "a/../b", "a//b", ".", "missing/x", new string('x', 256) })
            Check(!new FileOffer { Purpose = "clipboard", Items = { new FileOffer.Item { Path = path } } }.IsSafe, "refuses " + path);
        Check(!new FileOffer { Purpose = "clipboard", Items = { new FileOffer.Item { Path = "a", Size = long.MaxValue }, new FileOffer.Item { Path = "b", Size = 1 } } }.IsSafe, "overflow");
        Check(!new FileOffer { Purpose = "other", Items = { new FileOffer.Item { Path = "a" } } }.IsSafe, "unknown purpose");
        FileOffer good = new FileOffer { Purpose = "drop", Items = { new FileOffer.Item { Path = "a", Folder = true }, new FileOffer.Item { Path = "a/b\"\\😀", Size = 5 } } };
        FileOffer back = FileOffer.FromJsonBytes(good.ToJsonBytes());
        Check(back != null && back.Items[1].Path == good.Items[1].Path && back.Items[1].Size == 5 && back.Total == 5, "survives JSON");
        FileOffer mac = new FileOffer { Purpose = "clipboard", Items = { new FileOffer.Item { Path = "a:b", Folder = true }, new FileOffer.Item { Path = "a:b/x?" }, new FileOffer.Item { Path = "a:b/x*" }, new FileOffer.Item { Path = "A_B" } } };
        Check(!mac.IsSafe, "names of a Mac");
        mac.UseLocalNames();
        Check(mac.IsSafe && string.Join("|", mac.Items.ConvertAll(x => x.Path).ToArray()) == "a_b|a_b/x_|a_b/x_ 2|A_B 2", "are changed");
        foreach (string path in new string[] { "", "..", "../x", "a/../b", "/etc", "a//b" })
        {
            mac = new FileOffer { Purpose = "clipboard", Items = { new FileOffer.Item { Path = "a", Folder = true }, new FileOffer.Item { Path = path } } };
            mac.UseLocalNames();
            Check(!mac.IsSafe, "still refuses " + path);
        }
        Check(FileOffer.FromJsonBytes(Encoding.UTF8.GetBytes("{\"purpose\":")) == null, "broken JSON");
    }

    private static void Local(string folder, string single)
    {
        End a = null, b = null;
        a = new End("a", p => b.Exchange.Handle(p), 1000000);
        b = new End("b", p => a.Exchange.Handle(p), 1000000);
        a.Exchange.Offer("clipboard", () => new string[] { single });
        Wait("a small copy arrives by itself", () => b.Count == 1 && !a.Exchange.IsDelivering);
        Check(Tree(b.Got[0].Value[0]) == Tree(single), "same content");
        a.Exchange.Offer("clipboard", () => new string[] { folder });
        Wait("a large one waits", () => a.Saw(FileTransferStateKind.Ready, "资料 夹") && b.Saw(FileTransferStateKind.Waiting, "资料 夹"));
        bool? ok = null;
        a.Exchange.WhenDelivered(done => ok = done);
        Wait("until it is pasted", () => ok == true && b.Count == 2);
        Check(Tree(b.Got[1].Value[0]) == Tree(folder), "same folder");
        a.Exchange.Offer("drop", () => new string[] { folder });
        a.Exchange.Offer("drop", () => new string[] { single, single });
        Wait("drops one after another", () => b.Count == 4);
        Check(b.Got[3].Value.Length == 2 && Path.GetFileName(b.Got[3].Value[1]) == "one 2.bin", "the same name twice");
        a.Exchange.Offer("clipboard", () => new string[] { "/does/not/exist" });
        Wait("a missing file", () => a.Saw(FileTransferStateKind.Failed, null) && !a.Exchange.IsDelivering);
        a.Exchange.Offer("clipboard", () => new string[] { folder });
        a.Exchange.Withdraw();
        Wait("withdrawn", () => !a.Exchange.IsDelivering);
        Check(a.Exchange.Handle(new byte[] { 99, 0, 0, 0, 0 }) && a.Exchange.Handle(new byte[2]), "unknown packets are ignored");
        a.Exchange.Close(); b.Exchange.Close();
        Check(Directory.GetDirectories(Path.Combine(_work, "b")).Length <= 5, "old copies are removed");
        string downloads = Path.Combine(_work, "down");
        foreach (string expected in new string[] { "one.bin", "one 2.bin" })
        {
            string copy = Path.Combine(_work, "one.bin"); File.Copy(single, copy);
            WinClipboardFiles.MoveToDownloads(new string[] { copy }, downloads);
            Check(File.Exists(Path.Combine(downloads, expected)) && !File.Exists(copy), "moved to Downloads as " + expected);
        }
    }

    // LinkPeer.swift sends everything back that it receives, then a few names of its own.
    private static void Mac(string address, int port, string folder, string single)
    {
        Socket s = LinkTests.Open(address, port);
        LanProto.SendAll(s, new byte[] { (byte)'F' });
        LinkOfferResult offer = SecureHandshake.OfferEncryption(s);
        Check(offer.Kind == LinkOfferKind.Ready, "keys for files");
        Func<byte, Action<byte[]>> to = type => p => offer.Channel.Send(type, p);
        End copies = new End("m", to(LanProto.PKT_FILE), 50000000), drops = new End("d", to(LanProto.PKT_DROP), 50000000);
        new Thread(() =>
        {
            byte type; byte[] p;
            while (offer.Channel.Read(out type, out p)) (type == LanProto.PKT_FILE ? copies : drops).Exchange.Handle(p);
        }) { IsBackground = true }.Start();

        copies.Exchange.Offer("clipboard", () => new string[] { folder, single });
        Wait("to the Mac and back", () => copies.Count == 1);
        Check(copies.Saw(FileTransferStateKind.Finished, "Mac 收到"), "the Mac confirms");
        Check(Tree(copies.Got[0].Value[0]) == Tree(folder) && Tree(copies.Got[0].Value[1]) == Tree(single), "nothing changed on the way");
        drops.Exchange.Offer("drop", () => new string[] { single });
        Wait("dropped on the Mac", () => drops.Saw(FileTransferStateKind.Finished, "Mac 收到"));
        Wait("names that only a Mac allows", () => copies.Count == 2);
        List<string> names = new List<string>();
        foreach (string f in copies.Got[1].Value) names.Add(Path.GetFileName(f));
        names.Sort(StringComparer.Ordinal);
        Check(string.Join("|", names) == "_con|a_b.txt|a_b 2.txt" || string.Join("|", names) == "_con|a_b 2.txt|a_b.txt", "became " + string.Join("|", names));
        s.Close();
    }
}
