using System;

// How a connection to a remote screen ended.
internal enum LinkEnd
{
    Lost,       // It broke, or nobody answered.
    Restarting, // The host said that it is about to restart.
    Final       // Ended on purpose, or trying again cannot help.
}

// Decides whether and when to connect again. Only after a connection has worked, so a
// wrong address or PIN is reported at once. Hosts older than 5.0 do not say why they hang
// up. Two viewers would keep pushing each other out, so those are left alone. The same
// rules as in Reconnect.swift. Times are in seconds.
internal sealed class ReconnectPolicy
{
    public const double Limit = 600;
    private static readonly double[] Waits = { 0.5, 1, 2, 4, 8, 15 };
    private double? _began; // of the current connection
    private double? _lost;  // when the trouble started
    private int _tries;
    private bool _worked;

    public void Connected(double now) { _worked = true; _began = now; }

    // Seconds to wait before the next attempt, or null to give up. The trouble started when
    // the host was last heard. After a night's sleep, that was not just now.
    public double? Wait(LinkEnd end, double now, double heard)
    {
        // A connection that breaks right away does not count as recovered.
        if (_began.HasValue && now - _began.Value >= 10) { _lost = null; _tries = 0; }
        _began = null;
        if (!_worked || end == LinkEnd.Final) return null;
        if (!_lost.HasValue) _lost = Math.Min(now, heard);
        if (now - _lost.Value >= Limit) return null;
        return Waits[Math.Min(_tries++, Waits.Length - 1)];
    }
}
