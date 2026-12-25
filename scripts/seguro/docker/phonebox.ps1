# phonebox.ps1 está ahora en scripts\seguro. Este archivo solo mantiene los comandos y accesos anteriores.
& (Join-Path (Split-Path $PSScriptRoot) 'phonebox.ps1') @args
