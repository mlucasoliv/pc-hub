# Uninstaller.ps1 - desinstalação completa: roda o desinstalador do programa e depois procura as sobras.
#
# Regras de segurança das sobras:
#  * só conta como sobra a pasta/chave cujo nome é IGUAL ao nome do programa (ignorando espaços,
#    maiúsculas e acentos), direto na raiz conhecida ou dentro da pasta da editora (ex.: LocalLow\Editora\Jogo)
#  * nomes genéricos (Steam, Games, Microsoft, Update...) e nomes que outro programa instalado também usa ficam de fora
#  * nunca entra: raiz de disco, Windows, Arquivos de Programas, AppData, Documentos, bibliotecas da Steam,
#    nem pasta que é (ou contém) a instalação de outro programa
#  * pastas e arquivos vão para a Lixeira; chaves de registro são exportadas em data\backups antes de apagar
#  * se o programa ainda aparece como instalado (desinstalação cancelada), nada vem marcado

$Global:HubGenericKeys = @(
    'microsoft', 'windows', 'common', 'commonfiles', 'program', 'programs', 'programfiles', 'programdata', 'data', 'files',
    'game', 'games', 'steam', 'steamapps', 'steamlibrary', 'epicgames', 'epicgameslauncher', 'nvidia', 'nvidiacorporation',
    'amd', 'intel', 'google', 'update', 'updater', 'updates', 'launcher', 'tools', 'tool', 'software', 'temp', 'tmp', 'cache',
    'packages', 'system', 'system32', 'users', 'public', 'documents', 'mygames', 'savedgames', 'appdata', 'local', 'locallow',
    'roaming', 'driver', 'drivers', 'setup', 'installer', 'install', 'uninstall', 'app', 'apps', 'client', 'runtime',
    'redistributable', 'redist', 'directx', 'vcredist', 'dotnet', 'java', 'oracle', 'adobe', 'valve', 'origin', 'ubisoft',
    'eaapp', 'electronicarts', 'riotgames', 'battlenet', 'blizzard', 'rockstargames', 'logs', 'log', 'config', 'settings',
    'plugins', 'bin', 'lib', 'downloads', 'desktop', 'pictures', 'music', 'videos', 'onedrive', 'crashdumps', 'packagecache'
)

$Global:HubProtectedRegNames = @('microsoft', 'classes', 'policies', 'wow6432node', 'clients', 'registeredapplications', 'odbc', 'windows', 'intel', 'nvidiacorporation', 'amd', 'valve', 'google', 'mozilla', 'appdatalow')

function ConvertTo-NameKey([string]$Text) {
    if (-not $Text) { return '' }
    $t = $Text.ToLowerInvariant() -replace '[®™©]', ''
    $d = $t.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $d.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($ch) }
    }
    return ($sb.ToString() -replace '[^a-z0-9]', '')
}

function Get-NameKeys([string]$Name, [string]$InstallLocation) {
    $keys = New-Object System.Collections.Generic.List[string]
    $variants = @($Name)
    $v2 = $Name -replace '\s*\((x64|x86|64[- ]?bits?|32[- ]?bits?|remove only|somente remover)\)', ''
    $v2 = $v2 -replace '\s+v?\d+(\.\d+)+.*$', ''      # "WinRAR 7.01 (64-bit)" -> "WinRAR"
    $variants += $v2
    if ($InstallLocation) { $variants += (Split-Path -Leaf $InstallLocation.TrimEnd('\')) }
    foreach ($v in $variants) {
        $k = ConvertTo-NameKey $v
        if ($k.Length -ge 4 -and $Global:HubGenericKeys -notcontains $k -and -not $keys.Contains($k)) { $keys.Add($k) }
    }
    return $keys.ToArray()
}

function Get-PublisherKeys([string]$Publisher) {
    $keys = New-Object System.Collections.Generic.List[string]
    if (-not $Publisher) { return $keys.ToArray() }
    $p2 = $Publisher
    for ($i = 0; $i -lt 3; $i++) { $p2 = $p2 -replace '(?i)[,.]?\s+(inc|ltd|llc|corp|corporation|co|gmbh|s\.?a\.?|limited|ag|b\.?v\.?|s\.?r\.?l\.?|ltda|plc|oy|ab)\.?\s*$', '' }
    foreach ($v in @($Publisher, $p2)) {
        $k = ConvertTo-NameKey $v
        if ($k.Length -ge 3 -and -not $keys.Contains($k)) { $keys.Add($k) }
    }
    return $keys.ToArray()
}

function ConvertTo-FullPathKey([string]$Path) {
    if (-not $Path) { return '' }
    try { return ([IO.Path]::GetFullPath($Path.Trim().Trim('"')).TrimEnd('\')).ToLowerInvariant() } catch { return '' }
}

# ------------------------------------------------------------------ programas instalados

function Get-InstalledPrograms {
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    $seen = @{}
    $list = New-Object System.Collections.ArrayList
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($k in Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue) {
            try {
                $name = ([string]$k.GetValue('DisplayName')).Trim()
                if (-not $name) { continue }
                if ($k.PSChildName -eq 'PCHub') { continue }
                if ($k.GetValue('SystemComponent') -eq 1) { continue }
                if ($k.GetValue('ParentKeyName')) { continue }
                if ([string]$k.GetValue('ReleaseType') -match 'Update|Hotfix') { continue }
                if ($name -match '^(Security Update|Update for|Hotfix for)\b' -or $name -match '\bKB\d{6,}\b') { continue }
                $u = [string]$k.GetValue('UninstallString')
                if (-not $u) { continue }
                $loc = ([string]$k.GetValue('InstallLocation')).Trim().Trim('"')
                $steamId = ''
                if ($k.PSChildName -match '^Steam App (\d+)$') { $steamId = $Matches[1] }
                $ver = [string]$k.GetValue('DisplayVersion')
                $pub = ([string]$k.GetValue('Publisher')).Trim()
                $dedupe = ('{0}|{1}|{2}' -f $name, $ver, $pub).ToLowerInvariant()
                if ($seen.ContainsKey($dedupe)) { continue }
                $seen[$dedupe] = $true
                $size = $k.GetValue('EstimatedSize')
                [void]$list.Add([pscustomobject]@{
                    Id              = $k.PSChildName
                    RegPath         = ('{0}\{1}' -f $root, $k.PSChildName)
                    Name            = $name
                    Publisher       = $pub
                    Version         = $ver
                    InstallLocation = $loc
                    UninstallString = $u
                    InstallDate     = [string]$k.GetValue('InstallDate')
                    SizeBytes       = $(if ($size) { [double]$size * 1KB } else { [double]0 })
                    SteamAppId      = $steamId
                })
            } catch {}
        }
    }
    return ($list | Sort-Object Name)
}

function Split-UninstallCommand([string]$Command) {
    $c = ([string]$Command).Trim()
    if (-not $c) { return $null }
    if ($c -match '(?i)msiexec(\.exe)?"?\s+.*?(\{[0-9A-F\-]{36}\})') {
        return [pscustomobject]@{ File = (Join-Path $env:SystemRoot 'System32\msiexec.exe'); Args = ('/x ' + $Matches[2]); Msi = $true }
    }
    if ($c.StartsWith('"')) {
        $end = $c.IndexOf('"', 1)
        if ($end -lt 0) { return $null }
        return [pscustomobject]@{ File = $c.Substring(1, $end - 1); Args = $c.Substring($end + 1).Trim(); Msi = $false }
    }
    $m = [regex]::Match($c, '^(.+?\.(exe|cmd|bat))(\s+(.*))?$', 'IgnoreCase')
    if ($m.Success) { return [pscustomobject]@{ File = $m.Groups[1].Value; Args = $m.Groups[4].Value.Trim(); Msi = $false } }
    return [pscustomobject]@{ File = $c; Args = ''; Msi = $false }
}

function Test-UninstallerPresent($Program) {
    if ($Program.SteamAppId) { return $true }
    $c = Split-UninstallCommand $Program.UninstallString
    if (-not $c) { return $false }
    if (-not [IO.Path]::IsPathRooted($c.File)) { return $true }
    return (Test-Path -LiteralPath $c.File)
}

# Roda o desinstalador e espera terminar. Devolve $true se o programa sumiu da lista.
function Invoke-ProgramUninstaller($Program) {
    $start = Get-Date
    if ($Program.SteamAppId) {
        Write-HubLog ('Pedindo ao Steam para desinstalar {0}...' -f $Program.Name)
        Start-Process ('steam://uninstall/' + $Program.SteamAppId)
        if ($Global:Sync) { $Global:Sync.Progress = 'Confirme a desinstalação na janela do Steam' }
        $deadline = (Get-Date).AddMinutes(5)
        while ((Test-Path -LiteralPath $Program.RegPath) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
        return (-not (Test-Path -LiteralPath $Program.RegPath))
    }
    $c = Split-UninstallCommand $Program.UninstallString
    if (-not $c) { throw 'Este programa não informa como se desinstalar.' }
    if ([IO.Path]::IsPathRooted($c.File) -and -not (Test-Path -LiteralPath $c.File)) { throw 'O desinstalador deste programa não existe mais.' }
    Write-HubLog ('Abrindo o desinstalador de {0}...' -f $Program.Name)
    if ($c.Args) { $p = Start-Process -FilePath $c.File -ArgumentList $c.Args -PassThru }
    else { $p = Start-Process -FilePath $c.File -PassThru }
    if ($Global:Sync) { $Global:Sync.Progress = ('Termine a desinstalação de {0} na janela que abriu' -f $Program.Name) }
    $p.WaitForExit()
    # vários desinstaladores (Inno Setup, NSIS) se copiam para a pasta temporária e continuam de lá
    $deadline = (Get-Date).AddMinutes(30)
    do {
        Start-Sleep -Seconds 1
        $helpers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '^(Au_|Un_A|_iu|unins|uninst|un_|setup)' -and $(try { $_.StartTime -gt $start } catch { $false })
        })
    } while ($helpers.Count -gt 0 -and (Get-Date) -lt $deadline)
    Start-Sleep -Seconds 2
    return (-not (Test-Path -LiteralPath $Program.RegPath))
}

# ------------------------------------------------------------------ sobras

function Get-SteamLibraries {
    $libs = New-Object System.Collections.Generic.List[string]
    $steam = Get-RegValue 'HKCU:\Software\Valve\Steam' 'SteamPath'
    if (-not $steam) { $steam = Get-RegValue 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' 'InstallPath' }
    if (-not $steam) { return $libs.ToArray() }
    $steam = ($steam -replace '/', '\')
    $libs.Add($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) {
            $p = $m.Groups[1].Value -replace '\\\\', '\'
            if (-not $libs.Contains($p)) { $libs.Add($p) }
        }
    }
    return $libs.ToArray()
}

function Get-ProtectedPaths {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $list = @(
        $env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData, $env:USERPROFILE,
        (Join-Path $env:USERPROFILE 'AppData'), $env:APPDATA, $env:LOCALAPPDATA, (Join-Path $env:USERPROFILE 'AppData\LocalLow'),
        $docs, (Join-Path $docs 'My Games'), (Join-Path $env:USERPROFILE 'Saved Games'), (Join-Path $env:USERPROFILE 'Downloads'),
        [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'),
        [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms'),
        [Environment]::GetFolderPath('StartMenu'), [Environment]::GetFolderPath('CommonStartMenu'),
        (Join-Path $env:ProgramFiles 'Common Files'), (Join-Path $env:ProgramFiles 'WindowsApps'),
        (Join-Path $env:LOCALAPPDATA 'Programs'), (Join-Path $env:LOCALAPPDATA 'Packages'), (Join-Path $env:LOCALAPPDATA 'Temp'),
        $env:TEMP, $Global:HubRoot, (Join-Path $env:SystemDrive 'Users')
    )
    if (${env:ProgramFiles(x86)}) { $list += (Join-Path ${env:ProgramFiles(x86)} 'Common Files') }
    foreach ($lib in Get-SteamLibraries) {
        $list += $lib
        foreach ($s in 'steamapps', 'steamapps\common', 'steamapps\shadercache', 'steamapps\workshop', 'steamapps\workshop\content', 'steamapps\compatdata', 'steamapps\downloading') { $list += (Join-Path $lib $s) }
    }
    $epic = Join-Path $env:ProgramFiles 'Epic Games'
    $list += $epic
    return @($list | Where-Object { $_ } | ForEach-Object { ConvertTo-FullPathKey $_ } | Where-Object { $_ } | Sort-Object -Unique)
}

function Test-SafeLeftoverPath([string]$Path, [string[]]$Protected, [string[]]$OtherLocations) {
    $p = ConvertTo-FullPathKey $Path
    if (-not $p -or $p.Length -le 3) { return $false }                 # raiz de disco
    $sys = ConvertTo-FullPathKey $env:SystemRoot
    if ($p -eq $sys -or $p.StartsWith($sys + '\')) { return $false }   # dentro do Windows
    foreach ($x in $Protected) {
        if ($p -eq $x -or $x.StartsWith($p + '\')) { return $false }   # é protegida ou contém uma protegida
    }
    foreach ($o in $OtherLocations) {
        if ($p -eq $o -or $o.StartsWith($p + '\')) { return $false }   # é ou contém a instalação de outro programa
    }
    return $true
}

function Get-LnkTarget([string]$Path) {
    try { return (New-Object -ComObject WScript.Shell).CreateShortcut($Path).TargetPath } catch { return '' }
}

function Find-ProgramLeftovers {
    param([string]$Name, [string]$Publisher = '', [string]$InstallLocation = '', [string]$SteamAppId = '', [string]$RegPath = '', [switch]$UninstallerMissing)

    $all = @(Get-InstalledPrograms)
    $stillInstalled = [bool]($RegPath -and (Test-Path -LiteralPath $RegPath))
    $selfLoc = ConvertTo-FullPathKey $InstallLocation

    # nomes que outro programa instalado também usa ficam de fora (ex.: duas versões do Python)
    $keys = @(Get-NameKeys $Name $InstallLocation)
    $otherKeys = @{}
    foreach ($o in $all) {
        if ($o.RegPath -eq $RegPath) { continue }
        foreach ($k in (Get-NameKeys $o.Name $o.InstallLocation)) { $otherKeys[$k] = $true }
    }
    $keys = @($keys | Where-Object { -not $otherKeys.ContainsKey($_) })
    $pubKeys = @(Get-PublisherKeys $Publisher)

    $otherLocs = @($all | Where-Object { $_.RegPath -ne $RegPath -and $_.InstallLocation } | ForEach-Object { ConvertTo-FullPathKey $_.InstallLocation } | Where-Object { $_ -and $_ -ne $selfLoc })
    $protected = Get-ProtectedPaths
    $found = [ordered]@{}

    function Add-Found([string]$Kind, [string]$Path, [string]$Category, [bool]$Checked, [string]$Note = '', [string]$Parent = '') {
        $key = $Path.ToLowerInvariant()
        if ($found.Contains($key)) { return }
        $found[$key] = [pscustomobject]@{ Kind = $Kind; Path = $Path; Category = $Category; Checked = $Checked; Note = $Note; Parent = $Parent; Size = [double]0 }
    }

    # 1. pasta de instalação que ficou
    if ($InstallLocation -and (Test-Path -LiteralPath $InstallLocation)) { Add-Found 'folder' $InstallLocation 'Pasta de instalação' $true }

    if ($keys.Count -gt 0) {
        # 2. pastas com o nome do programa
        $docs = [Environment]::GetFolderPath('MyDocuments')
        $roots = @(
            @{ P = $env:ProgramFiles; C = 'Arquivos de Programas'; K = $true; N = '' },
            @{ P = ${env:ProgramFiles(x86)}; C = 'Arquivos de Programas (x86)'; K = $true; N = '' },
            @{ P = $env:ProgramData; C = 'ProgramData'; K = $true; N = '' },
            @{ P = $env:APPDATA; C = 'AppData\Roaming'; K = $true; N = '' },
            @{ P = $env:LOCALAPPDATA; C = 'AppData\Local'; K = $true; N = '' },
            @{ P = (Join-Path $env:LOCALAPPDATA 'Programs'); C = 'AppData\Local\Programs'; K = $true; N = '' },
            @{ P = (Join-Path $env:USERPROFILE 'AppData\LocalLow'); C = 'AppData\LocalLow'; K = $true; N = '' },
            @{ P = [Environment]::GetFolderPath('Programs'); C = 'Menu Iniciar'; K = $true; N = '' },
            @{ P = [Environment]::GetFolderPath('CommonPrograms'); C = 'Menu Iniciar'; K = $true; N = '' },
            @{ P = $docs; C = 'Documentos'; K = $false; N = 'Pode ter saves ou arquivos seus' },
            @{ P = (Join-Path $docs 'My Games'); C = 'Documentos\My Games'; K = $false; N = 'Saves e configurações do jogo' },
            @{ P = (Join-Path $env:USERPROFILE 'Saved Games'); C = 'Jogos Salvos'; K = $false; N = 'Saves do jogo' }
        )
        foreach ($r in $roots) {
            if (-not $r.P -or -not (Test-Path -LiteralPath $r.P)) { continue }
            foreach ($d in Get-ChildItem -LiteralPath $r.P -Directory -Force -ErrorAction SilentlyContinue) {
                if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                $n = ConvertTo-NameKey $d.Name
                if ($keys -contains $n) { Add-Found 'folder' $d.FullName $r.C $r.K $r.N }
                elseif ($pubKeys -contains $n) {
                    foreach ($d2 in Get-ChildItem -LiteralPath $d.FullName -Directory -Force -ErrorAction SilentlyContinue) {
                        if ($d2.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                        if ($keys -contains (ConvertTo-NameKey $d2.Name)) { Add-Found 'folder' $d2.FullName $r.C $r.K $r.N $d.FullName }
                    }
                }
            }
        }

        # 3. atalhos soltos
        $lnkDirs = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'), [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms'))
        foreach ($dir in $lnkDirs) {
            if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
            foreach ($f in Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -File -Force -ErrorAction SilentlyContinue) {
                $match = $keys -contains (ConvertTo-NameKey $f.BaseName)
                if (-not $match -and $selfLoc) {
                    $t = ConvertTo-FullPathKey (Get-LnkTarget $f.FullName)
                    if ($t -and $t.StartsWith($selfLoc + '\')) { $match = $true }
                }
                if ($match) { Add-Found 'file' $f.FullName 'Atalho' $true }
            }
        }

        # 4. registro
        foreach ($rr in 'HKCU:\Software', 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node') {
            $base = Get-Item -LiteralPath $rr -ErrorAction SilentlyContinue
            if (-not $base) { continue }
            foreach ($sub in $base.GetSubKeyNames()) {
                $n = ConvertTo-NameKey $sub
                if ($keys -contains $n -and $Global:HubProtectedRegNames -notcontains $n) { Add-Found 'reg' ('{0}\{1}' -f $rr, $sub) 'Registro' $true }
                elseif ($pubKeys -contains $n) {
                    $pk = $null
                    try { $pk = $base.OpenSubKey($sub) } catch {}
                    if ($pk) {
                        foreach ($s2 in $pk.GetSubKeyNames()) {
                            if ($keys -contains (ConvertTo-NameKey $s2)) { Add-Found 'reg' ('{0}\{1}\{2}' -f $rr, $sub, $s2) 'Registro' $true '' ('{0}\{1}' -f $rr, $sub) }
                        }
                        $pk.Close()
                    }
                }
            }
        }
    }

    # 5. extras da Steam (cache de shaders e mods da oficina)
    if ($SteamAppId -and $InstallLocation) {
        $steamapps = Split-Path (Split-Path $InstallLocation.TrimEnd('\') -Parent) -Parent
        if ($steamapps -and (Split-Path $steamapps -Leaf) -eq 'steamapps') {
            foreach ($sub in ('shadercache\' + $SteamAppId), ('workshop\content\' + $SteamAppId), ('compatdata\' + $SteamAppId)) {
                $p = Join-Path $steamapps $sub
                if (Test-Path -LiteralPath $p) { Add-Found 'folder' $p 'Steam' $true }
            }
        }
    }

    # 6. entrada que ficou na lista de programas
    if ($stillInstalled) {
        $note = $(if ($UninstallerMissing) { 'O desinstalador sumiu; só a entrada ficou na lista' } else { 'O programa ainda aparece como instalado' })
        Add-Found 'reg' $RegPath 'Lista de programas' ([bool]$UninstallerMissing) $note
    }

    # filtro de segurança + tamanho
    $items = New-Object System.Collections.ArrayList
    foreach ($it in $found.Values) {
        if ($it.Kind -ne 'reg') {
            if (-not (Test-SafeLeftoverPath $it.Path $protected $otherLocs)) { continue }
            try {
                if ($it.Kind -eq 'folder') { $it.Size = [double]([PCHub.Native]::Measure($it.Path, '*', 0, $true).Bytes) }
                else { $it.Size = [double](Get-Item -LiteralPath $it.Path -Force).Length }
            } catch {}
        }
        if ($stillInstalled -and -not $UninstallerMissing) { $it.Checked = $false }
        [void]$items.Add($it)
    }
    return [pscustomobject]@{ Items = @($items); StillInstalled = ($stillInstalled -and -not $UninstallerMissing); Keys = $keys }
}

function Remove-ProgramLeftovers($Items) {
    $backupDir = Join-Path $Global:HubDataDir 'backups'
    if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
    $protected = Get-ProtectedPaths
    $ok = 0; $fail = 0; $freed = [double]0
    foreach ($it in @($Items)) {
        try {
            if ($it.Kind -eq 'reg') {
                if (Test-Path -LiteralPath $it.Path) {
                    $native = $it.Path -replace '^HKCU:\\', 'HKEY_CURRENT_USER\' -replace '^HKLM:\\', 'HKEY_LOCAL_MACHINE\'
                    $safe = ($native -replace '[^A-Za-z0-9]+', '_')
                    if ($safe.Length -gt 80) { $safe = $safe.Substring($safe.Length - 80) }
                    $file = Join-Path $backupDir ('{0}-{1}.reg' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $safe)
                    $e = Invoke-Exe 'reg.exe' ('export "{0}" "{1}" /y' -f $native, $file) 30000
                    if ($e.ExitCode -ne 0) { throw 'não consegui fazer o backup da chave' }
                    Remove-Item -LiteralPath $it.Path -Recurse -Force -ErrorAction Stop
                    Write-HubLog ('Registro removido: {0} (backup em data\backups)' -f $native)
                }
                $ok++
                if ($it.Parent -and (Test-Path -LiteralPath $it.Parent)) {
                    $pk = Get-Item -LiteralPath $it.Parent
                    if ($pk.SubKeyCount -eq 0 -and $pk.ValueCount -eq 0) { Remove-Item -LiteralPath $it.Parent -Force -ErrorAction SilentlyContinue }
                }
            } else {
                if (Test-Path -LiteralPath $it.Path) {
                    $r = [PCHub.Native]::RecycleDelete($it.Path)
                    if ($r -ne 0 -or (Test-Path -LiteralPath $it.Path)) { throw ('a Lixeira recusou (código {0}); algum arquivo pode estar em uso' -f $r) }
                    $freed += [double]$it.Size
                    Write-HubLog ('Para a Lixeira: {0}' -f $it.Path)
                }
                $ok++
                if ($it.Parent -and (Test-Path -LiteralPath $it.Parent) -and (Test-SafeLeftoverPath $it.Parent $protected @())) {
                    if (@(Get-ChildItem -LiteralPath $it.Parent -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $it.Parent -Force -ErrorAction SilentlyContinue }
                }
            }
        } catch {
            $fail++
            Write-HubLog ('Não consegui remover {0}: {1}' -f $it.Path, $_.Exception.Message)
        }
    }
    return [pscustomobject]@{ Ok = $ok; Failed = $fail; Freed = $freed }
}
