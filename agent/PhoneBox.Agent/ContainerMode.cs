using System.Net;
using System.Net.Sockets;

namespace PhoneBox.Agent;

/// <summary>
/// PhoneBox Seguro: the agent inside a Docker container (docker/Dockerfile) or a WSL distribution of its own
/// (scripts/seguro/wsl), for a Windows PC whose Smart App Control does not let an unsigned agent start. What differs there:
/// <list type="bullet">
/// <item>in Docker the local port listens on the container's own address, since Docker's port forwarding does not reach
/// its loopback. scripts/seguro/phonebox.ps1 publishes it on 127.0.0.1 of the computer only, and it still needs the local
/// key. In WSL both ports stay on loopback, which Windows reaches as its own 127.0.0.1: every WSL distribution shares one
/// network, so any other address would be open to the others (and to Docker's containers);</item>
/// <item>the addresses the phone gets are the computer's (PHONEBOX_ADVERTISE), not the container's;</item>
/// <item>the computer's metrics, the song playing and the Claude Code sessions come from a script on it (see
/// <see cref="HostMetrics"/> and <see cref="HostActivity"/>): what the agent could see by itself is a virtual machine.</item>
/// </list>
/// </summary>
internal static class ContainerMode
{
    public const string Variable = "PHONEBOX_CONTAINER";
    public const string AdvertiseVariable = "PHONEBOX_ADVERTISE";

    /// <summary>In a WSL distribution ("wsl") rather than a Docker container ("1").</summary>
    public static readonly bool Wsl = Environment.GetEnvironmentVariable(Variable) == "wsl";

    /// <summary>In a container of either kind.</summary>
    public static readonly bool On = Wsl || Environment.GetEnvironmentVariable(Variable) == "1";

    /// <summary>Where the local port listens.</summary>
    public static IPAddress LocalBind(bool container, bool wsl = false) => container && !wsl ? IPAddress.Any : IPAddress.Loopback;

    /// <summary>Where the phone's port listens: in WSL, scripts/seguro/puente.ps1 brings the phone to loopback.</summary>
    public static IPAddress LanBind(bool wsl) => wsl ? IPAddress.Loopback : IPAddress.Any;

    /// <summary>
    /// The comma-separated addresses to give the phone. Only what the app itself accepts in a pairing link: private
    /// network (10/8, 172.16/12, 192.168/16) and Tailscale (100.64/10) IPv4. Anything else is left out.
    /// </summary>
    public static IReadOnlyList<string> Advertised(string? value) =>
        (value ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Where(IsLocalAddress).Distinct().Take(8).ToList();

    /// <summary>
    /// The feed proxy (weather, air quality and the other public feeds in <see cref="WidgetFeedProxy"/>) for a paired
    /// phone over Wi-Fi. Upstream serves it only over USB, which a container does not have, and Android before 7.1.1
    /// needs it: it does not trust the certificate authority of the weather service.
    /// </summary>
    public static bool FeedsOverWifi(bool container, string method, PathString path) =>
        container && HttpMethods.IsGet(method) && path == "/api/proxy";

    private static bool IsLocalAddress(string text)
    {
        if (!IPAddress.TryParse(text, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork || ip.ToString() != text) return false;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168) || (b[0] == 100 && b[1] is >= 64 and <= 127);
    }
}
