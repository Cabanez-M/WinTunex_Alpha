//! Candidatos à limpeza: o que a Limpeza do WinTunex cobre dentro do mapa.

use crate::advice::{advice_for, Advice};
use crate::cleanup::Target;
use crate::scan::{Kind, Node};
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct Candidate {
    pub idx: Vec<usize>,
    pub path: PathBuf,
    pub bytes: u64,
    pub advice: Advice,
}

/// Percorre o mapa e soma o que a Limpeza cobre (não entra em pasta já coberta). Ordem decrescente.
pub fn find_candidates(root: &Path, tree: &Node, targets: &[Target], min_bytes: u64) -> Vec<Candidate> {
    let mut out = Vec::new();
    let mut stack: Vec<(Vec<usize>, PathBuf)> = vec![(Vec::new(), root.to_path_buf())];
    while let Some((idx, path)) = stack.pop() {
        let n = match crate::scan::node_at(tree, &idx) {
            Some(n) => n,
            None => continue,
        };
        if n.size < min_bytes {
            continue;
        }
        if let Some(a) = advice_for(&path.to_string_lossy(), targets) {
            if a.cleanup.is_some() {
                out.push(Candidate { idx, path, bytes: n.size, advice: a });
                continue;
            }
        }
        if n.kind == Kind::Dir {
            for (i, c) in n.children.iter().enumerate() {
                if c.kind == Kind::Other || c.size < min_bytes {
                    continue;
                }
                let mut ci = idx.clone();
                ci.push(i);
                stack.push((ci, path.join(&c.name)));
            }
        }
    }
    out.sort_by(|a, b| b.bytes.cmp(&a.bytes).then_with(|| a.path.cmp(&b.path)));
    out
}
