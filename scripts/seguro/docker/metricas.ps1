<#
.SYNOPSIS
  Envía al agente en Docker la CPU, la RAM, la GPU, los discos y la red de este Windows.

.DESCRIPTION
  Lo arranca phonebox.ps1 en segundo plano; no hace falta abrirlo a mano. Solo habla con 127.0.0.1 y con la clave local
  del agente, que lee del contenedor y guarda solo en memoria. Termina solo si el agente deja de responder un minuto.
  La GPU se consulta con nvidia-smi cada 6 segundos y solo con el cargador conectado, para no gastar batería.
#>
param(
    [string]$Contenedor = 'phonebox-seguro',
    [int]$Puerto = 8765,
    [int]$Cada = 2,          # segundos entre envíos
    [int]$Durante = 0,       # segundos en total (0 = hasta que se detenga el agente)
    [switch]$SinGpu
)
$ErrorActionPreference = 'Stop'
$mutex = New-Object Threading.Mutex($false, "Local\PhoneBoxSeguro.Metricas.$Puerto")
try { if (-not $mutex.WaitOne(0)) { return } } catch [Threading.AbandonedMutexException] { }

$clave = "$(docker exec $Contenedor cat /datos/config/PhoneBox/local-key.txt)".Trim()
if ($clave -notmatch '^[A-Za-z0-9_-]{43}$') { throw 'No se pudo leer la clave local del agente.' }
$inv = [Globalization.CultureInfo]::InvariantCulture
Add-Type -AssemblyName System.Net.Http, System.Windows.Forms
$handler = New-Object Net.Http.HttpClientHandler
$handler.UseProxy = $false
$http = New-Object Net.Http.HttpClient($handler)
$http.Timeout = [TimeSpan]::FromSeconds(5)
$http.DefaultRequestHeaders.Add('X-PhoneBox-Key', $clave)
$url = "http://127.0.0.1:$Puerto/api/host/metrics"

$cpuNombre = "$((Get-CimInstance Win32_Processor -Property Name | Select-Object -First 1).Name)".Trim()
$arranque = (Get-CimInstance Win32_OperatingSystem -Property LastBootUpTime).LastBootUpTime
$smi = if ($SinGpu) { $null } else { (Get-Command nvidia-smi -ErrorAction SilentlyContinue | Select-Object -First 1).Source }

function Numero([string]$texto) {
    $n = 0.0
    if ([double]::TryParse($texto.Trim(), [Globalization.NumberStyles]::Float, $inv, [ref]$n)) { $n } else { $null }
}

# Adaptadores con puerta de enlace: los que llevan el tráfico de Internet (sin los virtuales de Docker o WSL)
function Leer-Red {
    $baja = 0L; $sube = 0L
    foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -eq 'Loopback') { continue }
        if (-not ($n.GetIPProperties().GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' })) { continue }
        $e = $n.GetIPStatistics(); $baja += $e.BytesReceived; $sube += $e.BytesSent
    }
    @{ Baja = $baja; Sube = $sube; Reloj = [Diagnostics.Stopwatch]::GetTimestamp() }
}

function Leer-Gpu {
    if (-not $smi) { return @() }
    if ([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline') { return @() }
    $campos = 'name,utilization.gpu,temperature.gpu,power.draw,power.limit,memory.used,memory.total,fan.speed,clocks.gr,driver_version'
    foreach ($linea in @(& $smi "--query-gpu=$campos" --format=csv,noheader,nounits)) {
        $c = $linea -split ','
        if ($c.Count -lt 10) { continue }
        $usada = Numero $c[5]; if ($null -ne $usada) { $usada = [Math]::Round($usada / 1024, 2) }
        $total = Numero $c[6]; if ($null -ne $total) { $total = [Math]::Round($total / 1024, 2) }
        [ordered]@{
            name = $c[0].Trim(); util = Numero $c[1]; temp = Numero $c[2]; power = Numero $c[3]; powerLimit = Numero $c[4]
            vramUsed = $usada; vramTotal = $total; fan = Numero $c[7]; clock = Numero $c[8]; driver = $c[9].Trim()
        }
    }
}

$inicio = [Diagnostics.Stopwatch]::StartNew()
$fallos = 0 # seguidos, no por reloj: al volver de la suspensión el PC no debe darse por vencido
$red = Leer-Red
$vuelta = 0; $gpus = @(); $discos = @()
while ($Durante -le 0 -or $inicio.Elapsed.TotalSeconds -lt $Durante) {
    $paso = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($vuelta % 3 -eq 0) { $gpus = @(Leer-Gpu) }
        if ($vuelta % 15 -eq 0) {
            $discos = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady } | ForEach-Object {
                [ordered]@{ name = $_.Name.TrimEnd('\'); usedGb = [Math]::Round(($_.TotalSize - $_.TotalFreeSpace) / 1GB, 1); totalGb = [Math]::Round($_.TotalSize / 1GB, 1) }
            })
        }
        # clases CIM y no contadores: sus nombres no cambian con el idioma de Windows
        $cpu = (Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -Property PercentProcessorUtility).PercentProcessorUtility
        $so = Get-CimInstance Win32_OperatingSystem -Property FreePhysicalMemory, TotalVisibleMemorySize
        $ahora = Leer-Red
        $seg = [Math]::Max(0.1, ($ahora.Reloj - $red.Reloj) / [Diagnostics.Stopwatch]::Frequency)
        $datos = [ordered]@{
            cpu = [double]$cpu; cpuName = $cpuNombre
            ramUsedGb = [Math]::Round(($so.TotalVisibleMemorySize - $so.FreePhysicalMemory) / 1MB, 2)
            ramTotalGb = [Math]::Round($so.TotalVisibleMemorySize / 1MB, 2)
            netDownBps = [Math]::Round([Math]::Max(0, $ahora.Baja - $red.Baja) / $seg); netUpBps = [Math]::Round([Math]::Max(0, $ahora.Sube - $red.Sube) / $seg)
            uptimeSec = [Math]::Round(((Get-Date) - $arranque).TotalSeconds); disks = $discos; gpus = $gpus
        }
        $red = $ahora
        $cuerpo = New-Object Net.Http.StringContent((ConvertTo-Json $datos -Depth 4 -Compress), [Text.Encoding]::UTF8, 'application/json')
        $r = $http.PostAsync($url, $cuerpo).GetAwaiter().GetResult()
        if ($r.IsSuccessStatusCode) { $fallos = 0 } else { $fallos++ }
        if (-not $r.IsSuccessStatusCode -and $Durante -gt 0) { Write-Warning "El agente respondió $([int]$r.StatusCode)" }
        $r.Dispose()
    } catch { $fallos++; if ($Durante -gt 0) { Write-Warning $_.Exception.Message } }
    if ($fallos -ge 30) { break }
    $vuelta++
    Start-Sleep -Milliseconds ([Math]::Max(200, $Cada * 1000 - $paso.ElapsedMilliseconds))
}
$mutex.ReleaseMutex()
