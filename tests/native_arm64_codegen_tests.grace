// Whole-function AArch64 tests. Check the emitted code on every host, then
// run it on Linux arm64 or with qemu-user when available.
use std.fs
use std.math
use std.str
use std.sys
use std.time
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_isel.*
use compiler.arm64_elf.*

fn value(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let v = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, op, ty, sub, v, a, b, c, imm)
    v
}

fn integer(mut m: MirMod, bb: i64, n: i64) -> i64 {
    value(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, -1, -1, n)
}

fn float64(mut m: MirMod, bb: i64, x: f64) -> i64 {
    value(mut m, bb, MOP_CONST_F64, MT_F64, 0, -1, -1, -1, math.f64_to_bits(x))
}

fn binary(mut m: MirMod, bb: i64, op: i64, lhs: i64, rhs: i64) -> i64 {
    value(mut m, bb, op, MT_I64, 0, lhs, rhs, -1, 0)
}

fn ret(mut m: MirMod, bb: i64, v: i64) {
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, v, -1, -1, 0)
}

// Compare all 64 bits inside the image. An unexpected status identifies
// which branch failed, even when only upper bits were incorrect.
fn require_value(mut m: MirMod, bb: i64, got: i64, want: i64) -> i64 {
    let fail = mir_add_bb(mut m, m.bb_fn[bb])
    let next = mir_add_bb(mut m, m.bb_fn[bb])
    let expected = integer(mut m, bb, want)
    let _ = mir_emit(mut m, bb, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, got, expected, -1, mir_pack_bb_pair(next, fail))
    ret(mut m, fail, integer(mut m, fail, fail))
    next
}

fn run_image(m: MirMod, entry: i64, expected: i64) with fs.Write {
    run_abi(m, entry, expected, false)
}

// For pure computation we can test the Apple calling convention on Linux
// too. Only the entry stub makes a system call, and it is always Linux here.
fn run_abi(m: MirMod, entry: i64, expected: i64, darwin: bool) with fs.Write {
    let err = mir_verify(m)
    assert(str.len(err) == 0, err)
    var code = arm64_new()
    assert(arm64_codegen(mut code, m, darwin), code.error)
    let image = arm64_elf_link_bytes(m, mut code, entry, -1)
    assert(image.len() > 0, code.error)
    var argv = StrVec.new()
    if sys.os() != "linux" || sys.arch() != "aarch64" {
        var emulator = sys.find_in_path("qemu-aarch64-static")
        if emulator == "" { emulator = sys.find_in_path("qemu-aarch64") }
        if emulator == "" {
            println("  skipped execution (qemu-aarch64 unavailable)")
            return
        }
        argv.push(emulator)
    }
    let path = fs.path_join(sys.temp_dir(), "grace_arm64_codegen_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns()))
    assert fs.write_bytes(path, image)
    defer { let _ = fs.remove(path) }
    assert fs.chmod_exec(path)
    argv.push(path)
    let rc = sys.exec_capture(argv)
    if rc != expected { println("unexpected AArch64 status " + str.from_i64(rc) + " " + sys.last_stderr()) }
    assert rc == expected
}

test "AArch64 materializes constants and rejects misaligned or out-of-range relocations" {
    var a = arm64_new()
    a64_mov_imm(mut a, 2, -1)
    a64_mov_imm(mut a, 3, 0xffff0000)
    a64_mov_imm(mut a, 4, 0x1234000000000000)
    assert a.code.len() == 12
    assert a.code.read_u32_le(0) == 0x92800002
    assert a.code.read_u32_le(4) == 0x129fffe3
    assert a.code.read_u32_le(8) == 0xd2e24684
    a64_call(mut a, 0, false, false)
    assert a64_patch_reloc(mut a.code, 12, A64_REL_CALL, 0x8000000, 0)
    assert a.code.read_u32_le(12) == 0x96000000
    assert !a64_patch_reloc(mut a.code, 12, A64_REL_CALL, 0, 0x8000000)
    assert !a64_patch_reloc(mut a.code, 12, A64_REL_CALL, 0, 7)
    a64_symbol(mut a, 15, A64_REL_RO, 5, 0)
    assert a64_patch_reloc(mut a.code, 16, A64_REL_RO, 0x100000000, 0x0abc)
    assert a.code.read_u32_le(16) == 0x9080000f
    assert a.code.read_u32_le(20) == 0x912af1ef
    assert !a64_patch_reloc(mut a.code, 16, A64_REL_RO, 0, 0x100000000)
    assert !a64_patch_reloc(mut a.code, 16, A64_REL_CALL, 0, 4)
}

test "AArch64 scalar signed and unsigned ALU, overflow, shifts, and masks" {
    var m = mir_new()
    let fnid = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    var bb = mir_add_bb(mut m, fnid)
    let lo = integer(mut m, bb, 1 << 63)
    let hi = integer(mut m, bb, 0x7fffffffffffffff)
    let one = integer(mut m, bb, 1)
    let two = integer(mut m, bb, 2)
    let neg = integer(mut m, bb, -1)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_SADD_SAT, hi, one), 0x7fffffffffffffff)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_SSUB_SAT, lo, one), 1 << 63)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_MULHI_U, neg, neg), -2)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_UDIV, neg, two), 0x7fffffffffffffff)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_SREM, neg, two), -1)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_UREM, neg, two), 1)
    let ovf = value(mut m, bb, MOP_SMUL_OVF, MT_BOOL, 0, hi, two, -1, 0)
    bb = require_value(mut m, bb, ovf, 1)
    let counts = binary(mut m, bb, MOP_ADD, two, one)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_ROTL, lo, counts), 4)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_ROTR, two, two), 1 << 63)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_ASHR, lo, one), 0xc000000000000000)
    let alternating = integer(mut m, bb, 0xf0f0f0f0f0f0f0f0)
    let bits = binary(mut m, bb, MOP_AND, hi, alternating)
    bb = require_value(mut m, bb, bits, 0x70f0f0f0f0f0f0f0)
    let n = value(mut m, bb, MOP_POPCNT, MT_I64, 0, bits, -1, -1, 0)
    ret(mut m, bb, n)
    run_image(m, fnid, 31)
}

test "AArch64 floating conversion, unordered comparison, FMA and half precision" {
    var m = mir_new()
    let fnid = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    var bb = mir_add_bb(mut m, fnid)
    let x = float64(mut m, bb, -1.5)
    let y = float64(mut m, bb, 4.0)
    let z = float64(mut m, bb, 9.0)
    let fused = value(mut m, bb, MOP_FFMA, MT_F64, 0, x, y, z, 0)
    let small = value(mut m, bb, MOP_F64_TO_F32, MT_F32, 0, fused, -1, -1, 0)
    let half = value(mut m, bb, MOP_F32_TO_F16, MT_I64, 0, small, -1, -1, 0)
    bb = require_value(mut m, bb, half, 0x4200)
    let expanded = value(mut m, bb, MOP_F16_TO_F32, MT_F32, 0, half, -1, -1, 0)
    let word = value(mut m, bb, MOP_F32_TO_BITS, MT_I64, 0, expanded, -1, -1, 0)
    bb = require_value(mut m, bb, word, 0x40400000)
    let nan = value(mut m, bb, MOP_CONST_F64, MT_F64, 0, -1, -1, -1, 0x7ff8000000000000)
    let lt = value(mut m, bb, MOP_FCMP, MT_BOOL, CC_SLT, nan, x, -1, 0)
    bb = require_value(mut m, bb, lt, 0)
    let ge = value(mut m, bb, MOP_FCMP, MT_BOOL, CC_UGE, x, nan, -1, 0)
    bb = require_value(mut m, bb, ge, 0)
    let f32 = value(mut m, bb, MOP_I64_TO_F64, MT_F32, 0, integer(mut m, bb, -81), -1, -1, 0)
    let i = value(mut m, bb, MOP_F64_TO_I64, MT_I64, 0, f32, -1, -1, 0)
    bb = require_value(mut m, bb, i, -81)
    let ne = value(mut m, bb, MOP_FCMP, MT_BOOL, CC_NE, x, nan, -1, 0)
    let selected = value(mut m, bb, MOP_SELECT, MT_F64, 0, ne, z, y, 0)
    ret(mut m, bb, value(mut m, bb, MOP_F64_TO_I64, MT_I64, 0, selected, -1, -1, 0))
    run_image(m, fnid, 9)
}

test "AArch64 large aligned stack frame, overlapping variable length moves and atomic results" {
    var m = mir_new()
    let fnid = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    var bb = mir_add_bb(mut m, fnid)
    let buf = value(mut m, bb, MOP_ALLOCA, MT_PTR, 64, -1, -1, -1, 65536)
    let offset = binary(mut m, bb, MOP_AND, buf, integer(mut m, bb, 63))
    bb = require_value(mut m, bb, offset, 0)
    let start = value(mut m, bb, MOP_LEA, MT_PTR, 0, buf, -1, 1, 64000)
    let next = value(mut m, bb, MOP_LEA, MT_PTR, 0, start, -1, 1, 1)
    let n = binary(mut m, bb, MOP_ADD, integer(mut m, bb, 64), integer(mut m, bb, 3))
    let fill = integer(mut m, bb, 0xab)
    let _ = mir_emit(mut m, bb, MOP_MEMSET, MT_VOID, 0, -1, start, fill, n, 0)
    let _ = mir_emit(mut m, bb, MOP_STORE, MT_VOID, MW_U8, -1, start, integer(mut m, bb, 19), -1, 31)
    let _ = mir_emit(mut m, bb, MOP_MEMMOVE, MT_VOID, 0, -1, next, start, n, 0)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD, MT_I64, MW_U8, start, -1, -1, 32), 19)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD, MT_I64, MW_I8, start, -1, -1, 67), -85)
    let _ = mir_emit(mut m, bb, MOP_MEMMOVE, MT_VOID, 0, -1, start, next, n, 0)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD, MT_I64, MW_U8, buf, -1, -1, 64031), 19)
    let old = integer(mut m, bb, 7)
    let new = integer(mut m, bb, 41)
    let _ = mir_emit(mut m, bb, MOP_ATOMIC_STORE, MT_VOID, 0, -1, buf, old, -1, 0)
    let fail = value(mut m, bb, MOP_ATOMIC_CAS, MT_BOOL, 0, buf, new, old, 0)
    bb = require_value(mut m, bb, fail, 0)
    let ok = value(mut m, bb, MOP_ATOMIC_CAS, MT_BOOL, 0, buf, old, new, 0)
    bb = require_value(mut m, bb, ok, 1)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_ATOMIC_XADD, buf, old), 41)
    bb = require_value(mut m, bb, binary(mut m, bb, MOP_ATOMIC_XOR, buf, old), 48)
    ret(mut m, bb, value(mut m, bb, MOP_ATOMIC_LOAD, MT_I64, 0, buf, -1, -1, 0))
    run_image(m, fnid, 55)
}

test "AArch64 indexed addressing uses byte and element scales and preserves signed loads" {
    var m = mir_new()
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    var bb = mir_add_bb(mut m, entry)
    let ptr = value(mut m, bb, MOP_ALLOCA, MT_PTR, 16, -1, -1, -1, 64)
    let idx = binary(mut m, bb, MOP_ADD, integer(mut m, bb, 1), integer(mut m, bb, 2))
    let n = integer(mut m, bb, -123)
    let _ = mir_emit(mut m, bb, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_I32, 4), -1, ptr, idx, n, 0)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD, MT_I64, MW_I32, ptr, -1, -1, 12), -123)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD_IDX, MT_I64, MW_U32, ptr, idx, 4, 0), 0xffffff85)
    let _ = mir_emit(mut m, bb, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_U16, 1), -1, ptr, idx, n, 0)
    bb = require_value(mut m, bb, value(mut m, bb, MOP_LOAD_IDX, MT_I64, MW_I16, ptr, idx, 1, 0), -123)
    let _ = mir_emit(mut m, bb, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_F64, 8), -1, ptr, idx, float64(mut m, bb, 82.5), 0)
    let x = value(mut m, bb, MOP_LOAD_IDX, MT_F64, MW_F64, ptr, idx, 8, 0)
    ret(mut m, bb, value(mut m, bb, MOP_F64_TO_I64, MT_I64, 0, x, -1, -1, 0))
    run_image(m, entry, 82)
}

test "AArch64 indirect mixed register and stack arguments preserve floating and paired-vector values" {
    var m = mir_new()
    let target = mir_add_fn(mut m, "mix", 20, MT_I64, 0)
    let body = mir_add_bb(mut m, target)
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let caller = mir_add_bb(mut m, entry)
    var args = Vec[i64].new()
    var params = Vec[i64].new()
    var i = 0
    while i < 20 {
        var ty = MT_I64
        var arg = integer(mut m, caller, i + 1)
        if i % 2 != 0 {
            if i == 7 || i == 19 {
                ty = MT_V256
                arg = value(mut m, caller, MOP_VSPLAT, ty, VSUB_I32X8, arg, -1, -1, 0)
            } else {
                ty = MT_F64
                arg = float64(mut m, caller, ((i + 1) as f64) + 0.25)
            }
        }
        args.push(arg)
        params.push(value(mut m, body, MOP_ARG, ty, 0, -1, -1, -1, i))
        i += 1
    }
    var total = integer(mut m, body, 0)
    i = 0
    while i < 20 {
        var elem = params[i]
        if i == 7 || i == 19 { elem = value(mut m, body, MOP_VEXTRACT, MT_I64, VSUB_I32X8, elem, -1, -1, 7) }
        else if i % 2 != 0 { elem = value(mut m, body, MOP_F64_TO_I64, MT_I64, 0, elem, -1, -1, 0) }
        total = binary(mut m, body, MOP_ADD, total, elem)
        i += 1
    }
    ret(mut m, body, total)
    let ptr = value(mut m, caller, MOP_CONST_FN, MT_PTR, 0, -1, -1, -1, target)
    let result = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, caller, MOP_CALL_IND, MT_I64, result, ptr, 0, args)
    ret(mut m, caller, result)
    run_image(m, entry, 210)
}

test "AArch64 thread record installation uses the platform register" {
    var m = mir_new()
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, entry)
    let tls = value(mut m, bb, MOP_ALLOCA, MT_PTR, 16, -1, -1, -1, 64)
    let _ = mir_emit(mut m, bb, MOP_SET_THREAD_PTR, MT_VOID, 0, -1, tls, -1, -1, 0)
    let addr = value(mut m, bb, MOP_THREAD_PTR, MT_PTR, 0, -1, -1, -1, 0)
    let result = value(mut m, bb, MOP_ICMP, MT_BOOL, CC_EQ, tls, addr, -1, 0)
    ret(mut m, bb, result)
    assert mir_has_side_effects(MOP_SET_THREAD_PTR)
    assert mir_op_vreg_mask(MOP_SET_THREAD_PTR) == 1
    run_image(m, entry, 1)
    var darwin = arm64_new()
    assert arm64_codegen(mut darwin, m, true)
    var i = 0
    var installed = false
    var loaded = false
    while i < darwin.code.len() {
        let word = darwin.code.read_u32_le(i)
        if (word & 0xffe0ffff) == 0xaa0003fc { installed = true }
        if (word & 0xffffffe0) == 0xaa1c03e0 { loaded = true }
        i += 4
    }
    assert installed && loaded
}

test "AArch64 tail calls reclaim the frame and permute incoming stack arguments" {
    var m = mir_new()
    let walk = mir_add_fn(mut m, "walk", 10, MT_I64, 0)
    let start = mir_add_bb(mut m, walk)
    let again = mir_add_bb(mut m, walk)
    let done = mir_add_bb(mut m, walk)
    var args = Vec[i64].new()
    var i = 0
    while i < 10 {
        args.push(value(mut m, start, MOP_ARG, MT_I64, 0, -1, -1, -1, i))
        i += 1
    }
    let zero = integer(mut m, start, 0)
    let _ = mir_emit(mut m, start, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, args[0], zero, -1, mir_pack_bb_pair(done, again))
    let high = binary(mut m, done, MOP_MUL, args[8], integer(mut m, done, 10))
    ret(mut m, done, binary(mut m, done, MOP_ADD, high, args[9]))
    args[0] = binary(mut m, again, MOP_SUB, args[0], integer(mut m, again, 1))
    let tmp = args[8]
    args[8] = args[9]
    args[9] = tmp
    let ptr = value(mut m, again, MOP_CONST_FN, MT_PTR, 0, -1, -1, -1, walk)
    let _ = mir_emit_call(mut m, again, MOP_TAILCALL_IND, MT_VOID, -1, ptr, 0, args)

    // The entry has no incoming stack area. Its tail call must instead use
    // ordinary call/return, followed by the constant-space recursion above.
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, entry)
    var initial = Vec[i64].new()
    initial.push(integer(mut m, bb, 1000001))
    i = 1
    while i < 10 { initial.push(integer(mut m, bb, i)); i += 1 }
    let _ = mir_emit_call(mut m, bb, MOP_TAILCALL, MT_VOID, -1, -1, walk, initial)
    run_image(m, entry, 98)
}

test "Apple ARM64 packs narrow stack arguments while Linux reserves full slots" {
    var m = mir_new()
    let target = mir_add_fn(mut m, "narrow", 13, MT_I64, 0)
    let body = mir_add_bb(mut m, target)
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let caller = mir_add_bb(mut m, entry)
    var args = Vec[i64].new()
    var params = Vec[i64].new()
    var i = 0
    while i < 13 {
        var ty = MT_I64
        var n = i
        if i == 8 { ty = MT_I8; n = -18 }
        if i == 9 { ty = MT_BOOL; n = 1 }
        if i == 10 { ty = MT_I16; n = -256 }
        if i == 11 { ty = MT_I32; n = 300 }
        args.push(value(mut m, caller, MOP_CONST_I64, ty, 0, -1, -1, -1, n))
        params.push(value(mut m, body, MOP_ARG, ty, 0, -1, -1, -1, i))
        i += 1
    }
    var sum = params[8]
    i = 9
    while i < 13 {
        sum = binary(mut m, body, MOP_ADD, sum, params[i])
        i += 1
    }
    ret(mut m, body, sum)
    let result = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, caller, MOP_CALL, MT_I64, result, -1, target, args)
    ret(mut m, caller, result)
    run_image(m, entry, 39)
    run_abi(m, entry, 39, true)
    var code = arm64_new()
    assert(arm64_codegen(mut code, m, true), code.error)
    // Incoming fields start at [fp+16], so the four narrow fields have
    // byte offsets 16, 17, 18 and 20. The final i64 follows at fp+24.
    var fields = 0
    i = code.fn_offs[target]
    while i < code.fn_offs[entry] {
        let op = code.code.read_u32_le(i) & ~31
        if op == 0x398043a0 { fields |= 1 }
        if op == 0x394047a0 { fields |= 2 }
        if op == 0x798027a0 { fields |= 4 }
        if op == 0xb98017a0 { fields |= 8 }
        if op == 0xf9400fa0 { fields |= 16 }
        i += 4
    }
    assert fields == 31
}
