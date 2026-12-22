# WinTunex 2.0 (alpha) — Rust + egui

© 2026 Richard Cabanêz — Todos os direitos reservados. Uso sujeito a `LICENCA.txt`.

App nativo (`WinTunex.exe`, ~único arquivo) para Windows 10/11 x64. **Fase 1 híbrida**:

| Página | Implementação |
|---|---|
| Início (monitor CPU/RAM/discos) | Rust |
| Analisador de espaço (scan paralelo, treemap por tipo, Lixeira em lote) | Rust |
| Limpeza (analisa antes, simulação, logs) | Rust |
| Ferramentas avançadas (Gaming, Ajustes, Memória, Discos/SSD, GPU, Inicialização, Histórico, Automação) | PowerShell 1.10.1 embutido, aberto sob demanda |
| Sobre e licença | Rust + PowerShell (licença RSA) |

O pacote PowerShell é embutido no .exe (`ps/`) e extraído em `%LOCALAPPDATA%\WinTunex\ps-<hash>`.
Migração para Rust é gradual: cada página migrada deixa de abrir o PowerShell.

## Gerar o .exe (GitHub Actions)

1. Crie um repositório **PRIVADO** (nunca público: o pacote `ps/` contém o produto inteiro).
2. `git init && git add . && git commit -m "WinTunex 2.0 alpha" && git branch -M main`
3. `git remote add origin <url-do-repo-privado> && git push -u origin main`
4. Aba **Actions → build → Run workflow** (ou qualquer push em `main`).
5. Ao terminar: **Artifacts → WinTunex-windows-x64** → `WinTunex.exe` + `WinTunex.exe.sha256`.
6. Release: `git tag v2.0.0-alpha.1 && git push --tags` cria um *draft release* com o exe.

Build local (Windows, Rust stable + MSVC): `cargo build --release --locked -p wintunex` → `target\release\wintunex.exe`.
Testes: `cargo test --workspace --locked`.

## Não colocar no repositório / no zip de clientes

`license-private.xml`, `WinTunex-Emissor`, `*.lic`, `entregas.csv`, `license.pub.xml` (o `.gitignore` já cobre os 3 primeiros padrões).
Para edição corporativa/licenciada, coloque `license.pub.xml`, `license.lic` e `policy.json` **ao lado do .exe** ao distribuir; o app os copia para o pacote PowerShell extraído.
Sem `license.pub.xml`, o build é de desenvolvimento (sem restrições) — não entregar direto a clientes.

## Divulgação: SmartScreen / Defender

Um .exe sem assinatura de código mostra "Windows protegeu o computador" (SmartScreen) e pode ter falso-positivo no Defender
(manifesto `requireAdministrator` + PowerShell embutido). Mitigação real: **assinatura de código**
(Azure Trusted Signing ou certificado OV/EV) e distribuir o hash SHA-256. Sem assinatura, instrua "Mais informações → Executar assim mesmo".

## Limites conhecidos (alpha)

- Nunca compilado/executado em Windows pelo ambiente de desenvolvimento: o primeiro build real vem do Actions. Se falhar, envie o log.
- UI validada em Linux (GL por software) e em testes headless; não em GPU Windows. Se o wgpu falhar em GPU antiga/Área de Trabalho Remota, reporte o modelo.
- Sem leitura direta da MFT: o scan usa `FindFirstFileEx` paralelo. Velocidade real em NTFS é desconhecida até medir (o card de resumo mostra tempo, arquivos/s, threads e tipo de disco).
- Validação de licença RSA ainda no PowerShell. `policy.json` (`readOnly`, `blockedTweaks`: `sa_recycle`, `cleanup`) é lido também pelo Rust.
- Sem telemetria. Lixeira: somente "Enviar para a Lixeira" (reversível), discos fixos, recusa pontos de reparse e pastas de sistema.

## Próximas fases

1. Licença RSA em Rust. 2. Health score + monitor completo. 3. Scanner MFT com autoverificação e fallback. 4. Gaming/Ajustes/Memória. 5. Assinatura de código.
