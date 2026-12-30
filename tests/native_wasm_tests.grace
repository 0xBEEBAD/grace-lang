// Exercise the MIR emitter without a linker or a browser runtime.
use std.fs
use std.str
use std.sys
use compiler.ast.*
use compiler.checker.{check_module}
use compiler.parser.{parse_program_for_target}
use compiler.native_target.{NATIVE_WEB}
use compiler.mir_lower.{mir_lower_module}
use compiler.mir_opt.{mir_optimize}
use compiler.mir.*
use compiler.mir_wasm.*

fn value(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let v = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, op, ty, sub, v, a, b, c, imm)
    v
}

fn constant(mut m: MirMod, bb: i64, n: i64) -> i64 {
    value(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, -1, -1, n)
}

fn arg(mut m: MirMod, bb: i64, ty: i64, idx: i64) -> i64 {
    value(mut m, bb, MOP_ARG, ty, 0, -1, -1, -1, idx)
}

fn bin(mut m: MirMod, bb: i64, op: i64, a: i64, b: i64) -> i64 {
    value(mut m, bb, op, MT_I64, 0, a, b, -1, 0)
}

fn ret(mut m: MirMod, bb: i64, v: i64) {
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, v, -1, -1, 0)
}

fn run_wasm(m: MirMod, entry: i64, init: i64, checks: str) with fs.Write {
    let err = mir_verify(m)
    assert(err == "", err)
    let image = wasm_codegen_mir(m, entry, init)
    assert(image.len() > 8, wasm_mir_error())
    assert image.read_u32_le(0) == 0x6d736100
    var engine = sys.find_in_path("node")
    if engine == "" { engine = sys.find_in_path("bun") }
    if engine == "" { println("  skipping execution (Node/Bun unavailable)"); return }
    let path = fs.path_join(sys.temp_dir(), "grace_wasm_" + str.from_i64(sys.pid()) + ".wasm")
    assert fs.write_bytes(path, image)
    defer { let _ = fs.remove(path) }
    var args = StrVec.new()
    args.push(engine)
    args.push("-e")
    args.push("const bytes=require('fs').readFileSync(process.argv[1]),assert=require('assert').strict;const mod=new WebAssembly.Module(bytes);" + checks)
    args.push(path)
    let rc = sys.exec_capture(args)
    if rc != 0 { println(sys.last_stderr()) }
    assert rc == 0
}

test "Wasm raw exports, scalar calling convention and dead-code elimination" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let entry = mir_add_bb(mut m, main)
    ret(mut m, entry, constant(mut m, entry, -9007199254740993))
    let scale = mir_add_fn(mut m, "gm_std_rt_uweb__scale", 2, MT_F64, MF_EXPORT)
    let bb = mir_add_bb(mut m, scale)
    let x = arg(mut m, bb, MT_I64, 0)
    let y = arg(mut m, bb, MT_F64, 1)
    let f = value(mut m, bb, MOP_I64_TO_F64, MT_F64, 0, x, -1, -1, 0)
    ret(mut m, bb, value(mut m, bb, MOP_FMUL, MT_F64, 0, f, y, -1, 0))
    let dead = mir_add_fn(mut m, "server", 0, MT_PTR, 0)
    let other = mir_add_bb(mut m, dead)
    let secret = mir_intern_str(mut m, "server-only-literal")
    ret(mut m, other, value(mut m, other, MOP_CONST_STR, MT_PTR, 0, -1, -1, -1, secret))
    run_wasm(m, main, -1, "const e=new WebAssembly.Instance(mod,{}).exports;assert.deepEqual(WebAssembly.Module.imports(mod),[]);assert(!bytes.includes('server-only-literal'));assert.equal(e.start(),-9007199254740993n);assert.equal(e.scale(3n,1.5),4.5)")
}

fn run_source(path: str, src: str, level: i64, checks: str) with fs.Read + fs.Write {
    let root = parse_program_for_target(path, src, false, "mir", NATIVE_WEB)
    let errors = check_module(root)
    assert(errors == 0, diag_render_all(src, path))
    diag_clear()
    var m = mir_lower_module(root, false, false)
    assert(diag_error_count() == 0, diag_render_all(src, path))
    let entry = mir_find_fn(m, "main")
    let init = mir_find_fn(m, "grace_rt_init")
    assert entry >= 0 && init >= 0
    mir_optimize(mut m, level)
    run_wasm(m, entry, init, checks)
}

fn start_checks() -> str {
    "const e=new WebAssembly.Instance(mod,{grace:{" +
    "grace_js_write:(fd,p,n)=>{process.stderr.write(Buffer.from(e.memory.buffer,Number(p),Number(n)));return n}," +
    "grace_js_exit:code=>assert.fail('Grace exited with '+code)}}).exports;"
}

test "Wasm init, loop phi swaps and repeated calls from JavaScript" {
    let program = "@export\nfn fib(n:i64)->i64 { var a=0; var b=1; var i=0; " +
        "while i<n { let t=a+b; a=b; b=t; i+=1 }; a }\nfn main()->i64 { fib(10) }"
    let checks = start_checks() + "assert.equal(e.start(),55n);assert.equal(e.fib(20n),6765n);assert.equal(e.fib(0n),0n)"
    run_source("fib.grace", program, 0, checks)
    run_source("fib.grace", program, 3, checks)
}

test "Wasm SIMD across both halves, packed bytes, masks, widening and reductions" {
    run_source("simd.grace", include_str("tests/native_arm64_simd.grace"), 3, start_checks() + "assert.equal(e.start(),0n)")
}

test "Wasm fullstack app renders, calls remote RPC, handles input and navigates" {
    run_source("examples/fullstack_app.grace", include_str("examples/fullstack_app.grace"), 3, include_str("tests/native_wasm_ui.js"))
}

fn export_binary(mut m: MirMod, name: str, op: i64) {
    let ty = if op >= MOP_SADD_OVF && op <= MOP_SMUL_OVF { MT_BOOL } else { MT_I64 }
    let fid = mir_add_fn(mut m, name, 2, ty, MF_EXPORT)
    let bb = mir_add_bb(mut m, fid)
    let a = arg(mut m, bb, MT_I64, 0)
    let b = arg(mut m, bb, MT_I64, 1)
    ret(mut m, bb, value(mut m, bb, op, ty, 0, a, b, -1, 0))
}

test "Wasm signed overflow, saturating arithmetic and upper half of an unsigned product" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_VOID, 0)
    ret(mut m, mir_add_bb(mut m, main), -1)
    export_binary(mut m, "mulhi", MOP_MULHI_U)
    export_binary(mut m, "overflow", MOP_SMUL_OVF)
    export_binary(mut m, "add", MOP_SADD_SAT)
    export_binary(mut m, "sub", MOP_SSUB_SAT)
    let checks = "const e=new WebAssembly.Instance(mod,{}).exports;" +
        "const min=-(1n<<63n),max=~min,clamp=n=>n>max?max:n<min?min:n,u=n=>BigInt.asUintN(64,n);" +
        "const values=[min,max,-1n,0n,1n,2n,0xaaaaaaaa55555555n-(1n<<64n),0xffffffffn,0x100000001n];" +
        "for(const a of values)for(const b of values){" +
        "assert.equal(u(e.mulhi(a,b)),(u(a)*u(b))>>64n);" +
        "assert.equal(e.overflow(a,b),BigInt(a*b!==clamp(a*b)));" +
        "assert.equal(e.add(a,b),clamp(a+b));assert.equal(e.sub(a,b),clamp(a-b))}"
    run_wasm(m, main, -1, checks)
}

test "Wasm stack, overlap-safe copy, memory.fill, low pointer bits and atomic updates" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, main)
    let stack = value(mut m, bb, MOP_ALLOCA, MT_PTR, 32, -1, -1, -1, 32)
    let high = bin(mut m, bb, MOP_ADD, stack, constant(mut m, bb, 0x100000000))
    let byte = constant(mut m, bb, 255)
    let count = constant(mut m, bb, 8)
    let _ = mir_emit(mut m, bb, MOP_MEMSET, MT_VOID, 0, -1, high, byte, count, 0)
    let delta = constant(mut m, bb, 1)
    let first = value(mut m, bb, MOP_ATOMIC_XADD, MT_I64, 0, stack, delta, -1, 0)
    let zero = constant(mut m, bb, 0)
    let next = constant(mut m, bb, 0x12345678)
    let ok = value(mut m, bb, MOP_ATOMIC_CAS, MT_BOOL, 0, stack, zero, next, 0)
    let bad = value(mut m, bb, MOP_ATOMIC_CAS, MT_BOOL, 0, stack, zero, byte, 0)
    let to = bin(mut m, bb, MOP_ADD, stack, delta)
    let _ = mir_emit(mut m, bb, MOP_MEMMOVE, MT_VOID, 0, -1, to, stack, count, 0)
    let word = value(mut m, bb, MOP_LOAD, MT_I64, MW_I64, stack, -1, -1, 0)
    let sum = bin(mut m, bb, MOP_ADD, first, ok)
    ret(mut m, bb, bin(mut m, bb, MOP_ADD, word, bin(mut m, bb, MOP_ADD, sum, bad)))
    run_wasm(m, main, -1, "const e=new WebAssembly.Instance(mod,{}).exports;for(let i=0;i<150000;i++)assert.equal(e.start(),0x1234567878n)")
}

test "Wasm rejects reachable host-only instructions with their function name and clears old errors" {
    var m = mir_new()
    let bad = mir_add_fn(mut m, "host_only", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, bad)
    ret(mut m, bb, value(mut m, bb, MOP_RDTSC, MT_I64, 0, -1, -1, -1, 0))
    let failed = wasm_codegen_mir(m, bad, -1)
    assert failed.len() == 0
    assert str.contains(wasm_mir_error(), "rdtsc")
    assert str.contains(wasm_mir_error(), "host_only")
    let good = mir_add_fn(mut m, "main", 0, MT_VOID, 0)
    ret(mut m, mir_add_bb(mut m, good), -1)
    let image = wasm_codegen_mir(m, good, -1)
    assert image.len() > 0 && wasm_mir_error() == ""
}

test "Wasm f16 conversion preserves finite half values, signed zeros and infinities" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_VOID, 0)
    ret(mut m, mir_add_bb(mut m, main), -1)
    let decode = mir_add_fn(mut m, "decode", 1, MT_F32, MF_EXPORT)
    let db = mir_add_bb(mut m, decode)
    let bits = arg(mut m, db, MT_I64, 0)
    ret(mut m, db, value(mut m, db, MOP_F16_TO_F32, MT_F32, 0, bits, -1, -1, 0))
    let encode = mir_add_fn(mut m, "encode", 1, MT_I64, MF_EXPORT)
    let eb = mir_add_bb(mut m, encode)
    let num = arg(mut m, eb, MT_F32, 0)
    ret(mut m, eb, value(mut m, eb, MOP_F32_TO_F16, MT_I64, 0, num, -1, -1, 0))
    let checks = "const e=new WebAssembly.Instance(mod,{}).exports;" +
        "for(let i=0n;i<=65535n;i++){const x=e.decode(i);" +
        "if((i&32767n)>31744n)assert(Number.isNaN(x));else assert.equal(e.encode(x),i)}" +
        "assert.equal(e.decode(1n),2**-24);assert.equal(e.decode(0x7bffn),65504);" +
        "assert.equal(e.encode(1+2**-11),0x3c00n);assert.equal(e.encode(1+3*2**-11),0x3c02n)"
    run_wasm(m, main, -1, checks)
}

test "Wasm become transfers control without growing the call stack" {
    let src = "fn even(n:i64)->i64 { if n==0 { return 1 }; become odd(n-1) }\n" +
        "fn odd(n:i64)->i64 { if n==0 { return 0 }; become even(n-1) }\n" +
        "fn main()->i64 { even(1000000) }"
    run_source("tail.grace", src, 0, start_checks() + "assert.equal(e.start(),1n)")
}

test "Wasm memory intrinsics are inline and only referenced externs are imported" {
    var m = mir_new()
    let size = mir_add_ext_sym(mut m, "grace_wasm_memory_size")
    let grow = mir_add_ext_sym(mut m, "grace_wasm_memory_grow")
    let twice = mir_add_ext_sym(mut m, "twice")
    let _ = mir_add_ext_sym(mut m, "dead")
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, main)
    var args = Vec[i64].new()
    let pages = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, pages, -1, size, args)
    let old = mir_new_vreg(mut m, MT_I64)
    args.push(constant(mut m, bb, 1))
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, old, -1, grow, args)
    args[0] = bin(mut m, bb, MOP_ADD, pages, old)
    let result = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, result, -1, twice, args)
    ret(mut m, bb, result)
    let checks = "assert.deepEqual(WebAssembly.Module.imports(mod),[{module:'grace',name:'twice',kind:'function'}]);" +
        "const e=new WebAssembly.Instance(mod,{grace:{twice:x=>2n*x}}).exports;" +
        "const n=e.memory.buffer.byteLength;assert.equal(e.start(),BigInt(n/65536)*4n);assert.equal(e.memory.buffer.byteLength,n+65536)"
    run_wasm(m, main, -1, checks)
}

test "Wasm SQLite keeps memory transactions independent of native file locks" {
    let src = "use std.sqlite.{Sqlite}\nfn main() -> i64 with fs.Read + fs.Write { " +
        "var db = Sqlite.open_memory(); assert db.exec(\"CREATE TABLE t(id INTEGER PRIMARY KEY); INSERT INTO t VALUES(42)\"); " +
        "assert db.query_str(\"SELECT current_timestamp\") == \"1970-01-01 00:00:00\"; " +
        "assert !Sqlite.open(\"unavailable.db\").is_valid(); db.query_i64(\"SELECT id FROM t\") }"
    let checks = start_checks().replace("grace_js_write:", "grace_js_unix_ms:()=>0n,grace_js_random:(p,n)=>{require('node:crypto').randomFillSync(Buffer.from(e.memory.buffer,Number(p),Number(n)));return n},grace_js_write:")
    run_source("memory.grace", src, 3, checks + "assert.equal(e.start(),42n)")
}
