<#
.SYNOPSIS
  Lleva a la tablet desde la red local hasta el agente que corre en WSL.

.DESCRIPTION
  WSL solo publica sus puertos en 127.0.0.1. Este puente escucha en la dirección de tu red local, puerto 8766, y copia los
  bytes tal cual: la conexión va cifrada de la tablet al agente y aquí no se puede leer. Solo escucha en redes que Windows
  tiene como privadas, y se adapta solo cuando pasas del cable al Wi-Fi o al revés.

  Lo arranca metricas.ps1 en su propio hilo; no hace falta abrirlo a mano.
#>
param(
    [int]$Puerto = 8766,
    [switch]$PermitirRedPublica,
    [int]$Durante = 0   # segundos en total, para probarlo (0 = hasta que lo detengan)
)
$ErrorActionPreference = 'Stop'
$privada = '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)'
$maximo = 64 # conexiones a la vez; una tablet usa menos de diez

# Las direcciones de los adaptadores con puerta de enlace: deja fuera los virtuales de WSL y Docker
function Direcciones-Locales {
    foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -eq 'Loopback') { continue }
        $ip = $n.GetIPProperties()
        if (-not ($ip.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' })) { continue }
        foreach ($d in $ip.UnicastAddresses) {
            $texto = "$($d.Address)"
            if ($d.Address.AddressFamily -eq 'InterNetwork' -and $texto -match $privada) { [pscustomobject]@{ Ip = $texto; Indice = $ip.GetIPv4Properties().Index } }
        }
    }
}

function Es-Privada([int]$indice) {
    if ($PermitirRedPublica) { return $true }
    $perfil = Get-NetConnectionProfile -InterfaceIndex $indice -ErrorAction SilentlyContinue
    "$($perfil.NetworkCategory)" -in 'Private', 'DomainAuthenticated'
}

function Cerrar($conexion) { $conexion.Tablet.Dispose(); $conexion.Agente.Dispose() }

$escuchas = @{}   # dirección -> TcpListener y la espera de su próxima conexión
$conexiones = New-Object Collections.ArrayList
$reloj = [Diagnostics.Stopwatch]::StartNew()
$mirada = -1000; $revision = -1000; $vistas = ''
# keepalive cada 30 s: una tablet que pierde el Wi-Fi no deja su conexión abierta para siempre
$vida = [byte[]]([BitConverter]::GetBytes([uint32]1) + [BitConverter]::GetBytes([uint32]30000) + [BitConverter]::GetBytes([uint32]5000))
try {
    while ($Durante -le 0 -or $reloj.Elapsed.TotalSeconds -lt $Durante) {
        # las direcciones se miran cada 5 segundos; si la red es privada, al cambiar algo y cada minuto
        $t = $reloj.Elapsed.TotalSeconds
        if ($t - $mirada -ge 5) {
            $mirada = $t
            $locales = @(Direcciones-Locales)
            $ahora = ($locales | ForEach-Object Ip | Sort-Object) -join ','
            if ($ahora -ne $vistas -or $escuchas.Count -eq 0 -or $t - $revision -ge 60) {
                $vistas = $ahora; $revision = $t
                $quiero = @($locales | Where-Object { Es-Privada $_.Indice } | ForEach-Object Ip)
                foreach ($ip in @($escuchas.Keys)) { if ($ip -notin $quiero) { $escuchas[$ip].Escucha.Stop(); $escuchas.Remove($ip) } }
                foreach ($ip in $quiero) {
                    if ($escuchas.ContainsKey($ip)) { continue }
                    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Parse($ip), $Puerto)
                    # exclusiva: ningún otro programa puede quedarse con las conexiones de la tablet
                    $l.ExclusiveAddressUse = $true
                    try { $l.Start(16); $escuchas[$ip] = @{ Escucha = $l; Espera = $l.AcceptTcpClientAsync() } } catch { } # puerto ocupado: se reintenta
                }
            }
        }

        # una conexión termina cuando cualquiera de los dos lados la cierra
        foreach ($c in @($conexiones)) { if ($c.Ida.IsCompleted -or $c.Vuelta.IsCompleted) { Cerrar $c; $conexiones.Remove($c) } }

        $esperas = [Threading.Tasks.Task[]]@($escuchas.Values | ForEach-Object { $_.Espera })
        if (-not $esperas.Count) { Start-Sleep -Milliseconds 1000; continue }
        if ([Threading.Tasks.Task]::WaitAny($esperas, 500) -lt 0) { continue }
        foreach ($ip in @($escuchas.Keys)) {
            $e = $escuchas[$ip]
            if (-not $e.Espera.IsCompleted) { continue }
            if ($e.Espera.IsFaulted -or $e.Espera.IsCanceled) { $e.Escucha.Stop(); $escuchas.Remove($ip); continue }
            $tablet = $e.Espera.Result
            $e.Espera = $e.Escucha.AcceptTcpClientAsync()
            if ($conexiones.Count -ge $maximo) { $tablet.Dispose(); continue }
            $agente = New-Object Net.Sockets.TcpClient([Net.Sockets.AddressFamily]::InterNetwork)
            try {
                if (-not $agente.ConnectAsync('127.0.0.1', $Puerto).Wait(2000)) { throw 'el agente no responde' }
                $tablet.NoDelay = $true; $agente.NoDelay = $true
                $null = $tablet.Client.IOControl([Net.Sockets.IOControlCode]::KeepAliveValues, $vida, $null)
                $a = $tablet.GetStream(); $b = $agente.GetStream()
                $null = $conexiones.Add(@{ Tablet = $tablet; Agente = $agente; Ida = $a.CopyToAsync($b, 16384); Vuelta = $b.CopyToAsync($a, 16384) })
            } catch { $tablet.Dispose(); $agente.Dispose() }
        }
    }
} finally {
    foreach ($e in $escuchas.Values) { $e.Escucha.Stop() }
    foreach ($c in $conexiones) { Cerrar $c }
}
