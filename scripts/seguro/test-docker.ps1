<#
.SYNOPSIS
  Corre las pruebas del agente en un contenedor Linux de Docker.

.DESCRIPTION
  Smart App Control no deja cargar en Windows los ensamblados .NET compilados en este equipo, así que las pruebas se
  corren en la imagen oficial del SDK de .NET 10 (mcr.microsoft.com/dotnet/sdk:10.0). El código se monta solo para
  lectura y se copia dentro del contenedor sin bin/obj, que se borra al terminar.

.EXAMPLE
  .\scripts\seguro\test-docker.ps1
  .\scripts\seguro\test-docker.ps1 -Filtro SeguroTests
#>
param(
    [string]$Filtro # parte del nombre de las pruebas a correr (por ejemplo SeguroTests); vacío = todas
)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'Falta Docker Desktop (y que esté abierto).' }

$filter = if ($Filtro) { "--filter 'FullyQualifiedName~$Filtro'" } else { '' }
$script = @"
set -e
mkdir /work
cd /src
tar --exclude=./.git --exclude=bin --exclude=obj --exclude=./android/.gradle --exclude=./android/app/build \
    --exclude=./android/build --exclude=./dist --exclude=./ios --exclude=./docs -cf - . | tar -xf - -C /work
cd /work/agent/PhoneBox.Agent.Tests
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
dotnet test --nologo $filter
"@ -replace "`r", ''

$antes = $ErrorActionPreference
$ErrorActionPreference = 'Continue' # Windows PowerShell 5.1 toma como error lo que docker escribe en stderr
try {
    docker run --rm -v "${root}:/src:ro" mcr.microsoft.com/dotnet/sdk:10.0 bash -c $script 2>&1 | ForEach-Object { "$_" }
    $codigo = $LASTEXITCODE
} finally { $ErrorActionPreference = $antes }
if ($codigo) { throw "Las pruebas fallaron (código $codigo)" }
