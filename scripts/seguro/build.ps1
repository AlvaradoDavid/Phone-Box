<#
.SYNOPSIS
  Compila PhoneBox Seguro desde este código: la app Android (firmada con tu propia clave) y el agente de Windows.

.DESCRIPTION
  1. La primera vez crea tu clave de firma del APK en %USERPROFILE%\.phonebox-seguro\firma (solo tu usuario la lee).
     Android solo acepta actualizaciones firmadas con la misma clave: guárdala si quieres actualizar la app sin
     desinstalarla.
  2. Compila el APK (Gradle) y el agente (.NET 10, autocontenido para win-x64).
  3. Deja todo en dist\seguro\agent, con PhoneBox.apk junto al agente (lo usa «Instalar la app del teléfono») y
     un SHA256SUMS.txt para comprobar los archivos.
  Con -InstalarApp instala además el APK en la tablet conectada por USB (adb install -r).

  Nada de esto descarga versiones de PhoneBox: solo las dependencias de compilación (NuGet, Gradle, Maven).

.EXAMPLE
  .\scripts\seguro\build.ps1
  .\scripts\seguro\build.ps1 -InstalarApp -Serial R52N50XXXX
#>
param(
    [switch]$InstalarApp, # instala el APK en la tablet conectada por USB
    [string]$Serial       # número de serie de la tablet si hay varios dispositivos conectados (adb devices)
)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
$dist = Join-Path $root 'dist\seguro'
$agentOut = Join-Path $dist 'agent'

function Paso([string]$texto) { Write-Host "==> $texto" -ForegroundColor Cyan }

# Windows PowerShell 5.1 convierte en error todo lo que un programa escribe en stderr (keytool, Gradle y dotnet escriben
# ahí sus avisos): se muestra tal cual y solo cuenta el código de salida.
function Ejecutar([scriptblock]$comando) {
    $antes = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $comando 2>&1 | ForEach-Object { "$_" } | Out-Host
        return $LASTEXITCODE
    } finally { $ErrorActionPreference = $antes }
}

# --- herramientas -------------------------------------------------------------------------------------------------
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw 'Falta el SDK de .NET 10: winget install Microsoft.DotNet.SDK.10' }
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
if (-not (Test-Path $sdk)) { throw "No encuentro el SDK de Android en $sdk (instala Android Studio o define ANDROID_HOME)." }
$env:ANDROID_HOME = $sdk
# Gradle 8.11 necesita un JDK entre 17 y 23; el de Android Studio puede ser más nuevo
$jdk = @($env:JAVA_HOME, 'C:\Program Files\Java\jdk-21', 'C:\Program Files\Java\jdk-17',
         'C:\Program Files\Eclipse Adoptium\jdk-21*', 'C:\Program Files\Microsoft\jdk-21*', 'C:\Program Files\Microsoft\jdk-17*') |
    Where-Object { $_ } | ForEach-Object { Get-Item $_ -ErrorAction SilentlyContinue } |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\keytool.exe') } | Select-Object -First 1
if (-not $jdk) { throw 'Falta un JDK 17 o 21 (por ejemplo: winget install Microsoft.OpenJDK.21) o define JAVA_HOME.' }
$env:JAVA_HOME = $jdk.FullName
$keytool = Join-Path $env:JAVA_HOME 'bin\keytool.exe'
# barras normales: en un .properties la barra invertida es un escape
Set-Content -LiteralPath (Join-Path $root 'android\local.properties') -Value ('sdk.dir=' + ($sdk -replace '\\', '/')) -Encoding ascii

# --- clave de firma del APK ---------------------------------------------------------------------------------------
# Fuera de AppData: lo que crea ahí un programa de la Microsoft
# Store se queda en su carpeta privada y se borra al desinstalarlo. Si la clave solo está ahí, se usa esa
$firma = Join-Path $env:USERPROFILE '.phonebox-seguro\firma'
$anterior = Join-Path $env:APPDATA 'PhoneBoxSeguro\firma'
if (-not (Test-Path (Join-Path $firma 'phonebox-seguro.jks')) -and (Test-Path (Join-Path $anterior 'phonebox-seguro.jks'))) { $firma = $anterior }
$keystore = Join-Path $firma 'phonebox-seguro.jks'
$claveFile = Join-Path $firma 'clave.txt'
if (-not (Test-Path $keystore)) {
    Paso "Creando tu clave de firma del APK en $firma"
    New-Item -ItemType Directory -Force $firma | Out-Null
    $bytes = New-Object byte[] 24
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create() # Windows PowerShell 5.1 has no static Fill()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $clave = [Convert]::ToBase64String($bytes) -replace '[+/=]', 'x'
    $codigo = Ejecutar { & $keytool -genkeypair -keystore $keystore -storetype PKCS12 -alias phonebox-seguro -keyalg RSA `
        -keysize 3072 -validity 10000 -dname 'CN=PhoneBox Seguro' -storepass $clave -keypass $clave }
    if ($codigo -or -not (Test-Path $keystore)) { throw 'keytool no pudo crear la clave de firma' }
    Set-Content -LiteralPath $claveFile -Value $clave -NoNewline -Encoding ascii
}
$clave = (Get-Content -LiteralPath $claveFile -Raw).Trim()
$env:PHONEBOX_STORE_FILE = $keystore
$env:PHONEBOX_STORE_PASSWORD = $clave
$env:PHONEBOX_KEY_ALIAS = 'phonebox-seguro'
$env:PHONEBOX_KEY_PASSWORD = $clave

# --- app Android --------------------------------------------------------------------------------------------------
Paso 'Compilando la app Android'
Push-Location (Join-Path $root 'android')
try {
    $codigo = Ejecutar { .\gradlew.bat --no-daemon --console=plain assembleRelease }
    if ($codigo) { throw "Gradle falló (código $codigo)" }
} finally { Pop-Location }
$apk = Get-ChildItem (Join-Path $root 'android\app\build\outputs\apk\release') -Filter '*.apk' |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $apk) { throw 'No se generó el APK' }

# --- agente -------------------------------------------------------------------------------------------------------
Paso 'Compilando el agente de Windows'
if (Test-Path $agentOut) { Remove-Item -LiteralPath $agentOut -Recurse -Force }
$codigo = Ejecutar { dotnet publish (Join-Path $root 'agent\PhoneBox.Agent') -c Release -f net10.0-windows10.0.19041.0 -r win-x64 `
    --self-contained true -o $agentOut --nologo -v q }
if ($codigo) { throw "dotnet publish falló (código $codigo)" }
Copy-Item -LiteralPath $apk.FullName -Destination (Join-Path $agentOut 'PhoneBox.apk') -Force

# --- huellas ------------------------------------------------------------------------------------------------------
$sums = Join-Path $dist 'SHA256SUMS.txt'
Get-ChildItem $agentOut -File -Include 'PhoneBoxAgent.exe', 'PhoneBoxAgent.dll', 'PhoneBox.apk' -Recurse |
    ForEach-Object { '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name } |
    Set-Content -LiteralPath $sums -Encoding ascii
Write-Host ''
Get-Content $sums
Write-Host "Listo: $agentOut" -ForegroundColor Green

# --- Smart App Control --------------------------------------------------------------------------------------------
$sac = 0
try { $sac = [int](Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction Stop).VerifiedAndReputablePolicyState } catch { }
if ($sac -eq 1) {
    Write-Warning ('Smart App Control está activado: Windows no dejará abrir PhoneBoxAgent.exe porque no tiene una firma de ' +
        'una autoridad reconocida. No lo desactives; ver README-SEGURO.md («Smart App Control»).')
}

# --- instalar en la tablet ----------------------------------------------------------------------------------------
if ($InstalarApp) {
    $adb = Join-Path $sdk 'platform-tools\adb.exe'
    if (-not (Test-Path $adb)) { throw "No encuentro adb en $adb" }
    $target = if ($Serial) { @('-s', $Serial) } else { @() }
    Paso 'Instalando PhoneBox.apk en la tablet (acepta el aviso de depuración USB si aparece)'
    $codigo = Ejecutar { & $adb @target install -r (Join-Path $agentOut 'PhoneBox.apk') }
    if ($codigo) { throw 'adb install falló: revisa que la depuración USB esté activa y autorizada para este PC' }
}
