//! Página Limpeza: analisa antes de apagar; só mexe em pastas conhecidas e seguras.

use crate::app::{card, pill, Confirm, ConfirmAction, Level, Msg, WinTunexApp};
use crate::theme;
use eframe::egui::{self, RichText, Vec2};
use std::collections::HashMap;
use std::time::SystemTime;
use wintunex_core::{cleanup, fmt, system};

pub struct CleanupState {
    pub rows: Vec<(&'static str, u64, u64)>,
    pub recycle: Option<(u64, u64)>,
    pub analyzing: bool,
    pub running: bool,
    pub checks: HashMap<&'static str, bool>,
}

impl CleanupState {
    pub fn new() -> CleanupState {
        CleanupState { rows: Vec::new(), recycle: None, analyzing: false, running: false, checks: HashMap::new() }
    }
}

impl WinTunexApp {
    pub fn start_cleanup_analysis(&mut self, ctx: &egui::Context) {
        if self.cleanup.analyzing {
            return;
        }
        self.cleanup.analyzing = true;
        let sh = self.shared(ctx);
        let targets = self.targets.clone();
        std::thread::spawn(move || {
            let now = SystemTime::now();
            let mut rows = Vec::new();
            for t in targets.iter().filter(|t| !t.recycle_bin) {
                let (b, n) = cleanup::analyze(t, now);
                rows.push((t.id, b, n));
            }
            sh.send(Msg::CleanupAnalysis { rows, recycle: system::recycle_bin_info() });
        });
    }

    pub fn start_cleanup(&mut self, ctx: &egui::Context, ids: Vec<&'static str>) {
        if self.cleanup.running {
            return;
        }
        if let Some(why) = self.policy.block_reason("cleanup") {
            self.add_log(Level::Warn, format!("Limpeza não executada: {}.", why));
            return;
        }
        let targets: Vec<_> = self.targets.iter().filter(|t| ids.contains(&t.id)).cloned().collect();
        if targets.is_empty() {
            return;
        }
        self.cleanup.running = true;
        let dry = self.dry_run;
        let sh = self.shared(ctx);
        std::thread::spawn(move || {
            sh.log(Level::Info, format!("Limpeza: {} item(ns){}", targets.len(), if dry { " (SIMULAÇÃO)" } else { "" }));
            let mut total = 0u64;
            for t in &targets {
                sh.log(Level::Info, format!("• {}", t.name));
                if t.recycle_bin {
                    if dry {
                        sh.log(Level::Sim, "  SIMULAÇÃO > esvaziaria a Lixeira");
                    } else {
                        match system::empty_recycle_bin() {
                            Ok(()) => sh.log(Level::Ok, "  Lixeira esvaziada."),
                            Err(e) => sh.log(Level::Warn, format!("  Lixeira: {}", e)),
                        }
                    }
                    continue;
                }
                let wu = t.id == "wu_cache" && !dry;
                if wu {
                    system::service_control("stop", "wuauserv");
                    system::service_control("stop", "bits");
                }
                let rep = cleanup::run(t, dry, SystemTime::now());
                if wu {
                    system::service_control("start", "bits");
                    system::service_control("start", "wuauserv");
                }
                if dry {
                    sh.log(Level::Sim, format!("  SIMULAÇÃO > removeria {} arquivo(s), {}", rep.removed, fmt::bytes(rep.freed)));
                } else {
                    sh.log(Level::Ok, format!("  {} arquivo(s) removido(s), {} liberados.", rep.removed, fmt::bytes(rep.freed)));
                }
                if rep.preserved_recent > 0 {
                    sh.log(Level::Info, format!("  {} arquivo(s) preservado(s) por terem mudado nas últimas {} h.", rep.preserved_recent, t.min_age_hours));
                }
                if rep.failed > 0 {
                    let hint = if system::is_admin() { "" } else { " Execute o WinTunex como Administrador para tentar de novo." };
                    sh.log(Level::Warn, format!("  {} arquivo(s) não puderam ser removidos (em uso ou sem permissão).{}", rep.failed, hint));
                }
                if rep.removed == 0 && rep.preserved_recent == 0 && rep.failed == 0 {
                    sh.log(Level::Info, "  Nada para remover neste local.");
                }
                total += rep.freed;
            }
            sh.log(Level::Ok, format!("{}: {}", if dry { "Poderia liberar" } else { "Total liberado" }, fmt::bytes(total)));
            sh.send(Msg::CleanupDone { freed: total, simulated: dry });
        });
    }

    pub fn page_cleanup(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        ui.heading("Limpeza");
        ui.label(RichText::new("Analisa antes de apagar; só mexe em pastas conhecidas e seguras. Em pastas temporárias, o que mudou nas últimas 24 h é preservado. Com Modo simulação ligado, nada é apagado.").color(p.muted));
        ui.add_space(8.0);
        for t in &self.targets {
            self.cleanup.checks.entry(t.id).or_insert(t.default_on);
        }
        let targets = self.targets.clone();
        let mut ask: Option<Vec<&'static str>> = None;
        let busy = self.cleanup.running || self.cleanup.analyzing;
        let mut rescan = false;
        egui::ScrollArea::vertical().show(ui, |ui| {
            card(ui, p, |ui| {
                for t in &targets {
                    ui.horizontal(|ui| {
                        let mut on = *self.cleanup.checks.get(t.id).unwrap_or(&false);
                        if ui.checkbox(&mut on, RichText::new(t.name).strong()).changed() {
                            self.cleanup.checks.insert(t.id, on);
                        }
                        pill(ui, t.risk, if t.risk == "Seguro" { p.good } else { p.warn });
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            let txt = if t.recycle_bin {
                                match self.cleanup.recycle {
                                    Some((b, n)) => format!("{} ({} itens)", fmt::bytes(b), fmt::int(n)),
                                    None => "—".to_string(),
                                }
                            } else if let Some((_, b, n)) = self.cleanup.rows.iter().find(|r| r.0 == t.id) {
                                format!("{} ({} arquivos)", fmt::bytes(*b), fmt::int(*n))
                            } else if self.cleanup.analyzing {
                                "analisando…".to_string()
                            } else {
                                "—".to_string()
                            };
                            ui.label(RichText::new(txt).strong().color(p.accent));
                        });
                    });
                    if !t.note.is_empty() {
                        ui.label(RichText::new(t.note).small().color(p.muted));
                    }
                    ui.separator();
                }
                ui.horizontal(|ui| {
                    if ui.add_enabled(!busy, egui::Button::new(RichText::new("Limpar selecionados").strong()).min_size(Vec2::new(180.0, 34.0))).clicked() {
                        let ids: Vec<&'static str> = targets.iter().filter(|t| *self.cleanup.checks.get(t.id).unwrap_or(&false)).map(|t| t.id).collect();
                        if ids.is_empty() {
                            self.add_log(Level::Warn, "Marque pelo menos um item.");
                        } else {
                            ask = Some(ids);
                        }
                    }
                    if ui.add_enabled(!busy, egui::Button::new("Reanalisar").min_size(Vec2::new(120.0, 34.0))).clicked() {
                        rescan = true;
                    }
                    if self.cleanup.running {
                        ui.spinner();
                        ui.label("Limpando…");
                    }
                });
            });
            let total: u64 = self.cleanup.rows.iter().map(|r| r.1).sum();
            ui.add_space(6.0);
            ui.label(RichText::new(format!("Dá para liberar até {} (sem contar a Lixeira).", fmt::bytes(total))).color(p.muted));
        });
        if rescan {
            let c = ui.ctx().clone();
            self.start_cleanup_analysis(&c);
        }
        if let Some(ids) = ask {
            let mut lines = vec!["Vai limpar:".to_string()];
            for t in self.targets.iter().filter(|t| ids.contains(&t.id)) {
                let mut s = format!("• {}", t.name);
                if t.min_age_hours > 0 {
                    s += &format!(" (preserva o que mudou nas últimas {} h)", t.min_age_hours);
                }
                if t.recycle_bin {
                    s += " (definitivo: não dá para recuperar)";
                }
                lines.push(s);
            }
            if self.dry_run {
                lines.push(String::new());
                lines.push("Modo simulação ligado: nada será apagado.".into());
            }
            self.confirm = Some(Confirm { title: "Confirmar limpeza".into(), lines, button: "Limpar".into(), action: ConfirmAction::RunCleanup(ids) });
        }
    }
}
