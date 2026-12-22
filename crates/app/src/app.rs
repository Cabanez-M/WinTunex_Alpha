//! Janela principal: navegação, registro de execução, Início, Ferramentas e Sobre.

use crate::cleanup_page::CleanupState;
use crate::storage::StorageState;
use crate::theme::{self, Look, Pal};
use eframe::egui::{self, Align, Color32, Layout, RichText, Sense, Stroke, Vec2};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::time::{Duration, Instant};
use wintunex_core::cleanup::{self, Target, WinEnv};
use wintunex_core::fmt;
use wintunex_core::policy::Policy;
use wintunex_core::protect;
use wintunex_core::scan::ScanResult;
use wintunex_core::system;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Page {
    Home,
    Storage,
    Cleanup,
    Tools,
    About,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Level {
    Info,
    Ok,
    Warn,
    Err,
    Sim,
}

pub enum Msg {
    Log(Level, String),
    ScanDone(u64, Box<ScanResult>),
    RecycleDone { ok: Vec<PathBuf>, simulated: bool },
    CleanupAnalysis { rows: Vec<(&'static str, u64, u64)>, recycle: Option<(u64, u64)> },
    CleanupDone { freed: u64, simulated: bool },
}

/// Canal para as threads de trabalho falarem com a interface.
#[derive(Clone)]
pub struct Shared {
    pub tx: Sender<Msg>,
    pub ctx: egui::Context,
}

impl Shared {
    pub fn send(&self, m: Msg) {
        let _ = self.tx.send(m);
        self.ctx.request_repaint();
    }
    pub fn log(&self, l: Level, s: impl Into<String>) {
        self.send(Msg::Log(l, s.into()));
    }
}

pub enum ConfirmAction {
    Recycle(Vec<PathBuf>),
    CleanTarget(&'static str),
    RunCleanup(Vec<&'static str>),
}

pub struct Confirm {
    pub title: String,
    pub lines: Vec<String>,
    pub button: String,
    pub action: ConfirmAction,
}

pub struct Monitor {
    sys: Option<sysinfo::System>,
    last: Instant,
    pub cpu: f32,
    pub cpu_hist: Vec<f32>,
    pub mem_used: u64,
    pub mem_total: u64,
    pub cpu_name: String,
    pub drives: Vec<system::DriveInfo>,
}

impl Monitor {
    fn new() -> Monitor {
        let mut sys = sysinfo::System::new().ok();
        let mut cpu_name = String::new();
        if let Some(s) = sys.as_mut() {
            s.refresh_cpu_all();
            s.refresh_memory();
            cpu_name = s.cpus().first().map(|c| c.brand().trim().to_string()).unwrap_or_default();
        }
        Monitor { sys, last: Instant::now() - Duration::from_secs(5), cpu: 0.0, cpu_hist: Vec::new(), mem_used: 0, mem_total: 0, cpu_name, drives: Vec::new() }
    }
    fn tick(&mut self) {
        if self.last.elapsed() < Duration::from_millis(1000) {
            return;
        }
        self.last = Instant::now();
        if let Some(s) = self.sys.as_mut() {
            s.refresh_cpu_usage();
            s.refresh_memory();
            self.cpu = s.global_cpu_usage();
            self.mem_used = s.used_memory();
            self.mem_total = s.total_memory();
        }
        self.cpu_hist.push(self.cpu);
        if self.cpu_hist.len() > 90 {
            self.cpu_hist.remove(0);
        }
        self.drives = system::drives();
    }
}

pub struct WinTunexApp {
    pub look: Look,
    pub page: Page,
    pub tx: Sender<Msg>,
    rx: Receiver<Msg>,
    pub log: Vec<(String, Level, String)>,
    pub log_open: bool,
    pub dry_run: bool,
    pub policy: Policy,
    pub targets: Vec<Target>,
    pub sys_dirs: Vec<String>,
    pub is_admin: bool,
    pub app_dir: PathBuf,
    pub mon: Monitor,
    pub storage: StorageState,
    pub cleanup: CleanupState,
    pub confirm: Option<Confirm>,
    pub tools_msg: Option<(Level, String)>,
    /// Só em build de desenvolvimento: WINTUNEX_DEMO=<pasta> abre o Analisador já lendo essa pasta (para capturas de tela).
    pub demo: Option<PathBuf>,
}

pub fn card<R>(ui: &mut egui::Ui, p: Pal, add: impl FnOnce(&mut egui::Ui) -> R) -> R {
    egui::Frame::new()
        .fill(p.card)
        .stroke(Stroke::new(1.0, p.border))
        .corner_radius(10)
        .inner_margin(14)
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            add(ui)
        })
        .inner
}

pub fn pill(ui: &mut egui::Ui, text: &str, color: Color32) {
    ui.label(RichText::new(text).small().color(color).background_color(color.gamma_multiply(0.18)));
}

pub fn level_color(p: &Pal, l: Level) -> Color32 {
    match l {
        Level::Info => p.muted,
        Level::Ok => p.good,
        Level::Warn => p.warn,
        Level::Err => p.bad,
        Level::Sim => p.accent,
    }
}

pub fn open_in_explorer(path: &Path, select: bool) -> Result<(), String> {
    #[cfg(windows)]
    {
        let mut c = std::process::Command::new("explorer.exe");
        if select {
            c.arg("/select,").arg(path);
        } else {
            c.arg(path);
        }
        c.spawn().map(|_| ()).map_err(|e| e.to_string())
    }
    #[cfg(not(windows))]
    {
        let _ = (path, select);
        Err("Abrir no Explorer só funciona no Windows.".into())
    }
}

impl WinTunexApp {
    pub fn new() -> WinTunexApp {
        let (tx, rx) = channel();
        let app_dir = std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.to_path_buf())).unwrap_or_else(|| PathBuf::from("."));
        let policy = Policy::load(&app_dir);
        let env = WinEnv::from_env();
        let mut app = WinTunexApp {
            look: Look::Futuristic,
            page: Page::Home,
            tx,
            rx,
            log: Vec::new(),
            log_open: true,
            dry_run: false,
            policy,
            targets: cleanup::targets(&env),
            sys_dirs: protect::system_dirs_from_env(),
            is_admin: system::is_admin(),
            app_dir,
            mon: Monitor::new(),
            storage: StorageState::new(),
            cleanup: CleanupState::new(),
            confirm: None,
            tools_msg: None,
            demo: if cfg!(debug_assertions) { std::env::var_os("WINTUNEX_DEMO").map(PathBuf::from) } else { None },
        };
        if cfg!(debug_assertions) {
            match std::env::var("WINTUNEX_PAGE").as_deref() {
                Ok("cleanup") => app.page = Page::Cleanup,
                Ok("tools") => app.page = Page::Tools,
                Ok("about") => app.page = Page::About,
                _ => {}
            }
        }
        app.add_log(Level::Info, format!("WinTunex {} iniciado.", VERSION));
        if !app.is_admin {
            app.add_log(Level::Warn, "Sem permissão de Administrador: a leitura de disco alcança menos pastas e a Limpeza pode falhar em alguns locais.");
        }
        if app.policy.present {
            app.add_log(Level::Info, "Política da empresa carregada (policy.json).");
        }
        app
    }

    pub fn shared(&self, ctx: &egui::Context) -> Shared {
        Shared { tx: self.tx.clone(), ctx: ctx.clone() }
    }

    pub fn add_log(&mut self, l: Level, s: impl Into<String>) {
        let t = chrono::Local::now().format("%H:%M:%S").to_string();
        self.log.push((t, l, s.into()));
        if self.log.len() > 600 {
            self.log.drain(0..100);
        }
    }

    fn drain_msgs(&mut self, ctx: &egui::Context) {
        while let Ok(m) = self.rx.try_recv() {
            match m {
                Msg::Log(l, s) => self.add_log(l, s),
                Msg::ScanDone(id, r) => self.on_scan_done(id, *r),
                Msg::RecycleDone { ok, simulated } => self.on_recycle_done(ok, simulated),
                Msg::CleanupAnalysis { rows, recycle } => {
                    self.cleanup.rows = rows;
                    self.cleanup.recycle = recycle;
                    self.cleanup.analyzing = false;
                }
                Msg::CleanupDone { freed, simulated } => {
                    self.cleanup.running = false;
                    if freed > 0 && !simulated {
                        self.storage.dirty = true;
                    }
                    self.start_cleanup_analysis(ctx);
                }
            }
        }
    }

    // ---------------------------------------------------------------- navegação / chrome
    fn nav_ui(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        ui.add_space(4.0);
        ui.label(RichText::new("WinTunex").size(26.0).strong().color(p.accent));
        ui.label(RichText::new(format!("v{} · núcleo Rust", VERSION)).small().color(p.muted));
        ui.add_space(14.0);
        let items = [(Page::Home, "Início"), (Page::Storage, "Analisador de espaço"), (Page::Cleanup, "Limpeza"), (Page::Tools, "Ferramentas avançadas"), (Page::About, "Sobre e licença")];
        for (pg, name) in items {
            let sel = self.page == pg;
            let txt = if sel { RichText::new(name).strong().color(p.accent) } else { RichText::new(name) };
            let b = egui::Button::new(txt).fill(if sel { p.accent.gamma_multiply(0.16) } else { Color32::TRANSPARENT }).min_size(Vec2::new(ui.available_width(), 34.0));
            if ui.add(b).clicked() {
                self.page = pg;
                if pg == Page::Cleanup && self.cleanup.rows.is_empty() {
                    let c = ui.ctx().clone();
                    self.start_cleanup_analysis(&c);
                }
            }
        }
        ui.with_layout(Layout::bottom_up(Align::LEFT), |ui| {
            ui.label(RichText::new("© 2026 Richard Cabanêz\nTodos os direitos reservados").small().color(p.muted));
            ui.add_space(8.0);
            let mut dry = self.dry_run;
            if ui.checkbox(&mut dry, "Modo simulação").on_hover_text("Nada é apagado: só mostra o que seria feito.").changed() {
                self.dry_run = dry;
                self.add_log(Level::Info, if dry { "Modo simulação LIGADO: nada será apagado." } else { "Modo simulação desligado." });
            }
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                for (lk, name) in [(Look::Futuristic, "Futurístico"), (Look::Clean, "Clean")] {
                    if ui.selectable_label(self.look == lk, name).clicked() {
                        self.look = lk;
                        theme::apply(ui.ctx(), lk);
                    }
                }
            });
            ui.add_space(6.0);
            if self.is_admin {
                pill(ui, "Administrador", p.good);
            } else {
                pill(ui, "Sem Administrador", p.warn);
            }
        });
    }

    fn log_ui(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        ui.horizontal(|ui| {
            let arrow = if self.log_open { "▼" } else { "▶" };
            if ui.button(format!("{} Registro de execução", arrow)).clicked() {
                self.log_open = !self.log_open;
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("Limpar").clicked() {
                    self.log.clear();
                }
                if ui.button("Copiar").clicked() {
                    let text: String = self.log.iter().map(|(t, _, s)| format!("[{}] {}\n", t, s)).collect();
                    ui.ctx().copy_text(text);
                }
            });
        });
        if self.log_open {
            egui::ScrollArea::vertical().max_height(130.0).stick_to_bottom(true).auto_shrink([false, true]).show(ui, |ui| {
                for (t, l, s) in &self.log {
                    ui.label(RichText::new(format!("[{}] {}", t, s)).monospace().size(12.0).color(level_color(&p, *l)));
                }
            });
        }
    }

    fn confirm_ui(&mut self, ctx: &egui::Context) {
        let p = theme::pal(self.look);
        let mut decision: Option<bool> = None;
        if let Some(c) = &self.confirm {
            egui::Window::new(c.title.clone()).collapsible(false).resizable(false).anchor(egui::Align2::CENTER_CENTER, [0.0, 0.0]).show(ctx, |ui| {
                ui.set_max_width(560.0);
                for l in &c.lines {
                    ui.label(l);
                }
                ui.add_space(10.0);
                ui.horizontal(|ui| {
                    if ui.add(egui::Button::new(RichText::new(c.button.clone()).strong()).fill(p.accent.gamma_multiply(0.35))).clicked() {
                        decision = Some(true);
                    }
                    if ui.button("Cancelar").clicked() {
                        decision = Some(false);
                    }
                });
            });
        }
        match decision {
            Some(true) => {
                if let Some(c) = self.confirm.take() {
                    match c.action {
                        ConfirmAction::Recycle(paths) => self.run_recycle(ctx, paths),
                        ConfirmAction::CleanTarget(id) => self.start_cleanup(ctx, vec![id]),
                        ConfirmAction::RunCleanup(ids) => self.start_cleanup(ctx, ids),
                    }
                }
            }
            Some(false) => self.confirm = None,
            None => {}
        }
    }

    // ---------------------------------------------------------------- páginas simples
    fn page_home(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        self.mon.tick();
        ui.ctx().request_repaint_after(Duration::from_millis(1000));
        ui.heading("Início");
        ui.label(RichText::new("Visão rápida do PC agora. Os números abaixo são lidos do Windows em tempo real.").color(p.muted));
        ui.add_space(10.0);
        ui.columns(2, |cols| {
            card(&mut cols[0], p, |ui| {
                ui.label(RichText::new("Processador").strong());
                ui.label(RichText::new(self.mon.cpu_name.clone()).small().color(p.muted));
                ui.add_space(6.0);
                ui.add(egui::ProgressBar::new((self.mon.cpu / 100.0).clamp(0.0, 1.0)).text(format!("{:.0}% de uso", self.mon.cpu)).fill(p.accent));
                let (rect, _) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 46.0), Sense::hover());
                let painter = ui.painter_at(rect);
                painter.rect_filled(rect, 4, p.panel);
                if self.mon.cpu_hist.len() > 1 {
                    let n = self.mon.cpu_hist.len();
                    let pts: Vec<egui::Pos2> = self.mon.cpu_hist.iter().enumerate().map(|(i, v)| egui::pos2(rect.min.x + rect.width() * i as f32 / 89.0, rect.max.y - rect.height() * (v / 100.0).clamp(0.0, 1.0))).collect();
                    let _ = n;
                    painter.add(egui::Shape::line(pts, Stroke::new(1.5, p.accent)));
                }
            });
            card(&mut cols[1], p, |ui| {
                ui.label(RichText::new("Memória RAM").strong());
                let frac = if self.mon.mem_total > 0 { self.mon.mem_used as f32 / self.mon.mem_total as f32 } else { 0.0 };
                ui.label(RichText::new(format!("{} em uso de {}", fmt::bytes(self.mon.mem_used), fmt::bytes(self.mon.mem_total))).small().color(p.muted));
                ui.add_space(6.0);
                let col = if frac > 0.9 { p.bad } else if frac > 0.75 { p.warn } else { p.accent };
                ui.add(egui::ProgressBar::new(frac.clamp(0.0, 1.0)).text(format!("{:.0}%", frac * 100.0)).fill(col));
            });
        });
        ui.add_space(10.0);
        card(ui, p, |ui| {
            ui.label(RichText::new("Unidades").strong());
            ui.add_space(4.0);
            let drives = self.mon.drives.clone();
            for d in drives {
                let used = d.total.saturating_sub(d.free);
                let frac = if d.total > 0 { used as f32 / d.total as f32 } else { 0.0 };
                ui.horizontal(|ui| {
                    ui.label(RichText::new(format!("{}  {}", d.mount, if d.name.is_empty() { String::new() } else { d.name.clone() })).strong());
                    ui.label(RichText::new(format!("{} · {}", d.fs, if d.hdd { "HDD" } else { "SSD/NVMe" })).small().color(p.muted));
                });
                let col = if frac > 0.95 { p.bad } else if frac > 0.85 { p.warn } else { p.accent };
                ui.add(egui::ProgressBar::new(frac.clamp(0.0, 1.0)).text(format!("{} livres de {} ({:.0}% em uso)", fmt::bytes(d.free), fmt::bytes(d.total), frac * 100.0)).fill(col));
                ui.add_space(4.0);
            }
        });
        ui.add_space(10.0);
        ui.horizontal(|ui| {
            if ui.add(egui::Button::new(RichText::new("Analisar espaço do disco").strong()).min_size(Vec2::new(220.0, 36.0))).clicked() {
                self.page = Page::Storage;
            }
            if ui.add(egui::Button::new("Limpeza segura").min_size(Vec2::new(160.0, 36.0))).clicked() {
                self.page = Page::Cleanup;
                let c = ui.ctx().clone();
                self.start_cleanup_analysis(&c);
            }
            if ui.add(egui::Button::new("Ferramentas avançadas").min_size(Vec2::new(200.0, 36.0))).clicked() {
                self.page = Page::Tools;
            }
        });
    }

    fn page_tools(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        ui.heading("Ferramentas avançadas");
        ui.label(RichText::new("Gaming Runtime, ajustes, memória, discos/SSD e reparo, GPU, inicialização, histórico e automação. Estão no pacote WinTunex em PowerShell, embutido neste aplicativo, e serão migrados para Rust aos poucos.").color(p.muted));
        ui.add_space(10.0);
        let app_dir = self.app_dir.clone();
        let mut result: Option<Result<(), String>> = None;
        card(ui, p, |ui| {
            ui.label(RichText::new("Abrir uma ferramenta").strong());
            ui.add_space(6.0);
            let pages = [("Visão geral e saúde", "home"), ("Gaming Runtime", "gaming"), ("Ajustes", "tweaks"), ("Memória RAM", "memory"), ("Discos e SSD (saúde, teste, reparo)", "disk"), ("Inicialização", "startup"), ("GPU e jogos", "gpu"), ("Histórico e desfazer", "history"), ("Automação e relatórios", "automation")];
            ui.horizontal_wrapped(|ui| {
                for (name, id) in pages {
                    if ui.add(egui::Button::new(name).min_size(Vec2::new(0.0, 32.0))).clicked() {
                        result = Some(crate::ps::launch_gui(&app_dir, id));
                    }
                }
            });
            ui.add_space(8.0);
            if ui.button("Menu em texto (console)").clicked() {
                result = Some(crate::ps::launch_console(&app_dir));
            }
        });
        ui.add_space(8.0);
        ui.label(RichText::new(format!("Pacote embutido: {} arquivos, id {}. É extraído em %LOCALAPPDATA%\\WinTunex na primeira abertura. Licença, política e integridade (license.lic, policy.json, manifest) colocadas ao lado do .exe são aplicadas automaticamente.", crate::ps::file_count(), crate::ps::package_id())).small().color(p.muted));
        if let Some(r) = result {
            match r {
                Ok(()) => {
                    self.tools_msg = Some((Level::Ok, "Ferramenta aberta em outra janela.".into()));
                    self.add_log(Level::Ok, "Ferramenta PowerShell aberta.");
                }
                Err(e) => {
                    self.add_log(Level::Err, e.clone());
                    self.tools_msg = Some((Level::Err, e));
                }
            }
        }
        if let Some((l, m)) = &self.tools_msg {
            ui.add_space(8.0);
            ui.label(RichText::new(m.clone()).color(level_color(&p, *l)));
        }
    }

    fn page_about(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        ui.heading("Sobre e licença");
        ui.add_space(6.0);
        card(ui, p, |ui| {
            ui.label(RichText::new(format!("WinTunex {} (fase 1: núcleo em Rust + ferramentas em PowerShell)", VERSION)).strong());
            ui.label("Criado e de propriedade de Richard Cabanêz. © 2026. Todos os direitos reservados.");
            ui.add_space(6.0);
            ui.label(RichText::new("Sem telemetria: o aplicativo não envia dados para a internet.").color(p.good));
            ui.label(RichText::new("Esta fase ainda não valida a licença assinada (RSA) no lado Rust; a validação continua nas ferramentas em PowerShell.").small().color(p.muted));
        });
        ui.add_space(8.0);
        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.label(RichText::new(include_str!("../../../LICENCA.txt")).small().monospace());
        });
    }
}

impl eframe::App for WinTunexApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        self.draw(ui);
    }
}

impl WinTunexApp {
    /// Desenha um quadro (separado de `eframe::App::ui` para poder ser testado sem janela).
    pub fn draw(&mut self, ui: &mut egui::Ui) {
        let ctx = ui.ctx().clone();
        if self.page == Page::Cleanup && self.cleanup.rows.is_empty() && !self.cleanup.analyzing {
            self.start_cleanup_analysis(&ctx);
        }
        if let Some(d) = self.demo.take() {
            self.page = Page::Storage;
            self.start_scan(&ctx, d);
        }
        self.drain_msgs(&ctx);
        let p = theme::pal(self.look);

        egui::Panel::left("nav").exact_size(224.0).resizable(false).frame(egui::Frame::new().fill(p.panel).inner_margin(12)).show(ui, |ui| self.nav_ui(ui));
        egui::Panel::bottom("log").frame(egui::Frame::new().fill(p.panel).inner_margin(8)).show(ui, |ui| self.log_ui(ui));
        egui::CentralPanel::default().frame(egui::Frame::new().fill(p.bg).inner_margin(16)).show(ui, |ui| match self.page {
            Page::Home => self.page_home(ui),
            Page::Storage => self.page_storage(ui),
            Page::Cleanup => self.page_cleanup(ui),
            Page::Tools => egui::ScrollArea::vertical().show(ui, |ui| self.page_tools(ui)).inner,
            Page::About => self.page_about(ui),
        });
        self.confirm_ui(&ctx);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(app: &mut WinTunexApp, ctx: &egui::Context) {
        let mut input = egui::RawInput::default();
        input.screen_rect = Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(1180.0, 780.0)));
        let mut out = ctx.run_ui(input, |ui| app.draw(ui));
        out.textures_delta.clear();
    }

    fn pump(app: &mut WinTunexApp, ctx: &egui::Context, until: impl Fn(&WinTunexApp) -> bool) {
        for _ in 0..400 {
            frame(app, ctx);
            if until(app) {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("tempo esgotado esperando a condição");
    }

    fn mk(root: &Path, rel: &str, n: usize) {
        let p = root.join(rel);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, vec![0u8; n]).unwrap();
    }

    #[test]
    fn all_pages_render_and_flow_works() {
        let d = tempfile::tempdir().unwrap();
        mk(d.path(), "Jogos/big.pak", 4_000_000);
        mk(d.path(), "Jogos/sub/a.dll", 1_000_000);
        mk(d.path(), "Videos/filme.mkv", 3_000_000);
        for i in 0..60 {
            mk(d.path(), &format!("Docs/f{}.txt", i), 2000);
        }
        let ctx = egui::Context::default();
        let mut app = WinTunexApp::new();
        for look in [Look::Futuristic, Look::Clean] {
            app.look = look;
            theme::apply(&ctx, look);
            for pg in [Page::Home, Page::Cleanup, Page::Tools, Page::About, Page::Storage] {
                app.page = pg;
                frame(&mut app, &ctx);
                if pg == Page::Cleanup {
                    pump(&mut app, &ctx, |a| !a.cleanup.analyzing);
                }
            }
        }
        // leitura + mapa
        app.page = Page::Storage;
        app.start_scan(&ctx, d.path().to_path_buf());
        pump(&mut app, &ctx, |a| a.storage.running.is_none() && a.storage.result.is_some());
        frame(&mut app, &ctx);
        assert!(!app.storage.cells.is_empty(), "o mapa deve ter células");
        assert_eq!(app.storage.metas.len(), app.storage.cells.len());
        let total = app.storage.result.as_ref().unwrap().bytes;
        assert_eq!(total, 4_000_000 + 1_000_000 + 3_000_000 + 60 * 2000);
        // navega para dentro de uma pasta e redesenha
        app.storage.nav = vec![0];
        frame(&mut app, &ctx);
        assert!(app.storage.cells_key.as_ref().unwrap().0 == vec![0]);
        // seleção + confirmação (no Linux o caminho não tem unidade: é recusado, sem janela)
        let big = d.path().join("Jogos").join("big.pak");
        app.storage.sel.insert(big.clone());
        frame(&mut app, &ctx);
        app.request_recycle(vec![big.clone()]);
        if cfg!(windows) {
            assert!(app.confirm.is_some(), "no Windows um arquivo comum pede confirmação");
            app.confirm = None;
        } else {
            assert!(app.confirm.is_none(), "caminho sem unidade Windows não pode ser aceito");
        }
        // remoção do mapa depois de enviar à Lixeira (real=false => simulação não mexe)
        app.on_recycle_done(vec![big.clone()], true);
        assert_eq!(app.storage.result.as_ref().unwrap().bytes, total);
        app.on_recycle_done(vec![big.clone()], false);
        assert_eq!(app.storage.result.as_ref().unwrap().bytes, total - 4_000_000);
        assert!(app.storage.sel.is_empty());
        assert!(app.storage.edited && !app.storage.dirty);
        frame(&mut app, &ctx);
        // item fora do mapa marca "desatualizado"
        app.on_recycle_done(vec![d.path().join("nao/estava/no/mapa.bin")], false);
        assert!(app.storage.dirty);
        frame(&mut app, &ctx);
        // cancelar uma leitura nova não derruba nada
        app.start_scan(&ctx, d.path().to_path_buf());
        if let Some(r) = &app.storage.running {
            r.progress.cancel();
        }
        pump(&mut app, &ctx, |a| a.storage.running.is_none());
        frame(&mut app, &ctx);
    }

    #[test]
    fn simulation_cleanup_runs() {
        let ctx = egui::Context::default();
        let mut app = WinTunexApp::new();
        app.dry_run = true;
        app.start_cleanup(&ctx, vec!["user_temp", "recycle"]);
        pump(&mut app, &ctx, |a| !a.cleanup.running);
        assert!(app.log.iter().any(|(_, _, s)| s.contains("Poderia liberar")), "log: {:?}", app.log);
    }
}
