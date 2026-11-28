# Launcher.ps1 - roda dentro do PCHub.exe (ou pelo PowerShell): pede administrador, baixa a versão nova
# do GitHub (se houver) e abre o PC Hub. Com -Uninstall, desinstala o PC Hub.
param([switch]$NoUpdate, [switch]$Uninstall, [switch]$Silent, [switch]$SelfTest)

$AppDir = $PSScriptRoot
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    if ($NoUpdate) { $a += '-NoUpdate' }
    if ($Uninstall) { $a += '-Uninstall' }
    if ($Silent) { $a += '-Silent' }
    try { Start-Process -FilePath $PsExe -Verb RunAs -ArgumentList $a } catch {}
    return
}

if ($Uninstall) {
    . (Join-Path $AppDir 'Core.ps1')
    . (Join-Path $AppDir 'System.ps1')
    . (Join-Path $AppDir 'Tweaks.ps1')
    . (Join-Path $AppDir 'Setup.ps1')
    try { Import-HubNative } catch {}
    try { [void](Uninstall-PCHub -Silent:$Silent) }
    catch {
        Write-HubLog ('Desinstalação falhou: {0}' -f $_.Exception.Message)
        if (-not $Silent) {
            Add-Type -AssemblyName PresentationFramework
            [System.Windows.MessageBox]::Show("A desinstalação falhou:`n`n$($_.Exception.Message)", 'PC Hub', 'OK', 'Error') | Out-Null
        }
    }
    return
}

try {
    . (Join-Path $AppDir 'Core.ps1')
    if (-not $NoUpdate -and -not $SelfTest -and (Get-HubSettings).AutoUpdate) {
        $u = Test-HubUpdate -TimeoutSec 5
        if ($u -and $u.Available) { Install-HubUpdate $u }
    }
} catch {
    try { Write-HubLog ('Launcher: não deu para verificar atualização ({0})' -f $_.Exception.Message) } catch {}
}

& (Join-Path $AppDir 'PCHub.ps1') -SelfTest:$SelfTest
