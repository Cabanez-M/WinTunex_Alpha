//! O que é cada pasta/arquivo e o que fazer. Portado do analisador em PowerShell.
//! O botão "Limpar" só existe se o alvo da Limpeza REALMENTE cobre a pasta (corrige o caso LocalService\Temp).

use crate::cleanup::Target;
use regex::Regex;
use std::sync::LazyLock;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Class {
    /// Há limpeza segura.
    Limpavel,
    /// Decisão sua.
    Revisar,
    NaoMexer,
    Info,
}

#[derive(Clone, Debug)]
pub struct Advice {
    pub label: &'static str,
    pub text: String,
    pub class: Class,
    /// Id do alvo da Limpeza que cobre o item.
    pub cleanup: Option<&'static str>,
    /// Existe um ajuste/ferramenta no PowerShell para isso.
    pub tool_hint: bool,
}

struct Rule {
    rx: Regex,
    label: &'static str,
    text: &'static str,
    class: Class,
    cleanup: Option<&'static str>,
    tool: bool,
}

fn r(rx: &str, label: &'static str, text: &'static str, class: Class, cleanup: Option<&'static str>, tool: bool) -> Rule {
    Rule { rx: Regex::new(&format!("(?i){}", rx)).expect("regex"), label, text, class, cleanup, tool }
}

static RULES: LazyLock<Vec<Rule>> = LazyLock::new(|| {
    use Class::*;
    vec![
        r(r"\\\$Recycle\.Bin(\\|$)", "Lixeira", "Itens já apagados que ainda ocupam espaço. Esvaziar libera tudo (não dá para recuperar depois).", Limpavel, Some("recycle"), false),
        r(r"\\System Volume Information(\\|$)", "Pontos de restauração", "Pontos de restauração e cópias de sombra do Windows. Não apague à mão; ajuste o limite em Proteção do Sistema.", NaoMexer, None, true),
        r(r"\\Windows\\WinSxS(\\|$)", "WinSxS (componentes do Windows)", "Não apague à mão. O tamanho aparece inflado porque usa links físicos (o real é menor). Para reduzir: DISM /Online /Cleanup-Image /StartComponentCleanup (Ferramentas > Launcher de comandos).", NaoMexer, None, true),
        r(r"\\Windows\\SoftwareDistribution\\Download(\\|$)", "Cache do Windows Update", "Pacotes já baixados; o Windows baixa de novo o que precisar.", Limpavel, Some("wu_cache"), false),
        r(r"\\Windows\\ServiceProfiles(\\|$)", "Dados de serviços do Windows", "Perfis das contas de serviço (LocalService/NetworkService); não é a sua pasta Temp. A Limpeza do WinTunex não mexe aqui: confira no Explorer o que ocupa espaço antes de qualquer ação.", Revisar, None, false),
        r(r"\\Windows\\(Minidump|LiveKernelReports)(\\|$)|\\CrashDumps(\\|$)|\\Microsoft\\Windows\\WER(\\|$)", "Relatórios de erro e dumps", "Registros de travamentos. Faça o diagnóstico de GPU antes, se tiver tela azul.", Limpavel, Some("crash"), false),
        r(r"\\Windows\\Temp(\\|$)", "Temporários do Windows", "Arquivos temporários; a limpeza ignora o que mudou nas últimas 24 h.", Limpavel, Some("win_temp"), false),
        r(r"\\AppData\\Local\\Temp(\\|$)", "Temporários do usuário", "Arquivos temporários de programas; a limpeza ignora o que mudou nas últimas 24 h.", Limpavel, Some("user_temp"), false),
        r(r"\\D3DSCache(\\|$)|\\NVIDIA\\(DXCache|GLCache)(\\|$)|\\AMD\\(DxCache|DxcCache|GLCache)(\\|$)", "Cache de shaders", "Recriado pelos jogos (a 1ª abertura de cada jogo fica mais lenta).", Limpavel, Some("shader"), false),
        r(r"\\(Google\\Chrome|Microsoft\\Edge)\\User Data\\[^\\]+\\(Cache|Code Cache|GPUCache)(\\|$)", "Cache do navegador", "Recriado conforme você navega. Feche o navegador antes.", Limpavel, Some("browser"), false),
        r(r"\\Windows\.old(\\|$)", "Windows.old", "Instalação anterior do Windows (permite voltar à versão antiga). Remova em Configurações > Sistema > Armazenamento > Arquivos temporários, não à mão.", Revisar, None, false),
        r(r"\\hiberfil\.sys$", "Arquivo de hibernação", "Cerca de 40% da RAM. Se não usa hibernar/Inicialização Rápida, o ajuste 'Desligar hibernação' remove o arquivo.", Revisar, None, true),
        r(r"\\(pagefile|swapfile)\.sys$", "Memória virtual do Windows", "Não mexa: desativar causa travamentos e falhas em jogos.", NaoMexer, None, false),
        r(r"\\Windows\\Installer(\\|$)", "Cache do instalador (MSI)", "Apagar impede desinstalar e reparar programas. Não mexa.", NaoMexer, None, false),
        r(r"\\WindowsApps(\\|$)", "Apps da Microsoft Store", "Protegida pelo Windows. Desinstale pelos Aplicativos instalados.", NaoMexer, None, false),
        r(r"\\ProgramData\\Package Cache(\\|$)", "Cache de instaladores", "Usado para reparar/desinstalar programas (Visual C++, .NET, etc.). Só apague se souber que não precisa.", Revisar, None, false),
        r(r"\\steamapps\\common\\[^\\]+$", "Jogo da Steam", "Desinstale pela Steam (Biblioteca > botão direito > Gerenciar > Desinstalar) para não deixar sobras.", Revisar, None, false),
        r(r"\\steamapps\\(shadercache|downloading|workshop)(\\|$)", "Dados da Steam", "Cache e downloads parciais da Steam; ela recria o que precisar.", Revisar, None, false),
        r(r"\\Epic Games\\[^\\]+$", "Jogo (Epic Games)", "Desinstale pelo Epic Games Launcher.", Revisar, None, false),
        r(r"\\node_modules$", "Dependências Node.js", "Recriadas com npm/yarn/pnpm install. Pode apagar em projetos parados.", Revisar, None, false),
        r(r"\\\.gradle\\caches(\\|$)|\\\.m2\\repository(\\|$)|\\\.nuget\\packages(\\|$)|\\npm-cache(\\|$)|\\pip\\Cache(\\|$)|\\\.cache(\\|$)|\\\.cargo\\registry(\\|$)", "Cache de desenvolvimento", "Baixado de novo na próxima compilação/instalação.", Revisar, None, false),
        r(r"\\Docker(\\|$)|ext4\.vhdx$|\.(vhdx|vhd|vmdk|vdi)$", "Disco virtual (WSL/Docker/VM)", "Não apague: contém o sistema da VM/WSL. Para recuperar espaço, limpe dentro dela e compacte o disco virtual.", Revisar, None, false),
        r(r"\\Downloads$", "Downloads", "Costuma ter instaladores e arquivos esquecidos. Ordene por tamanho e revise.", Revisar, None, false),
        r(r"\\OneDrive(\\|$)", "OneDrive", "Para liberar espaço sem perder os arquivos: botão direito > Liberar espaço (ficam só na nuvem).", Info, None, false),
        r(r"\.(iso|img)$", "Imagem de disco", "Imagens de instalação costumam poder ser apagadas depois do uso.", Revisar, None, false),
        r(r"\.(zip|rar|7z|tar|gz)$", "Arquivo compactado", "Se já extraiu o conteúdo, pode apagar.", Revisar, None, false),
        r(r"\.(mp4|mkv|mov|avi|wmv)$", "Vídeo", "Vídeos grandes: mova para um HD externo ou apague o que não usa.", Info, None, false),
        r(r"^[A-Za-z]:\\Windows(\\(System32|SysWOW64|Fonts|assembly|Microsoft\.NET|servicing))?$", "Windows", "Arquivos do sistema. Não apague nada aqui à mão.", NaoMexer, None, false),
        r(r"^[A-Za-z]:\\Program Files( \(x86\))?$", "Programas instalados", "Desinstale pelo Windows (Configurações > Aplicativos). Apagar a pasta deixa lixo no registro.", Info, None, false),
    ]
});

fn norm(p: &str) -> String {
    let s0 = p.replace('/', "\\");
    // junta barras repetidas (exceto o início "\\\\" de caminho de rede)
    let mut s = String::with_capacity(s0.len());
    for (i, c) in s0.chars().enumerate() {
        if c == '\\' && i > 1 && s.ends_with('\\') {
            continue;
        }
        s.push(c);
    }
    let t = s.trim_end_matches('\\');
    if t.len() == 2 && t.ends_with(':') {
        format!("{}\\", t)
    } else {
        t.to_string()
    }
}

/// O alvo da Limpeza cobre este caminho? (igual ou dentro de uma das pastas do alvo)
pub fn cleanup_covers(targets: &[Target], id: &str, path: &str) -> bool {
    if id == "recycle" {
        return true;
    }
    let lp = norm(path).to_lowercase();
    let t = match targets.iter().find(|t| t.id == id) {
        Some(t) => t,
        None => return false,
    };
    t.paths.iter().any(|tp| {
        let tpn = norm(&tp.to_string_lossy()).to_lowercase();
        lp == tpn || lp.starts_with(&format!("{}\\", tpn))
    })
}

/// Conselho para um caminho (estilo Windows). `None` se nenhuma regra se aplica.
pub fn advice_for(path: &str, targets: &[Target]) -> Option<Advice> {
    let p = norm(path);
    for rule in RULES.iter() {
        if !rule.rx.is_match(&p) {
            continue;
        }
        if let Some(id) = rule.cleanup {
            if !cleanup_covers(targets, id, &p) {
                return Some(Advice {
                    label: rule.label,
                    text: format!("{} Esta pasta está fora do alcance da Limpeza do WinTunex: não há botão automático para ela.", rule.text),
                    class: Class::Revisar,
                    cleanup: None,
                    tool_hint: rule.tool,
                });
            }
        }
        return Some(Advice { label: rule.label, text: rule.text.to_string(), class: rule.class, cleanup: rule.cleanup, tool_hint: rule.tool });
    }
    None
}
