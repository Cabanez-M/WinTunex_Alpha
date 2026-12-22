#![cfg_attr(windows, windows_subsystem = "windows")]
//! WinTunex 2.0 (fase 1): app nativo em Rust. © 2026 Richard Cabanêz. Todos os direitos reservados.

mod app;
mod cleanup_page;
mod ps;
mod storage;
mod theme;

fn main() -> eframe::Result<()> {
    // Só em desenvolvimento: WINTUNEX_SIZE=1180x1500 (capturas de tela).
    let mut size = [1180.0_f32, 780.0_f32];
    if cfg!(debug_assertions) {
        if let Ok(s) = std::env::var("WINTUNEX_SIZE") {
            if let Some((w, h)) = s.split_once('x') {
                if let (Ok(w), Ok(h)) = (w.parse(), h.parse()) {
                    size = [w, h];
                }
            }
        }
    }
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("WinTunex")
            .with_inner_size(size)
            .with_min_inner_size([900.0, 600.0]),
        ..Default::default()
    };
    eframe::run_native(
        "WinTunex",
        options,
        Box::new(|cc| {
            theme::apply(&cc.egui_ctx, theme::Look::Futuristic);
            Ok(Box::new(app::WinTunexApp::new()))
        }),
    )
}
