using System.Net;
using System.Reflection;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using PhoneBox.Agent;
using Xunit;

/// <summary>
/// PhoneBox Seguro's own changes: no updates from GitHub, the Claude Code sign-in read only when allowed, phone approvals
/// off until turned on, and a key on the local port. The local port runs behind the agent's real request gate on a free
/// loopback port picked for the test.
/// </summary>
public sealed class SeguroTests : IAsyncLifetime
{
    private readonly string _root = Path.Combine(Path.GetTempPath(), "pb-seguro-" + Guid.NewGuid());
    private ConfigStore? _store;
    private LocalAuth? _auth;
    private WebApplication? _app;
    private HttpClient? _http;
    private int _local;
    private int _settingsWrites;

    public async Task InitializeAsync()
    {
        Directory.CreateDirectory(_root);
        File.WriteAllText(Path.Combine(_root, "config.json"), "{}");
        _store = new ConfigStore(Path.Combine(_root, "config.json"));
        _auth = new LocalAuth(_root);
        for (var attempt = 0; ; attempt++)
        {
            _local = UsbLink.FreeLoopbackPort();
            try { _app = await StartAsync(); break; }
            catch (IOException) when (attempt < 5) { /* the port was taken between picking and binding it */ }
        }
        // no cookie jar and no redirects: each test says exactly what it sends and sees exactly what comes back
        _http = new HttpClient(new SocketsHttpHandler { UseProxy = false, UseCookies = false, AllowAutoRedirect = false })
            { Timeout = TimeSpan.FromSeconds(20) };
    }

    private async Task<WebApplication> StartAsync()
    {
        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(k => k.Listen(IPAddress.Loopback, _local));
        builder.Services.AddSingleton(_store!);
        builder.Services.AddSingleton(_auth!);
        var app = builder.Build();
        string[] origins = [$"http://127.0.0.1:{_local}", $"http://localhost:{_local}"];
        var gate = new RequestGate(_local, origins, new UsbLink(UsbLink.FreeLoopbackPort(), "pin"), null, _store!, _ => false,
            NullLogger.Instance, _auth);
        app.UseRouting();
        app.Use(gate.InvokeAsync);
        LocalAuth.Map(app);
        app.MapGet("/", () => Results.Text("the settings page"));
        app.MapGet("/api/settings", () => Results.Json(new { ok = true }));
        app.MapPut("/api/settings", () => { Interlocked.Increment(ref _settingsWrites); return Results.Ok(); });
        app.MapPost(ClaudeHook.Endpoint, () => Results.Json(new { decision = "ask" }));
        await app.StartAsync();
        return app;
    }

    public async Task DisposeAsync()
    {
        _http?.Dispose();
        if (_app is not null) { await _app.StopAsync(); await _app.DisposeAsync(); }
        try { Directory.Delete(_root, true); } catch (IOException) { }
    }

    private string Url(string path) => $"http://127.0.0.1:{_local}{path}";

    private Task<HttpResponseMessage> Send(HttpMethod method, string path, string? header = null, string? cookie = null, HttpContent? body = null, string? origin = null)
    {
        var m = new HttpRequestMessage(method, Url(path)) { Content = body };
        if (header is not null) m.Headers.Add(LocalAuth.HeaderName, header);
        if (cookie is not null) m.Headers.Add("Cookie", $"{LocalAuth.CookieName}={cookie}");
        if (origin is not null) m.Headers.Add("Origin", origin);
        return _http!.SendAsync(m);
    }

    // ---- the local key ----

    [Fact]
    public void TheKeyIsMadeOnceKeptInItsFileAndReused()
    {
        var file = LocalAuth.KeyFile(_root);
        Assert.Equal(_auth!.Key, File.ReadAllText(file));
        Assert.Matches("^[A-Za-z0-9_-]{43}$", _auth.Key);
        Assert.Equal(_auth.Key, new LocalAuth(_root).Key);
    }

    [Fact]
    public void ADamagedKeyFileGetsANewKey()
    {
        var dir = Path.Combine(_root, "damaged");
        Directory.CreateDirectory(dir);
        File.WriteAllText(LocalAuth.KeyFile(dir), "not a key");
        var auth = new LocalAuth(dir);
        Assert.Matches("^[A-Za-z0-9_-]{43}$", auth.Key);
        Assert.Equal(auth.Key, File.ReadAllText(LocalAuth.KeyFile(dir)));
    }

    [Theory]
    [InlineData("GET", "/api/settings")]
    [InlineData("PUT", "/api/settings")]
    [InlineData("POST", LocalAuth.TicketPath)]
    public async Task TheLocalPortRefusesTheApiWithoutTheKey(string method, string path)
    {
        using var none = await Send(new HttpMethod(method), path);
        Assert.Equal(HttpStatusCode.Unauthorized, none.StatusCode);
        using var wrong = await Send(new HttpMethod(method), path, header: LocalAuth.NewKey());
        Assert.Equal(HttpStatusCode.Unauthorized, wrong.StatusCode);
        using var wrongCookie = await Send(new HttpMethod(method), path, cookie: LocalAuth.NewKey());
        Assert.Equal(HttpStatusCode.Unauthorized, wrongCookie.StatusCode);
        Assert.Equal(0, _settingsWrites);
    }

    [Fact]
    public async Task TheSettingsPageWithoutTheKeyExplainsHowToGetIn()
    {
        using var res = await Send(HttpMethod.Get, "/");
        Assert.Equal(HttpStatusCode.Unauthorized, res.StatusCode);
        var html = await res.Content.ReadAsStringAsync();
        Assert.Contains("Ajustes protegidos", html);
        Assert.DoesNotContain(_auth!.Key, html);
        Assert.Equal("DENY", res.Headers.GetValues("X-Frame-Options").Single());
    }

    [Fact]
    public async Task TheKeyInTheHeaderOrTheCookieOpensTheLocalPort()
    {
        using var header = await Send(HttpMethod.Put, "/api/settings", header: _auth!.Key);
        Assert.Equal(HttpStatusCode.OK, header.StatusCode);
        using var cookie = await Send(HttpMethod.Get, "/", cookie: _auth.Key);
        Assert.Equal(HttpStatusCode.OK, cookie.StatusCode);
        Assert.Equal("the settings page", await cookie.Content.ReadAsStringAsync());
        Assert.Equal(1, _settingsWrites);
    }

    [Fact]
    public async Task TheCodingAgentHooksNeedNoKey()
    {
        using var res = await Send(HttpMethod.Post, ClaudeHook.Endpoint, body: new StringContent("{}", System.Text.Encoding.UTF8, "application/json"));
        Assert.Equal(HttpStatusCode.OK, res.StatusCode);
    }

    [Fact]
    public async Task AOneTimeLinkLeavesAnHttpOnlyStrictCookieOnce()
    {
        var ticket = _auth!.NewTicket(LocalAuth.Now());
        using var first = await Send(HttpMethod.Get, $"{LocalAuth.AuthPath}?t={ticket}");
        Assert.Equal(HttpStatusCode.Redirect, first.StatusCode);
        Assert.Equal("/", first.Headers.Location?.OriginalString);
        var cookie = first.Headers.GetValues("Set-Cookie").Single();
        Assert.StartsWith($"{LocalAuth.CookieName}={_auth.Key}", cookie);
        Assert.Contains("httponly", cookie, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("samesite=strict", cookie, StringComparison.OrdinalIgnoreCase);

        using var again = await Send(HttpMethod.Get, $"{LocalAuth.AuthPath}?t={ticket}");
        Assert.Equal(HttpStatusCode.Forbidden, again.StatusCode);
        Assert.False(again.Headers.Contains("Set-Cookie"));
    }

    [Fact]
    public void ATicketExpiresAfterTwoMinutesAndUnknownOnesFail()
    {
        var now = LocalAuth.Now();
        var ticket = _auth!.NewTicket(now);
        Assert.False(_auth.Redeem(ticket, now + LocalAuth.TicketLifetimeMs + 1));
        Assert.False(_auth.Redeem(ticket, now)); // gone with the failed try
        Assert.False(_auth.Redeem("made-up", now));
        Assert.False(_auth.Redeem("", now));
        Assert.False(_auth.Redeem(null, now));
    }

    [Fact]
    public async Task ThePastedKeyLogsInAndAWrongOneDoesNot()
    {
        var origin = $"http://127.0.0.1:{_local}";
        using var wrong = await Send(HttpMethod.Post, LocalAuth.AuthPath, origin: origin,
            body: new FormUrlEncodedContent(new Dictionary<string, string> { ["key"] = LocalAuth.NewKey() }));
        Assert.Equal(HttpStatusCode.Forbidden, wrong.StatusCode);
        Assert.False(wrong.Headers.Contains("Set-Cookie"));

        using var right = await Send(HttpMethod.Post, LocalAuth.AuthPath, origin: origin,
            body: new FormUrlEncodedContent(new Dictionary<string, string> { ["key"] = _auth!.Key }));
        Assert.Equal(HttpStatusCode.SeeOther, right.StatusCode);
        Assert.StartsWith($"{LocalAuth.CookieName}={_auth.Key}", right.Headers.GetValues("Set-Cookie").Single());
    }

    [Fact]
    public async Task AnotherSiteCannotPostTheKeyForm()
    {
        using var res = await Send(HttpMethod.Post, LocalAuth.AuthPath, origin: "https://evil.example",
            body: new FormUrlEncodedContent(new Dictionary<string, string> { ["key"] = _auth!.Key }));
        Assert.Equal(HttpStatusCode.Forbidden, res.StatusCode);
        Assert.False(res.Headers.Contains("Set-Cookie"));
    }

    [Fact]
    public async Task ASecondStartGetsAWorkingLinkWithTheKeyFile()
    {
        var link = await Task.Run(() => LocalAuth.LinkFromRunningAgent(_local, LocalAuth.KeyFile(_root)));
        Assert.StartsWith(Url(LocalAuth.AuthPath + "?t="), link);
        using var res = await _http!.GetAsync(link);
        Assert.Equal(HttpStatusCode.Redirect, res.StatusCode);

        // without the key file there is only the plain address, which shows the key page
        var none = await Task.Run(() => LocalAuth.LinkFromRunningAgent(_local, Path.Combine(_root, "missing", LocalAuth.KeyFileName)));
        Assert.Equal(Url("/"), none);
    }

    // ---- updates ----

    [Fact]
    public async Task UpdatesNeverAskGitHubNorInstallAnything()
    {
        var cfgPath = Path.Combine(_root, "updates.json");
        File.WriteAllText(cfgPath, JsonSerializer.Serialize(new { updates = new { auto = true } }));
        var cfg = new ConfigStore(cfgPath);
        var calls = new CountingHandler();
        var svc = new UpdateService(cfg, new AdbReverse(cfg, NullLogger<AdbReverse>.Instance), new NoopLifetime(), NullLogger<UpdateService>.Instance)
            { DownloadsDir = Path.Combine(_root, "dl") };
        typeof(UpdateService).GetField("_http", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(svc, new HttpClient(calls));

        await svc.CheckAsync();
        await svc.ApplyAsync();
        await svc.ApplyAsync(automatic: true);

        Assert.Equal(0, calls.Count);
        var status = svc.Status();
        Assert.Null(status.Latest);
        Assert.False(status.AgentUpdate);
        Assert.False(status.AppUpdate);
        Assert.Equal(UpdateService.DisabledMessage, status.Error);
        Assert.False(Directory.Exists(Path.Combine(_root, "dl")));
    }

    [Fact]
    public void AutomaticInstallsAreOffByDefault() => Assert.False(new UpdateConfig().Auto);

    // ---- Claude Code ----

    [Fact]
    public void TheClaudeSignInAndPhoneApprovalsAreOffByDefault()
    {
        var claude = new ClaudeConfig();
        Assert.False(claude.QuotaFromSignIn);
        Assert.False(claude.PhoneApprovals);
        Assert.False(QuotaMonitor.ReadsDefaultSignIn(new AgentConfig()));
        Assert.False(QuotaMonitor.ReadsDefaultSignIn(null));
        Assert.True(QuotaMonitor.ReadsDefaultSignIn(new AgentConfig { Claude = new ClaudeConfig { QuotaFromSignIn = true } }));
    }

    [Fact]
    public void AnOldConfigWithoutTheSwitchKeepsTheSignInClosed()
    {
        var cfgPath = Path.Combine(_root, "old.json");
        File.WriteAllText(cfgPath, """{"claude":{"timeoutSec":90}}""");
        Assert.False(new ConfigStore(cfgPath).Get().Claude.QuotaFromSignIn);
    }

    private sealed class CountingHandler : HttpMessageHandler
    {
        public int Count;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Interlocked.Increment(ref Count);
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.InternalServerError));
        }
    }

    private sealed class NoopLifetime : IHostApplicationLifetime
    {
        public CancellationToken ApplicationStarted => CancellationToken.None;
        public CancellationToken ApplicationStopping => CancellationToken.None;
        public CancellationToken ApplicationStopped => CancellationToken.None;
        public void StopApplication() { }
    }
}
