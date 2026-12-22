//! Proteção contra enviar à Lixeira locais do sistema. Só olha o texto do caminho (estilo Windows).

use regex::Regex;
use std::sync::LazyLock;

static SYSTEM_TOP: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^[A-Za-z]:\\(Windows|Program Files|Program Files \(x86\)|ProgramData|Recovery|Boot|EFI|PerfLogs|System Volume Information|\$Recycle\.Bin|\$WinREAgent|Config\.Msi|Documents and Settings)(\\|$)").unwrap()
});
static WINDOWSAPPS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\\WindowsApps(\\|$)").unwrap());
static USERS_ROOT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[A-Za-z]:\\Users(\\[^\\]+)?$").unwrap());
static APPDATA_ROOT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[A-Za-z]:\\Users\\[^\\]+\\AppData(\\(Local|Roaming|LocalLow))?$").unwrap());
static DEFAULT_PROFILE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[A-Za-z]:\\Users\\(Default|Default User|All Users)(\\|$)").unwrap());
static SYS_FILES: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\\(hiberfil|pagefile|swapfile)\.sys$").unwrap());
static BOOT_FILES: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)^[A-Za-z]:\\(bootmgr|BOOTNXT|BOOTSECT\.BAK)$").unwrap());
static DRIVE_ONLY: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[A-Za-z]:$").unwrap());
static HAS_DRIVE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[A-Za-z]:").unwrap());

/// Motivo (texto) se o caminho NÃO pode ir para a Lixeira; `None` se pode.
/// `extra_system_dirs`: SystemRoot, ProgramFiles, ProgramFiles(x86), ProgramData do PC.
pub fn protected_reason(path: &str, extra_system_dirs: &[String]) -> Option<&'static str> {
    let p = path.replace('/', "\\");
    let p = p.trim_end_matches('\\');
    if p.starts_with("\\\\") {
        return Some("pasta de rede não tem Lixeira (a exclusão seria definitiva)");
    }
    if !HAS_DRIVE.is_match(p) {
        return Some("caminho inválido");
    }
    if DRIVE_ONLY.is_match(p) {
        return Some("raiz de unidade");
    }
    if SYSTEM_TOP.is_match(p) || WINDOWSAPPS.is_match(p) {
        return Some("pasta protegida do Windows");
    }
    if USERS_ROOT.is_match(p) {
        return Some("pasta de perfil de usuário (apague itens de dentro dela, não ela)");
    }
    if APPDATA_ROOT.is_match(p) {
        return Some("pasta de dados de aplicativos (apague itens de dentro dela, não ela)");
    }
    if DEFAULT_PROFILE.is_match(p) {
        return Some("perfil padrão do Windows");
    }
    if SYS_FILES.is_match(p) {
        return Some("arquivo do sistema (veja o ajuste de hibernação, se quiser liberar o hiberfil)");
    }
    if BOOT_FILES.is_match(p) {
        return Some("arquivo de inicialização");
    }
    let lp = p.to_lowercase();
    for e in extra_system_dirs {
        let e = e.replace('/', "\\");
        let e = e.trim_end_matches('\\').to_lowercase();
        if e.is_empty() {
            continue;
        }
        if lp == e || lp.starts_with(&format!("{}\\", e)) {
            return Some("pasta do sistema ou de programas");
        }
    }
    None
}

/// Diretórios de sistema do PC atual (variáveis de ambiente).
pub fn system_dirs_from_env() -> Vec<String> {
    ["SystemRoot", "ProgramFiles", "ProgramFiles(x86)", "ProgramData"]
        .iter()
        .filter_map(|k| std::env::var(k).ok())
        .collect()
}
