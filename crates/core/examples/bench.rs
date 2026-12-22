//! Mede a leitura de uma pasta: cargo run --release -p wintunex-core --example bench -- <pasta> [threads]
use wintunex_core::{fmt, scan};
fn main() {
    let mut a = std::env::args().skip(1);
    let path = a.next().unwrap_or_else(|| ".".into());
    let threads: usize = a.next().and_then(|t| t.parse().ok()).unwrap_or(0);
    let r = scan::scan(std::path::Path::new(&path), &scan::ScanOptions { threads, ..Default::default() }, &scan::Progress::new());
    println!(
        "{}: {} em {} arquivos e {} pastas | {:.2} s | {} arquivos/s | {} thread(s) | erros {} | links {}",
        r.root.display(), fmt::bytes(r.bytes), fmt::int(r.files), fmt::int(r.dirs), r.seconds, fmt::int(r.files_per_sec() as u64), r.threads, r.errors, r.skipped
    );
}
