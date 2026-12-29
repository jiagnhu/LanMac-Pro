using System;
using System.Collections.Generic;
using System.Text;

// A computer that answered a scan of the local network.
internal sealed class LanHost
{
    public string Id = "", Name = "", Ip = "";
    public bool Windows;

    // LANMAC_HOST|[Win] name|port|id. null if it is something else.
    public static LanHost Parse(string reply, string ip)
    {
        string[] parts = (reply ?? "").Split('|');
        if (parts.Length < 2 || parts[0] != "LANMAC_HOST") return null;
        bool win = parts[1].StartsWith("[Win] ", StringComparison.Ordinal);
        bool tagged = win || parts[1].StartsWith("[Mac] ", StringComparison.Ordinal);
        return new LanHost { Id = parts.Length >= 4 ? parts[3] : "", Name = tagged ? parts[1].Substring(6) : parts[1], Ip = ip, Windows = win };
    }

    // Without this computer. One that is on the network twice, by cable and by Wi-Fi, counts
    // once: at the address that is in use already.
    public static List<LanHost> Others(List<LanHost> hosts, string me, string myIp, ICollection<string> inUse)
    {
        List<LanHost> found = new List<LanHost>();
        foreach (LanHost h in hosts)
        {
            if (h.Id == me || h.Ip == myIp || h.Ip == "127.0.0.1") continue;
            int i = found.FindIndex(f => f.Ip == h.Ip || (h.Id != "" && f.Id == h.Id));
            if (i < 0) found.Add(h);
            else if (!inUse.Contains(found[i].Ip) && inUse.Contains(h.Ip)) found[i] = h;
        }
        found.Sort((a, b) =>
        {
            int c = string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
            return c != 0 ? c : string.CompareOrdinal(a.Ip, b.Ip);
        });
        return found;
    }
}

// A computer that this one has been connected to. The PIN is kept elsewhere, if at all.
internal sealed class KnownDevice
{
    public string Key = "", Id = "", Name = "";
    public bool Windows, Wan, Relay;

    // Before 5.2.4, Windows makes up a new ID at every start.
    public bool IsSame(LanHost h)
    {
        return (Id != "" && Id == h.Id) || (Windows && h.Windows && string.Equals(Name, h.Name, StringComparison.OrdinalIgnoreCase));
    }
}

internal sealed class KnownDevices
{
    public const int Limit = 30;
    public readonly List<KnownDevice> List = new List<KnownDevice>(); // the latest first

    public static bool IsMesh(string ip)
    {
        return ip.StartsWith("10.126.126.", StringComparison.Ordinal) || ip.StartsWith("10.0.0.", StringComparison.Ordinal);
    }

    // What computers call themselves in the mesh, see WriteEasyTierConfig and the Mac's meshName.
    public static string MeshName(string name)
    {
        StringBuilder s = new StringBuilder();
        foreach (char c in name ?? "") if (s.Length < 30) s.Append(" /:@\"\\".IndexOf(c) >= 0 ? '-' : c);
        return s.ToString().ToLowerInvariant();
    }

    private static string Pack(string s) { return Convert.ToBase64String(Encoding.UTF8.GetBytes(s ?? "")); }
    private static string Unpack(string s) { return Encoding.UTF8.GetString(Convert.FromBase64String(s)); }

    public string Write()
    {
        List<string> all = new List<string>();
        foreach (KnownDevice d in List)
            all.Add(string.Join(",", new string[] { Pack(d.Key), Pack(d.Id), Pack(d.Name), d.Windows ? "1" : "0", d.Wan ? "1" : "0", d.Relay ? "1" : "0" }));
        return string.Join(";", all.ToArray());
    }
    public static KnownDevices Read(string text)
    {
        KnownDevices known = new KnownDevices();
        foreach (string part in (text ?? "").Split(new char[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
        {
            try
            {
                string[] f = part.Split(',');
                known.List.Add(new KnownDevice { Key = Unpack(f[0]), Id = Unpack(f[1]), Name = Unpack(f[2]), Windows = f[3] == "1", Wan = f[4] == "1", Relay = f[5] == "1" });
            }
            catch (Exception) { }
        }
        return known;
    }

    public void Remember(KnownDevice device)
    {
        KnownDevice old = List.Find(d => d.Key == device.Key);
        if (device.Id == "" && old != null) device.Id = old.Id;
        List.RemoveAll(d => d.Key == device.Key || (device.Id != "" && d.Id == device.Id));
        List.Insert(0, device);
        if (List.Count > Limit) List.RemoveRange(Limit, List.Count - Limit);
    }
    public void Forget(string key) { List.RemoveAll(d => d.Key == key); }

    // Routers hand out new addresses now and then. Returns the old address of each device that has moved.
    public List<KeyValuePair<string, KnownDevice>> Follow(List<LanHost> hosts, Predicate<string> busy)
    {
        Dictionary<string, LanHost> targets = new Dictionary<string, LanHost>();
        foreach (KnownDevice d in List)
        {
            if (IsMesh(d.Key) || d.Key.IndexOf(':') >= 0 || busy(d.Key)) continue;
            LanHost there = hosts.Find(h => h.Ip == d.Key);
            if (there != null && (d.Id == "" || d.IsSame(there)))
            {
                if (there.Id != "") d.Id = there.Id;
                continue;
            }
            LanHost host = hosts.Find(h => d.IsSame(h));
            if (host != null && !busy(host.Ip)) targets[d.Key] = host;
        }
        return Move(targets);
    }
    // The mesh does so whenever computers come back in another order, but has no ID for them.
    public List<KeyValuePair<string, KnownDevice>> FollowMesh(List<LanHost> peers, Predicate<string> busy)
    {
        Dictionary<string, LanHost> targets = new Dictionary<string, LanHost>();
        foreach (KnownDevice d in List)
        {
            if (!IsMesh(d.Key) || d.Name == d.Key || busy(d.Key)) continue;
            List<LanHost> same = peers.FindAll(p => MeshName(p.Name) == MeshName(d.Name));
            // Two may have the same name.
            if (same.Count == 1 && same[0].Ip != d.Key && !busy(same[0].Ip) && !List.Exists(o => o.Key == same[0].Ip && MeshName(o.Name) == MeshName(d.Name))) targets[d.Key] = same[0];
        }
        return Move(targets);
    }
    // All at once, since two may have changed places.
    private List<KeyValuePair<string, KnownDevice>> Move(Dictionary<string, LanHost> targets)
    {
        List<KeyValuePair<string, KnownDevice>> moves = new List<KeyValuePair<string, KnownDevice>>();
        HashSet<string> taken = new HashSet<string>();
        foreach (KnownDevice d in List)
        {
            LanHost to;
            if (targets.TryGetValue(d.Key, out to) && taken.Add(to.Ip)) moves.Add(new KeyValuePair<string, KnownDevice>(d.Key, d));
        }
        foreach (KeyValuePair<string, KnownDevice> move in moves)
        {
            LanHost to = targets[move.Key];
            move.Value.Key = to.Ip;
            if (to.Id != "") move.Value.Id = to.Id;
        }
        List.RemoveAll(d => taken.Contains(d.Key) && !moves.Exists(m => m.Value == d));
        return moves;
    }
}
