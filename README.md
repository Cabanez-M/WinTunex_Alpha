# WinTunex 2.0 (alpha)

**WinTunex** is a native Windows 10/11 maintenance application built with Rust and egui. The project combines Rust-native pages with embedded PowerShell modules during a gradual migration to Rust.

© 2026 Richard Cabanêz — All rights reserved. Use is subject to `LICENCA.txt`.

## Project layout

| Path | Purpose |
|---|---|
| `crates/app` | Native egui application and Windows integration |
| `crates/core` | Disk scanning, cleanup rules, storage analysis, and policy logic |
| `ps` | Embedded PowerShell modules and tools used by advanced pages |
| `assets` | Application icons and packaging resources |

## Features

- Real-time CPU, memory, and disk monitoring
- Parallel storage scanning and treemap-style analysis
- Reversible recycle-bin cleanup
- Advanced PowerShell-backed tools for optimization and system information
- RSA license validation in the PowerShell package
- SHA-256 artifacts for released executables

## Build locally

Requirements: Windows 10/11 x64, Rust stable, and MSVC Build Tools.

```powershell
cargo test --workspace --locked
cargo build --release --locked -p wintunex
```

The executable is created at `target\release\wintunex.exe`.

## Releases

Tag a tested build and attach the executable and its SHA-256 checksum to a GitHub release:

```powershell
git tag v2.0.0-alpha.1
git push origin v2.0.0-alpha.1
Get-FileHash target\release\wintunex.exe -Algorithm SHA256
```

Use the checksum output when publishing the distribution and keep private-license files out of the release package.

## Distribution and licensing

Do not commit private issuer material, licenses, delivery lists, or customer policy files.

For licensed distributions, place `license.pub.xml`, `license.lic`, and `policy.json` beside the executable. Without `license.pub.xml`, the build is for development and has no customer restrictions.

Protected files are excluded by `.gitignore`, including:

- `license-private.xml`
- `WinTunex-Emissor/`
- `*.lic`
- `entregas.csv`
- `license.pub.xml`
- `policy.json`

## Security and antivirus

An unsigned executable may trigger SmartScreen or Defender warnings. Microsoft-recommended mitigation is to sign the executable with Azure Trusted Signing or an OV/EV certificate, then distribute the SHA-256 checksum.

## Known limitations

- Windows build and GPU behavior require validation on a real Windows machine.
- The storage scanner uses parallel `FindFirstFileEx` calls rather than direct MFT access.
- License validation is still implemented in PowerShell during the hybrid phase.
- No telemetry is collected.
- The recycle-bin workflow rejects system folders and reparse points.

## Roadmap

1. Move license validation to Rust
2. Expand health scoring and monitoring
3. Add MFT scanning with fallback
4. Complete Rust migration of advanced tools
5. Add code signing
