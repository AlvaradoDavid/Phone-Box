using System.Collections.Concurrent;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace PhoneBox.Agent;

/// <summary>
/// PhoneBox Seguro: a key for the local port (127.0.0.1:8765). Upstream leaves that port open to every program on this
/// computer, and what it serves can change every setting, pair a phone over Wi-Fi or add a command widget that runs
/// PowerShell. Here a request needs the key:
/// <list type="bullet">
/// <item>the browser gets it as an HttpOnly, SameSite=Strict cookie after opening a one-time link (the tray's
/// "Settings", a second start of the agent) or after pasting the key on the page the port shows without it;</item>
/// <item>scripts send it in the X-PhoneBox-Key header, read from local-key.txt next to config.json (in the user's own
/// profile folder, like config.json itself).</item>
/// </list>
/// The coding-agent hooks (/api/hooks/...) stay open, since the hooks written into Claude Code's or Codex's settings
/// carry no key: they only hand the phone a permission prompt and wait for its answer.
/// </summary>
public sealed partial class LocalAuth
{
    public const string CookieName = "phonebox_local";
    public const string HeaderName = "X-PhoneBox-Key";
    public const string AuthPath = "/auth";
    public const string TicketPath = "/auth/ticket";
    public const string KeyFileName = "local-key.txt";
    internal const long TicketLifetimeMs = 2 * 60_000;
    private const int MaxTickets = 32;

    private readonly byte[] _key;
    private readonly ConcurrentDictionary<string, long> _tickets = new();

    /// <summary>The key itself (43 URL-safe characters, 256 bits).</summary>
    public string Key { get; }

    /// <summary>Where the key is kept, for scripts and for a second start of the agent.</summary>
    public string KeyPath { get; }

    [GeneratedRegex("^[A-Za-z0-9_-]{43}$")]
    private static partial Regex KeyFormat();

    /// <summary>Loads the key next to config.json, or makes one the first time (and after a damaged file).</summary>
    public LocalAuth(string configDir) : this(LoadOrCreate(KeyFile(configDir)), KeyFile(configDir)) { }

    internal LocalAuth(string key, string keyPath)
    {
        if (!KeyFormat().IsMatch(key)) throw new ArgumentException("not a PhoneBox local key", nameof(key));
        Key = key;
        KeyPath = keyPath;
        _key = Encoding.ASCII.GetBytes(key);
    }

    public static string KeyFile(string configDir) => Path.Combine(configDir, KeyFileName);

    internal static string NewKey() => Base64Url(RandomNumberGenerator.GetBytes(32));

    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    /// <summary>The key in <paramref name="path"/>, or null when there is none or it is not a key.</summary>
    public static string? ReadKey(string path)
    {
        try
        {
            var text = File.Exists(path) ? File.ReadAllText(path).Trim() : null;
            return text is not null && KeyFormat().IsMatch(text) ? text : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private static string LoadOrCreate(string path)
    {
        if (ReadKey(path) is { } existing) return existing;
        var key = NewKey();
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        AppPaths.WriteAllTextPrivate(path, key);
        return key;
    }

    /// <summary>True for the key, compared in constant time.</summary>
    public bool Matches(string? given) =>
        !string.IsNullOrEmpty(given) && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(given), _key);

    /// <summary>The key in the X-PhoneBox-Key header, or else in the browser's cookie.</summary>
    public bool Authorized(HttpRequest request)
    {
        var header = request.Headers[HeaderName].ToString();
        return header.Length > 0 ? Matches(header) : Matches(request.Cookies[CookieName]);
    }

    /// <summary>Paths the local port serves without the key.</summary>
    public static bool Exempt(PathString path) =>
        path.StartsWithSegments("/api/hooks") || path.Equals(AuthPath, StringComparison.OrdinalIgnoreCase)
        || path.Equals("/favicon.ico", StringComparison.OrdinalIgnoreCase);

    /// <summary>A link that logs the browser in once, within two minutes.</summary>
    public string NewTicket(long nowMs)
    {
        foreach (var (t, expires) in _tickets)
            if (expires < nowMs) _tickets.TryRemove(t, out _);
        // a flood of tickets (each one is a click in the tray, or a request that already had the key) stays bounded
        if (_tickets.Count >= MaxTickets)
            foreach (var t in _tickets.Keys.Take(_tickets.Count - MaxTickets + 1)) _tickets.TryRemove(t, out _);
        var ticket = Base64Url(RandomNumberGenerator.GetBytes(32));
        _tickets[ticket] = nowMs + TicketLifetimeMs;
        return ticket;
    }

    /// <summary>True once for a ticket that has not expired; used, expired and unknown tickets return false.</summary>
    public bool Redeem(string? ticket, long nowMs) =>
        !string.IsNullOrEmpty(ticket) && _tickets.TryRemove(ticket, out var expires) && nowMs <= expires;

    public static string SettingsLink(int port, string ticket) => $"http://127.0.0.1:{port}{AuthPath}?t={Uri.EscapeDataString(ticket)}";

    public string SettingsLink(int port) => SettingsLink(port, NewTicket(Now()));

    public static CookieOptions CookieOptions() => new()
    {
        HttpOnly = true,
        SameSite = SameSiteMode.Strict,
        Path = "/",
        IsEssential = true,
        MaxAge = TimeSpan.FromDays(365),
    };

    internal static long Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    /// <summary>
    /// The routes of the way in, behind the request gate: GET /auth?t=… redeems a one-time link, POST /auth takes the
    /// pasted key (both leave the cookie and go to the settings), and POST /auth/ticket, which needs the key itself,
    /// hands a second start of the agent a link. Only the local port reaches them: the phone's ports serve the phone API.
    /// </summary>
    public static void Map(IEndpointRouteBuilder app)
    {
        app.MapGet(AuthPath, (HttpContext ctx, LocalAuth auth) =>
        {
            if (!auth.Redeem(ctx.Request.Query["t"], Now()))
                return Results.Content(KeyPage(auth.KeyPath, wrongKey: ctx.Request.Query.ContainsKey("t")), "text/html; charset=utf-8", statusCode: 403);
            ctx.Response.Cookies.Append(CookieName, auth.Key, CookieOptions());
            return Results.Redirect("/");
        });
        app.MapPost(AuthPath, async (HttpContext ctx, LocalAuth auth) =>
        {
            var form = ctx.Request.HasFormContentType ? await ctx.Request.ReadFormAsync() : null;
            if (!auth.Matches(form?["key"].ToString().Trim()))
                return Results.Content(KeyPage(auth.KeyPath, wrongKey: true), "text/html; charset=utf-8", statusCode: 403);
            ctx.Response.Cookies.Append(CookieName, auth.Key, CookieOptions());
            ctx.Response.Headers.Location = "/";
            return Results.StatusCode(StatusCodes.Status303SeeOther);
        });
        app.MapPost(TicketPath, (LocalAuth auth) => Results.Text(auth.NewTicket(Now())));
    }

    /// <summary>
    /// A second start of the agent: asks the running one for a ticket with the key from <paramref name="keyPath"/> and
    /// returns the settings link, or the plain address (which shows the key page) when that fails.
    /// </summary>
    public static string LinkFromRunningAgent(int port, string keyPath)
    {
        var plain = $"http://127.0.0.1:{port}/";
        if (ReadKey(keyPath) is not { } key) return plain;
        try
        {
            using var http = new HttpClient(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(3) };
            using var request = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{port}{TicketPath}");
            request.Headers.Add(HeaderName, key);
            using var response = http.Send(request);
            if (response.StatusCode != HttpStatusCode.OK) return plain;
            var ticket = response.Content.ReadAsStringAsync().GetAwaiter().GetResult().Trim();
            return ticket.Length is > 0 and < 100 ? SettingsLink(port, ticket) : plain;
        }
        catch (Exception) { return plain; }
    }

    /// <summary>What the local port shows without the key: how to open the settings, and a field for the key.</summary>
    public static string KeyPage(string keyPath, bool wrongKey) =>
        $$$"""
        <!doctype html>
        <html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>PhoneBox Seguro</title>
        <style>
        :root{color-scheme:light dark;--bg:#f6f6f4;--fg:#1d1d1b;--muted:#5d5d58;--card:#fff;--line:#d9d9d4;--accent:#2f6b4f}
        @media (prefers-color-scheme:dark){:root{--bg:#161615;--fg:#ecece8;--muted:#a3a39c;--card:#20201e;--line:#3a3a36;--accent:#7cc19d}}
        body{margin:0;background:var(--bg);color:var(--fg);font:16px/1.5 system-ui,sans-serif;display:grid;place-items:center;min-height:100vh;padding:16px;box-sizing:border-box}
        main{max-width:520px;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:24px}
        h1{font-size:20px;margin:0 0 8px}p{margin:0 0 12px;color:var(--muted)}code{font-size:13px;word-break:break-all}
        form{display:flex;gap:8px;flex-wrap:wrap}input{flex:1 1 240px;font:inherit;padding:8px 10px;border:1px solid var(--line);border-radius:8px;background:transparent;color:inherit}
        button{font:inherit;padding:8px 14px;border:0;border-radius:8px;background:var(--accent);color:#fff;cursor:pointer}
        .err{color:#c0392b}
        </style></head><body><main>
        <h1>Ajustes protegidos</h1>
        <p>Abre los ajustes desde el icono de PhoneBox en la bandeja de Windows: ese enlace vale una sola vez y deja este navegador autorizado.</p>
        <p>También puedes pegar la clave del archivo <code>{{{WebUtility.HtmlEncode(keyPath)}}}</code>.</p>
        {{{(wrongKey ? "<p class=\"err\">Esa clave no es la de este equipo, o el enlace ya se usó o caducó.</p>" : "")}}}
        <form method="post" action="{{{AuthPath}}}"><input name="key" type="password" autocomplete="off" placeholder="Clave local" aria-label="Clave local" required><button type="submit">Entrar</button></form>
        </main></body></html>
        """;
}
