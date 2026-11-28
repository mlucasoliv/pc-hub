# Setup.ps1 - integração com o Windows: PCHub.exe, atalhos, "Aplicativos instalados" e desinstalação do próprio PC Hub.

$Global:HubUninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PCHub'

function Get-HubExePath { return (Join-Path $Global:HubRoot 'PCHub.exe') }

# Só integra quando está instalado no lugar padrão (não quando roda de uma cópia do repositório).
function Test-HubStandardInstall {
    $std = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'PCHub')).TrimEnd('\')
    return ([IO.Path]::GetFullPath($Global:HubRoot).TrimEnd('\') -eq $std)
}

function Get-HubExeSourceHash { return (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $Global:HubAppDir 'HubLauncher.cs')).Hash }

function Build-HubExe([switch]$Force) {
    $exe = Get-HubExePath
    $hashFile = Join-Path $Global:HubDataDir 'exe.hash'
    $hash = Get-HubExeSourceHash
    if (-not $Force -and (Test-Path -LiteralPath $exe) -and (Test-Path -LiteralPath $hashFile) -and ([IO.File]::ReadAllText($hashFile).Trim() -eq $hash)) { return $exe }

    # um exe em uso não pode ser apagado, mas pode ser renomeado
    $old = $exe + '.old'
    Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $exe) {
        try { Remove-Item -LiteralPath $exe -Force -ErrorAction Stop } catch { Move-Item -LiteralPath $exe -Destination $old -Force }
    }

    $manifest = Join-Path $Global:HubDataDir 'PCHub.exe.manifest'
    $xml = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity version="1.1.0.0" name="PCHub.App"/>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v2">
    <security>
      <requestedPrivileges xmlns="urn:schemas-microsoft-com:asm.v3">
        <requestedExecutionLevel level="requireAdministrator" uiAccess="false"/>
      </requestedPrivileges>
    </security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
    </application>
  </compatibility>
</assembly>
'@
    [IO.File]::WriteAllText($manifest, $xml, (New-Object Text.UTF8Encoding($false)))

    $cp = New-Object System.CodeDom.Compiler.CompilerParameters
    $cp.GenerateExecutable = $true
    $cp.GenerateInMemory = $false
    $cp.IncludeDebugInformation = $false
    $cp.OutputAssembly = $exe
    [void]$cp.ReferencedAssemblies.Add('System.dll')
    [void]$cp.ReferencedAssemblies.Add('System.Core.dll')
    [void]$cp.ReferencedAssemblies.Add([psobject].Assembly.Location)
    $cp.CompilerOptions = ('/target:winexe /optimize+ /platform:anycpu /win32icon:"{0}" /win32manifest:"{1}"' -f (Join-Path $Global:HubAppDir 'pchub.ico'), $manifest)
    $provider = New-Object Microsoft.CSharp.CSharpCodeProvider
    $res = $provider.CompileAssemblyFromSource($cp, [IO.File]::ReadAllText((Join-Path $Global:HubAppDir 'HubLauncher.cs')))
    if ($res.Errors.HasErrors) {
        $msg = ($res.Errors | Where-Object { -not $_.IsWarning } | ForEach-Object { $_.ToString() }) -join '; '
        throw ('Não consegui gerar o PCHub.exe: ' + $msg)
    }
    [IO.File]::WriteAllText($hashFile, $hash)
    return $exe
}

function Set-HubShortcut([string]$LnkPath, [string]$Exe) {
    $shell = New-Object -ComObject WScript.Shell
    $l = $shell.CreateShortcut($LnkPath)
    $l.TargetPath = $Exe
    $l.Arguments = ''
    $l.WorkingDirectory = $Global:HubRoot
    $l.IconLocation = ('{0},0' -f $Exe)
    $l.Description = 'PC Hub - limpeza, otimização e temperatura'
    $l.WindowStyle = 1
    $l.Save()
}

function Get-HubShortcutPaths {
    return [pscustomobject]@{
        Desktop = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'PC Hub.lnk')
        Start   = (Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Hub.lnk')
    }
}

function Test-HubIntegration {
    $exe = Get-HubExePath
    if (-not (Test-Path -LiteralPath $exe)) { return $false }
    $hashFile = Join-Path $Global:HubDataDir 'exe.hash'
    if (-not (Test-Path -LiteralPath $hashFile) -or ([IO.File]::ReadAllText($hashFile).Trim() -ne (Get-HubExeSourceHash))) { return $false }
    if ((Get-RegValue $Global:HubUninstallKey 'DisplayVersion') -ne $Global:HubVersion) { return $false }
    if (-not (Test-Path -LiteralPath (Get-HubShortcutPaths).Start)) { return $false }
    return $true
}

# Gera o exe, aponta os atalhos para ele e registra em Configurações > Aplicativos.
function Install-HubIntegration([switch]$CreateDesktop) {
    $exe = Build-HubExe
    $sc = Get-HubShortcutPaths
    Set-HubShortcut $sc.Start $exe
    if ($CreateDesktop -or (Test-Path -LiteralPath $sc.Desktop)) { Set-HubShortcut $sc.Desktop $exe }

    $size = 0
    try { $size = [int]((Get-ChildItem -LiteralPath $Global:HubRoot -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1KB) } catch {}
    $k = $Global:HubUninstallKey
    $cfg = Get-HubConfig
    Set-RegValue $k 'DisplayName' 'PC Hub' 'String'
    Set-RegValue $k 'DisplayVersion' $Global:HubVersion 'String'
    Set-RegValue $k 'Publisher' 'PC Hub' 'String'
    Set-RegValue $k 'DisplayIcon' ('"{0}",0' -f $exe) 'String'
    Set-RegValue $k 'InstallLocation' $Global:HubRoot 'String'
    Set-RegValue $k 'UninstallString' ('"{0}" --uninstall' -f $exe) 'String'
    Set-RegValue $k 'QuietUninstallString' ('"{0}" --uninstall --silent' -f $exe) 'String'
    Set-RegValue $k 'URLInfoAbout' ('https://github.com/{0}/{1}' -f $cfg.owner, $cfg.repo) 'String'
    if (-not (Get-RegValue $k 'InstallDate')) { Set-RegValue $k 'InstallDate' (Get-Date -Format 'yyyyMMdd') 'String' }
    Set-RegValue $k 'EstimatedSize' $size 'DWord'
    Set-RegValue $k 'NoModify' 1 'DWord'
    Set-RegValue $k 'NoRepair' 1 'DWord'
    Write-HubLog 'PC Hub instalado como programa: PCHub.exe, menu Iniciar e Configurações > Aplicativos.'
    return $exe
}

# Ajustes que o PC Hub aplicou (os que têm registro no backup).
function Get-HubAppliedTweakIds {
    return @(Get-HubBackup | ForEach-Object { $_.Tweak } | Where-Object { $_ } | Sort-Object -Unique)
}

# Desinstala o PC Hub. Interativo, a não ser com -Silent (que mantém os ajustes e o sensor).
function Uninstall-PCHub([switch]$Silent, [switch]$RevertTweaks, [switch]$RemoveSensor) {
    Add-Type -AssemblyName PresentationFramework
    $others = @()
    for ($i = 0; $i -lt 10; $i++) {   # dá tempo da janela principal fechar quando o pedido veio dela
        $others = @(Get-Process -Name 'PCHub' -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID })
        if ($others.Count -eq 0) { break }
        Start-Sleep -Milliseconds 500
    }
    if ($others.Count -gt 0 -and -not $Silent) {
        [System.Windows.MessageBox]::Show('Feche a janela do PC Hub antes de desinstalar.', 'Desinstalar PC Hub', 'OK', 'Warning') | Out-Null
        return $false
    }
    if (-not $Silent) {
        $applied = @(Get-HubAppliedTweakIds)
        if ($applied.Count -gt 0) {
            $ans = [System.Windows.MessageBox]::Show(
                "Quer desfazer as otimizações que o PC Hub aplicou?`n`nSim: desfaz tudo e desinstala`nNão: desinstala e mantém as otimizações`nCancelar: não desinstala",
                'Desinstalar PC Hub', 'YesNoCancel', 'Question')
            if ($ans -eq 'Cancel') { return $false }
            $RevertTweaks = ($ans -eq 'Yes')
        } else {
            if ([System.Windows.MessageBox]::Show('Desinstalar o PC Hub deste computador?', 'Desinstalar PC Hub', 'YesNo', 'Question') -ne 'Yes') { return $false }
        }
        if (Test-PawnIO) {
            $RemoveSensor = ([System.Windows.MessageBox]::Show('Remover também o driver do sensor de temperatura (PawnIO)?', 'Desinstalar PC Hub', 'YesNo', 'Question') -eq 'Yes')
        }
    }

    if ($RevertTweaks) {
        foreach ($id in Get-HubAppliedTweakIds) {
            $t = Get-HubTweak $id
            if ($t) { try { Disable-HubTweak $t } catch { Write-HubLog ('Não consegui desfazer {0}: {1}' -f $t.Name, $_.Exception.Message) } }
        }
    }
    if ($RemoveSensor) { try { Uninstall-CpuSensor } catch {} }

    $sc = Get-HubShortcutPaths
    Remove-Item -LiteralPath $sc.Desktop, $sc.Start -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $Global:HubUninstallKey) { Remove-Item -LiteralPath $Global:HubUninstallKey -Recurse -Force -ErrorAction SilentlyContinue }

    # a pasta só pode ser apagada depois que este processo fechar
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    Start-Process -FilePath $cmd -ArgumentList ('/c ping 127.0.0.1 -n 4 >nul & rmdir /s /q "{0}"' -f $Global:HubRoot) -WindowStyle Hidden
    if (-not $Silent) { [System.Windows.MessageBox]::Show('O PC Hub foi desinstalado.', 'PC Hub', 'OK', 'Information') | Out-Null }
    return $true
}
