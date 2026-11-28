#Requires -Version 5.1
# PC Hub - limpeza, otimização e monitoramento de temperatura para Windows.
# Janela em WPF; tarefas pesadas rodam em segundo plano para a interface não travar.
param([switch]$SelfTest)

$ErrorActionPreference = 'Continue'
$AppDir = $PSScriptRoot
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# ------------------------------------------------------------------ administrador + STA
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $exe = Join-Path (Split-Path -Parent $AppDir) 'PCHub.exe'
    try {
        if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe -ArgumentList '--no-update' }
        else { Start-Process -FilePath $PsExe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath)) }
    } catch {}
    return
}
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process -FilePath $PsExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    return
}

. (Join-Path $AppDir 'Core.ps1')
. (Join-Path $AppDir 'System.ps1')
. (Join-Path $AppDir 'Cleanup.ps1')
. (Join-Path $AppDir 'Tweaks.ps1')
. (Join-Path $AppDir 'Setup.ps1')
. (Join-Path $AppDir 'Uninstaller.ps1')

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

try { Import-HubNative }
catch {
    [System.Windows.MessageBox]::Show("Não consegui preparar o PC Hub:`n`n$($_.Exception.Message)", 'PC Hub', 'OK', 'Error') | Out-Null
    return
}

# remoção pendente do sensor (a DLL estava em uso na hora de remover)
$flag = Join-Path $HubDataDir 'remove-lhm.flag'
if (Test-Path -LiteralPath $flag) {
    Remove-Item -LiteralPath (Get-LhmDir) -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
}

$Global:Sync = [hashtable]::Synchronized(@{
    Log              = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    Sensors          = $null
    SensorGen        = 0
    SensorStatus     = 'iniciando'
    SensorError      = ''
    Progress         = ''
    RestorePointDone = $false
    Stop             = $false
})

$Settings = Get-HubSettings
$script:SelfTestErrors = New-Object System.Collections.ArrayList
Write-HubLog ('PC Hub {0} aberto.' -f $HubVersion)

# ------------------------------------------------------------------ janela
$xamlText = [IO.File]::ReadAllText((Join-Path $AppDir 'UI.xaml'), [Text.Encoding]::UTF8)
$Window = [Windows.Markup.XamlReader]::Parse($xamlText)
$UI = @{}
foreach ($m in [regex]::Matches($xamlText, '\sx:Name="([A-Za-z0-9_]+)"')) {
    $n = $m.Groups[1].Value
    $el = $Window.FindName($n)
    if ($el) { $UI[$n] = $el }
}
try { $Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri (Join-Path $AppDir 'pchub.ico'))) } catch {}

$NS = 'xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"'
function New-Xaml([string]$Inner) { return [Windows.Markup.XamlReader]::Parse($Inner) }
function Esc([string]$s) { if ($null -eq $s) { return '' }; return [Security.SecurityElement]::Escape($s) }

$script:BrushCache = @{}
function Get-Brush([string]$Hex) {
    if (-not $script:BrushCache.ContainsKey($Hex)) {
        $b = New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($Hex))
        $b.Freeze()
        $script:BrushCache[$Hex] = $b
    }
    return $script:BrushCache[$Hex]
}

function Add-LogLine([string]$Line) {
    if (-not $Line) { return }
    $UI.LogBox.AppendText($Line + "`r`n")
    if ($UI.LogBox.Text.Length -gt 80000) { $UI.LogBox.Text = $UI.LogBox.Text.Substring($UI.LogBox.Text.Length - 50000) }
    $UI.LogBox.ScrollToEnd()
    $UI.TxtStatus.Text = ($Line -replace '^\[\d\d:\d\d:\d\d\]\s*', '')
    if ($SelfTest -and $Line -cmatch '\] Erro') { [void]$script:SelfTestErrors.Add($Line) }
}

function Show-Info([string]$Text, [string]$Title = 'PC Hub') {
    if ($SelfTest) { Write-HubLog ('[mensagem] ' + $Text); return }
    [System.Windows.MessageBox]::Show($Window, $Text, $Title, 'OK', 'Information') | Out-Null
}

function Confirm-Action([string]$Text, [string]$Title = 'PC Hub') {
    if ($SelfTest) { return $false }
    return ([System.Windows.MessageBox]::Show($Window, $Text, $Title, 'YesNo', 'Question') -eq 'Yes')
}

# ------------------------------------------------------------------ tarefas em segundo plano
$script:Jobs = New-Object System.Collections.ArrayList
$script:JobQueue = New-Object System.Collections.Queue
$script:BgBoot = @'
$ErrorActionPreference = 'Continue'
. (Join-Path $HubAppDirArg 'Core.ps1')
. (Join-Path $HubAppDirArg 'System.ps1')
. (Join-Path $HubAppDirArg 'Cleanup.ps1')
. (Join-Path $HubAppDirArg 'Tweaks.ps1')
. (Join-Path $HubAppDirArg 'Setup.ps1')
. (Join-Path $HubAppDirArg 'Uninstaller.ps1')
Import-HubNative
'@

function New-HubRunspace($ArgList) {
    $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    try { $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch {}
    $rs = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
    $rs.ApartmentState = 'STA'
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Global:Sync)
    $rs.SessionStateProxy.SetVariable('BgArgs', $ArgList)
    $rs.SessionStateProxy.SetVariable('HubAppDirArg', $AppDir)
    return $rs
}

function Start-HubJob {
    param([string]$Name, [scriptblock]$Script, [object[]]$ArgList = @(), [scriptblock]$OnDone, $Context = $null, [switch]$Exclusive)
    $job = [pscustomobject]@{ Name = $Name; Script = $Script; ArgList = $ArgList; OnDone = $OnDone; Context = $Context; Exclusive = [bool]$Exclusive; PS = $null; RS = $null; Handle = $null }
    if ($job.Exclusive -and (Test-ExclusiveRunning)) {
        $script:JobQueue.Enqueue($job)
        Write-HubLog ('Na fila: {0}' -f $Name)
        return
    }
    Start-QueuedJob $job
}

function Start-QueuedJob($Job) {
    $rs = New-HubRunspace $Job.ArgList
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:BgBoot + "`n" + $Job.Script.ToString())
    $Job.PS = $ps; $Job.RS = $rs
    $Job.Handle = $ps.BeginInvoke()
    [void]$script:Jobs.Add($Job)
    Update-Busy
}

function Test-ExclusiveRunning {
    foreach ($j in $script:Jobs) { if ($j.Exclusive) { return $true } }
    return $false
}

$script:BusyTick = 0
function Update-Busy {
    $visible = @($script:Jobs | Where-Object { $_.Exclusive -or $_.Name -notlike '_*' })
    if ($visible.Count -eq 0) { $UI.TxtBusy.Text = ''; return }
    $script:BusyTick = ($script:BusyTick + 1) % 4
    $dots = '.' * $script:BusyTick
    $p = [string]$Global:Sync.Progress
    if (-not $p) { $p = $visible[0].Name }
    $UI.TxtBusy.Text = ('{0}{1}' -f $p, $dots)
}

function Invoke-JobPoll {
    $line = $null
    while ($Global:Sync.Log.TryDequeue([ref]$line)) { Add-LogLine $line }
    for ($i = $script:Jobs.Count - 1; $i -ge 0; $i--) {
        $j = $script:Jobs[$i]
        if (-not $j.Handle.IsCompleted) { continue }
        $out = $null
        $errs = New-Object System.Collections.ArrayList
        try { $out = $j.PS.EndInvoke($j.Handle) }
        catch {
            $ex = $_.Exception
            while ($ex.InnerException) { $ex = $ex.InnerException }
            [void]$errs.Add([string]$ex.Message)
        }
        try { foreach ($e in @($j.PS.Streams.Error | Select-Object -First 5)) { [void]$errs.Add($e.ToString()) } } catch {}
        try { $j.PS.Dispose() } catch {}
        try { $j.RS.Close(); $j.RS.Dispose() } catch {}
        $script:Jobs.RemoveAt($i)
        foreach ($e in $errs) { if ($e) { Write-HubLog ('Erro em "{0}": {1}' -f $j.Name, $e) } }
        if ($j.Exclusive) { $Global:Sync.Progress = '' }
        if ($j.OnDone) {
            try { & $j.OnDone $out $errs $j.Context } catch { Write-HubLog ('Erro ao concluir "{0}": {1}' -f $j.Name, $_.Exception.Message) }
        }
    }
    if (-not (Test-ExclusiveRunning) -and $script:JobQueue.Count -gt 0) { Start-QueuedJob ($script:JobQueue.Dequeue()) }
    Update-Busy
}

# ------------------------------------------------------------------ sensores (loop contínuo em segundo plano)
$script:SensorScript = {
    $myGen = $BgArgs[0]
    $lib = $BgArgs[1]
    $computer = $null
    $dll = Join-Path $lib 'LibreHardwareMonitorLib.dll'
    if (Test-Path -LiteralPath $dll) {
        try {
            [PCHub.Native]::RegisterResolver($lib)
            [void][Reflection.Assembly]::LoadFrom($dll)
            $computer = New-Object LibreHardwareMonitor.Hardware.Computer
            $computer.IsCpuEnabled = $true
            $computer.Open()
            $Sync.SensorStatus = $(if (Test-PawnIO) { 'lhm' } else { 'nopawnio' })
        } catch {
            $Sync.SensorStatus = 'erro'
            $Sync.SensorError = $_.Exception.Message
            $computer = $null
        }
    } else {
        $Sync.SensorStatus = $(if (Test-PawnIO) { 'nolib' } else { 'none' })
    }
    $smi = Find-NvidiaSmi
    $Sync.HasSmi = [bool]$smi
    $diskFree = $null; $diskTotal = $null
    $n = 0
    while ($Sync.SensorGen -eq $myGen -and -not $Sync.Stop) {
        $s = @{ Stamp = [DateTime]::Now.Ticks }
        try { $s.CpuLoad = [PCHub.Native]::CpuUsage() } catch {}
        try { $mem = [PCHub.Native]::Memory(); $s.RamTotal = [double]$mem[0]; $s.RamAvail = [double]$mem[1] } catch {}
        if ($computer) {
            try {
                foreach ($hw in $computer.Hardware) {
                    if ($hw.HardwareType.ToString() -ne 'Cpu') { continue }
                    $hw.Update()
                    $temps = @($hw.Sensors | Where-Object { $_.SensorType.ToString() -eq 'Temperature' -and $null -ne $_.Value -and $_.Value -gt 0 })
                    $pick = $temps | Where-Object { $_.Name -match 'Tctl|Tdie|Package' } | Select-Object -First 1
                    if (-not $pick) { $pick = $temps | Sort-Object Value -Descending | Select-Object -First 1 }
                    if ($pick) { $s.CpuTemp = [double]$pick.Value; $s.CpuTempName = [string]$pick.Name }
                    $pw = $hw.Sensors | Where-Object { $_.SensorType.ToString() -eq 'Power' -and $_.Name -match 'Package' -and $null -ne $_.Value } | Select-Object -First 1
                    if ($pw) { $s.CpuPower = [double]$pw.Value }
                }
            } catch {}
        }
        if ($smi) {
            try { $g = Get-NvidiaStats $smi; if ($g) { foreach ($k in $g.Keys) { $s[$k] = $g[$k] } } } catch {}
        }
        if ($n % 10 -eq 0) {
            try { $d = New-Object IO.DriveInfo ($env:SystemDrive); $diskFree = [double]$d.AvailableFreeSpace; $diskTotal = [double]$d.TotalSize } catch {}
        }
        $s.DiskFree = $diskFree; $s.DiskTotal = $diskTotal
        $Sync.Sensors = $s
        $n++
        Start-Sleep -Milliseconds 1500
    }
    if ($computer) { try { $computer.Close() } catch {} }
}

$script:SensorRuns = New-Object System.Collections.ArrayList
function Start-SensorLoop {
    for ($i = $script:SensorRuns.Count - 1; $i -ge 0; $i--) {
        $old = $script:SensorRuns[$i]
        if ($old.Handle.IsCompleted) {
            try { $old.PS.Dispose(); $old.RS.Close(); $old.RS.Dispose() } catch {}
            $script:SensorRuns.RemoveAt($i)
        }
    }
    $Global:Sync.SensorGen = [int]$Global:Sync.SensorGen + 1
    $rs = New-HubRunspace @($Global:Sync.SensorGen, (Get-LhmDir))
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:BgBoot + "`n" + $script:SensorScript.ToString())
    $h = $ps.BeginInvoke()
    [void]$script:SensorRuns.Add([pscustomobject]@{ PS = $ps; RS = $rs; Handle = $h })
}

$HistLen = 80
$script:CpuHist = New-Object 'System.Collections.Generic.List[double]'
$script:GpuHist = New-Object 'System.Collections.Generic.List[double]'
$script:CpuHistIsTemp = $null
$script:LastStamp = 0

function Push-Hist($List, [double]$Value) {
    $List.Add($Value)
    while ($List.Count -gt $HistLen) { $List.RemoveAt(0) }
}

function Update-Graph($Canvas, $LineShape, $FillShape, $Values, [double]$Min, [double]$Max) {
    # (PowerShell não diferencia maiúsculas: nomes locais não podem repetir os parâmetros)
    $w = $Canvas.ActualWidth; $h = $Canvas.ActualHeight
    if ($w -le 0 -or $h -le 0 -or $Values.Count -lt 2) { return }
    $step = $w / ($HistLen - 1)
    $x0 = $w - ($Values.Count - 1) * $step
    $linePts = New-Object Windows.Media.PointCollection
    $fillPts = New-Object Windows.Media.PointCollection
    $fillPts.Add([Windows.Point]::new($x0, $h))
    for ($i = 0; $i -lt $Values.Count; $i++) {
        $v = [math]::Max($Min, [math]::Min($Max, $Values[$i]))
        $y = $h - 3 - (($v - $Min) / ($Max - $Min)) * ($h - 6)
        $p = [Windows.Point]::new($x0 + $i * $step, $y)
        $linePts.Add($p); $fillPts.Add($p)
    }
    $fillPts.Add([Windows.Point]::new($w, $h))
    $LineShape.Points = $linePts
    $FillShape.Points = $fillPts
}

# Arco do medidor: 270 graus, começando embaixo à esquerda (mesmo centro/raio do trilho no UI.xaml).
function Set-GaugeArc($Shape, [double]$Value, [double]$Min, [double]$Max) {
    $frac = [math]::Max(0.0, [math]::Min(1.0, ($Value - $Min) / ($Max - $Min)))
    if ($frac -lt 0.005) { $Shape.Data = $null; return }
    $cx = 78.0; $cy = 78.0; $r = 66.0
    $a0 = 135.0 * [math]::PI / 180.0
    $sweep = 270.0 * $frac
    $a1 = (135.0 + $sweep) * [math]::PI / 180.0
    $fig = New-Object Windows.Media.PathFigure
    $fig.StartPoint = [Windows.Point]::new($cx + $r * [math]::Cos($a0), $cy + $r * [math]::Sin($a0))
    $fig.IsClosed = $false
    $end = [Windows.Point]::new($cx + $r * [math]::Cos($a1), $cy + $r * [math]::Sin($a1))
    $seg = [Windows.Media.ArcSegment]::new($end, [Windows.Size]::new($r, $r), 0.0, [bool]($sweep -gt 180.0), [Windows.Media.SweepDirection]::Clockwise, $true)
    [void]$fig.Segments.Add($seg)
    $geo = New-Object Windows.Media.PathGeometry
    [void]$geo.Figures.Add($fig)
    $Shape.Data = $geo
}

function Get-TempInfo([double]$T, [string]$Kind) {
    if ($Kind -eq 'gpu') { $lim = 72, 80, 86 } else { $lim = 70, 82, 88 }
    if ($T -lt 50) { return @{ Brush = (Get-Brush '#4ADE80'); Text = 'Frio' } }
    if ($T -lt $lim[0]) { return @{ Brush = (Get-Brush '#4ADE80'); Text = 'Tranquilo' } }
    if ($T -lt $lim[1]) { return @{ Brush = (Get-Brush '#FACC15'); Text = 'Normal em jogo' } }
    if ($T -lt $lim[2]) { return @{ Brush = (Get-Brush '#FB923C'); Text = 'Quente' } }
    return @{ Brush = (Get-Brush '#F87171'); Text = 'Muito quente' }
}

function Update-SensorUI {
    $s = $Global:Sync.Sensors
    Update-CpuSensorInfo $s
    if (-not $s -or $s.Stamp -eq $script:LastStamp) { return }
    $script:LastStamp = $s.Stamp

    # CPU: o medidor mostra a temperatura; sem sensor, mostra o uso
    if ($null -ne $s.CpuTemp) {
        $ti = Get-TempInfo $s.CpuTemp 'cpu'
        $UI.CpuTemp.Text = '{0:0}' -f $s.CpuTemp
        $UI.CpuUnit.Text = '°C'
        $UI.CpuTempState.Text = $ti.Text
        $UI.CpuTempState.Foreground = $ti.Brush
        Set-GaugeArc $UI.CpuArc $s.CpuTemp 20 100
        $UI.CpuArc.Stroke = $ti.Brush
        $UI.SideCpuTemp.Text = '{0:0}°' -f $s.CpuTemp
        $UI.SideCpuTemp.Foreground = $ti.Brush
        if ($script:CpuHistIsTemp -ne $true) { $script:CpuHist.Clear(); $script:CpuHistIsTemp = $true }
        Push-Hist $script:CpuHist $s.CpuTemp
        Update-Graph $UI.CpuGraph $UI.CpuLine $UI.CpuFill $script:CpuHist 25 100
        $UI.CpuGraphLabel.Text = 'temperatura, últimos 2 minutos'
    } elseif ($null -ne $s.CpuLoad -and $s.CpuLoad -ge 0) {
        $UI.CpuTemp.Text = '{0:0}' -f $s.CpuLoad
        $UI.CpuUnit.Text = '%'
        $UI.CpuTempState.Text = 'uso (sem sensor)'
        $UI.CpuTempState.Foreground = Get-Brush '#8C95A8'
        Set-GaugeArc $UI.CpuArc $s.CpuLoad 0 100
        $UI.CpuArc.Stroke = Get-Brush '#7C6CFF'
        $UI.SideCpuTemp.Text = '--'
        if ($script:CpuHistIsTemp -ne $false) { $script:CpuHist.Clear(); $script:CpuHistIsTemp = $false }
        Push-Hist $script:CpuHist $s.CpuLoad
        Update-Graph $UI.CpuGraph $UI.CpuLine $UI.CpuFill $script:CpuHist 0 100
        $UI.CpuGraphLabel.Text = 'uso, últimos 2 minutos'
    }
    if ($null -ne $s.CpuLoad -and $s.CpuLoad -ge 0) { $UI.CpuLoad.Text = '{0:0}%' -f $s.CpuLoad; $UI.CpuLoadBar.Value = $s.CpuLoad }
    if ($null -ne $s.CpuPower) { $UI.CpuPower.Text = '{0:0} W' -f $s.CpuPower; $UI.CpuPowerBar.Value = $s.CpuPower } else { $UI.CpuPower.Text = '-- W'; $UI.CpuPowerBar.Value = 0 }

    # GPU
    if ($null -ne $s.GpuTemp) {
        $ti = Get-TempInfo $s.GpuTemp 'gpu'
        $UI.GpuTemp.Text = '{0:0}' -f $s.GpuTemp
        $UI.GpuTempState.Text = $ti.Text
        $UI.GpuTempState.Foreground = $ti.Brush
        Set-GaugeArc $UI.GpuArc $s.GpuTemp 20 100
        $UI.GpuArc.Stroke = $ti.Brush
        $UI.SideGpuTemp.Text = '{0:0}°' -f $s.GpuTemp
        $UI.SideGpuTemp.Foreground = $ti.Brush
        Push-Hist $script:GpuHist $s.GpuTemp
        Update-Graph $UI.GpuGraph $UI.GpuLine $UI.GpuFill $script:GpuHist 25 100
        if ($s.GpuName) { $UI.GpuName.Text = ($s.GpuName -replace '^NVIDIA\s+(GeForce\s+)?', '') }
        if ($null -ne $s.GpuLoad) { $UI.GpuLoad.Text = '{0:0}%' -f $s.GpuLoad; $UI.GpuLoadBar.Value = $s.GpuLoad }
        if ($null -ne $s.GpuPower) { $UI.GpuPower.Text = '{0:0} W' -f $s.GpuPower; $UI.GpuPowerBar.Value = $s.GpuPower } else { $UI.GpuPower.Text = '-- W'; $UI.GpuPowerBar.Value = 0 }
        if ($null -ne $s.VramUsed -and $s.VramTotal) {
            $UI.GpuVram.Text = '{0:N1} / {1:N0} GB' -f ($s.VramUsed / 1024), ($s.VramTotal / 1024)
            $UI.GpuVramBar.Value = 100.0 * $s.VramUsed / $s.VramTotal
        }
        $parts = @()
        if ($null -ne $s.GpuClock) { $parts += ('{0:0} MHz' -f $s.GpuClock) }
        if ($null -ne $s.GpuFan) { $parts += ('ventoinha {0:0}%' -f $s.GpuFan) }
        $UI.GpuExtra.Text = ($parts -join '   ·   ')
    } elseif ($Global:Sync.HasSmi -eq $false) {
        $UI.GpuTempState.Text = 'sem driver NVIDIA'
        $UI.GpuExtra.Text = 'nvidia-smi não encontrado: instale ou atualize o driver da NVIDIA.'
    }

    # RAM
    if ($s.RamTotal) {
        $used = $s.RamTotal - $s.RamAvail
        $pct = 100.0 * $used / $s.RamTotal
        $UI.RamText.Text = '{0:N1} / {1:N1} GB' -f ($used / 1GB), ($s.RamTotal / 1GB)
        $UI.RamBar.Value = $pct
        $UI.RamBar.Foreground = $(if ($pct -gt 88) { Get-Brush '#F87171' } elseif ($pct -gt 75) { Get-Brush '#FACC15' } else { Get-Brush '#7C6CFF' })
        $UI.RamSub.Text = '{0:N0}% em uso' -f $pct
    }

    # Disco
    if ($s.DiskTotal) {
        $usedPct = 100.0 * ($s.DiskTotal - $s.DiskFree) / $s.DiskTotal
        $UI.DiskLabel.Text = 'DISCO {0}' -f $env:SystemDrive
        $UI.DiskText.Text = '{0} livres' -f (Format-Bytes $s.DiskFree)
        $UI.DiskBar.Value = $usedPct
        $UI.DiskBar.Foreground = $(if ($usedPct -gt 85) { Get-Brush '#F87171' } elseif ($usedPct -gt 75) { Get-Brush '#FACC15' } else { Get-Brush '#7C6CFF' })
        $UI.DiskSub.Text = '{0:N0}% usado de {1}' -f $usedPct, (Format-Bytes $s.DiskTotal)
    }
}

$script:LastSensorStatus = ''
function Update-CpuSensorInfo($s) {
    $st = [string]$Global:Sync.SensorStatus
    $hasTemp = ($s -and $null -ne $s.CpuTemp)
    $key = '{0}|{1}' -f $st, $hasTemp
    if ($key -eq $script:LastSensorStatus) { return }
    $script:LastSensorStatus = $key
    $show = $true
    switch ($st) {
        'lhm' {
            if ($hasTemp) { $UI.CpuSensorInfo.Text = ('Sensor: {0}' -f $s.CpuTempName); $show = $false }
            else { $UI.CpuSensorInfo.Text = 'Sensor carregado, aguardando leitura... Se não aparecer, feche e abra o PC Hub.'; $show = $false }
        }
        'nopawnio' { $UI.CpuSensorInfo.Text = 'Falta o driver PawnIO para ler a temperatura.' }
        'nolib' { $UI.CpuSensorInfo.Text = 'Falta a biblioteca do sensor de temperatura.' }
        'none' { $UI.CpuSensorInfo.Text = 'A temperatura da CPU precisa do sensor (1 clique).' }
        'erro' { $UI.CpuSensorInfo.Text = ('Erro no sensor: {0}' -f $Global:Sync.SensorError) }
        default { $UI.CpuSensorInfo.Text = 'Iniciando sensores...'; $show = $false }
    }
    $UI.BtnCpuSensor.Visibility = $(if ($show) { 'Visible' } else { 'Collapsed' })
    Update-SensorCard
}

function Update-SensorCard {
    $pawn = Test-PawnIO
    $lib = Test-LhmLib
    if ($pawn -and $lib) { $UI.SensorStatus.Text = 'Instalado: driver PawnIO e LibreHardwareMonitor presentes.'; $UI.BtnSensorInstall.IsEnabled = $false; $UI.BtnSensorRemove.IsEnabled = $true }
    elseif ($pawn -or $lib) { $UI.SensorStatus.Text = ('Instalação incompleta: PawnIO {0}, biblioteca {1}.' -f $(if ($pawn) { 'ok' } else { 'faltando' }), $(if ($lib) { 'ok' } else { 'faltando' })); $UI.BtnSensorInstall.IsEnabled = $true; $UI.BtnSensorRemove.IsEnabled = $true }
    else { $UI.SensorStatus.Text = 'Não instalado.'; $UI.BtnSensorInstall.IsEnabled = $true; $UI.BtnSensorRemove.IsEnabled = $false }
}

function Install-SensorFromUI {
    $msg = "Para ler a temperatura do processador o PC Hub vai:`n`n" +
           "1. Instalar o driver PawnIO pelo winget (assinado, código aberto).`n" +
           "2. Baixar a biblioteca do LibreHardwareMonitor do GitHub oficial.`n`n" +
           "Observação: alguns anti-cheats muito rígidos implicam com drivers de hardware. Se algum jogo reclamar, use o botão Remover em Ferramentas.`n`nContinuar?"
    if (-not (Confirm-Action $msg 'Sensor de temperatura da CPU')) { return }
    $wasLoaded = [PCHub.Native]::IsAssemblyLoaded('LibreHardwareMonitorLib')
    Start-HubJob -Name 'Instalando sensor de CPU' -Exclusive -Context $wasLoaded -Script {
        $Sync.Progress = 'Instalando sensor de CPU'
        Install-CpuSensor
    } -OnDone {
        param($out, $errs, $wasLoaded)
        Update-SensorCard
        if ($errs.Count -gt 0) { Show-Info ("Não deu certo:`n`n" + ($errs -join "`n")); return }
        if ($wasLoaded) { Show-Info 'Sensor instalado. Feche e abra o PC Hub para começar a ler a temperatura.' }
        else { $script:LastSensorStatus = ''; Start-SensorLoop; Write-HubLog 'Sensor de CPU ativado.' }
    }
}

# ------------------------------------------------------------------ painel: informações e saúde
function Start-SystemInfo {
    Start-HubJob -Name '_info' -Script { Get-SystemInfo } -OnDone {
        param($out)
        $i = $out | Select-Object -Last 1
        if (-not $i) { return }
        if ($Demo) { $i = [pscustomobject]@{ Cpu = 'AMD Ryzen 7 5700X'; Gpu = 'GeForce RTX 5060'; RamGB = 16; Os = 'Windows 11 Pro 24H2'; Board = 'ASUSTeK TUF GAMING B550M-PLUS' } }
        $parts = @($i.Cpu, $i.Gpu, $(if ($i.RamGB) { '{0} GB RAM' -f $i.RamGB }), $i.Os) | Where-Object { $_ }
        $UI.TxtSysLine.Text = ($parts -join '   ·   ')
        $UI.CpuName.Text = $i.Cpu
        if (-not $UI.GpuName.Text) { $UI.GpuName.Text = $i.Gpu }
        $UI.SideCpu.Text = $i.Cpu
        $UI.SideGpu.Text = $i.Gpu
        $UI.SideOs.Text = $i.Board
    }
}

$StatusStyle = @{
    ok   = @{ Bg = '#264ADE80'; Fg = '#4ADE80'; Glyph = '&#xE73E;' }
    warn = @{ Bg = '#26FACC15'; Fg = '#FACC15'; Glyph = '&#xE7BA;' }
    info = @{ Bg = '#268C95A8'; Fg = '#AEB6C8'; Glyph = '&#xE946;' }
    bad  = @{ Bg = '#26F87171'; Fg = '#F87171'; Glyph = '&#xE711;' }
}

function Start-HealthCheck {
    Start-HubJob -Name '_health' -Script { Get-HubHealth } -OnDone {
        param($out)
        $UI.HealthList.Children.Clear()
        $items = @($out | Where-Object { $_ })
        $order = @{ bad = 0; warn = 1; info = 2; ok = 3 }
        foreach ($h in ($items | Sort-Object { $order[[string]$_.Status] })) {
            $st = $StatusStyle[[string]$h.Status]
            if (-not $st) { $st = $StatusStyle.info }
            $btnVis = $(if ($h.Action) { 'Visible' } else { 'Collapsed' })
            $x = @"
<Border $NS BorderBrush="#222733" BorderThickness="0,1,0,0" Padding="0,12,0,12">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="38"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <Border Width="26" Height="26" CornerRadius="13" Background="$($st.Bg)" VerticalAlignment="Top" HorizontalAlignment="Left">
      <TextBlock Text="$($st.Glyph)" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="12" Foreground="$($st.Fg)" HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </Border>
    <StackPanel Grid.Column="1">
      <TextBlock Text="$(Esc $h.Title)" FontWeight="SemiBold" Foreground="#E7EAF0" TextWrapping="Wrap"/>
      <TextBlock Text="$(Esc $h.Detail)" Foreground="#8C95A8" TextWrapping="Wrap" Margin="0,3,0,0"/>
    </StackPanel>
    <Button x:Name="Act" Grid.Column="2" Style="{DynamicResource BtnSmall}" Content="$(Esc $h.ActionLabel)" Margin="14,0,0,0" VerticalAlignment="Center" Visibility="$btnVis"/>
  </Grid>
</Border>
"@
            $row = New-Xaml $x
            $btn = $row.FindName('Act')
            $btn.Tag = [string]$h.Action
            $btn.Add_Click({ param($sender, $e) Invoke-HealthAction ([string]$sender.Tag) })
            [void]$UI.HealthList.Children.Add($row)
        }
        if ($items.Count -eq 0) {
            [void]$UI.HealthList.Children.Add((New-Xaml "<TextBlock $NS Text='Não consegui verificar agora.' Foreground='#6B7488' Margin='0,12,0,0'/>"))
        }
    }
}

function Invoke-HealthAction([string]$Action) {
    if (-not $Action) { return }
    $kind, $arg = $Action -split ':', 2
    switch ($kind) {
        'tweak' { Invoke-TweakToggle $arg $true }
        'url'   { try { Start-Process $arg } catch { Write-HubLog ('Não consegui abrir {0}' -f $arg) } }
        'nav'   { if ($arg -eq 'clean') { $UI.NavClean.IsChecked = $true } }
        'tool'  { Invoke-Tool $arg }
        'fn'    { if ($arg -eq 'trim') { Start-HubJob -Name 'Ligando TRIM' -Exclusive -Script { Enable-Trim } -OnDone { Start-HealthCheck } } }
    }
}

# ------------------------------------------------------------------ limpeza
$script:CleanRows = [ordered]@{}
$script:FreedTotal = [double]0

function Build-CleanList {
    $UI.CleanList.Children.Clear()
    $script:CleanRows = [ordered]@{}
    foreach ($c in $Global:HubCleanCategories) {
        $tag = $(if ($c.Recommended) { '<Border Background="#2A2550" CornerRadius="6" Padding="7,2" Margin="10,0,0,0" VerticalAlignment="Center"><TextBlock Text="Recomendado" FontSize="11" Foreground="#B9AFFF"/></Border>' } else { '' })
        $x = @"
<Border $NS Style="{DynamicResource Card}" Padding="18,14" Margin="0,0,0,10">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="120"/></Grid.ColumnDefinitions>
    <CheckBox x:Name="Chk" Style="{DynamicResource Check}">
      <StackPanel>
        <StackPanel Orientation="Horizontal">
          <TextBlock Text="$(Esc $c.Name)" FontSize="14" FontWeight="SemiBold" Foreground="#E7EAF0"/>
          $tag
        </StackPanel>
        <TextBlock Text="$(Esc $c.Desc)" TextWrapping="Wrap" Foreground="#8C95A8" Margin="0,4,0,0"/>
      </StackPanel>
    </CheckBox>
    <TextBlock x:Name="Size" Grid.Column="1" Text="—" HorizontalAlignment="Right" VerticalAlignment="Center" FontSize="16" FontWeight="SemiBold" Foreground="#E7EAF0"/>
  </Grid>
</Border>
"@
        $row = New-Xaml $x
        $chk = $row.FindName('Chk')
        $chk.IsChecked = [bool]$c.Recommended
        $chk.Add_Click({ Update-CleanTotal })
        $script:CleanRows[$c.Id] = @{ Chk = $chk; Size = $row.FindName('Size'); Bytes = [double]-1 }
        [void]$UI.CleanList.Children.Add($row)
    }
}

function Update-CleanTotal {
    $sum = [double]0; $unknown = $false
    foreach ($id in $script:CleanRows.Keys) {
        $r = $script:CleanRows[$id]
        if (-not $r.Chk.IsChecked) { continue }
        if ($r.Bytes -ge 0) { $sum += $r.Bytes } else { $unknown = $true }
    }
    $UI.CleanTotal.Text = (Format-Bytes $sum) + $(if ($unknown) { ' +' } else { '' })
}

$script:Analyzed = $false
function Start-CleanAnalyze {
    $script:Analyzed = $true
    foreach ($id in $script:CleanRows.Keys) { $script:CleanRows[$id].Size.Text = '...' }
    $UI.BtnAnalyze.IsEnabled = $false
    Start-HubJob -Name 'Analisando o que dá para limpar' -Script {
        foreach ($c in $Global:HubCleanCategories) {
            $Sync.Progress = ('Analisando: {0}' -f $c.Name)
            $m = Measure-HubCleanCategory $c
            [pscustomobject]@{ Id = $c.Id; Bytes = [double]$m.Bytes; Files = $m.Files }
        }
        $Sync.Progress = ''
    } -OnDone {
        param($out)
        foreach ($o in @($out)) {
            if (-not $o) { continue }
            $row = $script:CleanRows[[string]$o.Id]
            if ($row) {
                $row.Bytes = [double]$o.Bytes
                $row.Size.Text = $(if ($o.Bytes -lt 0) { 'varia' } else { Format-Bytes $o.Bytes })
            }
        }
        $UI.BtnAnalyze.IsEnabled = $true
        Update-CleanTotal
    }
}

function Start-Clean {
    $ids = @($script:CleanRows.Keys | Where-Object { $script:CleanRows[$_].Chk.IsChecked })
    if ($ids.Count -eq 0) { Show-Info 'Marque pelo menos um item para limpar.'; return }
    if ($ids -contains 'recycle' -and -not (Confirm-Action 'A Lixeira vai ser esvaziada de vez. Continuar?')) { return }
    if ($ids -contains 'winsxs' -and -not (Confirm-Action 'A limpeza profunda do Windows demora de 5 a 15 minutos. Pode continuar usando o PC enquanto isso. Continuar?')) { return }
    $UI.BtnClean.IsEnabled = $false
    Start-HubJob -Name 'Limpando' -Exclusive -ArgList @(, $ids) -Script {
        $ids = @($BgArgs[0]); $i = 0
        foreach ($id in $ids) {
            $i++
            $c = Get-HubCleanCategory $id
            $Sync.Progress = ('Limpando: {0} ({1}/{2})' -f $c.Name, $i, $ids.Count)
            $r = Invoke-HubCleanCategory $c
            if ($r.Error) { Write-HubLog ('{0}: {1}' -f $c.Name, $r.Error) }
            else {
                $skip = $(if ($r.Failed -gt 0) { ' ({0} em uso, pulados)' -f $r.Failed } else { '' })
                Write-HubLog ('{0}: {1} liberados{2}' -f $c.Name, (Format-Bytes $r.Bytes), $skip)
            }
            $r
        }
    } -OnDone {
        param($out)
        $sum = [double]0
        foreach ($o in @($out)) { if ($o) { $sum += [double]$o.Bytes } }
        Add-Freed $sum
        $UI.BtnClean.IsEnabled = $true
        Write-HubLog ('Limpeza concluída: {0} liberados.' -f (Format-Bytes $sum))
        Show-Info ('Limpeza concluída: {0} liberados.' -f (Format-Bytes $sum))
        Start-CleanAnalyze
    }
}

function Add-Freed([double]$Bytes) {
    $script:FreedTotal += $Bytes
    $UI.FreedText.Text = Format-Bytes $script:FreedTotal
    $UI.FreedSub.Text = ('Última limpeza às {0:HH:mm}.' -f (Get-Date))
}

# ------------------------------------------------------------------ otimizações
$script:TweakRows = @{}

function Build-TweakList {
    $UI.TweakList.Children.Clear()
    $script:TweakRows = @{}
    foreach ($g in $Global:HubTweakGroups) {
        [void]$UI.TweakList.Children.Add((New-Xaml "<TextBlock $NS Text='$(Esc $g)' FontSize='15' FontWeight='SemiBold' Foreground='#B9AFFF' Margin='2,10,0,10'/>"))
        foreach ($t in ($Global:HubTweaks | Where-Object { $_.Group -eq $g })) {
            $tags = ''
            if ($t.Recommended) { $tags += '<Border Background="#2A2550" CornerRadius="6" Padding="7,2" Margin="0,0,6,0" VerticalAlignment="Center"><TextBlock Text="Recomendado" FontSize="11" Foreground="#B9AFFF"/></Border>' }
            $rt = Get-RestartText $t.Restart
            if ($rt) { $tags += ('<Border Background="#2A2A22" CornerRadius="6" Padding="7,2" Margin="0,0,6,0" VerticalAlignment="Center"><TextBlock Text="{0}" FontSize="11" Foreground="#E5D58A"/></Border>' -f (Esc $rt)) }
            $x = @"
<Border $NS Style="{DynamicResource Card}" Padding="18,14" Margin="0,0,0,10">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <StackPanel>
      <WrapPanel>
        <TextBlock Text="$(Esc $t.Name)" FontSize="14" FontWeight="SemiBold" Foreground="#E7EAF0" Margin="0,0,10,0" VerticalAlignment="Center"/>
        $tags
      </WrapPanel>
      <TextBlock Text="$(Esc $t.Desc)" TextWrapping="Wrap" Foreground="#8C95A8" Margin="0,6,0,0"/>
    </StackPanel>
    <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="18,0,0,0">
      <TextBlock x:Name="State" Text="" Foreground="#8C95A8" FontSize="12" VerticalAlignment="Center" Margin="0,0,12,0" MinWidth="64" TextAlignment="Right"/>
      <CheckBox x:Name="Toggle" Style="{DynamicResource Switch}" VerticalAlignment="Center"/>
    </StackPanel>
  </Grid>
</Border>
"@
            $row = New-Xaml $x
            $tg = $row.FindName('Toggle')
            $tg.Tag = $t.Id
            $tg.Add_Click({ param($sender, $e) Invoke-TweakToggle ([string]$sender.Tag) ([bool]$sender.IsChecked) })
            $script:TweakRows[$t.Id] = @{ Toggle = $tg; State = $row.FindName('State') }
            [void]$UI.TweakList.Children.Add($row)
        }
    }
    Update-AllTweakRows
}

function Update-TweakRow([string]$Id) {
    $row = $script:TweakRows[$Id]
    $t = Get-HubTweak $Id
    if (-not $row -or -not $t) { return }
    $on = Test-HubTweak $t
    $row.Toggle.IsChecked = $on
    $row.Toggle.IsEnabled = $true
    $row.State.Text = $(if ($on) { 'Ativo' } else { '' })
    $row.State.Foreground = Get-Brush '#8C95A8'
}

function Update-AllTweakRows { foreach ($id in @($script:TweakRows.Keys)) { Update-TweakRow $id } }

function Invoke-TweakToggle([string]$Id, [bool]$Enable) {
    $t = Get-HubTweak $Id
    if (-not $t) { return }
    $row = $script:TweakRows[$Id]
    if ($row) { $row.Toggle.IsEnabled = $false; $row.State.Text = $(if ($Enable) { 'Aplicando' } else { 'Desfazendo' }) }
    Start-HubJob -Name ('Ajuste: {0}' -f $t.Name) -Exclusive -Context $Id -ArgList @($Id, $Enable, [bool]$Settings.RestorePoint) -Script {
        $t = Get-HubTweak $BgArgs[0]
        if ($BgArgs[1]) {
            if ($BgArgs[2]) { Confirm-SessionRestorePoint }
            $Sync.Progress = ('Aplicando: {0}' -f $t.Name)
            Enable-HubTweak $t
        } else {
            $Sync.Progress = ('Desfazendo: {0}' -f $t.Name)
            Disable-HubTweak $t
        }
    } -OnDone {
        param($out, $errs, $id)
        Update-TweakRow $id
        $t = Get-HubTweak $id
        $rt = Get-RestartText $t.Restart
        if ($rt -and $errs.Count -eq 0) { Write-HubLog ('Para valer: {0} ({1}).' -f $rt.ToLower(), $t.Name) }
        Start-HealthCheck
    }
}

function Start-ApplyRecommended {
    $todo = @($Global:HubTweaks | Where-Object { $_.Recommended -and -not (Test-HubTweak $_) })
    if ($todo.Count -eq 0) { Show-Info 'Todas as otimizações recomendadas já estão ativas.'; return }
    $list = ($todo | ForEach-Object { '  • ' + $_.Name }) -join "`n"
    if (-not (Confirm-Action ("Aplicar estas otimizações?`n`n$list`n`nTodas podem ser desfeitas no interruptor."))) { return }
    Start-TweakBatch @($todo | ForEach-Object { $_.Id })
}

function Start-TweakBatch([string[]]$Ids) {
    foreach ($id in $Ids) { $r = $script:TweakRows[$id]; if ($r) { $r.Toggle.IsEnabled = $false; $r.State.Text = 'Na fila' } }
    Start-HubJob -Name 'Aplicando otimizações' -Exclusive -ArgList @(@($Ids), [bool]$Settings.RestorePoint) -Script {
        $ids = @($BgArgs[0])
        if ($BgArgs[1]) { Confirm-SessionRestorePoint }
        $restart = @()
        foreach ($id in $ids) {
            $t = Get-HubTweak $id
            $Sync.Progress = ('Aplicando: {0}' -f $t.Name)
            try { Enable-HubTweak $t; if ($t.Restart) { $restart += (Get-RestartText $t.Restart) } }
            catch { Write-HubLog ('Falhou: {0}: {1}' -f $t.Name, $_.Exception.Message) }
        }
        [pscustomobject]@{ Count = $ids.Count; Restart = @($restart | Select-Object -Unique) }
    } -OnDone {
        param($out)
        Update-AllTweakRows
        Start-HealthCheck
        $r = $out | Select-Object -Last 1
        $extra = $(if ($r -and @($r.Restart).Count -gt 0) { "`n`nAlguns ajustes só valem depois de: " + (@($r.Restart) -join ', ').ToLower() + '.' } else { '' })
        Show-Info ('Otimizações aplicadas.' + $extra)
    }
}

# ------------------------------------------------------------------ otimização rápida (um clique)
function Start-QuickOptimize {
    $cats = @($Global:HubCleanCategories | Where-Object { $_.Recommended })
    $tws = @($Global:HubTweaks | Where-Object { $_.Recommended -and -not (Test-HubTweak $_) })
    $msg = "A Otimização rápida vai:`n`n"
    if ($Settings.RestorePoint -and $tws.Count -gt 0) { $msg += "• Criar um ponto de restauração`n" }
    $msg += "• Limpar: " + (($cats | ForEach-Object { $_.Name }) -join ', ') + "`n"
    if ($tws.Count -gt 0) { $msg += "• Aplicar $($tws.Count) otimização(ões):`n" + (($tws | ForEach-Object { '     - ' + $_.Name }) -join "`n") + "`n" }
    else { $msg += "• Otimizações recomendadas: já estão todas ativas`n" }
    $msg += "`nTudo pode ser desfeito na aba Otimizações. Continuar?"
    if (-not (Confirm-Action $msg 'Otimização rápida')) { return }
    $UI.BtnQuick.IsEnabled = $false
    Start-HubJob -Name 'Otimização rápida' -Exclusive -ArgList @(@($cats | ForEach-Object { $_.Id }), @($tws | ForEach-Object { $_.Id }), [bool]$Settings.RestorePoint) -Script {
        $catIds = @($BgArgs[0]); $twIds = @($BgArgs[1])
        if ($BgArgs[2] -and $twIds.Count -gt 0) { Confirm-SessionRestorePoint }
        $freed = [double]0; $i = 0
        foreach ($id in $catIds) {
            $i++
            $c = Get-HubCleanCategory $id
            $Sync.Progress = ('Limpando: {0} ({1}/{2})' -f $c.Name, $i, $catIds.Count)
            $r = Invoke-HubCleanCategory $c
            if ($r.Error) { Write-HubLog ('{0}: {1}' -f $c.Name, $r.Error) } else { Write-HubLog ('{0}: {1} liberados' -f $c.Name, (Format-Bytes $r.Bytes)); $freed += $r.Bytes }
        }
        $restart = @(); $ok = 0
        foreach ($id in $twIds) {
            $t = Get-HubTweak $id
            $Sync.Progress = ('Aplicando: {0}' -f $t.Name)
            try { Enable-HubTweak $t; $ok++; if ($t.Restart) { $restart += (Get-RestartText $t.Restart) } }
            catch { Write-HubLog ('Falhou: {0}: {1}' -f $t.Name, $_.Exception.Message) }
        }
        [pscustomobject]@{ Freed = $freed; Tweaks = $ok; Restart = @($restart | Select-Object -Unique) }
    } -OnDone {
        param($out)
        $UI.BtnQuick.IsEnabled = $true
        $r = $out | Select-Object -Last 1
        if (-not $r) { return }
        Add-Freed $r.Freed
        Update-AllTweakRows
        Start-HealthCheck
        if ($script:Analyzed) { Start-CleanAnalyze }
        $msg = 'Pronto! {0} liberados e {1} otimização(ões) aplicada(s).' -f (Format-Bytes $r.Freed), $r.Tweaks
        if (@($r.Restart).Count -gt 0) { $msg += "`n`nReinicie o PC para todos os ajustes valerem." }
        Write-HubLog ('Otimização rápida concluída: {0} liberados, {1} ajustes.' -f (Format-Bytes $r.Freed), $r.Tweaks)
        Show-Info $msg 'Otimização rápida'
    }
}

# ------------------------------------------------------------------ inicialização
function Build-StartupList {
    $UI.StartupList.Children.Clear()
    $items = @(Get-StartupItems)
    if ($items.Count -eq 0) {
        [void]$UI.StartupList.Children.Add((New-Xaml "<TextBlock $NS Text='Nenhum programa na inicialização.' Foreground='#6B7488'/>"))
        return
    }
    foreach ($it in $items) {
        $hint = $(if ($it.Hint) { '<TextBlock Text="' + (Esc $it.Hint) + '" Foreground="#E5D58A" FontSize="12" Margin="0,4,0,0"/>' } else { '' })
        $x = @"
<Border $NS Style="{DynamicResource Card}" Padding="18,12" Margin="0,0,0,8">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <StackPanel>
      <TextBlock Text="$(Esc $it.Name)" FontSize="14" FontWeight="SemiBold" Foreground="#E7EAF0"/>
      <TextBlock Text="$(Esc $it.Command)" Foreground="#6B7488" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
      <TextBlock Text="$(Esc $it.Location)" Foreground="#8C95A8" FontSize="11" Margin="0,3,0,0"/>
      $hint
    </StackPanel>
    <CheckBox x:Name="Toggle" Grid.Column="1" Style="{DynamicResource Switch}" VerticalAlignment="Center" Margin="18,0,0,0"/>
  </Grid>
</Border>
"@
        $row = New-Xaml $x
        $tg = $row.FindName('Toggle')
        $tg.IsChecked = [bool]$it.Enabled
        $tg.Tag = $it
        $tg.Add_Click({
            param($sender, $e)
            try { Set-StartupItemEnabled $sender.Tag ([bool]$sender.IsChecked) }
            catch { Write-HubLog ('Erro na inicialização: {0}' -f $_.Exception.Message); $sender.IsChecked = -not $sender.IsChecked }
        })
        [void]$UI.StartupList.Children.Add($row)
    }
}

# ------------------------------------------------------------------ ferramentas
$ToolDefs = @(
    @{ Id = 'restore';     Glyph = '&#xE81C;'; Title = 'Criar ponto de restauração'; Desc = 'Uma "foto" do sistema para voltar atrás se algo der errado.' },
    @{ Id = 'sfc';         Glyph = '&#xE9D9;'; Title = 'Verificar arquivos do Windows'; Desc = 'Roda o SFC /scannow numa janela própria (5 a 15 min).' },
    @{ Id = 'dism';        Glyph = '&#xE90F;'; Title = 'Reparar imagem do Windows'; Desc = 'DISM /RestoreHealth. Use se o SFC achar erros que não consegue corrigir.' },
    @{ Id = 'trim';        Glyph = '&#xE72C;'; Title = 'Otimizar SSD (TRIM agora)'; Desc = 'Manda o TRIM no disco do sistema. Rápido e seguro.' },
    @{ Id = 'dns';         Glyph = '&#xE774;'; Title = 'Limpar cache de DNS'; Desc = 'Ajuda quando um site não abre depois de trocar de rede.' },
    @{ Id = 'explorer';    Glyph = '&#xE8B7;'; Title = 'Reiniciar o Explorer'; Desc = 'Aplica ajustes da barra de tarefas e da busca sem reiniciar o PC.' },
    @{ Id = 'winget';      Glyph = '&#xE896;'; Title = 'Atualizar todos os programas'; Desc = 'winget upgrade --all numa janela própria.' },
    @{ Id = 'nvidia';      Glyph = '&#xE7F4;'; Title = 'Painel de Controle NVIDIA'; Desc = 'Configurações 3D, G-SYNC e resolução.' },
    @{ Id = 'graphics';    Glyph = '&#xE713;'; Title = 'Configurações de gráficos'; Desc = 'HAGS, VRR e qual GPU cada programa usa.' },
    @{ Id = 'display';     Glyph = '&#xE7F4;'; Title = 'Taxa de atualização do monitor'; Desc = 'Confira se o monitor está nos Hz máximos (144, 165...).' },
    @{ Id = 'reliability'; Glyph = '&#xE7BA;'; Title = 'Histórico de travamentos'; Desc = 'Monitor de Confiabilidade: crashes e erros dia a dia.' },
    @{ Id = 'rstrui';      Glyph = '&#xE7A7;'; Title = 'Restaurar o sistema'; Desc = 'Voltar para um ponto de restauração anterior.' },
    @{ Id = 'devmgmt';     Glyph = '&#xE713;'; Title = 'Gerenciador de dispositivos'; Desc = 'Drivers e hardware.' },
    @{ Id = 'datadir';     Glyph = '&#xE838;'; Title = 'Pasta de dados do PC Hub'; Desc = 'Log completo e backup dos valores originais dos ajustes.' }
)

function Build-ToolGrid {
    $UI.ToolGrid.Children.Clear()
    foreach ($t in $ToolDefs) {
        $x = @"
<Button $NS Style="{DynamicResource ToolBtn}" Margin="0,0,12,12">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="40"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <Border Width="32" Height="32" CornerRadius="9" Background="#222739" VerticalAlignment="Top" HorizontalAlignment="Left">
      <TextBlock Text="$($t.Glyph)" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="15" Foreground="#B9AFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </Border>
    <StackPanel Grid.Column="1">
      <TextBlock Text="$(Esc $t.Title)" FontWeight="SemiBold" Foreground="#E7EAF0" TextWrapping="Wrap"/>
      <TextBlock Text="$(Esc $t.Desc)" Foreground="#8C95A8" FontSize="12" TextWrapping="Wrap" Margin="0,3,0,0"/>
    </StackPanel>
  </Grid>
</Button>
"@
        $b = New-Xaml $x
        $b.Tag = $t.Id
        $b.Add_Click({ param($sender, $e) Invoke-Tool ([string]$sender.Tag) })
        [void]$UI.ToolGrid.Children.Add($b)
    }
}

function Invoke-Tool([string]$Id) {
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    try {
        switch ($Id) {
            'restore' {
                Start-HubJob -Name 'Criando ponto de restauração' -Exclusive -Script {
                    $Sync.Progress = 'Criando ponto de restauração'
                    if (New-HubRestorePoint 'PC Hub - ponto manual') { Write-HubLog 'Ponto de restauração criado.' }
                }
            }
            'sfc'      { Start-Process -FilePath $cmd -ArgumentList '/k title Verificando arquivos do Windows & sfc /scannow' }
            'dism'     { Start-Process -FilePath $cmd -ArgumentList '/k title Reparando imagem do Windows & DISM /Online /Cleanup-Image /RestoreHealth' }
            'winget'   { Start-Process -FilePath $cmd -ArgumentList '/k title Atualizando programas & winget upgrade --all --accept-source-agreements --accept-package-agreements' }
            'trim' {
                Start-HubJob -Name 'TRIM do SSD' -Exclusive -Script {
                    $d = $env:SystemDrive.Substring(0, 1)
                    try { Optimize-Volume -DriveLetter $d -ReTrim -ErrorAction Stop; Write-HubLog ('TRIM executado no disco {0}:' -f $d) }
                    catch { Write-HubLog ('TRIM falhou: {0}' -f $_.Exception.Message) }
                }
            }
            'dns'      { [void](Invoke-Exe 'ipconfig.exe' '/flushdns'); Write-HubLog 'Cache de DNS limpo.' }
            'explorer' {
                Start-HubJob -Name 'Reiniciando o Explorer' -Script {
                    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 4
                    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
                    Write-HubLog 'Explorer reiniciado.'
                }
            }
            'nvidia' {
                $cpl = Join-Path $env:ProgramFiles 'NVIDIA Corporation\Control Panel Client\nvcplui.exe'
                $app = Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVIDIA App\CEF\NVIDIA App.exe'
                if (Test-Path -LiteralPath $cpl) { Start-Process -FilePath $cpl }
                else {
                    try { Start-Process 'shell:AppsFolder\NVIDIACorp.NVIDIAControlPanel_56jk47atcj7ve!NVIDIACorp.NVIDIAControlPanel' -ErrorAction Stop }
                    catch { if (Test-Path -LiteralPath $app) { Start-Process -FilePath $app } else { Write-HubLog 'Painel da NVIDIA não encontrado.' } }
                }
            }
            'graphics'    { Start-Process 'ms-settings:display-advancedgraphics' }
            'display'     { Start-Process 'ms-settings:display-advanced' }
            'reliability' { Start-Process -FilePath 'perfmon.exe' -ArgumentList '/rel' }
            'rstrui'      { Start-Process -FilePath 'rstrui.exe' }
            'devmgmt'     { Start-Process -FilePath 'devmgmt.msc' }
            'datadir'     { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $HubDataDir) }
        }
    } catch {
        Write-HubLog ('Erro ao abrir {0}: {1}' -f $Id, $_.Exception.Message)
    }
}

# ------------------------------------------------------------------ atualização
$script:PendingUpdate = $null

function Update-VersionText {
    $st = Get-HubState
    $short = $(if ($st.sha) { $st.sha.Substring(0, 7) } else { 'local' })
    $UI.TxtVersion.Text = ('v{0} · {1}' -f $HubVersion, $short)
    $UI.TxtUpdVersion.Text = ('{0} ({1})' -f $HubVersion, $short)
    $date = ''
    if ($st.date) { try { $date = ' — ' + ([DateTime]::Parse($st.date).ToLocalTime().ToString('dd/MM/yyyy HH:mm')) } catch {} }
    $UI.TxtUpdMessage.Text = ([string]$st.message + $date)
}

function Start-UpdateCheck([bool]$Manual = $false) {
    $UI.TxtUpdStatus.Text = 'Procurando versão nova...'
    Start-HubJob -Name '_update' -Context $Manual -Script { try { Test-HubUpdate } catch { Write-HubLog ('Atualização: não consegui verificar ({0})' -f $_.Exception.Message) } } -OnDone {
        param($out, $errs, $manual)
        $u = $out | Select-Object -Last 1
        if (-not $u) {
            $UI.TxtUpdStatus.Text = 'Não consegui falar com o GitHub agora.'
            return
        }
        if ($u.Available) {
            $script:PendingUpdate = $u
            $UI.TxtUpdStatus.Text = ('Versão nova: {0}' -f $u.Message)
            $UI.BtnApplyUpdate.IsEnabled = $true
            $UI.TxtBanner.Text = ('Nova versão do PC Hub: {0}' -f $u.Message)
            $UI.UpdateBanner.Visibility = 'Visible'
        } else {
            $UI.TxtUpdStatus.Text = ('Você está na versão mais nova (verificado às {0:HH:mm}).' -f (Get-Date))
            $UI.BtnApplyUpdate.IsEnabled = $false
        }
    }
}

function Start-Changelog {
    Start-HubJob -Name '_changelog' -Script { try { Get-HubChangelog 12 } catch { } } -OnDone {
        param($out)
        $UI.ChangelogList.Children.Clear()
        $cur = (Get-HubState).sha
        $list = @($out | Where-Object { $_ })
        if ($list.Count -eq 0) { [void]$UI.ChangelogList.Children.Add((New-Xaml "<TextBlock $NS Text='Não consegui carregar o histórico.' Foreground='#6B7488' Margin='0,8,0,0'/>")); return }
        foreach ($c in $list) {
            $d = ''
            try { $d = [DateTime]::Parse($c.Date).ToLocalTime().ToString('dd/MM HH:mm') } catch {}
            $mark = $(if ($c.Sha -eq $cur) { '  (instalada)' } else { '' })
            $x = @"
<Border $NS BorderBrush="#222733" BorderThickness="0,1,0,0" Padding="0,9">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="90"/><ColumnDefinition Width="80"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <TextBlock Text="$(Esc $d)" Foreground="#8C95A8"/>
    <TextBlock Grid.Column="1" Text="$($c.Sha.Substring(0,7))" Foreground="#6B7488" FontFamily="Cascadia Mono, Consolas"/>
    <TextBlock Grid.Column="2" Text="$(Esc ($c.Message + $mark))" Foreground="#E7EAF0" TextWrapping="Wrap"/>
  </Grid>
</Border>
"@
            [void]$UI.ChangelogList.Children.Add((New-Xaml $x))
        }
    }
}

function Start-ApplyUpdate {
    $u = $script:PendingUpdate
    if (-not $u) { return }
    if (Test-ExclusiveRunning) { Show-Info 'Espere a tarefa atual terminar antes de atualizar.'; return }
    $UI.BtnApplyUpdate.IsEnabled = $false
    $UI.BtnBannerUpdate.IsEnabled = $false
    Start-HubJob -Name 'Atualizando o PC Hub' -Exclusive -ArgList @(, $u) -Script {
        $Sync.Progress = 'Baixando atualização'
        Install-HubUpdate $BgArgs[0]
        $true
    } -OnDone {
        param($out, $errs)
        if ($errs.Count -gt 0 -or -not ($out | Select-Object -Last 1)) {
            $UI.BtnApplyUpdate.IsEnabled = $true; $UI.BtnBannerUpdate.IsEnabled = $true
            Show-Info ("A atualização falhou:`n`n" + ($errs -join "`n"))
            return
        }
        $script:Restarting = $true
        Start-HubLauncher '--no-update'
        $Window.Close()
    }
}

# Abre o PC Hub de novo (ou a desinstalação) pelo PCHub.exe; sem ele, pelo PowerShell.
function Start-HubLauncher([string]$Flag) {
    $exe = Get-HubExePath
    if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe -ArgumentList $Flag; return }
    $psFlag = @{ '--no-update' = '-NoUpdate'; '--uninstall' = '-Uninstall' }[$Flag]
    Start-Process -FilePath $PsExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f (Join-Path $AppDir 'Launcher.ps1')), $psFlag)
}

function Update-InstallInfo {
    if (Test-HubStandardInstall) {
        $how = $(if (Test-Path -LiteralPath (Get-HubExePath)) { 'Abre pelo atalho próprio (menu Iniciar e Área de Trabalho, dá para fixar na barra de tarefas) e aparece em Configurações > Aplicativos, onde também dá para desinstalar.' } else { 'Preparando o atalho próprio...' })
        $UI.TxtInstallInfo.Text = ('Instalado em {0}. {1}' -f $HubRoot, $how)
        $UI.BtnUninstallHub.IsEnabled = $true
    } else {
        $UI.TxtInstallInfo.Text = ('Rodando de uma cópia em {0} (não instalada).' -f $HubRoot)
        $UI.BtnUninstallHub.IsEnabled = $false
    }
}

# ------------------------------------------------------------------ desinstalar programas
$script:UninstRows = New-Object System.Collections.ArrayList
$script:SizeCache = @{}
$script:LeftoverRows = New-Object System.Collections.ArrayList
$script:LeftoverCtx = $null

function Start-UninstList {
    $UI.UninstList.Children.Clear()
    [void]$UI.UninstList.Children.Add((New-Xaml "<TextBlock $NS Text='Carregando programas...' Foreground='#6B7488'/>"))
    Start-HubJob -Name '_programs' -Script { Get-InstalledPrograms } -OnDone {
        param($out)
        Build-UninstList @($out | Where-Object { $_ })
    }
}

function Build-UninstList($Programs) {
    $UI.UninstList.Children.Clear()
    $script:UninstRows.Clear()
    foreach ($p in $Programs) {
        $sub = @()
        if ($p.Publisher) { $sub += $p.Publisher }
        if ($p.Version) { $sub += ('versão ' + $p.Version) }
        if ($p.InstallDate -match '^(\d{4})(\d{2})(\d{2})$') { $sub += ('instalado em {0}/{1}/{2}' -f $Matches[3], $Matches[2], $Matches[1]) }
        if ($p.SteamAppId) {
            $badge = '<TextBlock Text="&#xE7FC;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="16" Foreground="#6EE7B7" HorizontalAlignment="Center" VerticalAlignment="Center"/>'
            $tag = '<Border Background="#1E3A2F" CornerRadius="6" Padding="7,2" Margin="10,0,0,0" VerticalAlignment="Center"><TextBlock Text="Steam" FontSize="11" Foreground="#6EE7B7"/></Border>'
        } else {
            $badge = '<TextBlock Text="' + (Esc ($p.Name.Substring(0, 1).ToUpper())) + '" FontSize="15" FontWeight="SemiBold" Foreground="#B9AFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>'
            $tag = ''
        }
        $size = ''
        if ($p.SizeBytes -gt 0) { $size = Format-Bytes $p.SizeBytes }
        elseif ($script:SizeCache.ContainsKey([string]$p.RegPath)) { $size = Format-Bytes $script:SizeCache[[string]$p.RegPath] }
        $x = @"
<Border $NS Style="{DynamicResource Card}" Padding="16,12" Margin="0,0,0,8">
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="50"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <Border Width="36" Height="36" CornerRadius="10" Background="#222739" HorizontalAlignment="Left">$badge</Border>
    <StackPanel Grid.Column="1" VerticalAlignment="Center">
      <StackPanel Orientation="Horizontal">
        <TextBlock Text="$(Esc $p.Name)" FontSize="14" FontWeight="SemiBold" Foreground="#E7EAF0" TextTrimming="CharacterEllipsis"/>
        $tag
      </StackPanel>
      <TextBlock Text="$(Esc ($sub -join '  ·  '))" Foreground="#8C95A8" FontSize="12" Margin="0,3,0,0" TextTrimming="CharacterEllipsis"/>
    </StackPanel>
    <TextBlock x:Name="Size" Grid.Column="2" Text="$(Esc $size)" Foreground="#AEB6C8" VerticalAlignment="Center" Margin="12,0,16,0"/>
    <Button x:Name="Btn" Grid.Column="3" Style="{DynamicResource BtnSmall}" Content="Desinstalar" VerticalAlignment="Center"/>
  </Grid>
</Border>
"@
        $row = New-Xaml $x
        $btn = $row.FindName('Btn')
        $btn.Tag = $p
        $btn.Add_Click({ param($sender, $e) Start-ProgramUninstall $sender.Tag })
        [void]$script:UninstRows.Add([pscustomobject]@{ Row = $row; Program = $p; Size = $row.FindName('Size'); Search = ($p.Name + ' ' + $p.Publisher).ToLowerInvariant() })
        [void]$UI.UninstList.Children.Add($row)
    }
    Update-UninstFilter

    # tamanho de quem não informa (jogos da Steam, por exemplo)
    $need = @($Programs | Where-Object { $_.SizeBytes -le 0 -and $_.InstallLocation -and -not $script:SizeCache.ContainsKey([string]$_.RegPath) } | ForEach-Object { [pscustomobject]@{ RegPath = $_.RegPath; Loc = $_.InstallLocation } })
    if ($need.Count -gt 0) {
        Start-HubJob -Name '_sizes' -ArgList @(, $need) -Script {
            $prot = Get-ProtectedPaths
            foreach ($n in @($BgArgs[0])) {
                if ((Test-Path -LiteralPath $n.Loc) -and (Test-SafeLeftoverPath $n.Loc $prot @())) {
                    [pscustomobject]@{ RegPath = $n.RegPath; Bytes = [double]([PCHub.Native]::Measure($n.Loc, '*', 0, $true).Bytes) }
                }
            }
        } -OnDone {
            param($out)
            $map = @{}
            foreach ($o in @($out)) { if ($o) { $map[[string]$o.RegPath] = [double]$o.Bytes; $script:SizeCache[[string]$o.RegPath] = [double]$o.Bytes } }
            foreach ($r in $script:UninstRows) {
                $k = [string]$r.Program.RegPath
                if ($map.ContainsKey($k) -and $map[$k] -gt 0) { $r.Size.Text = Format-Bytes $map[$k] }
            }
        }
    }
}

function Update-UninstFilter {
    $q = ([string]$UI.UninstSearch.Text).Trim().ToLowerInvariant()
    $UI.UninstSearchHint.Visibility = $(if ($UI.UninstSearch.Text) { 'Collapsed' } else { 'Visible' })
    $n = 0
    foreach ($r in $script:UninstRows) {
        $show = (-not $q) -or $r.Search.Contains($q)
        $r.Row.Visibility = $(if ($show) { 'Visible' } else { 'Collapsed' })
        if ($show) { $n++ }
    }
    $UI.UninstCount.Text = $(if ($q) { '{0} de {1}' -f $n, $script:UninstRows.Count } else { '{0} programas' -f $script:UninstRows.Count })
}

function Set-LeftoverButtons([bool]$On) {
    $UI.BtnLeftoverScan.IsEnabled = $On
    $UI.BtnLeftoverBack.IsEnabled = $On
    $UI.BtnLeftoverDelete.IsEnabled = $On -and (@($script:LeftoverRows | Where-Object { $_.Chk.IsChecked }).Count -gt 0)
}

function Show-LeftoverPanel($Program, [string]$Title) {
    $script:LeftoverCtx = @{ Program = $Program; Missing = $false }
    $script:LeftoverRows.Clear()
    $UI.LeftoverList.Children.Clear()
    $UI.LeftoverTitle.Text = $Title
    $UI.LeftoverStatus.Text = ''
    $UI.LeftoverPanel.Visibility = 'Visible'
}

function Start-ProgramUninstall($P) {
    if (Test-ExclusiveRunning) { Show-Info 'Espere a tarefa atual terminar.'; return }
    if (-not (Test-UninstallerPresent $P)) {
        if (-not (Confirm-Action ("O desinstalador de $($P.Name) não existe mais (a pasta foi apagada na mão?).`n`nQuer procurar e remover o que sobrou, incluindo a entrada na lista de programas?"))) { return }
        Show-LeftoverPanel $P ('Sobras de ' + $P.Name)
        $script:LeftoverCtx.Missing = $true
        Start-LeftoverScan
        return
    }
    $how = $(if ($P.SteamAppId) { 'O Steam vai pedir para você confirmar.' } else { 'O desinstalador do próprio programa vai abrir: siga os passos dele.' })
    if (-not (Confirm-Action ("Desinstalar $($P.Name)?`n`n$how Quando terminar, o PC Hub procura as sobras."))) { return }
    Show-LeftoverPanel $P ('Desinstalando ' + $P.Name)
    $UI.LeftoverStatus.Text = $(if ($P.SteamAppId) { 'Confirme na janela do Steam. O PC Hub espera o Steam terminar...' } else { 'Termine a desinstalação na janela que abriu. O PC Hub está esperando...' })
    Set-LeftoverButtons $false
    Start-HubJob -Name ('Desinstalando ' + $P.Name) -Exclusive -ArgList @(, $P) -Script {
        [pscustomobject]@{ Gone = (Invoke-ProgramUninstaller $BgArgs[0]) }
    } -OnDone {
        param($out, $errs)
        $UI.LeftoverTitle.Text = ('Sobras de ' + $script:LeftoverCtx.Program.Name)
        if ($errs.Count -gt 0) { Write-HubLog ('Desinstalador: ' + ($errs -join ' ')) }
        Start-LeftoverScan
    }
}

function Start-LeftoverScan {
    $ctx = $script:LeftoverCtx
    if (-not $ctx) { return }
    $p = $ctx.Program
    $script:LeftoverRows.Clear()
    $UI.LeftoverList.Children.Clear()
    $UI.LeftoverStatus.Text = 'Procurando sobras...'
    Set-LeftoverButtons $false
    Start-HubJob -Name 'Procurando sobras' -ArgList @([string]$p.Name, [string]$p.Publisher, [string]$p.InstallLocation, [string]$p.SteamAppId, [string]$p.RegPath, [bool]$ctx.Missing) -Script {
        $Sync.Progress = 'Procurando sobras'
        Find-ProgramLeftovers -Name $BgArgs[0] -Publisher $BgArgs[1] -InstallLocation $BgArgs[2] -SteamAppId $BgArgs[3] -RegPath $BgArgs[4] -UninstallerMissing:([bool]$BgArgs[5])
    } -OnDone {
        param($out, $errs)
        Show-Leftovers ($out | Select-Object -Last 1) $errs
    }
}

function Show-Leftovers($Res, $Errs) {
    $UI.LeftoverList.Children.Clear()
    $script:LeftoverRows.Clear()
    if (-not $Res) { $UI.LeftoverStatus.Text = ('Não consegui procurar: ' + ($Errs -join ' ')); Set-LeftoverButtons $true; return }
    $items = @($Res.Items | Where-Object { $_ })
    if ($items.Count -eq 0) {
        $UI.LeftoverStatus.Text = $(if (@($Res.Keys).Count -eq 0) { 'Esse nome é genérico demais (ou outro programa instalado usa o mesmo) para procurar com segurança.' } else { 'Nenhuma sobra encontrada. Está limpo!' })
        Set-LeftoverButtons $true
        return
    }
    $total = [double](($items | Where-Object { $_.Kind -ne 'reg' } | Measure-Object Size -Sum).Sum)
    $msg = '{0} item(ns), {1} no total. Revise e desmarque o que quiser manter.' -f $items.Count, (Format-Bytes $total)
    if ($Res.StillInstalled) { $msg = 'Atenção: o programa ainda aparece como instalado (a desinstalação pode ter sido cancelada), então nada veio marcado. ' + $msg }
    $UI.LeftoverStatus.Text = $msg
    foreach ($it in $items) {
        $icon = switch ($it.Kind) { 'reg' { '&#xE713;' } 'file' { '&#xE71B;' } default { '&#xE8B7;' } }
        $meta = @($it.Category)
        if ($it.Kind -ne 'reg') { $meta += (Format-Bytes $it.Size) }
        if ($it.Note) { $meta += $it.Note }
        $metaColor = $(if ($it.Note) { '#E5D58A' } else { '#8C95A8' })
        $x = @"
<Border $NS BorderBrush="#222733" BorderThickness="0,0,0,1" Padding="0,10">
  <CheckBox x:Name="Chk" Style="{DynamicResource Check}">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="26"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <TextBlock Text="$icon" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" Foreground="#8C95A8" Margin="0,2,0,0"/>
      <StackPanel Grid.Column="1">
        <TextBlock Text="$(Esc $it.Path)" Foreground="#E7EAF0" TextWrapping="Wrap"/>
        <TextBlock Text="$(Esc ($meta -join '  ·  '))" Foreground="$metaColor" FontSize="12" Margin="0,2,0,0" TextWrapping="Wrap"/>
      </StackPanel>
    </Grid>
  </CheckBox>
</Border>
"@
        $row = New-Xaml $x
        $chk = $row.FindName('Chk')
        $chk.IsChecked = [bool]$it.Checked
        $chk.Add_Click({ Set-LeftoverButtons $true })
        [void]$script:LeftoverRows.Add([pscustomobject]@{ Chk = $chk; Item = $it })
        [void]$UI.LeftoverList.Children.Add($row)
    }
    Set-LeftoverButtons $true
}

function Start-LeftoverDelete {
    $sel = @($script:LeftoverRows | Where-Object { $_.Chk.IsChecked } | ForEach-Object { $_.Item })
    if ($sel.Count -eq 0) { return }
    $nFiles = @($sel | Where-Object { $_.Kind -ne 'reg' }).Count
    $nReg = $sel.Count - $nFiles
    if (-not (Confirm-Action ("Remover {0} item(ns)?`n`n• {1} pasta(s)/arquivo(s) vão para a Lixeira`n• {2} chave(s) de registro, com backup em data\backups" -f $sel.Count, $nFiles, $nReg))) { return }
    Set-LeftoverButtons $false
    Start-HubJob -Name 'Removendo sobras' -Exclusive -ArgList @(, $sel) -Script {
        $Sync.Progress = 'Removendo sobras'
        Remove-ProgramLeftovers $BgArgs[0]
    } -OnDone {
        param($out)
        $r = $out | Select-Object -Last 1
        if ($r) {
            Add-Freed $r.Freed
            Write-HubLog ('Sobras: {0} removida(s), {1} com problema, {2} para a Lixeira.' -f $r.Ok, $r.Failed, (Format-Bytes $r.Freed))
        }
        Start-LeftoverScan
    }
}

function Start-LeftoverByName {
    $name = ([string]$UI.LeftoverNameBox.Text).Trim()
    if ($name.Length -lt 4) { Show-Info 'Digite o nome do programa ou jogo (pelo menos 4 letras).'; return }
    if (Test-ExclusiveRunning) { Show-Info 'Espere a tarefa atual terminar.'; return }
    Show-LeftoverPanel ([pscustomobject]@{ Name = $name; Publisher = ''; InstallLocation = ''; SteamAppId = ''; RegPath = '' }) ('Sobras de "{0}"' -f $name)
    Start-LeftoverScan
}

# ------------------------------------------------------------------ eventos
$script:PageLoaded = @{}
function Show-Page([int]$Index) {
    $UI.Pages.SelectedIndex = $Index
    if ($script:PageLoaded[$Index]) { return }
    $script:PageLoaded[$Index] = $true
    switch ($Index) {
        1 { if (-not $script:Analyzed) { Start-CleanAnalyze } }
        3 { Build-StartupList }
        4 { Start-UninstList }
        6 { Start-Changelog }
    }
}

$navs = @('NavDash', 'NavClean', 'NavTweaks', 'NavStartup', 'NavUninstall', 'NavTools', 'NavUpdate')
foreach ($nv in $navs) {
    $UI[$nv].Add_Checked({ param($sender, $e) Show-Page ([array]::IndexOf($navs, [string]$sender.Name)) })
}

$UI.BtnQuick.Add_Click({ Start-QuickOptimize })
$UI.BtnHealth.Add_Click({ $UI.HealthList.Children.Clear(); [void]$UI.HealthList.Children.Add((New-Xaml "<TextBlock $NS Text='Verificando...' Foreground='#6B7488' Margin='0,12,0,0'/>")); Start-HealthCheck })
$UI.BtnAnalyze.Add_Click({ Start-CleanAnalyze })
$UI.BtnClean.Add_Click({ Start-Clean })
$UI.BtnApplyRecommended.Add_Click({ Start-ApplyRecommended })
$UI.BtnStartupRefresh.Add_Click({ Build-StartupList })
$UI.BtnCpuSensor.Add_Click({ Install-SensorFromUI })
$UI.BtnSensorInstall.Add_Click({ Install-SensorFromUI })
$UI.BtnSensorRemove.Add_Click({
    if (-not (Confirm-Action 'Remover o driver PawnIO e a biblioteca do sensor? A temperatura da CPU deixa de aparecer.')) { return }
    $Global:Sync.SensorGen = [int]$Global:Sync.SensorGen + 1   # para o loop atual
    Start-HubJob -Name 'Removendo sensor de CPU' -Exclusive -Script { Start-Sleep -Seconds 2; Uninstall-CpuSensor } -OnDone {
        $script:LastSensorStatus = ''
        Update-SensorCard
        Start-SensorLoop
    }
})
$UI.BtnOpenLog.Add_Click({ if (Test-Path -LiteralPath $HubLogFile) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $HubLogFile) } })
$UI.BtnCheckUpdate.Add_Click({ Start-UpdateCheck $true; Start-Changelog })
$UI.BtnApplyUpdate.Add_Click({ Start-ApplyUpdate })
$UI.BtnBannerUpdate.Add_Click({ Start-ApplyUpdate })
$UI.BtnUninstRefresh.Add_Click({ Start-UninstList })
$UI.UninstSearch.Add_TextChanged({ Update-UninstFilter })
$UI.LeftoverNameBox.Add_TextChanged({ $UI.LeftoverNameHint.Visibility = $(if ($UI.LeftoverNameBox.Text) { 'Collapsed' } else { 'Visible' }) })
$UI.LeftoverNameBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { Start-LeftoverByName } })
$UI.BtnLeftoverByName.Add_Click({ Start-LeftoverByName })
$UI.BtnLeftoverScan.Add_Click({ Start-LeftoverScan })
$UI.BtnLeftoverDelete.Add_Click({ Start-LeftoverDelete })
$UI.BtnLeftoverBack.Add_Click({ $UI.LeftoverPanel.Visibility = 'Collapsed'; $script:LeftoverCtx = $null; Start-UninstList })
$UI.BtnUninstallHub.Add_Click({
    if (-not (Confirm-Action "Desinstalar o PC Hub?`n`nNa próxima tela você escolhe se quer desfazer as otimizações que ele aplicou.")) { return }
    $script:Restarting = $true
    Start-HubLauncher '--uninstall'
    $Window.Close()
})
$UI.BtnOpenRepo.Add_Click({ $c = Get-HubConfig; if ($c.owner) { Start-Process ('https://github.com/{0}/{1}' -f $c.owner, $c.repo) } })

$UI.ChkAutoUpdate.IsChecked = [bool]$Settings.AutoUpdate
$UI.ChkRestorePoint.IsChecked = [bool]$Settings.RestorePoint
$UI.ChkAutoUpdate.Add_Click({ $Settings.AutoUpdate = [bool]$UI.ChkAutoUpdate.IsChecked; Save-HubSettings $Settings })
$UI.ChkRestorePoint.Add_Click({ $Settings.RestorePoint = [bool]$UI.ChkRestorePoint.IsChecked; Save-HubSettings $Settings })

# timers
$jobTimer = New-Object Windows.Threading.DispatcherTimer
$jobTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:LastTickError = ''
function Write-TickError([string]$Where, $Err) {
    $msg = '{0}: {1}' -f $Where, $Err.Exception.Message
    if ($msg -ne $script:LastTickError) { $script:LastTickError = $msg; Write-HubLog ('Erro no ciclo de ' + $msg) }
}
$jobTimer.Add_Tick({ try { Invoke-JobPoll } catch { Write-TickError 'tarefas' $_ } })

$sensorTimer = New-Object Windows.Threading.DispatcherTimer
$sensorTimer.Interval = [TimeSpan]::FromMilliseconds(1000)
$sensorTimer.Add_Tick({ try { Update-SensorUI } catch { Write-TickError 'sensores' $_ } })

$updateTimer = New-Object Windows.Threading.DispatcherTimer
$updateTimer.Interval = [TimeSpan]::FromMinutes(20)
$updateTimer.Add_Tick({ if ($Settings.AutoUpdate -and -not $script:PendingUpdate) { Start-UpdateCheck } })

$Window.Dispatcher.Add_UnhandledException({
    param($sender, $e)
    Write-HubLog ('Erro inesperado: {0}' -f $e.Exception.Message)
    $e.Handled = $true
})

$Window.Add_SourceInitialized({
    try {
        $hwnd = (New-Object Windows.Interop.WindowInteropHelper($Window)).Handle
        [PCHub.Native]::StyleWindow($hwnd, 0x0014100E)   # cor da barra de título = fundo (#0E1014 em BGR)
    } catch {}
})

# ------------------------------------------------------------------ modo demonstração (só nos testes: prints com números de exemplo)
$Demo = [bool]($SelfTest -and $env:PCHUB_SCREENSHOTS)

function Save-Screenshot([string]$Name) {
    if (-not $Demo) { return }
    try {
        $root = $Window.Content
        $w = [int][math]::Ceiling($root.ActualWidth); $h = [int][math]::Ceiling($root.ActualHeight)
        $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($root)
        $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $dir = Join-Path $HubDataDir 'screens'
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $fs = [IO.File]::Create((Join-Path $dir ($Name + '.png')))
        try { $enc.Save($fs) } finally { $fs.Close() }
    } catch { Write-HubLog ('print falhou: ' + $_.Exception.Message) }
}

function Get-DemoSample([int]$T) {
    return @{
        Stamp = [DateTime]::Now.Ticks + $T
        CpuTemp = 66 + 5 * [math]::Sin($T / 5.0) + 1.5 * [math]::Sin($T * 1.7); CpuTempName = 'Core (Tctl/Tdie)'
        CpuLoad = 41 + 14 * [math]::Sin($T / 3.0); CpuPower = 58 + 6 * [math]::Sin($T / 4.0)
        GpuName = 'NVIDIA GeForce RTX 5060'; GpuTemp = 61 + 4 * [math]::Sin($T / 6.0) + [math]::Sin($T * 1.3)
        GpuLoad = 94 + 4 * [math]::Sin($T / 2.0); GpuPower = 131 + 8 * [math]::Sin($T / 3.0)
        VramUsed = 6120; VramTotal = 8151; GpuClock = 2745; GpuFan = 48
        RamTotal = 17179869184.0; RamAvail = 6900000000.0; DiskFree = 171e9; DiskTotal = 480e9
    }
}

function Start-DemoSensors {
    $Global:Sync.SensorStatus = 'lhm'
    $Global:Sync.HasSmi = $true
    for ($t = -79; $t -le 0; $t++) { $d = Get-DemoSample $t; Push-Hist $script:CpuHist $d.CpuTemp; Push-Hist $script:GpuHist $d.GpuTemp }
    $script:CpuHistIsTemp = $true
    $script:DemoT = 0
    $script:DemoTimer = New-Object Windows.Threading.DispatcherTimer
    $script:DemoTimer.Interval = [TimeSpan]::FromMilliseconds(1000)
    $script:DemoTimer.Add_Tick({ $script:DemoT++; $Global:Sync.Sensors = Get-DemoSample $script:DemoT })
    $script:DemoTimer.Start()
    $Global:Sync.Sensors = Get-DemoSample 0
}

$Window.Add_Loaded({
    Update-VersionText
    Build-CleanList
    Build-TweakList
    Build-ToolGrid
    Update-SensorCard
    if ($Demo) { Start-DemoSensors } else { Start-SensorLoop }
    Start-SystemInfo
    Start-HealthCheck
    if ($Settings.AutoUpdate -and -not $SelfTest) { Start-UpdateCheck }
    Update-InstallInfo
    if (-not $SelfTest -and (Test-HubStandardInstall) -and -not (Test-HubIntegration)) {
        Start-HubJob -Name 'Instalando como programa' -Script { Install-HubIntegration | Out-Null } -OnDone {
            param($out, $errs)
            Update-InstallInfo
            if ($errs.Count -eq 0) { Write-HubLog 'Pronto: o PC Hub agora abre pelo atalho próprio e aparece em Configurações > Aplicativos.' }
        }
    }
    $jobTimer.Start(); $sensorTimer.Start(); $updateTimer.Start()
    if ($SelfTest) {
        $script:SelfTestStep = 0
        $st = New-Object Windows.Threading.DispatcherTimer
        $st.Interval = [TimeSpan]::FromSeconds(2)
        $st.Add_Tick({
            param($sender, $e)
            $script:SelfTestStep++
            switch ($script:SelfTestStep) {
                3 { Save-Screenshot '1-painel'; $UI.NavClean.IsChecked = $true }
                6 { Save-Screenshot '2-limpeza'; $UI.NavTweaks.IsChecked = $true }
                7 { Save-Screenshot '3-otimizacoes'; $UI.NavStartup.IsChecked = $true }
                8 { Save-Screenshot '4-inicializacao'; $UI.NavUninstall.IsChecked = $true }
                10 { Save-Screenshot '5-desinstalar'; $UI.UninstSearch.Text = 'a'; $UI.LeftoverNameBox.Text = 'Programa Que Nao Existe' }
                11 { Start-LeftoverByName }
                13 { Save-Screenshot '6-sobras'; $UI.NavTools.IsChecked = $true }
                14 { Save-Screenshot '7-ferramentas'; $UI.NavUpdate.IsChecked = $true }
                16 { Save-Screenshot '8-atualizacao'; $UI.NavDash.IsChecked = $true }
                { $_ -ge 18 -and @($script:Jobs | Where-Object { $_.Name -ne '_sizes' }).Count -eq 0 } { $sender.Stop(); $Window.Close() }
                { $_ -ge 60 } { [void]$script:SelfTestErrors.Add('Tempo esgotado esperando tarefas'); $sender.Stop(); $Window.Close() }
            }
        })
        $st.Start()
    }
})

$Window.Add_Closing({
    param($sender, $e)
    if (-not $script:Restarting -and -not $SelfTest -and (Test-ExclusiveRunning)) {
        if (-not (Confirm-Action 'Uma tarefa ainda está rodando. Fechar mesmo assim?')) { $e.Cancel = $true; return }
    }
    $Global:Sync.Stop = $true
    $jobTimer.Stop(); $sensorTimer.Stop(); $updateTimer.Stop()
})

# ------------------------------------------------------------------ abrir
try {
    [void]$Window.ShowDialog()
} catch {
    Write-HubLog ('Erro fatal: {0}' -f $_.Exception.Message)
    if (-not $SelfTest) { [System.Windows.MessageBox]::Show("O PC Hub encontrou um erro:`n`n$($_.Exception.Message)`n`nDetalhes no log: $HubLogFile", 'PC Hub', 'OK', 'Error') | Out-Null }
    if ($SelfTest) { [void]$script:SelfTestErrors.Add($_.Exception.ToString()) }
}

$Global:Sync.Stop = $true
if ($SelfTest) {
    # o resultado vai para o console (quando há um) e para data\selftest.txt (quando roda dentro do PCHub.exe)
    $report = New-Object System.Collections.ArrayList
    $line = $null
    while ($Global:Sync.Log.TryDequeue([ref]$line)) { [void]$report.Add($line); if ($line -cmatch '\] Erro') { [void]$script:SelfTestErrors.Add($line) } }
    $ok = ($script:SelfTestErrors.Count -eq 0)
    if ($ok) { [void]$report.Add('SELFTEST OK') } else { [void]$report.Add('SELFTEST FALHOU:'); foreach ($e in $script:SelfTestErrors) { [void]$report.Add('  ' + $e) } }
    try { [IO.File]::WriteAllLines((Join-Path $HubDataDir 'selftest.txt'), [string[]]$report) } catch {}
    foreach ($r in $report) { try { [Console]::Out.WriteLine($r) } catch {} }
    [Environment]::Exit($(if ($ok) { 0 } else { 1 }))
}
[Environment]::Exit(0)
