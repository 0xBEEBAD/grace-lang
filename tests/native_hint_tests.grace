use std.fs
use std.hint
use std.hint.{black_box as opaque}
use std.str
use std.sys
use std.time
use compiler.ast.*
use compiler.checker.{check_module}
use compiler.parser.{parse_program_for_target}
use compiler.native_target.{NATIVE_WEB}
use compiler.mir.*
use compiler.mir_lower.{mir_lower_module}
use compiler.mir_opt.{mir_optimize}
use compiler.mir_wasm.{wasm_codegen_mir, wasm_mir_error}

fn lower(src: str, level: i64) -> MirMod with fs.Read {
    let path = "hints.grace"
    let root = parse_program_for_target(path, src, false, "mir", NATIVE_WEB)
    let errors = check_module(root)
    assert(errors == 0, diag_render_all(src, path))
    diag_clear()
    var m = mir_lower_module(root, false, false)
    assert(diag_error_count() == 0, diag_render_all(src, path))
    let before = mir_verify(m)
    assert(before == "", before)
    mir_optimize(mut m, level)
    let after = mir_verify(m)
    assert(after == "", after)
    m
}

fn count(m: MirMod, name: str, op: i64) -> i64 {
    let fid = mir_find_fn(m, name)
    assert fid >= 0
    var n = 0
    for bb in mir_fn_bbs(m, fid) {
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == op { n += 1 }
            iid = m.in_next[iid]
        }
    }
    n
}

@noinline
fn guarded(n: i64, enabled: bool) -> i64 {
    if enabled { hint.assume(n != 0) }
    if hint.unlikely(n == 0) { return 7 }
    hint.assume(n != 0)
    if hint.likely(n > 0) { return 90 / n }
    -1
}

test "hints preserve values, control flow and expression evaluation" {
    let x = opaque(0x8123456789abcdef)
    assert x == 0x8123456789abcdef
    assert hint.black_box(-1) == -1
    assert guarded(opaque(0), false) == 7
    assert guarded(opaque(3), true) == 30
    assert guarded(opaque(-4), true) == -1
    var calls = 0
    let _ = hint.black_box({ calls += 1; calls })
    assert calls == 1
}

test "opaque values resist folding, elimination, commoning and loop hoisting" {
    let src = "use std.hint\nuse std.hint.{black_box as opaque}\n" +
        "fn main()->i64 { let x=opaque(7); let _=opaque(7); " +
        "for i in 0..100 { let _=hint.black_box(7) }; x * 3 + 1 }"
    assert mir_has_side_effects(MOP_BLACK_BOX)
    assert mir_op_vreg_mask(MOP_BLACK_BOX) == 1
    for level in 0..4 {
        let m = lower(src, level)
        assert count(m, "main", MOP_BLACK_BOX) == 3
        let fid = mir_find_fn(m, "main")
        let cfg = mir_build_local_cfg(m, fid)
        var inside = 0
        for r in 0..cfg.n_rpo {
            var iid = m.bb_first[cfg.rpo[r]]
            while iid >= 0 {
                if m.in_op[iid] == MOP_BLACK_BOX && cfg.loop_depth[r] > 0 { inside += 1 }
                if m.in_op[iid] == MOP_RET { assert m.in_op[m.vreg_def[m.in_a[iid]]] != MOP_CONST_I64 }
                iid = m.in_next[iid]
            }
        }
        assert inside == 1
    }
}

test "layout follows the annotated branch through promotion and comparison fusion" {
    let src = "use std.hint\nfn main(n:i64)->i64 { let rare=hint.unlikely(n==0); " +
        "if rare {return 10}; if hint.likely(n>0){return 20}; 30 }"
    for level in 0..4 {
        let m = lower(src, level)
        let fid = mir_find_fn(m, "main")
        let blocks = mir_fn_bbs(m, fid)
        let branch = m.bb_last[blocks[0]]
        assert mir_branch_hint(m, branch) == MH_UNLIKELY
        assert blocks[1] == mir_bb_succ_at(m, blocks[0], 1)
        if level > 0 { assert m.in_op[branch] == MOP_BR_ICMP }
        let text = mir_dump_fn(m, fid)
        assert str.contains(text, ".unlikely") && str.contains(text, ".likely")
    }
}

test "assumptions apply only after the check and only to the same SSA value" {
    let src = "use std.hint\n" +
        "@export\nfn known(n:i64)->i64 { hint.assume(n > 0); if n <= 0 {return 99}; 17 }\n" +
        "@export\nfn changed(n:i64)->i64 { hint.assume(n!=0); let a=hint.black_box(n); if a==0{return 1}; 2 }\n" +
        "@export\nfn joined(n:i64,flag:bool)->i64 { if flag {hint.assume(n!=0)}; if n==0 {return 1}; 2 }\n" +
        "fn main()->i64 { known(2) }"
    let dev = lower(src, 0)
    assert str.contains(mir_dump_fn(dev, mir_find_fn(dev, "known")), "br.assume")
    let release = lower(src, 3)
    assert count(release, "known", MOP_BR) + count(release, "known", MOP_BR_ICMP) == 0
    assert count(release, "changed", MOP_BR_ICMP) == 1
    assert count(release, "joined", MOP_BR_ICMP) == 1
}

test "Wasm materializes black_box and reports failed assumptions in dev" {
    let src = "use std.hint\n@export\nfn check_hint(n:i64)->i64 { hint.assume(n>0); hint.black_box(n)+4 }\n" +
        "fn main()->i64 { check_hint(38) }"
    let m = lower(src, 0)
    let image = wasm_codegen_mir(m, mir_find_fn(m,"main"), mir_find_fn(m,"grace_rt_init"))
    assert(image.len() > 8, wasm_mir_error())
    let runtime = sys.find_in_path("node")
    if runtime == "" { println("  skipped Wasm execution (Node unavailable)"); return }
    let path = fs.path_join(sys.temp_dir(), "grace_hint_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns()) + ".wasm")
    assert fs.write_bytes(path, image)
    defer { let _ = fs.remove(path) }
    var args = StrVec.new()
    args.push(runtime)
    args.push("-e")
    args.push("const assert=require('assert').strict,mod=new WebAssembly.Module(require('fs').readFileSync(process.argv[1]));" +
        "let text='';const e=new WebAssembly.Instance(mod,{grace:{" +
        "grace_js_write:(fd,p,n)=>{text+=Buffer.from(e.memory.buffer,Number(p),Number(n)).toString();return n}," +
        "grace_js_exit:code=>{throw Error('exit '+code)}}}).exports;" +
        "assert.equal(e.start(),42n);assert.equal(e.check_hint(1n),5n);" +
        "assert.throws(()=>e.check_hint(0n),/exit 101/);assert(text.includes('assumption_failed'))")
    args.push(path)
    let rc = sys.exec_capture(args)
    assert(rc == 0, sys.last_stderr())
}
