// Exercise vector lowering directly on a non-ARM build host. The same ELF
// runs natively on Linux ARM64 or via qemu-user where available.
use std.str
use std.sys
use std.fs
use std.time
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_simd.*
use compiler.arm64_elf.*

fn run_fixture(m: MirMod, mut a: Arm64Asm, expected: i64) with fs.Write {
    a64_exit(mut a, 0)
    a.fn_offs.push(0)
    let image = arm64_elf_link_bytes(m, mut a, 0, -1)
    assert(image.len() > 0, a.error)
    var args = StrVec.new()
    if !str.eq(sys.arch(), "aarch64") || !str.eq(sys.os(), "linux") {
        let qemu = sys.find_in_path("qemu-aarch64-static")
        if str.len(qemu) == 0 {
            println("  skipped SIMD execution (qemu-aarch64-static unavailable)")
            return
        }
        args.push(qemu)
    }
    let path = fs.path_join(sys.temp_dir(), "grace_neon_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns()))
    assert fs.write_bytes(path, image)
    assert fs.chmod_exec(path)
    args.push(path)
    let result = sys.exec_capture(args)
    let _ = fs.remove(path)
    assert(result == expected, "ARM64 SIMD fixture exited " + str.from_i64(result) + " " + sys.last_stderr())
}

fn load_q(mut a: Arm64Asm, q: i64, lo: i64, hi: i64) {
    a64_mov_imm(mut a, 0, lo)
    a64_mov_imm(mut a, 1, hi)
    a64_rr(mut a, 0x9e670000, q, 0) // FMOV dQ, x0
    a64_rr(mut a, 0x4e181c00, q, 1) // INS vQ.d[1], x1
}

fn check_x(mut a: Arm64Asm, reg: i64, expected: i64, id: i64) {
    let next = a64_label(mut a)
    a64_mov_imm(mut a, 1, expected)
    a64_rrr(mut a, 0xeb000000, 31, reg, 1)
    a64_branch(mut a, 0x54000000, next) // B.EQ
    a64_exit(mut a, id)
    a64_bind(mut a, next)
}

fn check_q(mut a: Arm64Asm, q: i64, lo: i64, hi: i64, id: i64) {
    a64_rr(mut a, 0x4e083c00, 0, q) // UMOV x0, vQ.d[0]
    check_x(mut a, 0, lo, id)
    a64_rr(mut a, 0x4e183c00, 0, q) // UMOV x0, vQ.d[1]
    check_x(mut a, 0, hi, id)
}

// Build the MIR metadata consumed by the selector. Feed fixed physical
// registers to isolate it from allocation and the function calling convention.
fn emit_op(mut a: Arm64Asm, mut m: MirMod, op: i64, sub: i64, imm: i64, src_ty: i64,
           ty: i64, d: i64, n: i64, rhs: i64, acc: i64) {
    let v = mir_new_vreg(mut m, src_ty)
    let dst = mir_new_vreg(mut m, ty)
    let id = mir_emit(mut m, 0, op, ty, sub, dst, v, -1, -1, imm)
    assert(arm64_simd(mut a, m, id, d, n, rhs, acc), a.error)
}

fn fixture() -> MirMod {
    var m = mir_new()
    let f = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let _ = mir_add_bb(mut m, f)
    m
}

test "ARM64 paired encodings and invalid operands are checked without a runner" {
    var m = fixture()
    var a = arm64_new()
    emit_op(mut a, mut m, MOP_VADD, VSUB_I32X8, 0, MT_V256, MT_V256, 28, 30, 16, -1)
    assert a.code.len() == 8
    assert a.code.read_u32_le(0) == 0x4eb087dc // ADD v28.4s, v30.4s, v16.4s
    assert a.code.read_u32_le(4) == 0x4eb187fd // ADD v29.4s, v31.4s, v17.4s
    let src = mir_new_vreg(mut m, MT_V128)
    let dst = mir_new_vreg(mut m, MT_I64)
    let op = mir_emit(mut m, 0, MOP_VEXTRACT, MT_I64, VSUB_U8X16, dst, src, -1, -1, 16)
    assert !arm64_simd(mut a, m, op, 7, 16, -1, -1)
    assert str.len(a.error) > 0 && a.code.len() == 8
    a.error = ""
    assert !arm64_simd(mut a, m, 0, 28, 30, -1, -1)
    assert str.len(a.error) > 0 && a.code.len() == 8
}

test "ARM64 NEON movemask extracts raw sign bits in lane order for every width" {
    var m = fixture()
    var a = arm64_new()
    // Include non-mask values so an implementation comparing the low bit
    // or assuming that every lane is already all-zero/all-one fails.
    var sub = VSUB_U8X16
    while sub <= VSUB_F64X4 {
        let ty = if (sub & 1) == 0 { MT_V128 } else { MT_V256 }
        let lanes = mir_vsub_lane_count(sub)
        let bits = (mir_ty_size(ty) * 8) / lanes
        var i = 0
        while i < lanes {
            var words = Vec[i64].zeroed(4)
            let pos = (i + 1) * bits - 1
            words[pos / 64] = 1 << (pos % 64)
            load_q(mut a, 30, words[0] | 1, words[1] | 1)
            if ty == MT_V256 { load_q(mut a, 31, words[2] | 1, words[3] | 1) }
            emit_op(mut a, mut m, MOP_VMOVEMASK, sub, 0, ty, MT_I64, 7, 30, -1, -1)
            check_x(mut a, 7, 1 << i, 10 + sub)
            i += 1
        }
        sub += 1
    }
    run_fixture(m, mut a, 0)
}

test "ARM64 byte dots accumulate exact signed and unsigned pairs without saturation" {
    var m = fixture()
    var a = arm64_new()
    load_q(mut a, 8, 0x8080808080808080, 0x0101010101010101)
    load_q(mut a, 9, -1, 0x0404040404040404)
    load_q(mut a, 10, 0x8080808080808080, 0x0303030303030303)
    load_q(mut a, 11, 0x8080808080808080, 0x0505050505050505)
    emit_op(mut a, mut m, MOP_VMADDWD, VSUB_I32X8, 0, MT_V128, MT_V256, 14, 8, 10, -1)
    check_q(mut a, 14, 0x800000008000, 0x800000008000, 1)
    check_q(mut a, 15, 0x600000006, 0x600000006, 2)
    emit_op(mut a, mut m, MOP_VMADDWD, VSUB_I32X8, 0, MT_V256, MT_V256, 14, 8, 10, -1)
    check_q(mut a, 14, 0x810000008100, 0x810000008100, 3)
    check_q(mut a, 15, 0x2e0000002e, 0x2e0000002e, 4)
    emit_op(mut a, mut m, MOP_VMADDUBSW, VSUB_I32X8, 0, MT_V256, MT_V256, 14, 8, 10, -1)
    check_q(mut a, 14, 0xfffe8100fffe8100, 0xfffe8100fffe8100, 5)
    check_q(mut a, 15, 0x2e0000002e, 0x2e0000002e, 6)
    emit_op(mut a, mut m, MOP_VREDUCE, VSUB_I32X8, 0, MT_V256, MT_I64, 7, 14, -1, -1)
    check_x(mut a, 7, (-98048 + 46) * 4, 7)
    run_fixture(m, mut a, 0)
}

test "ARM64 shuffles, half precision, and invalid float conversions preserve native bit patterns" {
    var m = fixture()
    var a = arm64_new()
    load_q(mut a, 16, 0x0706050403020100, 0x0f0e0d0c0b0a0908)
    load_q(mut a, 18, 0x01020304efcdab89, 0xabc123de098f1ec5)
    emit_op(mut a, mut m, MOP_VSHUF, VSUB_U8X16, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x0102030400000000, 0x0000030009000e00, 1)
    emit_op(mut a, mut m, MOP_VSHUF, VSUB_F32X4, 0x1b, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x0b0a09080f0e0d0c, 0xefcdab8901020304, 2)
    load_q(mut a, 16, 0x4400420040003c00, 0x8000c200c000bc00)
    emit_op(mut a, mut m, MOP_VWIDEN, VSUB_F32X8, 0, MT_V128, MT_V256, 22, 16, -1, -1)
    check_q(mut a, 22, 0x400000003f800000, 0x4080000040400000, 3)
    check_q(mut a, 23, 0xc0000000bf800000, 0x80000000c0400000, 4)
    emit_op(mut a, mut m, MOP_VPACK, VSUB_F32X8, 0, MT_V256, MT_V128, 24, 22, -1, -1)
    check_q(mut a, 24, 0x4400420040003c00, 0x8000c200c000bc00, 5)
    load_q(mut a, 16, 0x7fc000004f000000, 0xbfc00000ff800000)
    emit_op(mut a, mut m, MOP_VWIDEN, VSUB_I32X4, 4, MT_V128, MT_V128, 22, 16, -1, -1)
    check_q(mut a, 22, 0x8000000080000000, 0xffffffff80000000, 6)
    run_fixture(m, mut a, 0)
}

test "ARM64 integer vector division traps on a zero in the high half" {
    var m = fixture()
    var a = arm64_new()
    load_q(mut a, 16, -5, 7)
    load_q(mut a, 17, 0x8000000000000000, 22)
    load_q(mut a, 18, 2, -3)
    load_q(mut a, 19, -1, 7)
    emit_op(mut a, mut m, MOP_VDIV, VSUB_I64X4, 0, MT_V256, MT_V256, 22, 16, 18, -1)
    check_q(mut a, 22, -2, -2, 1)
    check_q(mut a, 23, 0x8000000000000000, 3, 2)
    load_q(mut a, 19, -1, 0)
    emit_op(mut a, mut m, MOP_VDIV, VSUB_I64X4, 0, MT_V256, MT_V256, 22, 16, 18, -1)
    run_fixture(m, mut a, 101)
}

test "ARM64 floating-point selection, reductions and fused rounding preserve native results" {
    var m = fixture()
    var a = arm64_new()
    // Equal zeros with opposite signs and unordered operands. MIN/MAX
    // choose the second operand in both cases, including its NaN payload.
    load_q(mut a, 16, 0x8000000000000000, 0x3f8000007fc00001)
    load_q(mut a, 18, 0x0000000080000000, 0x7fc0000240000000)
    emit_op(mut a, mut m, MOP_VMIN, VSUB_F32X4, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x0000000080000000, 0x7fc0000240000000, 1)
    emit_op(mut a, mut m, MOP_VCMP, VSUB_F32X4, CC_NE, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0, -1, 2)
    emit_op(mut a, mut m, MOP_VREDUCE, VSUB_F32X4, 1, MT_V128, MT_F32, 22, 16, -1, -1)
    check_q(mut a, 22, 0x3f800000, 0, 3)
    load_q(mut a, 16, 0x8000000000000000, 0)
    load_q(mut a, 17, 0, 0x8000000000000000)
    emit_op(mut a, mut m, MOP_VREDUCE, VSUB_F64X4, 2, MT_V256, MT_F64, 22, 16, -1, -1)
    check_q(mut a, 22, 0x8000000000000000, 0, 4)
    // (1 + 2^-23) * (1 - 2^-23) - 1 yields -2^-46 with one rounding.
    load_q(mut a, 16, 0x3f800001, 0)
    load_q(mut a, 18, 0x3f7ffffe, 0)
    load_q(mut a, 20, 0xbf800000, 0)
    emit_op(mut a, mut m, MOP_VFMA, VSUB_F32X4, 0, MT_V128, MT_V128, 22, 16, 18, 20)
    check_q(mut a, 22, 0xa8800000, 0, 5)
    run_fixture(m, mut a, 0)
}

test "ARM64 crypto operations match AES-NI, PCLMULQDQ and SHA-NI operand order" {
    var m = fixture()
    var a = arm64_new()
    load_q(mut a, 16, 0x0706050403020100, 0x0f0e0d0c0b0a0908)
    load_q(mut a, 18, 0x01020304efcdab89, 0xabc123de098f1ec5)
    load_q(mut a, 20, 0x9ab45c7dfe282f0c, 0xaaaaaaaa12345678)
    emit_op(mut a, mut m, MOP_AESENC, 0, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x50316e28aa91c1e3, 0xf7e0bff968d2c775, 1)
    emit_op(mut a, mut m, MOP_AESENCLAST, 0, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x7aa902f699aac0ea, 0x80ae5f20ccf8c9f5, 2)
    emit_op(mut a, mut m, MOP_AESKEYGEN, 0, 0x94, MT_V128, MT_V128, 22, 16, -1, -1)
    check_q(mut a, 22, 0xf2c56fffc56f6bf2, 0xfe76ab4376abd7fe, 3)
    emit_op(mut a, mut m, MOP_PCLMUL, 0, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x0b3f8eac01b98900, 0x000708001a911fbc, 4)
    emit_op(mut a, mut m, MOP_PCLMUL, 0, 1, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x2b17b68c06c09d48, 0x000f10003dc82bd4, 5)
    emit_op(mut a, mut m, MOP_PCLMUL, 0, 16, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x6c42f620fd94c500, 0x0350bd6bb9ada560, 6)
    emit_op(mut a, mut m, MOP_PCLMUL, 0, 17, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x3f4ff23a17321b28, 0x060bef27055d2d1e, 7)
    emit_op(mut a, mut m, MOP_SHA256RNDS2, 0, 0, MT_V128, MT_V128, 22, 16, 18, 20)
    check_q(mut a, 22, 0x2eefc22c04bdea60, 0x7d5a04d5b5cd5d75, 8)
    emit_op(mut a, mut m, MOP_SHA256MSG1, 0, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0x9a3b5cf58cb1ce6b, 0x73d262e1a5c6e780, 9)
    emit_op(mut a, mut m, MOP_SHA256MSG2, 0, 0, MT_V128, MT_V128, 22, 16, 18, -1)
    check_q(mut a, 22, 0xbcc475d46fba4731, 0xc38e05f3766f7dc3, 10)
    run_fixture(m, mut a, 0)
}
