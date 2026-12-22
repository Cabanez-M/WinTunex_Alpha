//! Analisador de espaço: leitura paralela, mapa colorido aninhado, candidatos à limpeza e Lixeira em lote.

use crate::app::{card, level_color, open_in_explorer, pill, Confirm, ConfirmAction, Level, Msg, WinTunexApp};
use crate::theme::{self, rgb, Pal};
use eframe::egui::{self, Align, Color32, FontId, Layout, RichText, Sense, Stroke, StrokeKind, Vec2};
use std::cell::RefCell;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};
use wintunex_core::advice::{advice_for, Class};
use wintunex_core::analysis::{find_candidates, Candidate};
use wintunex_core::cats::{CATS, CAT_COUNT};
use wintunex_core::fmt;
use wintunex_core::protect::protected_reason;
use wintunex_core::scan::{self, idx_of_path, node_at, path_of, remove_at, Kind, Node, Progress, ScanOptions, ScanResult};
use wintunex_core::system::{self, DriveInfo};
use wintunex_core::treemap::{hit_test, layout_nested, Cell, LayoutOptions, Rect};

const MAP_HEIGHT: f32 = 460.0;

pub struct RunningScan {
    pub progress: Arc<Progress>,
    pub root: PathBuf,
    pub started: Instant,
    pub drive_used: u64,
    pub id: u64,
}

pub struct CellMeta {
    pub path: Option<PathBuf>,
    pub fill: Color32,
    pub class: Option<Class>,
}

pub struct StorageState {
    pub drives: Vec<DriveInfo>,
    pub drives_at: Option<Instant>,
    pub path_input: String,
    pub running: Option<RunningScan>,
    pub run_counter: u64,
    pub result: Option<ScanResult>,
    pub drive_total: u64,
    pub drive_free: u64,
    pub is_drive_root: bool,
    pub nav: Vec<usize>,
    pub version: u64,
    pub cells: Vec<Cell>,
    pub metas: Vec<CellMeta>,
    pub cells_key: Option<(Vec<usize>, u32, u32, u64, u8)>,
    pub sel: BTreeSet<PathBuf>,
    pub candidates: Vec<Candidate>,
    pub dirty: bool,
    pub edited: bool,
    pub ctx_target: RefCell<Option<Vec<usize>>>,
    pub recycling: bool,
}

impl StorageState {
    pub fn new() -> StorageState {
        StorageState {
            drives: Vec::new(),
            drives_at: None,
            path_input: String::new(),
            running: None,
            run_counter: 0,
            result: None,
            drive_total: 0,
            drive_free: 0,
            is_drive_root: false,
            nav: Vec::new(),
            version: 0,
            cells: Vec::new(),
            metas: Vec::new(),
            cells_key: None,
            sel: BTreeSet::new(),
            candidates: Vec::new(),
            dirty: false,
            edited: false,
            ctx_target: RefCell::new(None),
            recycling: false,
        }
    }
}

enum Act {
    Scan(PathBuf),
    Pick,
    Cancel,
    SetNav(Vec<usize>),
    ToggleSel(PathBuf),
    ClearSel,
    Recycle(Vec<PathBuf>),
    Explorer(PathBuf, bool),
    CleanTarget(&'static str),
}

fn class_color(p: &Pal, c: Class) -> Color32 {
    match c {
        Class::Limpavel => p.good,
        Class::Revisar => p.warn,
        Class::NaoMexer => p.bad,
        Class::Info => p.accent,
    }
}

fn class_name(c: Class) -> &'static str {
    match c {
        Class::Limpavel => "dá para limpar",
        Class::Revisar => "revisar",
        Class::NaoMexer => "não mexer",
        Class::Info => "info",
    }
}

fn text_on(fill: Color32) -> Color32 {
    let l = 0.299 * fill.r() as f32 + 0.587 * fill.g() as f32 + 0.114 * fill.b() as f32;
    if l > 150.0 {
        Color32::from_rgb(10, 12, 18)
    } else {
        Color32::WHITE
    }
}

fn dominant_cat(n: &Node) -> usize {
    match &n.cats {
        Some(c) => (0..CAT_COUNT).max_by_key(|&i| c[i]).unwrap_or(CAT_COUNT - 1),
        None => CAT_COUNT - 1,
    }
}

fn short(s: &str, max: usize) -> String {
    let n = s.chars().count();
    if n <= max {
        return s.to_string();
    }
    let head: String = s.chars().take(max.saturating_sub(1)).collect();
    format!("{}…", head)
}

impl WinTunexApp {
    // ------------------------------------------------------------------ leitura
    pub fn start_scan(&mut self, ctx: &egui::Context, root: PathBuf) {
        if let Some(r) = &self.storage.running {
            r.progress.cancel();
        }
        if self.storage.drives.is_empty() {
            self.storage.drives = system::drives();
        }
        let drive = system::drive_of(&self.storage.drives, &root).cloned();
        let hdd = drive.as_ref().map(|d| d.hdd).unwrap_or(false);
        let is_root = root.parent().is_none();
        let (total, free) = drive.as_ref().map(|d| (d.total, d.free)).unwrap_or((0, 0));
        self.storage.run_counter += 1;
        let id = self.storage.run_counter;
        let progress = Progress::new();
        let opts = ScanOptions { threads: scan::auto_threads(hdd), ..Default::default() };
        self.storage.running = Some(RunningScan { progress: progress.clone(), root: root.clone(), started: Instant::now(), drive_used: if is_root { total.saturating_sub(free) } else { 0 }, id });
        self.storage.drive_total = total;
        self.storage.drive_free = free;
        self.storage.is_drive_root = is_root;
        self.add_log(Level::Info, format!("Lendo {} ({} thread(s){})…", root.display(), opts.threads, if hdd { ", HDD: leitura sequencial" } else { "" }));
        let sh = self.shared(ctx);
        std::thread::Builder::new()
            .name("wintunex-scan".into())
            .spawn(move || {
                let res = scan::scan(&root, &opts, &progress);
                sh.send(Msg::ScanDone(id, Box::new(res)));
            })
            .ok();
    }

    pub fn on_scan_done(&mut self, id: u64, r: ScanResult) {
        let current = self.storage.running.as_ref().map(|x| x.id);
        if current != Some(id) {
            return; // leitura antiga (cancelada por uma nova)
        }
        self.storage.running = None;
        self.add_log(
            if r.cancelled { Level::Warn } else { Level::Ok },
            format!(
                "{}: {} em {} arquivos e {} pastas ({:.1} s; {} arquivos/s; {} thread(s)){}.",
                r.root.display(),
                fmt::bytes(r.bytes),
                fmt::int(r.files),
                fmt::int(r.dirs),
                r.seconds,
                fmt::int(r.files_per_sec() as u64),
                r.threads,
                if r.cancelled { " — cancelada: valores parciais" } else { "" }
            ),
        );
        self.storage.candidates = find_candidates(&r.root, &r.tree, &self.targets, 20 * 1024 * 1024);
        self.storage.result = Some(r);
        self.storage.nav.clear();
        self.storage.version += 1;
        self.storage.sel.clear();
        self.storage.dirty = false;
        self.storage.edited = false;
        self.storage.cells_key = None;
    }

    // ------------------------------------------------------------------ Lixeira
    pub(crate) fn request_recycle(&mut self, paths: Vec<PathBuf>) {
        if paths.is_empty() {
            return;
        }
        if let Some(why) = self.policy.block_reason("sa_recycle") {
            self.add_log(Level::Warn, format!("Não enviado à Lixeira: {}.", why));
            return;
        }
        // aninhados (um dentro do outro) e protegidos saem da lista
        let mut ok: Vec<PathBuf> = Vec::new();
        let mut skipped: Vec<String> = Vec::new();
        for p in &paths {
            if let Some(why) = protected_reason(&p.to_string_lossy(), &self.sys_dirs) {
                skipped.push(format!("{} — {}", p.display(), why));
                continue;
            }
            if paths.iter().any(|o| o != p && p.starts_with(o)) {
                continue;
            }
            ok.push(p.clone());
        }
        for s in &skipped {
            self.add_log(Level::Warn, format!("Não enviado à Lixeira: {}", s));
        }
        if ok.is_empty() {
            return;
        }
        let mut lines = vec![format!("Enviar {} item(ns) para a Lixeira? (dá para restaurar de lá)", ok.len())];
        for p in ok.iter().take(8) {
            lines.push(format!("• {}", short(&p.to_string_lossy(), 90)));
        }
        if ok.len() > 8 {
            lines.push(format!("… e mais {}", ok.len() - 8));
        }
        if !skipped.is_empty() {
            lines.push(format!("({} item(ns) protegido(s) foram ignorados)", skipped.len()));
        }
        if self.dry_run {
            lines.push("Modo simulação ligado: nada será enviado.".into());
        }
        self.confirm = Some(Confirm { title: "Enviar para a Lixeira".into(), lines, button: "Enviar para a Lixeira".into(), action: ConfirmAction::Recycle(ok) });
    }

    pub fn run_recycle(&mut self, ctx: &egui::Context, paths: Vec<PathBuf>) {
        if self.storage.recycling {
            return;
        }
        self.storage.recycling = true;
        let dry = self.dry_run;
        let sys_dirs = self.sys_dirs.clone();
        let sh = self.shared(ctx);
        std::thread::spawn(move || {
            let mut done: Vec<PathBuf> = Vec::new();
            for p in paths {
                let ps = p.to_string_lossy().into_owned();
                if let Some(why) = protected_reason(&ps, &sys_dirs) {
                    sh.log(Level::Warn, format!("Não enviado à Lixeira: {} ({})", ps, why));
                    continue;
                }
                let meta = match std::fs::symlink_metadata(&p) {
                    Ok(m) => m,
                    Err(_) => {
                        sh.log(Level::Warn, format!("Não encontrado: {}", ps));
                        continue;
                    }
                };
                if meta.file_type().is_symlink() {
                    sh.log(Level::Warn, format!("Atalho/junção não é apagado por aqui: {}", ps));
                    continue;
                }
                if dry {
                    sh.log(Level::Sim, format!("[simulação] iria para a Lixeira: {}", ps));
                    continue;
                }
                if !system::is_fixed_drive(&p) {
                    sh.log(Level::Warn, format!("Unidade removível/de rede não tem Lixeira (a exclusão seria definitiva). Nada foi feito: {}", ps));
                    continue;
                }
                match system::send_to_recycle(&p) {
                    Ok(()) => {
                        sh.log(Level::Ok, format!("Enviado à Lixeira: {}", ps));
                        done.push(p);
                    }
                    Err(e) => sh.log(Level::Warn, format!("Não enviado à Lixeira ({}): {}", e, ps)),
                }
            }
            sh.send(Msg::RecycleDone { ok: done, simulated: dry });
        });
    }

    pub fn on_recycle_done(&mut self, ok: Vec<PathBuf>, simulated: bool) {
        self.storage.recycling = false;
        if simulated || ok.is_empty() {
            return;
        }
        let mut freed = 0u64;
        let mut not_in_map = false;
        if let Some(res) = self.storage.result.as_mut() {
            for p in &ok {
                let idx = idx_of_path(&res.root, &res.tree, p);
                match idx {
                    Some(i) if !i.is_empty() => {
                        if let Some(n) = node_at(&res.tree, &i) {
                            freed += n.size;
                        }
                        if !remove_at(&mut res.tree, &i) {
                            not_in_map = true;
                        }
                    }
                    _ => not_in_map = true,
                }
                res.top_files.retain(|t| !t.path.starts_with(p));
            }
            res.bytes = res.tree.size;
            res.files = res.tree.files;
        }
        for p in &ok {
            self.storage.sel.retain(|s| !s.starts_with(p));
        }
        // a navegação pode ter apontado para algo removido
        if let Some(res) = &self.storage.result {
            while !self.storage.nav.is_empty() && node_at(&res.tree, &self.storage.nav).is_none() {
                self.storage.nav.pop();
            }
            self.storage.candidates = find_candidates(&res.root, &res.tree, &self.targets, 20 * 1024 * 1024);
        }
        self.storage.version += 1;
        self.storage.edited = true;
        if not_in_map {
            self.storage.dirty = true;
        }
        self.add_log(Level::Ok, format!("{} item(ns) na Lixeira; o mapa foi atualizado ({} a menos). O espaço livre só aumenta quando a Lixeira for esvaziada.", ok.len(), fmt::bytes(freed)));
    }

    // ------------------------------------------------------------------ layout do mapa
    fn ensure_layout(&mut self, w: f32, h: f32) {
        let key = (self.storage.nav.clone(), w as u32, h as u32, self.storage.version, self.look as u8);
        if self.storage.cells_key.as_ref() == Some(&key) {
            return;
        }
        let p = theme::pal(self.look);
        let (cells, metas) = {
            let res = match &self.storage.result {
                Some(r) => r,
                None => return,
            };
            let view = match node_at(&res.tree, &self.storage.nav) {
                Some(v) => v,
                None => return,
            };
            let cells = layout_nested(view, Rect::new(0.0, 0.0, w, h), &LayoutOptions::default());
            let base = path_of(&res.root, &res.tree, &self.storage.nav).unwrap_or_else(|| res.root.clone());
            let metas: Vec<CellMeta> = cells
                .iter()
                .map(|c| {
                    let mut path = base.clone();
                    let mut n = view;
                    let mut named = true;
                    for &i in &c.path {
                        match n.children.get(i) {
                            Some(ch) => {
                                if ch.kind == Kind::Other {
                                    named = false;
                                } else {
                                    path.push(&ch.name);
                                }
                                n = ch;
                            }
                            None => break,
                        }
                    }
                    let fill = if c.container {
                        Color32::from_rgb(14, 17, 25)
                    } else {
                        match n.kind {
                            Kind::File => rgb(CATS[n.cat as usize].color).gamma_multiply(0.88),
                            Kind::Dir => rgb(CATS[dominant_cat(n)].color).gamma_multiply(0.62),
                            Kind::Other => Color32::from_rgb(55, 62, 76),
                        }
                    };
                    let class = if named { advice_for(&path.to_string_lossy(), &self.targets).map(|a| a.class) } else { None };
                    CellMeta { path: if named { Some(path) } else { None }, fill, class }
                })
                .collect();
            (cells, metas)
        };
        let _ = p;
        self.storage.cells = cells;
        self.storage.metas = metas;
        self.storage.cells_key = Some(key);
    }

    // ------------------------------------------------------------------ página
    pub fn page_storage(&mut self, ui: &mut egui::Ui) {
        let p = theme::pal(self.look);
        let ctx = ui.ctx().clone();
        if self.storage.drives_at.map(|t| t.elapsed() > Duration::from_secs(10)).unwrap_or(true) {
            self.storage.drives = system::drives();
            self.storage.drives_at = Some(Instant::now());
        }
        let mut acts: Vec<Act> = Vec::new();
        egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
            ui.heading("Analisador de espaço");
            ui.label(RichText::new("Veja quais pastas e arquivos mais ocupam o disco e o que dá para liberar com segurança. A leitura é paralela e só lê: nada é apagado sem você confirmar.").color(p.muted));
            ui.add_space(8.0);
            self.ui_pick(ui, p, &mut acts);
            ui.add_space(8.0);
            self.ui_progress(ui, p, &mut acts);
            if self.storage.result.is_some() && self.storage.running.is_none() {
                self.ui_result(ui, p, &mut acts);
            }
        });
        for a in acts {
            self.apply(&ctx, a);
        }
    }

    fn apply(&mut self, ctx: &egui::Context, a: Act) {
        match a {
            Act::Scan(root) => {
                if !root.is_dir() {
                    self.add_log(Level::Warn, format!("Pasta não encontrada: {}", root.display()));
                } else {
                    self.start_scan(ctx, root);
                }
            }
            Act::Pick => {
                #[cfg(windows)]
                {
                    if let Some(f) = rfd::FileDialog::new().set_title("Escolha a pasta para analisar").pick_folder() {
                        self.start_scan(ctx, f);
                    }
                }
                #[cfg(not(windows))]
                {
                    self.add_log(Level::Info, "Escolher pasta: digite o caminho no campo ao lado.");
                }
            }
            Act::Cancel => {
                if let Some(r) = &self.storage.running {
                    r.progress.cancel();
                    self.add_log(Level::Warn, "Cancelando a leitura…");
                }
            }
            Act::SetNav(n) => {
                self.storage.nav = n;
                self.storage.ctx_target.replace(None);
            }
            Act::ToggleSel(p) => {
                if !self.storage.sel.remove(&p) {
                    self.storage.sel.insert(p);
                }
            }
            Act::ClearSel => self.storage.sel.clear(),
            Act::Recycle(paths) => self.request_recycle(paths),
            Act::Explorer(p, select) => {
                if let Err(e) = open_in_explorer(&p, select) {
                    self.add_log(Level::Warn, e);
                }
            }
            Act::CleanTarget(id) => {
                if let Some(t) = self.targets.iter().find(|t| t.id == id) {
                    let mut lines = vec![format!("Limpar: {}", t.name)];
                    if !t.note.is_empty() {
                        lines.push(t.note.to_string());
                    }
                    if t.min_age_hours > 0 {
                        lines.push(format!("Arquivos modificados nas últimas {} h são preservados.", t.min_age_hours));
                    }
                    if t.recycle_bin {
                        lines.push("Apaga definitivamente o que está na Lixeira.".into());
                    }
                    if self.dry_run {
                        lines.push("Modo simulação ligado: nada será apagado.".into());
                    }
                    self.confirm = Some(Confirm { title: "Confirmar limpeza".into(), lines, button: "Limpar".into(), action: ConfirmAction::CleanTarget(t.id) });
                }
            }
        }
    }

    fn ui_pick(&mut self, ui: &mut egui::Ui, p: Pal, acts: &mut Vec<Act>) {
        let scanning = self.storage.running.is_some();
        card(ui, p, |ui| {
            ui.label(RichText::new("O que analisar").strong());
            ui.add_space(4.0);
            ui.horizontal_wrapped(|ui| {
                for d in &self.storage.drives {
                    if d.removable && d.total == 0 {
                        continue;
                    }
                    let txt = format!("{}   {} livres de {} {}", d.mount, fmt::bytes(d.free), fmt::bytes(d.total), if d.hdd { "· HDD" } else { "" });
                    if ui.add_enabled(!scanning, egui::Button::new(txt).min_size(Vec2::new(0.0, 30.0))).clicked() {
                        acts.push(Act::Scan(PathBuf::from(&d.mount)));
                    }
                }
            });
            ui.add_space(4.0);
            ui.horizontal_wrapped(|ui| {
                ui.label(RichText::new("Acesso rápido:").small().color(p.muted));
                for (name, path) in system::quick_folders() {
                    if ui.add_enabled(!scanning, egui::Button::new(name).small()).clicked() {
                        acts.push(Act::Scan(path));
                    }
                }
            });
            ui.add_space(4.0);
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.storage.path_input).hint_text("ou digite/cole um caminho, ex.: D:\\Jogos").desired_width(380.0));
                if ui.add_enabled(!scanning && !self.storage.path_input.trim().is_empty(), egui::Button::new("Analisar")).clicked() {
                    acts.push(Act::Scan(PathBuf::from(self.storage.path_input.trim())));
                }
                if cfg!(windows) && ui.add_enabled(!scanning, egui::Button::new("Escolher pasta…")).clicked() {
                    acts.push(Act::Pick);
                }
                if let Some(r) = &self.storage.result {
                    if ui.add_enabled(!scanning, egui::Button::new("Reanalisar")).clicked() {
                        acts.push(Act::Scan(r.root.clone()));
                    }
                }
            });
        });
    }

    fn ui_progress(&mut self, ui: &mut egui::Ui, p: Pal, acts: &mut Vec<Act>) {
        let run = match &self.storage.running {
            Some(r) => r,
            None => return,
        };
        let pr = &run.progress;
        let files = pr.files.load(Ordering::Relaxed);
        let dirs = pr.dirs.load(Ordering::Relaxed);
        let bytes = pr.bytes.load(Ordering::Relaxed);
        let secs = run.started.elapsed().as_secs_f64();
        let fps = if secs > 0.0 { files as f64 / secs } else { 0.0 };
        let cur = pr.current.lock().map(|g| g.clone()).unwrap_or_default();
        ui.ctx().request_repaint_after(Duration::from_millis(100));
        card(ui, p, |ui| {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label(RichText::new(format!("Lendo {}…", run.root.display())).strong());
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if ui.button("Cancelar").clicked() {
                        acts.push(Act::Cancel);
                    }
                });
            });
            if run.drive_used > 0 {
                let frac = (bytes as f64 / run.drive_used as f64).clamp(0.0, 1.0) as f32;
                ui.add(egui::ProgressBar::new(frac).text(format!("{} de ~{} em uso", fmt::bytes(bytes), fmt::bytes(run.drive_used))).fill(p.accent));
            }
            ui.label(format!("{} arquivos · {} pastas · {} · {} arquivos/s · {:.0} s", fmt::int(files), fmt::int(dirs), fmt::bytes(bytes), fmt::int(fps as u64), secs));
            ui.label(RichText::new(short(&cur, 110)).small().color(p.muted));
        });
    }

    fn ui_result(&mut self, ui: &mut egui::Ui, p: Pal, acts: &mut Vec<Act>) {
        // layout primeiro (precisa de &mut), depois só leitura
        let map_w = (ui.available_width() - 4.0).max(300.0);
        self.ensure_layout(map_w, MAP_HEIGHT);
        let res = match &self.storage.result {
            Some(r) => r,
            None => return,
        };
        let st = &self.storage;
        let view = match node_at(&res.tree, &st.nav) {
            Some(v) => v,
            None => return,
        };

        if st.dirty {
            card(ui, p, |ui| {
                ui.label(RichText::new("Algo foi removido que o mapa não acompanha: os tamanhos podem estar desatualizados. Clique em Reanalisar.").color(p.warn));
            });
            ui.add_space(8.0);
        }

        // ---- resumo
        card(ui, p, |ui| {
            ui.label(RichText::new(format!("{}  ·  {} em {} arquivos e {} pastas", res.root.display(), fmt::bytes(res.bytes), fmt::int(res.files), fmt::int(res.dirs))).strong());
            let mut meta = format!("Lido em {:.1} s ({} arquivos/s, {} thread(s))", res.seconds, fmt::int(res.files_per_sec() as u64), res.threads);
            if st.drive_total > 0 {
                meta += &format!("  ·  Unidade: {}, {} livres", fmt::bytes(st.drive_total), fmt::bytes(st.drive_free));
            }
            ui.label(RichText::new(meta).small().color(p.muted));
            if st.drive_total > 0 && st.is_drive_root {
                let used = st.drive_total.saturating_sub(st.drive_free);
                let frac = used as f32 / st.drive_total as f32;
                let col = if frac > 0.95 { p.bad } else if frac > 0.85 { p.warn } else { p.accent };
                ui.add(egui::ProgressBar::new(frac.clamp(0.0, 1.0)).text(format!("{} da unidade em uso", fmt::pct(used, st.drive_total))).fill(col));
                let unacc = used.saturating_sub(res.bytes);
                if unacc > 100 * 1024 * 1024 && !res.cancelled {
                    ui.label(RichText::new(format!("Há {} em uso na unidade que a leitura não alcançou: pontos de restauração, arquivos protegidos do sistema e metadados do NTFS. Execute como Administrador para ler mais.", fmt::bytes(unacc))).small().color(p.muted));
                }
            }
            if res.cancelled {
                pill(ui, "Leitura cancelada: valores parciais", p.warn);
            }
            if st.edited {
                ui.label(RichText::new("Itens enviados à Lixeira já saíram do mapa. O espaço livre da unidade só aumenta quando a Lixeira for esvaziada.").small().color(p.accent));
            }
            if res.errors > 0 {
                let ex = res.error_samples.first().map(|s| format!(" (ex.: {})", s)).unwrap_or_default();
                ui.label(RichText::new(format!("{} pasta(s)/arquivo(s) sem permissão ou em uso não foram lidos{}.", fmt::int(res.errors), ex)).small().color(p.muted));
            }
            if res.cloud_files > 0 {
                ui.label(RichText::new(format!("{} arquivo(s) só na nuvem ({}) não foram contados: não ocupam espaço no disco.", fmt::int(res.cloud_files), fmt::bytes(res.cloud_bytes))).small().color(p.muted));
            }
            if res.skipped > 0 {
                ui.label(RichText::new(format!("{} atalho(s)/junção(ões) foram ignorados para não contar o mesmo conteúdo duas vezes.", fmt::int(res.skipped))).small().color(p.muted));
            }
            ui.label(RichText::new("Tamanhos são os dos arquivos (como nas Propriedades). O Explorer pode mostrar 'tamanho em disco' diferente, e o WinSxS aparece maior que o real.").small().color(p.muted));
        });
        ui.add_space(8.0);

        // ---- barra de seleção
        if !st.sel.is_empty() {
            let selected: Vec<PathBuf> = st.sel.iter().cloned().collect();
            card(ui, p, |ui| {
                ui.horizontal(|ui| {
                    ui.label(RichText::new(format!("{} item(ns) selecionado(s)", selected.len())).strong().color(p.accent));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.add_enabled(!st.recycling, egui::Button::new(RichText::new("Enviar para a Lixeira").strong()).fill(p.bad.gamma_multiply(0.30))).clicked() {
                            acts.push(Act::Recycle(selected.clone()));
                        }
                        if ui.button("Limpar seleção").clicked() {
                            acts.push(Act::ClearSel);
                        }
                    });
                });
            });
            ui.add_space(8.0);
        }

        // ---- navegação (breadcrumb)
        ui.horizontal_wrapped(|ui| {
            if !st.nav.is_empty() && ui.button("↑ Subir").clicked() {
                acts.push(Act::SetNav(st.nav[..st.nav.len() - 1].to_vec()));
            }
            let mut n = &res.tree;
            let root_name = res.root.to_string_lossy().into_owned();
            if ui.add(egui::Button::new(RichText::new(root_name).strong()).frame(false)).clicked() {
                acts.push(Act::SetNav(Vec::new()));
            }
            for (k, &i) in st.nav.iter().enumerate() {
                ui.label("›");
                if let Some(c) = n.children.get(i) {
                    n = c;
                    if ui.add(egui::Button::new(c.name.clone()).frame(false)).clicked() {
                        acts.push(Act::SetNav(st.nav[..=k].to_vec()));
                    }
                }
            }
            ui.label(RichText::new(format!("  {}", fmt::bytes(view.size))).color(p.muted));
        });
        ui.add_space(4.0);

        // ---- mapa
        self.ui_treemap(ui, p, res, view, acts);
        ui.add_space(4.0);
        ui.label(RichText::new("Clique numa pasta para entrar; clique num arquivo (ou Ctrl+clique) para selecionar; botão direito para mais ações. Bordas: verde = dá para limpar, amarelo = revisar, vermelho = não mexer.").small().color(p.muted));
        ui.add_space(8.0);

        // ---- candidatos
        if !st.candidates.is_empty() {
            let total: u64 = st.candidates.iter().map(|c| c.bytes).sum();
            card(ui, p, |ui| {
                ui.label(RichText::new(format!("Dá para liberar com segurança (até {})", fmt::bytes(total))).strong().color(p.good));
                ui.add_space(4.0);
                for c in &st.candidates {
                    ui.horizontal(|ui| {
                        ui.vertical(|ui| {
                            ui.label(RichText::new(c.advice.label).strong());
                            ui.label(RichText::new(format!("{} — {}", short(&c.path.to_string_lossy(), 80), c.advice.text)).small().color(p.muted));
                        });
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            if let Some(id) = c.advice.cleanup {
                                if ui.add(egui::Button::new(RichText::new("Limpar").strong()).fill(p.accent.gamma_multiply(0.35))).clicked() {
                                    acts.push(Act::CleanTarget(id));
                                }
                            }
                            ui.label(RichText::new(fmt::bytes(c.bytes)).strong().color(p.good));
                        });
                    });
                    ui.separator();
                }
                ui.label(RichText::new("A Limpeza só apaga o que é seguro (temporários com mais de 24 h, caches recriáveis) e mostra o resultado no registro. Com 'Modo simulação' ligado, nada é apagado.").small().color(p.muted));
            });
            ui.add_space(8.0);
        }

        // ---- por tipo
        self.ui_types(ui, p, view);
        ui.add_space(8.0);

        // ---- maiores itens desta pasta
        card(ui, p, |ui| {
            ui.label(RichText::new("Maiores itens nesta pasta").strong());
            ui.add_space(4.0);
            let base = path_of(&res.root, &res.tree, &st.nav).unwrap_or_else(|| res.root.clone());
            for (i, c) in view.children.iter().enumerate().take(30) {
                let path = if c.kind == Kind::Other { None } else { Some(base.join(&c.name)) };
                self.item_row(ui, p, c, path, Some(i), view.size, acts);
            }
        });
        ui.add_space(8.0);

        // ---- maiores arquivos
        card(ui, p, |ui| {
            ui.label(RichText::new("Maiores arquivos (em toda a análise)").strong());
            ui.add_space(4.0);
            for t in res.top_files.iter().take(25) {
                ui.horizontal(|ui| {
                    let on = st.sel.contains(&t.path);
                    let mut chk = on;
                    if ui.checkbox(&mut chk, "").changed() {
                        acts.push(Act::ToggleSel(t.path.clone()));
                    }
                    ui.label(RichText::new(short(&t.path.to_string_lossy(), 100)).small());
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.small_button("Lixeira").clicked() {
                            acts.push(Act::Recycle(vec![t.path.clone()]));
                        }
                        if ui.small_button("Explorer").clicked() {
                            acts.push(Act::Explorer(t.path.clone(), true));
                        }
                        ui.label(RichText::new(fmt::bytes(t.size)).strong());
                    });
                });
            }
        });
        ui.add_space(20.0);
    }

    fn item_row(&self, ui: &mut egui::Ui, p: Pal, c: &Node, path: Option<PathBuf>, idx: Option<usize>, parent_size: u64, acts: &mut Vec<Act>) {
        let st = &self.storage;
        ui.horizontal(|ui| {
            if let Some(path) = &path {
                let mut chk = st.sel.contains(path);
                if ui.checkbox(&mut chk, "").changed() {
                    acts.push(Act::ToggleSel(path.clone()));
                }
            } else {
                ui.add_space(24.0);
            }
            let color = match c.kind {
                Kind::File => rgb(CATS[c.cat as usize].color),
                Kind::Dir => rgb(CATS[dominant_cat(c)].color).gamma_multiply(0.7),
                Kind::Other => Color32::from_rgb(90, 98, 112),
            };
            let (r, _) = ui.allocate_exact_size(Vec2::splat(12.0), Sense::hover());
            ui.painter().rect_filled(r, 3, color);
            let name = if c.kind == Kind::Dir { format!("{}/", short(&c.name, 47)) } else { short(&c.name, 48) };
            let advice = path.as_ref().and_then(|pp| advice_for(&pp.to_string_lossy(), &self.targets));
            ui.label(RichText::new(name).strong());
            if let Some(a) = &advice {
                pill(ui, a.label, class_color(&p, a.class));
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if let Some(path) = &path {
                    if ui.small_button("Lixeira").clicked() {
                        acts.push(Act::Recycle(vec![path.clone()]));
                    }
                    if ui.small_button("Explorer").clicked() {
                        acts.push(Act::Explorer(path.clone(), c.kind == Kind::File));
                    }
                    if c.kind == Kind::Dir && !c.children.is_empty() {
                        if let Some(i) = idx {
                            if ui.small_button("Abrir").clicked() {
                                let mut n = st.nav.clone();
                                n.push(i);
                                acts.push(Act::SetNav(n));
                            }
                        }
                    }
                    if let Some(a) = &advice {
                        if let Some(id) = a.cleanup {
                            if ui.small_button("Limpar").clicked() {
                                acts.push(Act::CleanTarget(id));
                            }
                        }
                    }
                }
                ui.label(RichText::new(format!("{}  ({})", fmt::bytes(c.size), fmt::pct(c.size, parent_size))).color(p.muted));
            });
        });
    }

    fn ui_types(&self, ui: &mut egui::Ui, p: Pal, view: &Node) {
        let cats = match &view.cats {
            Some(c) => c,
            None => return,
        };
        let total: u64 = cats.iter().sum();
        if total == 0 {
            return;
        }
        card(ui, p, |ui| {
            ui.label(RichText::new("Por tipo de arquivo (nesta pasta)").strong());
            ui.add_space(4.0);
            let (rect, _) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 16.0), Sense::hover());
            let mut order: Vec<usize> = (0..CAT_COUNT).filter(|&i| cats[i] > 0).collect();
            order.sort_by(|a, b| cats[*b].cmp(&cats[*a]));
            let mut x = rect.min.x;
            for &i in &order {
                let w = rect.width() * cats[i] as f32 / total as f32;
                let r = egui::Rect::from_min_size(egui::pos2(x, rect.min.y), Vec2::new(w.max(1.0), rect.height()));
                ui.painter().rect_filled(r, 0, rgb(CATS[i].color));
                x += w;
            }
            ui.add_space(6.0);
            ui.horizontal_wrapped(|ui| {
                for &i in &order {
                    let (r, _) = ui.allocate_exact_size(Vec2::splat(11.0), Sense::hover());
                    ui.painter().rect_filled(r, 3, rgb(CATS[i].color));
                    ui.label(format!("{} {} ({})", CATS[i].name, fmt::bytes(cats[i]), fmt::pct(cats[i], total)));
                    ui.add_space(8.0);
                }
            });
        });
    }

    fn ui_treemap(&self, ui: &mut egui::Ui, p: Pal, res: &ScanResult, view: &Node, acts: &mut Vec<Act>) {
        let st = &self.storage;
        let w = (ui.available_width() - 4.0).max(300.0);
        let (resp, painter) = ui.allocate_painter(Vec2::new(w, MAP_HEIGHT), Sense::click());
        let rect = resp.rect;
        painter.rect_filled(rect, 6, Color32::BLACK);
        if view.size == 0 || st.cells.is_empty() {
            painter.text(rect.center(), egui::Align2::CENTER_CENTER, "Nada para mostrar nesta pasta.", FontId::proportional(14.0), p.muted);
            return;
        }
        let hover = resp.hover_pos().filter(|_| resp.hovered()).and_then(|pos| hit_test(&st.cells, pos.x - rect.min.x, pos.y - rect.min.y));
        let font = FontId::proportional(12.0);
        let small = FontId::proportional(10.5);
        for (i, c) in st.cells.iter().enumerate() {
            let meta = match st.metas.get(i) {
                Some(m) => m,
                None => continue,
            };
            let node = match node_at(view, &c.path) {
                Some(n) => n,
                None => continue,
            };
            let r = egui::Rect::from_min_size(rect.min + Vec2::new(c.rect.x, c.rect.y), Vec2::new(c.rect.w, c.rect.h)).shrink(0.5);
            let selected = meta.path.as_ref().map(|pp| st.sel.contains(pp)).unwrap_or(false);
            let hovered = hover == Some(i);
            let fill = if hovered && !c.container { meta.fill.gamma_multiply(1.25) } else { meta.fill };
            painter.rect_filled(r, 2, fill);
            let (stroke_col, stroke_w) = match meta.class {
                Some(cl) => (class_color(&p, cl), 1.6),
                None => (Color32::from_black_alpha(200), 1.0),
            };
            painter.rect_stroke(r, 2, Stroke::new(stroke_w, stroke_col), StrokeKind::Inside);
            if selected {
                painter.rect_stroke(r.shrink(1.5), 2, Stroke::new(2.5, Color32::WHITE), StrokeKind::Inside);
            }
            let tc = if c.container { p.text } else { text_on(meta.fill) };
            let cp = painter.with_clip_rect(r);
            if c.container {
                cp.text(r.min + Vec2::new(5.0, 2.0), egui::Align2::LEFT_TOP, format!("{}  {}", short(&node.name, 40), fmt::bytes(node.size)), font.clone(), tc);
            } else if r.width() >= 46.0 && r.height() >= 16.0 {
                cp.text(r.min + Vec2::new(4.0, 2.0), egui::Align2::LEFT_TOP, short(&node.name, 28), font.clone(), tc);
                if r.height() >= 32.0 {
                    cp.text(r.min + Vec2::new(4.0, 16.0), egui::Align2::LEFT_TOP, fmt::bytes(node.size), small.clone(), tc.gamma_multiply(0.85));
                }
            }
        }

        // interação
        let ctrl = ui.input(|i| i.modifiers.command);
        let abs_of = |cell: usize| -> Vec<usize> {
            let mut a = st.nav.clone();
            a.extend_from_slice(&st.cells[cell].path);
            a
        };
        if resp.secondary_clicked() {
            *st.ctx_target.borrow_mut() = hover.map(abs_of);
        }
        if resp.clicked() {
            if let Some(h) = hover {
                let node = node_at(view, &st.cells[h].path);
                let path = st.metas.get(h).and_then(|m| m.path.clone());
                match (node, path) {
                    (Some(n), Some(pp)) => {
                        if n.kind == Kind::Dir && !ctrl {
                            acts.push(Act::SetNav(abs_of(h)));
                        } else {
                            acts.push(Act::ToggleSel(pp));
                        }
                    }
                    _ => {}
                }
            }
        }
        let resp = if let Some(h) = hover {
            if let (Some(node), Some(meta)) = (node_at(view, &st.cells[h].path), st.metas.get(h)) {
                let adv = meta.path.as_ref().and_then(|pp| advice_for(&pp.to_string_lossy(), &self.targets));
                resp.on_hover_ui_at_pointer(|ui| {
                    ui.set_max_width(380.0);
                    ui.label(RichText::new(&node.name).strong());
                    if let Some(pp) = &meta.path {
                        ui.label(RichText::new(short(&pp.to_string_lossy(), 70)).small().color(p.muted));
                    }
                    ui.label(format!("{}  ({} desta pasta)", fmt::bytes(node.size), fmt::pct(node.size, view.size)));
                    match node.kind {
                        Kind::File => {
                            ui.label(CATS[node.cat as usize].name);
                        }
                        Kind::Dir => {
                            ui.label(format!("{} arquivos", fmt::int(node.files)));
                        }
                        Kind::Other => {
                            ui.label("Itens pequenos agrupados.");
                        }
                    }
                    if let Some(a) = adv {
                        ui.add_space(4.0);
                        ui.label(RichText::new(format!("{} — {}", a.label, class_name(a.class))).color(class_color(&p, a.class)).strong());
                        ui.label(RichText::new(&a.text).small());
                    }
                })
            } else {
                resp
            }
        } else {
            resp
        };
        resp.context_menu(|ui| {
            let target = st.ctx_target.borrow().clone();
            let (node, path) = match &target {
                Some(t) => (node_at(&res.tree, t), path_of(&res.root, &res.tree, t)),
                None => (None, None),
            };
            match (node, path) {
                (Some(n), Some(pp)) => {
                    ui.label(RichText::new(format!("{} ({})", short(&n.name, 36), fmt::bytes(n.size))).strong());
                    ui.separator();
                    if n.kind == Kind::Dir && ui.button("Entrar na pasta").clicked() {
                        acts.push(Act::SetNav(target.clone().unwrap_or_default()));
                        ui.close();
                    }
                    if ui.button("Abrir no Explorer").clicked() {
                        acts.push(Act::Explorer(pp.clone(), n.kind == Kind::File));
                        ui.close();
                    }
                    let sel = st.sel.contains(&pp);
                    if ui.button(if sel { "Desmarcar" } else { "Selecionar" }).clicked() {
                        acts.push(Act::ToggleSel(pp.clone()));
                        ui.close();
                    }
                    if ui.button("Enviar para a Lixeira…").clicked() {
                        acts.push(Act::Recycle(vec![pp.clone()]));
                        ui.close();
                    }
                }
                _ => {
                    ui.label("Nada aqui.");
                }
            }
        });
        let _ = (Path::new(""), level_color);
    }
}
