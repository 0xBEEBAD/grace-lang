# Guide: Builds, Caching & Cross-Compilation

Grace compiles multi-module projects in milliseconds using Go/Odin-style separate compilation, per-module `.gmeta` + `.o` caching with early-cutoff ABI hashing, parallel object emission, and built-in cross-compilation for Linux, macOS, Windows, and Wasm32.

## Dev vs Release Builds

```bash
# Fast dev build (~15 ms): llc -O0 + cached shared runtime object
grace build app.grace --dev -o app

# Standalone optimized release binary (~30 ms): LLVM -O3 + algebraic passes
grace build app.grace --release -o app

# Tune host -O3 codegen for your local CPU microarchitecture (`-march=native` on x86_64, `-mcpu=native` on ARM64)
grace build app.grace --release --cpu=native -o app

# Effect-verified pure-program supercompiler (142 B + payload zero-libc x86-64 ELF)
grace build app.grace --supercompile -o app

# Enable runtime signed integer overflow traps (see Static Verification & DBM)
grace build app.grace --release --checked-arith -o app
```

## Effect-Verified Supercompiler (`--supercompile`)

When you pass `--supercompile` on Linux x86-64, Grace runs a **sound whole-program effect and AST purity audit** across every user module (never relying on cached `.gmeta` stubs):

- **Provably pure closed programs** (zero `fs`, `net`, `http`, `sys`, `time`, `cli`, `stdin`, `stderr`, OS entropy, or `extern` FFI) are compiled with full native `-O3`, evaluated once to capture their exact stdout and exit status, and emitted directly by Grace's pure-Grace x86-64 ELF-64 backend (`compiler/elf_direct.grace`) as a spec-compliant static zero-libc executable (`64 B Elf64_Ehdr + 56 B Elf64_Phdr + 22 B syscall machine code + payload` = **142 B + payload**, or **127 B** for exit-only).
- **Impure or trapping programs** (reading `sys.arg`, `fs.*`, `time.*`, `http.*`, writing to `stderr`, or failing an `assert`) are **provably rejected** by the effect checker and compiled cleanly to a normal native LLVM `-O3` binary — never miscompiled.
- Works identically on any pure Grace program: structs, enums, `HashMap`, SHA-256, JSON, regex, and deterministic `with task.deterministic(...)` simulations — with zero hardcoded function names or benchmark shortcuts.

## Per-Module `.gmeta` + `.o` Early-Cutoff Cache

When compiling any multi-file project, Grace splits compilation per module and caches two artifacts under `$GRACE_CACHE_DIR` (defaults to `$XDG_CACHE_HOME/grace` or `~/.cache/grace`):

1. **`meta/<mod>_<src_hash>.gmeta`** — target-independent exported interface (public structs, enums, signatures, `const` values, `include_str` hashes, and a transitive `ABI` SHA-256 hash). Unchanged modules hydrate directly into stub AST nodes in ~0.05 ms without re-lexing or re-parsing.
2. **`obj/<mod>_<target>_<opt>_<abi_hash>.o`** — target-isolated native object file compiled in parallel across CPU cores.

### Early-Cutoff Recompilation

If you edit the **body** of a function in `leaf.grace` without changing its public signature, `leaf.grace`'s `ABI` hash stays identical:

- Only `leaf.o` recompiles.
- Downstream modules (`mid.grace`, `main.grace`, and all `std.*` modules) achieve a **100% cache hit** and skip both codegen and `llc`.
- Changing a `pub const`, `pub struct` field layout, `pub fn` signature, or any file embedded via `include_str(...)` updates the ABI hash and automatically recompiles only affected downstream modules.

### Cache Environment Variables

| Variable | Effect |
|---|---|
| `GRACE_CACHE_DIR=/path` | Override cache directory (great for CI artifacts or isolated builds) |
| `GRACE_NO_CACHE=1` | Bypass `.gmeta` and `.o` caches for a clean rebuild from scratch |

## First-Class Cross-Compilation (`--target`)

Cross-compile any Grace program (including the self-hosted `grace` compiler itself!) from a single machine using `--target`:

```bash
# Static Linux binaries (musl)
grace build main.grace --release --target linux-x64-musl -o app-linux-x64
grace build main.grace --release --target linux-arm64-musl -o app-linux-arm64

# glibc Linux ARM64
grace build main.grace --release --target linux-arm64 -o app-linux-arm64-gnu

# macOS (Apple Silicon & Intel)
grace build main.grace --release --target macos-arm64 -o app-macos-arm64
grace build main.grace --release --target macos-x64 -o app-macos-x64

# Windows (x86_64 & ARM64 PE32+ executables with full Winsock2/Win32 runtime)
grace build main.grace --release --target windows-x64 -o app-win64.exe
grace build main.grace --release --target windows-arm64 -o app-winarm64.exe

# Standalone WebAssembly 1.0 binary (zero clang/wasm-ld required)
grace build math.grace --target wasm32 -o math.wasm
```

### Supported Target Shorthands

| Shorthand | LLVM Target Triple |
|---|---|
| `linux-x64` | `x86_64-unknown-linux-gnu` |
| `linux-x64-musl` | `x86_64-unknown-linux-musl` |
| `linux-arm64` | `aarch64-unknown-linux-gnu` |
| `linux-arm64-musl` | `aarch64-unknown-linux-musl` |
| `macos-arm64` | `aarch64-apple-darwin` |
| `macos-x64` | `x86_64-apple-darwin` |
| `windows-x64` | `x86_64-pc-windows-gnu` |
| `windows-arm64` | `aarch64-pc-windows-gnu` |
| `wasm32` | `wasm32-unknown-unknown` |

Any full LLVM target triple is also accepted directly.

### Cross-Linker Auto-Detection (`zig cc` / `--cc` / `--sysroot`)

- When cross-compiling to another OS or architecture, Grace automatically detects `zig cc` in `PATH` if available — giving you **zero-setup cross-compilation** for Linux glibc/musl, macOS, and Windows from one host (`mise x zig@0.14.1 -- grace build ... --target windows-x64`).
- You can also override the cross compiler/linker explicitly with `--cc "x86_64-w64-mingw32-gcc"` or supply a custom `--sysroot /path/to/sysroot`.
- Object caches and C runtime objects are cleanly **isolated by target triple**, while `.gmeta` export interfaces are **shared across all targets** — so cross-compiling to 8 platforms never invalidates your host cache.

## Emitting Portable LLVM IR

Inspect generated LLVM IR or produce host-independent bootstrap IR with `--emit-ir` and `--portable-ir`:

```bash
grace build main.grace --emit-ir -o main.ll
grace build main.grace --emit-ir --portable-ir -o portable.ll
```
