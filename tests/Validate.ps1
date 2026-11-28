# Validate.ps1 - roda no GitHub Actions (Windows PowerShell 5.1, windows-latest) a cada push.
# O runner é uma máquina descartável, então aqui dá para aplicar e desfazer os ajustes de verdade.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'app'
$script:fail = 0
function Fail([string]$m) { Write-Host "::error::$m"; $script:fail++ }
function Section([string]$t) { Write-Host ''; Write-Host "==== $t ====" -ForegroundColor Cyan }

Section '1. Sintaxe'
Get-ChildItem -LiteralPath $root -Recurse -Filter *.ps1 | ForEach-Object {
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errs)
    if ($errs.Count) { foreach ($e in $errs) { Fail ("{0}:{1} {2}" -f $_.Name, $e.Extent.StartLineNumber, $e.Message) } }
    else { Write-Host "ok  $($_.Name)" }
}

Section '2. Codificação'
foreach ($f in (Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { @('.ps1', '.xaml', '.cs') -contains $_.Extension -and $_.FullName -notmatch '\\\.git\\' })) {
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count -gt 0
    if ($f.Name -eq 'install.ps1' -or $f.Extension -eq '.cs') {
        if ($nonAscii) { Fail "$($f.Name) precisa ser só ASCII" } else { Write-Host "ok  $($f.Name) (ASCII)" }
    } elseif ($f.Extension -eq '.ps1' -and $nonAscii -and -not $hasBom) {
        Fail "$($f.Name) tem acentos e precisa de UTF-8 com BOM (senão o PowerShell 5.1 lê errado)"
    } else { Write-Host "ok  $($f.Name)" }
}

Section '3. XAML'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
$xaml = [IO.File]::ReadAllText((Join-Path $app 'UI.xaml'), [Text.Encoding]::UTF8)
try { $null = [Windows.Markup.XamlReader]::Parse($xaml); Write-Host 'ok  UI.xaml carrega' } catch { Fail "UI.xaml: $($_.Exception.Message)" }
$names = @([regex]::Matches($xaml, '\sx:Name="([A-Za-z0-9_]+)"') | ForEach-Object { $_.Groups[1].Value })
$mainSrc = [IO.File]::ReadAllText((Join-Path $app 'PCHub.ps1'))
$used = @([regex]::Matches($mainSrc, '\$UI\.([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
foreach ($u in $used) { if ($names -notcontains $u) { Fail "PCHub.ps1 usa `$UI.$u, que não existe no UI.xaml" } }
Write-Host ("ok  {0} elementos referenciados" -f $used.Count)

Section '4. Módulos e C#'
. (Join-Path $app 'Core.ps1')
. (Join-Path $app 'System.ps1')
. (Join-Path $app 'Cleanup.ps1')
. (Join-Path $app 'Tweaks.ps1')
Import-HubNative
[void][PCHub.Native]::CpuUsage(); Start-Sleep -Milliseconds 500
$cpu = [PCHub.Native]::CpuUsage(); $mem = [PCHub.Native]::Memory()
Write-Host ("ok  CPU {0:N1}%  RAM {1:N1}/{2:N1} GB" -f $cpu, (($mem[0] - $mem[1]) / 1GB), ($mem[0] / 1GB))
if ($mem[0] -le 0) { Fail 'Memory() voltou zero' }

Section '5. Limpeza segura (pasta de teste)'
$sand = Join-Path $env:TEMP ('pchub_test_' + [guid]::NewGuid().ToString('N'))
$target = Join-Path $sand 'alvo'
$outside = Join-Path $sand 'fora'
New-Item -ItemType Directory -Path (Join-Path $target 'sub\deep'), $outside -Force | Out-Null
'x' * 1000 | Set-Content (Join-Path $target 'a.tmp')
'x' * 1000 | Set-Content (Join-Path $target 'sub\b.tmp')
'x' * 1000 | Set-Content (Join-Path $target 'sub\deep\c.tmp')
'NAO APAGAR' | Set-Content (Join-Path $outside 'sentinela.txt')
cmd /c mklink /J "$(Join-Path $target 'link')" "$outside" | Out-Null
$old = Join-Path $target 'antigo.tmp'
'x' * 1000 | Set-Content $old
(Get-Item $old).CreationTime = (Get-Date).AddDays(-3); (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-3)

$m = [PCHub.Native]::Measure($target, '*', 0, $true)
Write-Host ("medido: {0} arquivos, {1} bytes" -f $m.Files, $m.Bytes)
if ($m.Files -ne 4) { Fail "Measure deveria achar 4 arquivos (achou $($m.Files)) - junção não pode ser seguida" }

$r = [PCHub.Native]::Clean($target, '*', 24, $true)
if (-not (Test-Path $old) -and (Test-Path (Join-Path $target 'a.tmp'))) { Write-Host 'ok  filtro de idade: só o arquivo antigo saiu' } else { Fail 'filtro de idade não funcionou' }

$r = [PCHub.Native]::Clean($target, '*', 0, $true)
if (-not (Test-Path (Join-Path $outside 'sentinela.txt'))) { Fail 'A LIMPEZA SEGUIU UMA JUNÇÃO E APAGOU ARQUIVO DE FORA!' } else { Write-Host 'ok  junção não foi seguida (sentinela intacta)' }
if (-not (Test-Path $target)) { Fail 'a pasta raiz não pode ser apagada' }
if (Test-Path (Join-Path $target 'sub\deep\c.tmp')) { Fail 'arquivos internos não foram apagados' } else { Write-Host ("ok  limpou {0} arquivos" -f $r.Files) }
if (Test-Path (Join-Path $target 'sub')) { Fail 'subpastas vazias deveriam sair' } else { Write-Host 'ok  subpastas vazias removidas' }
cmd /c rmdir "$(Join-Path $target 'link')" | Out-Null
Remove-Item -LiteralPath $sand -Recurse -Force

Section '6. Categorias de limpeza (só medição)'
$ids = @($Global:HubCleanCategories | ForEach-Object { $_.Id })
if (@($ids | Sort-Object -Unique).Count -ne $ids.Count) { Fail 'IDs de limpeza repetidos' }
foreach ($c in $Global:HubCleanCategories) {
    try { $mm = Measure-HubCleanCategory $c; Write-Host ("{0,-14} {1,10}  {2}" -f $c.Id, (Format-Bytes $mm.Bytes), $c.Name) }
    catch { Fail "Medir $($c.Id): $($_.Exception.Message)" }
}

Section '7. Limpeza real das categorias seguras'
foreach ($id in 'temp_user', 'browsers', 'apps', 'thumbs', 'dumps', 'wu_cache', 'delivery_opt', 'recycle') {
    $c = Get-HubCleanCategory $id
    $res = Invoke-HubCleanCategory $c
    if ($res.Error) { Fail "Limpar $id : $($res.Error)" } else { Write-Host ("ok  {0,-14} {1} liberados ({2} em uso)" -f $id, (Format-Bytes $res.Bytes), $res.Failed) }
}
if ((Get-Service wuauserv).Status -eq 'Stopped' -and (Get-Service wuauserv).StartType -ne 'Disabled') { Write-Host 'aviso: wuauserv parado (ele é iniciado sob demanda)' }

Section '8. Ajustes: aplicar e desfazer de verdade'
$tids = @($Global:HubTweaks | ForEach-Object { $_.Id })
if (@($tids | Sort-Object -Unique).Count -ne $tids.Count) { Fail 'IDs de ajuste repetidos' }
foreach ($t in $Global:HubTweaks) {
    if ($Global:HubTweakGroups -notcontains $t.Group) { Fail "$($t.Id) com grupo desconhecido" }
    foreach ($p in 'Name', 'Desc', 'Short') { if (-not $t.$p) { Fail "$($t.Id) sem $p" } }
    try {
        $before = Test-HubTweak $t
        Enable-HubTweak $t
        $on = Test-HubTweak $t
        Disable-HubTweak $t
        $after = Test-HubTweak $t
        $line = "{0,-16} antes={1,-5} ligado={2,-5} desfeito={3,-5}" -f $t.Id, $before, $on, $after
        if (-not $on) {
            if ($t.Id -eq 'hibernate_off') { Write-Host "$line (VM sem hibernação: ignorado)" } else { Fail "$line  -> não ficou ativo" }
        } elseif ($after -and $t.Id -ne 'hibernate_off') { Fail "$line  -> não desfez" }
        else { Write-Host "ok  $line" }
    } catch { Fail "Ajuste $($t.Id): $($_.Exception.Message)" }
}
$left = @(Get-HubBackup | Where-Object { $_.Kind -eq 'reg' })
if ($left.Count -gt 0) { Fail "backup.json deveria estar sem entradas de registro depois de desfazer tudo ($($left.Count) sobraram)" }

Section '9. Saúde e inicialização'
try { Get-HubHealth | ForEach-Object { Write-Host ("[{0}] {1} - {2}" -f $_.Status, $_.Title, $_.Detail) } } catch { Fail "Saúde: $($_.Exception.Message)" }
try { $items = @(Get-StartupItems); Write-Host ("ok  {0} itens de inicialização" -f $items.Count) } catch { Fail "Inicialização: $($_.Exception.Message)" }
try { $si = Get-SystemInfo; Write-Host ("ok  {0} | {1} | {2}" -f $si.Cpu, $si.Gpu, $si.Os) } catch { Fail "SystemInfo: $($_.Exception.Message)" }

Section '10. LibreHardwareMonitor no PowerShell 5.1'
try {
    $Global:HubLibDir = Join-Path $env:TEMP ('pchub_lib_' + [guid]::NewGuid().ToString('N'))
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/LibreHardwareMonitor/LibreHardwareMonitor/releases/latest' -Headers @{ 'User-Agent' = 'PCHub-CI'; 'Authorization' = "Bearer $env:GITHUB_TOKEN" }
    $asset = $rel.assets | Where-Object { $_.name -eq 'LibreHardwareMonitor.zip' } | Select-Object -First 1
    $tmp = Join-Path $env:TEMP 'lhm_ci'; New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile (Join-Path $tmp 'l.zip') -UseBasicParsing
    Expand-Archive -LiteralPath (Join-Path $tmp 'l.zip') -DestinationPath (Join-Path $tmp 'x') -Force
    $dir = Get-LhmDir; New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Get-ChildItem (Join-Path $tmp 'x') -Filter *.dll | Copy-Item -Destination $dir
    [PCHub.Native]::RegisterResolver($dir)
    [void][Reflection.Assembly]::LoadFrom((Join-Path $dir 'LibreHardwareMonitorLib.dll'))
    $pc = New-Object LibreHardwareMonitor.Hardware.Computer
    $pc.IsCpuEnabled = $true
    $pc.Open()
    foreach ($hw in $pc.Hardware) {
        $hw.Update()
        Write-Host ("ok  {0}: {1} ({2} sensores)" -f $hw.HardwareType, $hw.Name, @($hw.Sensors).Count)
        foreach ($s in $hw.Sensors) { if ($s.SensorType.ToString() -eq 'Temperature') { Write-Host ("      {0} = {1}" -f $s.Name, $s.Value) } }
    }
    $pc.Close()
    Write-Host ("ok  LibreHardwareMonitor {0} carregou (sem PawnIO no runner, sem temperatura é esperado)" -f $rel.tag_name)
} catch { Fail "LibreHardwareMonitor: $($_.Exception.ToString())" }

Section '11. Atualização (API do GitHub)'
try {
    $cfg = Get-HubConfig
    $h = @{ 'User-Agent' = 'PCHub-CI'; 'Authorization' = "Bearer $env:GITHUB_TOKEN" }
    $c = Invoke-RestMethod -Uri ('https://api.github.com/repos/{0}/{1}/commits/{2}' -f $cfg.owner, $cfg.repo, $cfg.branch) -Headers $h
    Write-Host ("ok  último commit {0}: {1}" -f $c.sha.Substring(0, 7), (($c.commit.message -split "`n")[0]))
    if ($env:GITHUB_REPOSITORY -and $env:GITHUB_REPOSITORY -ne ('{0}/{1}' -f $cfg.owner, $cfg.repo)) { Fail "config.json aponta para $($cfg.owner)/$($cfg.repo), mas o repositório é $env:GITHUB_REPOSITORY" }
} catch { Fail "API do GitHub: $($_.Exception.Message)" }

Section '12. Interface (abre a janela, navega por todas as abas e fecha)'
Remove-Item -LiteralPath (Get-LhmDir) -Recurse -Force -ErrorAction SilentlyContinue
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$p = Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"{0}"' -f (Join-Path $app 'PCHub.ps1')), '-SelfTest') -PassThru -Wait -NoNewWindow
if ($p.ExitCode -ne 0) { Fail "SelfTest da interface saiu com código $($p.ExitCode)" } else { Write-Host 'ok  interface' }

Write-Host ''
if ($script:fail -gt 0) { Write-Host "$script:fail problema(s)." -ForegroundColor Red; exit 1 }
Write-Host 'Tudo certo.' -ForegroundColor Green
exit 0
