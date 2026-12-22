//! Categorias de arquivo por extensão (cores do mapa e do card "Por tipo de arquivo").

pub const CAT_COUNT: usize = 11;
pub const CAT_OTHER: u8 = 10;

pub struct CatDef {
    pub name: &'static str,
    /// Cor RGB do mapa.
    pub color: [u8; 3],
}

pub const CATS: [CatDef; CAT_COUNT] = [
    CatDef { name: "Vídeos", color: [0xEF, 0x44, 0x44] },
    CatDef { name: "Imagens", color: [0xF5, 0x9E, 0x0B] },
    CatDef { name: "Áudio", color: [0xEC, 0x48, 0x99] },
    CatDef { name: "Documentos", color: [0x38, 0xBD, 0xF8] },
    CatDef { name: "Compactados", color: [0xA7, 0x8B, 0xFA] },
    CatDef { name: "Programas e DLLs", color: [0x22, 0xC5, 0x5E] },
    CatDef { name: "Discos virtuais e ISOs", color: [0xF9, 0x73, 0x16] },
    CatDef { name: "Dados de jogos", color: [0x14, 0xB8, 0xA6] },
    CatDef { name: "Desenvolvimento", color: [0x63, 0x66, 0xF1] },
    CatDef { name: "Temporários e logs", color: [0x94, 0xA3, 0xB8] },
    CatDef { name: "Outros", color: [0x64, 0x74, 0x8B] },
];

const EXTS: [(&[&str], u8); 10] = [
    (&["mp4", "mkv", "mov", "avi", "wmv", "webm", "flv", "m4v", "mpg", "mpeg", "m2ts", "vob"], 0),
    (&["jpg", "jpeg", "png", "gif", "bmp", "webp", "heic", "heif", "tif", "tiff", "raw", "cr2", "nef", "arw", "dng", "psd", "svg", "ico", "avif"], 1),
    (&["mp3", "wav", "flac", "aac", "ogg", "m4a", "wma", "opus", "aiff", "mid"], 2),
    (&["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "odt", "ods", "odp", "csv", "md", "epub", "mobi", "pst", "ost"], 3),
    (&["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "cab", "zst", "lz4"], 4),
    (&["exe", "dll", "sys", "msi", "msix", "appx", "ocx", "drv", "mui", "cpl", "scr", "msp", "mum"], 5),
    (&["iso", "img", "vhd", "vhdx", "vmdk", "vdi", "wim", "esd", "ova", "qcow2"], 6),
    (&["pak", "vpk", "bsp", "uasset", "umap", "wad", "bundle", "rpf", "bank", "gcf", "ucas", "utoc", "forge", "ba2", "bik", "sbsar", "xnb", "rpa", "bsa", "gcf"], 7),
    (&["js", "ts", "jsx", "tsx", "py", "pyc", "rs", "go", "java", "class", "jar", "o", "obj", "pdb", "cs", "cpp", "h", "c", "hpp", "json", "map", "lock", "nupkg", "whl", "rlib", "rmeta", "ilk", "exp", "a", "so", "node"], 8),
    (&["tmp", "temp", "log", "etl", "dmp", "mdmp", "bak", "old", "cache", "chk", "evtx", "wer", "dat1"], 9),
];

/// Categoria (0..=10) pelo nome do arquivo. Sem extensão ou desconhecida: "Outros".
pub fn category_of(name: &str) -> u8 {
    let ext = match name.rsplit_once('.') {
        Some((stem, e)) if !stem.is_empty() => e,
        _ => return CAT_OTHER,
    };
    if ext.len() > 8 {
        return CAT_OTHER;
    }
    let mut buf = [0u8; 8];
    let b = ext.as_bytes();
    for (i, c) in b.iter().enumerate() {
        buf[i] = c.to_ascii_lowercase();
    }
    let lower = match std::str::from_utf8(&buf[..b.len()]) {
        Ok(s) => s,
        Err(_) => return CAT_OTHER,
    };
    for (list, cat) in EXTS.iter() {
        if list.contains(&lower) {
            return *cat;
        }
    }
    CAT_OTHER
}
