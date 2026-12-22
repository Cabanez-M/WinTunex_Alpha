# WinTunex 1.10.1 — Edição Corporativa

**© 2026 Richard Cabanêz. Todos os direitos reservados.** Criado e de propriedade de Richard Cabanêz. Uso conforme `LICENCA.txt`.

Otimização, manutenção e monitoramento do Windows 10/11 em PowerShell 5.1 + WPF (mesmo modelo do WinForge: janela, menu de texto, módulos, agente na bandeja), com foco em **reversão total**, **perfis**, **monitor em tempo real** e **jogos/GPU**. Não roda nada em segundo plano sem você pedir.

## Como usar
1. Extraia a **pasta inteira** (de preferência em `C:\Program Files\WinTunex`).
2. Abra `WinTunex.cmd` e clique **Sim** no aviso do Windows (Administrador).
3. Marque **Modo simulação** (canto superior direito) para ver os comandos sem alterar nada.
4. Clique em **Otimizar agora** ou aplique um perfil em **Perfis**. Para voltar: **Histórico e desfazer → Desfazer tudo**.

Se algo não abrir: `WinTunex-Diagnostico.cmd`. Para testadores: leia `LEIAME-TESTE.txt`.

## Correções da 1.10.1 (Analisador de espaço)

- **"Limpar" só aparece onde a Limpeza realmente apaga.** Antes, `C:\Windows\ServiceProfiles\LocalService\AppData\Local\Temp` era tratada como "Temporários do usuário" e o botão não removia nada. Agora o botão só existe se o alvo da Limpeza cobre aquela pasta; as demais viram "revisar", com explicação.
- **`C:\Windows\LiveKernelReports`** (dumps de watchdog/GPU) passou a fazer parte de "Relatórios de erro e dumps". Exige Administrador para apagar.
- **O log da Limpeza explica o resultado:** quantos arquivos foram preservados por terem mudado nas últimas 24 h, quantos estavam em uso/sem permissão (com dica de executar como Administrador) ou "nada para remover".
- **O aviso "mapa desatualizado" só aparece se algo foi removido** (e não em simulação).
- **O card de resumo mostra a nota da leitura** (nativa validada ou modo padrão).

## Novidades da 1.10: Analisador de espaço mais rápido e mais fácil
- **Varredura bem mais rápida**: lê várias pastas ao mesmo tempo e usa a leitura nativa do Windows (sem criar um objeto por arquivo). A leitura nativa se **valida sozinha** contra a leitura padrão no começo de cada análise e, se divergir, é desligada (o log e o resumo dizem qual foi usada, quantas threads e quantos arquivos por segundo). Em **HDD** a leitura é feita em uma thread só (várias deixariam mais lento). A criação da análise e a detecção do tipo de disco acontecem fora da janela, então ela não trava ao clicar.
- **Mapa colorido com pastas dentro de pastas** (estilo WinDirStat/WizTree): você vê o peso de tudo de uma vez, sem entrar pasta por pasta. Arquivos são coloridos por **tipo** (vídeos, imagens, áudio, documentos, compactados, programas, discos virtuais/ISOs, dados de jogos, desenvolvimento, temporários/logs, outros); a borda da pasta mostra o conselho (verde = limpeza segura, amarela = revisar, cinza = não mexer). Clique para entrar; passe o mouse para detalhes. O mapa é redesenhado ao redimensionar a janela sem travar.
- **Card "Por tipo de arquivo"** (quanto ocupam vídeos, jogos, compactados etc. na análise inteira).
- **Andamento ao vivo** durante a análise (arquivos, tamanho, pastas, pasta atual e barra de progresso em unidades inteiras).
- **Atalhos de análise rápida**: Meu usuário, Downloads, Área de Trabalho, Documentos e AppData (segundos, em vez de minutos).
- **Seleção múltipla**: marque vários itens (caixas à esquerda) e use *Enviar selecionados para a Lixeira* (uma confirmação só; itens dentro de pasta também marcada não são contados duas vezes; cada item passa pelas mesmas salvaguardas). O mapa **se atualiza na hora**, sem reanalisar, quando itens vão para a Lixeira. O Windows pode mostrar uma janela de progresso por item (é o que garante que algo grande demais para a Lixeira seja perguntado, e não apagado direto).
- Console: `-Action Storage` agora também mostra "Por tipo de arquivo" e a velocidade da leitura.
- Limite honesto: a leitura **direta da tabela do NTFS (MFT)**, que deixa alguns programas quase instantâneos, **não está** nesta versão (exige administrador e não pôde ser validada aqui); se a leitura paralela ainda for lenta no seu PC, é o próximo passo.

## Novidades da 1.9: Analisador de espaço (o que mais ocupa o disco)
Página **Analisador de espaço** (ou `WinTunex-Console.cmd -Action Storage [-Name C:\ou\pasta] [-Json]`, ou item **A** do menu de texto). **Só leitura**:
- **Mapa em blocos** (treemap) das pastas e arquivos que mais ocupam espaço; clique em uma pasta para entrar, use *Subir* ou o caminho no topo. Abaixo, a lista dos maiores itens da pasta atual e os **25 maiores arquivos** da análise inteira.
- **O que é cada coisa**: itens conhecidos (WinSxS, Windows.old, hiberfil.sys, pagefile, cache do Windows Update, temporários, caches de shaders/navegadores, jogos da Steam/Epic, node_modules, discos virtuais WSL/Docker, Downloads, OneDrive…) vêm com uma etiqueta (**limpeza segura**, **revisar você mesmo**, **não mexer**) e a forma correta de liberar espaço.
- **"Dá para liberar com segurança"**: soma o que a *Limpeza* do WinTunex cobre e já oferece o botão *Limpar* (com confirmação, simulação e registro).
- **Única exclusão: "Lixeira"** (reversível): pede confirmação, respeita *Modo simulação* e o `journal`, recusa pastas do sistema/Programas/perfil/AppData, atalhos e junções, unidades removíveis ou de rede (lá a exclusão seria definitiva). Política da empresa: bloqueie com o id `sa_recycle` em `blockedTweaks`.
- Varredura em C# (rápida), com prioridade baixa e cancelável. **Não segue atalhos/junções** (não conta duas vezes), **não conta arquivos só na nuvem** (OneDrive "somente online") e lista quantos itens não pôde ler (rode como Administrador para ler mais).
- Limites honestos: tamanhos são os **lógicos** dos arquivos (como em *Propriedades*); o Explorer pode mostrar "tamanho em disco" diferente, e o **WinSxS aparece maior que o real** (links físicos). Numa unidade inteira, pontos de restauração, arquivos protegidos e metadados do NTFS aparecem como "não alcançado". O mapa guarda até 6 níveis e as 30 maiores entradas por pasta (o resto vira "outros N itens"); em pastas mais profundas há o botão *Analisar esta pasta*. Depois de apagar algo, reanalise para atualizar o mapa.

## Novidades da 1.8: nota de saúde medida, graduada e explicada
- **Antes**: a nota era 100 − 6 por item em "atenção" − 15 por item "ruim", com poucos itens; quase todo PC caía em 94 (só o "reinício pendente") e a otimização não tinha como mudar isso.
- **Agora**: cada item desconta pontos por uma **curva contínua sobre a medição real**, e a tela Início mostra **"Por que esta nota"** com cada ponto descontado e o motivo medido. Itens que não puderam ser lidos **não contam** (aparecem como "não medidos").
- Itens e descontos máximos: espaço livre no disco do Windows (20, pelo maior entre % e GB livres); **cada disco físico** (SMART: desgaste, temperatura e erros não corrigidos, mais o status do Windows; até 30); **pressão de RAM** real (o cache "em espera" conta como disponível; 12); tempo desde o último boot completo (6); **reinício pendente com o motivo** (5); Defender (25: proteção desligada ou definições antigas); **firewall** (10); programas na inicialização (8); ponto de restauração (2); estabilidade GPU/hardware em 7 dias por tipo de evento (25); **atualizações do Windows** pela data da última correção (8).
- A nota mede **saúde e manutenção do Windows**. Ela **não mede nem promete FPS**: para isso use CapFrameX/PresentMon.
- **Histórico de otimizações** (só execuções reais): o Início mostra "primeira nota registrada → agora" e o que mudou item a item; se a nota não mudou, explica quais itens ainda descontam e que a otimização não atua neles. Antes, a segunda execução sobrescrevia a primeira e mostrava "94 → 94".
- Relatório HTML/JSON e `-Action Check` (com `-Json`) trazem o detalhamento.
- Limite honesto: a calibração das curvas é nossa (limiares conservadores) e ainda não foi comparada com muitos PCs reais; envie as notas e o "Por que esta nota" de PCs diferentes para ajustarmos.

## Novidades da 1.7: novo visual AMOLED
- Visual **AMOLED** (fundo #000000, ciano #38BDF8) em toda a janela, com logo hexagonal e **dois temas** no cabeçalho: **Futurístico** (brilhos, linha neon, animações curtas) e **Clean** (sem brilhos nem animações; mais leve). A escolha é lembrada.
- Página **Gaming Runtime** refeita no layout do modelo MAXFPS: cartões de telemetria, **Limite de FPS** (Monitor Exact / VRR Hybrid / Uncapped, calculados pela taxa do seu monitor), **Ajuste de CPU**, chaves de onde aplicar, botão **APLICAR** / **Desfazer** e aviso (toast).
- Só o que é real aparece como número: taxa do monitor, limite do driver e CPU. **FPS, 1% low e frametime mostram "—"**: medir exige CapFrameX ou PresentMon; o WinTunex não inventa valores.
- **CPU Level 1** (núcleos sempre ativos + boost agressivo, na tomada) é aplicado de verdade e é reversível. **Levels 2, 3 e 4** (Curve Optimizer, PBO, C-States, PL1/PL2, Vcore, LLC) ficam **travados** com o motivo: dependem de Ryzen Master/Intel XTU/BIOS e de validação de estabilidade que o WinTunex não consegue fazer. O Level 4 (risco de dano) não é oferecido.
- **Fortnite**: se instalado e fechado, grava só `FrameRateLimit` (com cópia do original e sem travar o arquivo como somente leitura). Warzone, Apex e PUBG não são alterados.
- Política da empresa: ids novos `gr_fps_cap` e `gr_cpu_level1` em `blockedTweaks`.

## Novidades da 1.6: Gaming Runtime (FPS e estabilidade de frametime)
Página **Gaming Runtime** (ou `WinTunex-Console.cmd -Action Game`, `-Action GameChecks`). Tudo com simulação, journal e política da empresa; nada fica sem desfazer.
- **Preparar para jogar**: perfil Games + limpeza do cache regenerável do Discord, Steam e Epic (só launcher fechado, ou fechado por você com confirmação; login, jogos e saves nunca são tocados).
- **Checklist de prontidão**: CPU/X3D, RAM, **pagefile** (aviso se não existir; o WinTunex nunca o desativa), VBS/HVCI, HAGS por geração de GPU, **flags perigosas do BCD** (`useplatformclock`, `disabledynamictick`, `testsigning`... com o comando para remover), RAM dos launchers e **limite de FPS ideal** (taxa do monitor − 3).
- **Ajustes novos** (página Ajustes): resolução de timer global (Win11), modelo flip do DXGI (preserva as outras chaves do mesmo valor do registro), divisão de CPU 0x26 / 0x2A (exclusivos), **modo MSI da GPU**, e **VBS/HVCI desligados** (risco *Avançado*, opt-in, com aviso de WSL2/Hyper-V/Sandbox/Docker e cópia do BCD).
- **Proteção de CPU Ryzen 9 X3D (dois CCDs)**: o WinTunex não desliga o Xbox Game Bar nem o estacionamento de núcleos nesses processadores (o driver 3D V-Cache depende deles).
- **Launchers leves**: atalhos "Steam (leve)" e "Discord (leve)" (os originais não mudam; desfazer = apagar o atalho) e limite de FPS da interface do Epic via bloco delimitado no Engine.ini.
- **Opcionais com custo**: exclusões do Defender só para pastas de jogos detectadas (desfazer remove só as que o WinTunex adicionou) e **vigia de standby** em jogo (RAM ≤ 16 GB, livre < 2 GB, jogo aberto, a cada 5 min no máximo; roda no monitor da bandeja).
- Nunca grava `useplatformclock`, `disabledynamictick`, `testsigning` e similares (lista negra no código): causam stutter e são recusados por anti-cheats.
- Limites honestos: ganhos de FPS dependem de jogo e hardware e devem ser medidos (CapFrameX/PresentMon, LatencyMon, GPU-Z); BIOS (XMP/EXPO, Resizable BAR, CPPC) e DDU/NVCleanstall são manuais. Nada disto foi testado em Windows real ainda.

## Novidades da 1.5: mapa de setores e reparo pelo mapa
Em *Discos e SSD → Mapa de setores* (ou `WinTunex-Console.cmd -Action DiskMap -Name C [-Full]`):
- **Varredura de superfície somente leitura**: lê o volume em blocos de 1 MB, sem cache do Windows, e pinta um quadrado por faixa do disco: **Bom / Lento / Muito lento / Não leu**, ao vivo, com MB/s, blocos lidos, lentos e com erro. *Rápida* (amostra, poucos minutos) ou *Completa* (o volume inteiro). Passe o mouse num quadrado para ver a faixa.
- **Reparar pelo mapa** (`-Action DiskMapRepair -Name C`): (1) TRIM no SSD; (2) descobre quais arquivos ocupam as áreas ruins; (3) **reescreve cada arquivo no mesmo lugar com os mesmos bytes**, preservando datas e atributos, conferindo o hash e negando escrita a outros programas — o SSD renova as células fracas e o HD realoca setor fraco; (4) **relê só as áreas marcadas** e mostra quantas voltaram ao normal; (5) se sobrar área ilegível, **agenda o chkdsk /r** (o Windows passa a evitar esses setores). Gera a lista de arquivos danificados.
- Limites honestos: não recupera dado que já está ilegível, não conserta setor fisicamente morto nem desgaste, e não mexe em arquivos do Windows nem de Arquivos de Programas. Em SSD, o resultado logo após gravar pode vir do cache do próprio SSD: confirme rodando o mapa de novo mais tarde. Limite de 50 GB reescritos por reparo. Faça backup antes (o reparo grava no disco). Em modo simulação só mostra o que faria.
- Relatório do mapa em HTML e seção "Mapa de setores" no relatório de armazenamento.

## Novidades da 1.4: edição corporativa e proteção de autoria
- **Autoria**: nome, copyright e marca d'água em toda a interface, relatórios, pacote de suporte e cabeçalho de cada arquivo. Veja `LICENCA.txt`.
- **Licença assinada** (RSA-3072) e **período de avaliação**: sem licença, a cópia de teste vira somente simulação ao fim do prazo. Instale em *Sobre e licença → Instalar licença* (ou `-Action InstallLicense`).
- **Integridade**: `manifest.json` assinado detecta arquivo alterado ou injetado (*Sobre e licença → Verificar integridade*, ou `-Action Integrity`).
- **Política da empresa** (`policy.json`): bloqueia ajustes, comandos livres e downloads; modo somente leitura; trava ao detectar adulteração.
- **ID da cópia** em Sobre, relatórios e suporte (rastreia vazamentos).
- RAMMap só roda se a assinatura digital for da Microsoft.
- Guia para TI: `CORPORATIVO.md`.
- Atenção: cópias de desenvolvimento (sem `license.pub.xml`) rodam sem restrições; as travas valem para cópias geradas pelo emissor.

## Novidades da 1.3: saúde, velocidade e reparo de SSD/HD
Na página **Discos e SSD**:
- **Saúde e temperatura** (botão "Verificar saúde e temperatura"): para cada disco físico lê o status do Windows, os contadores SMART que o disco expõe (temperatura, desgaste do SSD, horas ligado, erros de leitura/escrita) e os eventos de disco/NTFS dos últimos 30 dias (blocos defeituosos, erro de controlador, reinícios do disco). Dá o veredito **Saudável / Atenção / Crítico** com os achados e o que fazer. Só lê; não altera nada. Discos em caixas USB costumam não expor SMART e aparecem como "Sem dados SMART".
- **Teste de velocidade** por volume: escrita e leitura sequenciais (blocos de 1 MB, sem cache do Windows) e acesso aleatório 4K (leitura e escrita, 4 s cada). Usa um arquivo temporário em `X:\WinTunex-bench` (1 GB no SSD, 256 MB no HDD) que é apagado ao final; o desgaste do SSD é desprezível. Compara com valores típicos para NVMe, SSD SATA e HDD e avisa quando algo está bem abaixo.
- **Relatório** HTML de armazenamento com a conclusão "precisa de atenção?", saúde de cada disco, último teste de velocidade e volumes.
- **Reparar** (por volume): `chkdsk /scan` (somente leitura) → `chkdsk /spotfix` se houver erro → se ainda restar erro, ou se for o disco do Windows, **agenda a verificação completa na reinicialização** (`fsutil dirty set`) → TRIM no SSD (e ativa o TRIM do Windows se estiver desligado) → reavalia a saúde. Pede confirmação, funciona em Modo simulação e registra tudo no histórico.
  **Limite honesto:** reparo corrige o sistema de arquivos e devolve o desempenho; ele **não recupera desgaste de SSD nem setores físicos ruins**. Se o disco estiver "Crítico", o certo é backup e troca. Por isso o botão avisa antes.
- Console: `-Action DiskHealth [-Json]` (sai com código 1 se houver disco crítico), `-Action DiskBench -Name C`, `-Action DiskRepair -Name D [-Schedule]`, `-Action DiskReport`.

## Novidades da 1.2
- **Limpeza de RAM igual ao RAMMap** (página Memória RAM, botão "Limpar RAM agora", item da bandeja e opção 6 do menu): executa as mesmas cinco operações do menu *Empty* do RAMMap, sem a checagem de "não é necessário": *Working sets*, *System Working Set*, *Modified Page List*, *Standby List* e *Priority 0 Standby List*. Você escolhe quais rodar; cada uma mostra o comando e o ganho de RAM livre. Também dá para usar o RAMMap oficial (`-Ew -Es -Em -Et -E0`).
  Efeito colateral real, igual ao do RAMMap: a lista modificada é gravada em disco e os programas abertos podem ficar 1 a 3 s mais lentos logo depois. Por isso a rotina automática (Otimizar agora, manutenção) continua só limpando quando a memória está apertada; a limpeza completa só roda quando você pede.
- **Discos e SSD**: identifica SSD/NVMe e HDD por volume. SSD recebe **TRIM** (`defrag /L`), que é a "otimização" correta e **não desfragmenta** (desfragmentar SSD só gasta escrita); HDD recebe desfragmentação (`defrag /O`). Mostra se o TRIM do Windows está ativo e permite ativá-lo.
- **Mais GPUs**: catálogo com 87 modelos em 11 famílias. NVIDIA RTX 50/40/30/20, GTX 16/10 (ex.: 2060, 3060, 3060 Ti, 3070, 4070, 4090); AMD RX 9000/7000/6000/5000, Polaris/Vega/Radeon VII (ex.: 5700 XT, 6600 XT, 6700 XT, 7900 XTX, 580); Intel Arc. O WinTunex reconhece a placa (inclusive versões Laptop/Max-Q), mostra a geração, orienta o HAGS (ligado nas RTX 40/50, desligado no RDNA 1, não suportado nas GCN) e aplica com um clique os ajustes recomendados para aquela geração. Placas fora do catálogo recebem as dicas gerais.
- Novos ajustes: **HAGS ligado** (exclusivo com HAGS desligado) e **Desligar Multiplane Overlay (MPO)**. Launcher: `nvidia-smi` (sensores da placa NVIDIA).
- **Pacote de suporte**: gera um `.zip` com sistema, GPU, discos, diário e logs (usuário e nome do PC ocultados) para você enviar a quem está dando suporte. GPU e jogos → "Pacote de suporte", ou `-Action Support`.

## O que tem
| Página | Função |
| --- | --- |
| Início | Medidor de saúde (0-100), Otimizar agora, RAM, disco, perfil ativo, perfis rápidos e verificações com atalho de correção |
| Monitor | CPU, RAM, GPU (carga + VRAM), disco, rede, temperatura ACPI, top processos, consumo do próprio WinTunex; gráfico de 60 s |
| Perfis | Games, Games estável (GPU), Trabalho, Economia, Padrão do Windows |
| Ajustes | 45 ajustes por categoria (Jogos, GPU e estabilidade, Energia, Desempenho, Visual, Privacidade, Atualizações, Rede), cada um com backup do original |
| Memória RAM | Limpeza estilo RAMMap (5 operações), standby leve e RAMMap oficial |
| Discos e SSD | Saúde/temperatura (SMART), teste de leitura/escrita, relatório, reparo, SSD/HDD por volume, TRIM, otimização por tipo |
| Limpeza | Análise de tamanho antes de apagar; temporários (padrão), cache do Windows Update, miniaturas, shaders, navegadores, lixeira (opcionais) |
| Inicialização | Liga/desliga itens (mesmo mecanismo do Gerenciador de Tarefas), reversível |
| GPU e jogos | Identificação e catálogo, HAGS, ajustes por geração, diagnóstico de crashes (TDR 4101, WHEA, Kernel-Power 41, BSOD) e recomendações |
| Launcher | Catálogo de comandos com o comando visível e saída ao vivo; sequência; CMD livre. Comandos pesados pedem confirmação |
| Histórico | Diário de tudo que foi feito; desfazer por ajuste ou tudo |
| Automação | Manutenção mensal agendada (só temporários), monitor na bandeja, relatórios HTML/JSON |

## Segurança
- Antes de mudar, grava o valor original (ou "não existia") em `%LOCALAPPDATA%\WinTunex\backups.json`.
- Ponto de restauração do Windows: opcional e só se a Proteção do Sistema já estiver ligada; o WinTunex nunca a liga.
- Modo simulação mostra os equivalentes `reg add`, `powercfg`, `defrag`, etc. sem executar.
- Planos de energia, DNS e HAGS são mutuamente exclusivos (aplicar um desfaz o outro).
- Não desliga Defender, UAC, Firewall nem SmartScreen. Não faz overclock/undervolt de GPU: clock, tensão e ventoinha ficam com o driver (NVIDIA App/Painel, Radeon Software).
- Ajustes de usuário (HKCU) valem para a conta que abriu o WinTunex.
- Ajustes "Moderado" têm o efeito colateral descrito no próprio cartão.

## Linha de comando
```
WinTunex-Console.cmd                              menu de texto
WinTunex-Console.cmd -Action Optimize [-Name baseline] [-DryRun]
WinTunex-Console.cmd -Action Check -Json          saúde (exit 1 se nota < 55)
WinTunex-Console.cmd -Action Profile -Name games_stable [-DryRun]
WinTunex-Console.cmd -Action Tweak -Name hags_off [-Undo]
WinTunex-Console.cmd -Action Revert               desfaz tudo
WinTunex-Console.cmd -Action Memory [-Full]       sem -Full: standby; com -Full: as 5 operações do RAMMap
WinTunex-Console.cmd -Action Disk [-DryRun]       TRIM no SSD, defrag no HDD
WinTunex-Console.cmd -Action DiskHealth [-Json]   saúde/temperatura (exit 1 se algum disco crítico)
WinTunex-Console.cmd -Action DiskBench -Name C    teste de velocidade do volume
WinTunex-Console.cmd -Action DiskRepair -Name D [-Schedule] [-DryRun]
WinTunex-Console.cmd -Action DiskReport           relatório HTML de armazenamento
WinTunex-Console.cmd -Action Gpu                  modelo reconhecido e dicas
WinTunex-Console.cmd -Action Support              pacote de suporte (.zip)
WinTunex-Console.cmd -Action Stability -Json      diagnóstico de GPU/hardware
WinTunex-Console.cmd -Action Report | Maintenance | Monitor
```

## Estrutura
`modules/` (Core, Tweaks, Profiles, Memory, GpuDb, Gpu, Disk, DiskHealth, Monitor, Startup, Health, Cleanup, Launcher, Reports, Schedule, Optimize) · `gui/MainWindow.xaml` (+ `MainWindow.basic.xaml` de reserva) · `WinTunex.Gui.ps1` (entrada) · `gui/Gui.Main.ps1` · `WinTunex.Console.ps1` · `WinTunex.Agent.ps1`. Para criar um ajuste novo, adicione uma entrada em `Get-PBTweakCatalog` (Tweaks.psm1). Para uma GPU nova, uma linha em `Get-PBGpuCatalog` (GpuDb.psm1).

## Solução de problemas
Se a janela não abrir ou algo falhar, abra `WinTunex-Diagnostico.cmd`: ele roda um teste interno (registro, energia, CIM, RAM, discos, GPU, monitor, XAML) com a tela visível e mostra qual item falhou. Erros de inicialização também ficam em `%LOCALAPPDATA%\WinTunex\startup.log`. Se a interface parecer pesada em PC muito antigo, desligue a chave "Animações".
