//! Limpeza segura: só apaga dentro de pastas conhecidas, ignora o que está em uso e,
//! nas pastas temporárias, o que foi modificado nas últimas 24 h. (Mesmos alvos do módulo PowerShell.)

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

#[derive(Clone, Debug)]
pub struct WinEnv {
    pub local: PathBuf,
    pub system_root: PathBuf,
    pub program_data: PathBuf,
    pub temp: PathBuf,
}

impl WinEnv {
    pub fn from_env() -> WinEnv {
        let g = |k: &str, d: &str| -> PathBuf { std::env::var_os(k).map(PathBuf::from).unwrap_or_else(|| PathBuf::from(d)) };
        WinEnv {
            local: g("LOCALAPPDATA", "C:\\Users\\Default\\AppData\\Local"),
            system_root: g("SystemRoot", "C:\\Windows"),
            program_data: g("ProgramData", "C:\\ProgramData"),
            temp: g("TEMP", "C:\\Windows\\Temp"),
        }
    }
}

#[derive(Clone, Debug)]
pub struct Target {
    pub id: &'static str,
    pub name: &'static str,
    pub risk: &'static str,
    pub min_age_hours: u64,
    pub paths: Vec<PathBuf>,
    /// Só arquivos com este prefixo/sufixo, sem recursão (miniaturas).
    pub filter: Option<(&'static str, &'static str)>,
    pub default_on: bool,
    pub note: &'static str,
    pub recycle_bin: bool,
}

pub fn targets(e: &WinEnv) -> Vec<Target> {
    let l = &e.local;
    let w = &e.system_root;
    let chrome = l.join("Google").join("Chrome").join("User Data").join("Default");
    let edge = l.join("Microsoft").join("Edge").join("User Data").join("Default");
    let t = |id, name, risk, age, paths: Vec<PathBuf>, default_on, note| Target {
        id,
        name,
        risk,
        min_age_hours: age,
        paths,
        filter: None,
        default_on,
        note,
        recycle_bin: false,
    };
    let mut thumbs = t("thumbs", "Cache de miniaturas", "Seguro", 0, vec![l.join("Microsoft").join("Windows").join("Explorer")], false,
        "O Explorer recria as miniaturas aos poucos (leitura e escrita em disco); só limpe se houver miniaturas erradas.");
    thumbs.filter = Some(("thumbcache_", ".db"));
    vec![
        t("user_temp", "Temporários do usuário", "Seguro", 24, vec![e.temp.clone()], true, "Arquivos temporários de programas."),
        t("win_temp", "Temporários do Windows", "Seguro", 24, vec![w.join("Temp")], true, ""),
        t("wu_cache", "Cache de download do Windows Update", "Seguro", 0, vec![w.join("SoftwareDistribution").join("Download")], false,
            "Os serviços de atualização são parados e religados; o Windows baixa de novo o que precisar (gera download e escrita)."),
        thumbs,
        t("crash", "Relatórios de erro e dumps de travamento", "Seguro", 0,
            vec![w.join("Minidump"), w.join("LiveKernelReports"), l.join("CrashDumps"),
                 e.program_data.join("Microsoft").join("Windows").join("WER").join("ReportArchive"),
                 e.program_data.join("Microsoft").join("Windows").join("WER").join("ReportQueue")],
            false, "Faça o diagnóstico de GPU ANTES: os minidumps ajudam a achar a causa de telas azuis."),
        t("shader", "Cache de shaders (DirectX/AMD/NVIDIA)", "Moderado", 0,
            vec![l.join("D3DSCache"), l.join("AMD").join("DxCache"), l.join("AMD").join("DxcCache"), l.join("AMD").join("GLCache"),
                 l.join("NVIDIA").join("DXCache"), l.join("NVIDIA").join("GLCache")],
            false, "Resolve stutter/crash por shader corrompido; os jogos recompilam e abrem mais devagar na 1ª vez."),
        t("browser", "Cache dos navegadores (Chrome, Edge)", "Seguro", 0,
            vec![chrome.join("Cache"), chrome.join("Code Cache"), chrome.join("GPUCache"), edge.join("Cache"), edge.join("Code Cache"), edge.join("GPUCache")],
            false, "Feche os navegadores antes."),
        Target { recycle_bin: true, ..t("recycle", "Lixeira", "Moderado", 0, vec![], false, "Apaga definitivamente o que está na Lixeira.") },
    ]
}

#[derive(Clone, Debug, Default)]
pub struct Collected {
    pub files: Vec<(PathBuf, u64)>,
    pub dirs: Vec<PathBuf>,
    pub recent_preserved: u64,
}

fn walk(dir: &Path, t: &Target, cut: SystemTime, recursive: bool, out: &mut Collected) {
    let rd = match fs::read_dir(dir) {
        Ok(r) => r,
        Err(_) => return,
    };
    for ent in rd.flatten() {
        let ft = match ent.file_type() {
            Ok(f) => f,
            Err(_) => continue,
        };
        if ft.is_symlink() {
            continue;
        }
        if ft.is_dir() {
            if recursive {
                out.dirs.push(ent.path());
                walk(&ent.path(), t, cut, true, out);
            }
            continue;
        }
        if let Some((pre, suf)) = t.filter {
            let n = ent.file_name().to_string_lossy().to_lowercase();
            if !(n.starts_with(pre) && n.ends_with(suf)) {
                continue;
            }
        }
        let meta = match ent.metadata() {
            Ok(m) => m,
            Err(_) => continue,
        };
        let old_enough = match meta.modified() {
            Ok(m) => m < cut,
            Err(_) => false,
        };
        if old_enough {
            out.files.push((ent.path(), meta.len()));
        } else {
            out.recent_preserved += 1;
        }
    }
}

/// O que a limpeza removeria agora (arquivos com idade suficiente).
pub fn collect(t: &Target, now: SystemTime) -> Collected {
    let cut = now.checked_sub(Duration::from_secs(t.min_age_hours * 3600)).unwrap_or(SystemTime::UNIX_EPOCH);
    let mut c = Collected::default();
    for p in &t.paths {
        if p.is_dir() {
            walk(p, t, cut, t.filter.is_none(), &mut c);
        }
    }
    c
}

#[derive(Clone, Debug, Default)]
pub struct RunReport {
    pub removed: u64,
    pub freed: u64,
    pub preserved_recent: u64,
    pub failed: u64,
    pub simulated: bool,
}

/// Executa a limpeza de um alvo (exceto a Lixeira, tratada por `system::empty_recycle_bin`).
pub fn run(t: &Target, dry_run: bool, now: SystemTime) -> RunReport {
    let c = collect(t, now);
    let mut r = RunReport { preserved_recent: c.recent_preserved, simulated: dry_run, ..Default::default() };
    if dry_run {
        for (_, sz) in &c.files {
            r.removed += 1;
            r.freed += sz;
        }
        return r;
    }
    for (p, sz) in &c.files {
        match fs::remove_file(p) {
            Ok(_) => {
                r.removed += 1;
                r.freed += sz;
            }
            Err(_) => r.failed += 1,
        }
    }
    // Pastas vazias remanescentes (nunca a raiz do alvo): das mais profundas para as mais rasas.
    let mut dirs = c.dirs;
    dirs.sort_by_key(|d| std::cmp::Reverse(d.as_os_str().len()));
    for d in dirs {
        let _ = fs::remove_dir(&d); // falha se não estiver vazia: ok
    }
    r
}

/// Quanto cada alvo pode liberar agora: (bytes, arquivos).
pub fn analyze(t: &Target, now: SystemTime) -> (u64, u64) {
    let c = collect(t, now);
    (c.files.iter().map(|(_, s)| *s).sum(), c.files.len() as u64)
}
