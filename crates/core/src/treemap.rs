//! Treemap "squarified" aninhado: pastas viram contêineres com cabeçalho e mostram o conteúdo dentro.

use crate::scan::{Kind, Node};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub fn new(x: f32, y: f32, w: f32, h: f32) -> Rect {
        Rect { x, y, w, h }
    }
    pub fn contains(&self, px: f32, py: f32) -> bool {
        px >= self.x && px < self.x + self.w && py >= self.y && py < self.y + self.h
    }
}

#[derive(Clone, Debug)]
pub struct Cell {
    /// Índices dos filhos a partir da pasta exibida (vazio = a própria pasta, nunca emitido).
    pub path: Vec<usize>,
    pub rect: Rect,
    pub depth: u8,
    /// Pasta que mostra o conteúdo dentro (o retângulo inclui o cabeçalho).
    pub container: bool,
}

pub struct LayoutOptions {
    pub max_depth: u8,
    pub max_cells: usize,
    pub min_size: f32,
    pub header: f32,
}

impl Default for LayoutOptions {
    fn default() -> Self {
        LayoutOptions { max_depth: 3, max_cells: 500, min_size: 7.0, header: 17.0 }
    }
}

fn worst_ratio(row: &[f64], sum: f64, short: f64) -> f64 {
    let max = row.iter().cloned().fold(f64::MIN, f64::max);
    let min = row.iter().cloned().fold(f64::MAX, f64::min);
    let s2 = short * short;
    let sum2 = sum * sum;
    f64::max(s2 * max / sum2, sum2 / (s2 * min))
}

/// Distribui `areas` (ordem decrescente, soma = área de `bounds`) em retângulos com proporção próxima de 1.
pub fn squarify(areas: &[f64], bounds: Rect) -> Vec<Rect> {
    let mut out: Vec<Rect> = Vec::with_capacity(areas.len());
    let (mut x, mut y, mut w, mut h) = (bounds.x as f64, bounds.y as f64, bounds.w as f64, bounds.h as f64);
    let mut i = 0;
    while i < areas.len() {
        let short = w.min(h);
        if short <= 0.0 {
            for _ in i..areas.len() {
                out.push(Rect::new(x as f32, y as f32, 0.0, 0.0));
            }
            break;
        }
        let mut j = i;
        let mut sum = 0.0;
        let mut best = f64::INFINITY;
        while j < areas.len() {
            let s2 = sum + areas[j];
            let worst = worst_ratio(&areas[i..=j], s2, short);
            if j > i && worst > best {
                break;
            }
            best = worst;
            sum = s2;
            j += 1;
        }
        let thick = sum / short;
        if w >= h {
            let mut yy = y;
            for k in i..j {
                let hh = areas[k] / thick;
                out.push(Rect::new(x as f32, yy as f32, thick as f32, hh as f32));
                yy += hh;
            }
            x += thick;
            w -= thick;
        } else {
            let mut xx = x;
            for k in i..j {
                let ww = areas[k] / thick;
                out.push(Rect::new(xx as f32, y as f32, ww as f32, thick as f32));
                xx += ww;
            }
            y += thick;
            h -= thick;
        }
        i = j;
    }
    out
}

/// Layout aninhado do conteúdo de `view` dentro de `bounds`.
pub fn layout_nested(view: &Node, bounds: Rect, opt: &LayoutOptions) -> Vec<Cell> {
    let mut cells: Vec<Cell> = Vec::new();
    let mut queue: std::collections::VecDeque<(Vec<usize>, Rect, u8)> = std::collections::VecDeque::new();
    queue.push_back((Vec::new(), bounds, 0));

    while let Some((path, rect, depth)) = queue.pop_front() {
        let node = match crate::scan::node_at(view, &path) {
            Some(n) => n,
            None => continue,
        };
        let items: Vec<(usize, &Node)> = node.children.iter().enumerate().filter(|(_, c)| c.size > 0).collect();
        let total: f64 = items.iter().map(|(_, c)| c.size as f64).sum();
        if items.is_empty() || total <= 0.0 || rect.w < 1.0 || rect.h < 1.0 {
            continue;
        }
        let area = rect.w as f64 * rect.h as f64;
        let areas: Vec<f64> = items.iter().map(|(_, c)| c.size as f64 / total * area).collect();
        let rects = squarify(&areas, rect);
        for ((idx, child), r) in items.iter().zip(rects.iter()) {
            if r.w < opt.min_size || r.h < opt.min_size {
                continue;
            }
            let mut cpath = path.clone();
            cpath.push(*idx);
            let budget_left = cells.len() + queue.len() < opt.max_cells;
            let can_nest = child.kind == Kind::Dir
                && depth + 1 < opt.max_depth
                && !child.children.is_empty()
                && budget_left
                && r.w >= 80.0
                && r.h >= opt.header + 34.0;
            if can_nest {
                cells.push(Cell { path: cpath.clone(), rect: *r, depth, container: true });
                let inner = Rect::new(r.x + 1.0, r.y + opt.header, r.w - 2.0, r.h - opt.header - 1.0);
                queue.push_back((cpath, inner, depth + 1));
            } else if cells.len() < opt.max_cells {
                cells.push(Cell { path: cpath, rect: *r, depth, container: false });
            }
        }
    }
    cells
}

/// Célula mais profunda (a de menor área) que contém o ponto.
pub fn hit_test(cells: &[Cell], px: f32, py: f32) -> Option<usize> {
    let mut best: Option<usize> = None;
    for (i, c) in cells.iter().enumerate() {
        if c.rect.contains(px, py) {
            match best {
                Some(b) if cells[b].depth >= c.depth => {}
                _ => best = Some(i),
            }
        }
    }
    best
}
