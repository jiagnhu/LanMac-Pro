using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;

// Once a second, from the host (PKT_VIDEO_METRICS). The same names as on the Mac. What a
// host does not measure is left out.
[DataContract]
internal sealed class HostMetrics
{
    [DataMember(Name = "captureMs", EmitDefaultValue = false)] public double? Capture = null;
    [DataMember(Name = "waitMs", EmitDefaultValue = false)] public double? Wait = null;
    [DataMember(Name = "encodeMs", EmitDefaultValue = false)] public double? Encode = null;
    [DataMember(Name = "writeMs", EmitDefaultValue = false)] public double? Write = null;
    [DataMember(Name = "ackMs", EmitDefaultValue = false)] public double? Ack = null;
    [DataMember(Name = "targetKbps")] public int TargetKbps = 0;
    [DataMember(Name = "inFlight")] public int InFlight = 0;
    [DataMember(Name = "replaced")] public int Replaced = 0;
    private static readonly DataContractJsonSerializer Json = new DataContractJsonSerializer(typeof(HostMetrics));

    public byte[] ToBytes() { MemoryStream s = new MemoryStream(); lock (Json) Json.WriteObject(s, this); return s.ToArray(); }
    public static HostMetrics Parse(byte[] p, int count)
    {
        try { lock (Json) return (HostMetrics)Json.ReadObject(new MemoryStream(p, 0, count)); } catch (Exception) { return null; }
    }
}

// The mean of what was measured since it was last taken, in ms. Any thread.
internal sealed class VideoMean
{
    private double _sum; private int _count;
    public void Add(long ticks) { lock (this) { _sum += ticks * 1000.0 / Stopwatch.Frequency; _count++; } }
    public double? Take() { lock (this) { double? mean = _count > 0 ? _sum / _count : (double?)null; _sum = 0; _count = 0; return mean; } }
}
