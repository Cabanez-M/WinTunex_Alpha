//! Tema AMOLED (preto puro) em duas variações, como na versão PowerShell: Futurístico e Clean.

use eframe::egui::{self, Color32, Context, CornerRadius, Stroke};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Look {
    Futuristic,
    Clean,
}

#[derive(Clone, Copy)]
pub struct Pal {
    pub bg: Color32,
    pub panel: Color32,
    pub card: Color32,
    pub border: Color32,
    pub text: Color32,
    pub muted: Color32,
    pub accent: Color32,
    pub good: Color32,
    pub warn: Color32,
    pub bad: Color32,
}

pub fn pal(look: Look) -> Pal {
    match look {
        Look::Futuristic => Pal {
            bg: Color32::from_rgb(0, 0, 0),
            panel: Color32::from_rgb(6, 8, 14),
            card: Color32::from_rgb(12, 15, 24),
            border: Color32::from_rgb(30, 41, 59),
            text: Color32::from_rgb(226, 232, 240),
            muted: Color32::from_rgb(148, 163, 184),
            accent: Color32::from_rgb(34, 211, 238),
            good: Color32::from_rgb(34, 197, 94),
            warn: Color32::from_rgb(245, 158, 11),
            bad: Color32::from_rgb(239, 68, 68),
        },
        Look::Clean => Pal {
            bg: Color32::from_rgb(0, 0, 0),
            panel: Color32::from_rgb(10, 10, 10),
            card: Color32::from_rgb(20, 20, 22),
            border: Color32::from_rgb(44, 44, 48),
            text: Color32::from_rgb(240, 240, 242),
            muted: Color32::from_rgb(150, 150, 158),
            accent: Color32::from_rgb(96, 165, 250),
            good: Color32::from_rgb(52, 211, 153),
            warn: Color32::from_rgb(251, 191, 36),
            bad: Color32::from_rgb(248, 113, 113),
        },
    }
}

pub fn apply(ctx: &Context, look: Look) {
    let p = pal(look);
    let mut v = egui::Visuals::dark();
    v.panel_fill = p.bg;
    v.window_fill = p.card;
    v.extreme_bg_color = p.panel;
    v.faint_bg_color = p.panel;
    v.override_text_color = Some(p.text);
    v.hyperlink_color = p.accent;
    v.window_stroke = Stroke::new(1.0, p.border);
    v.selection.bg_fill = p.accent.gamma_multiply(0.35);
    v.selection.stroke = Stroke::new(1.0, p.accent);
    let r = CornerRadius::same(8);
    v.window_corner_radius = CornerRadius::same(12);
    v.widgets.noninteractive.bg_fill = p.card;
    v.widgets.noninteractive.weak_bg_fill = p.card;
    v.widgets.noninteractive.bg_stroke = Stroke::new(1.0, p.border);
    v.widgets.noninteractive.corner_radius = r;
    v.widgets.inactive.bg_fill = Color32::from_rgb(24, 28, 40);
    v.widgets.inactive.weak_bg_fill = Color32::from_rgb(24, 28, 40);
    v.widgets.inactive.bg_stroke = Stroke::new(1.0, p.border);
    v.widgets.inactive.corner_radius = r;
    v.widgets.hovered.bg_fill = p.accent.gamma_multiply(0.30);
    v.widgets.hovered.weak_bg_fill = p.accent.gamma_multiply(0.30);
    v.widgets.hovered.bg_stroke = Stroke::new(1.0, p.accent);
    v.widgets.hovered.corner_radius = r;
    v.widgets.active.bg_fill = p.accent.gamma_multiply(0.50);
    v.widgets.active.weak_bg_fill = p.accent.gamma_multiply(0.50);
    v.widgets.active.bg_stroke = Stroke::new(1.0, p.accent);
    v.widgets.active.corner_radius = r;
    ctx.set_visuals(v);
}

pub fn rgb(c: [u8; 3]) -> Color32 {
    Color32::from_rgb(c[0], c[1], c[2])
}
