<#
.SYNOPSIS
  PhoneBox Seguro con el agente en Docker: para PC donde Smart App Control no deja abrir el agente.

.DESCRIPTION
  iniciar       Arranca Docker si hace falta, construye la imagen la primera vez, arranca el agente y el envío de
                datos de Windows, y abre los ajustes.
  ajustes       Abre la página de ajustes con un enlace de un solo uso.
  emparejar     Con la tablet conectada por USB, abre en ella el emparejamiento por Wi-Fi (si la cámara no abre el QR).
  instalar-app  Instala por USB el PhoneBox.apk que compilaste con build.ps1.
  estado        Muestra si el agente, los datos y la tablet están conectados.
  detener       Detiene el agente y el envío de datos. Los ajustes y el emparejamiento se conservan.
  autoinicio    Inicia PhoneBox Seguro al entrar en Windows (con -Quitar, deja de hacerlo).

  Los ajustes viven en el volumen de Docker «phonebox-seguro-datos». La página de ajustes solo se abre en este PC
  (127.0.0.1:8765). La tablet entra por el puerto 8766, cifrado y con clave, solo en la dirección de tu red local.

.EXAMPLE
  .\scripts\seguro\docker\phonebox.ps1 iniciar
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('iniciar', 'ajustes', 'emparejar', 'instalar-app', 'estado', 'detener', 'autoinicio')]
    [string]$Accion = 'iniciar',
    [switch]$Reconstruir,          # iniciar: vuelve a construir la imagen (después de cambiar el código)
    [switch]$PermitirRedPublica,   # iniciar: también en una red que Windows tiene marcada como pública
    [switch]$SinGpu,               # iniciar: no consulta la GPU
    [switch]$SinAbrir,             # iniciar: no abre los ajustes
    [switch]$Emulador,             # iniciar: para probar con el emulador de Android; no abre nada a la red
    [string]$ZonaHoraria,          # iniciar: por ejemplo America/Guayaquil (por defecto, el desfase horario de Windows)
    [string]$Serial,               # emparejar, instalar-app: número de serie si hay varios dispositivos (adb devices)
    [switch]$Quitar                # autoinicio: lo desactiva
)
$ErrorActionPreference = 'Stop'
$nombre = 'phonebox-seguro'
$volumen = 'phonebox-seguro-datos'
$raiz = Split-Path (Split-Path (Split-Path $PSScriptRoot))
$privada = '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)' # direcciones de red local
$accesoInicio = Join-Path ([Environment]::GetFolderPath('Startup')) 'PhoneBox Seguro.lnk'

function Paso([string]$texto) { Write-Host "==> $texto" -ForegroundColor Cyan }

# Ejecuta docker o adb y devuelve su salida; PowerShell 5.1 toma como error todo lo que escriben en stderr
function Leer([scriptblock]$comando) {
    $antes = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $salida = & $comando 2>&1 | ForEach-Object { "$_" }; $script:codigo = $LASTEXITCODE; $salida } finally { $ErrorActionPreference = $antes }
}
function Mostrar([scriptblock]$comando) { Leer $comando | Out-Host }

function Motor-Listo { $v = Leer { docker version --format '{{.Server.Version}}' } | Select-Object -Last 1; $script:codigo -eq 0 -and $v -match '^\d' }

function Esperar-Docker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'Falta Docker Desktop.' }
    if (Motor-Listo) { return }
    Paso 'Abriendo Docker Desktop'
    $exe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
    if (-not (Test-Path $exe)) { throw 'Abre Docker Desktop y vuelve a intentarlo.' }
    Start-Process $exe
    foreach ($i in 1..60) { Start-Sleep 3; if (Motor-Listo) { return } }
    throw 'Docker Desktop no terminó de arrancar en 3 minutos. Ábrelo a mano para ver qué le pasa.'
}

function En-Marcha { (Leer { docker inspect -f '{{.State.Running}}' $nombre } | Select-Object -Last 1) -eq 'true' }

# La clave local del agente sale del contenedor cada vez: nunca se guarda en el disco de Windows
function Pedir([string]$metodo, [string]$ruta) {
    if (-not (En-Marcha)) { throw 'El agente no está en marcha: usa «phonebox.ps1 iniciar».' }
    $clave = "$(Leer { docker exec $nombre cat /datos/config/PhoneBox/local-key.txt } | Select-Object -Last 1)".Trim()
    Invoke-RestMethod -Method $metodo -Uri "http://127.0.0.1:8765$ruta" -Headers @{ 'X-PhoneBox-Key' = $clave } -TimeoutSec 10
}

function Procesos-Metricas {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like "*$(Join-Path $PSScriptRoot 'metricas.ps1')*" }
}
function Detener-Metricas { Procesos-Metricas | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } }

# Las direcciones del cable y del Wi-Fi, también la del que está desconectado: la tablet prueba todas, así que sigue
# encontrando el PC cuando cambias de uno a otro
function Direcciones([string]$principal) {
    $otras = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
        (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress
    }
    @(@($principal) + @($otras) | Where-Object { $_ -match $privada } | Select-Object -Unique -First 4) -join ','
}

function Red-Local {
    foreach ($c in Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' }) {
        foreach ($ip in $c.IPv4Address.IPAddress) {
            if ($ip -match $privada) {
                $perfil = Get-NetConnectionProfile -InterfaceIndex $c.InterfaceIndex -ErrorAction SilentlyContinue
                return [pscustomobject]@{ Ip = $ip; Red = $perfil.Name; Publica = "$($perfil.NetworkCategory)" -eq 'Public' }
            }
        }
    }
    throw 'Este PC no está conectado a ninguna red local.'
}

function Avisar-Firewall {
    $activo = (Get-NetFirewallProfile -Name Private).Enabled
    $regla = Get-NetFirewallRule -DisplayName 'PhoneBox Seguro' -ErrorAction SilentlyContinue | Where-Object { "$($_.Enabled)" -eq 'True' }
    if ("$activo" -eq 'True' -and -not $regla) {
        Write-Warning ('El firewall de Windows puede bloquear a la tablet. Si no conecta, abre PowerShell como administrador y ejecuta: ' +
            (Join-Path $PSScriptRoot 'abrir-puerto.ps1'))
    }
}

function Iniciar {
    Esperar-Docker
    # 10.0.2.2 es este PC visto desde el emulador, que entra por 127.0.0.1
    $red = if ($Emulador) { [pscustomobject]@{ Ip = '10.0.2.2'; Red = 'emulador'; Publica = $false } } else { Red-Local }
    $escucha = if ($Emulador) { '127.0.0.1' } else { $red.Ip }
    $anuncio = if ($Emulador) { $red.Ip } else { Direcciones $red.Ip }
    if ($red.Publica -and -not $PermitirRedPublica) {
        throw ("Windows tiene «$($red.Red)» marcada como red pública. Si es la de tu casa, cámbiala a privada en Configuración > Red e Internet > " +
            'Propiedades de la conexión. En una red ajena no conviene abrir el puerto; si aun así quieres, usa -PermitirRedPublica.')
    }
    $hayImagen = [bool](Leer { docker images -q $nombre } | Select-Object -Last 1)
    if ($Reconstruir -or -not $hayImagen) {
        Paso 'Construyendo la imagen del agente (la primera vez tarda unos minutos)'
        Mostrar { docker build -q -f (Join-Path $raiz 'docker\Dockerfile') -t $nombre $raiz }
        if ($script:codigo) { throw "docker build falló (código $($script:codigo))" }
    }
    if (-not $ZonaHoraria) {
        # Etc/GMT lleva el signo al revés: UTC-5 es Etc/GMT+5
        $horas = [TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now).TotalHours
        $ZonaHoraria = if ($horas -ne [Math]::Truncate($horas) -or $horas -eq 0) { 'Etc/UTC' } else { 'Etc/GMT{0}{1}' -f $(if ($horas -lt 0) { '+' } else { '-' }), [Math]::Abs($horas) }
        if ($horas -ne [Math]::Truncate($horas)) { Write-Warning 'Tu zona horaria no es de horas enteras: indícala con -ZonaHoraria.' }
    }

    Paso "Arrancando el agente para la red «$($red.Red)» ($($red.Ip))"
    Detener-Metricas
    Leer { docker rm -f $nombre } | Out-Null
    Leer { docker network inspect $nombre } | Out-Null
    if ($script:codigo) { Leer { docker network create $nombre } | Out-Null } # red propia: ningún otro contenedor llega al agente
    $salida = Leer {
        docker run -d --name $nombre --hostname $env:COMPUTERNAME --network $nombre `
            -p '127.0.0.1:8765:8765' -p "${escucha}:8766:8766" `
            -e "PHONEBOX_ADVERTISE=$anuncio" -e "TZ=$ZonaHoraria" -v "${volumen}:/datos" `
            --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --pids-limit 256 --memory 512m `
            --restart on-failure:5 $nombre
    }
    if ($script:codigo) { throw "Docker no pudo arrancar el agente: $($salida -join ' ')" }

    $listo = $false
    foreach ($i in 1..40) {
        Start-Sleep -Milliseconds 500
        try { Invoke-WebRequest 'http://127.0.0.1:8765/favicon.ico' -UseBasicParsing -TimeoutSec 2 | Out-Null; $listo = $true; break } catch { }
    }
    if (-not $listo) { Mostrar { docker logs --tail 20 $nombre }; throw 'El agente no respondió a tiempo.' }

    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList (@('-NoProfile', '-File', "`"$(Join-Path $PSScriptRoot 'metricas.ps1')`"") + $(if ($SinGpu) { '-SinGpu' }))
    if (-not $Emulador) { Avisar-Firewall }
    Write-Host 'PhoneBox Seguro está en marcha.' -ForegroundColor Green
    if (-not $SinAbrir) { Ajustes }
}

function Ajustes {
    $ticket = "$(Pedir Post '/auth/ticket')".Trim()
    Start-Process "http://127.0.0.1:8765/auth?t=$ticket"
}

function Buscar-Adb {
    $adb = @((Get-Command adb -ErrorAction SilentlyContinue | Select-Object -First 1).Source, (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')) |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $adb) { throw 'No encuentro adb (viene con Android Studio, en platform-tools).' }
    $adb
}
function Destino { if ($Serial) { @('-s', $Serial) } else { @() } }

switch ($Accion) {
    'iniciar' { Iniciar }
    'ajustes' { Ajustes }
    'emparejar' {
        $adb = Buscar-Adb; $destino = Destino
        $p = Pedir Post '/api/pair/start'
        if (-not $p.enabled) { throw 'El Wi-Fi del agente está apagado en los ajustes.' }
        # el enlace va entre comillas simples para la shell de Android; solo lleva caracteres de una dirección web
        if ($p.link -notmatch "^phonebox://pair\?[A-Za-z0-9%&=.,_~:-]+$") { throw 'El enlace de emparejamiento tiene un formato inesperado.' }
        $salida = Leer { & $adb @destino shell "am start -a android.intent.action.VIEW -d '$($p.link)' net.oxog.phonebox.deskpanel" }
        if ($script:codigo -or "$salida" -match 'Error') { throw "No se pudo abrir en la tablet: $($salida -join ' ')" }
        Write-Host "Acepta en la tablet solo si muestra el código $($p.check)." -ForegroundColor Green
    }
    'instalar-app' {
        $apk = Join-Path $raiz 'dist\seguro\agent\PhoneBox.apk'
        if (-not (Test-Path $apk)) { throw 'Falta PhoneBox.apk: compílalo con scripts\seguro\build.ps1' }
        $adb = Buscar-Adb; $destino = Destino
        Mostrar { & $adb @destino install -r $apk }
        if ($script:codigo) { throw 'No se instaló: revisa que la depuración USB esté activa y autorizada para este PC.' }
    }
    'estado' {
        if (-not (Motor-Listo)) { Write-Host 'Docker está cerrado.'; break }
        if (-not (En-Marcha)) { Write-Host 'El agente está detenido.'; break }
        $pc = (Pedir Get '/api/state').pc
        Write-Host "Agente:  en marcha en $(Leer { docker port $nombre 8766 } | Select-Object -First 1)"
        Write-Host ('Datos:   ' + $(if ($pc) { "CPU $($pc.cpu) %, RAM $($pc.ramUsedGb) de $($pc.ramTotalGb) GB" + $(if ($pc.gpu) { ", GPU $($pc.gpu.util) %" }) } else { 'no llegan de Windows (vuelve a iniciar)' }))
        $vistas = Pedir Get '/api/phones' # PowerShell 5.1 cuenta una lista vacía como un elemento
        $tablets = @($vistas | Where-Object { $_.id })
        if (-not $tablets) { Write-Host 'Tablet:  ninguna se ha conectado todavía' }
        foreach ($t in $tablets) { Write-Host "Tablet:  $($t.model), vista a las $([DateTimeOffset]::FromUnixTimeMilliseconds($t.lastSeen).LocalDateTime.ToString('HH:mm:ss'))" }
    }
    'detener' {
        Detener-Metricas
        if (Motor-Listo) { Leer { docker rm -f $nombre } | Out-Null }
        Write-Host 'PhoneBox Seguro está detenido. Tus ajustes se conservan.'
    }
    'autoinicio' {
        if ($Quitar) { Remove-Item -LiteralPath $accesoInicio -ErrorAction SilentlyContinue; Write-Host 'Ya no se inicia con Windows.'; break }
        $acceso = (New-Object -ComObject WScript.Shell).CreateShortcut($accesoInicio)
        $acceso.TargetPath = 'powershell.exe'
        $acceso.Arguments = "-NoProfile -WindowStyle Hidden -File `"$PSCommandPath`" iniciar -SinAbrir"
        $acceso.WindowStyle = 7
        $acceso.Save()
        Write-Host 'Se iniciará al entrar en Windows. Para quitarlo: phonebox.ps1 autoinicio -Quitar'
    }
}
