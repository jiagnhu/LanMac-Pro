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
        OpenSslCrypto.Use();
        Curve(); Memory(); Policy(); Channel();
        if (args.Length > 1) Swift(args[0], int.Parse(args[1]));
        Sound(args.Length > 1 ? args[0] : null, args.Length > 1 ? int.Parse(args[1]) : 0);
        if (args.Length > 1) Metrics(args[0], int.Parse(args[1]));
        UpdateTests.Run(Path.GetTempPath());
        FileTests.Run(args.Length > 1 ? args[0] : null, args.Length > 1 ? int.Parse(args[1]) : 0);
        Console.WriteLine("PASS " + _checks + " Windows link and file checks");
        return 0;
    }

    // RFC 7748, sections 5.2 and 6.1
    private static void Curve()
    {
        Check(Same(X25519.Multiply(Hex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"), Hex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")),
                   Hex("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")), "first vector");
        Check(Same(X25519.Multiply(Hex("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d"), Hex("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")),
                   Hex("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957")), "second vector");
        byte[] a = Hex("77076d0a7318a57d3c16c17251b26645446a8cd3f7a1f5b8a5c1e2b7f3e7c0a1"), b = X25519.NewPrivate();
        Check(Same(X25519.Multiply(a, X25519.Public(b)), X25519.Multiply(b, X25519.Public(a))), "both sides agree");
        byte[] k = Hex("0900000000000000000000000000000000000000000000000000000000000000"), u = k;
        for (int i = 0; i < 1000; i++) { byte[] next = X25519.Multiply(k, u); u = k; k = next; }
        Check(Same(k, Hex("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")), "a thousand rounds");
        foreach (byte weak in new byte[] { 0, 1 })
        {
            byte[] point = new byte[32]; point[0] = weak; bool refused = false;
            try { new LinkKeys(a, X25519.Public(a), point, true); } catch (System.Security.Cryptography.CryptographicException) { refused = true; }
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
    }

    // Packets that were tampered with.
    private static void Channel()
    {
        byte[] a = X25519.NewPrivate(), b = X25519.NewPrivate();
        LinkKeys viewer = new LinkKeys(a, X25519.Public(a), X25519.Public(b), false), host = new LinkKeys(b, X25519.Public(b), X25519.Public(a), true);
        MemoryStream wire = new MemoryStream();
        PacketChannel sender = new PacketChannel(wire, viewer);
        List<long> ends = new List<long>();
        foreach (int size in new int[] { 0, 1, 70000 }) { sender.Send(0x21, new byte[size]); ends.Add(wire.Length); }
        byte[] good = wire.ToArray();
        Func<byte[], int> opens = data =>
        {
            PacketChannel reader = new PacketChannel(new MemoryStream(data), host);
            byte[] buf = null; byte type; int count, n = 0;
            while (reader.Read(ref buf, Packets.MaxBytes, out type, out count)) { Check(type == 0x21, "type"); n++; }
            return n;
        };
        Check(opens(good) == 3, "all three open");
        byte[] bad = (byte[])good.Clone(); bad[ends[0] + 6] ^= 1;
        Check(opens(bad) == 1, "altered");
        Check(opens(Packets.Slice(good, (int)ends[0], good.Length - (int)ends[0])) == 0, "dropped");
        Check(opens(Packets.Join(Packets.Slice(good, 0, (int)ends[0]), Packets.Slice(good, 0, (int)ends[0]))) == 1, "repeated");
        Check(opens(new byte[] { 0x21, 0, 0, 0, 0 }) == 0, "not encrypted");
        Check(opens(new byte[] { 0x50, 0x7f, 0, 0, 0 }) == 0 && opens(new byte[] { 0x50, 0xff, 0, 0, 0 }) == 0, "absurd length");
        LinkProofs v = viewer.Proofs("Ab3 密码"), h = host.Proofs("Ab3 密码"), wrong = host.Proofs("other");
        Check(v.Accepts(h.Own) && h.Accepts(v.Own), "the same PIN");
        Check(!v.Accepts(v.Own) && !v.Accepts(wrong.Own) && !v.Accepts(null) && !v.Accepts(new byte[0]), "a reflected or wrong proof");
    }

    private static void Metrics(string address, int port)
    {
        foreach (HostMetrics m in new HostMetrics[] { new HostMetrics { Capture = 1.5, Encode = 0, Ack = 12.25, TargetKbps = 9000, InFlight = 3, Replaced = 2 }, new HostMetrics() })
            using (TcpClient tcp = new TcpClient(address, port) { ReceiveTimeout = 10000 })
            {
                tcp.GetStream().WriteByte((byte)'M');
                PacketChannel channel = new PacketChannel(tcp.GetStream());
                byte type; byte[] p;
                channel.Send(0x14, m.ToBytes());
                Check(channel.Read(1024, out type, out p) && type == 0x14, "the Mac answers");
                HostMetrics back = HostMetrics.Parse(p, p.Length);
                Check(back != null && back.Capture == m.Capture && back.Wait == null && back.Encode == m.Encode && back.Write == null && back.Ack == m.Ack && back.TargetKbps == m.TargetKbps && back.InFlight == m.InFlight && back.Replaced == m.Replaced, "the Mac reads the numbers");
            }
        Check(HostMetrics.Parse(new byte[] { 1, 2 }, 2) == null, "broken numbers");
    }
    private static short[] Tone(int packet)
    {
        short[] pcm = new short[960];
        for (int i = 0; i < 480; i++)
        {
            double t = (packet * 480 + i) / 48000.0;
            pcm[2 * i] = (short)(12000 * Math.Sin(2 * Math.PI * 440 * t)); pcm[2 * i + 1] = (short)(9000 * Math.Sin(2 * Math.PI * 1000 * t));
        }
        return pcm;
    }
    // Signal to noise in dB, for left or right, with the given delay in frames. Halving the
    // rate delays the sound by a part of a frame.
    private static double Quality(List<short> got, int channel, double delay)
    {
        double signal = 0, noise = 0;
        for (int i = 960; i < got.Count / 2 - 10; i++)
        {
            double want = (channel == 0 ? 12000 : 9000) * Math.Sin(2 * Math.PI * (channel == 0 ? 440 : 1000) * (i - delay) / 48000), off = got[2 * i + channel] - want;
            signal += want * want; noise += off * off;
        }
        return 10 * Math.Log10(signal / Math.Max(noise, 1));
    }
    private static double Best(List<short> got, int channel) { double best = -99; for (int d = 0; d < 14; d++) best = Math.Max(best, Quality(got, channel, d / 2.0)); return best; }

    private static void Sound(string address, int port)
    {
        foreach (bool slow in new bool[] { false, true })
        {
            PlainAudio.Packer packer = new PlainAudio.Packer(slow);
            PlainAudio.Unpacker unpacker = new PlainAudio.Unpacker();
            List<short> got = new List<short>();
            for (int n = 0; n < 20; n++) { byte[] p = packer.Pack(Tone(n)); Check(p.Length == (slow ? 247 : 1921), "packet size"); got.AddRange(unpacker.Unpack(p, p.Length)); }
            for (int c = 0; c < 2; c++) { Console.WriteLine("  " + (slow ? "ADPCM " : "PCM ") + Best(got, c).ToString("0.0") + " dB"); Check(Best(got, c) > (slow ? 25 : 75), "sound quality here, " + Best(got, c) + " dB"); }
            if (address == null) continue;
            using (TcpClient tcp = new TcpClient(address, port) { NoDelay = true, ReceiveTimeout = 10000 })
            {
                Stream s = tcp.GetStream(); s.WriteByte((byte)'S');
                PacketChannel channel = LinkOffer.Send(s).Channel;
                byte type; byte[] back; got.Clear(); packer = new PlainAudio.Packer(slow);
                for (int n = 0; n < 20; n++)
                {
                    channel.Send(PlainAudio.Packet, packer.Pack(Tone(n)));
                    Check(channel.Read(Packets.MaxBytes, out type, out back) && back.Length == (slow ? 247 : 1921), "sound comes back");
                    got.AddRange(unpacker.Unpack(back, back.Length));
                }
                for (int c = 0; c < 2; c++) Check(Best(got, c) > (slow ? 20 : 70), "sound quality through the Mac, " + Best(got, c) + " dB");
                channel.Send(PlainAudio.Packet, new byte[] { 2, 0, 0, 89, 0, 0, 0 });
                Check(channel.Read(1024, out type, out back) && back.Length == 0, "a broken packet is left out");
            }
        }
        Check(new PlainAudio.Unpacker().Unpack(new byte[247], 247) == null && new PlainAudio.Unpacker().Unpack(new byte[0], 0) == null, "broken sound");
        // 44.1 kHz becomes 48 kHz, and silence is not sent for long.
        PlainAudio.Collector collector = new PlainAudio.Collector(false);
        int packets = 0;
        for (int i = 0; i < 44100; i++) { float v = (float)Math.Sin(i * 0.05); collector.Add(v, v, 44100, p => packets++); }
        Check(packets == 100 || packets == 99, "a second is a hundred packets, not " + packets);
        packets = 0;
        for (int i = 0; i < 96000; i++) collector.Add(0, 0, 48000, p => packets++);
        Check(packets >= 48 && packets <= 51, "silence stops after half a second, not " + packets);
    }

    // Swift opens a connection per case and says which side it plays.
    private static void Swift(string address, int port)
    {
        Func<Stream> open = () => { TcpClient c = new TcpClient(address, port); c.NoDelay = true; c.ReceiveTimeout = c.SendTimeout = 10000; return c.GetStream(); };
        // This side is the viewer.
        using (Stream s = open())
        {
            s.WriteByte((byte)'H');
            LinkOffer offer = LinkOffer.Send(s);
            Check(offer.Answer == LinkAnswer.Ready, "Mac host agrees on keys");
            LinkProofs proofs = offer.Keys.Proofs("Ab3 密码");
            offer.Channel.Send(1, proofs.Own);
            byte type; byte[] body;
            Check(offer.Channel.Read(1024, out type, out body) && type == Packets.HostProof && proofs.Accepts(body), "Mac host proves the PIN");
            Echo(offer.Channel);
        }
        // This side is the host.
        using (Stream s = open())
        {
            s.WriteByte((byte)'V');
            byte type; byte[] body;
            Check(new PacketChannel(s).Read(1024, out type, out body) && type == Packets.KeyReq, "Mac viewer offers keys");
            LinkOffer offer = LinkOffer.Accept(s, body);
            LinkProofs proofs = offer.Keys.Proofs("Ab3 密码");
            Check(offer.Channel.Read(1024, out type, out body) && type == 1 && proofs.Accepts(body), "Mac viewer proves the PIN");
            offer.Channel.Send(Packets.HostProof, proofs.Own);
            Echo(offer.Channel);
        }
        using (Stream s = open()) { s.WriteByte((byte)'C'); Check(LinkOffer.Send(s).Answer == LinkAnswer.Unsupported, "an old version hangs up"); }
        using (Stream s = open()) { s.WriteByte((byte)'E'); LinkOffer o = LinkOffer.Send(s); Check(o.Answer == LinkAnswer.Refused && o.Reason == "稍后再试", "a reason is passed on"); }
    }
    private static void Echo(PacketChannel channel)
    {
        Random random = new Random(7);
        foreach (int size in new int[] { 0, 1, 15, 16, 17, 5000, 1000000 })
        {
            byte[] data = new byte[size]; random.NextBytes(data);
            channel.Send(0x10, data);
            byte type; byte[] back;
            Check(channel.Read(Packets.MaxBytes, out type, out back) && type == 0x11 && Same(data, back), size + " bytes there and back");
        }
    }
}
