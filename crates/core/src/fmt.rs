//! Formatação pt-BR.

/// "0 B", "34 MB", "8,2 GB", "214,5 GB" (base 1024, uma casa decimal, sem ",0").
pub fn bytes(n: u64) -> String {
    const U: [&str; 6] = ["B", "KB", "MB", "GB", "TB", "PB"];
    if n < 1024 {
        return format!("{} B", n);
    }
    let mut v = n as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    let s = format!("{:.1}", v);
    let s = s.strip_suffix(".0").unwrap_or(&s).replace('.', ",");
    format!("{} {}", s, U[i])
}

/// 1214606 -> "1.214.606"
pub fn int(n: u64) -> String {
    let s = n.to_string();
    let mut out = String::with_capacity(s.len() + s.len() / 3);
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push('.');
        }
        out.push(c);
    }
    out
}

pub fn pct(part: u64, total: u64) -> String {
    if total == 0 {
        return "0%".into();
    }
    let v = part as f64 * 100.0 / total as f64;
    if v < 0.1 && part > 0 {
        return "<0,1%".into();
    }
    format!("{:.1}%", v).replace('.', ",")
}
