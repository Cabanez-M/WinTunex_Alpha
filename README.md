# WinTunex 2.0 Alpha

> Aplicativo nativo para Windows 10/11 com monitoramento, análise de armazenamento e ferramentas de manutenção.

![Status](https://img.shields.io/badge/status-alpha-orange)
![Plataforma](https://img.shields.io/badge/plataforma-Windows%2010%2F11-blue)
![Rust](https://img.shields.io/badge/Rust-2021-orange)
![Licença](https://img.shields.io/badge/uso-reservado-red)

## Visão geral

O WinTunex combina uma interface moderna em Rust com módulos PowerShell embutidos durante a migração gradual do aplicativo para uma arquitetura totalmente nativa.

O projeto foi criado para reunir diagnóstico e manutenção em uma única aplicação:

- Monitoramento de CPU, memória e discos
- Análise paralela de armazenamento
- Mapas de espaço por tipo de arquivo
- Limpeza segura com confirmação e logs
- Ferramentas avançadas de sistema
- Histórico de atividades e automação
- Licenciamento corporativo para distribuições controladas

## Tecnologias

| Área | Tecnologia |
|---|---|
| Interface | Rust, egui / eframe |
| Núcleo | Rust, Rayon, Sysinfo |
| Plataforma | Windows APIs / Win32 |
| Ferramentas avançadas | PowerShell |
| Empacotamento | GitHub Actions |

## Estrutura

```text
crates/
├── app/    Interface, integração com Windows e carregamento do PowerShell
└── core/   Scanner, limpeza, políticas, análise e monitoramento

ps/         Scripts, módulos e ferramentas PowerShell embutidos
assets/     Ícones e recursos visuais
```

## Principais recursos

- Monitor de recursos em tempo real
- Scanner paralelo de diretórios e discos
- Relatório de espaço por categoria de arquivo
- Limpeza da Lixeira em lote e de forma reversível
- Proteções contra reparse points e diretórios críticos
- Ferramentas de Gaming, ajustes, memória, discos, GPU e inicialização
- Pacote PowerShell extraído localmente com controle de versão

## Início rápido

### Pré-requisitos

- Windows 10/11 x64
- Rust stable
- MSVC Build Tools

### Compilar

```powershell
cargo test --workspace --locked
cargo build --release --locked -p wintunex
```

O executável será gerado em:

```text
target\release\wintunex.exe
```

## Distribuição

Antes de distribuir uma versão:

1. Gere o executável em modo release.
2. Calcule o checksum SHA-256.
3. Assine o executável, quando disponível.
4. Mantenha licenças privadas fora do repositório.
5. Informe ao usuário que o SmartScreen pode exigir confirmação em binários sem assinatura.

Exemplo:

```powershell
Get-FileHash target\release\wintunex.exe -Algorithm SHA256
```

Arquivos privados não devem ser versionados: `license-private.xml`, `WinTunex-Emissor/`, `*.lic`, `entregas.csv`, `license.pub.xml` e `policy.json`.

## Status atual

O projeto está em fase alpha. Algumas funcionalidades continuam implementadas em PowerShell enquanto migram para o núcleo Rust.

### Limitações conhecidas

- O build completo precisa ser validado em Windows real
- A análise não usa leitura direta da MFT
- A validação de licença ainda passa pelo PowerShell
- Executáveis sem assinatura podem gerar alertas no Windows
- Ainda não há telemetria

## Próximos passos

- Migrar a licença RSA para Rust
- Ampliar o health score e o monitoramento
- Implementar scanner MFT com fallback
- Migrar as ferramentas avançadas para Rust
- Adicionar assinatura de código oficial

## Licença

© 2026 Richard Cabanêz. Todos os direitos reservados.

O uso do código e dos binários está sujeito aos termos de `LICENCA.txt` e `LICENSE`.
