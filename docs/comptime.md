# Comptime & Compile-Time Metaprogramming

Grace pushes validation, resource embedding, markup folding, and pure computation to **compile time** — without slow, opaque, cache-breaking token proc-macros.

Everything that executes at compile time in Grace is **pure (`with {}`) and deterministic**, so results are content-addressed and cached across incremental `.gmeta` builds.

## What Runs at Compile Time in Grace

| Mechanism | Syntax / Flag | What Happens at Compile Time |
|---|---|---|
| Compile-time functions & blocks | `comptime fn`, `comptime { ... }` | Parsed, type-checked, and marked pure for compile-time evaluation |
| Compile-time constants | `const NAME: T = expr` | Evaluated by the compiler (`eval_const_i64` / string constants) and folded directly into LLVM IR |
| File embedding | `include_str("path")` | Reads UTF-8 files into `.rodata` at compile time and tracks SHA-256 hashes in `.gmeta` |
| Validated tagged literals | `re"..."`, `sql"..."` | Statically validates regex syntax (`invalid_regex`) and blocks SQL injection (`sql_injection`) |
| Static HTML folding | `html { ... }` | Pure-static markup folds into a single zero-allocation `.rodata` string; void elements checked |
| Effect-verified supercompiler | `grace build --supercompile` | Proves whole-program purity via the effect system and emits a **142 B+ zero-libc x86-64 ELF** |

## 1. `comptime` Functions, Expressions & `const` Folding

Mark pure functions with `comptime fn` and evaluate compile-time expressions with `comptime expr` or `comptime { ... }`. Top-level `const` declarations fold constant arithmetic and bit expressions straight into immediate operands in emitted LLVM IR:

```grace
comptime fn factorial(n: i64) -> i64 {
    if n <= 1 { return 1 }
    n * factorial(n - 1)
}

const PAGE_SIZE: i64 = 4096
const BUF_BYTES: i64 = PAGE_SIZE * 4
const FLAG_MASK: i64 = (1 << 16) - 1

fn main() -> i64 {
    let f5 = comptime factorial(5)
    let slots = comptime { 64 * 8 }

    assert f5 == 120
    assert slots == 512
    assert BUF_BYTES == 16384
    assert FLAG_MASK == 65535
    0
}
```

> **Note on `static` vs `const`:** Use `const` for immutable compile-time constants inlined at every use site (`pub const` values are hashed into the module's `.gmeta` ABI). Use `static` or `static mut` for module-level storage in static memory (`@gstatic_*`).

## 2. Compile-Time File Embedding (`include_str`)

`include_str("relative/path")` reads a file from disk **during compilation** and embeds its exact contents directly into the executable's read-only `.rodata` section — zero runtime `fs.Read` effect required and zero external asset files needed at runtime.

In fact, the self-hosted `grace` compiler itself embeds all 26 `std/*.grace` modules and all 7 `runtime/*.c` kernels this way (`compiler/embedded.grace`), making the `grace` binary completely self-contained.

```grace
// Embedded at compile time into `.rodata` — works from any directory at runtime!
pub const MANIFEST: str = include_str("package.grace")

fn main() -> i64 {
    assert MANIFEST.contains("Package")
    0
}
```

### Automatic Incremental Cache Invalidation

Grace records the path and SHA-256 digest of every `include_str(...)` target inside the module's `.gmeta` interface. Editing an embedded `.txt`, `.sql`, `.css`, or `.grace` file automatically invalidates and recompiles **only** the modules that include it — even if the `.grace` source file itself was untouched. If the embedded file is missing, compilation fails immediately with `error[include_str_missing]`.

## 3. Compile-Time Validated Tagged Literals (`re"..."` & `sql"..."`)

Grace supports tagged string literals that are **checked statically by the compiler** before your program ever runs:

### Regex Literals (`re"..."`)

Regex syntax errors (unclosed `[...]` character classes, unmatched `(` / `)` groups, trailing `\` escapes) are caught at compile time with `error[invalid_regex]`:

```grace
use std.regex.{Regex}

fn main() -> i64 {
    let slug_pat = re"^[a-z0-9]+(-[a-z0-9]+)*$"
    let slug_re = Regex.compile(slug_pat)

    assert slug_re.is_match("grace-lang-02")
    assert !slug_re.is_match("Invalid Slug!")
    0
}
```

Invalid regex syntax halts compilation immediately:

```grace
// Compile error: `error[invalid_regex]: unclosed character class `[` in regex literal`
fn bad_regex() {
    let _ = re"[unclosed"
}
```

### SQL Literals (`sql"..."`)

`sql"..."` inspects interpolated variables at compile time and **rejects raw `$var` interpolation inside SQL single quotes** with `error[sql_injection]`, forcing parameterized queries instead of string-spliced SQL:

```grace
fn build_query() -> str {
    sql"SELECT id, name FROM users WHERE role = $1"
}

fn main() -> i64 {
    assert build_query().contains("SELECT")
    0
}
```

Attempting to splice an interpolated variable inside single quotes fails statically:

```grace
// Compile error: `error[sql_injection]: interpolated variable inside SQL string quote risks SQL injection`
fn bad_sql(user: str) {
    let _ = sql"SELECT * FROM users WHERE name = '$user'"
}
```

## 4. Compile-Time View Folding (`html { ... }`)

Grace's built-in [`html { ... }` View DSL](./guide-web-ui.html) performs two compile-time passes before codegen:

1. **Static validation:** Rejects children inside HTML5 void elements (`br { "oops" }` -> `error[void_html_children]`).
2. **Static `.rodata` folding & chunk coalescing:** Pure-static subtrees collapse into a single `.rodata` string literal with zero runtime allocations, while dynamic subtrees fuse adjacent markup fragments and auto-XSS escape dynamic interpolations.

```grace
fn hero_banner() -> str {
    // Folds completely into a single static `.rodata` string at compile time!
    html {
        header#top.hero {
            h1 { "Grace" }
            p { "Zero runtime allocation." }
        }
    }
}

fn main() -> i64 {
    assert hero_banner() == "<header id=\"top\" class=\"hero\"><h1>Grace</h1><p>Zero runtime allocation.</p></header>"
    0
}
```

## 5. Whole-Program Compile-Time Residualization (`--supercompile`)

When you compile with `grace build app.grace --supercompile -o app` on Linux x86-64, Grace runs a **sound whole-program effect and AST purity audit** across every user module:

- If the program is **provably pure and closed** (no `fs`, `net`, `http`, `sys`, `time`, `cli`, `stderr`, OS entropy, or `extern` FFI), Grace evaluates it once at compile time and emits a **142 B + payload zero-libc x86-64 ELF-64 executable** directly from pure Grace (`compiler/elf_direct.grace`).
- If the program touches any external input or effect (e.g., `sys.argc()`, `fs.read_text`, `http.get`), Grace safely falls back to a standard native LLVM `-O3` binary.

See [Builds, Caching, Supercompile & Cross-Compilation](./guide-build.html#effect-verified-supercompiler-supercompile) for full details and [Grace vs Kampfer](../kampfer.html) for the 6/6 soundness proof audit.

## 6. Full Language Spec: Staged Reflection, `@derive` & `@tag_literal`

The [Grace Language Specification](../grammar.html) (Section 10) and [Architecture Spec](../spec.html) (Pillar 8) define the full staged metaprogramming model that builds on top of `comptime`:

- **Compile-time type reflection (`comptime for` & `val.(field)`):** Unroll struct fields at monomorphization time to write zero-overhead generic encoders, ORM mappers, CLI parsers, and SoA layouts in plain Grace:
  ```grace
  // Spec syntax (GRACE.md Section 10 — planned full staged CTFE evaluator)
  pub fn encode_json_object[T](val: T, mut out: Bytes) {
      out.push_byte(b'{')
      comptime for i, field in Type.fields(T) {
          comptime if i > 0 { out.push_byte(b',') }
          out.push_str(comptime "\"${field.name}\":")
          std.json.encode_into(val.(field), mut out)
      }
      out.push_byte(b'}')
  }
  ```
- **Declarative `@derive(...)`:** Built-in and library derives for `Eq`, `Ord`, `Hash`, `Clone`, `Display`, `Default`, `Json`, `Pack`, `Sql.Row`, `Http.Api`, `Cli`, `SoA`, and `Abi.C`.
- **User-defined hygienic `@tag_literal("...")`:** Custom compile-time string parsers (`@tag_literal("re") pub comptime fn compile_regex(...)`) with resource budgets (`@budget(max_steps: ..., max_allocs: ...)`).

### Current Implementation Status (`v0.2.11`)

| Feature | Status in `v0.2.11` |
|---|---|
| `const` compile-time constant folding (`i64` & `str`) | Implemented (folded in LLVM IR & cached in `.gmeta`) |
| `include_str("path")` compile-time embedding | Implemented (with `.gmeta` SHA-256 cache tracking) |
| `re"..."` & `sql"..."` compile-time validation | Implemented (`invalid_regex` & `sql_injection` checks) |
| Pure-static `html { ... }` `.rodata` folding | Implemented (with `void_html_children` check) |
| `--supercompile` whole-program pure residualization | Implemented (142 B+ direct x86-64 ELF) |
| `comptime fn` / `comptime { ... }` syntax & checking | Parsed, type-checked & compiled (`-O3` folds pure exprs) |
| Dedicated CTFE interpreter, `Type.fields(T)` reflection, `val.(field)`, `@derive`, custom `@tag_literal` | Specified in [GRACE.md](../grammar.html) (roadmap) |

Next: dive into Grace's zero-GC memory model in [Ownership, Borrows, Arenas & Resource Tiers](./ownership.html).
