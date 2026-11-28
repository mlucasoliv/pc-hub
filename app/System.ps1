# System.ps1 - informações do sistema, sensores, verificação de saúde e programas de inicialização.

# ------------------------------------------------------------------ NVIDIA (nvidia-smi vem com o driver)

function Find-NvidiaSmi {
    $candidates = @(
        (Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'),
        (Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe')
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    $cmd = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-NvidiaStats([string]$Smi) {
    $q = '--query-gpu=name,temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw,clocks.gr,fan.speed --format=csv,noheader,nounits'
    $r = Invoke-Exe $Smi $q 5000
    if ($r.ExitCode -ne 0 -or -not $r.Output) { return $null }
    $line = @($r.Output -split "`r?`n" | Where-Object { $_.Trim() })[0]
    if (-not $line) { return $null }
    $f = @($line -split ',' | ForEach-Object { $_.Trim() })
    return @{
        GpuName   = $f[0]
        GpuTemp   = ConvertTo-Num $f[1]
        GpuLoad   = ConvertTo-Num $f[2]
        VramUsed  = ConvertTo-Num $f[3]
        VramTotal = ConvertTo-Num $f[4]
        GpuPower  = ConvertTo-Num $f[5]
        GpuClock  = ConvertTo-Num $f[6]
        GpuFan    = ConvertTo-Num $f[7]
    }
}

# ------------------------------------------------------------------ sensor da CPU (LibreHardwareMonitor + driver PawnIO)

function Get-LhmDir { return (Join-Path $Global:HubLibDir 'lhm') }

function Test-LhmLib { return (Test-Path -LiteralPath (Join-Path (Get-LhmDir) 'LibreHardwareMonitorLib.dll')) }

function Test-PawnIO {
    foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO',
                   'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO') {
        if (Get-RegValue $k 'DisplayVersion') { return $true }
    }
    return $false
}

function Get-WingetPath {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $p = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    return $null
}

function Install-CpuSensor {
    if (-not (Test-PawnIO)) {
        Write-HubLog 'Instalando o driver PawnIO pelo winget...'
        $wg = Get-WingetPath
        if (-not $wg) { throw 'winget não encontrado. Atualize o "Instalador de Aplicativo" na Microsoft Store ou instale o PawnIO manualmente (pawnio.eu).' }
        $r = Invoke-Exe $wg 'install --id namazso.PawnIO -e --silent --accept-source-agreements --accept-package-agreements' 600000
        Write-HubLog ('winget terminou com código {0}' -f $r.ExitCode)
        if (-not (Test-PawnIO)) { throw 'O PawnIO não foi instalado. Tente manualmente em pawnio.eu e depois clique de novo.' }
        Write-HubLog 'PawnIO instalado.'
    }
    if (-not (Test-LhmLib)) {
        Write-HubLog 'Baixando o LibreHardwareMonitor do GitHub oficial...'
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/LibreHardwareMonitor/LibreHardwareMonitor/releases/latest' -Headers (Get-GitHubHeaders) -TimeoutSec 20
        $asset = $rel.assets | Where-Object { $_.name -eq 'LibreHardwareMonitor.zip' } | Select-Object -First 1
        if (-not $asset) { $asset = $rel.assets | Where-Object { $_.name -like '*.zip' -and $_.name -notmatch 'NET\.\d' } | Select-Object -First 1 }
        if (-not $asset) { throw 'Não achei o pacote do LibreHardwareMonitor na última versão.' }
        $tmp = Join-Path $env:TEMP ('pchub_lhm_' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $zip = Join-Path $tmp 'lhm.zip'
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip -UseBasicParsing -Headers @{ 'User-Agent' = 'PCHub' } -TimeoutSec 120
            $ext = Join-Path $tmp 'x'
            Expand-Archive -LiteralPath $zip -DestinationPath $ext -Force
            $dest = Get-LhmDir
            New-Item -ItemType Directory -Path $dest -Force | Out-Null
            Get-ChildItem -LiteralPath $ext -Filter '*.dll' -File | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $dest -Force }
            Get-ChildItem -LiteralPath $dest -File | Unblock-File -ErrorAction SilentlyContinue
            if (-not (Test-LhmLib)) { throw 'O pacote baixado não tem a LibreHardwareMonitorLib.dll.' }
            Write-HubLog ('LibreHardwareMonitor {0} instalado.' -f $rel.tag_name)
        } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Uninstall-CpuSensor {
    if (Test-PawnIO) {
        $wg = Get-WingetPath
        if ($wg) {
            Write-HubLog 'Removendo o PawnIO...'
            $r = Invoke-Exe $wg 'uninstall --id namazso.PawnIO -e --silent --accept-source-agreements' 600000
            Write-HubLog ('winget terminou com código {0}' -f $r.ExitCode)
        }
        if (Test-PawnIO) { Write-HubLog 'Não consegui remover o PawnIO sozinho: remova em Configurações > Aplicativos.' }
    }
    $dir = Get-LhmDir
    if (Test-Path -LiteralPath $dir) {
        try { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop }
        catch { New-Item -ItemType File -Path (Join-Path $Global:HubDataDir 'remove-lhm.flag') -Force | Out-Null }  # remove ao reabrir
    }
    Write-HubLog 'Sensor de CPU removido.'
}

# ------------------------------------------------------------------ informações do sistema

function Get-SystemInfo {
    $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
    $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $gpu = $gpus | Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX' } | Select-Object -First 1
    if (-not $gpu) { $gpu = $gpus | Select-Object -First 1 }
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $board = Get-CimInstance Win32_BaseBoard -ErrorAction SilentlyContinue
    $ram = (Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue | Measure-Object Capacity -Sum).Sum
    $display = Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'DisplayVersion' ''
    $cpuName = ''
    if ($cpu) { $cpuName = ($cpu.Name -replace '\s+\d+-Core Processor\s*$', '' -replace '\s{2,}', ' ').Trim() }
    $gpuName = ''
    if ($gpu) { $gpuName = ($gpu.Name -replace '^NVIDIA\s+', '').Trim() }
    $osName = ''
    if ($os) { $osName = (($os.Caption -replace '^Microsoft\s+', '') + ' ' + $display).Trim() }
    return [pscustomobject]@{
        Cpu      = $cpuName
        Cores    = $(if ($cpu) { '{0} núcleos / {1} threads' -f $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors } else { '' })
        Gpu      = $gpuName
        RamGB    = $(if ($ram) { [math]::Round($ram / 1GB) } else { 0 })
        Os       = $osName
        Build    = $(if ($os) { $os.BuildNumber } else { '' })
        Board    = $(if ($board) { ('{0} {1}' -f $board.Manufacturer, $board.Product).Trim() } else { '' })
        BootTime = $(if ($os) { $os.LastBootUpTime } else { $null })
    }
}

# ------------------------------------------------------------------ verificação de saúde

function Get-HubHealth {
    $items = New-Object System.Collections.ArrayList
    function Add-Health($Id, $Status, $Title, $Detail, $Action = $null, $Label = $null) {
        [void]$items.Add([pscustomobject]@{ Id = $Id; Status = $Status; Title = $Title; Detail = $Detail; Action = $Action; ActionLabel = $Label })
    }

    # Memória RAM: velocidade (D.O.C.P/XMP) e canais
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        if ($mods.Count -gt 0) {
            $total = ($mods | Measure-Object Capacity -Sum).Sum / 1GB
            $cfg = [int](($mods | Measure-Object ConfiguredClockSpeed -Minimum).Minimum)
            if ($cfg -gt 0 -and $cfg -lt 2000) { $cfg = $cfg * 2 }   # Windows antigo informa MHz em vez de MT/s
            $slots = ($mods | ForEach-Object { $_.DeviceLocator }) -join ', '
            if ($cfg -gt 0) { $det = '{0:N0} GB em {1} pente(s) a {2} MT/s ({3})' -f $total, $mods.Count, $cfg, $slots }
            else { $det = '{0:N0} GB em {1} pente(s) ({2})' -f $total, $mods.Count, $slots }
            if ($cfg -gt 0 -and $cfg -lt 3000) {
                Add-Health 'ram' 'warn' 'Memória abaixo da velocidade do kit' ("$det. Se o kit é de 3600, ligue o D.O.C.P na BIOS da ASUS: Ai Tweaker > Ai Overclock Tuner > D.O.C.P. É de graça e dá FPS de verdade em Ryzen.")
            } elseif ($mods.Count -eq 1) {
                Add-Health 'ram' 'warn' 'Memória em canal único' ("$det. Com um pente só a RAM roda em single channel; 2 pentes (ex.: 2x8 GB nos slots A2 e B2) rendem bem mais em jogos.")
            } else {
                Add-Health 'ram' 'ok' 'Memória RAM' $det
            }
        }
    } catch {}

    # Placa de vídeo: driver, PCIe, Resizable BAR
    $smi = Find-NvidiaSmi
    if ($smi) {
        $r = Invoke-Exe $smi '--query-gpu=name,driver_version,pcie.link.gen.max,pcie.link.width.current,memory.total --format=csv,noheader,nounits' 6000
        if ($r.ExitCode -eq 0 -and $r.Output) {
            $f = @((@($r.Output -split "`r?`n" | Where-Object { $_.Trim() })[0]) -split ',' | ForEach-Object { $_.Trim() })
            Add-Health 'gpu' 'info' ('{0} — driver {1}' -f $f[0], $f[1]) ('Conexão PCIe {0}.0 x{1}. Mantenha o driver atualizado pelo NVIDIA App.' -f $f[2], $f[3]) 'tool:nvidia' 'Abrir NVIDIA'
            $vram = ConvertTo-Num $f[4]
            $m = Invoke-Exe $smi '-q -d MEMORY' 6000
            $mm = [regex]::Match([string]$m.Output, '(?s)BAR1 Memory Usage\s+Total\s*:\s*(\d+)\s*MiB')
            if ($mm.Success) {
                $bar = [int]$mm.Groups[1].Value
                if ($bar -ge 1024) {
                    Add-Health 'rebar' 'ok' 'Resizable BAR ativo' ('A CPU enxerga {0} MiB da VRAM de uma vez.' -f $bar)
                } else {
                    Add-Health 'rebar' 'warn' 'Resizable BAR desligado' 'Na BIOS: Advanced > PCI Subsystem Settings > Above 4G Decoding = Enabled e Re-Size BAR Support = Auto. Precisa do Windows instalado em modo UEFI (CSM desligado). Ganho de FPS em vários jogos.'
                }
            }
        }
    } else {
        Add-Health 'gpu' 'warn' 'nvidia-smi não encontrado' 'Instale ou atualize o driver da NVIDIA para ver temperatura e dados da placa de vídeo.' 'url:https://www.nvidia.com/pt-br/software/nvidia-app/' 'Baixar driver'
    }

    # Agendamento de GPU acelerado por hardware
    if ((Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 0) -eq 2) {
        Add-Health 'hags' 'ok' 'Agendamento de GPU por hardware ligado' 'Necessário para o DLSS Frame Generation da RTX.'
    } else {
        Add-Health 'hags' 'warn' 'Agendamento de GPU por hardware desligado' 'O DLSS Frame Generation (e o Multi Frame Generation da série 50) precisa dele. Pede reiniciar.' 'tweak:hags' 'Ligar'
    }

    # Modo de jogo e gravação em segundo plano
    foreach ($tid in 'game_mode', 'game_dvr_off') {
        $t = Get-HubTweak $tid
        if ($t) {
            if (Test-HubTweak $t) { Add-Health $tid 'ok' $t.Name 'Ativo.' }
            else { Add-Health $tid 'warn' $t.Name $t.Short ('tweak:' + $tid) 'Aplicar' }
        }
    }

    # Plano de energia
    $pr = Invoke-Exe 'powercfg.exe' '/getactivescheme' 5000
    $pm = [regex]::Match([string]$pr.Output, '\(([^)]+)\)\s*$')
    $planName = $(if ($pm.Success) { $pm.Groups[1].Value } else { 'desconhecido' })
    $pt = Get-HubTweak 'power_plan'
    if ($pt -and (Test-HubTweak $pt)) { Add-Health 'power' 'ok' ('Plano de energia: {0}' -f $planName) 'Bom para jogos.' }
    else { Add-Health 'power' 'info' ('Plano de energia: {0}' -f $planName) 'O plano Alto desempenho deixa a CPU pronta para subir o clock na hora.' 'tweak:power_plan' 'Alto desempenho' }

    # Espaço em disco
    try {
        $d = New-Object IO.DriveInfo ($env:SystemDrive)
        $pct = 100.0 * $d.AvailableFreeSpace / $d.TotalSize
        $det = '{0} livres de {1} ({2:N0}%).' -f (Format-Bytes $d.AvailableFreeSpace), (Format-Bytes $d.TotalSize), $pct
        if ($pct -lt 15) { Add-Health 'disk' 'warn' 'Pouco espaço no disco do sistema' ($det + ' SSD muito cheio fica mais lento.') 'nav:clean' 'Limpar' }
        else { Add-Health 'disk' 'ok' ('Disco {0}' -f $env:SystemDrive) $det }
    } catch {}

    # Hibernação (hiberfil.sys ocupa ~40% da RAM)
    $hib = Join-Path $env:SystemDrive 'hiberfil.sys'
    if ([IO.File]::Exists($hib)) {
        $size = 0
        try { $size = (Get-Item -LiteralPath $hib -Force -ErrorAction Stop).Length } catch {}
        if ($size -gt 0) { Add-Health 'hiber' 'info' ('hiberfil.sys ocupa {0}' -f (Format-Bytes $size)) 'Desligar a hibernação libera esse espaço no SSD e desliga a Inicialização Rápida.' 'tweak:hibernate_off' 'Liberar' }
    }

    # TRIM do SSD
    $tr = Invoke-Exe 'fsutil.exe' 'behavior query DisableDeleteNotify' 5000
    $tm = [regex]::Match([string]$tr.Output, 'NTFS\s+DisableDeleteNotify\s*=\s*(\d)')
    if ($tm.Success) {
        if ($tm.Groups[1].Value -eq '0') { Add-Health 'trim' 'ok' 'TRIM do SSD ligado' 'O SSD recebe o aviso de blocos livres e mantém a velocidade.' }
        else { Add-Health 'trim' 'warn' 'TRIM do SSD desligado' 'Sem TRIM o SSD fica mais lento com o tempo.' 'fn:trim' 'Ligar' }
    }

    # Taxa de atualização do monitor
    try {
        $vc = Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.CurrentRefreshRate -ge 24 } | Select-Object -First 1
        if ($vc) {
            if ($vc.CurrentRefreshRate -le 60) { Add-Health 'hz' 'info' ('Monitor a {0} Hz' -f $vc.CurrentRefreshRate) 'Se o seu monitor é de 144/165 Hz, ele está rodando abaixo do que pode. Ajuste em Configurações > Tela > Tela avançada.' 'url:ms-settings:display-advanced' 'Ajustar' }
            else { Add-Health 'hz' 'ok' ('Monitor a {0} Hz' -f $vc.CurrentRefreshRate) ('{0} x {1}' -f $vc.CurrentHorizontalResolution, $vc.CurrentVerticalResolution) }
        }
    } catch {}

    # Integridade de memória (decisão do usuário: só informa)
    $hvci = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 0
    if ($hvci -eq 1) { Add-Health 'hvci' 'info' 'Integridade de memória ligada' 'Protege contra drivers maliciosos; em alguns jogos custa poucos % de FPS. Recomendo deixar ligada, mas a decisão é sua.' 'url:windowsdefender://coreisolation' 'Abrir' }
    else { Add-Health 'hvci' 'info' 'Integridade de memória desligada' 'Mais FPS em alguns jogos, menos proteção contra drivers maliciosos.' 'url:windowsdefender://coreisolation' 'Abrir' }

    # Tempo ligado (com Inicialização Rápida, "desligar" não zera o sistema)
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $up = (Get-Date) - $os.LastBootUpTime
        if ($up.TotalDays -ge 7) { Add-Health 'uptime' 'warn' ('Windows sem reiniciar há {0:N0} dias' -f $up.TotalDays) 'Com a Inicialização Rápida, desligar não zera o sistema. Use "Reiniciar" de vez em quando.' }
        else { Add-Health 'uptime' 'ok' ('Ligado há {0}' -f $(if ($up.TotalDays -ge 1) { '{0:N0} dia(s)' -f $up.TotalDays } else { '{0:N0} hora(s)' -f $up.TotalHours })) ('{0} build {1}' -f ($os.Caption -replace '^Microsoft\s+', ''), $os.BuildNumber) }
    } catch {}

    return $items
}

function Enable-Trim {
    $r = Invoke-Exe 'fsutil.exe' 'behavior set DisableDeleteNotify 0' 10000
    Write-HubLog ('TRIM ligado (código {0}).' -f $r.ExitCode)
}

# ------------------------------------------------------------------ programas que iniciam com o Windows

$Global:HubStartupSources = @(
    @{ Run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Label = 'Seu usuário' },
    @{ Run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Label = 'Todos os usuários' },
    @{ Run = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32'; Label = 'Todos os usuários (32 bits)' }
)

$Global:HubStartupKeep = @{
    'SecurityHealth' = 'Segurança do Windows: recomendo manter'
    'RtkAudUService' = 'Áudio Realtek: recomendo manter'
    'RTHDVCPL'       = 'Áudio Realtek: recomendo manter'
    'WindowsDefender'= 'Segurança do Windows: recomendo manter'
}

function Get-StartupApprovedEnabled([string]$ApprovedKey, [string]$Name) {
    $v = Get-RegValue $ApprovedKey $Name
    if ($v -is [byte[]] -and $v.Length -gt 0) { return (($v[0] -band 1) -eq 0) }   # 02/06 = ligado, 03 = desligado
    return $true
}

function Get-StartupItems {
    $list = New-Object System.Collections.ArrayList
    foreach ($src in $Global:HubStartupSources) {
        if (-not (Test-Path -LiteralPath $src.Run)) { continue }
        $key = Get-Item -LiteralPath $src.Run
        foreach ($name in $key.GetValueNames()) {
            if (-not $name) { continue }
            [void]$list.Add([pscustomobject]@{
                Name     = $name
                Command  = [string]$key.GetValue($name)
                Location = $src.Label
                Approved = $src.Approved
                Value    = $name
                Enabled  = (Get-StartupApprovedEnabled $src.Approved $name)
                Hint     = $Global:HubStartupKeep[$name]
            })
        }
    }
    $folders = @(
        @{ Path = [Environment]::GetFolderPath('Startup'); Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Label = 'Pasta Inicializar (seu usuário)' },
        @{ Path = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'; Label = 'Pasta Inicializar (todos)' }
    )
    foreach ($f in $folders) {
        if (-not $f.Path -or -not (Test-Path -LiteralPath $f.Path)) { continue }
        Get-ChildItem -LiteralPath $f.Path -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
            [void]$list.Add([pscustomobject]@{
                Name     = $_.BaseName
                Command  = $_.FullName
                Location = $f.Label
                Approved = $f.Approved
                Value    = $_.Name
                Enabled  = (Get-StartupApprovedEnabled $f.Approved $_.Name)
                Hint     = $null
            })
        }
    }
    return ($list | Sort-Object Name)
}

function Set-StartupItemEnabled($Item, [bool]$Enabled) {
    if ($Enabled) { [byte[]]$bytes = 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    else { [byte[]]$bytes = @([byte]3, [byte]0, [byte]0, [byte]0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTime()) }
    Set-RegValue $Item.Approved $Item.Value $bytes 'Binary'
    Write-HubLog ('Inicialização: {0} {1}' -f $Item.Name, $(if ($Enabled) { 'ligado' } else { 'desligado' }))
}
