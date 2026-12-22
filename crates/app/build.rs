fn main() {
    // Ícone e manifesto (pede Administrador, DPI por monitor, caminhos longos) só no alvo Windows.
    // Só o executável (não o binário de testes) recebe o manifesto de Administrador.
    // Se o recurso falhar, o build FALHA de propósito: um .exe sem manifesto não pediria Administrador.
    let target = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    println!("cargo:rerun-if-changed=app.rc");
    println!("cargo:rerun-if-changed=app.manifest");
    println!("cargo:rerun-if-changed=WinTunex.ico");
    if target == "windows" {
        embed_resource::compile_for("app.rc", ["wintunex"], embed_resource::NONE).manifest_required().expect("falha ao embutir ícone/manifesto");
    }
}
