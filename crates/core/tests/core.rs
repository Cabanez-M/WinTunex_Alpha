use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};
use wintunex_core::advice::{advice_for, cleanup_covers, Class};
use wintunex_core::cats::category_of;
use wintunex_core::cleanup::{self, WinEnv};
use wintunex_core::policy::Policy;
use wintunex_core::protect::protected_reason;
use wintunex_core::scan::{self, node_at, path_of, remove_at, Kind, Node, Progress, ScanOptions};
use wintunex_core::treemap::{hit_test, layout_nested, squarify, LayoutOptions, Rect};

fn mk(root: &Path, rel: &str, bytes: usize) {
    let p = root.join(rel);
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, vec![0u8; bytes]).unwrap();
}

fn sample_tree() -> (tempfile::TempDir, u64) {
    let d = tempfile::tempdir().unwrap();
    let r = d.path();
    mk(r, "a/big.bin", 5_000_000);
    mk(r, "a/small.txt", 10);
    mk(r, "b/c/d/deep.mp4", 3_000_000);
    mk(r, "b/mid.zip", 1_000_000);
    for i in 0..100 {
        mk(r, &format!("many/f{:03}.dat", i), 1024);
    }
    mk(r, "l1/l2/l3/l4/l5/l6/l7/l8/bottom.iso", 2_000_000);
    fs::create_dir_all(r.join("empty")).unwrap();
    let expected = 5_000_000 + 10 + 3_000_000 + 1_000_000 + 100 * 1024 + 2_000_000;
    (d, expected)
}

fn run(root: &Path, opts: &ScanOptions) -> scan::ScanResult {
    scan::scan(root, opts, &Progress::new())
}

#[test]
fn categories() {
    assert_eq!(category_of("filme.MKV"), 0);
    assert_eq!(category_of("foto.jpeg"), 1);
    assert_eq!(category_of("setup.exe"), 5);
    assert_eq!(category_of("disk.vhdx"), 6);
    assert_eq!(category_of("log.tmp"), 9);
    assert_eq!(category_of("Makefile"), 10);
    assert_eq!(category_of(".gitignore"), 10);
    assert_eq!(category_of("a.extensaomuitolonga"), 10);
}

#[test]
fn scan_totals_and_tree() {
    let (d, expected) = sample_tree();
    let r = run(d.path(), &ScanOptions { threads: 4, ..Default::default() });
    assert!(!r.cancelled);
    assert_eq!(r.bytes, expected);
    assert_eq!(r.tree.size, expected);
    assert_eq!(r.files, 100 + 5);
    assert_eq!(r.errors, 0);
    // a soma dos filhos (inclui "outros") fecha com o total da pasta
    fn check(n: &Node) {
        if n.is_dir() && !n.children.is_empty() {
            let s: u64 = n.children.iter().map(|c| c.size).sum();
            assert_eq!(s, n.size, "pasta {}", n.name);
            let f: u64 = n.children.iter().map(|c| c.files).sum();
            assert_eq!(f, n.files, "arquivos em {}", n.name);
            for c in &n.children {
                check(c);
            }
        }
        if let Some(c) = &n.cats {
            if !n.truncated || n.children.is_empty() {
                assert_eq!(c.iter().sum::<u64>(), n.size, "categorias em {}", n.name);
            }
        }
    }
    check(&r.tree);
    // o maior filho da raiz é "a" (5 MB) e os filhos vêm em ordem decrescente
    assert_eq!(r.tree.children[0].name, "a");
    assert!(r.tree.children.windows(2).all(|w| w[0].size >= w[1].size));
    // top files
    assert_eq!(r.top_files[0].size, 5_000_000);
    assert!(r.top_files[0].path.ends_with("big.bin"));
    assert!(r.top_files.windows(2).all(|w| w[0].size >= w[1].size));
    // categorias da raiz: vídeo 3 MB, compactado 1 MB, ISO 2 MB
    let c = r.tree.cats.as_ref().unwrap();
    assert_eq!(c[0], 3_000_000);
    assert_eq!(c[4], 1_000_000);
    assert_eq!(c[6], 2_000_000);
}

#[test]
fn parallel_equals_sequential() {
    let d = tempfile::tempdir().unwrap();
    for i in 0..40 {
        for j in 0..10 {
            for k in 0..8 {
                mk(d.path(), &format!("d{}/s{}/f{}.bin", i, j, k), 100 + i * 7 + j * 3 + k);
            }
        }
    }
    let a = run(d.path(), &ScanOptions { threads: 1, child_limit: 5, ..Default::default() });
    let b = run(d.path(), &ScanOptions { threads: 8, child_limit: 5, ..Default::default() });
    assert_eq!(a.bytes, b.bytes);
    assert_eq!(a.files, b.files);
    assert_eq!(a.dirs, b.dirs);
    assert_eq!(a.files, 3200);
    fn flat(n: &Node, out: &mut Vec<(String, u64, u64)>) {
        out.push((n.name.clone(), n.size, n.files));
        for c in &n.children {
            flat(c, out);
        }
    }
    let (mut fa, mut fb) = (vec![], vec![]);
    flat(&a.tree, &mut fa);
    flat(&b.tree, &mut fb);
    // nomes das pastas raiz diferem só no caminho temporário igual -> mesma árvore
    assert_eq!(fa, fb);
    assert_eq!(a.top_files.iter().map(|t| t.size).collect::<Vec<_>>(), b.top_files.iter().map(|t| t.size).collect::<Vec<_>>());
}

#[test]
fn child_limit_and_depth() {
    let (d, expected) = sample_tree();
    let r = run(d.path(), &ScanOptions { child_limit: 4, max_depth: 2, ..Default::default() });
    assert_eq!(r.bytes, expected);
    let many = r.tree.children.iter().find(|c| c.name == "many").expect("many");
    // 100 arquivos, limite 4 => 4 + "(outros 96 itens)"
    assert_eq!(many.children.len(), 5);
    let other = many.children.last().unwrap();
    assert_eq!(other.kind, Kind::Other);
    assert_eq!(other.files, 96);
    assert_eq!(many.children.iter().map(|c| c.size).sum::<u64>(), many.size);
    // profundidade: l1/l2 está no limite -> l2 truncado, tamanho preservado
    let l1 = r.tree.children.iter().find(|c| c.name == "l1").unwrap();
    let l2 = &l1.children[0];
    assert!(l2.truncated && l2.children.is_empty());
    assert_eq!(l2.size, 2_000_000);
}

#[cfg(unix)]
#[test]
fn symlinks_are_skipped() {
    let (d, expected) = sample_tree();
    std::os::unix::fs::symlink(d.path().join("a"), d.path().join("linkdir")).unwrap();
    std::os::unix::fs::symlink(d.path().join("a/big.bin"), d.path().join("linkfile")).unwrap();
    let r = run(d.path(), &ScanOptions::default());
    assert_eq!(r.bytes, expected);
    assert_eq!(r.skipped, 2);
}

#[test]
fn cancel_stops_early() {
    let d = tempfile::tempdir().unwrap();
    for i in 0..50 {
        mk(d.path(), &format!("d{}/f.bin", i), 10);
    }
    let p = Progress::new();
    p.cancel();
    let r = scan::scan(d.path(), &ScanOptions::default(), &p);
    assert!(r.cancelled);
    assert_eq!(r.files, 0);
}

#[test]
fn unreadable_root_counts_error() {
    let r = run(Path::new("/caminho/que/nao/existe"), &ScanOptions::default());
    assert_eq!(r.errors, 1);
    assert_eq!(r.bytes, 0);
}

#[test]
fn remove_updates_ancestors() {
    let (d, expected) = sample_tree();
    let mut r = run(d.path(), &ScanOptions::default());
    // acha b/c/d/deep.mp4 pelos nomes
    let mut idx = vec![];
    let mut n: &Node = &r.tree;
    for part in ["b", "c", "d", "deep.mp4"] {
        let i = n.children.iter().position(|c| c.name == part).unwrap();
        idx.push(i);
        n = &n.children[i];
    }
    let p = path_of(d.path(), &r.tree, &idx).unwrap();
    assert!(p.ends_with("deep.mp4"));
    assert!(remove_at(&mut r.tree, &idx));
    assert_eq!(r.tree.size, expected - 3_000_000);
    let b = r.tree.children.iter().find(|c| c.name == "b").unwrap();
    assert_eq!(b.size, 1_000_000);
    assert_eq!(r.tree.cats.as_ref().unwrap()[0], 0, "vídeos saíram das categorias da raiz");
    assert!(!remove_at(&mut r.tree, &[]));
    assert!(node_at(&r.tree, &[999]).is_none());
}

fn assert_no_overlap(rs: &[Rect]) {
    for i in 0..rs.len() {
        for j in (i + 1)..rs.len() {
            let (a, b) = (rs[i], rs[j]);
            let ox = (a.x + a.w).min(b.x + b.w) - a.x.max(b.x);
            let oy = (a.y + a.h).min(b.y + b.h) - a.y.max(b.y);
            assert!(!(ox > 0.01 && oy > 0.01), "sobreposição entre {} e {}", i, j);
        }
    }
}

#[test]
fn squarify_invariants() {
    let bounds = Rect::new(10.0, 20.0, 800.0, 400.0);
    let sizes = [500.0, 300.0, 200.0, 120.0, 90.0, 60.0, 30.0, 10.0];
    let total: f64 = sizes.iter().sum();
    let area = 800.0 * 400.0;
    let areas: Vec<f64> = sizes.iter().map(|s| s / total * area).collect();
    let rs = squarify(&areas, bounds);
    assert_eq!(rs.len(), sizes.len());
    let sum: f64 = rs.iter().map(|r| r.w as f64 * r.h as f64).sum();
    assert!((sum - area).abs() / area < 1e-3);
    for r in &rs {
        assert!(r.x >= bounds.x - 0.01 && r.y >= bounds.y - 0.01);
        assert!(r.x + r.w <= bounds.x + bounds.w + 0.01 && r.y + r.h <= bounds.y + bounds.h + 0.01);
    }
    for (r, a) in rs.iter().zip(areas.iter()) {
        assert!((r.w as f64 * r.h as f64 - a).abs() / a < 1e-2);
    }
    assert_no_overlap(&rs);
}

#[test]
fn nested_layout_invariants() {
    let (d, _) = sample_tree();
    let r = run(d.path(), &ScanOptions::default());
    let b = Rect::new(0.0, 0.0, 900.0, 500.0);
    let cells = layout_nested(&r.tree, b, &LayoutOptions::default());
    assert!(!cells.is_empty());
    for c in &cells {
        assert!(c.rect.x >= -0.01 && c.rect.y >= -0.01 && c.rect.x + c.rect.w <= 900.01 && c.rect.y + c.rect.h <= 500.01);
        assert!(node_at(&r.tree, &c.path).is_some());
    }
    // células do mesmo nível pai não se sobrepõem
    let top: Vec<Rect> = cells.iter().filter(|c| c.path.len() == 1).map(|c| c.rect).collect();
    assert_no_overlap(&top);
    // há pelo menos um contêiner (pasta grande mostra o conteúdo)
    assert!(cells.iter().any(|c| c.container));
    // um filho de contêiner fica dentro do contêiner
    for c in cells.iter().filter(|c| c.path.len() == 2) {
        let parent = cells.iter().find(|p| p.path == c.path[..1] && p.container).expect("pai contêiner");
        assert!(c.rect.x >= parent.rect.x - 0.01 && c.rect.y >= parent.rect.y - 0.01);
        assert!(c.rect.x + c.rect.w <= parent.rect.x + parent.rect.w + 0.01);
        assert!(c.rect.y + c.rect.h <= parent.rect.y + parent.rect.h + 0.01);
    }
    // hit-test devolve a célula mais profunda
    let deep = cells.iter().position(|c| c.path.len() == 2).expect("célula aninhada");
    let cx = cells[deep].rect.x + cells[deep].rect.w / 2.0;
    let cy = cells[deep].rect.y + cells[deep].rect.h / 2.0;
    assert_eq!(cells[hit_test(&cells, cx, cy).unwrap()].depth, cells[deep].depth);
    // teto de células
    let capped = layout_nested(&r.tree, b, &LayoutOptions { max_cells: 3, ..Default::default() });
    assert!(capped.len() <= 3);
}

fn win_env() -> WinEnv {
    WinEnv {
        local: PathBuf::from("C:\\Users\\richa\\AppData\\Local"),
        system_root: PathBuf::from("C:\\Windows"),
        program_data: PathBuf::from("C:\\ProgramData"),
        temp: PathBuf::from("C:\\Users\\richa\\AppData\\Local\\Temp"),
    }
}

#[test]
fn advice_coverage() {
    let t = cleanup::targets(&win_env());
    let a = |p: &str| advice_for(p, &t);
    // o caso do print: LocalService\Temp NÃO tem botão Limpar
    let x = a("C:\\Windows\\ServiceProfiles\\LocalService\\AppData\\Local\\Temp").unwrap();
    assert!(x.cleanup.is_none() && x.class == Class::Revisar);
    assert_eq!(a("C:\\Windows\\LiveKernelReports").unwrap().cleanup, Some("crash"));
    assert_eq!(a("C:\\Users\\richa\\AppData\\Local\\Temp").unwrap().cleanup, Some("user_temp"));
    assert_eq!(a("c:\\users\\RICHA\\appdata\\local\\temp\\").unwrap().cleanup, Some("user_temp"));
    let outro = a("C:\\Users\\outro\\AppData\\Local\\Temp").unwrap();
    assert!(outro.cleanup.is_none() && outro.class == Class::Revisar);
    assert!(a("C:\\Users\\richa\\AppData\\Local\\Google\\Chrome\\User Data\\Profile 1\\Cache").unwrap().cleanup.is_none());
    assert_eq!(a("C:\\Users\\richa\\AppData\\Local\\Google\\Chrome\\User Data\\Default\\Cache").unwrap().cleanup, Some("browser"));
    assert_eq!(a("C:\\Windows\\Temp\\x").unwrap().cleanup, Some("win_temp"));
    assert_eq!(a("C:\\$Recycle.Bin").unwrap().cleanup, Some("recycle"));
    assert_eq!(a("D:\\SteamLibrary\\steamapps\\common\\Jogo").unwrap().class, Class::Revisar);
    assert_eq!(a("C:\\pagefile.sys").unwrap().class, Class::NaoMexer);
    assert!(a("C:\\Users\\richa\\Documents\\algo").is_none());
    assert!(cleanup_covers(&t, "recycle", "qualquer"));
    assert!(!cleanup_covers(&t, "inexistente", "C:\\x"));
}

#[test]
fn every_rule_cleanup_id_exists() {
    let t = cleanup::targets(&win_env());
    for id in ["recycle", "wu_cache", "crash", "win_temp", "user_temp", "shader", "browser"] {
        assert!(t.iter().any(|x| x.id == id), "alvo {}", id);
    }
    let crash = t.iter().find(|x| x.id == "crash").unwrap();
    assert!(crash.paths.iter().any(|p| p.to_string_lossy().ends_with("LiveKernelReports")));
}

#[test]
fn protection() {
    let sys = vec!["C:\\Windows".to_string(), "C:\\Program Files".to_string(), "D:\\Apps".to_string()];
    let p = |s: &str| protected_reason(s, &sys);
    assert!(p("C:\\Windows\\System32").is_some());
    assert!(p("C:\\").is_some() && p("C:").is_some());
    assert!(p("\\\\servidor\\share\\x").is_some());
    assert!(p("C:\\Users").is_some() && p("C:\\Users\\richa").is_some());
    assert!(p("C:\\Users\\richa\\AppData").is_some() && p("C:\\Users\\richa\\AppData\\Local").is_some());
    assert!(p("C:\\hiberfil.sys").is_some());
    assert!(p("C:\\Program Files (x86)\\X").is_some());
    assert!(p("D:\\Apps\\Foo").is_some());
    assert!(p("relativo\\x").is_some());
    assert!(p("C:\\Users\\richa\\Downloads\\instalador.exe").is_none());
    assert!(p("D:\\Videos\\antigo.mkv").is_none());
    assert!(p("C:\\Users\\richa\\AppData\\Local\\Temp\\lixo").is_none());
}

fn set_age(p: &Path, hours: u64) {
    let f = File::options().write(true).open(p).unwrap();
    f.set_modified(SystemTime::now() - Duration::from_secs(hours * 3600)).unwrap();
}

#[test]
fn cleanup_respects_age_and_dry_run() {
    let d = tempfile::tempdir().unwrap();
    mk(d.path(), "novo.bin", 1000);
    mk(d.path(), "velho.bin", 2000);
    mk(d.path(), "sub/velho2.bin", 500);
    mk(d.path(), "sub/novo2.bin", 100);
    set_age(&d.path().join("velho.bin"), 72);
    set_age(&d.path().join("sub/velho2.bin"), 72);
    let mut t = cleanup::targets(&win_env()).into_iter().find(|t| t.id == "user_temp").unwrap();
    t.paths = vec![d.path().to_path_buf()];
    let now = SystemTime::now();
    // simulação: nada some
    let sim = cleanup::run(&t, true, now);
    assert!(sim.simulated && sim.removed == 2 && sim.freed == 2500 && sim.preserved_recent == 2);
    assert!(d.path().join("velho.bin").exists());
    assert_eq!(cleanup::analyze(&t, now), (2500, 2));
    // real
    let rep = cleanup::run(&t, false, now);
    assert_eq!((rep.removed, rep.freed, rep.preserved_recent, rep.failed), (2, 2500, 2, 0));
    assert!(d.path().join("novo.bin").exists() && d.path().join("sub/novo2.bin").exists());
    assert!(!d.path().join("velho.bin").exists() && !d.path().join("sub/velho2.bin").exists());
    // segunda vez: nada a remover, raiz do alvo preservada
    let again = cleanup::run(&t, false, now);
    assert_eq!(again.removed, 0);
    assert!(d.path().exists());
}

#[test]
fn cleanup_empty_dirs_removed_but_not_root() {
    let d = tempfile::tempdir().unwrap();
    mk(d.path(), "a/b/c/velho.bin", 10);
    set_age(&d.path().join("a/b/c/velho.bin"), 100);
    let mut t = cleanup::targets(&win_env()).into_iter().find(|t| t.id == "crash").unwrap();
    t.paths = vec![d.path().to_path_buf()];
    let rep = cleanup::run(&t, false, SystemTime::now());
    assert_eq!(rep.removed, 1);
    assert!(!d.path().join("a").exists());
    assert!(d.path().exists());
}

#[test]
fn thumbs_filter_only_thumbcache() {
    let d = tempfile::tempdir().unwrap();
    mk(d.path(), "thumbcache_256.db", 50);
    mk(d.path(), "outro.db", 50);
    mk(d.path(), "sub/thumbcache_32.db", 50);
    let mut t = cleanup::targets(&win_env()).into_iter().find(|t| t.id == "thumbs").unwrap();
    t.paths = vec![d.path().to_path_buf()];
    let rep = cleanup::run(&t, false, SystemTime::now());
    assert_eq!(rep.removed, 1);
    assert!(d.path().join("outro.db").exists() && d.path().join("sub/thumbcache_32.db").exists());
}

#[test]
fn policy_parse() {
    let p = Policy::from_json("\u{feff}{\"blockedTweaks\":[\"sa_recycle\"],\"message\":\"x\"}").unwrap();
    assert!(p.block_reason("sa_recycle").is_some());
    assert!(p.block_reason("outro").is_none());
    let ro = Policy::from_json("{\"readOnly\":true}").unwrap();
    assert!(ro.block_reason("qualquer").is_some());
    assert!(Policy::from_json("lixo{").is_none());
    assert!(Policy::default().block_reason("sa_recycle").is_none());
}

#[test]
fn formatting() {
    use wintunex_core::fmt;
    assert_eq!(fmt::bytes(0), "0 B");
    assert_eq!(fmt::bytes(1023), "1023 B");
    assert_eq!(fmt::bytes(34 * 1024 * 1024), "34 MB");
    assert_eq!(fmt::bytes((8.2 * 1024.0 * 1024.0 * 1024.0) as u64), "8,2 GB");
    assert_eq!(fmt::int(1214606), "1.214.606");
    assert_eq!(fmt::int(12), "12");
    assert_eq!(fmt::pct(451, 1000), "45,1%");
}

#[test]
fn candidates_found_once_without_descending() {
    // árvore sintética no estilo Windows (só texto; sem tocar no disco)
    fn d(name: &str, children: Vec<Node>) -> Node {
        let size = children.iter().map(|c| c.size).sum();
        let files = children.iter().map(|c| c.files).sum();
        Node { name: name.into(), size, files, kind: Kind::Dir, cat: 0, cats: None, truncated: false, children }
    }
    fn f(name: &str, size: u64) -> Node {
        Node { name: name.into(), size, files: 1, kind: Kind::File, cat: 10, cats: None, truncated: false, children: vec![] }
    }
    let mb = 1024 * 1024;
    let tmp = d("Temp", vec![f("a.tmp", 300 * mb)]);
    let local = d("Local", vec![tmp, d("Outro", vec![f("x", 50 * mb)])]);
    let svc = d("Temp", vec![f("b.tmp", 80 * mb)]);
    let svc = d("LocalService", vec![d("AppData", vec![d("Local", vec![svc])])]);
    let tree = d("C:\\", vec![
        d("Users", vec![d("richa", vec![d("AppData", vec![local])])]),
        d("Windows", vec![d("ServiceProfiles", vec![svc])]),
    ]);
    let root = PathBuf::from("C:\\");
    let t = cleanup::targets(&win_env());
    // Path::join no Linux usa "/": o teste usa o texto Windows já normalizado pelo advice (norm troca / por \\)
    let c = wintunex_core::analysis::find_candidates(&root, &tree, &t, 20 * mb);
    assert_eq!(c.len(), 1, "só o Temp do usuário (LocalService não é coberto): {:?}", c.iter().map(|x| x.path.clone()).collect::<Vec<_>>());
    assert_eq!(c[0].bytes, 300 * mb);
    assert_eq!(c[0].advice.cleanup, Some("user_temp"));
}

#[test]
fn idx_of_path_roundtrip() {
    let (d, _) = sample_tree();
    let r = run(d.path(), &ScanOptions::default());
    let p = d.path().join("b").join("C").join("d").join("DEEP.mp4"); // maiúsculas diferentes
    let idx = scan::idx_of_path(d.path(), &r.tree, &p).expect("idx");
    assert_eq!(node_at(&r.tree, &idx).unwrap().name, "deep.mp4");
    assert!(scan::idx_of_path(d.path(), &r.tree, &d.path().join("nao/existe")).is_none());
    assert!(scan::idx_of_path(d.path(), &r.tree, Path::new("/outra/raiz")).is_none());
}
