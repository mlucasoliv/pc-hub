# Cleanup.ps1 - categorias de limpeza.
# Cada categoria aponta pastas; a limpeza apaga só o CONTEÚDO, nunca segue atalhos/junções e pula arquivos em uso.
# Fora de propósito: Prefetch (apagar deixa os programas abrindo mais devagar), logs de eventos e a pasta Downloads.

function New-CleanTarget([string]$Path, [string]$Pattern = '*', [double]$Age = 0, [bool]$Recurse = $true) {
    if (-not $Path) { return }
    [pscustomobject]@{ Path = $Path; Pattern = $Pattern; Age = $Age; Recurse = $Recurse }
}

function Get-BrowserCacheTargets {
    $chromium = @(
        (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data'),
        (Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\User Data'),
        (Join-Path $env:LOCALAPPDATA 'Vivaldi\User Data')
    )
    foreach ($base in $chromium) {
        if (-not (Test-Path -LiteralPath $base)) { continue }
        foreach ($sub in 'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache') { New-CleanTarget (Join-Path $base $sub) }
        $profiles = Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' -or $_.Name -eq 'Guest Profile' }
        foreach ($p in $profiles) {
            foreach ($sub in 'Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache') {
                New-CleanTarget (Join-Path $p.FullName $sub)
            }
        }
    }
    foreach ($opera in 'Opera Software\Opera Stable', 'Opera Software\Opera GX Stable') {
        New-CleanTarget (Join-Path $env:LOCALAPPDATA (Join-Path $opera 'Cache'))
    }
    $ff = Join-Path $env:LOCALAPPDATA 'Mozilla\Firefox\Profiles'
    if (Test-Path -LiteralPath $ff) {
        foreach ($p in Get-ChildItem -LiteralPath $ff -Directory -ErrorAction SilentlyContinue) {
            New-CleanTarget (Join-Path $p.FullName 'cache2')
            New-CleanTarget (Join-Path $p.FullName 'startupCache')
        }
    }
}

function Get-AppCacheTargets {
    foreach ($sub in 'Cache', 'Code Cache', 'GPUCache') { New-CleanTarget (Join-Path $env:APPDATA (Join-Path 'discord' $sub)) }
    New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Steam\htmlcache')
    New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Spotify\Data')
    New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Packages\SpotifyAB.SpotifyMusic_zpdnekdrzrea0\LocalCache\Spotify\Data')
    $epic = Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher\Saved'
    if (Test-Path -LiteralPath $epic) {
        Get-ChildItem -LiteralPath $epic -Directory -Filter 'webcache*' -ErrorAction SilentlyContinue | ForEach-Object { New-CleanTarget $_.FullName }
    }
}

$Global:HubCleanCategories = @(
    [pscustomobject]@{
        Id = 'temp_user'; Recommended = $true
        Name = 'Temporários do usuário'
        Desc = 'Pasta %TEMP%. Só apaga o que tem mais de 24 horas e não está em uso.'
        Targets = { New-CleanTarget $env:TEMP '*' 24 }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'temp_win'; Recommended = $true
        Name = 'Temporários do Windows'
        Desc = 'C:\Windows\Temp. Também só o que tem mais de 24 horas.'
        Targets = { New-CleanTarget (Join-Path $env:SystemRoot 'Temp') '*' 24 }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'wu_cache'; Recommended = $true
        Name = 'Downloads do Windows Update'
        Desc = 'Instaladores de atualizações que já foram aplicadas. Pula sozinho se o Windows estiver instalando algo agora.'
        Targets = { New-CleanTarget (Join-Path $env:SystemRoot 'SoftwareDistribution\Download') }
        Before = {
            if (Get-Process -Name 'TiWorker' -ErrorAction SilentlyContinue) { throw 'o Windows Update está instalando algo agora; tente mais tarde.' }
            foreach ($s in 'wuauserv', 'bits') { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }
        }
        After = { foreach ($s in 'bits', 'wuauserv') { Start-Service -Name $s -ErrorAction SilentlyContinue } }
        Special = $null
    },
    [pscustomobject]@{
        Id = 'delivery_opt'; Recommended = $true
        Name = 'Otimização de Entrega'
        Desc = 'Cache que o Windows usa para compartilhar atualizações com outros PCs.'
        Targets = {
            New-CleanTarget (Join-Path $env:SystemRoot 'SoftwareDistribution\DeliveryOptimization')
            New-CleanTarget (Join-Path $env:SystemRoot 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache')
        }
        Before = $null; After = $null
        Special = {
            $done = $false
            if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
                try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop; $done = $true } catch {}
            }
            if (-not $done) {
                Stop-Service -Name 'dosvc' -Force -ErrorAction SilentlyContinue
                foreach ($t in (Get-CleanTargets (Get-HubCleanCategory 'delivery_opt'))) { [void][PCHub.Native]::Clean($t.Path, $t.Pattern, $t.Age, $t.Recurse) }
            }
        }
    },
    [pscustomobject]@{
        Id = 'browsers'; Recommended = $true
        Name = 'Cache dos navegadores'
        Desc = 'Chrome, Edge, Brave, Opera/GX, Vivaldi e Firefox. Só cache: senhas, histórico e logins ficam. Feche o navegador para limpar tudo.'
        Targets = { Get-BrowserCacheTargets }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'apps'; Recommended = $true
        Name = 'Cache de apps (Discord, Steam, Spotify, Epic)'
        Desc = 'Cache web e de imagens desses programas. Músicas baixadas para ouvir offline no Spotify não são apagadas.'
        Targets = { Get-AppCacheTargets }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'installers'; Recommended = $true
        Name = 'Instaladores de driver antigos (NVIDIA/AMD)'
        Desc = 'Pacotes de driver já instalados que ficam guardados (C:\AMD, downloads do NVIDIA App). Costuma liberar bastante.'
        Targets = {
            New-CleanTarget (Join-Path $env:ProgramData 'NVIDIA Corporation\Downloader') '*' 24
            New-CleanTarget (Join-Path $env:SystemDrive 'NVIDIA')
            New-CleanTarget (Join-Path $env:SystemDrive 'AMD')
        }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'dumps'; Recommended = $true
        Name = 'Relatórios de erro e despejos de memória'
        Desc = 'Relatórios de travamento e dumps. Se o PC está dando tela azul e você quer investigar, desmarque.'
        Targets = {
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'CrashDumps')
            New-CleanTarget (Join-Path $env:SystemRoot 'Minidump')
            New-CleanTarget (Join-Path $env:SystemRoot 'MEMORY.DMP')
            New-CleanTarget (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive')
            New-CleanTarget (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue')
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportArchive')
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportQueue')
        }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'shader'; Recommended = $false
        Name = 'Cache de shaders (NVIDIA / DirectX)'
        Desc = 'Use depois de atualizar o driver de vídeo ou se aparecerem travadinhas estranhas. Os jogos recriam o cache e podem engasgar um pouco na primeira partida.'
        Targets = {
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache')
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache')
            New-CleanTarget (Join-Path $env:USERPROFILE 'AppData\LocalLow\NVIDIA\PerDriverVersion\DXCache')
            New-CleanTarget (Join-Path $env:USERPROFILE 'AppData\LocalLow\NVIDIA\PerDriverVersion\GLCache')
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'D3DSCache')
        }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'thumbs'; Recommended = $false
        Name = 'Miniaturas do Explorer'
        Desc = 'O Windows recria as miniaturas de fotos e vídeos quando você abre as pastas.'
        Targets = {
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer') 'thumbcache_*.db' 0 $false
            New-CleanTarget (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer') 'iconcache_*.db' 0 $false
        }
        Before = $null; After = $null; Special = $null
    },
    [pscustomobject]@{
        Id = 'recycle'; Recommended = $false
        Name = 'Lixeira'
        Desc = 'Esvazia a Lixeira de vez. Não tem como recuperar depois.'
        Targets = { New-CleanTarget ($env:SystemDrive + '\$Recycle.Bin') }
        Before = $null; After = $null
        Special = { [void][PCHub.Native]::EmptyRecycleBin() }
    },
    [pscustomobject]@{
        Id = 'winsxs'; Recommended = $false
        Name = 'Limpeza profunda do Windows (WinSxS)'
        Desc = 'Remove versões antigas de componentes deixadas pelo Windows Update (DISM). Demora de 5 a 15 minutos.'
        Targets = $null
        Before = $null; After = $null
        Special = {
            $r = Invoke-Exe (Join-Path $env:SystemRoot 'System32\dism.exe') '/Online /Cleanup-Image /StartComponentCleanup' 3600000
            Write-HubLog ('DISM terminou com código {0}' -f $r.ExitCode)
        }
    }
)

function Get-HubCleanCategory([string]$Id) { return ($Global:HubCleanCategories | Where-Object { $_.Id -eq $Id } | Select-Object -First 1) }

function Get-CleanTargets($Category) {
    if (-not $Category.Targets) { return @() }
    return @(& $Category.Targets | Where-Object { $_ })
}

function Measure-HubCleanCategory($Category) {
    $targets = Get-CleanTargets $Category
    if ($targets.Count -eq 0) { return [pscustomobject]@{ Bytes = -1; Files = 0 } }
    $bytes = [long]0; $files = 0
    foreach ($t in $targets) {
        $r = [PCHub.Native]::Measure($t.Path, $t.Pattern, $t.Age, $t.Recurse)
        $bytes += $r.Bytes; $files += $r.Files
    }
    return [pscustomobject]@{ Bytes = $bytes; Files = $files }
}

function Invoke-HubCleanCategory($Category) {
    $res = [pscustomobject]@{ Id = $Category.Id; Name = $Category.Name; Bytes = [long]0; Files = 0; Failed = 0; Error = $null }
    try {
        if ($Category.Before) { & $Category.Before }
        try {
            if ($Category.Special) {
                $before = Measure-HubCleanCategory $Category
                $free0 = (New-Object IO.DriveInfo ($env:SystemDrive)).AvailableFreeSpace
                & $Category.Special | Out-Null
                if ($before.Bytes -ge 0) {
                    $after = Measure-HubCleanCategory $Category
                    $res.Bytes = [math]::Max(0, $before.Bytes - $after.Bytes)
                } else {
                    $free1 = (New-Object IO.DriveInfo ($env:SystemDrive)).AvailableFreeSpace
                    $res.Bytes = [math]::Max(0, $free1 - $free0)
                }
            } else {
                foreach ($t in (Get-CleanTargets $Category)) {
                    $r = [PCHub.Native]::Clean($t.Path, $t.Pattern, $t.Age, $t.Recurse)
                    $res.Bytes += $r.Bytes; $res.Files += $r.Files; $res.Failed += $r.Failed
                }
            }
        } finally {
            if ($Category.After) { & $Category.After }
        }
    } catch {
        $res.Error = $_.Exception.Message
    }
    return $res
}
