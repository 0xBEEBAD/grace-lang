# Welcome to Grace

Grace is a 100% self-hosted, zero-GC systems and web programming language compiled directly to native machine code via LLVM and to WebAssembly (`wasm32`) without external JS or Rust toolchains.

It combines the low-level performance and predictable memory of C/Zig, the safety ergonomics of Rust without lifetime annotations, an integrated Octagon/DBM static verifier that elides bounds and division-by-zero checks at compile time, and typed algebraic effects so every filesystem, network, and clock dependency is explicit.

## Install Grace

### Recommended: Install with `mise`

```bash
mise use -g github:egoist/grace
grace --version
```

### Prebuilt Binaries (Linux, macOS, Windows)

Download the latest standalone archive from [GitHub Releases](https://github.com/egoist/grace/releases/latest) (all 8 targets include the embedded 24-module standard library and native C runtime — no external runtime files required):

| Platform | Target Archive |
|---|---|
| Linux x86_64 (glibc) | `grace-v0.2.6-x86_64-unknown-linux-gnu.tar.gz` |
| Linux x86_64 (static musl) | `grace-v0.2.6-x86_64-unknown-linux-musl.tar.gz` |
| Linux ARM64 (glibc) | `grace-v0.2.6-aarch64-unknown-linux-gnu.tar.gz` |
| Linux ARM64 (static musl) | `grace-v0.2.6-aarch64-unknown-linux-musl.tar.gz` |
| macOS Apple Silicon | `grace-v0.2.6-aarch64-apple-darwin.tar.gz` |
| macOS Intel | `grace-v0.2.6-x86_64-apple-darwin.tar.gz` |
| Windows x86_64 | `grace-v0.2.6-x86_64-pc-windows-gnu.zip` |
| Windows ARM64 | `grace-v0.2.6-aarch64-pc-windows-gnu.zip` |

> Note: Native compilation uses `clang` / `llc` (or `zig cc` for zero-setup cross-compilation). On Linux/macOS, ensure `clang` and `llc` are installed in your `PATH`.

### Bootstrap From Source (Zero Rust)

Grace bootstraps directly from its portable Stage-0 LLVM IR (`bootstrap/grace_stage0.ll.gz`) and verifies a bit-for-bit Stage-1 == Stage-2 fixed point:

```bash
git clone https://github.com/egoist/grace.git
cd grace
sh bootstrap/build.sh --verify
./build/grace --version
```

## Your First Program

Scaffold a new project and run it immediately:

```bash
grace new hello
cd hello
grace run
```

Or create a single file `main.grace`:

```grace
use std.str

fn greet(name: str) -> str {
    "Hello, $name!"
}

fn main() -> i64 {
    let message = greet("Grace")
    println(message)
    0
}
```

Check, run, or compile an optimized standalone native executable:

```bash
grace check main.grace                 # Fast parse + type/borrow/effect + DBM verification
grace run main.grace                   # Dev compile (~15ms) and run immediately
grace build main.grace --release -o app # Standalone -O3 native executable
```

## Documentation Map

### Language Tour

Read the tour in order to learn every core Grace feature in ~20 minutes:

1. [Values, Types & Control Flow](./tour-basics.html) — `let`/`var`, primitives, strings, loops, `match`, tuples, closures, and `become` tail calls.
2. [Structs, Enums, Methods & Errors](./tour-types.html) — structs, `impl` blocks, niche-optimized enums, `throws`/`?`/`catch`, `defer` and `errdefer`.
3. [Ownership, Borrows, Arenas & Proofs](./tour-memory.html) — zero-GC RAII, `mut`/`take`, lifetime-free provenance, scoped `Arena`s, and the DBM static prover.
4. [Algebraic Effects & Capabilities](./tour-effects.html) — `with` effect rows, zero ambient authority, deterministic concurrency (`task.deterministic`), and `grace audit`.
5. [Modules, Imports & Prelude](./tour-modules.html) — file-based modules, `pub` visibility, selective/aliased/qualified imports, prelude vs `std.*`, and `include_str`.

### Practical Guides

- [Building Native CLI Tools](./guide-cli.html) — declarative `Cli` flags/options, `Regex`, `fs.walk_dir`, TTY-aware ANSI styling, and CLI testing.
- [HTTP/1.1 Servers, JSON & Clients](./guide-http.html) — multi-route `HttpServer`, capturing closures, `JsonDoc`/`JsonBuilder`, `Response`, CORS, and loopback tests.
- [Unified `html` & `ui` View DSL & Wasm32 Islands](./guide-web-ui.html) — compile-time SSR markup, retained native `UiNode` trees, and zero-Node browser islands.
- [Testing, Diagnostics & `grace doc`](./guide-testing.html) — native `grace test`, writing `//!`/`///` docs, generating searchable HTML/MD/JSON sites, `fmt`, `lint`, and `lsp`.
- [Builds, Caching & Cross-Compilation](./guide-build.html) — `.gmeta` + `.o` early-cutoff caching, `--target` cross-compilation (Linux/macOS/Windows/Wasm32), and portable IR.

### Reference

- [Standard Library API Reference](../std/index.html) — full searchable API docs generated directly from `std/*.grace` by `grace doc`.
- [Standard Library Overview & Benchmarks](../stdlib.html) — design choices and Grace vs Blood runtime & peak RSS numbers.
- [Language Design & Spec](../spec.html) — deep architectural rationale and formal semantics.
