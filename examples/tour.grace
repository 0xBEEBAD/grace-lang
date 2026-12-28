// examples/tour.grace — Idiomatic Grace showcasing every major improvement over Blood.

use std.fs
use std.io.IoError
use std.mem.Arena
use std.parse
use std.sql

// -----------------------------------------------------------------------------
// 1. Modular Provenance & Split-Borrow Projections (Zero `'a`, Zero Body Leaks)
// -----------------------------------------------------------------------------

pub struct Player {
    pub(read) name: str       // public read-only; writable only in this module
    pub score: u64 = 0
    level: u32 = 1            // package-private
}

impl Player {
    pub fn new(name: str) -> Player {
        Player { name }
    }

    // Modular split borrow: signature explicitly promises only `score` is mutated.
    // Callers can hold `ref` borrows to `name` across calls without interprocedural inference!
    pub fn award(self.{mut score, level}, base: u64) {
        self.score += base * u64.from(self.level)
    }
}

// Explicit multi-source provenance (no lifetime ticks, 100% modular)
pub fn longer(a: str, b: str) -> ref str of(a, b) {
    if a.len() >= b.len() { a } else { b }
}

test "modular split borrows and zero-silent-clone slicing" {
    var p = Player.new("Ada")
    let name: ref str = p.name          // borrows only p.name
    p.award(10)                         // mutates only p.score — disjoint & cache-stable!
    assert name == "Ada"
    assert p.score == 10

    // Slicing ALWAYS borrows (never silently allocates like Blood's unannotated `s[a..b]`)
    let prefix = name[..2]              // inferred `ref str of(name)`
    assert prefix == "Ad"
}

// -----------------------------------------------------------------------------
// 2. Caller-Owned Arenas (Impossible in Blood's block-scoped `provide { Arena }`)
// -----------------------------------------------------------------------------

pub struct Token[origin src] {
    pub text: ref str of(src)
    pub offset: usize
}

// Returns arena-allocated slice pointing into BOTH the caller's `arena` and `src`!
pub fn tokenize(mut arena: Arena, src: str) -> [Token[of(src)]] of(arena) {
    src.split_ascii_whitespace_with_offsets()
       .filter { (word, _) => !word.starts_with("#") }
       .map { (word, offset) => Token { text: word, offset } }
       .collect_in(mut arena)
}

test "caller arena allocation with zero heap copies" {
    let input = "let x = 42 #comment"
    var arena = Arena.new()
    let toks = tokenize(mut arena, input)
    assert toks.len() == 4
    assert toks[0].text == "let"
}

// -----------------------------------------------------------------------------
// 3. Static Relational Verification (Proved at Compile Time, Zero Runtime Traps)
// -----------------------------------------------------------------------------

pub fn read_u32_le(bytes: [u8], at: usize) -> u32
    requires at + 4 <= bytes.len()
{
    // Octagon/DBM verifier proves `at..at+4` in-bounds & overflow-free -> 0 checks emitted!
    u32.from_le_bytes(bytes[at..at + 4])
}

pub enum DecodeError { Truncated, BadMagic }

pub fn parse_header(bytes: [u8]) -> u32 throws DecodeError {
    // `check` validates at runtime AND supplies the relational proof to the verifier
    check bytes.len() >= 8 else throw .Truncated
    let magic = read_u32_le(bytes, 0)       // statically proved: 0 + 4 <= 8 <= bytes.len()
    if magic != 0x47524143 { throw .BadMagic }
    read_u32_le(bytes, 4)                   // statically proved: 4 + 4 <= 8 <= bytes.len()
}

// -----------------------------------------------------------------------------
// 4. `must` Resource Obligations + Checked `use` (Zero `_linear` Container APIs)
// -----------------------------------------------------------------------------

pub must struct TempFile {
    path: Path
    file: fs.File
}

impl TempFile {
    pub fn create(path: Path) -> TempFile with fs.Write throws IoError {
        let file = fs.File.create(path)?
        TempFile { path, file }
    }

    pub fn write(mut self, data: [u8]) throws IoError {
        self.file.write_all(data)?
    }

    pub fn close(take self) throws IoError {
        self.file.close()?
    }
}

pub fn write_batch(paths: [Path], payload: [u8]) with fs.Write throws IoError {
    // Ordinary `Vec` holds `must` types directly — NO `Vec.new_linear` or `push_linear`!
    var files: Vec[TempFile] = []
    for p in paths {
        files.push(TempFile.create(p)?)
    }
    // `files` is automatically `must` because `TempFile` is `must` -> must consume all!
    for take mut f in files {
        f.write(payload)?
        f.close()?
    }
}

// Single-file checked scope with `use`
pub fn write_one(path: Path, text: str) with fs.Write throws IoError {
    use mut f = TempFile.create(path)?   // guaranteed `f.close()?` on every exit
    f.write(text.as_bytes())?
}

// -----------------------------------------------------------------------------
// 5. Effect Polymorphism + Unified `try`/`catch` + Multi-Error Unions
// -----------------------------------------------------------------------------

pub fn page_size() -> usize with fs.Read {
    let text = fs.read_text("page_size.txt") ?? ""
    parse.usize(text.trim()) ?? 25
}

test "attenuated memory filesystem and multi-error catch" {
    with fs.memory({"page_size.txt": "50\n"}) {
        assert page_size() == 50

        // `try` reifies ANY multi-error row into a structural union `Result[T, E1 | E2]`
        let result = try {
            let raw = fs.read_bytes("header.bin")?   // throws IoError
            parse_header(raw)?                        // throws DecodeError
        }

        // Structural union implements `Display` automatically and supports leading-dot matching!
        let msg = match result {
            .Ok(v) => "ok: $v"
            .Err(IoError { kind: .NotFound, .. }) => "missing file"
            .Err(DecodeError.Truncated) => "truncated"
            .Err(other) => "failed: $other"
        }
        assert msg == "missing file"
    }
}

// -----------------------------------------------------------------------------
// 6. Guaranteed Tail Calls (`become`) & Comptime SQL + Reflection
// -----------------------------------------------------------------------------

pub copy enum Op { Push(i64), Add, Halt }

pub fn run_vm(ops: [Op], pc: usize, mut stack: Vec[i64]) -> i64
    requires pc < ops.len()
{
    match ops[pc] {
        .Push(v) => {
            stack.push(v)
            check pc + 1 < ops.len() else return v
            become run_vm(ops, pc + 1, mut stack)   // guaranteed constant stack!
        }
        .Add => {
            let b = stack.pop() ?? 0
            let a = stack.pop() ?? 0
            stack.push(a + b)
            check pc + 1 < ops.len() else return a + b
            become run_vm(ops, pc + 1, mut stack)
        }
        .Halt => stack.pop() ?? 0
    }
}

@derive(sql.Row, Eq, Display)
pub struct Order {
    pub customer: str
    pub total: i64
}

// Pure `comptime` reflection — no AST-quoting deriver plugin needed!
pub fn field_names[T]() -> [str] of(static) {
    comptime [field.name for field in Type.fields(T)]
}

test "compile-time validated SQL query and reflection" {
    assert field_names[Order]() == ["customer", "total"]

    with sql.sqlite.memory() {
        sql.exec(sql"CREATE TABLE orders(customer TEXT, total INTEGER)")?
        sql.exec(sql"INSERT INTO orders VALUES ('Acme', 45), ('Beacon', 180)")?
        let min_total: i64 = 100
        // `sql"..."` validates syntax & binds `$min_total` type-safely at compile time!
        let rows = sql.query_as[Order](
            sql"SELECT customer, total FROM orders WHERE total > $min_total"
        )?
        assert rows.len() == 1 && rows[0].customer == "Beacon"
    }
}
