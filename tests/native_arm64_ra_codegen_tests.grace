// Exercise the allocator/selector boundary with two simultaneous PHI cycles.
// The integer rotation spans callee-saved registers and spills, and the vector
// swap must preserve both halves of each spilled Q pair on the same edge.
use std.str
use std.fs
use std.sys
use std.time
use compiler.mir.*
use compiler.arm64_regalloc.*
use compiler.arm64_enc.*
use compiler.arm64_isel.*
use compiler.arm64_elf.*

fn op(mut m: MirMod, bb: i64, code: i64, ty: i64, sub: i64, x: i64, y: i64, imm: i64) -> i64 {
    let v = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, code, ty, sub, v, x, y, -1, imm)
    v
}

fn number(mut m: MirMod, bb: i64, n: i64) -> i64 {
    op(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, -1, n)
}

fn loop_phi(mut m: MirMod, header: i64, dst: i64, preds: Vec[i64], start: i64, next: i64) {
    var args = Vec[i64].new()
    args.push(start)
    args.push(next)
    let ty = m.vreg_ty[dst]
    let _ = mir_emit_phi(mut m, header, ty, dst, preds, args)
}

fn weighted_sum(mut m: MirMod) -> i64 {
    let fid = mir_add_fn(mut m, "weighted_sum", 12, MT_I64, 0)
    let bb = mir_add_bb(mut m, fid)
    var args = Vec[i64].new()
    var i = 0
    while i < 12 {
        args.push(op(mut m, bb, MOP_ARG, MT_I64, 0, -1, -1, i))
        i += 1
    }
    var sum = number(mut m, bb, 0)
    i = 0
    while i < 12 {
        let weight = number(mut m, bb, i + 1)
        let term = op(mut m, bb, MOP_MUL, MT_I64, 0, args[i], weight, 0)
        sum = op(mut m, bb, MOP_ADD, MT_I64, 0, sum, term, 0)
        i += 1
    }
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, sum, -1, -1, 0)
    fid
}

test "arm64 conditional backedge rotates registers and spills while swapping two 256-bit values" {
    var m = mir_new()
    let callee = weighted_sum(mut m)
    let fid = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let entry = mir_add_bb(mut m, fid)
    let header = mir_add_bb(mut m, fid)
    let done = mir_add_bb(mut m, fid)
    let buf = op(mut m, entry, MOP_ALLOCA, MT_PTR, 64, -1, -1, 64)
    var i = 0
    while i < 8 {
        let lane = number(mut m, entry, i + 17)
        let _ = mir_emit(mut m, entry, MOP_STORE, MT_VOID, MW_I64, -1, buf, lane, -1, i * 8)
        i += 1
    }
    let a = op(mut m, entry, MOP_LOAD, MT_V256, MW_V256, buf, -1, 0)
    let b = op(mut m, entry, MOP_LOAD, MT_V256, MW_V256, buf, -1, 32)
    let x = mir_new_vreg(mut m, MT_V256)
    let y = mir_new_vreg(mut m, MT_V256)
    var preds = Vec[i64].new()
    preds.push(entry)
    preds.push(header)
    loop_phi(mut m, header, x, preds, a, y)
    loop_phi(mut m, header, y, preds, b, x)
    var args = Vec[i64].new()
    i = 0
    while i < 12 {
        args.push(mir_new_vreg(mut m, MT_I64))
        i += 1
    }
    i = 0
    while i < 12 {
        let init = number(mut m, entry, i + 1)
        loop_phi(mut m, header, args[i], preds, init, args[(i + 1) % 12])
        i += 1
    }
    let one = number(mut m, entry, 1)
    let two = number(mut m, entry, 2)
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, header)
    let iter = mir_new_vreg(mut m, MT_I64)
    let next = mir_new_vreg(mut m, MT_I64)
    loop_phi(mut m, header, iter, preds, one, next)
    let sum = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, header, MOP_CALL, MT_I64, sum, -1, callee, args)
    let _ = mir_emit(mut m, header, MOP_ADD, MT_I64, 0, next, iter, one, -1, 0)
    let _ = mir_emit(mut m, header, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, next, two, -1, mir_pack_bb_pair(header, done))

    // After one backedge the arguments are 2..12, 1. Their weighted sum
    // is 584. Accumulate all mismatches before checking the exit status.
    let expected = number(mut m, done, 584)
    var diff = op(mut m, done, MOP_XOR, MT_I64, 0, sum, expected, 0)
    let mask = number(mut m, done, 63)
    let unaligned = op(mut m, done, MOP_AND, MT_I64, 0, buf, mask, 0)
    diff = op(mut m, done, MOP_OR, MT_I64, 0, diff, unaligned, 0)
    let _ = mir_emit(mut m, done, MOP_STORE, MT_VOID, MW_V256, -1, buf, x, -1, 0)
    let _ = mir_emit(mut m, done, MOP_STORE, MT_VOID, MW_V256, -1, buf, y, -1, 32)
    i = 0
    while i < 8 {
        let lane = op(mut m, done, MOP_LOAD, MT_I64, MW_I64, buf, -1, i * 8)
        let want = number(mut m, done, 17 + ((i + 4) % 8))
        let bits = op(mut m, done, MOP_XOR, MT_I64, 0, lane, want, 0)
        diff = op(mut m, done, MOP_OR, MT_I64, 0, diff, bits, 0)
        i += 1
    }
    let zero = number(mut m, done, 0)
    let ok = op(mut m, done, MOP_ICMP, MT_BOOL, CC_EQ, diff, zero, 0)
    let success = number(mut m, done, 73)
    let status_code = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, done, MOP_SELECT, MT_I64, 0, status_code, ok, success, zero, 0)
    let _ = mir_emit(mut m, done, MOP_RET, MT_VOID, 0, -1, status_code, -1, -1, 0)
    let err = mir_verify(m)
    assert(str.len(err) == 0, err)
    let cfg = mir_build_local_cfg(m, fid)
    var ra = arm64_regalloc_new(m)
    arm64_regalloc_into(m, cfg, mut ra)
    assert ra.saved_mask == (511 << 19)
    assert ra.reg[x] == -1 && ra.reg[y] == -1 && ra.offset[x] != ra.offset[y]

    var apple = arm64_new()
    assert(arm64_codegen(mut apple, m, true), apple.error)
    let path = sys.temp_dir() + "/grace_a64_ra_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns())
    assert arm64_elf_codegen_module(m, fid, -1, path) > 0
    var cmd = StrVec.new()
    if !str.eq(sys.os(), "linux") || !str.eq(sys.arch(), "aarch64") {
        var qemu = sys.find_in_path("qemu-aarch64-static")
        if str.len(qemu) == 0 { qemu = sys.find_in_path("qemu-aarch64") }
        if str.len(qemu) == 0 {
            let _ = fs.remove(path)
            println("  skipped execution (AArch64 QEMU user emulator unavailable)")
            return
        }
        cmd.push(qemu)
    }
    cmd.push(path)
    let status = sys.exec_capture(cmd)
    let _ = fs.remove(path)
    assert(status == 73, "unexpected AArch64 exit " + str.from_i64(status) + " " + sys.last_stderr())
}
