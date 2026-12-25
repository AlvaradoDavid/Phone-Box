<#
.SYNOPSIS
  Envía al agente los datos de este Windows: rendimiento, temperatura, canción de Spotify y sesiones de Claude Code.

.DESCRIPTION
  Lo arranca phonebox.ps1 en segundo plano; no hace falta abrirlo a mano. Solo habla con 127.0.0.1 y con la clave local
  del agente, que lee de su contenedor o distribución y guarda solo en memoria. Termina solo si el agente deja de
  responder un minuto. En modo WSL lleva además el puente de la tablet (puente.ps1).

  - GPU: nvidia-smi, cada 6 segundos y solo con el cargador conectado, para no gastar batería.
  - Temperatura del procesador: la da el controlador ATKACPI que traen los portátiles ASUS, el mismo que usa Armoury Crate.
    Solo se lee. En otras marcas no hay forma de leerla sin instalar un controlador, y el panel muestra un guion.
  - Canción: la que Windows muestra para Spotify, y solo la de Spotify.
  - Sesiones de Claude Code: nombre, carpeta, estado y horas, de los archivos de estado que escribe el propio Claude Code en
    ~\.claude\sessions. No se lee ninguna conversación.
#>
param(
    [ValidateSet('wsl', 'docker')][string]$Modo = 'docker',
    [string]$Contenedor = 'phonebox-seguro',   # nombre del contenedor o de la distribución
    [int]$Puerto = 8765,
    [int]$Cada = 2,          # segundos entre envíos
    [int]$Durante = 0,       # segundos en total (0 = hasta que se detenga el agente)
    [switch]$SinGpu,
    [switch]$SinPuente,          # modo WSL: no abre nada a la red
    [switch]$PermitirRedPublica
)
$ErrorActionPreference = 'Stop'
$mutex = New-Object Threading.Mutex($false, "Local\PhoneBoxSeguro.Metricas.$Puerto")
try { if (-not $mutex.WaitOne(0)) { return } } catch [Threading.AbandonedMutexException] { }

$archivoClave = '/datos/config/PhoneBox/local-key.txt'
$clave = "$(if ($Modo -eq 'wsl') { wsl.exe -d $Contenedor -u app --exec cat $archivoClave } else { docker exec $Contenedor cat $archivoClave })".Trim()
if ($clave -notmatch '^[A-Za-z0-9_-]{43}$') { throw 'No se pudo leer la clave local del agente.' }
$inv = [Globalization.CultureInfo]::InvariantCulture
Add-Type -AssemblyName System.Net.Http, System.Windows.Forms
$handler = New-Object Net.Http.HttpClientHandler
$handler.UseProxy = $false
$http = New-Object Net.Http.HttpClient($handler)
$http.Timeout = [TimeSpan]::FromSeconds(5)
$http.DefaultRequestHeaders.Add('X-PhoneBox-Key', $clave)

# Envía un dato al agente; devuelve si lo aceptó
function Enviar([string]$que, [string]$json) {
    $cuerpo = New-Object Net.Http.StringContent($json, [Text.Encoding]::UTF8, 'application/json')
    $r = $http.PostAsync("http://127.0.0.1:$Puerto/api/host/$que", $cuerpo).GetAwaiter().GetResult()
    if (-not $r.IsSuccessStatusCode -and $Durante -gt 0) { Write-Warning "El agente respondió $([int]$r.StatusCode) a $que" }
    $r.IsSuccessStatusCode
    $r.Dispose()
}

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

# ---- temperatura del procesador (ASUS) ----
# Las funciones de Windows se declaran en memoria: Smart App Control puede bloquear una DLL compilada en este equipo
$atk = $null; $nativo = $null
try {
    $tipo = [AppDomain]::CurrentDomain.DefineDynamicAssembly((New-Object Reflection.AssemblyName 'PhoneBoxNativo'), 'Run').
        DefineDynamicModule('PhoneBoxNativo').DefineType('PhoneBoxNativo.Kernel', 'Public,Class')
    foreach ($f in @(
            @('CreateFileW', [IntPtr], @([string], [uint32], [uint32], [IntPtr], [uint32], [uint32], [IntPtr])),
            @('DeviceIoControl', [bool], @([IntPtr], [uint32], [byte[]], [uint32], [byte[]], [uint32], [uint32].MakeByRefType(), [IntPtr])),
            @('CloseHandle', [bool], @([IntPtr])))) {
        $tipo.DefinePInvokeMethod($f[0], 'kernel32.dll', 'Public,Static,PinvokeImpl', 'Standard', $f[1], [Type[]]$f[2], 'Winapi', 'Unicode').SetImplementationFlags('PreserveSig')
    }
    $nativo = $tipo.CreateType()
    $h = $nativo::CreateFileW('\\.\ATKACPI', [uint32]3221225472, 3, [IntPtr]::Zero, 3, 0x80, [IntPtr]::Zero)
    if ($h -ne [IntPtr]-1) { $atk = $h }
} catch { }

function Leer-TempCpu {
    if ($null -eq $atk) { return $null }
    $pide = New-Object byte[] 16; $da = New-Object byte[] 16; $n = [uint32]0
    [BitConverter]::GetBytes([uint32]0x53545344).CopyTo($pide, 0) # DSTS: leer un estado. Nunca DEVS, que lo cambia
    [BitConverter]::GetBytes([uint32]8).CopyTo($pide, 4)
    [BitConverter]::GetBytes([uint32]0x00120094).CopyTo($pide, 8) # temperatura del procesador
    if (-not $nativo::DeviceIoControl($atk, 0x0022240C, $pide, 16, $da, 16, [ref]$n, [IntPtr]::Zero)) { return $null }
    $c = [BitConverter]::ToInt32($da, 0) - 65536
    if ($c -gt 0 -and $c -lt 125) { $c } else { $null }
}

# ---- canción de Spotify ----
$musica = $null
$gestor = $null
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $comoTarea = ([WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    function Esperar($operacion, [Type]$tipo) {
        $t = $comoTarea.MakeGenericMethod($tipo).Invoke($null, @($operacion))
        if (-not $t.Wait(3000)) { throw 'Windows no respondió' }
        $t.Result
    }
    $gestor = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
} catch { }

# Se vuelve a pedir si falla, por ejemplo al volver de la suspensión
function Conectar-Musica { if ($gestor) { try { $script:musica = Esperar ($gestor::RequestAsync()) $gestor } catch { $script:musica = $null } } }
Conectar-Musica

function Leer-Cancion {
    $s = $musica.GetSessions() | Where-Object { $_.SourceAppUserModelId -match 'Spotify' } | Select-Object -First 1
    if (-not $s) { return @{} }
    $p = Esperar ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    $t = $s.GetTimelineProperties()
    $suena = "$($s.GetPlaybackInfo().PlaybackStatus)" -eq 'Playing'
    $pos = $t.Position.TotalMilliseconds
    # Spotify dice en qué punto iba y a qué hora; lo que falta es lo que ha sonado desde entonces
    if ($suena -and $t.LastUpdatedTime.Year -gt 2000) { $pos += [Math]::Max(0, ([DateTimeOffset]::Now - $t.LastUpdatedTime).TotalMilliseconds) }
    [ordered]@{
        app = 'Spotify'; title = $p.Title; artist = $p.Artist; album = $p.AlbumTitle; playing = $suena
        posMs = [Math]::Round($pos); durMs = [Math]::Round(($t.EndTime - $t.StartTime).TotalMilliseconds)
    }
}

# ---- sesiones de Claude Code ----
$carpetaSesiones = Join-Path $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }) 'sessions'
$leidas = @{} # archivo -> fecha y datos, para no leerlo otra vez si no cambió

function Leer-Sesiones {
    if (-not [IO.Directory]::Exists($carpetaSesiones)) { return }
    foreach ($f in (New-Object IO.DirectoryInfo $carpetaSesiones).GetFiles('*.json')) {
        $l = $leidas[$f.Name]
        if (-not $l -or $l.Fecha -ne $f.LastWriteTimeUtc) {
            try {
                $flujo = New-Object IO.FileStream($f.FullName, 'Open', 'Read', 'ReadWrite,Delete')
                try { $j = (New-Object IO.StreamReader($flujo, [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json } finally { $flujo.Dispose() }
                if ($j.pid) { $l = @{ Fecha = $f.LastWriteTimeUtc; Datos = $j }; $leidas[$f.Name] = $l }
            } catch { } # se estaba escribiendo: vale lo anterior hasta la próxima vuelta
        }
        if (-not $l) { continue }
        $d = $l.Datos
        # una sesión cerrada a la fuerza deja su archivo, y Windows puede dar su número a otro programa
        $proceso = Get-Process -Id $d.pid -ErrorAction SilentlyContinue
        if (-not $proceso) { continue }
        if ($d.procStart -and $proceso.StartTime -and [Math]::Abs($proceso.StartTime.ToFileTimeUtc() - [long]$d.procStart) -gt 10000000) { continue }
        $carpeta = "$($d.cwd)".TrimEnd('\', '/') -replace '^.*[\\/]', ''
        [ordered]@{
            id = "$($d.sessionId)"; name = $(if ($d.name) { "$($d.name)" } else { $carpeta }); project = $carpeta; status = "$($d.status)"
            waitingFor = "$($d.waitingFor)" -replace '^input needed$', 'tu respuesta'; since = $(if ($d.statusUpdatedAt) { $d.statusUpdatedAt } else { $d.updatedAt }); startedAt = $d.startedAt; prompted = [bool]$d.promptedAt
        }
    }
}

# ---- puente de la tablet (solo WSL), en su propio hilo ----
$puente = $null; $puenteEnMarcha = $null
function Arrancar-Puente {
    if ($script:puente) { $script:puente.Dispose() }
    $script:puente = [PowerShell]::Create()
    $null = $script:puente.AddScript([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'puente.ps1'))).AddParameter('PermitirRedPublica', [bool]$PermitirRedPublica)
    $script:puenteEnMarcha = $script:puente.BeginInvoke()
}
$conPuente = $Modo -eq 'wsl' -and -not $SinPuente

$inicio = [Diagnostics.Stopwatch]::StartNew()
$fallos = 0 # seguidos, no por reloj: al volver de la suspensión el PC no debe darse por vencido
$red = Leer-Red
$vuelta = 0; $gpus = @(); $discos = @()
$siguiente = 0.0 # segundos: cuándo tocan los datos de rendimiento
try {
    while ($Durante -le 0 -or $inicio.Elapsed.TotalSeconds -lt $Durante) {
        $paso = [Diagnostics.Stopwatch]::StartNew()
        if ($conPuente -and (-not $puenteEnMarcha -or $puenteEnMarcha.IsCompleted)) { Arrancar-Puente }
        # la canción, cada segundo: la letra sigue su posición. Cada parte va por su lado, para que un fallo no quite las demás
        if ($musica) { try { $null = Enviar 'media' (ConvertTo-Json (Leer-Cancion) -Compress) } catch { $musica = $null; if ($Durante -gt 0) { Write-Warning "Canción: $($_.Exception.Message)" } } }
        if ($inicio.Elapsed.TotalSeconds -ge $siguiente) {
            $siguiente = $inicio.Elapsed.TotalSeconds + $Cada - 0.5
            try { $null = Enviar 'sessions' (ConvertTo-Json -InputObject ([object[]]@(Leer-Sesiones)) -Compress) } catch { if ($Durante -gt 0) { Write-Warning "Sesiones: $($_.Exception.Message)" } }
            try {
                if ($vuelta % 3 -eq 0) { $gpus = @(Leer-Gpu) }
                if ($vuelta % 15 -eq 0) {
                    if (-not $musica) { Conectar-Musica }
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
                    cpu = [double]$cpu; cpuTemp = Leer-TempCpu; cpuName = $cpuNombre
                    ramUsedGb = [Math]::Round(($so.TotalVisibleMemorySize - $so.FreePhysicalMemory) / 1MB, 2)
                    ramTotalGb = [Math]::Round($so.TotalVisibleMemorySize / 1MB, 2)
                    netDownBps = [Math]::Round([Math]::Max(0, $ahora.Baja - $red.Baja) / $seg); netUpBps = [Math]::Round([Math]::Max(0, $ahora.Sube - $red.Sube) / $seg)
                    uptimeSec = [Math]::Round(((Get-Date) - $arranque).TotalSeconds); disks = $discos; gpus = $gpus
                }
                $red = $ahora
                if (Enviar 'metrics' (ConvertTo-Json $datos -Depth 4 -Compress)) { $fallos = 0 } else { $fallos++ }
            } catch { $fallos++; if ($Durante -gt 0) { Write-Warning $_.Exception.Message } }
            if ($fallos -ge 30) { break }
            $vuelta++
        }
        Start-Sleep -Milliseconds ([Math]::Max(100, 1000 - $paso.ElapsedMilliseconds))
    }
} finally {
    if ($puente) { $puente.Stop(); $puente.Dispose() }
    if ($null -ne $atk) { $null = $nativo::CloseHandle($atk) }
    $mutex.ReleaseMutex()
}
