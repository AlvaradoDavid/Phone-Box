using Microsoft.AspNetCore.Http.Features;

namespace PhoneBox.Agent;

/// <summary>
/// PhoneBox Seguro: the Windows computer's CPU, memory, GPU, disks and network, sent once every few seconds to the agent in
/// its container by scripts/seguro/metricas.ps1. They feed the same widgets as the agent's own readings. The
/// endpoint exists only in the container, on the local port, behind the local key; the values are only ever shown.
/// </summary>
internal static class HostMetrics
{
    public const string Endpoint = "/api/host/metrics";
    /// <summary>Without a new sample for this long the widgets show no value instead of an old one.</summary>
    public const long StaleMs = 15_000;
    private const int MaxBody = 32 * 1024, MaxGpus = 8, MaxDisks = 26;

    public sealed record Gpu(string? Name, double? Util, double? Temp, double? Power, double? PowerLimit,
        double? VramUsed, double? VramTotal, double? Fan, double? Clock, string? Driver);
    public sealed record Disk(string? Name, double? UsedGb, double? TotalGb);
    public sealed record Sample(double? Cpu, double? CpuTemp, string? CpuName, double? RamUsedGb, double? RamTotalGb,
        double? NetDownBps, double? NetUpBps, double? UptimeSec, Disk?[]? Disks, Gpu?[]? Gpus);

    /// <summary>The sample as the widgets take it, with every value inside its range and every list and text bounded.</summary>
    public static PcSnapshot ToSnapshot(Sample s)
    {
        var gpus = (s.Gpus ?? []).OfType<Gpu>().Take(MaxGpus).Select(g => new GpuInfo(Text(g.Name, "GPU"), Percent(g.Util), Celsius(g.Temp),
            Amount(g.Power), Amount(g.PowerLimit), Amount(g.VramUsed), Amount(g.VramTotal), Percent(g.Fan), Amount(g.Clock),
            Vendor: "nvidia", Source: "nvidia-smi", Driver: g.Driver is null ? null : Text(g.Driver, ""))).ToList();
        var disks = (s.Disks ?? []).OfType<Disk>().Take(MaxDisks).Where(d => Amount(d.TotalGb) > 0)
            .Select(d => new DiskInfo(Text(d.Name, "?"), Math.Min(Amount(d.UsedGb) ?? 0, Amount(d.TotalGb)!.Value), Amount(d.TotalGb)!.Value)).ToList();
        return new PcSnapshot(Percent(s.Cpu), Celsius(s.CpuTemp), Text(s.CpuName, "CPU"), Amount(s.RamUsedGb) ?? 0, Amount(s.RamTotalGb) ?? 0,
            gpus.FirstOrDefault(), Amount(s.NetDownBps) ?? 0, Amount(s.NetUpBps) ?? 0, disks, (long)(Amount(s.UptimeSec) ?? 0), gpus);
    }

    private static double? Percent(double? v) => v is { } x && double.IsFinite(x) ? Math.Round(Math.Clamp(x, 0, 100), 1) : null;
    private static double? Celsius(double? v) => v is { } x && x is > -50 and < 200 ? Math.Round(x, 1) : null;
    private static double? Amount(double? v) => v is { } x && x is >= 0 and < 1e15 ? Math.Round(x, 2) : null;
    internal static string Text(string? v, string fallback, int max = 80)
    {
        var clean = new string((v ?? "").Where(c => !char.IsControl(c)).Take(max).ToArray()).Trim();
        return clean.Length > 0 ? clean : fallback;
    }

    public static void Map(IEndpointRouteBuilder app) =>
        app.MapPost(Endpoint, async (HttpRequest req, SystemMonitor monitor) =>
        {
            if (req.HttpContext.Features.Get<IHttpMaxRequestBodySizeFeature>() is { IsReadOnly: false } limit) limit.MaxRequestBodySize = MaxBody;
            Sample? sample;
            try { sample = await req.ReadFromJsonAsync<Sample>(); }
            catch (Exception ex) when (ex is System.Text.Json.JsonException or BadHttpRequestException or InvalidOperationException) { return Results.BadRequest(); }
            if (sample is null) return Results.BadRequest();
            monitor.PublishHostSample(ToSnapshot(sample));
            return Results.NoContent();
        });
}
