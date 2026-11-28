# Core.ps1 - funções base do PC Hub (caminhos, log, registro, atualização, ponto de restauração).
# Não depende de interface: é carregado pela janela principal, pelo Launcher e pelas tarefas em segundo plano.

$Global:HubVersion = '1.0.0'
$Global:HubAppDir  = $PSScriptRoot
$Global:HubRoot    = Split-Path -Parent $PSScriptRoot
$Global:HubDataDir = Join-Path $Global:HubRoot 'data'
$Global:HubLibDir  = Join-Path $Global:HubRoot 'lib'
$Global:HubLogFile = Join-Path $Global:HubDataDir 'pchub.log'

if (-not (Test-Path -LiteralPath $Global:HubDataDir)) { New-Item -ItemType Directory -Path $Global:HubDataDir -Force | Out-Null }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

# ------------------------------------------------------------------ utilidades

function Test-IsAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-HubLog([string]$Message) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    try { [IO.File]::AppendAllText($Global:HubLogFile, ((Get-Date -Format 'yyyy-MM-dd ') + $line + "`r`n"), [Text.Encoding]::UTF8) } catch {}
    if ($Global:Sync -and $Global:Sync.Log) { $Global:Sync.Log.Enqueue($line) }
}

function Format-Bytes([double]$Bytes) {
    if ($Bytes -lt 0) { return '—' }
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N0} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function ConvertTo-Num($s) {
    $d = 0.0
    if ([double]::TryParse([string]$s, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return $null
}

# Executa um programa sem abrir janela e devolve saída + código.
function Invoke-Exe {
    param([string]$File, [string]$Arguments = '', [int]$TimeoutMs = 15000)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    try { $psi.StandardOutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch {}
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    try { [void]$p.Start() } catch { return [pscustomobject]@{ ExitCode = -1; Output = ''; Error = $_.Exception.Message } }
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutMs)) {
        try { $p.Kill() } catch {}
        return [pscustomobject]@{ ExitCode = -2; Output = ''; Error = 'Tempo esgotado' }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Output = $outTask.Result; Error = $errTask.Result }
}

# ------------------------------------------------------------------ C# auxiliar (compilado uma vez e guardado em cache)

function Import-HubNative {
    if ('PCHub.Native' -as [type]) { return }
    $src = Join-Path $Global:HubAppDir 'Native.cs'
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $src).Hash.Substring(0, 12)
    $dll = Join-Path $Global:HubDataDir ("native-{0}.dll" -f $hash)
    if (-not (Test-Path -LiteralPath $dll)) {
        Get-ChildItem -LiteralPath $Global:HubDataDir -Filter 'native-*.dll' -ErrorAction SilentlyContinue |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
        $code = [IO.File]::ReadAllText($src)
        Add-Type -TypeDefinition $code -Language CSharp -OutputAssembly $dll -OutputType Library
    }
    if (-not ('PCHub.Native' -as [type])) { Add-Type -Path $dll }
}

# ------------------------------------------------------------------ JSON (configuração, estado, preferências)

function Read-HubJson([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { return $null }
}

function Write-HubJson([string]$Path, $Object) {
    $json = ConvertTo-Json -InputObject $Object -Depth 6
    [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding($false)))
}

function Get-HubConfig {
    $c = Read-HubJson (Join-Path $Global:HubAppDir 'config.json')
    if (-not $c) { $c = [pscustomobject]@{ owner = ''; repo = 'pc-hub'; branch = 'main' } }
    return $c
}

function Get-HubSettings {
    $defaults = [ordered]@{ AutoUpdate = $true; RestorePoint = $true }
    $s = Read-HubJson (Join-Path $Global:HubDataDir 'settings.json')
    if ($s) { foreach ($p in $s.PSObject.Properties) { $defaults[$p.Name] = $p.Value } }
    return [pscustomobject]$defaults
}

function Save-HubSettings($Settings) { Write-HubJson (Join-Path $Global:HubDataDir 'settings.json') $Settings }

function Get-HubState {
    $s = Read-HubJson (Join-Path $Global:HubDataDir 'state.json')
    if (-not $s) { $s = [pscustomobject]@{ sha = ''; message = 'Versão local'; date = '' } }
    return $s
}

function Save-HubState($State) { Write-HubJson (Join-Path $Global:HubDataDir 'state.json') $State }

# ------------------------------------------------------------------ atualização via GitHub

function Get-GitHubHeaders { return @{ 'User-Agent' = 'PCHub-Updater'; 'Accept' = 'application/vnd.github+json' } }

function Test-HubUpdate([int]$TimeoutSec = 6) {
    $cfg = Get-HubConfig
    if (-not $cfg.owner) { throw 'config.json sem o dono do repositório.' }
    $url = 'https://api.github.com/repos/{0}/{1}/commits/{2}' -f $cfg.owner, $cfg.repo, $cfg.branch
    $r = Invoke-RestMethod -Uri $url -Headers (Get-GitHubHeaders) -TimeoutSec $TimeoutSec
    $state = Get-HubState
    return [pscustomobject]@{
        Available = ($r.sha -and $r.sha -ne $state.sha)
        Sha       = [string]$r.sha
        Message   = ([string]$r.commit.message -split "`n")[0]
        Date      = [string]$r.commit.committer.date
    }
}

function Get-HubChangelog([int]$Count = 12) {
    $cfg = Get-HubConfig
    $url = 'https://api.github.com/repos/{0}/{1}/commits?sha={2}&per_page={3}' -f $cfg.owner, $cfg.repo, $cfg.branch, $Count
    $list = Invoke-RestMethod -Uri $url -Headers (Get-GitHubHeaders) -TimeoutSec 10
    foreach ($c in $list) {
        [pscustomobject]@{ Sha = [string]$c.sha; Message = ([string]$c.commit.message -split "`n")[0]; Date = [string]$c.commit.committer.date }
    }
}

function Install-HubUpdate($Info) {
    $cfg = Get-HubConfig
    $tmp = Join-Path $env:TEMP ('pchub_upd_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $zip = Join-Path $tmp 'src.zip'
        $url = 'https://codeload.github.com/{0}/{1}/zip/{2}' -f $cfg.owner, $cfg.repo, $Info.Sha
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -Headers @{ 'User-Agent' = 'PCHub-Updater' } -TimeoutSec 90
        Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
        $src = Get-ChildItem -LiteralPath $tmp -Directory | Select-Object -First 1
        $srcApp = Join-Path $src.FullName 'app'
        if (-not (Test-Path -LiteralPath (Join-Path $srcApp 'PCHub.ps1'))) { throw 'Pacote de atualização inválido.' }
        Copy-Item -Path (Join-Path $srcApp '*') -Destination $Global:HubAppDir -Recurse -Force
        Get-ChildItem -LiteralPath $Global:HubAppDir -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
        Save-HubState ([pscustomobject]@{ sha = $Info.Sha; message = $Info.Message; date = $Info.Date })
        Write-HubLog ('Atualizado para {0}: {1}' -f $Info.Sha.Substring(0, 7), $Info.Message)
    }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ------------------------------------------------------------------ registro

function Get-RegValue([string]$Path, [string]$Name, $Default = $null) {
    try {
        $k = Get-Item -LiteralPath $Path -ErrorAction Stop
        $v = $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
        if ($null -eq $v) { return $Default }
        return $v
    } catch { return $Default }
}

function Set-RegValue([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Remove-RegValue([string]$Path, [string]$Name) {
    if (Test-Path -LiteralPath $Path) { Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction SilentlyContinue }
}

# Backup dos valores originais: data\backup.json guarda o que existia antes de cada ajuste.
function Get-HubBackup {
    $b = Read-HubJson (Join-Path $Global:HubDataDir 'backup.json')
    if (-not $b) { return @() }
    return @($b)
}

function Save-HubBackup($Entries) { Write-HubJson (Join-Path $Global:HubDataDir 'backup.json') @($Entries) }

function Set-RegTracked([string]$TweakId, $Item) {
    if ($Item.OnlyIfExists -and -not (Test-Path -LiteralPath $Item.Path)) { return }
    $backup = @(Get-HubBackup)
    $known = $backup | Where-Object { $_.Kind -eq 'reg' -and $_.Tweak -eq $TweakId -and $_.Path -eq $Item.Path -and $_.Name -eq $Item.Name }
    if (-not $known) {
        $existed = $false; $val = $null; $type = $Item.Type
        try {
            $k = Get-Item -LiteralPath $Item.Path -ErrorAction Stop
            $v = $k.GetValue($Item.Name, $null, 'DoNotExpandEnvironmentNames')
            if ($null -ne $v) { $existed = $true; $val = $v; $type = $k.GetValueKind($Item.Name).ToString() }
        } catch {}
        $backup += [pscustomobject]@{ Kind = 'reg'; Tweak = $TweakId; Path = $Item.Path; Name = $Item.Name; Existed = $existed; Value = $val; Type = $type }
        Save-HubBackup $backup
    }
    Set-RegValue $Item.Path $Item.Name $Item.Value $Item.Type
}

function Restore-RegTracked($Tweak) {
    $backup = @(Get-HubBackup)
    foreach ($r in @($Tweak.Reg)) {
        if (-not $r) { continue }
        if ($r.OnlyIfExists -and -not (Test-Path -LiteralPath $r.Path)) { continue }
        $e = $backup | Where-Object { $_.Kind -eq 'reg' -and $_.Tweak -eq $Tweak.Id -and $_.Path -eq $r.Path -and $_.Name -eq $r.Name } | Select-Object -First 1
        # Se o valor original já era igual ao do ajuste, voltar para ele não desfaz nada: usa o padrão do Windows.
        if ($e -and -not ($e.Existed -and ("$($e.Value)" -eq "$($r.Value)"))) {
            if ($e.Existed) { Set-RegValue $e.Path $e.Name $e.Value $e.Type } else { Remove-RegValue $e.Path $e.Name }
        } else {
            if ($null -eq $r.Default) { Remove-RegValue $r.Path $r.Name } else { Set-RegValue $r.Path $r.Name $r.Default $r.Type }
        }
    }
    Save-HubBackup @($backup | Where-Object { -not ($_.Kind -eq 'reg' -and $_.Tweak -eq $Tweak.Id) })
}

function Set-TweakData([string]$TweakId, [string]$Name, $Value) {
    $backup = @(Get-HubBackup | Where-Object { -not ($_.Kind -eq 'data' -and $_.Tweak -eq $TweakId -and $_.Name -eq $Name) })
    $backup += [pscustomobject]@{ Kind = 'data'; Tweak = $TweakId; Name = $Name; Value = $Value }
    Save-HubBackup $backup
}

function Get-TweakData([string]$TweakId, [string]$Name) {
    $e = Get-HubBackup | Where-Object { $_.Kind -eq 'data' -and $_.Tweak -eq $TweakId -and $_.Name -eq $Name } | Select-Object -First 1
    if ($e) { return $e.Value }
    return $null
}

function Clear-TweakData([string]$TweakId) {
    Save-HubBackup @(Get-HubBackup | Where-Object { -not ($_.Kind -eq 'data' -and $_.Tweak -eq $TweakId) })
}

# ------------------------------------------------------------------ ponto de restauração

function New-HubRestorePoint([string]$Description = 'PC Hub - antes das otimizações') {
    try { Enable-ComputerRestore -Drive ($env:SystemDrive + '\') -ErrorAction Stop }
    catch { Write-HubLog ('Aviso: não consegui ligar a Proteção do Sistema: {0}' -f $_.Exception.Message) }
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $old = Get-RegValue $key 'SystemRestorePointCreationFrequency'
    $ok = $false
    try {
        Set-RegValue $key 'SystemRestorePointCreationFrequency' 0 'DWord'   # libera mais de um ponto por dia
        Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        $ok = $true
    } catch {
        Write-HubLog ('Aviso: o ponto de restauração falhou: {0}' -f $_.Exception.Message)
    } finally {
        if ($null -eq $old) { Remove-RegValue $key 'SystemRestorePointCreationFrequency' }
        else { Set-RegValue $key 'SystemRestorePointCreationFrequency' $old 'DWord' }
    }
    return $ok
}

# Cria no máximo um ponto por sessão do app (antes da primeira mudança).
function Confirm-SessionRestorePoint {
    if ($Global:Sync -and $Global:Sync.RestorePointDone) { return }
    if ($Global:Sync) { $Global:Sync.Progress = 'Criando ponto de restauração (até 1 minuto)...' }
    Write-HubLog 'Criando ponto de restauração antes das mudanças...'
    if (New-HubRestorePoint) { Write-HubLog 'Ponto de restauração criado.' }
    if ($Global:Sync) { $Global:Sync.RestorePointDone = $true }
}

# ------------------------------------------------------------------ manutenção do log
try {
    if ((Test-Path -LiteralPath $Global:HubLogFile) -and ((Get-Item -LiteralPath $Global:HubLogFile).Length -gt 2MB)) {
        Move-Item -LiteralPath $Global:HubLogFile -Destination ($Global:HubLogFile + '.old') -Force
    }
} catch {}
