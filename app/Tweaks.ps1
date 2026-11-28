# Tweaks.ps1 - ajustes do Windows. Todos podem ser desfeitos.
# Ajustes de registro guardam o valor original em data\backup.json antes de mudar.
# Restart: '' = vale na hora | 'pc' = reiniciar o PC | 'logoff' = sair e entrar | 'explorer' = reiniciar o Explorer

function New-RegItem([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord', $Default = $null, [switch]$OnlyIfExists) {
    return @{ Path = $Path; Name = $Name; Value = $Value; Type = $Type; Default = $Default; OnlyIfExists = [bool]$OnlyIfExists }
}

$Global:HubPowerGuids = @{
    High     = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    Ultimate = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    Balanced = '381b4222-f694-41f0-9685-ff5bb260df2e'
}

function Get-ActivePowerScheme {
    return ([string](Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes' 'ActivePowerScheme' '')).ToLower()
}

$Global:HubTweaks = @(
    # ================================================================ Jogos
    [pscustomobject]@{
        Id = 'hags'; Group = 'Jogos'; Recommended = $true; Restart = 'pc'
        Name = 'Agendamento de GPU acelerado por hardware'
        Short = 'Necessário para DLSS Frame Generation.'
        Desc = 'A placa de vídeo gerencia a própria memória e fila de trabalho. Obrigatório para o DLSS Frame Generation e o Multi Frame Generation da sua RTX 5060.'
        Reg = @( New-RegItem 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2 'DWord' 1 )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'game_mode'; Group = 'Jogos'; Recommended = $true; Restart = ''
        Name = 'Modo de Jogo do Windows'
        Short = 'Prioriza o jogo e segura o Windows Update durante a partida.'
        Desc = 'Dá prioridade ao jogo aberto e impede que o Windows Update instale drivers ou mostre avisos de reinício no meio da partida.'
        Reg = @( New-RegItem 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1 'DWord' $null )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'game_dvr_off'; Group = 'Jogos'; Recommended = $true; Restart = ''
        Name = 'Desligar gravação em segundo plano do Xbox'
        Short = 'Para de gravar a tela o tempo todo enquanto você joga.'
        Desc = 'O Game Bar pode ficar gravando os últimos minutos da tela sem você pedir, o que custa FPS. Se você usa o Game Bar para gravar clipes, deixe este desligado e grave pelo NVIDIA App.'
        Reg = @(
            New-RegItem 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0 'DWord' $null
            New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0 'DWord' $null
        )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'mouse_accel_off'; Group = 'Jogos'; Recommended = $true; Restart = ''
        Name = 'Desligar aceleração do mouse'
        Short = 'Mira consistente: o mesmo movimento da mão sempre dá a mesma distância.'
        Desc = 'Desmarca o "Aumentar precisão do ponteiro". Com ele ligado, a distância depende da velocidade do movimento, o que atrapalha a memória muscular em jogos de tiro. Vale na hora.'
        Reg = @(
            New-RegItem 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String' '1'
            New-RegItem 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String' '6'
            New-RegItem 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String' '10'
        )
        Test = $null
        Apply = { [void][PCHub.Native]::SetMouseAcceleration(0, 0, 0) }
        Revert = {
            $p = 'HKCU:\Control Panel\Mouse'
            [void][PCHub.Native]::SetMouseAcceleration([int](Get-RegValue $p 'MouseThreshold1' 6), [int](Get-RegValue $p 'MouseThreshold2' 10), [int](Get-RegValue $p 'MouseSpeed' 1))
        }
    },
    [pscustomobject]@{
        Id = 'sticky_keys_off'; Group = 'Jogos'; Recommended = $true; Restart = 'logoff'
        Name = 'Desligar atalho das Teclas de Aderência'
        Short = 'Acaba com a janela que aparece ao apertar Shift 5 vezes.'
        Desc = 'Desliga os atalhos de teclado das Teclas de Aderência (Shift 5x), Teclas de Alternância e Teclas de Filtro, que tiram você do jogo. Os recursos continuam disponíveis nas Configurações.'
        Reg = @(
            New-RegItem 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' 'String' '510'
            New-RegItem 'HKCU:\Control Panel\Accessibility\ToggleKeys' 'Flags' '58' 'String' '62'
            New-RegItem 'HKCU:\Control Panel\Accessibility\Keyboard Response' 'Flags' '122' 'String' '126'
        )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'mmcss_games'; Group = 'Jogos'; Recommended = $false; Restart = 'pc'
        Name = 'Prioridade multimídia para jogos'
        Short = 'Mais prioridade de CPU/GPU para jogos no agendador multimídia.'
        Desc = 'Ajuste clássico do agendador multimídia (MMCSS): reserva menos CPU para tarefas de fundo e dá prioridade alta aos jogos. Efeito pequeno; não faz mal.'
        Reg = @(
            New-RegItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'SystemResponsiveness' 10 'DWord' 20
            New-RegItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex' -1 'DWord' 10
            New-RegItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games' 'Priority' 6 'DWord' 2
            New-RegItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games' 'Scheduling Category' 'High' 'String' 'Medium'
            New-RegItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games' 'SFIO Priority' 'High' 'String' 'Normal'
        )
        Test = $null; Apply = $null; Revert = $null
    },

    # ================================================================ Desempenho
    [pscustomobject]@{
        Id = 'power_plan'; Group = 'Desempenho'; Recommended = $true; Restart = ''
        Name = 'Plano de energia Alto desempenho'
        Short = 'CPU pronta para subir o clock na hora.'
        Desc = 'Tira a demora do processador para acelerar quando o jogo pede. Em repouso a CPU fica alguns graus mais quente. Ao desfazer, volta para o plano que você usava.'
        Reg = $null
        Test = {
            $a = Get-ActivePowerScheme
            $dup = [string](Get-TweakData 'power_plan' 'dup')
            ($a -eq $Global:HubPowerGuids.High) -or ($a -eq $Global:HubPowerGuids.Ultimate) -or ($dup -and $a -eq $dup.ToLower())
        }
        Apply = {
            $prev = Get-ActivePowerScheme
            if (-not (Get-TweakData 'power_plan' 'prev')) { Set-TweakData 'power_plan' 'prev' $prev }
            $r = Invoke-Exe 'powercfg.exe' ('/setactive ' + $Global:HubPowerGuids.High)
            if ($r.ExitCode -ne 0) {
                foreach ($src in $Global:HubPowerGuids.High, $Global:HubPowerGuids.Ultimate) {
                    $d = Invoke-Exe 'powercfg.exe' ('/duplicatescheme ' + $src)
                    $m = [regex]::Match([string]$d.Output, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
                    if ($m.Success) {
                        Set-TweakData 'power_plan' 'dup' $m.Value
                        [void](Invoke-Exe 'powercfg.exe' ('/setactive ' + $m.Value))
                        return
                    }
                }
                throw 'Não consegui ativar o plano Alto desempenho.'
            }
        }
        Revert = {
            $prev = [string](Get-TweakData 'power_plan' 'prev')
            $dup = [string](Get-TweakData 'power_plan' 'dup')
            if (-not $prev -or $prev -eq $Global:HubPowerGuids.High -or $prev -eq $Global:HubPowerGuids.Ultimate -or ($dup -and $prev -eq $dup)) { $prev = $Global:HubPowerGuids.Balanced }
            [void](Invoke-Exe 'powercfg.exe' ('/setactive ' + $prev))
            Clear-TweakData 'power_plan'
        }
    },
    [pscustomobject]@{
        Id = 'edge_bg_off'; Group = 'Desempenho'; Recommended = $true; Restart = ''
        Name = 'Edge sem rodar escondido'
        Short = 'O Edge para de ficar aberto em segundo plano gastando RAM.'
        Desc = 'Desliga o "Aumento de inicialização" e a execução em segundo plano do Edge, que mantêm processos abertos mesmo com ele fechado. Com 16 GB de RAM isso ajuda. O Edge vai mostrar "gerenciado pela organização" por causa da política.'
        Reg = @(
            New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled' 0 'DWord' $null
            New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0 'DWord' $null
        )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'bg_apps_off'; Group = 'Desempenho'; Recommended = $false; Restart = 'pc'
        Name = 'Bloquear apps da Store em segundo plano'
        Short = 'Apps da Microsoft Store não rodam escondidos.'
        Desc = 'Impede que apps da Microsoft Store rodem quando estão fechados. Cuidado: apps da Store como WhatsApp e Vincular ao Celular deixam de mandar notificações com ele fechado.'
        Reg = @( New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2 'DWord' $null )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'visual_fx'; Group = 'Desempenho'; Recommended = $false; Restart = 'logoff'
        Name = 'Interface mais leve'
        Short = 'Sem transparência e animações de janela.'
        Desc = 'Desliga transparência, animação de minimizar/maximizar e animações da barra de tarefas. O Windows fica mais "seco" e responde mais rápido; o ganho em jogo é quase nulo.'
        Reg = @(
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0 'DWord' 1
            New-RegItem 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String' '1'
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0 'DWord' 1
        )
        Test = $null; Apply = $null; Revert = $null
    },

    # ================================================================ Espaço em disco
    [pscustomobject]@{
        Id = 'hibernate_off'; Group = 'Espaço em disco'; Recommended = $true; Restart = ''
        Name = 'Desligar hibernação'
        Short = 'Libera o hiberfil.sys (uns 6 GB no seu SSD).'
        Desc = 'Apaga o hiberfil.sys (cerca de 40% da RAM, uns 6 GB com 16 GB) e desliga a Inicialização Rápida. Desligar o PC passa a ser um desligamento de verdade, o que evita bugs que só somem reiniciando.'
        Reg = $null
        Test = { (Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' 'HibernateEnabled' 1) -eq 0 }
        Apply = {
            $r = Invoke-Exe 'powercfg.exe' '/hibernate off'
            if ($r.ExitCode -ne 0) { throw ('powercfg: ' + ($r.Output + ' ' + $r.Error).Trim()) }
        }
        Revert = { [void](Invoke-Exe 'powercfg.exe' '/hibernate on') }
    },
    [pscustomobject]@{
        Id = 'storage_sense'; Group = 'Espaço em disco'; Recommended = $true; Restart = ''
        Name = 'Sensor de Armazenamento semanal'
        Short = 'O Windows limpa temporários sozinho toda semana.'
        Desc = 'Liga a limpeza automática do próprio Windows uma vez por semana (só arquivos temporários; não mexe na Lixeira nem em Downloads).'
        Reg = @(
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' '01' 1 'DWord' 0
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' '2048' 7 'DWord' $null
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' '04' 1 'DWord' $null
        )
        Test = $null; Apply = $null; Revert = $null
    },

    # ================================================================ Privacidade e anúncios
    [pscustomobject]@{
        Id = 'telemetry'; Group = 'Privacidade e anúncios'; Recommended = $true; Restart = ''
        Name = 'Telemetria no mínimo'
        Short = 'Menos dados enviados à Microsoft e menos serviço rodando.'
        Desc = 'Reduz a coleta de dados de diagnóstico ao mínimo permitido e desliga o serviço "Experiências do Usuário Conectado e Telemetria". O Windows Update continua normal.'
        Reg = @(
            New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0 'DWord' $null
            New-RegItem 'HKLM:\SYSTEM\CurrentControlSet\Services\DiagTrack' 'Start' 4 'DWord' 2 -OnlyIfExists
            New-RegItem 'HKLM:\SYSTEM\CurrentControlSet\Services\dmwappushservice' 'Start' 4 'DWord' 3 -OnlyIfExists
        )
        Test = $null
        Apply = { foreach ($s in 'DiagTrack', 'dmwappushservice') { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue } }
        Revert = { Start-Service -Name 'DiagTrack' -ErrorAction SilentlyContinue }
    },
    [pscustomobject]@{
        Id = 'ads_off'; Group = 'Privacidade e anúncios'; Recommended = $true; Restart = ''
        Name = 'Sem anúncios, dicas e apps instalados sozinhos'
        Short = 'Para as sugestões no Iniciar e a instalação de apps promovidos.'
        Desc = 'Desliga o ID de anúncio, as "sugestões" no Iniciar e nas Configurações, as dicas do Windows e a instalação automática de apps promovidos (tipo joguinhos que aparecem do nada).'
        Reg = @(
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338389Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353694Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-353696Enabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SilentInstalledAppsEnabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SoftLandingEnabled' 0 'DWord' 1
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0 'DWord' 1
        )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'bing_off'; Group = 'Privacidade e anúncios'; Recommended = $true; Restart = 'explorer'
        Name = 'Busca do Iniciar sem Bing'
        Short = 'A busca do Iniciar procura só no seu PC, mais rápida.'
        Desc = 'A pesquisa do menu Iniciar para de mandar o que você digita para o Bing e mostra só programas, arquivos e configurações. Vale depois de reiniciar o Explorer (em Ferramentas).'
        Reg = @(
            New-RegItem 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1 'DWord' $null
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0 'DWord' $null
        )
        Test = $null; Apply = $null; Revert = $null
    },
    [pscustomobject]@{
        Id = 'widgets_off'; Group = 'Privacidade e anúncios'; Recommended = $true; Restart = 'explorer'
        Name = 'Desligar Widgets e notícias'
        Short = 'Some o painel de notícias e o processo que fica rodando.'
        Desc = 'Remove o painel de Widgets/notícias da barra de tarefas, que mantém um processo do Edge WebView aberto o tempo todo.'
        Reg = @(
            New-RegItem 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 'DWord' $null
            New-RegItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Feeds' 'ShellFeedsTaskbarViewMode' 2 'DWord' 0 -OnlyIfExists
        )
        Test = $null; Apply = $null; Revert = $null
    }
)

$Global:HubTweakGroups = @('Jogos', 'Desempenho', 'Espaço em disco', 'Privacidade e anúncios')

function Get-HubTweak([string]$Id) { return ($Global:HubTweaks | Where-Object { $_.Id -eq $Id } | Select-Object -First 1) }

function Test-HubTweak($Tweak) {
    $ok = $true
    foreach ($r in @($Tweak.Reg)) {
        if (-not $r) { continue }
        if ($r.OnlyIfExists -and -not (Test-Path -LiteralPath $r.Path)) { continue }
        $v = Get-RegValue $r.Path $r.Name
        if ($null -eq $v -or ("$v" -ne "$($r.Value)")) { $ok = $false; break }
    }
    if ($ok -and $Tweak.Test) {
        try { $ok = [bool](& $Tweak.Test) } catch { $ok = $false }
    }
    return $ok
}

function Enable-HubTweak($Tweak) {
    foreach ($r in @($Tweak.Reg)) { if ($r) { Set-RegTracked $Tweak.Id $r } }
    if ($Tweak.Apply) { & $Tweak.Apply }
    Set-TweakData $Tweak.Id 'applied' $true   # marca para a desinstalação saber o que desfazer
    Write-HubLog ('Aplicado: {0}' -f $Tweak.Name)
}

function Disable-HubTweak($Tweak) {
    if ($Tweak.Reg) { Restore-RegTracked $Tweak }
    if ($Tweak.Revert) { & $Tweak.Revert }
    Save-HubBackup @(Get-HubBackup | Where-Object { -not ($_.Kind -eq 'data' -and $_.Tweak -eq $Tweak.Id -and $_.Name -eq 'applied') })
    Write-HubLog ('Desfeito: {0}' -f $Tweak.Name)
}

function Get-RestartText([string]$Restart) {
    switch ($Restart) {
        'pc'       { return 'Reiniciar o PC' }
        'logoff'   { return 'Sair e entrar' }
        'explorer' { return 'Reiniciar o Explorer' }
        default    { return '' }
    }
}
