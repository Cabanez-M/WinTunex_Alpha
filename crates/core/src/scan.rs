//! Leitor de espaço em disco: percorre as pastas em paralelo (rayon) e monta uma árvore resumida.
//!
//! Regras (iguais às do analisador em PowerShell, para os números baterem):
//! - tamanhos lógicos (como nas Propriedades do Windows);
//! - links simbólicos e junções são ignorados (contados em `skipped`) para não contar duas vezes;
//! - arquivos só na nuvem (OneDrive etc.) não são contados (`cloud_files`/`cloud_bytes`);
//! - pastas sem permissão/em uso entram em `errors`;
//! - a árvore guarda só as `child_limit` maiores entradas de cada pasta; o resto vira "(outros N itens)".

use crate::cats::{category_of, CAT_COUNT};
use rayon::prelude::*;
use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    File,
    Dir,
    /// Entradas pequenas agrupadas: "(outros N itens)".
    Other,
}

#[derive(Clone, Debug)]
pub struct Node {
    pub name: String,
    pub size: u64,
    /// Arquivos dentro (para Dir/Other) ou 1 (File).
    pub files: u64,
    pub kind: Kind,
    /// Categoria (só File).
    pub cat: u8,
    /// Bytes por categoria dentro desta pasta (só Dir).
    pub cats: Option<Box<[u64; CAT_COUNT]>>,
    /// O conteúdo desta pasta não foi guardado (profundidade/limite de nós).
    pub truncated: bool,
    pub children: Vec<Node>,
}

impl Node {
    fn dir(name: String) -> Node {
        Node { name, size: 0, files: 0, kind: Kind::Dir, cat: 0, cats: None, truncated: false, children: Vec::new() }
    }
    pub fn is_dir(&self) -> bool {
        self.kind == Kind::Dir
    }
}

#[derive(Clone, Debug)]
pub struct ScanOptions {
    pub max_depth: usize,
    pub child_limit: usize,
    pub top_files: usize,
    pub max_nodes: usize,
    /// 0 = automático.
    pub threads: usize,
}

impl Default for ScanOptions {
    fn default() -> Self {
        ScanOptions { max_depth: 6, child_limit: 40, top_files: 100, max_nodes: 200_000, threads: 0 }
    }
}

/// Número de threads: SSD/desconhecido usa vários (a leitura de pastas é latência de I/O); HDD, 1.
pub fn auto_threads(hdd: bool) -> usize {
    if hdd {
        return 1;
    }
    let cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4);
    (cores * 2).clamp(4, 16)
}

/// Estado compartilhado com a interface (leitura enquanto o scan roda).
#[derive(Default)]
pub struct Progress {
    pub files: AtomicU64,
    pub dirs: AtomicU64,
    pub bytes: AtomicU64,
    pub errors: AtomicU64,
    pub skipped: AtomicU64,
    pub cloud_files: AtomicU64,
    pub cloud_bytes: AtomicU64,
    pub cancel: AtomicBool,
    pub finished: AtomicBool,
    pub current: Mutex<String>,
}

impl Progress {
    pub fn new() -> Arc<Progress> {
        Arc::new(Progress::default())
    }
    pub fn cancel(&self) {
        self.cancel.store(true, Ordering::Relaxed);
    }
}

#[derive(Clone, Debug)]
pub struct TopFile {
    pub path: PathBuf,
    pub size: u64,
}

#[derive(Clone, Debug)]
pub struct ScanResult {
    pub root: PathBuf,
    pub tree: Node,
    pub top_files: Vec<TopFile>,
    pub files: u64,
    pub dirs: u64,
    pub bytes: u64,
    pub errors: u64,
    pub error_samples: Vec<String>,
    pub skipped: u64,
    pub cloud_files: u64,
    pub cloud_bytes: u64,
    pub seconds: f64,
    pub threads: usize,
    pub cancelled: bool,
}

impl ScanResult {
    pub fn files_per_sec(&self) -> f64 {
        if self.seconds > 0.0 {
            self.files as f64 / self.seconds
        } else {
            0.0
        }
    }
}

struct Ctx<'a> {
    opts: &'a ScanOptions,
    p: &'a Progress,
    nodes: AtomicUsize,
    top: Mutex<BinaryHeap<Reverse<(u64, PathBuf)>>>,
    top_min: AtomicU64,
    err_samples: Mutex<Vec<String>>,
    dir_counter: AtomicU64,
}

#[cfg(windows)]
fn is_cloud_only(meta: &fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    // OFFLINE (0x1000) | RECALL_ON_OPEN (0x40000) | RECALL_ON_DATA_ACCESS (0x400000)
    meta.file_attributes() & (0x1000 | 0x40000 | 0x400000) != 0
}
#[cfg(not(windows))]
fn is_cloud_only(_meta: &fs::Metadata) -> bool {
    false
}

fn cmp_nodes(a: &Node, b: &Node) -> std::cmp::Ordering {
    b.size.cmp(&a.size).then_with(|| a.name.cmp(&b.name))
}

fn add_error(ctx: &Ctx, path: &Path) {
    ctx.p.errors.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut g) = ctx.err_samples.lock() {
        if g.len() < 5 {
            g.push(path.to_string_lossy().into_owned());
        }
    }
}

fn note_top(ctx: &Ctx, size: u64, path: PathBuf) {
    if ctx.opts.top_files == 0 || size <= ctx.top_min.load(Ordering::Relaxed) {
        return;
    }
    if let Ok(mut h) = ctx.top.lock() {
        h.push(Reverse((size, path)));
        if h.len() > ctx.opts.top_files {
            h.pop();
        }
        if h.len() >= ctx.opts.top_files {
            if let Some(Reverse((m, _))) = h.peek() {
                ctx.top_min.store(*m, Ordering::Relaxed);
            }
        }
    }
}

fn scan_dir(ctx: &Ctx, path: &Path, name: String, depth: usize) -> Node {
    let mut node = Node::dir(name);
    if ctx.p.cancel.load(Ordering::Relaxed) {
        return node;
    }
    let limit = ctx.opts.child_limit.max(1);
    let keep_detail = depth < ctx.opts.max_depth && ctx.nodes.load(Ordering::Relaxed) < ctx.opts.max_nodes;

    let n = ctx.dir_counter.fetch_add(1, Ordering::Relaxed);
    if n % 128 == 0 {
        if let Ok(mut g) = ctx.p.current.try_lock() {
            *g = path.to_string_lossy().into_owned();
        }
    }

    let rd = match fs::read_dir(path) {
        Ok(r) => r,
        Err(_) => {
            add_error(ctx, path);
            return node;
        }
    };

    let mut cats = [0u64; CAT_COUNT];
    let mut kept: Vec<Node> = Vec::new();
    let mut min_keep: u64 = 0;
    let mut pruned_size: u64 = 0;
    let mut pruned_count: u64 = 0;
    let mut subdirs: Vec<(PathBuf, String)> = Vec::new();

    for ent in rd {
        let ent = match ent {
            Ok(e) => e,
            Err(_) => {
                ctx.p.errors.fetch_add(1, Ordering::Relaxed);
                continue;
            }
        };
        let ft = match ent.file_type() {
            Ok(t) => t,
            Err(_) => {
                ctx.p.errors.fetch_add(1, Ordering::Relaxed);
                continue;
            }
        };
        if ft.is_symlink() {
            ctx.p.skipped.fetch_add(1, Ordering::Relaxed);
            continue;
        }
        if ft.is_dir() {
            subdirs.push((ent.path(), ent.file_name().to_string_lossy().into_owned()));
            continue;
        }
        let meta = match ent.metadata() {
            Ok(m) => m,
            Err(_) => {
                ctx.p.errors.fetch_add(1, Ordering::Relaxed);
                continue;
            }
        };
        let size = meta.len();
        if is_cloud_only(&meta) {
            ctx.p.cloud_files.fetch_add(1, Ordering::Relaxed);
            ctx.p.cloud_bytes.fetch_add(size, Ordering::Relaxed);
            continue;
        }
        let fname = ent.file_name();
        let fname_s = fname.to_string_lossy();
        let cat = category_of(&fname_s);
        node.size += size;
        node.files += 1;
        cats[cat as usize] += size;
        ctx.p.files.fetch_add(1, Ordering::Relaxed);
        ctx.p.bytes.fetch_add(size, Ordering::Relaxed);
        note_top(ctx, size, ent.path());

        if keep_detail {
            if kept.len() >= limit * 2 && size <= min_keep {
                pruned_size += size;
                pruned_count += 1;
            } else {
                kept.push(Node { name: fname_s.into_owned(), size, files: 1, kind: Kind::File, cat, cats: None, truncated: false, children: Vec::new() });
                if kept.len() > limit * 4 {
                    kept.sort_by(cmp_nodes);
                    for x in kept.drain(limit * 2..) {
                        pruned_size += x.size;
                        pruned_count += 1;
                    }
                    min_keep = kept.last().map(|x| x.size).unwrap_or(0);
                }
            }
        }
    }
    ctx.p.dirs.fetch_add(subdirs.len() as u64, Ordering::Relaxed);

    // Subpastas em paralelo (abaixo de certa profundidade segue sequencial no mesmo worker).
    let results: Vec<Node> = if subdirs.len() > 1 && depth < 12 {
        subdirs.par_iter().map(|(p, nm)| scan_dir(ctx, p, nm.clone(), depth + 1)).collect()
    } else {
        subdirs.iter().map(|(p, nm)| scan_dir(ctx, p, nm.clone(), depth + 1)).collect()
    };

    for r in results {
        node.size += r.size;
        node.files += r.files;
        if let Some(c) = &r.cats {
            for i in 0..CAT_COUNT {
                cats[i] += c[i];
            }
        }
        if keep_detail {
            kept.push(r);
        }
    }

    node.cats = Some(Box::new(cats));
    if !keep_detail {
        node.truncated = true;
        return node;
    }

    kept.sort_by(cmp_nodes);
    if kept.len() > limit {
        let rest = kept.split_off(limit);
        for x in rest {
            pruned_size += x.size;
            pruned_count += if x.kind == Kind::File { 1 } else { x.files.max(1) };
        }
    }
    if pruned_count > 0 {
        kept.push(Node {
            name: format!("(outros {} itens)", pruned_count),
            size: pruned_size,
            files: pruned_count,
            kind: Kind::Other,
            cat: 10,
            cats: None,
            truncated: false,
            children: Vec::new(),
        });
    }
    ctx.nodes.fetch_add(kept.len(), Ordering::Relaxed);
    node.children = kept;
    node
}

/// Lê `root` e devolve a árvore. Bloqueia até terminar (rode em outra thread); a interface lê `progress`.
pub fn scan(root: &Path, opts: &ScanOptions, progress: &Arc<Progress>) -> ScanResult {
    let t0 = Instant::now();
    let threads = if opts.threads == 0 { auto_threads(false) } else { opts.threads };
    let ctx = Ctx {
        opts,
        p: progress.as_ref(),
        nodes: AtomicUsize::new(0),
        top: Mutex::new(BinaryHeap::new()),
        top_min: AtomicU64::new(0),
        err_samples: Mutex::new(Vec::new()),
        dir_counter: AtomicU64::new(0),
    };
    let name = root.to_string_lossy().into_owned();
    let tree = match rayon::ThreadPoolBuilder::new().num_threads(threads).stack_size(16 * 1024 * 1024).build() {
        Ok(pool) => pool.install(|| scan_dir(&ctx, root, name.clone(), 0)),
        Err(_) => scan_dir(&ctx, root, name.clone(), 0),
    };
    let mut top: Vec<(u64, PathBuf)> = ctx.top.lock().map(|h| h.iter().map(|Reverse(x)| x.clone()).collect()).unwrap_or_default();
    top.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    let samples = ctx.err_samples.lock().map(|g| g.clone()).unwrap_or_default();
    let cancelled = progress.cancel.load(Ordering::Relaxed);
    let res = ScanResult {
        root: root.to_path_buf(),
        files: tree.files,
        dirs: progress.dirs.load(Ordering::Relaxed),
        bytes: tree.size,
        errors: progress.errors.load(Ordering::Relaxed),
        error_samples: samples,
        skipped: progress.skipped.load(Ordering::Relaxed),
        cloud_files: progress.cloud_files.load(Ordering::Relaxed),
        cloud_bytes: progress.cloud_bytes.load(Ordering::Relaxed),
        seconds: t0.elapsed().as_secs_f64(),
        threads,
        cancelled,
        top_files: top.into_iter().map(|(size, path)| TopFile { path, size }).collect(),
        tree,
    };
    progress.finished.store(true, Ordering::Relaxed);
    res
}

/// Caminho completo de um nó a partir da raiz e dos índices de filhos.
pub fn path_of(root: &Path, tree: &Node, idx: &[usize]) -> Option<PathBuf> {
    let mut p = root.to_path_buf();
    let mut n = tree;
    for &i in idx {
        n = n.children.get(i)?;
        if n.kind == Kind::Other {
            return None;
        }
        p.push(&n.name);
    }
    Some(p)
}

pub fn node_at<'a>(tree: &'a Node, idx: &[usize]) -> Option<&'a Node> {
    let mut n = tree;
    for &i in idx {
        n = n.children.get(i)?;
    }
    Some(n)
}

/// Remove do mapa (em memória) o item de `idx`, atualizando os totais dos ancestrais.
/// Não remove a raiz. Devolve `false` se o caminho não existe na árvore guardada.
pub fn remove_at(tree: &mut Node, idx: &[usize]) -> bool {
    if idx.is_empty() {
        return false;
    }
    fn rec(n: &mut Node, idx: &[usize]) -> Option<(u64, u64, Option<Box<[u64; CAT_COUNT]>>, u8, bool)> {
        let i = idx[0];
        if i >= n.children.len() {
            return None;
        }
        if idx.len() == 1 {
            let c = n.children.remove(i);
            if c.kind == Kind::Other {
                n.children.insert(i, c);
                return None;
            }
            let fcount = c.files;
            let mut cat_delta = c.cats.clone();
            let is_file = c.kind == Kind::File;
            let cat = c.cat;
            if is_file {
                cat_delta = None;
            }
            n.size = n.size.saturating_sub(c.size);
            n.files = n.files.saturating_sub(fcount);
            if let Some(cs) = n.cats.as_mut() {
                if is_file {
                    cs[cat as usize] = cs[cat as usize].saturating_sub(c.size);
                } else if let Some(d) = &cat_delta {
                    for k in 0..CAT_COUNT {
                        cs[k] = cs[k].saturating_sub(d[k]);
                    }
                }
            }
            return Some((c.size, fcount, cat_delta, cat, is_file));
        }
        let r = rec(&mut n.children[i], &idx[1..])?;
        n.size = n.size.saturating_sub(r.0);
        n.files = n.files.saturating_sub(r.1);
        if let Some(cs) = n.cats.as_mut() {
            if r.4 {
                cs[r.3 as usize] = cs[r.3 as usize].saturating_sub(r.0);
            } else if let Some(d) = &r.2 {
                for k in 0..CAT_COUNT {
                    cs[k] = cs[k].saturating_sub(d[k]);
                }
            }
        }
        Some(r)
    }
    rec(tree, idx).is_some()
}

/// Índices (a partir da raiz) do caminho `path`, se ele estiver guardado na árvore.
pub fn idx_of_path(root: &Path, tree: &Node, path: &Path) -> Option<Vec<usize>> {
    let rel = path.strip_prefix(root).ok()?;
    let mut idx = Vec::new();
    let mut n = tree;
    for comp in rel.components() {
        let name = comp.as_os_str().to_string_lossy().to_lowercase();
        let i = n.children.iter().position(|c| c.kind != Kind::Other && c.name.to_lowercase() == name)?;
        idx.push(i);
        n = &n.children[i];
    }
    Some(idx)
}
