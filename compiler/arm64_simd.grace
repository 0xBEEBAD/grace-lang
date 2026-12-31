// ARM64 SIMD selection. A V256 occupies consecutive Q registers in memory
// order. The selector keeps v0..v7 and x0..x3 free for temporaries and keeps
// the output distinct from every input, including both halves of a pair.
use compiler.mir.*
use compiler.arm64_enc.*

// For integer instructions size is log2(bytes) at bit 22. Floating-point
// instructions use just the low bit of the same field (single or double).
fn neon_size(sub: i64) -> i64 {
    if sub <= VSUB_U8X32 { return 0 }
    if sub <= VSUB_I32X8 || sub == VSUB_F32X4 || sub == VSUB_F32X8 { return 2 }
    3
}

fn neon_cmp(mut a: Arm64Asm, d: i64, n: i64, m: i64, size: i64, fp: bool, pred: i64) {
    let swap = pred == CC_SLT || pred == CC_SLE || pred == CC_ULT || pred == CC_ULE
    let eq = pred == CC_EQ || pred == CC_NE
    let ge = pred == CC_SLE || pred == CC_SGE || pred == CC_ULE || pred == CC_UGE
    var base = 0
    if fp {
        base = if eq { 0x4e20e400 } else if ge { 0x6e20e400 } else { 0x6ea0e400 }
        base |= (size & 1) << 22
    } else {
        base = if eq { 0x6e208c00 } else if ge { 0x4e203c00 } else { 0x4e203400 }
        if pred >= CC_ULT { base |= 1 << 29 }
        base |= size << 22
    }
    if swap { a64_rrr(mut a, base, d, m, n) }
    else { a64_rrr(mut a, base, d, n, m) }
    if pred == CC_NE { a64_rr(mut a, 0x6e205800, d, d) } // MVN, including unordered FP
}

fn neon_minmax(mut a: Arm64Asm, d: i64, n: i64, m: i64, size: i64, fp: bool, minimum: bool) {
    if fp || size == 3 {
        // A strict compare selects the second operand on ties and unordered
        // inputs, matching the native MINPS/MAXPS signed-zero and NaN rules.
        let pred = if minimum { CC_SLT } else { CC_SGT }
        neon_cmp(mut a, d, n, m, size, fp, pred)
        a64_rrr(mut a, 0x6e601c00, d, n, m) // BSL
    } else {
        let base = if size == 0 { 0x6e206400 } else { 0x4ea06400 } // UMAX / SMAX
        a64_rrr(mut a, base | (if minimum { 0x800 } else { 0 }), d, n, m)
    }
}

// The lowest set bit of imm5 identifies the lane width.
fn neon_lane(size: i64, lane: i64) -> i64 {
    ((lane * 2 + 1) << size) << 16
}

fn neon_get_int(mut a: Arm64Asm, d: i64, n: i64, size: i64, lane: i64) {
    // UMOV wD, vN.b[i] / SMOV xD, vN.s[i] / UMOV xD, vN.d[i]
    let base = if size == 0 { 0x0e003c00 } else if size == 2 { 0x4e002c00 } else { 0x4e003c00 }
    a64_rr(mut a, base | neon_lane(size, lane), d, n)
}

fn neon_mul64(mut a: Arm64Asm, d: i64, n: i64, m: i64) {
    // (lo * lo) + ((hi * lo + lo * hi) << 32) mod 2^64.
    a64_rr(mut a, 0x4ea00800, 0, m)       // REV64 .4s
    a64_rrr(mut a, 0x4ea09c00, 0, n, 0)   // MUL .4s cross products
    a64_rr(mut a, 0x0ea12800, 1, n)       // XTN .2s
    a64_rr(mut a, 0x0ea12800, 2, m)
    a64_rrr(mut a, 0x4ea0bc00, 0, 0, 0)   // ADDP .4s
    a64_rr(mut a, 0x2ea13800, d, 0)       // SHLL .2d, #32
    a64_rrr(mut a, 0x2ea08000, d, 1, 2)   // UMLAL .2d
}

fn neon_int_div(mut a: Arm64Asm, d: i64, n: i64, m: i64, size: i64, halves: i64) {
    // NEON has no integer divide. SDIV wraps MIN / -1 and returns zero for
    // a zero denominator, so explicitly branch to the Grace trap in that case.
    let zero = a64_label(mut a)
    let done = a64_label(mut a)
    var part = 0
    while part < halves {
        var i = 0
        while i < (16 >> size) {
            neon_get_int(mut a, 0, n + part, size, i)
            neon_get_int(mut a, 1, m + part, size, i)
            a64_branch(mut a, 0xb4000001, zero) // CBZ x1
            a64_rrr(mut a, if size == 0 { 0x9ac00800 } else { 0x9ac00c00 }, 0, 0, 1)
            a64_rr(mut a, 0x4e001c00 | neon_lane(size, i), d + part, 0) // INS
            i += 1
        }
        part += 1
    }
    a64_branch(mut a, 0x14000000, done)
    a64_bind(mut a, zero)
    a64_exit(mut a, 101)
    a64_bind(mut a, done)
}

fn neon_shift(mut a: Arm64Asm, d: i64, n: i64, m: i64, size: i64, right: bool, signed: bool) {
    // SSHL and USHL read only the low signed byte of each count. Apply
    // Grace's modulo-width mask before negating counts for right shifts.
    let mask = if size == 0 { 0x4f00e4e0 } else if size == 2 { 0x4f00e7e0 } else { 0x4f01e7e0 }
    a64_emit(mut a, mask) // MOVI v0.16b, #7 / #31 / #63
    a64_rrr(mut a, 0x4e201c00, 0, m, 0)
    if right { a64_rr(mut a, 0x6e20b800 | (size << 22), 0, 0) }
    let base = if signed { 0x4e204400 } else { 0x6e204400 }
    a64_rrr(mut a, base | (size << 22), d, n, 0)
}

fn neon_shuffle(mut a: Arm64Asm, d: i64, n: i64, m: i64, f32: bool, imm: i64) {
    if f32 {
        // SHUFPS has two lanes from each source per 128-bit half.
        var i = 0
        while i < 4 {
            let src = if i < 2 { n } else { m }
            let index = (imm >> (2 * i)) & 3
            a64_rr(mut a, 0x6e000400 | neon_lane(2, i) | (index << 13), d, src)
            i += 1
        }
    } else {
        // PSHUFB ignores bits 4..6 and uses bit 7 to force a zero result.
        a64_emit(mut a, 0x4f04e5e0) // MOVI v0.16b, #0x8f
        a64_rrr(mut a, 0x4e201c00, 0, m, 0)
        a64_rrr(mut a, 0x4e000000, d, n, 0) // TBL
    }
}

fn neon_lane_op(mut a: Arm64Asm, op: i64, size: i64, fp: bool, imm: i64,
                d: i64, n: i64, m: i64, acc: i64) -> bool {
    let sz = size << 22
    let fsz = (size & 1) << 22
    if op == MOP_VADD || op == MOP_VSUB {
        let sub = op == MOP_VSUB
        if fp {
            let base = if sub { 0x4ea0d400 } else { 0x4e20d400 }
            a64_rrr(mut a, base | fsz, d, n, m)
        } else if imm == 1 {
            let base = if size == 0 { 0x6e200c00 } else { 0x4e200c00 } // UQADD / SQADD
            a64_rrr(mut a, base | sz | (if sub { 0x2000 } else { 0 }), d, n, m)
        } else {
            let base = if sub { 0x6e208400 } else { 0x4e208400 }
            a64_rrr(mut a, base | sz, d, n, m)
        }
    } else if op == MOP_VMUL && fp { a64_rrr(mut a, 0x6e20dc00 | fsz, d, n, m) }
    else if op == MOP_VDIV && fp { a64_rrr(mut a, 0x6e20fc00 | fsz, d, n, m) }
    else if op == MOP_VMUL && size < 3 { a64_rrr(mut a, 0x4e209c00 | sz, d, n, m) }
    else if op == MOP_VMUL { neon_mul64(mut a, d, n, m) }
    else if op == MOP_VFMA && fp {
        if d != acc {
            if d == n || d == m {
                a64_vmov(mut a, 3, acc)
                a64_rrr(mut a, 0x4e20cc00 | fsz, 3, n, m) // FMLA
                a64_vmov(mut a, d, 3)
            } else {
                a64_vmov(mut a, d, acc)
                a64_rrr(mut a, 0x4e20cc00 | fsz, d, n, m) // FMLA
            }
        } else {
            a64_rrr(mut a, 0x4e20cc00 | fsz, d, n, m) // FMLA
        }
    } else if op == MOP_VMIN || op == MOP_VMAX {
        neon_minmax(mut a, d, n, m, size, fp, op == MOP_VMIN)
    } else if op == MOP_VSQRT && fp { a64_rr(mut a, 0x6ea1f800 | fsz, d, n) }
    else if op == MOP_VABS && fp { a64_rr(mut a, 0x4ea0f800 | fsz, d, n) }
    else if op == MOP_VABS { a64_rr(mut a, 0x4e20b800 | sz, d, n) }
    else if op == MOP_VAND { a64_rrr(mut a, 0x4e201c00, d, n, m) }
    else if op == MOP_VOR { a64_rrr(mut a, 0x4ea01c00, d, n, m) }
    else if op == MOP_VXOR { a64_rrr(mut a, 0x6e201c00, d, n, m) }
    else if op == MOP_VCMP { neon_cmp(mut a, d, n, m, size, fp, imm) }
    else if op == MOP_VSHR || op == MOP_VSHL {
        neon_shift(mut a, d, n, m, size, op == MOP_VSHR, imm == 1)
    } else if op == MOP_VSHUF {
        neon_shuffle(mut a, d, n, m, fp && size == 2, imm)
    } else if op == MOP_VBLEND {
        if d == m || d == acc {
            a64_vmov(mut a, 3, n)
            a64_rrr(mut a, 0x6e601c00, 3, m, acc) // BSL mask, true, false
            a64_vmov(mut a, d, 3)
        } else {
            a64_vmov(mut a, d, n)
            a64_rrr(mut a, 0x6e601c00, d, m, acc) // BSL mask, true, false
        }
    } else {
        a.error = "unsupported ARM64 SIMD operation"
        return false
    }
    true
}

// Compress sign bits, keeping lane zero in bit zero. Each USRA combines
// adjacent groups of bits in the low byte of a progressively wider lane.
fn neon_movemask(mut a: Arm64Asm, d: i64, n: i64, size: i64, halves: i64) {
    var part = 0
    while part < halves {
        if size == 0 {
            a64_rr(mut a, 0x6f090400, part, n + part) // USHR .16b, #7
            a64_rr(mut a, 0x6f191400, part, part)     // USRA .8h, #7
            a64_rr(mut a, 0x6f321400, part, part)     // USRA .4s, #14
            a64_rr(mut a, 0x6f641400, part, part)     // USRA .2d, #28
        } else if size == 2 {
            a64_rr(mut a, 0x6f210400, part, n + part) // USHR .4s, #31
            a64_rr(mut a, 0x6f611400, part, part)     // USRA .2d, #31
        } else {
            a64_rr(mut a, 0x6f410400, part, n + part) // USHR .2d, #63
        }
        part += 1
    }
    if size == 0 {
        // Three UZP1s gather bytes 0 and 8 of each input into one word.
        a64_rrr(mut a, 0x4e001800, 0, 0, halves - 1)
        a64_rrr(mut a, 0x4e001800, 0, 0, 0)
        a64_rrr(mut a, 0x4e001800, 0, 0, 0)
        a64_rr(mut a, if halves == 2 { 0x0e043c00 } else { 0x0e023c00 }, d, 0)
    } else if size == 3 && halves == 1 {
        // Single SIMD->GPR transfer for f64x2/i64x2: XTN packs lane0@bit0, lane1@bit32.
        a64_rr(mut a, 0x0ea12800, 0, 0)        // XTN v0.2s, v0.2d
        a64_rr(mut a, 0x9e660000, d, 0)        // FMOV xD, d0
        a64_rrr(mut a, 0xaa407c00, d, d, d)    // ORR xD, xD, xD, LSR #31
        a64_rr(mut a, 0x92400400, d, d)        // AND xD, xD, #3
    } else {
        let bits = if size == 2 { 2 } else { 1 }
        part = 0
        while part < halves {
            let dst = if part == 0 { d } else { 0 }
            neon_get_int(mut a, dst, part, 0, 0)
            neon_get_int(mut a, 1, part, 0, 8)
            a64_rrr(mut a, 0xaa000000 | (bits << 10), dst, dst, 1) // ORR LSL
            part += 1
        }
        if halves == 2 { a64_rrr(mut a, 0xaa000000 | (bits << 11), d, d, 0) }
    }
}

// Eight i32 partial sums. Lane j sums the products of bytes 2j, 2j+1,
// and, for a 32-byte input, the corresponding pair at offset 16. Widen
// before adding because even two signed (-128)*(-128) products overflow i16.
fn neon_dot(mut a: Arm64Asm, d: i64, n: i64, m: i64, mixed: bool, wide: bool) {
    var part = 0
    while part < (if wide { 2 } else { 1 }) {
        var half = 0
        while half < 2 {
            let high = half << 30
            if mixed {
                a64_rr(mut a, 0x2f08a400 | high, 0, n + part) // UXTL / UXTL2
                a64_rr(mut a, 0x0f08a400 | high, 1, m + part) // SXTL / SXTL2
                a64_rrr(mut a, 0x4e609c00, 0, 0, 1)          // MUL .8h
            } else {
                a64_rrr(mut a, 0x0e20c000 | high, 0, n + part, m + part) // SMULL / SMULL2
            }
            let op = if part == 0 { 0x4e602800 } else { 0x4e606800 } // SADDLP / SADALP
            a64_rr(mut a, op, d + half, 0)
            half += 1
        }
        part += 1
    }
}

fn neon_pack(mut a: Arm64Asm, d: i64, n: i64, m: i64, sub: i64, wide_src: bool) {
    if m < 0 {
        a64_rr(mut a, 0x0e216800, d, n) // FCVTN
        if wide_src { a64_rr(mut a, 0x4e216800, d, n + 1) } // FCVTN2
    } else if sub == VSUB_U8X16 {
        a64_vmov(mut a, d, n)
        a64_vmov(mut a, d + 1, m)
    } else {
        // pack_i32x8 truncates in two steps, preserving input order.
        let xtn = if sub == VSUB_I32X8 { 0x0e612800 } else { 0x0e212800 }
        a64_rr(mut a, xtn, d, n)
        a64_rr(mut a, xtn | 0x40000000, d, n + 1)
        a64_rr(mut a, xtn, d + 1, m)
        a64_rr(mut a, xtn | 0x40000000, d + 1, m + 1)
    }
}

fn neon_widen(mut a: Arm64Asm, d: i64, n: i64, src_ty: i64, fp: bool, halves: i64, mode: i64) {
    var src = n
    if mir_ty_is_int(src_ty) {
        a64_rr(mut a, 0x9e670000, 0, n) // FMOV d0, xN (4 or 8 bytes)
        src = 0
    }
    let unsigned = if (mode & 1) == 0 { 1 << 29 } else { 0 }
    if mode == 4 && !fp {
        // FCVTZS saturates positive overflow and maps NaN to zero. Select
        // the native CVTTPS2DQ indefinite value for both cases instead.
        a64_emit(mut a, 0x4f0265e1) // MOVI v1.4s, #0x4f, LSL #24 (2^31)
        a64_emit(mut a, 0x4f046402) // MOVI v2.4s, #0x80, LSL #24 (INT_MIN)
    } else if mode != 4 && !fp && (mode & 2) == 0 {
        a64_rr(mut a, 0x0f08a400 | unsigned, 0, src) // SXTL / UXTL bytes
        src = 0
    }
    var part = 0
    while part < halves {
        if mode == 4 {
            if fp { a64_rr(mut a, 0x4e21d800, d + part, src + part) } // SCVTF
            else {
                a64_rr(mut a, 0x4ea1b800, 3, src + part)             // FCVTZS
                a64_rrr(mut a, 0x6ea0e400, d + part, 1, src + part) // FCMGT
                a64_rrr(mut a, 0x6e601c00, d + part, 3, 2)          // BSL
            }
        } else {
            let op = if fp { 0x0e217800 } else { 0x0f10a400 | unsigned } // FCVTL / SXTL / UXTL
            a64_rr(mut a, op | (part << 30), d + part, src)
        }
        part += 1
    }
}

fn neon_float_reduce(mut a: Arm64Asm, d: i64, n: i64, size: i64, halves: i64, mode: i64) {
    if mode == 0 {
        // Add the two halves first, then adjacent pairs, matching the
        // native reduction order and rounding at the input precision.
        var src = n
        if halves == 2 {
            a64_rrr(mut a, 0x4e20d400 | ((size & 1) << 22), 0, n, n + 1)
            src = 0
        }
        if size == 2 {
            a64_rrr(mut a, 0x6e20d400, 0, src, src) // FADDP .4s
            src = 0
        }
        a64_rr(mut a, 0x7e30d800 | ((size & 1) << 22), d, src) // FADDP scalar
    } else {
        // Keep the left-to-right fold for unordered values and signed zeros.
        // Both MI and GT are false for unordered FCMP, selecting the RHS.
        let fsz = (size & 1) << 22
        let select = if mode == 1 { 0x1e204c00 } else { 0x1e20cc00 }
        let lanes = 16 >> size
        var acc = n
        var i = 1
        while i < lanes * halves {
            var rhs = n + i / lanes
            if i % lanes != 0 {
                a64_rr(mut a, 0x5e000400 | neon_lane(size, i % lanes), 0, rhs)
                rhs = 0
            }
            a64_rrr(mut a, 0x1e202000 | fsz, 0, acc, rhs) // FCMP
            a64_rrr(mut a, select | fsz, d, acc, rhs)     // FCSEL
            acc = d
            i += 1
        }
    }
}

fn neon_int_reduce(mut a: Arm64Asm, d: i64, n: i64, size: i64, halves: i64, mode: i64) {
    if mode == 0 {
        // Widen before the first addition of bytes or i32s.
        let op = if size == 0 { 0x6e303800 } else if size == 2 { 0x4eb03800 } else { 0x5ef1b800 }
        a64_rr(mut a, op, 0, n) // UADDLV H / SADDLV D / ADDP D
        if halves == 2 {
            a64_rr(mut a, op, 1, n + 1)
            a64_rrr(mut a, 0x4ee08400, 0, 0, 1) // ADD .2d
        }
        a64_rr(mut a, 0x9e660000, d, 0) // FMOV xD, d0
        return
    }
    var src = n
    if halves == 2 {
        neon_minmax(mut a, 0, n, n + 1, size, false, mode == 1)
        src = 0
    }
    if size == 3 {
        neon_get_int(mut a, d, src, 3, 0)
        neon_get_int(mut a, 0, src, 3, 1)
        a64_rrr(mut a, 0xeb000000, 31, d, 0) // CMP
        a64_rrr(mut a, if mode == 1 { 0x9a80b000 } else { 0x9a80c000 }, d, d, 0) // CSEL
    } else {
        let op = if size == 0 { 0x6e30a800 } else { 0x4eb0a800 } // UMAXV / SMAXV
        a64_rr(mut a, op | (if mode == 1 { 1 << 16 } else { 0 }), 0, src)
        neon_get_int(mut a, d, 0, size, 0)
    }
}

// The MIR crypto intrinsics have x86 operand order. These explicitly
// requested intrinsics require ARMv8 AES/PMULL or SHA2 respectively.
fn neon_crypto(mut a: Arm64Asm, op: i64, d: i64, n: i64, m: i64, wk: i64, imm: i64) {
    if op == MOP_AESENC || op == MOP_AESENCLAST || op == MOP_AESKEYGEN {
        // AESE adds its key before SubBytes. Supply zero, then add the
        // actual key after the optional MixColumns.
        a64_emit(mut a, 0x4f00e400) // MOVI v0.16b, #0
        a64_vmov(mut a, d, n)
        a64_rr(mut a, 0x4e284800, d, 0) // AESE
        if op == MOP_AESKEYGEN {
            // Undo ShiftRows while selecting SubWord and RotWord(SubWord)
            // of input words 1 and 3, then XOR RCON into bytes 4 and 12.
            a64_mov_imm(mut a, 0, 0x040b0e010b0e0104)
            a64_mov_imm(mut a, 1, 0x0c0306090306090c)
            a64_rr(mut a, 0x9e670000, 0, 0)
            a64_rr(mut a, 0x4e181c00, 0, 1)
            a64_rrr(mut a, 0x4e000000, d, d, 0) // TBL
            a64_mov_imm(mut a, 0, (imm & 255) << 32)
            a64_rr(mut a, 0x4e080c00, 0, 0)
            a64_rrr(mut a, 0x6e201c00, d, d, 0)
        } else {
            if op == MOP_AESENC { a64_rr(mut a, 0x4e286800, d, d) } // AESMC
            a64_rrr(mut a, 0x6e201c00, d, d, m)
        }
    } else if op == MOP_PCLMUL {
        // PMULL and PMULL2 select the same half of both sources.
        let hi_n = (imm & 1) != 0
        let hi_m = (imm & 16) != 0
        if hi_n == hi_m {
            a64_rrr(mut a, if hi_n { 0x4ee0e000 } else { 0x0ee0e000 }, d, n, m)
        } else {
            a64_rr(mut a, 0x5e180400, 0, if hi_n { n } else { m }) // MOV d0, vX.d[1]
            a64_rrr(mut a, 0x0ee0e000, d, 0, if hi_n { m } else { n })
        }
    } else if op == MOP_SHA256MSG1 {
        if d == m {
            a64_vmov(mut a, 3, n)
            a64_rr(mut a, 0x5e282800, 3, m) // SHA256SU0
            a64_vmov(mut a, d, 3)
        } else {
            if d != n { a64_vmov(mut a, d, n) }
            a64_rr(mut a, 0x5e282800, d, m) // SHA256SU0
        }
    } else if op == MOP_SHA256MSG2 {
        // MSG2 already includes the W[t-7] addend. Zero those four
        // addends in SU1 while retaining W[t-2] and W[t-1].
        a64_emit(mut a, 0x4f00e400)
        a64_emit(mut a, 0x4f00e401)
        a64_rr(mut a, 0x6e184400, 1, m) // MOV v1.d[1], vM.d[1]
        a64_vmov(mut a, d, n)
        a64_rrr(mut a, 0x5e006000, d, 0, 1) // SHA256SU1
    } else if imm >= 1 && imm <= 3 {
        // Native ARMv8 SHA-256 Crypto Extensions (imm: 1=SHA256H, 2=SHA256H2, 3=SHA256SU1)
        let enc = if imm == 1 { 0x5e004000 } else if imm == 2 { 0x5e005000 } else { 0x5e006000 }
        if d == m || d == wk {
            a64_vmov(mut a, 3, n)
            a64_rrr(mut a, enc, 3, m, wk)
            a64_vmov(mut a, d, 3)
        } else {
            if d != n { a64_vmov(mut a, d, n) }
            a64_rrr(mut a, enc, d, m, wk)
        }
    } else {
        // Form ABCD, EFGH from the low-to-high x86 groups HGDC, FEBA.
        // After four rounds CDGH are precisely ABEF after two rounds,
        // independent of the two unused high message words.
        a64_rr(mut a, 0x4ea00800, 0, m) // REV64 .4s
        a64_rr(mut a, 0x4ea00800, 1, n)
        a64_rrr(mut a, 0x4ec07800, 2, 0, 1) // ZIP2 .2d
        a64_rrr(mut a, 0x4ec03800, 3, 0, 1) // ZIP1 .2d
        a64_vmov(mut a, 4, 2)
        if wk < 0 { a64_emit(mut a, 0x4f00e405) }
        let msg = if wk < 0 { 5 } else { wk }
        a64_rrr(mut a, 0x5e004000, 4, 3, msg) // SHA256H
        a64_rrr(mut a, 0x5e005000, 3, 2, msg) // SHA256H2
        a64_rrr(mut a, 0x4ec07800, 0, 3, 4)
        a64_rr(mut a, 0x4ea00800, d, 0)
    }
}

pub fn arm64_simd(mut a: Arm64Asm, m: MirMod, iid: i64, rd: i64, rn: i64, rm: i64, ra: i64) -> bool {
    let op = m.in_op[iid]
    let sub = m.in_sub[iid]
    let imm = m.in_imm[iid]
    let needs_rhs = (mir_op_vreg_mask(op) & 2) != 0 && op != MOP_VSHUF && op != MOP_VPACK
    if sub < VSUB_U8X16 || sub > VSUB_F64X4 || rd < 0 || rn < 0 ||
       (needs_rhs && rm < 0) || ((op == MOP_VFMA || op == MOP_VBLEND) && ra < 0) {
        a.error = "invalid ARM64 SIMD operands"
        return false
    }
    if (op == MOP_VCMP && (imm < CC_EQ || imm > CC_UGE)) ||
       (op == MOP_VREDUCE && (imm < 0 || imm > 2)) ||
       (op == MOP_VWIDEN && (imm < 0 || imm > 4)) {
        a.error = "invalid ARM64 SIMD mode"
        return false
    }
    let size = neon_size(sub)
    let fp = sub >= VSUB_F32X4
    let halves = 1 + (sub & 1)
    if op >= MOP_AESENC && op <= MOP_SHA256MSG2 {
        neon_crypto(mut a, op, rd, rn, rm, ra, imm)
    } else if op == MOP_VSPLAT {
        let base = if fp { 0x4e000400 } else { 0x4e000c00 } // DUP element / GPR
        a64_rr(mut a, base | neon_lane(size, 0), rd, rn)
        if halves == 2 { a64_vmov(mut a, rd + 1, rd) }
    } else if op == MOP_VEXTRACT || op == MOP_VINSERT {
        let lanes = 16 >> size
        if imm < 0 || imm >= lanes * halves {
            a.error = "ARM64 SIMD lane out of bounds"
            return false
        }
        let part = imm / lanes
        let lane = imm % lanes
        if op == MOP_VINSERT {
            a64_vmov(mut a, rd, rn)
            if halves == 2 { a64_vmov(mut a, rd + 1, rn + 1) }
            let base = if fp { 0x6e000400 } else { 0x4e001c00 } // INS element / GPR
            a64_rr(mut a, base | neon_lane(size, lane), rd + part, rm)
        } else if fp {
            a64_rr(mut a, 0x5e000400 | neon_lane(size, lane), rd, rn + part)
            if size == 2 && m.in_ty[iid] == MT_F64 { a64_rr(mut a, 0x1e22c000, rd, rd) }
        } else {
            neon_get_int(mut a, rd, rn + part, size, lane)
        }
    } else if op == MOP_VREDUCE {
        if fp {
            neon_float_reduce(mut a, rd, rn, size, halves, imm)
            if size == 2 && m.in_ty[iid] == MT_F64 { a64_rr(mut a, 0x1e22c000, rd, rd) }
        } else {
            neon_int_reduce(mut a, rd, rn, size, halves, imm)
        }
    } else if op == MOP_VMOVEMASK {
        neon_movemask(mut a, rd, rn, size, halves)
    } else if op == MOP_VMADDWD || op == MOP_VMADDUBSW {
        neon_dot(mut a, rd, rn, rm, op == MOP_VMADDUBSW, m.vreg_ty[m.in_a[iid]] == MT_V256)
    } else if op == MOP_VPACK {
        neon_pack(mut a, rd, rn, rm, sub, m.vreg_ty[m.in_a[iid]] == MT_V256)
    } else if op == MOP_VWIDEN {
        neon_widen(mut a, rd, rn, m.vreg_ty[m.in_a[iid]], fp, halves, imm)
    } else if op == MOP_VDIV && !fp {
        neon_int_div(mut a, rd, rn, rm, size, halves)
    } else {
        let rhs = if op == MOP_VSHUF && rm < 0 { rn } else { rm }
        var i = 0
        while i < halves {
            if !neon_lane_op(mut a, op, size, fp, imm, rd + i, rn + i, rhs + i, ra + i) { return false }
            i += 1
        }
    }
    true
}
