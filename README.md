# PC Hub

Programa para Windows 10/11 que limpa cache e temporários, aplica otimizações com um clique (todas reversíveis) e mostra a temperatura da CPU e da placa de vídeo em tempo real. Feito em PowerShell + WPF: não precisa instalar nada além do que o Windows já tem.

Ele se atualiza sozinho: toda mudança publicada neste repositório chega no PC na próxima vez que o app abre (ou por um aviso no topo, se ele já estiver aberto).

## Instalar

Abra o **PowerShell** (menu Iniciar → digite `powershell` → Enter) e cole:

```powershell
irm https://raw.githubusercontent.com/mlucasoliv/pc-hub/main/install.ps1 | iex
```

Isso instala em `%LOCALAPPDATA%\PCHub`, cria o atalho **PC Hub** na Área de Trabalho e no menu Iniciar e abre o programa (o Windows pede permissão de administrador, que ele precisa para limpar pastas do sistema e aplicar ajustes).

## O que tem

| Aba | O que faz |
| --- | --- |
| **Painel** | Temperatura, uso e consumo da CPU e da GPU com gráfico dos últimos 2 minutos; RAM e disco; verificação de saúde (velocidade da RAM/D.O.C.P, Resizable BAR, HAGS, TRIM, Hz do monitor...) e o botão **Otimização rápida**. |
| **Limpeza** | Analisa e limpa temporários, cache do Windows Update, navegadores, Discord/Steam/Spotify/Epic, instaladores antigos de driver, dumps, shaders, Lixeira e WinSxS. |
| **Otimizações** | Interruptores para cada ajuste, com o que ele faz e se precisa reiniciar. |
| **Inicialização** | Liga e desliga programas que abrem com o Windows (igual ao Gerenciador de Tarefas). |
| **Ferramentas** | Ponto de restauração, SFC, DISM, TRIM, DNS, reiniciar Explorer, atualizar programas (winget), atalhos úteis e o log. |
| **Atualização** | Versão instalada, histórico de versões e preferências. |

## Segurança

- **Limpeza**: apaga só o conteúdo das pastas listadas, nunca segue atalhos/junções, pula arquivos em uso e, nas pastas temporárias, só apaga o que tem mais de 24 horas. Não mexe em documentos, fotos, jogos, senhas, histórico ou Downloads.
- **Ajustes**: antes de mudar o registro, o valor original vai para `%LOCALAPPDATA%\PCHub\data\backup.json`; desligar o interruptor devolve exatamente o que estava antes. Antes da primeira mudança de cada sessão é criado um ponto de restauração do Windows.
- **Ficou de fora de propósito**: limpar Prefetch (deixa os programas abrindo mais devagar), apagar logs de eventos, desligar o Windows Defender ou a integridade de memória sozinho, "tweaks" de rede que não têm efeito real.

## Temperatura da CPU

O Windows não lê a temperatura de processadores Ryzen sem um driver. Na aba Ferramentas (ou no cartão da CPU), **Instalar sensor** instala o driver assinado [PawnIO](https://pawnio.eu) pelo winget e baixa a biblioteca do [LibreHardwareMonitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor) do GitHub oficial. Alguns anti-cheats muito rígidos implicam com drivers de hardware; se algum jogo reclamar, use **Remover**.

A temperatura da placa de vídeo vem do `nvidia-smi`, que já vem com o driver da NVIDIA.

## Como as atualizações funcionam

1. Uma mudança é enviada para a branch `main` deste repositório.
2. O GitHub Actions roda os testes num Windows de verdade (`tests/Validate.ps1`): sintaxe, interface, limpeza numa pasta de teste, aplicar e desfazer cada ajuste.
3. No PC, o atalho abre o `Launcher.ps1`, que compara o commit instalado com o último do GitHub e baixa a versão nova antes de abrir a janela.

## Desinstalar

1. Na aba Otimizações, desligue os ajustes que quiser desfazer (eles ficam como estão se você só apagar o programa).
2. Se instalou o sensor, clique em **Remover** em Ferramentas.
3. No PowerShell:

```powershell
Remove-Item "$env:LOCALAPPDATA\PCHub" -Recurse -Force; Remove-Item "$([Environment]::GetFolderPath('Desktop'))\PC Hub.lnk", "$([Environment]::GetFolderPath('Programs'))\PC Hub.lnk" -ErrorAction SilentlyContinue
```

## Estrutura

```
install.ps1          instalador de uma linha (só ASCII)
app/Launcher.ps1     pede admin, atualiza e abre
app/PCHub.ps1        janela e lógica da interface
app/UI.xaml          layout (WPF)
app/Core.ps1         log, registro com backup, atualização, ponto de restauração
app/System.ps1       sensores, saúde do sistema, inicialização
app/Cleanup.ps1      categorias de limpeza
app/Tweaks.ps1       ajustes
app/Native.cs        CPU/RAM, limpeza segura de pastas, barra de título escura
tests/Validate.ps1   testes que rodam no GitHub Actions
```
