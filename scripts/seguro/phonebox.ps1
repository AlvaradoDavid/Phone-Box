<#
.SYNOPSIS
  PhoneBox Seguro con el agente en WSL o en Docker: para PC donde Smart App Control no deja abrir el agente.

.DESCRIPTION
  preparar-wsl  Una sola vez, con Docker: crea la distribución de WSL «phonebox-seguro» y copia en ella los ajustes y el
                emparejamiento que tuvieras en Docker. Desde entonces PhoneBox ya no necesita Docker Desktop.
  iniciar       Arranca el agente y el envío de datos de Windows, y abre los ajustes. Usa WSL si está preparado y, si no,
                Docker (lo abre si hace falta y construye la imagen la primera vez). Con -Modo eliges tú.
  ajustes       Abre la página de ajustes con un enlace de un solo uso.
  emparejar     Con la tablet conectada por USB, abre en ella el emparejamiento por Wi-Fi (si la cámara no abre el QR).
  instalar-app  Instala por USB el PhoneBox.apk que compilaste con build.ps1.
  estado        Muestra si el agente, los datos y la tablet están conectados.
  detener       Detiene el agente y el envío de datos. Los ajustes y el emparejamiento se conservan.
  autoinicio    Inicia PhoneBox Seguro al entrar en Windows (con -Quitar, deja de hacerlo).

  Los ajustes viven dentro de la distribución (carpeta /datos) o, en Docker, en el volumen «phonebox-seguro-datos»: cada
  modo tiene los suyos. La página de ajustes solo se abre en este PC (127.0.0.1:8765). La tablet entra por el puerto 8766,
  cifrado y con clave, solo en la dirección de tu red local.

.EXAMPLE
  .\scripts\seguro\phonebox.ps1 iniciar
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('preparar-wsl', 'iniciar', 'ajustes', 'emparejar', 'instalar-app', 'estado', 'detener', 'autoinicio')]
    [string]$Accion = 'iniciar',
    [ValidateSet('wsl', 'docker')]
    [string]$Modo,                 # dónde corre el agente (por defecto, WSL si está preparado)
    [switch]$Reconstruir,          # iniciar: vuelve a compilar el agente (después de cambiar el código)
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
$raiz = Split-Path (Split-Path $PSScriptRoot)
$carpetaWsl = Join-Path $env:USERPROFILE '.phonebox-seguro\wsl' # el disco de la distribución
$env:WSL_UTF8 = '1' # sin esto, wsl.exe escribe sus listas en UTF-16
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

function Hay-Wsl { [bool](Leer { wsl.exe --list --quiet } | Where-Object { $_.Trim() -eq $nombre }) }
if (-not $Modo) { $Modo = if (Hay-Wsl) { 'wsl' } else { 'docker' } }

function En-Marcha([string]$donde = $Modo) {
    if ($donde -eq 'wsl') { return [bool](Leer { wsl.exe --list --running --quiet } | Where-Object { $_.Trim() -eq $nombre }) }
    (Leer { docker inspect -f '{{.State.Running}}' $nombre } | Select-Object -Last 1) -eq 'true'
}

# Los dos modos usan los mismos puertos: antes de arrancar uno se detiene el otro
function Detener-Agente([string]$donde) {
    if ($donde -eq 'wsl') { if (En-Marcha 'wsl') { Leer { wsl.exe --terminate $nombre } | Out-Null } }
    elseif ((Get-Process 'com.docker.backend' -ErrorAction SilentlyContinue) -and (Motor-Listo)) { Leer { docker rm -f $nombre } | Out-Null }
}

# Ejecuta algo como administrador dentro de la distribución, o falla con su mensaje
function En-Wsl([string]$orden) {
    $salida = Leer { wsl.exe -d $nombre -u root --cd / --exec sh -c $orden }
    if ($script:codigo) { throw "Falló en la distribución: $($salida -join ' ')" }
}
# Tubería entre dos programas sin pasar por PowerShell, que estropea los datos binarios
function Tuberia([string]$orden) {
    $salida = Leer { cmd.exe /d /c $orden }
    if ($script:codigo) { throw "Falló la copia: $($salida -join ' ')" }
}

# La clave local del agente sale de su contenedor o distribución cada vez: nunca se guarda en el disco de Windows
function Pedir([string]$metodo, [string]$ruta) {
    if (-not (En-Marcha)) { throw 'El agente no está en marcha: usa «phonebox.ps1 iniciar».' }
    $archivo = '/datos/config/PhoneBox/local-key.txt'
    $clave = "$(Leer { if ($Modo -eq 'wsl') { wsl.exe -d $nombre -u app --exec cat $archivo } else { docker exec $nombre cat $archivo } } | Select-Object -Last 1)".Trim()
    Invoke-RestMethod -Method $metodo -Uri "http://127.0.0.1:8765$ruta" -Headers @{ 'X-PhoneBox-Key' = $clave } -TimeoutSec 10
}

function Procesos-Metricas {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like "*$PSScriptRoot\*metricas.ps1*" }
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

# Con .NET y no con Get-NetIPConfiguration, que tarda unos diez segundos
function Red-Local {
    foreach ($n in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -eq 'Loopback') { continue }
        $datos = $n.GetIPProperties()
        if (-not ($datos.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' })) { continue }
        foreach ($d in $datos.UnicastAddresses) {
            if ($d.Address.AddressFamily -ne 'InterNetwork' -or "$($d.Address)" -notmatch $privada) { continue }
            $perfil = Get-NetConnectionProfile -InterfaceIndex $datos.GetIPv4Properties().Index -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Ip = "$($d.Address)"; Red = $perfil.Name; Publica = "$($perfil.NetworkCategory)" -eq 'Public' }
        }
    }
    throw 'Este PC no está conectado a ninguna red local.'
}

function Avisar-Firewall {
    $politica = New-Object -ComObject HNetCfg.FwPolicy2 # lo mismo que Get-NetFirewallRule, sin su espera de varios segundos
    $regla = try { $politica.Rules.Item('PhoneBox Seguro') } catch { $null }
    if ($politica.FirewallEnabled(2) -and -not $regla.Enabled) { # 2: el perfil de las redes privadas
        Write-Warning ('El firewall de Windows puede bloquear a la tablet. Si no conecta, abre PowerShell como administrador y ejecuta: ' +
            (Join-Path $PSScriptRoot 'abrir-puerto.ps1'))
    }
}

function Construir-Imagen {
    Paso 'Construyendo la imagen del agente (la primera vez tarda unos minutos)'
    Mostrar { docker build -q -f (Join-Path $raiz 'docker\Dockerfile') -t $nombre $raiz }
    if ($script:codigo) { throw "docker build falló (código $($script:codigo))" }
}

# Copia en la distribución su configuración y, si se pide, el agente recién compilado. Va como un solo .tar por la entrada
# de wsl.exe, porque la distribución no ve los archivos de Windows
function Copiar-A-Wsl([switch]$ConAgente) {
    $temporal = Join-Path ([IO.Path]::GetTempPath()) "phonebox-$([Guid]::NewGuid().ToString('N'))"
    try {
        $null = New-Item -ItemType Directory "$temporal\d\etc", "$temporal\d\usr\local\bin", "$temporal\d\app.nueva"
        Copy-Item (Join-Path $PSScriptRoot 'wsl\wsl.conf') "$temporal\d\etc\wsl.conf"
        Copy-Item (Join-Path $PSScriptRoot 'wsl\agente.sh') "$temporal\d\usr\local\bin\phonebox-agente"
        if ($ConAgente) {
            Paso 'Compilando el agente para Linux'
            $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
            Mostrar { dotnet publish (Join-Path $raiz 'agent\PhoneBox.Agent') -c Release -f net10.0 -o "$temporal\d\app.nueva" -p:UseAppHost=false --nologo -v q }
            if ($script:codigo -or -not (Test-Path "$temporal\d\app.nueva\PhoneBoxAgent.dll")) { throw "dotnet publish falló (código $($script:codigo))" }
        }
        Tuberia "tar.exe -cf - -C `"$temporal\d`" . | wsl.exe -d $nombre -u root --cd / --exec tar -xf - -C / --no-same-owner --no-same-permissions"
        $cambio = if ($ConAgente) { 'rm -rf /app && mv /app.nueva /app' } else { 'rm -rf /app.nueva' }
        En-Wsl "$cambio && chown -R root:root /app /etc/wsl.conf /usr/local/bin/phonebox-agente && chmod -R u=rwX,go=rX /app && chmod 644 /etc/wsl.conf && chmod 755 / /etc /usr /usr/local /usr/local/bin /usr/local/bin/phonebox-agente"
    } finally { Remove-Item -LiteralPath $temporal -Recurse -Force -ErrorAction SilentlyContinue }
}

function Preparar-Wsl {
    if (Hay-Wsl) { throw "La distribución «$nombre» ya existe. Para actualizar el agente: phonebox.ps1 iniciar -Reconstruir" }
    Esperar-Docker
    Construir-Imagen
    Paso 'Creando la distribución de WSL a partir de la imagen'
    $tar = Join-Path ([IO.Path]::GetTempPath()) "phonebox-$([Guid]::NewGuid().ToString('N')).tar"
    $caja = "$nombre-exportar"
    try {
        Leer { docker rm -f $caja } | Out-Null
        $salida = Leer { docker create --name $caja $nombre }
        if ($script:codigo) { throw "Docker no pudo preparar la imagen: $($salida -join ' ')" }
        $salida = Leer { docker export -o $tar $caja }
        if ($script:codigo) { throw "Docker no pudo exportar la imagen: $($salida -join ' ')" }
        $null = New-Item -ItemType Directory -Force $carpetaWsl
        $salida = Leer { wsl.exe --import $nombre $carpetaWsl $tar --version 2 }
        if ($script:codigo) { throw "WSL no pudo crear la distribución: $($salida -join ' ')" }
    } finally {
        Leer { docker rm -f $caja } | Out-Null
        Remove-Item -LiteralPath $tar -Force -ErrorAction SilentlyContinue
    }
    try {
        Copiar-A-Wsl
        if (Leer { docker volume ls -q --filter "name=^$volumen`$" }) {
            Paso 'Copiando los ajustes y el emparejamiento desde Docker'
            # directo de un lado al otro: las claves no pasan por el disco de Windows
            Tuberia "docker run --rm -v ${volumen}:/datos:ro --entrypoint tar $nombre -cf - -C /datos . | wsl.exe -d $nombre -u root --cd / --exec tar -xpf - -C /datos"
        }
        En-Wsl 'mkdir -p /datos && chown -R app:app /datos && chmod 700 /datos'
    } catch {
        # a medias no sirve, y no tiene nada que no esté todavía en Docker
        Leer { wsl.exe --unregister $nombre } | Out-Null
        throw
    }
    Leer { wsl.exe --terminate $nombre } | Out-Null # para que lea /etc/wsl.conf
    Write-Host 'Listo. Desde ahora «phonebox.ps1 iniciar» usa WSL, sin Docker Desktop.' -ForegroundColor Green
}

function Iniciar {
    if ($Modo -eq 'docker') { Esperar-Docker } elseif (-not (Hay-Wsl)) { throw 'Falta preparar WSL: phonebox.ps1 preparar-wsl' }
    # 10.0.2.2 es este PC visto desde el emulador, que entra por 127.0.0.1
    $red = if ($Emulador) { [pscustomobject]@{ Ip = '10.0.2.2'; Red = 'emulador'; Publica = $false } }
        elseif ($Modo -eq 'docker') { Red-Local }
        # en WSL el puente espera a que haya red: el inicio con Windows no falla si el Wi-Fi tarda
        else { try { Red-Local } catch { [pscustomobject]@{ Ip = ''; Red = 'todavía sin conexión'; Publica = $false } } }
    $escucha = if ($Emulador) { '127.0.0.1' } else { $red.Ip }
    $anuncio = if ($Emulador) { $red.Ip } else { Direcciones $red.Ip }
    if ($red.Publica -and -not $PermitirRedPublica) {
        throw ("Windows tiene «$($red.Red)» marcada como red pública. Si es la de tu casa, cámbiala a privada en Configuración > Red e Internet > " +
            'Propiedades de la conexión. En una red ajena no conviene abrir el puerto; si aun así quieres, usa -PermitirRedPublica.')
    }
    if ($Modo -eq 'docker' -and ($Reconstruir -or -not (Leer { docker images -q $nombre } | Select-Object -Last 1))) { Construir-Imagen }
    if (-not $ZonaHoraria) {
        # Etc/GMT lleva el signo al revés: UTC-5 es Etc/GMT+5
        $horas = [TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now).TotalHours
        $ZonaHoraria = if ($horas -ne [Math]::Truncate($horas) -or $horas -eq 0) { 'Etc/UTC' } else { 'Etc/GMT{0}{1}' -f $(if ($horas -lt 0) { '+' } else { '-' }), [Math]::Abs($horas) }
        if ($horas -ne [Math]::Truncate($horas)) { Write-Warning 'Tu zona horaria no es de horas enteras: indícala con -ZonaHoraria.' }
    }

    # se compila con el agente anterior todavía en marcha: la tablet solo se queda sin datos los segundos del cambio
    if ($Modo -eq 'wsl' -and $Reconstruir) { Copiar-A-Wsl -ConAgente }

    Paso "Arrancando el agente para la red «$($red.Red)»$(if ($red.Ip) { " ($($red.Ip))" })"
    Detener-Metricas
    Detener-Agente 'wsl'
    Detener-Agente 'docker'
    if ($Modo -eq 'wsl') {
        # WSL apaga una distribución cuando no le queda ningún wsl.exe abierto: este, oculto, es el que la mantiene
        Start-Process wsl.exe -WindowStyle Hidden -ArgumentList '-d', $nombre, '-u', 'root', '--cd', '/app', '--exec', '/usr/local/bin/phonebox-agente', $(if ($anuncio) { $anuncio } else { 'ninguna' }), $ZonaHoraria
    } else { Arrancar-Contenedor $escucha $anuncio }

    $listo = $false
    foreach ($i in 1..40) {
        Start-Sleep -Milliseconds 500
        try { Invoke-WebRequest 'http://127.0.0.1:8765/favicon.ico' -UseBasicParsing -TimeoutSec 2 | Out-Null; $listo = $true; break } catch { }
    }
    if (-not $listo) {
        if ($Modo -eq 'wsl') { Mostrar { wsl.exe -d $nombre -u app --exec tail -n 20 /datos/local/PhoneBox/agent.log } } else { Mostrar { docker logs --tail 20 $nombre } }
        throw 'El agente no respondió a tiempo.'
    }

    $opciones = @('-NoProfile', '-File', "`"$(Join-Path $PSScriptRoot 'metricas.ps1')`"", '-Modo', $Modo)
    if ($SinGpu) { $opciones += '-SinGpu' }
    if ($Emulador) { $opciones += '-SinPuente' }
    if ($PermitirRedPublica) { $opciones += '-PermitirRedPublica' }
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $opciones
    if (-not $Emulador) { Avisar-Firewall }
    Write-Host 'PhoneBox Seguro está en marcha.' -ForegroundColor Green
    if (-not $SinAbrir) { Ajustes }
}

function Arrancar-Contenedor([string]$escucha, [string]$anuncio) {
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
    'preparar-wsl' { Preparar-Wsl }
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
        if ($Modo -eq 'docker' -and -not (Motor-Listo)) { Write-Host 'Docker está cerrado.'; break }
        if (-not (En-Marcha)) { Write-Host 'El agente está detenido.'; break }
        $todo = Pedir Get '/api/state'; $pc = $todo.pc
        $donde = if ($Modo -eq 'docker') { Leer { docker port $nombre 8766 } | Select-Object -First 1 }
            else { (Get-NetTCPConnection -LocalPort 8766 -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -match $privada } | ForEach-Object { "$($_.LocalAddress):8766" }) -join ', ' }
        Write-Host "Agente:  en marcha en $Modo; la tablet entra por $(if ($donde) { $donde } else { 'ninguna dirección (sin red privada)' })"
        Write-Host ('Datos:   ' + $(if ($pc) { "CPU $($pc.cpu) %" + $(if ($pc.cpuTemp) { " a $($pc.cpuTemp) °C" }) + ", RAM $($pc.ramUsedGb) de $($pc.ramTotalGb) GB" + $(if ($pc.gpu) { ", GPU $($pc.gpu.util) %" }) } else { 'no llegan de Windows (vuelve a iniciar)' }))
        if ($todo.media) { Write-Host "Spotify: $($todo.media.title), $($todo.media.artist)" }
        $sesiones = @((Pedir Get '/api/work').sessions | Where-Object { $_.id })
        Write-Host "Claude:  $($sesiones.Count) sesiones, $(@($sesiones | Where-Object status -eq 'waiting').Count) te esperan"
        $vistas = Pedir Get '/api/phones' # PowerShell 5.1 cuenta una lista vacía como un elemento
        $tablets = @($vistas | Where-Object { $_.id })
        if (-not $tablets) { Write-Host 'Tablet:  ninguna se ha conectado todavía' }
        foreach ($t in $tablets) { Write-Host "Tablet:  $($t.model), vista a las $([DateTimeOffset]::FromUnixTimeMilliseconds($t.lastSeen).LocalDateTime.ToString('HH:mm:ss'))" }
    }
    'detener' {
        Detener-Metricas
        Detener-Agente 'wsl'
        Detener-Agente 'docker'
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
