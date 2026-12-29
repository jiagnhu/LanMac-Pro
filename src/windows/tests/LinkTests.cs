using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

// The parts that do not need Windows: by themselves, and against the Swift code of the Mac
// app when a port is given. tests/link.sh runs both.
internal static class LinkTests
{
    private static int _checks;
    public static void Check(bool ok, string what) { _checks++; if (!ok) { Console.WriteLine("FAIL " + what); Environment.Exit(1); } }
    private static byte[] Hex(string s) { byte[] b = new byte[s.Length / 2]; for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(2 * i, 2), 16); return b; }
    private static bool Same(byte[] a, byte[] b) { return a != null && b != null && Convert.ToBase64String(a) == Convert.ToBase64String(b); }

    private static int Main(string[] args)
    {
        Curve(); Memory(); Policy(); Mesh(); Channel(); Chain();
        if (args.Length > 1) SwiftChain(args[0], int.Parse(args[1]));
        if (args.Length > 1) Swift(args[0], int.Parse(args[1]));
        if (args.Length > 1) { Metrics(args[0], int.Parse(args[1])); Status(args[0], int.Parse(args[1])); }
        UpdateTests.Run(Path.GetTempPath(), File.ReadAllBytes("/tmp/new.exe"), File.ReadAllBytes("/tmp/other.exe"));
        FileTests.Run(args.Length > 1 ? args[0] : null, args.Length > 1 ? int.Parse(args[1]) : 0);
        Console.WriteLine("PASS " + _checks + " Windows link and file checks");
        return 0;
    }

    private static byte[] NewPrivate() { byte[] key, open; X25519.GenerateKeyPair(out key, out open); return key; }
    private static byte[] Slice(byte[] b, long from) { byte[] s = new byte[b.Length - from]; Array.Copy(b, from, s, 0, s.Length); return s; }
    private static byte[] Join(byte[] a, byte[] b) { byte[] s = new byte[a.Length + b.Length]; a.CopyTo(s, 0); b.CopyTo(s, a.Length); return s; }
    public static Socket Open(string address, int port)
    {
        Socket s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true, ReceiveTimeout = 20000, SendTimeout = 10000 };
        s.Connect(address, port);
        return s;
    }
    // Two connected sockets.
    private static void Pair(out Socket a, out Socket b)
    {
        TcpListener l = new TcpListener(IPAddress.Loopback, 0); l.Start();
        a = Open("127.0.0.1", ((IPEndPoint)l.LocalEndpoint).Port); b = l.AcceptSocket(); l.Stop();
    }

    private static byte[] Id(byte n) { byte[] id = new byte[8]; for (int i = 0; i < 8; i++) id[i] = n; return id; }
    // C controls A, A controls B
    private static void Chain()
    {
        ControlChain a = new ControlChain(Id(1)), b = new ControlChain(Id(2)), c = new ControlChain(Id(3));
        Check(!b.IsClosedBy(a.Payload), "A may control B");
        b.SetAbove(a.Payload);
        Check(a.IsClosedBy(b.Payload) && !a.IsClosedBy(c.Payload), "B may not control A in return, but C may");
        a.SetAbove(c.Payload); b.SetAbove(a.Payload);
        Check(c.IsClosedBy(b.Payload) && Same(b.Payload, Join(Id(2), Join(Id(1), Id(3)))), "nor may B control C");
        Check(a.IsClosedBy(a.Payload) && !a.IsClosedBy(new byte[0]), "nobody controls itself, earlier versions say nothing");
        Check(ControlChain.Read(new byte[7], 20).Length == 0 && ControlChain.Read(null, 0).Length == 0 && Same(ControlChain.Read(Join(new byte[20], Join(Id(4), new byte[5])), 20), Id(4)), "whole names only");
        byte[] many = new byte[0]; for (byte i = 10; i < 25; i++) many = Join(many, Id(i));
        Check(!c.IsClosedBy(many) && c.IsClosedBy(Join(many, Id(25))), "not without end");
        a.SetAbove(new byte[0]); Check(Same(a.Payload, Id(1)), "alone again");
    }
    // The Mac adds itself to what it is told, and says whether that closes a circle.
    private static void SwiftChain(string address, int port)
    {
        ControlChain me = new ControlChain(Id(3)); me.SetAbove(Id(4));
        byte[] macId = null;
        foreach (bool closes in new bool[] { false, true })
        {
            using (Socket s = Open(address, port))
            {
                s.Send(new byte[] { (byte)'L' });
                byte type = 0; byte[] p = null;
                Check(LanProto.SendAll(s, LanProto.BuildPacket(LanProto.PKT_CONTROL_CHAIN, closes ? Join(me.Payload, macId) : me.Payload)) && LanProto.ReadPacket(s, out type, out p) && type == LanProto.PKT_CONTROL_CHAIN, "the Mac answers");
                Check((p[0] == 1) == closes, "the Mac sees a circle only if there is one");
                byte[] got = ControlChain.Read(p, 1);
                macId = Slice(got, 0); Array.Resize(ref macId, 8);
                Check(me.IsClosedBy(got), "and Windows sees itself in its answer");
                if (!closes) Check(Same(Slice(got, 8), me.Payload), "nearest first");
            }
        }
    }

    // RFC 7748, sections 5.2 and 6.1
    private static void Curve()
    {
        Check(Same(X25519.ScalarMult(Hex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"), Hex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")),
                   Hex("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")), "first vector");
        Check(Same(X25519.ScalarMult(Hex("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d"), Hex("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")),
                   Hex("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957")), "second vector");
        byte[] a = Hex("77076d0a7318a57d3c16c17251b26645446a8cd3f7a1f5b8a5c1e2b7f3e7c0a1"), b = NewPrivate();
        Check(Same(X25519.ScalarMult(a, X25519.ScalarMultBase(b)), X25519.ScalarMult(b, X25519.ScalarMultBase(a))), "both sides agree");
        byte[] k = Hex("0900000000000000000000000000000000000000000000000000000000000000"), u = k;
        for (int i = 0; i < 1000; i++) { byte[] next = X25519.ScalarMult(k, u); u = k; k = next; }
        Check(Same(k, Hex("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")), "a thousand rounds");
        foreach (byte weak in new byte[] { 0, 1 })
        {
            byte[] point = new byte[32]; point[0] = weak;
            bool refused = LinkKeys.Derive(a, X25519.ScalarMultBase(a), point, true) == null;
            Check(refused, "a weak key is refused");
        }
    }

    private static void Memory()
    {
        string n = "PC " + Guid.NewGuid();
        Check(!LinkMemory.MustEncrypt("10.0.0.1", n) && !LinkMemory.MayUsePlain("10.0.0.1", n), "a new device is asked about");
        LinkMemory.AllowPlain("10.0.0.1:38900", n);
        Check(LinkMemory.MayUsePlain("10.0.0.1", " " + n.ToUpperInvariant()) && !LinkMemory.MayUsePlain("10.0.0.2", n) && !LinkMemory.MayUsePlain("10.0.0.1", "other"), "consent is for that name and address");
        string address = Guid.NewGuid().ToString();
        LinkMemory.UsedEncryption("", n);
        Check(LinkMemory.MustEncrypt("10.0.0.9", n) && !LinkMemory.MayUsePlain("10.0.0.1", n), "encryption wins over consent");
        LinkMemory.UsedEncryption(address, n);
        Check(LinkMemory.MustEncrypt(address, "renamed"), "the address alone is enough");
        LinkMemory.Forget(address, n);
        Check(!LinkMemory.MustEncrypt(address, n) && LinkMemory.MayUsePlain("10.0.0.1", n), "forgotten on request");
    }

    private static void Policy()
    {
        ReconnectPolicy p = new ReconnectPolicy();
        Check(p.Wait(LinkEnd.Lost, 1, 1) == null, "never worked");
        p.Connected(10);
        double[] waits = { 0.5, 1, 2, 4, 8, 15, 15 };
        foreach (double w in waits) Check(p.Wait(LinkEnd.Lost, 30, 30) == w, "waits longer each time");
        Check(p.Wait(LinkEnd.Lost, 629, 629) == 15 && p.Wait(LinkEnd.Lost, 631, 631) == null, "ten minutes at most");
        p = new ReconnectPolicy(); p.Connected(10);
        Check(p.Wait(LinkEnd.Restarting, 12, 12) == 0.5, "a restart");
        p.Connected(13);
        Check(p.Wait(LinkEnd.Lost, 15, 15) == 1, "broke right away");
        p.Connected(20);
        Check(p.Wait(LinkEnd.Lost, 40, 40) == 0.5, "recovered");
        p.Connected(50);
        Check(p.Wait(LinkEnd.Final, 70, 70) == null, "ended on purpose");
        p = new ReconnectPolicy(); p.Connected(10);
        Check(p.Wait(LinkEnd.Lost, 30000, 20) == null, "slept all night");
        p = new ReconnectPolicy(); p.Resume();
        Check(p.Wait(LinkEnd.Lost, 5, null) == 0.5 && p.Wait(LinkEnd.Lost, 9, null) == 1 && p.Wait(LinkEnd.Final, 10, null) == null, "goes on after an update of this app");

        List<ResumedScreen> screens = new List<ResumedScreen> {
            new ResumedScreen { Key = "10.126.126.3", Name = "书房, Mac;", Pin = "k7m4p9x2", Route = "relay 90ms", Wan = true, Relay = true, Big = true, Quality = 3 },
            new ResumedScreen { Key = "192.168.1.5:38901", Name = "PC" } };
        string note = ResumedScreen.Write(screens, 100.9);
        List<ResumedScreen> got = ResumedScreen.Read(note, 130);
        Check(got.Count == 2 && got[0].Key == screens[0].Key && got[0].Name == screens[0].Name && got[0].Pin == screens[0].Pin && got[0].Route == screens[0].Route && got[0].Wan && got[0].Relay && got[0].Big && got[0].Quality == 3, "the new version knows the first screen");
        Check(got[1].Key == screens[1].Key && got[1].Pin == "" && !got[1].Wan && !got[1].Relay && !got[1].Big && got[1].Quality == 0, "and the second");
        Check(ResumedScreen.Read(note, 701).Count == 0 && ResumedScreen.Read(note, 50).Count == 0 && ResumedScreen.Read(null, 1).Count == 0 && ResumedScreen.Read(note + ";x", 130).Count == 0, "not later, and nothing that is damaged");
        Check(ResumedScreen.Write(new List<ResumedScreen>(), 1) == null, "nothing to go on with");
        Environment.SetEnvironmentVariable(ResumedScreen.Variable, ResumedScreen.Write(screens, LanProto.SteadyTime()));
        Check(ResumedScreen.Take().Count == 2 && ResumedScreen.Take().Count == 0 && Environment.GetEnvironmentVariable(ResumedScreen.Variable) == null, "once");

        LanHost pc = LanHost.Parse("LANMAC_HOST|[Win] PC|38900|b2", "192.168.1.7");
        Check(pc.Name == "PC" && pc.Windows && pc.Id == "b2" && LanHost.Parse("LANMAC_DISCOVER", "1.1.1.1") == null && LanHost.Parse("LANMAC_HOST|[Mac] old", "1.1.1.1").Id == "", "who answered");
        List<LanHost> heard = new List<LanHost> { pc, LanHost.Parse("LANMAC_HOST|[Win] me|38900|me", "192.168.1.2"), LanHost.Parse("LANMAC_HOST|[Win] me|38900|me", "192.168.1.3"),
            LanHost.Parse("LANMAC_HOST|[Mac] Air|38900|a1", "192.168.1.9"), LanHost.Parse("LANMAC_HOST|[Win] PC|38900|b2", "192.168.1.8") };
        Func<string[], string> ips = inUse => string.Join(" ", LanHost.Others(heard, "me", "192.168.1.2", inUse).ConvertAll(h => h.Ip).ToArray());
        Check(ips(new string[0]) == "192.168.1.9 192.168.1.7", "neither this computer nor anything twice");
        Check(ips(new[] { "192.168.1.8" }) == "192.168.1.9 192.168.1.8", "the address in use is kept");
        Check(KnownDevices.MeshName("My Mac/2") == "my-mac-2", "the same computer in the mesh");

        KnownDevices known = new KnownDevices();
        known.Remember(new KnownDevice { Key = "192.168.1.5", Id = "a1", Name = "书房, Air;" });
        known.Remember(new KnownDevice { Key = "192.168.1.6", Name = "PC", Windows = true, Wan = true, Relay = true });
        known.Remember(new KnownDevice { Key = "192.168.1.5", Name = "书房, Air;" });
        KnownDevices again = KnownDevices.Read(known.Write());
        Check(again.List.Count == 2 && again.List[0].Key == "192.168.1.5" && again.List[0].Id == "a1" && again.List[0].Name == "书房, Air;" && !again.List[0].Windows
            && again.List[1].Windows && again.List[1].Wan && again.List[1].Relay, "still known after a restart, once, the latest first");
        Check(KnownDevices.Read(null).List.Count == 0 && KnownDevices.Read("x;" + known.Write()).List.Count == 2, "nothing at first, and nothing that is damaged");
        Check(known.Follow(heard, k => true).Count == 0, "not while it is connected");
        List<KeyValuePair<string, KnownDevice>> moves = known.Follow(heard, k => false);
        Check(moves.Count == 2 && moves[0].Key == "192.168.1.5" && known.List[0].Key == "192.168.1.9" && known.List[1].Key == "192.168.1.7" && known.List[1].Id == "b2", "found at its new address");
        Check(known.Follow(heard, k => false).Count == 0 && known.Follow(new List<LanHost>(), k => false).Count == 0 && known.List.Count == 2, "stays when nothing has changed, or when it is off");
        known = new KnownDevices();
        known.Remember(new KnownDevice { Key = "192.168.1.9", Name = "Air" }); known.Remember(new KnownDevice { Key = "10.126.126.3", Id = "b2", Name = "PC" }); known.Remember(new KnownDevice { Key = "192.168.1.20:38901", Name = "PC", Windows = true });
        Check(known.Follow(heard, k => false).Count == 0 && known.List[2].Id == "a1", "learns the ID, and leaves the mesh and forwarded ports alone");
        known = new KnownDevices();
        known.Remember(new KnownDevice { Key = "192.168.1.9", Id = "gone", Name = "Other" }); known.Remember(new KnownDevice { Key = "192.168.1.5", Id = "a1", Name = "Air" });
        Check(known.Follow(heard, k => false).Count == 1 && known.List.Count == 1 && known.List[0].Id == "a1", "an address belongs to one");
        Func<string, string, LanHost> peer = (ip, name) => new LanHost { Ip = ip, Name = name };
        known = new KnownDevices();
        known.Remember(new KnownDevice { Key = "10.126.126.2", Id = "a1", Name = "My Air" }); known.Remember(new KnownDevice { Key = "10.126.126.3", Id = "b2", Name = "PC", Windows = true }); known.Remember(new KnownDevice { Key = "192.168.1.5", Name = "mini" });
        List<LanHost> swapped = new List<LanHost> { peer("10.126.126.3", "My-Air"), peer("10.126.126.2", "PC"), peer("10.126.126.4", "mini") };
        Check(known.FollowMesh(swapped, k => k == "10.126.126.3").Count == 0, "not while one of them is connected");
        moves = known.FollowMesh(swapped, k => false);
        Check(moves.Count == 2 && moves[0].Key == "10.126.126.3" && known.List.Count == 3 && known.List[0].Key == "192.168.1.5" && known.List[1].Key == "10.126.126.2" && known.List[1].Id == "b2" && known.List[2].Key == "10.126.126.3" && known.List[2].Id == "a1", "two have changed places in the mesh");
        Check(known.FollowMesh(swapped, k => false).Count == 0 && known.FollowMesh(new List<LanHost>(), k => false).Count == 0 && known.List.Count == 3, "and stay there");
        known.Remember(new KnownDevice { Key = "10.126.126.7", Id = "a2", Name = "My Air" });
        Check(known.FollowMesh(new List<LanHost> { peer("10.126.126.3", "My-Air") }, k => false).Count == 0 && known.FollowMesh(new List<LanHost> { peer("10.126.126.8", "My-Air"), peer("10.126.126.9", "My-Air") }, k => false).Count == 0 && known.List.Count == 4, "two of the same name are not mixed up");
        for (int i = 0; i < 40; i++) known.Remember(new KnownDevice { Key = "192.168.2." + i });
        known.Forget("192.168.2.39");
        Check(known.List.Count == KnownDevices.Limit - 1 && known.List[0].Key == "192.168.2.38", "not without end, and forgotten");
    }

    private static void Mesh()
    {
        const string pairing = "LMESH-bGFubWFjLTFhMmIzYzRkCjAwMTEyMjMzNDQ1NTY2Nzc4ODk5YWFiYmNjZGRlZWZm5thOwg"; // the same in main.swift of the Mac
        Func<MeshIdentity, string> both = m => m == null ? null : m.Name + "/" + m.Secret;
        const string known = "lanmac-1a2b3c4d/00112233445566778899aabbccddeeff";
        Check(MeshIdentity.From("lanmac-1a2b3c4d", "00112233445566778899aabbccddeeff").Code == pairing && both(MeshIdentity.FromCode(pairing)) == known, "the pairing code that the Mac makes and reads");
        Check(both(MeshIdentity.FromCode("配对码：" + pairing + "，发给你了")) == known && both(MeshIdentity.FromCode("LMESH-bGFubWFjLTFhMmIzYzRkCjAwMTEyMjMzND\r\n  Q1NTY2Nzc4ODk5YWFiYmNjZGRlZWZm5thOwg\r\n")) == known, "in a message, or broken into lines");
        foreach (string bad in new[] { null, "", "LMESH-", pairing.Substring(0, pairing.Length - 1), pairing.Substring(1), pairing.Replace("bGFu", "bGFv"), pairing + "A" }) Check(MeshIdentity.FromCode(bad) == null, "damaged code");
        HashSet<string> secrets = new HashSet<string>();
        for (int i = 0; i < 50; i++)
        {
            MeshIdentity m = MeshIdentity.Create();
            Check(secrets.Add(m.Secret) && m.Secret.Length == 32 && m.Name.Length == 15 && both(MeshIdentity.FromCode(m.Code)) == both(m) && both(MeshIdentity.Read(m.Write())) == both(m), "every new mesh is another one");
        }
        Check(both(MeshIdentity.Read("# mine\r\nNETWORK_NAME = \"home\"\r\n net_secret='a b=c'\r\n")) == "home/a b=c", "mesh.conf written by hand");
        Check(MeshIdentity.Read("network_name = YOUR_NAME\nnetwork_secret = x") == null && MeshIdentity.Read("network_name = x") == null && MeshIdentity.Read(null) == null, "not the example, nor half of it");
        foreach (string bad in new[] { "", "a\"\n[flags]", "a\\", "a\nb", new string('x', 257) }) Check(MeshIdentity.From("x", bad) == null && MeshIdentity.From(bad, "x") == null, "nothing that would change the settings of the tunnel");
    }

    // Packets that were tampered with.
    private static void Channel()
    {
        byte[] a = NewPrivate(), b = NewPrivate(), openA = X25519.ScalarMultBase(a), openB = X25519.ScalarMultBase(b);
        Func<LinkKeys> hostKeys = () => LinkKeys.Derive(b, openB, openA, true);
        LinkKeys viewer = LinkKeys.Derive(a, openA, openB, false), host = hostKeys();
        List<long> ends = new List<long>();
        byte[] good;
        Socket near, far; Pair(out near, out far);
        PacketChannel sender = new PacketChannel(near, viewer);
        long total = 0;
        foreach (int size in new int[] { 0, 1, 70000 }) { Check(sender.Send(0x21, new byte[size]), "sent"); total += 5 + 1 + size + 16; ends.Add(total); }
        good = new byte[total];
        Check(LanProto.RecvExact(far, good, 0, good.Length), "as long as expected");
        near.Close(); far.Close();
        Func<byte[], int> opens = data =>
        {
            Socket from, to; Pair(out from, out to);
            LanProto.SendAll(from, data); from.Shutdown(SocketShutdown.Send);
            PacketChannel reader = new PacketChannel(to, hostKeys());
            byte type; byte[] body; int n = 0;
            while (reader.Read(out type, out body)) { Check(type == 0x21, "type"); n++; }
            from.Close(); to.Close();
            return n;
        };
        Check(opens(good) == 3, "all three open");
        byte[] bad = (byte[])good.Clone(); bad[ends[0] + 6] ^= 1;
        Check(opens(bad) == 1, "altered");
        Check(opens(Slice(good, ends[0])) == 0, "dropped");
        byte[] first = new byte[ends[0]]; Array.Copy(good, first, first.Length);
        Check(opens(Join(first, first)) == 1, "repeated");
        Check(opens(new byte[] { 0x21, 0, 0, 0, 0 }) == 0, "not encrypted");
        Check(opens(new byte[] { 0x50, 0x7f, 0, 0, 0 }) == 0 && opens(new byte[] { 0x50, 0xff, 0, 0, 0 }) == 0, "absurd length");
        LinkProofs v = viewer.Proofs("Ab3 密码"), h = host.Proofs("Ab3 密码"), wrong = host.Proofs("other");
        Check(v.Accepts(h.Own) && h.Accepts(v.Own), "the same PIN");
        Check(!v.Accepts(v.Own) && !v.Accepts(wrong.Own) && !v.Accepts(null) && !v.Accepts(new byte[0]), "a reflected or wrong proof");
    }

    private static void Metrics(string address, int port)
    {
        foreach (HostMetrics m in new HostMetrics[] { new HostMetrics { Capture = 1.5, Encode = 0, Ack = 12.25, TargetKbps = 9000, InFlight = 3, Replaced = 2 }, new HostMetrics() })
            using (Socket s = Open(address, port))
            {
                LanProto.SendAll(s, new byte[] { (byte)'M' });
                PacketChannel channel = new PacketChannel(s);
                byte type; byte[] p;
                channel.Send(LanProto.PKT_VIDEO_METRICS, m.ToBytes());
                Check(channel.Read(out type, out p) && type == LanProto.PKT_VIDEO_METRICS, "the Mac answers");
                HostMetrics back = HostMetrics.Parse(p, p.Length);
                Check(back != null && back.Capture == m.Capture && back.Wait == null && back.Encode == m.Encode && back.Write == null && back.Ack == m.Ack && back.TargetKbps == m.TargetKbps && back.InFlight == m.InFlight && back.Replaced == m.Replaced, "the Mac reads the numbers");
            }
        Check(HostMetrics.Parse(new byte[] { 1, 2 }, 2) == null, "broken numbers");
    }
    private static void Status(string address, int port)
    {
        using (Socket s = Open(address, port))
        {
            LanProto.SendAll(s, new byte[] { (byte)'T' });
            PacketChannel channel = new PacketChannel(s);
            byte type; byte[] p; HostControlStatus mac;
            channel.Send(LanProto.PKT_CONTROL_STATUS, new HostControlStatus { CanPost = true, Main = true, Clicks = 258, Sharp = true, Rec709 = true }.ToPayload());
            Check(channel.Read(out type, out p) && Encoding.UTF8.GetString(p) == "true true 258 true false", "the Mac reads a Windows host's status");
            Check(channel.Read(out type, out p) && HostControlStatus.TryParse(p, out mac) && !mac.InputAllowed && mac.Main && mac.Clicks == 513 && mac.Sharp && mac.Gestures && !mac.Rec709, "and its own is read here");
        }
    }

    // Swift opens a connection per case and says which side it plays.
    private static void Swift(string address, int port)
    {
        Func<char, Socket> open = role => { Socket c = Open(address, port); LanProto.SendAll(c, new byte[] { (byte)role }); return c; };
        byte type; byte[] body;
        // This side is the viewer.
        using (Socket s = open('H'))
        {
            LinkOfferResult offer = SecureHandshake.OfferEncryption(s);
            Check(offer.Kind == LinkOfferKind.Ready, "Mac host agrees on keys");
            LinkProofs proofs = offer.Keys.Proofs("Ab3 密码");
            offer.Channel.Send(1, proofs.Own);
            Check(offer.Channel.Read(out type, out body, 1024) && type == LanProto.PKT_HOST_PROOF && proofs.Accepts(body), "Mac host proves the PIN");
            Echo(offer.Channel);
        }
        // This side is the host.
        using (Socket s = open('V'))
        {
            Check(new PacketChannel(s).Read(out type, out body, 1024) && type == LanProto.PKT_KEY_REQ, "Mac viewer offers keys");
            PacketChannel channel; LinkKeys keys;
            Check(SecureHandshake.AcceptEncryption(s, body, out channel, out keys), "keys for a Mac viewer");
            LinkProofs proofs = keys.Proofs("Ab3 密码");
            Check(channel.Read(out type, out body, 1024) && type == 1 && proofs.Accepts(body), "Mac viewer proves the PIN");
            channel.Send(LanProto.PKT_HOST_PROOF, proofs.Own);
            Echo(channel);
        }
        using (Socket s = open('C')) Check(SecureHandshake.OfferEncryption(s).Kind == LinkOfferKind.Unsupported, "an old version hangs up");
        using (Socket s = open('E')) { LinkOfferResult o = SecureHandshake.OfferEncryption(s); Check(o.Kind == LinkOfferKind.Refused && o.RefusedReason == "稍后再试", "a reason is passed on"); }
    }
    private static void Echo(PacketChannel channel)
    {
        Random random = new Random(7);
        foreach (int size in new int[] { 0, 1, 15, 16, 17, 5000, 1000000 })
        {
            byte[] data = new byte[size]; random.NextBytes(data);
            channel.Send(0x10, data);
            byte type; byte[] back;
            Check(channel.Read(out type, out back) && type == 0x11 && Same(data, back), size + " bytes there and back");
        }
    }
}
