# Grace

**Effortless speed. Modular safety. Unified effects. 100% self-hosted.**

Grace is a compiled, zero-GC, capability-tracked systems and web programming language with a **100% self-hosted compiler written in pure Grace** (`compiler/*.grace`) plus a lean C/SIMD runtime (`runtime/*.c`) — zero Rust, zero Node, zero `wasm-ld`.

- **Live Website:** [grace.egoist.dev](https://grace.egoist.dev)
- **User Documentation & Language Tour:** [grace.egoist.dev/docs](https://grace.egoist.dev/docs/) ([`docs/`](docs/))
- **Searchable Stdlib API Reference:** [grace.egoist.dev/std](https://grace.egoist.dev/std/)
- **Specification & Full EBNF Grammar:** [GRACE.md](GRACE.md)
- **Standard Library Reference (24 modules):** [STDLIB.md](STDLIB.md)
- **Architectural Comparison (Blood vs. Rust vs. Grace):** [DESIGN.md](DESIGN.md)
- **Runnable Examples:** [`examples/`](examples/) (`web_api_server.grace`, `cli_grep_tool.grace`, `ui_and_web_dsl.grace`, ...)

---

## Core Innovations

1. **Lifetime-Free Modular Provenance & Split Borrows (`ref T of(a, b)`, `self.{mut rx_bytes, mut frames}`):** Full memory safety without `'a` lifetime syntax or hidden interprocedural body inference.
2. **Unified Typed Algebraic Effects (`abort`, `sync`, `ctl`):** One orthogonal primitive for errors, capabilities (`with fs.Read + fs.Write`), scoped arenas (`with Arena.new()`), deterministic virtual-time concurrency (`with task.deterministic`), and generators.
3. **Affine RAII + `must` Obligations + Non-Lexical Last-Use Drops:** Deterministic drops at last use (zero GC pauses, minimal Peak RSS) and statically checked linear `must` obligations.
4. **Octagon/DBM Static Relational Verifier:** Statically proves slice/Vec bounds, non-zero divisors, preconditions, and refined types in microseconds without an SMT solver — and elides proved runtime checks directly in LLVM IR.
5. **Guaranteed Constant-Stack Tail Calls (`become`):** Lowers to `musttail call fastcc` on LLVM for unbounded state machines in O(1) stack.
6. **Unified Compile-Time View DSL (`html { ... }` & `ui { ... }`):** Pure-static `html { ... }` folds to zero-alloc `.rodata`; dynamic HTML auto-XSS escapes and desugars `island` tags into `<grace-island>` Wasm32 hydration mounts; `ui { ... }` builds retained diffable native widget trees.
7. **Real Namespaced Modules & Strict Static Checking:** True per-module namespaces with symbol mangling (`use std.fs` → `fs.read_lines`, `use mod as alias`, `use mod.{a, b as c}`, `use mod.*`), `pub` privacy enforcement, and static `undefined_name`, `undefined_function`, `private_item`, `unknown_module_item`, `arity_mismatch`, and `type_mismatch` diagnostics.
8. **Day-to-Day Batteries Included:** Native `str` operators (`==`, `!=`, `<`, `+`, `+=`) & rich `.split/.lines/.contains/.replace/.trim/.slice` methods, first-class `f64` math, capturing closures (`|req| ...` capturing outer locals across both higher-order fns & `HttpServer` routes), tuples & destructuring (`let (a, b) = pair()`, `t.0`/`t.1`), string array literals (`["a", "b"]`), smart `[]` indexing (`Vec`/`Bytes`/`StrVec`/`Dict`/`HashMap`/`StrMap`/`str`), `for item in collection` (in regular code & View DSL), real LIFO `defer`/`errdefer`, coalesce (`??`), string/OR/range `match`, POSIX HTTP/1.1 dynamic server + client (`std.http`), RFC 8259 `JsonBuilder`, `Dict`, POSIX `Regex`, and declarative `Cli` + ANSI styling (`std.cli`).
9. **Go/Odin-Fast Parallel, Incremental & Cross-Target Native Builds (`.gmeta` + `.o` Caching):** Per-module separate compilation with canonical path-based mangling (`gm_<mod>__<sym>`), cached `.gmeta` export interfaces with transitive **early-cutoff ABI hashing**, `include_str` hash tracking, multi-core parallel `llc`/`clang -c` workers (`sys.exec_parallel`), precompiled `-O3` runtime cache, first-class cross-compilation (`--target windows-x64|windows-arm64|linux-arm64|linux-x64-musl|linux-arm64-musl|macos-arm64|macos-x64|wasm32|<triple>` with target-isolated `.o`/runtime caches and auto `zig cc`/macOS/cross-gcc detection), full Windows runtime support (Win32 Fibers, Winsock2 HTTP, `CreateProcessA` parallel exec, built-in ERE regex), and direct zero-clang WebAssembly 1.0 emission (~0.3 ms).
10. **100% Self-Hosted, Zero-Rust Bootstrap:** Reproducibly bootstraps from portable target-independent LLVM IR (`bootstrap/grace_stage0.ll.gz`) + `clang` to a bit-for-bit identical Stage-1 == Stage-2 fixed point.

---

## Quick Start

### Install via [mise](https://mise.jdx.dev)

```sh
mise use -g github:egoist/grace
grace --version
```

### Build from source (requires only `clang` and `gzip` — zero Rust!)

```sh
sh bootstrap/build.sh --verify
export PATH="$PWD/build:$PATH"

# Create and run a new Grace project
grace new hello && cd hello
grace check src/main.grace
grace run src/main.grace
grace build src/main.grace --release -o hello

# Run the full Grace-native test suite (36 tests across 4 suites + 5 example tests)
GRACE_TEST_BIN="$PWD/build/grace" grace test tests/compiler_tests.grace
grace test tests/stdlib_tests.grace
grace test tests/view_dsl_tests.grace
GRACE_TEST_BIN="$PWD/build/grace" grace test tests/day_to_day_tests.grace

# Generate searchable HTML / Markdown / JSON API docs from `//!` & `///` comments
grace doc std -o docs --prefix std. --title "Grace Standard Library"
grace doc src -o docs --serve --port 4000

# Cross-compile natively to Windows, Linux ARM64/musl, or macOS (auto-uses `zig cc`, macOS `clang -arch`, or `--cc`/`--sysroot`)
grace build src/main.grace --target windows-x64 --release -o hello.exe
grace build src/main.grace --target linux-arm64-musl --release -o hello-arm64
grace build src/main.grace --target macos-arm64 --release -o hello-macos

# Run a real REST JSON + SSR web server (or its built-in live TCP self-test)
grace run examples/web_api_server.grace -- --self-test
grace run examples/web_api_server.grace -- --port 8080

# Run a native POSIX regex CLI search tool (file walk or piped stdin)
grace run examples/cli_grep_tool.grace -- -g "*.grace" -n "pub fn" std

# Build the Grace website + 5 Wasm32 browser islands (~4.3 ms warm, zero Node/wasm-ld)
grace web build site -o site/dist

# Emit standalone WebAssembly directly (0.3 ms, zero wasm-ld)
grace build examples/wasm_math.grace --target wasm32 -o math.wasm
```

---

## Self-Hosted Compiler Layout

| File | Responsibility |
|---|---|
| `compiler/tokens.grace`, `compiler/lexer.grace` | UTF-8 lexer, nestable `/* */`, interpolation (`$x`, `${e}`, `$$`), `r#"..."#`, `"""`, `re"..."`/`sql"..."` |
| `compiler/ast.grace` | Data-Oriented SoA flat `Vec`/`StrVec` AST, canonical module symbol mangling, diagnostics, and DBM proof pools |
| `compiler/gmeta.grace` | Per-module `.gmeta` export interface serializer/hydrator with transitive early-cutoff ABI & `include_str` hashing |
| `compiler/parser.grace` | Recursive-descent + Pratt parser, unified View DSL parser, cache-aware `.gmeta` module linker, `include_str` tracker |
| `compiler/view_dsl.grace` | Compile-time HTML static chunk coalescer, XSS escaper, `island` desugarer, void-element validator |
| `compiler/checker.grace` | Immutability, move/`take`, `must`, provenance escape, split-borrow, algebraic effects, `re`/`sql`, & Octagon/DBM prover |
| `compiler/llvm_runtime.grace`, `compiler/llvm_codegen.grace` | Native LLVM IR emitter (entry-block `alloca` hoisting, stack-unboxed `Vec`/`Bytes`, NLL early drops, inline Arena bump, niche enums, `musttail`, DBM elision, `--portable-ir`) |
| `compiler/build_pipe.grace` | Precompiled runtime cache, per-module `.o` cache with parallel `llc`/`clang -c` workers, deterministic linking, binary cache |
| `compiler/wasm_codegen.grace` | Direct pure-Grace WebAssembly 1.0 binary emitter (`--target wasm32` & browser islands) |
| `compiler/docgen.grace` | Built-in `grace doc` API documentation generator (`//!` & `///` extractor, HTML/Markdown/JSON renderer, instant search index, effect pills) |
| `compiler/fmt_lint_lsp.grace`, `compiler/main.grace` | CLI driver (`new`, `check`, `test`, `run`, `build`, `web`, `doc`, `fmt`, `lint`, `audit`, `repl`, `lsp`) |
| `compiler/embedded.grace` | Compile-time `include_str` embedding of all 24 `std/*.grace` modules & 6 `runtime/*.c` kernels |
| `std/*.grace` | 24-module Grace standard library (collections, SIMD crypto/enc/hash/sort, flat-tape JSON & builder, HTTP/1.1 server & client, Regex, CLI & ANSI, Web/UI) |
| `runtime/*.c` | SIMD-accelerated C runtime (SwissTable, AVX2 Base64/UTF-8, SHA-NI/SHA-256, Flat-Tape JSON, Arena, Fibers, Web/UI/HTTP, POSIX CLI) |
| `bootstrap/` | Portable `grace_stage0.ll.gz` seed & zero-Rust `build.sh` fixed-point bootstrap script |
