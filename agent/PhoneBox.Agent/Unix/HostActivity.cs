using System.Diagnostics;
using System.Text.Json;
using Microsoft.AspNetCore.Http.Features;

namespace PhoneBox.Agent;

/// <summary>
/// PhoneBox Seguro: the song playing in Spotify and the Claude Code sessions of the Windows computer, sent to the agent in
/// its container by scripts/seguro/metricas.ps1 like the numbers of <see cref="HostMetrics"/>. They feed the Synced lyrics
/// and AI sessions widgets. Both endpoints exist only in the container, on the local port, behind the local key. Of a
/// session only its name, folder name, state and times arrive: no path, no prompt, no reply.
/// </summary>
internal static class HostActivity
{
    public const string MediaEndpoint = "/api/host/media", SessionsEndpoint = "/api/host/sessions";
    private const int MaxBody = 64 * 1024, MaxSessions = 40;
    private const long MaxTrackMs = 24 * 3600_000L;

    public sealed record Media(string? App, string? Title, string? Artist, string? Album, bool Playing, double? PosMs, double? DurMs);
    public sealed record Session(string? Id, string? Name, string? Project, string? Status, string? WaitingFor, long? Since, long? StartedAt, bool Prompted = false);

    /// <summary>The song as the widgets take it, or null when nothing is playing. It cannot be controlled from the phone.</summary>
    public static MediaSnapshot? ToSnapshot(Media m)
    {
        var title = HostMetrics.Text(m.Title, "", 200);
        if (title.Length == 0) return null;
        var length = Ms(m.DurMs);
        var position = length > 0 ? Math.Min(Ms(m.PosMs), length) : Ms(m.PosMs);
        return new MediaSnapshot(HostMetrics.Text(m.App, "Spotify"), title, HostMetrics.Text(m.Artist, "", 200), HostMetrics.Text(m.Album, "", 200),
            m.Playing, position, length, ArtId: 0, CanSeek: false) { SampledAt = Stopwatch.GetTimestamp() };
    }

    public static IReadOnlyList<AgentSession> ToSessions(Session?[] sessions) =>
        sessions.OfType<Session>().Where(s => HostMetrics.Text(s.Id, "").Length > 0).DistinctBy(s => s.Id).Take(MaxSessions).Select(s =>
        {
            var project = HostMetrics.Text(s.Project, "?");
            var name = HostMetrics.Text(s.Name, project, 120);
            return new AgentSession("claude:" + HostMetrics.Text(s.Id, ""), "claude", name, project,
                s.Status is "busy" or "waiting" or "shell" or "idle" ? s.Status : "unknown",
                HostMetrics.Text(s.WaitingFor, "", 120) is { Length: > 0 } reason ? reason : null,
                Math.Max(0, s.Since ?? 0), Math.Max(0, s.StartedAt ?? 0),
                // idle after a prompt: its turn is over. Without one it was only opened
                Outcome: s is { Status: "idle", Prompted: true } ? "completed" : null, Title: name);
        }).ToList();

    private static long Ms(double? v) => v is { } x && x is > 0 and <= MaxTrackMs ? (long)x : 0;

    public static void Map(IEndpointRouteBuilder app)
    {
        app.MapPost(MediaEndpoint, async (HttpRequest req, MediaMonitor monitor) =>
        {
            if (await Read<Media>(req) is not { } media) return Results.BadRequest();
            monitor.PublishHostMedia(ToSnapshot(media));
            return Results.NoContent();
        });
        app.MapPost(SessionsEndpoint, async (HttpRequest req, SessionMonitor monitor) =>
        {
            if (await Read<Session?[]>(req) is not { } sessions) return Results.BadRequest();
            monitor.PublishHostSessions(ToSessions(sessions));
            return Results.NoContent();
        });
    }

    private static async Task<T?> Read<T>(HttpRequest req) where T : class
    {
        if (req.HttpContext.Features.Get<IHttpMaxRequestBodySizeFeature>() is { IsReadOnly: false } limit) limit.MaxRequestBodySize = MaxBody;
        try { return await req.ReadFromJsonAsync<T>(); }
        catch (Exception ex) when (ex is JsonException or BadHttpRequestException or InvalidOperationException) { return null; }
    }
}
