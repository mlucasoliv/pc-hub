# PC Hub - installer (keep this file ASCII only: it runs through "irm | iex").
# Usage (PowerShell):  irm https://raw.githubusercontent.com/mlucasoliv/pc-hub/main/install.ps1 | iex

$ErrorActionPreference = 'Stop'
$Owner  = 'mlucasoliv'
$Repo   = 'pc-hub'
$Branch = 'main'
if ($env:PCHUB_BRANCH) { $Branch = $env:PCHUB_BRANCH }   # used by the CI to test a branch before it reaches main

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

$Root = Join-Path $env:LOCALAPPDATA 'PCHub'
$App  = Join-Path $Root 'app'
$Data = Join-Path $Root 'data'
$Headers = @{ 'User-Agent' = 'PCHub-Installer' }
$WinPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

Write-Host ''
Write-Host '  PC Hub - instalando...' -ForegroundColor Magenta

$commit = Invoke-RestMethod -Uri ("https://api.github.com/repos/{0}/{1}/commits/{2}" -f $Owner, $Repo, $Branch) -Headers $Headers
$sha = [string]$commit.sha

$tmp = Join-Path $env:TEMP ('pchub_install_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $zip = Join-Path $tmp 'src.zip'
    Invoke-WebRequest -Uri ("https://codeload.github.com/{0}/{1}/zip/{2}" -f $Owner, $Repo, $sha) -OutFile $zip -UseBasicParsing -Headers $Headers
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    $src = Get-ChildItem -LiteralPath $tmp -Directory | Select-Object -First 1
    New-Item -ItemType Directory -Path $App, $Data -Force | Out-Null
    Copy-Item -Path (Join-Path $src.FullName 'app\*') -Destination $App -Recurse -Force
    Get-ChildItem -LiteralPath $App -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

$state = [ordered]@{ sha = $sha; message = (([string]$commit.commit.message) -split "`n")[0]; date = [string]$commit.commit.committer.date }
[IO.File]::WriteAllText((Join-Path $Data 'state.json'), (ConvertTo-Json -InputObject $state), (New-Object Text.UTF8Encoding($false)))

# Program integration (PCHub.exe, shortcuts, Settings > Apps). Always runs in Windows PowerShell 5.1,
# even if this installer was started from PowerShell 7.
$env:PCHUB_APP = $App
& $WinPs -NoProfile -ExecutionPolicy Bypass -Command ". (Join-Path `$env:PCHUB_APP 'Core.ps1'); . (Join-Path `$env:PCHUB_APP 'System.ps1'); . (Join-Path `$env:PCHUB_APP 'Tweaks.ps1'); . (Join-Path `$env:PCHUB_APP 'Setup.ps1'); Install-HubIntegration -CreateDesktop | Out-Null"
$exe = Join-Path $Root 'PCHub.exe'

if (-not (Test-Path -LiteralPath $exe)) {
    # fallback: shortcuts that start the launcher through PowerShell
    Write-Host '  Aviso: nao consegui gerar o PCHub.exe; usando atalho pelo PowerShell.' -ForegroundColor Yellow
    $launcher = Join-Path $App 'Launcher.ps1'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($lnkPath in @((Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Hub.lnk'), (Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Hub.lnk'))) {
        $lnk = $shell.CreateShortcut($lnkPath)
        $lnk.TargetPath = $WinPs
        $lnk.Arguments = ('-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}"' -f $launcher)
        $lnk.WorkingDirectory = $App
        $lnk.IconLocation = (Join-Path $App 'pchub.ico')
        $lnk.WindowStyle = 7
        $lnk.Save()
    }
}

Write-Host ('  Instalado em {0}' -f $Root) -ForegroundColor Green
Write-Host '  Atalho "PC Hub" na Area de Trabalho e no menu Iniciar; aparece em Configuracoes > Aplicativos.' -ForegroundColor Green

if ($env:PCHUB_NO_LAUNCH) { return }
Write-Host '  Abrindo (o Windows vai pedir permissao de administrador)...' -ForegroundColor Gray
if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe -ArgumentList '--no-update' }
else { Start-Process -FilePath $WinPs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f (Join-Path $App 'Launcher.ps1')), '-NoUpdate') }
