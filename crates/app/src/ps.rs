//! Pacote PowerShell do WinTunex embutido no .exe (fase 1 híbrida): extrai uma vez e abre a janela/console dele.
//! Nada é baixado: o pacote vai dentro do executável.

use rust_embed::RustEmbed;
use std::path::{Path, PathBuf};

#[derive(RustEmbed)]
#[folder = "../../ps"]
struct PsPkg;

/// Arquivos de entrega (licença, política, integridade) colocados AO LADO do .exe são copiados para a pasta extraída.
const SIDECARS: [&str; 5] = ["license.pub.xml", "license.lic", "policy.json", "manifest.json", "manifest.sig"];

fn fnv(data: &[u8], mut h: u64) -> u64 {
    for b in data {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

/// Identificador do conteúdo embutido (muda quando o pacote muda).
pub fn package_id() -> String {
    let mut names: Vec<String> = PsPkg::iter().map(|n| n.to_string()).collect();
    names.sort();
    let mut h: u64 = 0xcbf29ce484222325;
    for n in &names {
        h = fnv(n.as_bytes(), h);
        if let Some(f) = PsPkg::get(n) {
            h = fnv(&f.data, h);
        }
    }
    format!("{:016x}", h)
}

pub fn file_count() -> usize {
    PsPkg::iter().count()
}

fn base_dir() -> Result<PathBuf, String> {
    let local = std::env::var_os("LOCALAPPDATA").ok_or("LOCALAPPDATA não definido (isto só funciona no Windows)")?;
    Ok(PathBuf::from(local).join("WinTunex"))
}

/// Extrai (se preciso) e devolve a pasta do pacote PowerShell.
pub fn ensure_extracted(app_dir: &Path) -> Result<PathBuf, String> {
    let base = base_dir()?;
    let dir = base.join(format!("ps-{}", package_id()));
    let marker = dir.join(".ok");
    if !marker.exists() {
        for n in PsPkg::iter() {
            let rel = n.to_string();
            let f = PsPkg::get(&rel).ok_or_else(|| format!("arquivo embutido ausente: {}", rel))?;
            let target = dir.join(rel.replace('/', std::path::MAIN_SEPARATOR_STR));
            if let Some(parent) = target.parent() {
                std::fs::create_dir_all(parent).map_err(|e| format!("{}: {}", parent.display(), e))?;
            }
            std::fs::write(&target, f.data.as_ref()).map_err(|e| format!("{}: {}", target.display(), e))?;
        }
        std::fs::write(&marker, b"ok").map_err(|e| e.to_string())?;
        // remove extrações antigas (só pastas ps-<16 hex> criadas por nós)
        if let Ok(rd) = std::fs::read_dir(&base) {
            for ent in rd.flatten() {
                let name = ent.file_name().to_string_lossy().into_owned();
                if ent.path() != dir && name.len() == 19 && name.starts_with("ps-") && name[3..].chars().all(|c| c.is_ascii_hexdigit()) {
                    let _ = std::fs::remove_dir_all(ent.path());
                }
            }
        }
    }
    for s in SIDECARS {
        let src = app_dir.join(s);
        if src.is_file() {
            let _ = std::fs::copy(&src, dir.join(s));
        }
    }
    Ok(dir)
}

#[cfg(windows)]
fn powershell_exe() -> PathBuf {
    let root = std::env::var_os("SystemRoot").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("C:\\Windows"));
    root.join("System32").join("WindowsPowerShell").join("v1.0").join("powershell.exe")
}

/// Abre a janela do WinTunex em PowerShell na página `page` ("home", "gaming", "disk", ...).
#[cfg(windows)]
pub fn launch_gui(app_dir: &Path, page: &str) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    let dir = ensure_extracted(app_dir)?;
    std::process::Command::new(powershell_exe())
        .args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-WindowStyle", "Hidden", "-File"])
        .arg(dir.join("WinTunex.Gui.ps1"))
        .args(["-Page", page])
        .current_dir(&dir)
        .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("não foi possível abrir o PowerShell: {}", e))
}

/// Abre o menu de texto (console) em uma janela própria.
#[cfg(windows)]
pub fn launch_console(app_dir: &Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    let dir = ensure_extracted(app_dir)?;
    std::process::Command::new(powershell_exe())
        .args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-NoExit", "-File"])
        .arg(dir.join("WinTunex.Console.ps1"))
        .current_dir(&dir)
        .creation_flags(0x0000_0010) // CREATE_NEW_CONSOLE
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("não foi possível abrir o PowerShell: {}", e))
}

#[cfg(not(windows))]
pub fn launch_gui(_app_dir: &Path, _page: &str) -> Result<(), String> {
    Err("As ferramentas em PowerShell só rodam no Windows.".into())
}
#[cfg(not(windows))]
pub fn launch_console(_app_dir: &Path) -> Result<(), String> {
    Err("As ferramentas em PowerShell só rodam no Windows.".into())
}
