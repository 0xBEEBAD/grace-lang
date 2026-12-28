# Grace

**Effortless speed. Modular safety. Unified effects.**

Grace is a compiled, zero-GC, capability-tracked systems programming language designed to preserve [Blood](https://github.com/anomalyco/blood)'s biggest breakthroughs (sub-second incremental verification, unique value semantics, deterministic simulation, SMT-free IR proof checking, least-privilege packages) while solving its ten core architectural tensions from first principles.

- **Specification & Full EBNF Grammar:** [GRACE.md](GRACE.md)
- **Architectural Comparison (Blood vs. Rust vs. Grace):** [DESIGN.md](DESIGN.md)
- **Runnable Examples:** [`examples/`](examples/)

---

## Core Innovations

1. **Lifetime-Free Modular Provenance & Split Borrows (`ref T of(a, b)`, `self.{mut score, level}`):** Full memory safety without `'a` lifetime syntax *or* hidden interprocedural body inference. Editing a function body never breaks callers or invalidates caller type/borrow caches. Caller-owned arenas (`-> [Token[of(src)]] of(arena)`), first-class storable closures (`own fn`), `dyn Trait`, and zero-alloc lazy iterators all work cleanly.
2. **Unified Typed Algebraic Effects (`abort`, `sync`, `ctl`):** One orthogonal primitive replaces separate error rows, static DI services, magic arenas, hardwired concurrency, and missing generators. One-shot linear `ctl` continuations remain 100% sound with unique ownership and execute deterministically at **native compiled LLVM speed** (zero VM-vs-native divergence).
3. **Affine RAII + `must` Obligations:** `Shared`, `Mutex`, and `Channel` auto-release via `Drop`; `must` obligations (`File`, `Task`, `Secret`) enforce explicit consumption via checked `use mut` scopes, with conditional linearity in generics (`Vec[File]` is automatically `must`—zero `_linear` API duplication).
4. **Deterministic Octagon/DBM Static Relational Verifier:** Statically proves `requires`, `ensures`, refined `where` types, slice bounds, and non-zero divisors in microseconds with zero SMT solver—and elides proved runtime checks directly in LLVM IR.
5. **Guaranteed Constant-Stack Tail Calls (`become`):** Lowers to `musttail call fastcc` on LLVM for unbounded state machines and interpreters in O(1) stack.
6. **Pure `comptime` Reflection & Typed Tagged Literals:** `comptime for i, field in Type.fields(T)`, compile-time validated regex DFAs (`re"..."`), and compile-time checked parameterized SQL (`sql"..."`).
7. **Least-Privilege Packages & Two-Tier FFI:** Every package defaults to `caps: []` (pure), capabilities attenuate dynamically (`fs.scoped_dir`, `net.allow_hosts`), and third-party FFI defaults to `ffi(sandbox: wasm)`.
8. **Zero-Dependency Self-Contained Toolchain:** Compiles to native x86_64 ELF via LLVM (`clang`) AND directly to tiny standalone `.wasm` binaries (232 bytes for `fib` + `gcd` + `factorial`, zero `wasm-ld` needed).

---

## Quick Start

### Install via [mise](https://mise.jdx.dev)

```sh
mise use -g github:egoist/grace
grace --version
```

### Or build from source

```sh
cargo build --release
export PATH="$PWD/target/release:$PATH"

# Create and run a new least-privilege Grace project
grace new hello && cd hello
grace check
grace test
grace run
grace audit

# Run Grace's built-in showcase programs
grace test examples/tour.grace
grace test examples/frame_parser.grace
grace test examples/effects_and_generators.grace
grace test examples/linear_resources.grace
grace test examples/comptime_sql_regex.grace

# Execute native compiled LLVM x86_64 deterministic concurrency & 5M tail calls
grace run --native examples/deterministic_sim.grace
grace run --native examples/tailcall_vm.grace

# Emit standalone WebAssembly (zero external linker!)
grace build examples/wasm_math.grace --target wasm32 -o math.wasm

# Inspect statically DBM-elided LLVM IR
grace build examples/tailcall_vm.grace --emit-ir
```

---

## Compiler & Toolchain Layout

| Module | Responsibility |
|---|---|
| `src/lexer.rs`, `src/token.rs` | Full UTF-8 lexer, nestable `/* */`, interpolation (`$x`, `${e}`, `$$`), `r#"..."#`, `"""`, `b"..."`, `c"..."`, `sql"..."`/`re"..."` |
| `src/parser.rs`, `src/ast.rs` | Complete recursive-descent + Pratt parser matching [GRACE.md](GRACE.md) EBNF |
| `src/hash.rs` | Pure-Rust SHA-256 + span-free modular incremental query cache (`sig_hash` firewall + reaching tests) |
| `src/manifest.rs`, `src/module.rs` | `package.grace` least-privilege capability & FFI policy, folder=module loader, `grace audit` |
| `src/types.rs`, `src/checker.rs` | Modular type, provenance, split-borrow, Polonius last-use, conditional `must`, effect & one-shot `resume` checker |
| `src/prove.rs` | Octagon / Difference-Bound Matrix (DBM) static relational verifier |
| `src/comptime.rs` | Pure `comptime` reflection, `@derive`, compile-time `re"..."` & `sql"..."` validators |
| `src/vm.rs` | Algebraic-effect VM, one-shot `ctl` coroutines, deterministic virtual-time scheduler, property shrinker & `gt1_` replay |
| `src/llvm_codegen.rs`, `src/runtime_c.rs` | LLVM 23 native codegen (`musttail`, DBM check elision, native `ucontext` discrete-event fiber runtime) |
| `src/wasm_codegen.rs` | Direct pure-Rust WebAssembly binary emitter (`--target wasm32`) |
| `src/fmt.rs`, `src/lint.rs`, `src/lsp.rs`, `src/repl.rs` | Canonical formatter, static linter, JSON-RPC 2.0 LSP server, and interactive REPL |
