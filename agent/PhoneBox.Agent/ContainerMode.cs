using System.Net;
using System.Net.Sockets;

namespace PhoneBox.Agent;

/// <summary>
/// PhoneBox Seguro: the agent inside a Docker container (docker/Dockerfile), for a Windows PC whose Smart App Control does
/// not let an unsigned agent start. Three things differ there:
/// <list type="bullet">
/// <item>the local port listens on the container's own address, since Docker's port forwarding does not reach its
/// loopback. scripts/seguro/docker publishes it on 127.0.0.1 of the computer only, and it still needs the local key;</item>
/// <item>the addresses the phone gets are the computer's (PHONEBOX_ADVERTISE), not the container's;</item>
/// <item>the computer's metrics come from a script on it (see <see cref="HostMetrics"/>): what the container could
/// measure is Docker's virtual machine.</item>
/// </list>
/// </summary>
internal static class ContainerMode
{
    public const string Variable = "PHONEBOX_CONTAINER";
    public const string AdvertiseVariable = "PHONEBOX_ADVERTISE";

    public static readonly bool On = Environment.GetEnvironmentVariable(Variable) == "1";

    /// <summary>Where the local port listens.</summary>
    public static IPAddress LocalBind(bool container) => container ? IPAddress.Any : IPAddress.Loopback;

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
