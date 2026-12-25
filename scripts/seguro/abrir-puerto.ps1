<#
.SYNOPSIS
  Permite en el firewall de Windows que la tablet llegue al agente (requiere PowerShell como administrador).

.DESCRIPTION
  Crea una sola regla: puerto TCP 8766, solo en redes marcadas como privadas y solo para equipos de tu misma red.
  Con -Quitar la elimina.
#>
param([switch]$Quitar)
$ErrorActionPreference = 'Stop'
$yo = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $yo.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Abre PowerShell como administrador para ejecutar este script.' }
Get-NetFirewallRule -DisplayName 'PhoneBox Seguro' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
if ($Quitar) { Write-Host 'Regla eliminada.'; return }
New-NetFirewallRule -DisplayName 'PhoneBox Seguro' -Description 'La tablet se conecta al agente de PhoneBox Seguro en Docker' `
    -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8766 -Profile Private -RemoteAddress LocalSubnet | Out-Null
Write-Host 'Listo: el puerto 8766 queda abierto solo para tu red privada.'
