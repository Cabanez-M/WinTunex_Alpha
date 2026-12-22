//! Política da empresa (policy.json): mesmos locais e campos do WinTunex em PowerShell.
//! %ProgramData%\WinTunex\policy.json (preferido) e <pasta do app>\policy.json.

use serde::Deserialize;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Policy {
    #[serde(rename = "readOnly")]
    pub read_only: bool,
    #[serde(rename = "blockedTweaks")]
    pub blocked_tweaks: Vec<String>,
    pub message: String,
    #[serde(skip)]
    pub present: bool,
    #[serde(skip)]
    pub source: Option<PathBuf>,
}

impl Policy {
    pub fn from_json(text: &str) -> Option<Policy> {
        let t = text.trim_start_matches('\u{feff}');
        let mut p: Policy = serde_json::from_str(t).ok()?;
        p.present = true;
        Some(p)
    }

    pub fn load(app_dir: &Path) -> Policy {
        let mut cands: Vec<PathBuf> = Vec::new();
        if let Some(pd) = std::env::var_os("ProgramData") {
            cands.push(PathBuf::from(pd).join("WinTunex").join("policy.json"));
        }
        cands.push(app_dir.join("policy.json"));
        for c in cands {
            if let Ok(text) = std::fs::read_to_string(&c) {
                if let Some(mut p) = Policy::from_json(&text) {
                    p.source = Some(c);
                    return p;
                }
            }
        }
        Policy::default()
    }

    /// Motivo se a política bloqueia a ação `id` ("sa_recycle" = enviar à Lixeira pelo analisador, "cleanup" = Limpeza).
    pub fn block_reason(&self, id: &str) -> Option<String> {
        if !self.present {
            return None;
        }
        if self.read_only {
            return Some("política da empresa: somente leitura".into());
        }
        if self.blocked_tweaks.iter().any(|b| b.eq_ignore_ascii_case(id)) {
            return Some("bloqueado pela política da empresa".into());
        }
        None
    }
}
