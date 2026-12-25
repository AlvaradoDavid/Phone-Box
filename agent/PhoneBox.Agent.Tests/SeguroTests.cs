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
        // not started: they only hold what the host sends
        builder.Services.AddSingleton<SystemMonitor>();
        builder.Services.AddSingleton<MediaMonitor>();
        builder.Services.AddSingleton<SessionMonitor>();
        var app = builder.Build();
        string[] origins = [$"http://127.0.0.1:{_local}", $"http://localhost:{_local}"];
        var gate = new RequestGate(_local, origins, new UsbLink(UsbLink.FreeLoopbackPort(), "pin"), null, _store!, _ => false,
            NullLogger.Instance, _auth);
        app.UseRouting();
        app.Use(gate.InvokeAsync);
        LocalAuth.Map(app);
        HostMetrics.Map(app);
        HostActivity.Map(app);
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

    // ---- the agent in a container ----

    [Theory]
    [InlineData(null, "")]
    [InlineData("192.168.1.20", "192.168.1.20")]
    [InlineData(" 10.0.0.5 , 100.64.0.7,192.168.1.2,10.0.0.5", "10.0.0.5,100.64.0.7,192.168.1.2")]
    [InlineData("8.8.8.8,172.32.0.1,example.com,fe80::1,192.168.1,127.0.0.1,0.0.0.0", "")] // only what the app accepts in a link
    public void TheAdvertisedAddressesAreLocalOnes(string? value, string expected) =>
        Assert.Equal(expected, string.Join(",", ContainerMode.Advertised(value)));

    [Fact]
    public void OnlyAContainerOpensTheLocalPortBeyondLoopback()
    {
        Assert.False(ContainerMode.On); // the tests, like an agent installed on a computer
        Assert.Equal(IPAddress.Loopback, ContainerMode.LocalBind(false));
        Assert.Equal(IPAddress.Any, ContainerMode.LocalBind(true));
        // WSL distributions share one network, so neither port may leave loopback there
        Assert.False(ContainerMode.Wsl);
        Assert.Equal(IPAddress.Loopback, ContainerMode.LocalBind(true, wsl: true));
        Assert.Equal(IPAddress.Loopback, ContainerMode.LanBind(wsl: true));
        Assert.Equal(IPAddress.Any, ContainerMode.LanBind(wsl: false));
    }

    [Theory]
    [InlineData(true, "GET", "/api/proxy", true)]
    [InlineData(false, "GET", "/api/proxy", false)] // an installed agent keeps it for USB, like upstream
    [InlineData(true, "POST", "/api/proxy", false)]
    [InlineData(true, "GET", "/api/proxy/x", false)]
    [InlineData(true, "GET", "/api/settings", false)]
    public void OnlyAContainerServesThePublicFeedsOverWiFi(bool container, string method, string path, bool allowed) =>
        Assert.Equal(allowed, ContainerMode.FeedsOverWifi(container, method, path));

    [Fact]
    public void HostMetricsAreKeptInsideTheirRanges()
    {
        var snap = HostMetrics.ToSnapshot(new HostMetrics.Sample(Cpu: 131.4, CpuTemp: 900, CpuName: "Intel\n" + new string('x', 200),
            RamUsedGb: 13.256, RamTotalGb: 15.7, NetDownBps: -5, NetUpBps: double.NaN, UptimeSec: 60.4,
            Disks: [new("C:", 900, 476.3), new("D:", 1, 0), null, new(null, 1, 2)],
            Gpus: [new("RTX", 71, 43, 2.14, null, 0.4, 6, null, 210, "595.97"), null]));
        Assert.Equal(100, snap.Cpu);
        Assert.Null(snap.CpuTemp);
        Assert.Equal(80, snap.CpuName.Length);
        Assert.DoesNotContain('\n', snap.CpuName);
        Assert.Equal((13.26, 15.7), (snap.RamUsedGb, snap.RamTotalGb));
        Assert.Equal((0d, 0d), (snap.NetDownBps, snap.NetUpBps));
        Assert.Equal([new DiskInfo("C:", 476.3, 476.3), new DiskInfo("?", 1, 2)], snap.Disks);
        Assert.Equal(("RTX", 71d), (snap.Gpu!.Name, snap.Gpu.Util));
        Assert.Single(snap.Gpus!);
    }

    [Fact]
    public void AnOldHostSampleIsForgotten()
    {
        var monitor = new SystemMonitor(NullLogger<SystemMonitor>.Instance);
        monitor.PublishHostSample(HostMetrics.ToSnapshot(new HostMetrics.Sample(12, null, "CPU", 1, 2, 0, 0, 1, null, null)));
        monitor.ExpireHostSample(Environment.TickCount64);
        Assert.Equal(12, monitor.Snapshot()!.Cpu);
        monitor.ExpireHostSample(Environment.TickCount64 + HostMetrics.StaleMs + 1000);
        Assert.Null(monitor.Snapshot());
    }

    [Fact]
    public async Task HostMetricsNeedTheKeyAndReachTheWidgets()
    {
        static HttpContent Json(string text) => new StringContent(text, System.Text.Encoding.UTF8, "application/json");
        using var none = await Send(HttpMethod.Post, HostMetrics.Endpoint, body: Json("""{"cpu":50}"""));
        Assert.Equal(HttpStatusCode.Unauthorized, none.StatusCode);
        var monitor = _app!.Services.GetRequiredService<SystemMonitor>();
        Assert.Null(monitor.Snapshot());

        using var ok = await Send(HttpMethod.Post, HostMetrics.Endpoint, header: _auth!.Key,
            body: Json("""{"cpu":33,"cpuName":"i7","ramUsedGb":12.7,"ramTotalGb":15.7,"disks":[{"name":"C:","usedGb":300,"totalGb":476}],"gpus":[{"name":"RTX 4050","util":76}]}"""));
        Assert.Equal(HttpStatusCode.NoContent, ok.StatusCode);
        Assert.Equal((33d, 12.7, 76d), (monitor.Snapshot()!.Cpu, monitor.Snapshot()!.RamUsedGb, monitor.Snapshot()!.Gpu!.Util));

        foreach (var bad in new[] { "not json", "null", "[1]", """{"cpu":"x"}""", "{\"cpuName\":\"" + new string('x', 40_000) + "\"}" })
        {
            using var res = await Send(HttpMethod.Post, HostMetrics.Endpoint, header: _auth.Key, body: Json(bad));
            Assert.Equal(HttpStatusCode.BadRequest, res.StatusCode);
        }
        Assert.Equal(33, monitor.Snapshot()!.Cpu);
    }

    [Fact]
    public async Task TheSongOfTheHostReachesTheLyricsAndIsForgotten()
    {
        static HttpContent Json(string text) => new StringContent(text, System.Text.Encoding.UTF8, "application/json");
        var monitor = _app!.Services.GetRequiredService<MediaMonitor>();
        const string song = """{"app":"Spotify","title":"Doomed\n","artist":"BMTH","album":"That's The Spirit","playing":true,"posMs":161258,"durMs":274133}""";
        using var none = await Send(HttpMethod.Post, HostActivity.MediaEndpoint, body: Json(song));
        Assert.Equal(HttpStatusCode.Unauthorized, none.StatusCode);
        Assert.Null(monitor.Peek());

        using var ok = await Send(HttpMethod.Post, HostActivity.MediaEndpoint, header: _auth!.Key, body: Json(song));
        Assert.Equal(HttpStatusCode.NoContent, ok.StatusCode);
        var shown = monitor.Peek()!;
        Assert.Equal(("Spotify", "Doomed", "BMTH", true, 161258L, 274133L, false),
            (shown.App, shown.Title, shown.Artist, shown.Playing, shown.PosMs, shown.DurMs, shown.CanSeek));
        Assert.True(shown.SampledAt > 0); // dated, so the phone does not show the lines late

        monitor.ExpireHostMedia(Environment.TickCount64);
        Assert.NotNull(monitor.Peek());
        monitor.ExpireHostMedia(Environment.TickCount64 + HostMetrics.StaleMs + 1000);
        Assert.Null(monitor.Peek());

        using var again = await Send(HttpMethod.Post, HostActivity.MediaEndpoint, header: _auth.Key, body: Json(song));
        using var idle = await Send(HttpMethod.Post, HostActivity.MediaEndpoint, header: _auth.Key, body: Json("{}")); // nothing playing
        Assert.Equal(HttpStatusCode.NoContent, idle.StatusCode);
        Assert.Null(monitor.Peek());
    }

    [Fact]
    public void ASongOfTheHostIsKeptInsideItsRanges()
    {
        var past = HostActivity.ToSnapshot(new("", "Song", null, new string('a', 900), true, PosMs: 90_000, DurMs: 60_000))!;
        Assert.Equal(("Spotify", "", 200, 60_000L), (past.App, past.Artist, past.Album.Length, past.PosMs));
        var none = HostActivity.ToSnapshot(new("Spotify", "Song", "A", "B", false, PosMs: -4, DurMs: double.NaN))!;
        Assert.Equal((0L, 0L), (none.PosMs, none.DurMs));
    }

    [Fact]
    public async Task TheSessionsOfTheHostKeepTheirStateAndAreForgotten()
    {
        static HttpContent Json(string text) => new StringContent(text, System.Text.Encoding.UTF8, "application/json");
        var monitor = _app!.Services.GetRequiredService<SessionMonitor>();
        const string body = """
            [{"id":"a","name":"Tesis","project":"Trabajos","status":"waiting","waitingFor":"permiso","since":5,"startedAt":2},
             {"id":"a","name":"repetida","project":"Trabajos","status":"busy"}, null, {"id":"","name":"sin id"},
             {"id":"b","project":"Web","status":"something new","since":-3},
             {"id":"c","project":"Web","status":"idle","since":9,"prompted":true}, {"id":"d","project":"Web","status":"idle","since":9}]
            """;
        using var none = await Send(HttpMethod.Post, HostActivity.SessionsEndpoint, body: Json(body));
        Assert.Equal(HttpStatusCode.Unauthorized, none.StatusCode);
        using var ok = await Send(HttpMethod.Post, HostActivity.SessionsEndpoint, header: _auth!.Key, body: Json(body));
        Assert.Equal(HttpStatusCode.NoContent, ok.StatusCode);
        Assert.Equal([("claude:a", "Tesis", "waiting", "permiso", 5L), ("claude:b", "Web", "unknown", null, 0L),
                ("claude:c", "Web", "idle", null, 9L), ("claude:d", "Web", "idle", null, 9L)],
            monitor.Snapshot().Select(s => (s.Id, s.Name, s.Status, s.WaitingFor, s.Since)));
        Assert.All(monitor.Snapshot(), s => Assert.Null(s.Title)); // only with "Show session titles on the phone"
        Assert.Equal([null, null, "completed", null], monitor.Snapshot().Select(s => s.Outcome)); // finished, or only opened

        foreach (var bad in new[] { "{}", "null", "not json", "[" + new string(' ', 70_000) + "]" })
        {
            using var res = await Send(HttpMethod.Post, HostActivity.SessionsEndpoint, header: _auth.Key, body: Json(bad));
            Assert.Equal(HttpStatusCode.BadRequest, res.StatusCode);
        }
        monitor.ExpireHostSessions(Environment.TickCount64);
        Assert.Equal(4, monitor.Snapshot().Count);
        monitor.ExpireHostSessions(Environment.TickCount64 + HostMetrics.StaleMs + 1000);
        Assert.Empty(monitor.Snapshot());
    }

    [Fact]
    public void TheContainerSettingsTurnWiFiOnAndKeepOnlyWidgetsThatWorkThere()
    {
        var path = Path.Combine(_root, "docker.json");
        using (var src = typeof(ConfigStore).Assembly.GetManifestResourceStream("config.default.docker.json")!)
        using (var dst = File.Create(path)) src.CopyTo(dst);
        var cfg = new ConfigStore(path).Get();
        Assert.True(cfg.Lan.Enabled);
        Assert.False(cfg.Claude.QuotaFromSignIn);
        Assert.Equal(3, cfg.Pages.Count);
        Assert.Equal(["Home", "System", "Focus"], cfg.Pages.Select(p => p.Title));
        Assert.Equal("", cfg.Ping.Host ?? ""); // the image has no ping program
        Assert.Equal(["clock", "sessions", "lyrics", "stat", "stat", "stat", "stat", "stat"], cfg.Pages[0].Widgets!.Select(w => w.Type));
        Assert.False(cfg.Pages[0].Widgets![0].Bool("weather"));
        Assert.True(cfg.Pages[0].Widgets![2].Bool("lookup"));
        Assert.True(cfg.Claude.ShareSessionTitles);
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
