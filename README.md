# PC Hub

Programa para Windows 10/11 que limpa cache e temporários, aplica otimizações com um clique (todas reversíveis) e mostra a temperatura da CPU e da placa de vídeo em tempo real. Feito em PowerShell + WPF: não precisa instalar nada além do que o Windows já tem.

Ele se atualiza sozinho: toda mudança publicada neste repositório chega no PC na próxima vez que o app abre (ou por um aviso no topo, se ele já estiver aberto).

## Instalar

Abra o **PowerShell** (menu Iniciar → digite `powershell` → Enter) e cole:

```powershell
irm https://raw.githubusercontent.com/mlucasoliv/pc-hub/main/install.ps1 | iex
```

Isso instala em `%LOCALAPPDATA%\PCHub` como um programa normal: gera o `PCHub.exe` (com ícone próprio, sem janela do PowerShell), cria o atalho **PC Hub** na Área de Trabalho e no menu Iniciar (dá para fixar na barra de tarefas) e registra em **Configurações › Aplicativos**, de onde também dá para desinstalar. O Windows pede permissão de administrador ao abrir, porque o app limpa pastas do sistema e aplica ajustes.

## O que tem

| Aba | O que faz |
| --- | --- |
| **Painel** | Temperatura, uso e consumo da CPU e da GPU com gráfico dos últimos 2 minutos; RAM e disco; verificação de saúde (velocidade da RAM/D.O.C.P, Resizable BAR, HAGS, TRIM, Hz do monitor...) e o botão **Otimização rápida**. |
| **Limpeza** | Analisa e limpa temporários, cache do Windows Update, navegadores, Discord/Steam/Spotify/Epic, instaladores antigos de driver, dumps, shaders, Lixeira e WinSxS. |
| **Otimizações** | Interruptores para cada ajuste, com o que ele faz e se precisa reiniciar. |
| **Inicialização** | Liga e desliga programas que abrem com o Windows (igual ao Gerenciador de Tarefas). |
| **Desinstalar** | Lista programas e jogos (inclusive da Steam), roda o desinstalador e depois procura as sobras: pasta de instalação, AppData, LocalLow, ProgramData, saves, atalhos, cache de shaders da Steam e chaves de registro. |
| **Ferramentas** | Ponto de restauração, SFC, DISM, TRIM, DNS, reiniciar Explorer, atualizar programas (winget), atalhos úteis e o log. |
| **Atualização** | Versão instalada, histórico de versões e preferências. |

## Segurança

- **Limpeza**: apaga só o conteúdo das pastas listadas, nunca segue atalhos/junções, pula arquivos em uso e, nas pastas temporárias, só apaga o que tem mais de 24 horas. Não mexe em documentos, fotos, jogos, senhas, histórico ou Downloads.
- **Ajustes**: antes de mudar o registro, o valor original vai para `%LOCALAPPDATA%\PCHub\data\backup.json`; desligar o interruptor devolve exatamente o que estava antes. Antes da primeira mudança de cada sessão é criado um ponto de restauração do Windows.
- **Desinstalador**: só conta como sobra o que tem exatamente o nome do programa (ou fica dentro da pasta da editora com esse nome). Nomes genéricos e nomes usados por outro programa instalado ficam de fora, e pastas do sistema ou de outros programas nunca entram. Pastas vão para a **Lixeira**; chaves de registro são exportadas para `data\backups` antes de apagar. Saves vêm desmarcados, e se o programa ainda aparece como instalado (desinstalação cancelada), nada vem marcado.
- **Ficou de fora de propósito**: limpar Prefetch (deixa os programas abrindo mais devagar), apagar logs de eventos, desligar o Windows Defender ou a integridade de memória sozinho, "tweaks" de rede que não têm efeito real.

## Temperatura da CPU

O Windows não lê a temperatura de processadores Ryzen sem um driver. Na aba Ferramentas (ou no cartão da CPU), **Instalar sensor** instala o driver assinado [PawnIO](https://pawnio.eu) pelo winget e baixa a biblioteca do [LibreHardwareMonitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor) do GitHub oficial. Alguns anti-cheats muito rígidos implicam com drivers de hardware; se algum jogo reclamar, use **Remover**.

A temperatura da placa de vídeo vem do `nvidia-smi`, que já vem com o driver da NVIDIA.

## Como as atualizações funcionam

1. Uma mudança é enviada para a branch `main` deste repositório.
2. O GitHub Actions roda os testes num Windows de verdade (`tests/Validate.ps1`): sintaxe, interface, limpeza numa pasta de teste, aplicar e desfazer cada ajuste.
3. No PC, o atalho abre o `Launcher.ps1`, que compara o commit instalado com o último do GitHub e baixa a versão nova antes de abrir a janela.

## Desinstalar o PC Hub

Em **Configurações › Aplicativos › PC Hub › Desinstalar** (ou no botão da aba Atualização). Ele pergunta se você quer desfazer as otimizações e remover o driver do sensor, e depois apaga a pasta, os atalhos e a entrada.

## Estrutura

```
install.ps1          instalador de uma linha (só ASCII)
app/HubLauncher.cs   código do PCHub.exe (compilado no próprio PC na instalação)
app/Launcher.ps1     pede admin, atualiza e abre (roda dentro do PCHub.exe)
app/Setup.ps1        PCHub.exe, atalhos, Configurações > Aplicativos, desinstalação do PC Hub
app/Uninstaller.ps1  desinstalador completo de programas e busca de sobras
app/PCHub.ps1        janela e lógica da interface
app/UI.xaml          layout (WPF)
app/Core.ps1         log, registro com backup, atualização, ponto de restauração
app/System.ps1       sensores, saúde do sistema, inicialização
app/Cleanup.ps1      categorias de limpeza
app/Tweaks.ps1       ajustes
app/Native.cs        CPU/RAM, limpeza segura de pastas, barra de título escura
tests/Validate.ps1   testes que rodam no GitHub Actions
```
