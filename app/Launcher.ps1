# Launcher.ps1 - pede administrador, baixa a versão nova do GitHub (se houver) e abre o PC Hub.
# É o que o atalho da Área de Trabalho executa.
param([switch]$NoUpdate)

$AppDir = $PSScriptRoot
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    if ($NoUpdate) { $a += '-NoUpdate' }
    try { Start-Process -FilePath $PsExe -Verb RunAs -ArgumentList $a } catch {}
    return
}

try {
    . (Join-Path $AppDir 'Core.ps1')
    if (-not $NoUpdate -and (Get-HubSettings).AutoUpdate) {
        $u = Test-HubUpdate -TimeoutSec 5
        if ($u -and $u.Available) { Install-HubUpdate $u }
    }
} catch {
    try { Write-HubLog ('Launcher: não deu para verificar atualização ({0})' -f $_.Exception.Message) } catch {}
}

& (Join-Path $AppDir 'PCHub.ps1')
