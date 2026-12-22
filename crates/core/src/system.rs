//! Funções que dependem do sistema: unidades, pastas de acesso rápido, Lixeira, administrador.
//! Em Windows usam a API nativa; fora dele devolvem valores neutros (só para testes/desenvolvimento).

use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct DriveInfo {
    pub mount: String,
    pub name: String,
    pub fs: String,
    pub total: u64,
    pub free: u64,
    pub hdd: bool,
    pub removable: bool,
}

pub fn drives() -> Vec<DriveInfo> {
    let disks = match sysinfo::Disks::new_with_refreshed_list() {
        Ok(d) => d,
        Err(_) => return Vec::new(),
    };
    let mut v: Vec<DriveInfo> = disks
        .iter()
        .filter(|d| d.total_space() > 0)
        .map(|d| DriveInfo {
            mount: d.mount_point().to_string_lossy().into_owned(),
            name: d.name().to_string_lossy().into_owned(),
            fs: d.file_system().to_string_lossy().into_owned(),
            total: d.total_space(),
            free: d.available_space(),
            hdd: matches!(d.kind(), sysinfo::DiskKind::HDD),
            removable: d.is_removable(),
        })
        .collect();
    v.sort_by(|a, b| a.mount.cmp(&b.mount));
    v
}

/// Unidade (por ponto de montagem) que contém `path`, para total/livre e tipo de disco.
pub fn drive_of<'a>(drives: &'a [DriveInfo], path: &Path) -> Option<&'a DriveInfo> {
    let p = path.to_string_lossy().to_lowercase().replace('/', "\\");
    drives
        .iter()
        .filter(|d| {
            let m = d.mount.to_lowercase().replace('/', "\\");
            p.starts_with(&m)
        })
        .max_by_key(|d| d.mount.len())
}

pub fn quick_folders() -> Vec<(&'static str, PathBuf)> {
    let mut v: Vec<(&'static str, PathBuf)> = Vec::new();
    if let Some(h) = dirs::home_dir() {
        v.push(("Usuário", h.clone()));
        if let Some(d) = dirs::download_dir() {
            v.push(("Downloads", d));
        }
        if let Some(d) = dirs::desktop_dir() {
            v.push(("Desktop", d));
        }
        if let Some(d) = dirs::document_dir() {
            v.push(("Documentos", d));
        }
        let ad = h.join("AppData");
        if ad.is_dir() {
            v.push(("AppData", ad));
        }
    }
    v.retain(|(_, p)| p.is_dir());
    v
}

#[cfg(windows)]
pub fn is_admin() -> bool {
    unsafe { windows_sys::Win32::UI::Shell::IsUserAnAdmin() != 0 }
}
#[cfg(not(windows))]
pub fn is_admin() -> bool {
    false
}

/// Unidade fixa (a Lixeira só existe nelas; em removível/rede a exclusão seria definitiva).
#[cfg(windows)]
pub fn is_fixed_drive(path: &Path) -> bool {
    use std::os::windows::ffi::OsStrExt;
    let s = path.to_string_lossy();
    let b = s.as_bytes();
    if b.len() < 2 || b[1] != b':' || !b[0].is_ascii_alphabetic() {
        return false;
    }
    let root: Vec<u16> = std::ffi::OsStr::new(&format!("{}:\\", b[0] as char)).encode_wide().chain(std::iter::once(0)).collect();
    // DRIVE_FIXED = 3
    unsafe { windows_sys::Win32::Storage::FileSystem::GetDriveTypeW(root.as_ptr()) == 3 }
}
#[cfg(not(windows))]
pub fn is_fixed_drive(_path: &Path) -> bool {
    false
}

/// Envia para a Lixeira (reversível). Sem FOF_NOCONFIRMATION: se o item for grande demais para a Lixeira,
/// o Windows PERGUNTA antes de excluir; nunca exclui em silêncio.
#[cfg(windows)]
pub fn send_to_recycle(path: &Path) -> Result<(), String> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::UI::Shell::{SHFileOperationW, FOF_ALLOWUNDO, FO_DELETE, SHFILEOPSTRUCTW};
    let mut from: Vec<u16> = path.as_os_str().encode_wide().collect();
    from.push(0);
    from.push(0); // lista de caminhos termina com duplo NUL
    let mut op: SHFILEOPSTRUCTW = unsafe { std::mem::zeroed() };
    op.wFunc = FO_DELETE;
    op.pFrom = from.as_ptr();
    op.fFlags = FOF_ALLOWUNDO as u16;
    let rc = unsafe { SHFileOperationW(&mut op) };
    if rc != 0 {
        return Err(format!("o Windows recusou a operação (código {})", rc));
    }
    let aborted = op.fAnyOperationsAborted;
    if aborted != 0 {
        return Err("operação cancelada".into());
    }
    if path.exists() {
        return Err("o item continua no lugar (não foi removido)".into());
    }
    Ok(())
}
#[cfg(not(windows))]
pub fn send_to_recycle(_path: &Path) -> Result<(), String> {
    Err("A Lixeira só está disponível no Windows.".into())
}

/// (bytes, itens) na Lixeira de todas as unidades.
#[cfg(windows)]
pub fn recycle_bin_info() -> Option<(u64, u64)> {
    use windows_sys::Win32::UI::Shell::{SHQueryRecycleBinW, SHQUERYRBINFO};
    let mut info: SHQUERYRBINFO = unsafe { std::mem::zeroed() };
    info.cbSize = std::mem::size_of::<SHQUERYRBINFO>() as u32;
    let hr = unsafe { SHQueryRecycleBinW(std::ptr::null(), &mut info) };
    if hr < 0 {
        return None;
    }
    let (size, items) = (info.i64Size, info.i64NumItems);
    Some((size.max(0) as u64, items.max(0) as u64))
}
#[cfg(not(windows))]
pub fn recycle_bin_info() -> Option<(u64, u64)> {
    None
}

#[cfg(windows)]
pub fn empty_recycle_bin() -> Result<(), String> {
    use windows_sys::Win32::UI::Shell::{SHEmptyRecycleBinW, SHERB_NOCONFIRMATION, SHERB_NOPROGRESSUI, SHERB_NOSOUND};
    let hr = unsafe { SHEmptyRecycleBinW(std::ptr::null_mut(), std::ptr::null(), SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND) };
    // S_OK (0) ou S_FALSE (1, já vazia)
    if hr == 0 || hr == 1 {
        Ok(())
    } else {
        Err(format!("falha ao esvaziar a Lixeira (HRESULT 0x{:08X})", hr as u32))
    }
}
#[cfg(not(windows))]
pub fn empty_recycle_bin() -> Result<(), String> {
    Err("A Lixeira só está disponível no Windows.".into())
}

/// Para/liga serviços (Windows Update) durante a limpeza do cache de download.
pub fn service_control(action: &str, name: &str) {
    if cfg!(windows) {
        let mut c = std::process::Command::new("net.exe");
        c.arg(action).arg(name);
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        let _ = c.output();
    }
}
