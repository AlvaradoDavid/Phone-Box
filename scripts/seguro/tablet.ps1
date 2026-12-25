<#
.SYNOPSIS
  Alivia una tablet Samsung antigua (probado en SM-T280, Android 5.1.1) para usarla solo con PhoneBox Seguro.

.DESCRIPTION
  optimizar   Detiene las apps y servicios que PhoneBox no usa y quita las animaciones de Android.
              No desinstala, desactiva ni borra nada.
  restaurar   Devuelve las animaciones originales. Las apps no hace falta restaurarlas: basta con abrirlas.
  estado      Muestra la memoria, la CPU de PhoneBox y qué apps de la lista están en marcha.

  Las animaciones se quedan quitadas, pero parte de las apps detenidas vuelve al reiniciar la tablet: repite «optimizar»
  con el cable puesto. Samsung no deja desactivar ni ocultar apps por USB en Android 5.1 (pm disable-user y pm hide
  responden SecurityException). El botón «Desactivar» de los Ajustes sí es permanente, pero borra los datos de la app.

  No toca a propósito los servicios de Google, Play Store, la cuenta Samsung ni «Localizar mi móvil» (protegen la tablet
  si se pierde), ni WebView, que PhoneBox necesita.

  La primera vez guarda las animaciones originales en dist\seguro\tablet-<número de serie>.json.

.EXAMPLE
  .\scripts\seguro\tablet.ps1 optimizar
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('optimizar', 'restaurar', 'estado')]
    [string]$Accion = 'estado',
    [string]$Serial    # número de serie si hay varios dispositivos (adb devices)
)
$ErrorActionPreference = 'Stop'
$app = 'net.oxog.phonebox.deskpanel'

$paquetes = @(
    # Google y navegador (sin los servicios de Google Play)
    'com.google.android.youtube', 'com.google.android.apps.docs', 'com.android.chrome', 'com.google.android.feedback'
    'com.google.android.partnersetup', 'com.google.android.syncadapters.calendar'
    'com.google.android.syncadapters.contacts', 'com.google.android.androidforwork', 'com.google.android.marvin.talkback'
    'com.sec.android.app.chromecustomizations'
    # Apps que no hacen falta en un panel
    'com.spotify.music', 'com.android.calendar', 'com.android.contacts', 'com.android.printspooler'
    'com.samsung.android.email.composer', 'com.samsung.android.email.provider', 'com.samsung.android.email.sync'
    'com.samsung.android.email.ui', 'com.samsung.android.email.widget', 'com.samsung.android.app.memo'
    'com.samsung.android.video', 'com.samsung.kidsplay', 'com.sec.android.app.music', 'com.sec.android.app.camera'
    'com.sec.android.app.clockpackage', 'com.sec.android.app.popupcalculator', 'com.sec.android.app.fm'
    'com.sec.android.app.sns3', 'com.sec.android.app.snsimagecache'
    # Widgets del inicio de Samsung y clima en segundo plano
    'com.sec.android.daemonapp', 'com.sec.android.widgetapp.at.hero.accuweather'
    'com.sec.android.widgetapp.SPlannerAppWidget', 'com.sec.android.widgetapp.digitalclock'
    'com.sec.android.widgetapp.dualclockdigital', 'com.sec.android.widgetapp.samsungapps'
    'com.sec.android.widgetapp.webmanual'
    # Servicios de Samsung en segundo plano
    'com.sec.spp.push', 'com.sec.android.app.billing', 'com.samsung.android.scloud.auth'
    'com.samsung.android.scloud.backup', 'com.samsung.android.scloud.sync'
    'com.samsung.android.allshare.service.fileshare', 'com.samsung.android.app.FileShareClient'
    'com.samsung.android.app.FileShareServer', 'com.sec.android.app.FlashBarService'
    'com.visionobjects.resourcemanager', 'com.samsung.SMT', 'com.sec.android.app.soundalive'
    'com.samsung.android.app.assistantmenu', 'com.samsung.android.app.colorblind', 'com.sec.hearingadjust'
    'com.cleanmaster.sdk', 'com.sec.android.Kies', 'com.sec.android.preloadinstaller', 'com.sec.android.diagmonagent'
    'com.sec.android.pagebuddynotisvc', 'com.sec.android.splitsound', 'org.simalliance.openmobileapi.service'
    'com.samsung.klmsagent', 'com.sec.enterprise.knox.cloudmdm.smdms'
    # Salvapantallas y fondos animados
    'com.android.dreams.basic', 'com.android.dreams.phototable', 'com.android.wallpaper.livepicker'
    # Herramientas de prueba de fábrica
    'com.sec.factory', 'com.sec.factory.camera', 'com.sec.android.app.hwmoduletest', 'com.sec.android.app.wlantest'
    'com.sec.android.app.bluetoothtest', 'com.sec.android.app.DataCreate', 'com.sec.tcpdumpservice'
)
$animaciones = 'window_animation_scale', 'transition_animation_scale', 'animator_duration_scale'

function Paso([string]$texto) { Write-Host "==> $texto" -ForegroundColor Cyan }

$adb = @((Get-Command adb -ErrorAction SilentlyContinue | Select-Object -First 1).Source,
    (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')) |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $adb) { throw 'No encuentro adb (viene con Android Studio, en platform-tools).' }

if (-not $Serial) {
    $conectados = @(& $adb devices | Select-String '^(\S+)\tdevice$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($conectados.Count -ne 1) { throw "Hay $($conectados.Count) dispositivos listos por USB; conecta solo la tablet o usa -Serial." }
    $Serial = $conectados[0]
}
function Tablet([string]$orden) { @(& $adb -s $Serial shell $orden) | ForEach-Object { "$_".Trim() } | Where-Object { $_ } }
function Lista([string]$filtro) { @(Tablet "pm list packages $filtro") -replace '^package:', '' | Where-Object { $_ } }

$respaldo = Join-Path (Split-Path (Split-Path $PSScriptRoot)) "dist\seguro\tablet-$Serial.json"

if ($Accion -eq 'optimizar') {
    $instalados = Lista ''
    if ($instalados -notcontains $app) { throw 'PhoneBox no está instalado en este dispositivo: no se cambia nada.' }
    if (-not (Test-Path $respaldo)) {
        $valores = @{}
        foreach ($a in $animaciones) { $valores[$a] = "$(Tablet "settings get global $a" | Select-Object -Last 1)" }
        New-Item -ItemType Directory -Force (Split-Path $respaldo) | Out-Null
        [pscustomobject]@{ fecha = (Get-Date -Format s); animaciones = $valores } | ConvertTo-Json | Out-File $respaldo -Encoding utf8
    }
    Paso 'Quitando las animaciones de Android'
    Tablet (($animaciones | ForEach-Object { "settings put global $_ 0" }) -join '; ') | Out-Null

    $objetivo = @($paquetes | Where-Object { $instalados -contains $_ })
    Paso "Deteniendo $($objetivo.Count) apps y servicios"
    Tablet "for p in $($objetivo -join ' '); do am force-stop `$p & done; wait" | Where-Object { $_ } | ForEach-Object { Write-Warning $_ }
    Start-Sleep -Seconds 10   # algunas tardan en cerrarse, y otras las vuelve a abrir el sistema
}
elseif ($Accion -eq 'restaurar') {
    if (-not (Test-Path $respaldo)) { throw "No encuentro ${respaldo}: esta tablet no se optimizó con este script." }
    $previo = Get-Content $respaldo -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($a in $animaciones) {
        $valor = $previo.animaciones.$a
        if (-not $valor -or $valor -eq 'null') { $valor = '1.0' }
        Tablet "settings put global $a $valor" | Out-Null
    }
    Remove-Item -LiteralPath $respaldo
    Paso 'Animaciones originales restauradas.'
}

$procesos = Tablet 'ps' | ForEach-Object { ($_ -split '\s+')[-1] -replace ':.*$', '' }
$vivas = @($paquetes | Where-Object { $procesos -contains $_ })
Write-Host "Apps de la lista en marcha: $($vivas.Count) de $($paquetes.Count)"
if ($vivas) { Write-Host "  $($vivas -join ', ')" }
Tablet 'dumpsys meminfo' | Select-String 'Free RAM|Used RAM' | ForEach-Object { Write-Host $_.Line.Trim() }
$cpu = Tablet 'dumpsys cpuinfo' | Select-String ([regex]::Escape($app)) | Select-Object -First 1
if ($cpu) { Write-Host "CPU de PhoneBox: $($cpu.Line.Trim())" } else { Write-Host 'PhoneBox no aparece en el uso de CPU.' }