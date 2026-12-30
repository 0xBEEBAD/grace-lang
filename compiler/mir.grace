// compiler/mir.grace — Flat-SoA SSA Machine-Independent IR (MIR) for Grace's
// Pure-Grace Native Optimizing Compiler Backend.
//
// Design:
//   - Flat Struct-of-Arrays (`MirMod`) with module-wide unique vreg IDs (`0..V-1`),
//     intrusive doubly-linked instruction lists per basic block (O(1) splice/unlink),
//     intrusive doubly-linked basic block lists per function, and flat auxiliary
//     pools for variable-arity `MOP_CALL*` / `MOP_TAILCALL*` / `MOP_SYSCALL` args
//     and `MOP_PHI` incoming `(bb, val)` pairs.
//   - Iterative RPO CFG construction, Cooper-Harvey-Kennedy dominator tree,
//     dominance frontiers, and natural loop detection (`MirCfg`).
//   - Pruned SSA construction (`mir_mem2reg`) promoting non-escaping scalar,
//     float, pointer, and SIMD `MOP_ALLOCA` slots via Iterated Dominance Frontiers
//     and iterative Cytron et al. dominator-tree renaming.
//   - Full structural & SSA dominance verifier (`mir_verify`) and deterministic
//     textual IR dumper (`mir_dump`).

use std.str
use std.math
use std.collections.{StrMap, HashMap, HashSet}

// ===========================================================================
// 1. MIR Types, SIMD Sub-Kinds, Predicates, Memory Widths & Function Flags
// ===========================================================================

// Scalar, Pointer, Float & SIMD Vector Types
pub const MT_VOID: i64 = 0
pub const MT_I64: i64  = 1
pub const MT_I32: i64  = 2
pub const MT_I16: i64  = 3
pub const MT_I8: i64   = 4
pub const MT_BOOL: i64 = 5
pub const MT_F64: i64  = 6
pub const MT_F32: i64  = 7
pub const MT_PTR: i64  = 8
pub const MT_V128: i64 = 9
pub const MT_V256: i64 = 10

// SIMD Element/Lane Sub-Kinds
pub const VSUB_U8X16: i64 = 0
pub const VSUB_U8X32: i64 = 1
pub const VSUB_I32X4: i64 = 2
pub const VSUB_I32X8: i64 = 3
pub const VSUB_I64X2: i64 = 4
pub const VSUB_I64X4: i64 = 5
pub const VSUB_F32X4: i64 = 6
pub const VSUB_F32X8: i64 = 7
pub const VSUB_F64X2: i64 = 8
pub const VSUB_F64X4: i64 = 9

// Comparison Predicates (Integer & Float)
pub const CC_EQ: i64  = 0
pub const CC_NE: i64  = 1
pub const CC_SLT: i64 = 2
pub const CC_SLE: i64 = 3
pub const CC_SGT: i64 = 4
pub const CC_SGE: i64 = 5
pub const CC_ULT: i64 = 6
pub const CC_ULE: i64 = 7
pub const CC_UGT: i64 = 8
pub const CC_UGE: i64 = 9

// Memory Access Widths / Sign-Extension Modes
pub const MW_I64: i64  = 0
pub const MW_U8: i64   = 1
pub const MW_I8: i64   = 2
pub const MW_U16: i64  = 3
pub const MW_I16: i64  = 4
pub const MW_U32: i64  = 5
pub const MW_I32: i64  = 6
pub const MW_F32: i64  = 7
pub const MW_F64: i64  = 8
pub const MW_V128: i64 = 9
pub const MW_V256: i64 = 10

// Function Flags (bitmask)
pub const MF_INLINE: i64      = 1
pub const MF_NOINLINE: i64    = 2
pub const MF_HOT: i64         = 4
pub const MF_COLD: i64        = 8
pub const MF_EXPORT: i64      = 16
pub const MF_LEAF: i64        = 32
pub const MF_TAIL_CALLER: i64 = 64
pub const MF_HAS_HINTS: i64   = 128 // pending expectation or assumption before SSA optimization

// Prediction on a boolean COPY or BR uses sub. A fused BR_ICMP needs sub
// for its comparison, so it keeps the prediction in the unused c operand.
pub const MH_LIKELY: i64 = 1
pub const MH_UNLIKELY: i64 = 2
pub const MH_ASSUME: i64 = 3 // checked BR with a trap as its false successor

// ===========================================================================
// 2. MIR Opcodes (`MOP_*`)
// ===========================================================================

// Constants / SSA / Stack (0..9)
pub const MOP_NOP: i64          = 0
pub const MOP_CONST_I64: i64    = 1   // imm=int64 value
pub const MOP_CONST_F64: i64    = 2   // imm=IEEE-754 f64 bits
pub const MOP_CONST_STR: i64    = 3   // imm=ro_id
pub const MOP_CONST_GLOBAL: i64 = 4   // imm=glob_id
pub const MOP_CONST_FN: i64     = 5   // imm=fn_id
pub const MOP_COPY: i64         = 6   // a=src
pub const MOP_PHI: i64          = 7   // aux_a=pred_bb, aux_b=val_vreg
pub const MOP_ARG: i64          = 8   // imm=param_idx
pub const MOP_ALLOCA: i64       = 9   // imm=size, sub=align

// Integer ALU (10..36)
pub const MOP_ADD: i64          = 10
pub const MOP_SUB: i64          = 11
pub const MOP_MUL: i64          = 12
pub const MOP_SDIV: i64         = 13
pub const MOP_SREM: i64         = 14
pub const MOP_UDIV: i64         = 15
pub const MOP_UREM: i64         = 16
pub const MOP_MULHI_U: i64      = 17
pub const MOP_AND: i64          = 18
pub const MOP_OR: i64           = 19
pub const MOP_XOR: i64          = 20
pub const MOP_SHL: i64          = 21
pub const MOP_LSHR: i64         = 22
pub const MOP_ASHR: i64         = 23
pub const MOP_NEG: i64          = 24
pub const MOP_NOT: i64          = 25
pub const MOP_CLZ: i64          = 26
pub const MOP_CTZ: i64          = 27
pub const MOP_POPCNT: i64       = 28
pub const MOP_BSWAP: i64        = 29
pub const MOP_ROTL: i64         = 30
pub const MOP_ROTR: i64         = 31
pub const MOP_SADD_SAT: i64     = 32
pub const MOP_SSUB_SAT: i64     = 33
// These return an MT_BOOL overflow predicate. Lowering emits the trap branch.
pub const MOP_SADD_OVF: i64     = 34
pub const MOP_SSUB_OVF: i64     = 35
pub const MOP_SMUL_OVF: i64     = 36

// Integer Compare / Select (40..41)
pub const MOP_ICMP: i64         = 40  // a=lhs, b=rhs, sub=CC_*
pub const MOP_SELECT: i64       = 41  // a=cond, b=tval, c=fval

// Float ALU / Casts (50..74)
pub const MOP_FADD: i64         = 50
pub const MOP_FSUB: i64         = 51
pub const MOP_FMUL: i64         = 52
pub const MOP_FDIV: i64         = 53
pub const MOP_FNEG: i64         = 54
pub const MOP_FSQRT: i64        = 55
pub const MOP_FABS: i64         = 56
pub const MOP_FMIN: i64         = 57
pub const MOP_FMAX: i64         = 58
pub const MOP_FFMA: i64         = 59  // a*b + c
pub const MOP_FFLOOR: i64       = 60
pub const MOP_FCEIL: i64        = 61
pub const MOP_FROUND: i64       = 62
pub const MOP_FTRUNC: i64       = 63
pub const MOP_FCMP: i64         = 64  // a=lhs, b=rhs, sub=CC_*
pub const MOP_I64_TO_F64: i64   = 65
pub const MOP_F64_TO_I64: i64   = 66
pub const MOP_F64_TO_F32: i64   = 67
pub const MOP_F32_TO_F64: i64   = 68
pub const MOP_F64_TO_BITS: i64  = 69
pub const MOP_BITS_TO_F64: i64  = 70
pub const MOP_F32_TO_BITS: i64  = 71
pub const MOP_BITS_TO_F32: i64  = 72
pub const MOP_F16_TO_F32: i64   = 73
pub const MOP_F32_TO_F16: i64   = 74

// Memory Operations (80..88)
pub const MOP_LOAD: i64         = 80  // a=addr, sub=MW_*, imm=disp
pub const MOP_STORE: i64        = 81  // a=addr, b=val, sub=MW_*, imm=disp
pub const MOP_LOAD_IDX: i64     = 82  // a=base, b=idx, c=scale, sub=MW_*, imm=disp
pub const MOP_STORE_IDX: i64    = 83  // a=base, b=idx, c=val, sub=MW_*|(scale<<8), imm=disp
pub const MOP_LEA: i64          = 84  // a=base, b=idx, c=scale, imm=disp
pub const MOP_MEMCPY: i64       = 85  // a=dst, b=src, c=len
pub const MOP_MEMSET: i64       = 86  // a=dst, b=byte, c=len
pub const MOP_MEMMOVE: i64      = 87  // a=dst, b=src, c=len
pub const MOP_PREFETCH: i64     = 88  // a=addr, sub=rw

// Terminators (90..97)
pub const MOP_JMP: i64          = 90  // imm=target_bb
pub const MOP_BR: i64           = 91  // a=cond, b=true_bb, c=false_bb
pub const MOP_BR_ICMP: i64      = 92  // a=lhs, b=rhs, sub=CC_*, imm=(true_bb<<32)|false_bb
pub const MOP_RET: i64          = 93  // a=val or -1
pub const MOP_TAILCALL: i64     = 94  // imm=fn_id, args in aux_a
pub const MOP_TAILCALL_IND: i64 = 95  // a=fn_ptr, args in aux_a
pub const MOP_TRAP: i64         = 96  // imm=ro_id (or -1)
pub const MOP_UNREACHABLE: i64  = 97

// Calls (100..102)
pub const MOP_CALL: i64         = 100 // imm=fn_id, args in aux_a
pub const MOP_CALL_IND: i64     = 101 // a=fn_ptr, args in aux_a
pub const MOP_CALL_EXT: i64     = 102 // imm=ext_sym_id, args in aux_a

// Syscalls / Atomics / Hardware Intrinsics (110..134)
pub const MOP_SYSCALL: i64      = 110 // a=nr, args in aux_a (0..6), sub=1 for clone trampoline
pub const MOP_ATOMIC_LOAD: i64  = 111
pub const MOP_ATOMIC_STORE: i64 = 112
pub const MOP_ATOMIC_XADD: i64  = 113
pub const MOP_ATOMIC_XCHG: i64  = 114
pub const MOP_ATOMIC_CAS: i64   = 115 // a=ptr, b=expected, c=desired
pub const MOP_ATOMIC_AND: i64   = 116
pub const MOP_ATOMIC_OR: i64    = 117
pub const MOP_ATOMIC_XOR: i64   = 118
pub const MOP_FENCE: i64        = 119
pub const MOP_PAUSE: i64        = 120
pub const MOP_FIBER_SWAP: i64   = 121 // a=old_sp_ptr, b=new_sp
pub const MOP_CRC32_U64: i64    = 122
pub const MOP_CRC32_U8: i64     = 123
pub const MOP_AESENC: i64       = 124
pub const MOP_AESENCLAST: i64   = 125
pub const MOP_AESKEYGEN: i64    = 126
pub const MOP_PCLMUL: i64       = 127
pub const MOP_SHA256RNDS2: i64  = 128
pub const MOP_SHA256MSG1: i64   = 129
pub const MOP_SHA256MSG2: i64   = 130
pub const MOP_CPUID: i64        = 131 // a=leaf, b=optional subleaf, c=optional output pointer
pub const MOP_RDTSC: i64        = 132
pub const MOP_THREAD_PTR: i64   = 133 // address of the current Grace thread record
pub const MOP_SET_THREAD_PTR: i64 = 134 // a=record address, for native AArch64 startup
pub const MOP_BLACK_BOX: i64 = 135 // opaque identity, a=i64, must execute even if unused

// SIMD Vector Operations (140..167)
pub const MOP_VSPLAT: i64       = 140
pub const MOP_VLOAD: i64        = 141
pub const MOP_VSTORE: i64       = 142
pub const MOP_VADD: i64         = 143 // imm=1 for saturating arithmetic
pub const MOP_VSUB: i64         = 144 // imm=1 for saturating arithmetic
pub const MOP_VMUL: i64         = 145
pub const MOP_VDIV: i64         = 146
pub const MOP_VFMA: i64         = 147
pub const MOP_VMIN: i64         = 148
pub const MOP_VMAX: i64         = 149
pub const MOP_VSQRT: i64        = 150
pub const MOP_VABS: i64         = 151
pub const MOP_VAND: i64         = 152
pub const MOP_VOR: i64          = 153
pub const MOP_VXOR: i64         = 154
pub const MOP_VCMP: i64         = 155
pub const MOP_VBLEND: i64       = 156
pub const MOP_VMOVEMASK: i64    = 157
pub const MOP_VSHUF: i64        = 158
pub const MOP_VMADDUBSW: i64    = 159
pub const MOP_VMADDWD: i64      = 160
pub const MOP_VPACK: i64        = 161
pub const MOP_VWIDEN: i64       = 162 // imm encodes source width and signedness
pub const MOP_VEXTRACT: i64     = 163
pub const MOP_VINSERT: i64      = 164
pub const MOP_VREDUCE: i64      = 165
pub const MOP_VSHR: i64         = 166 // b=lane-wise counts, imm=1 for arithmetic shift
pub const MOP_VSHL: i64         = 167 // b=lane-wise counts

// ===========================================================================
// 3. Encoding / Query / Name Helpers
// ===========================================================================

pub fn mir_pack_bb_pair(true_bb: i64, false_bb: i64) -> i64 {
    (true_bb << 32) | (false_bb & 0xFFFFFFFF)
}

pub fn mir_unpack_true_bb(imm: i64) -> i64 {
    (imm >> 32) & 0xFFFFFFFF
}

pub fn mir_unpack_false_bb(imm: i64) -> i64 {
    imm & 0xFFFFFFFF
}

pub fn mir_pack_store_idx_sub(mw: i64, scale: i64) -> i64 {
    (mw & 0xFF) | (scale << 8)
}

pub fn mir_unpack_store_idx_mw(sub: i64) -> i64 {
    sub & 0xFF
}

pub fn mir_unpack_store_idx_scale(sub: i64) -> i64 {
    (sub >> 8) & 0xFF
}

pub fn mir_ty_size(ty: i64) -> i64 {
    if ty == MT_VOID { return 0 }
    if ty == MT_I8 || ty == MT_BOOL { return 1 }
    if ty == MT_I16 { return 2 }
    if ty == MT_I32 || ty == MT_F32 { return 4 }
    if ty == MT_I64 || ty == MT_F64 || ty == MT_PTR { return 8 }
    if ty == MT_V128 { return 16 }
    if ty == MT_V256 { return 32 }
    8
}

pub fn mir_ty_is_float(ty: i64) -> bool {
    ty == MT_F64 || ty == MT_F32
}

pub fn mir_ty_is_vec(ty: i64) -> bool {
    ty == MT_V128 || ty == MT_V256
}

pub fn mir_ty_is_int(ty: i64) -> bool {
    ty == MT_I64 || ty == MT_I32 || ty == MT_I16 || ty == MT_I8 || ty == MT_BOOL || ty == MT_PTR
}

pub fn mir_mw_bytes(mw: i64) -> i64 {
    if mw == MW_U8 || mw == MW_I8 { return 1 }
    if mw == MW_U16 || mw == MW_I16 { return 2 }
    if mw == MW_U32 || mw == MW_I32 || mw == MW_F32 { return 4 }
    if mw == MW_I64 || mw == MW_F64 { return 8 }
    if mw == MW_V128 { return 16 }
    if mw == MW_V256 { return 32 }
    8
}

pub fn mir_cc_invert(cc: i64) -> i64 {
    if cc == CC_EQ { return CC_NE }
    if cc == CC_NE { return CC_EQ }
    if cc == CC_SLT { return CC_SGE }
    if cc == CC_SLE { return CC_SGT }
    if cc == CC_SGT { return CC_SLE }
    if cc == CC_SGE { return CC_SLT }
    if cc == CC_ULT { return CC_UGE }
    if cc == CC_ULE { return CC_UGT }
    if cc == CC_UGT { return CC_ULE }
    if cc == CC_UGE { return CC_ULT }
    cc
}

pub fn mir_cc_swap(cc: i64) -> i64 {
    if cc == CC_EQ || cc == CC_NE { return cc }
    if cc == CC_SLT { return CC_SGT }
    if cc == CC_SLE { return CC_SGE }
    if cc == CC_SGT { return CC_SLT }
    if cc == CC_SGE { return CC_SLE }
    if cc == CC_ULT { return CC_UGT }
    if cc == CC_ULE { return CC_UGE }
    if cc == CC_UGT { return CC_ULT }
    if cc == CC_UGE { return CC_ULE }
    cc
}

pub fn mir_ty_name(ty: i64) -> str {
    if ty == MT_VOID { return "void" }
    if ty == MT_I64 { return "i64" }
    if ty == MT_I32 { return "i32" }
    if ty == MT_I16 { return "i16" }
    if ty == MT_I8 { return "i8" }
    if ty == MT_BOOL { return "bool" }
    if ty == MT_F64 { return "f64" }
    if ty == MT_F32 { return "f32" }
    if ty == MT_PTR { return "ptr" }
    if ty == MT_V128 { return "v128" }
    if ty == MT_V256 { return "v256" }
    "?"
}

pub fn mir_vsub_lane_count(sub: i64) -> i64 {
    if sub == VSUB_U8X16 { return 16 }
    if sub == VSUB_U8X32 { return 32 }
    if sub == VSUB_I32X4 || sub == VSUB_F32X4 { return 4 }
    if sub == VSUB_I32X8 || sub == VSUB_F32X8 { return 8 }
    if sub == VSUB_I64X2 || sub == VSUB_F64X2 { return 2 }
    if sub == VSUB_I64X4 || sub == VSUB_F64X4 { return 4 }
    0
}

pub fn mir_vsub_name(vsub: i64) -> str {
    if vsub == VSUB_U8X16 { return "u8x16" }
    if vsub == VSUB_U8X32 { return "u8x32" }
    if vsub == VSUB_I32X4 { return "i32x4" }
    if vsub == VSUB_I32X8 { return "i32x8" }
    if vsub == VSUB_I64X2 { return "i64x2" }
    if vsub == VSUB_I64X4 { return "i64x4" }
    if vsub == VSUB_F32X4 { return "f32x4" }
    if vsub == VSUB_F32X8 { return "f32x8" }
    if vsub == VSUB_F64X2 { return "f64x2" }
    if vsub == VSUB_F64X4 { return "f64x4" }
    "v?"
}

pub fn mir_cc_name(cc: i64) -> str {
    if cc == CC_EQ { return "eq" }
    if cc == CC_NE { return "ne" }
    if cc == CC_SLT { return "slt" }
    if cc == CC_SLE { return "sle" }
    if cc == CC_SGT { return "sgt" }
    if cc == CC_SGE { return "sge" }
    if cc == CC_ULT { return "ult" }
    if cc == CC_ULE { return "ule" }
    if cc == CC_UGT { return "ugt" }
    if cc == CC_UGE { return "uge" }
    "cc?"
}

pub fn mir_mw_name(mw: i64) -> str {
    if mw == MW_I64 { return "i64" }
    if mw == MW_U8 { return "u8" }
    if mw == MW_I8 { return "i8" }
    if mw == MW_U16 { return "u16" }
    if mw == MW_I16 { return "i16" }
    if mw == MW_U32 { return "u32" }
    if mw == MW_I32 { return "i32" }
    if mw == MW_F32 { return "f32" }
    if mw == MW_F64 { return "f64" }
    if mw == MW_V128 { return "v128" }
    if mw == MW_V256 { return "v256" }
    "mw?"
}

pub fn mir_op_name(op: i64) -> str {
    if op == MOP_NOP { return "nop" }
    if op == MOP_CONST_I64 { return "const_i64" }
    if op == MOP_CONST_F64 { return "const_f64" }
    if op == MOP_CONST_STR { return "const_str" }
    if op == MOP_CONST_GLOBAL { return "const_global" }
    if op == MOP_CONST_FN { return "const_fn" }
    if op == MOP_COPY { return "copy" }
    if op == MOP_PHI { return "phi" }
    if op == MOP_ARG { return "arg" }
    if op == MOP_ALLOCA { return "alloca" }
    if op == MOP_ADD { return "add" }
    if op == MOP_SUB { return "sub" }
    if op == MOP_MUL { return "mul" }
    if op == MOP_SDIV { return "sdiv" }
    if op == MOP_SREM { return "srem" }
    if op == MOP_UDIV { return "udiv" }
    if op == MOP_UREM { return "urem" }
    if op == MOP_MULHI_U { return "mulhi_u" }
    if op == MOP_AND { return "and" }
    if op == MOP_OR { return "or" }
    if op == MOP_XOR { return "xor" }
    if op == MOP_SHL { return "shl" }
    if op == MOP_LSHR { return "lshr" }
    if op == MOP_ASHR { return "ashr" }
    if op == MOP_NEG { return "neg" }
    if op == MOP_NOT { return "not" }
    if op == MOP_CLZ { return "clz" }
    if op == MOP_CTZ { return "ctz" }
    if op == MOP_POPCNT { return "popcnt" }
    if op == MOP_BSWAP { return "bswap" }
    if op == MOP_ROTL { return "rotl" }
    if op == MOP_ROTR { return "rotr" }
    if op == MOP_SADD_SAT { return "sadd_sat" }
    if op == MOP_SSUB_SAT { return "ssub_sat" }
    if op == MOP_SADD_OVF { return "sadd_ovf" }
    if op == MOP_SSUB_OVF { return "ssub_ovf" }
    if op == MOP_SMUL_OVF { return "smul_ovf" }
    if op == MOP_ICMP { return "icmp" }
    if op == MOP_SELECT { return "select" }
    if op == MOP_FADD { return "fadd" }
    if op == MOP_FSUB { return "fsub" }
    if op == MOP_FMUL { return "fmul" }
    if op == MOP_FDIV { return "fdiv" }
    if op == MOP_FNEG { return "fneg" }
    if op == MOP_FSQRT { return "fsqrt" }
    if op == MOP_FABS { return "fabs" }
    if op == MOP_FMIN { return "fmin" }
    if op == MOP_FMAX { return "fmax" }
    if op == MOP_FFMA { return "ffma" }
    if op == MOP_FFLOOR { return "ffloor" }
    if op == MOP_FCEIL { return "fceil" }
    if op == MOP_FROUND { return "fround" }
    if op == MOP_FTRUNC { return "ftrunc" }
    if op == MOP_FCMP { return "fcmp" }
    if op == MOP_I64_TO_F64 { return "i64_to_f64" }
    if op == MOP_F64_TO_I64 { return "f64_to_i64" }
    if op == MOP_F64_TO_F32 { return "f64_to_f32" }
    if op == MOP_F32_TO_F64 { return "f32_to_f64" }
    if op == MOP_F64_TO_BITS { return "f64_to_bits" }
    if op == MOP_BITS_TO_F64 { return "bits_to_f64" }
    if op == MOP_F32_TO_BITS { return "f32_to_bits" }
    if op == MOP_BITS_TO_F32 { return "bits_to_f32" }
    if op == MOP_F16_TO_F32 { return "f16_to_f32" }
    if op == MOP_F32_TO_F16 { return "f32_to_f16" }
    if op == MOP_LOAD { return "load" }
    if op == MOP_STORE { return "store" }
    if op == MOP_LOAD_IDX { return "load_idx" }
    if op == MOP_STORE_IDX { return "store_idx" }
    if op == MOP_LEA { return "lea" }
    if op == MOP_MEMCPY { return "memcpy" }
    if op == MOP_MEMSET { return "memset" }
    if op == MOP_MEMMOVE { return "memmove" }
    if op == MOP_PREFETCH { return "prefetch" }
    if op == MOP_JMP { return "jmp" }
    if op == MOP_BR { return "br" }
    if op == MOP_BR_ICMP { return "br_icmp" }
    if op == MOP_RET { return "ret" }
    if op == MOP_TAILCALL { return "tailcall" }
    if op == MOP_TAILCALL_IND { return "tailcall_ind" }
    if op == MOP_TRAP { return "trap" }
    if op == MOP_UNREACHABLE { return "unreachable" }
    if op == MOP_CALL { return "call" }
    if op == MOP_CALL_IND { return "call_ind" }
    if op == MOP_CALL_EXT { return "call_ext" }
    if op == MOP_SYSCALL { return "syscall" }
    if op == MOP_ATOMIC_LOAD { return "atomic_load" }
    if op == MOP_ATOMIC_STORE { return "atomic_store" }
    if op == MOP_ATOMIC_XADD { return "atomic_xadd" }
    if op == MOP_ATOMIC_XCHG { return "atomic_xchg" }
    if op == MOP_ATOMIC_CAS { return "atomic_cas" }
    if op == MOP_ATOMIC_AND { return "atomic_and" }
    if op == MOP_ATOMIC_OR { return "atomic_or" }
    if op == MOP_ATOMIC_XOR { return "atomic_xor" }
    if op == MOP_FENCE { return "fence" }
    if op == MOP_PAUSE { return "pause" }
    if op == MOP_FIBER_SWAP { return "fiber_swap" }
    if op == MOP_CRC32_U64 { return "crc32_u64" }
    if op == MOP_CRC32_U8 { return "crc32_u8" }
    if op == MOP_AESENC { return "aesenc" }
    if op == MOP_AESENCLAST { return "aesenclast" }
    if op == MOP_AESKEYGEN { return "aeskeygen" }
    if op == MOP_PCLMUL { return "pclmul" }
    if op == MOP_SHA256RNDS2 { return "sha256rnds2" }
    if op == MOP_SHA256MSG1 { return "sha256msg1" }
    if op == MOP_SHA256MSG2 { return "sha256msg2" }
    if op == MOP_CPUID { return "cpuid" }
    if op == MOP_RDTSC { return "rdtsc" }
    if op == MOP_THREAD_PTR { return "thread_ptr" }
    if op == MOP_SET_THREAD_PTR { return "set_thread_ptr" }
    if op == MOP_BLACK_BOX { return "black_box" }
    if op == MOP_VSPLAT { return "vsplat" }
    if op == MOP_VLOAD { return "vload" }
    if op == MOP_VSTORE { return "vstore" }
    if op == MOP_VADD { return "vadd" }
    if op == MOP_VSUB { return "vsub" }
    if op == MOP_VMUL { return "vmul" }
    if op == MOP_VDIV { return "vdiv" }
    if op == MOP_VFMA { return "vfma" }
    if op == MOP_VMIN { return "vmin" }
    if op == MOP_VMAX { return "vmax" }
    if op == MOP_VSQRT { return "vsqrt" }
    if op == MOP_VABS { return "vabs" }
    if op == MOP_VAND { return "vand" }
    if op == MOP_VOR { return "vor" }
    if op == MOP_VXOR { return "vxor" }
    if op == MOP_VCMP { return "vcmp" }
    if op == MOP_VBLEND { return "vblend" }
    if op == MOP_VMOVEMASK { return "vmovemask" }
    if op == MOP_VSHUF { return "vshuf" }
    if op == MOP_VMADDUBSW { return "vmaddubsw" }
    if op == MOP_VMADDWD { return "vmaddwd" }
    if op == MOP_VPACK { return "vpack" }
    if op == MOP_VWIDEN { return "vwiden" }
    if op == MOP_VEXTRACT { return "vextract" }
    if op == MOP_VINSERT { return "vinsert" }
    if op == MOP_VREDUCE { return "vreduce" }
    if op == MOP_VSHR { return "vshr" }
    if op == MOP_VSHL { return "vshl" }
    "op?"
}

/// Returns `true` if `op` terminates a basic block.
pub fn mir_is_terminator(op: i64) -> bool {
    op >= MOP_JMP && op <= MOP_UNREACHABLE
}

/// Returns `true` if `op` has observable side effects or may trap/synchronize
/// (must not be silently dropped by DCE or hoisted speculatively).
pub fn mir_has_side_effects(op: i64) -> bool {
    if mir_is_terminator(op) { return true }
    if op == MOP_BLACK_BOX { return true }
    if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT { return true }
    if op == MOP_STORE || op == MOP_STORE_IDX || op == MOP_VSTORE { return true }
    if op == MOP_MEMCPY || op == MOP_MEMSET || op == MOP_MEMMOVE || op == MOP_PREFETCH { return true }
    if op == MOP_SDIV || op == MOP_SREM || op == MOP_UDIV || op == MOP_UREM || op == MOP_VDIV { return true }
    if op == MOP_SYSCALL || op == MOP_FIBER_SWAP || op == MOP_FENCE ||
       op == MOP_PAUSE || op == MOP_RDTSC || op == MOP_CPUID || op == MOP_THREAD_PTR || op == MOP_SET_THREAD_PTR {
        return true
    }
    if op >= MOP_ATOMIC_LOAD && op <= MOP_ATOMIC_XOR { return true }
    false
}

/// Returns a 4-bit mask describing which operand fields of `op` hold vreg IDs
/// (when non-negative):
///   bit 0 (1): `in_a` is a vreg
///   bit 1 (2): `in_b` is a vreg
///   bit 2 (4): `in_c` is a vreg
///   bit 3 (8): `aux` holds vregs (`aux_b` for `MOP_PHI`, `aux_a` for calls/syscalls)
pub fn mir_op_vreg_mask(op: i64) -> i64 {
    // 0 vreg operands (constants, nop, arg, alloca, jmp, trap, unreachable, fence, pause, rdtsc)
    if op == MOP_NOP || op == MOP_CONST_I64 || op == MOP_CONST_F64 ||
       op == MOP_CONST_STR || op == MOP_CONST_GLOBAL || op == MOP_CONST_FN ||
       op == MOP_ARG || op == MOP_ALLOCA || op == MOP_JMP ||
       op == MOP_TRAP || op == MOP_UNREACHABLE || op == MOP_FENCE ||
       op == MOP_PAUSE || op == MOP_RDTSC || op == MOP_THREAD_PTR
    {
        return 0
    }
    // Aux-only vreg operands
    if op == MOP_PHI || op == MOP_CALL || op == MOP_CALL_EXT || op == MOP_TAILCALL {
        return 8
    }
    // `a` + aux vreg operands
    if op == MOP_CALL_IND || op == MOP_TAILCALL_IND || op == MOP_SYSCALL {
        return 9
    }
    // 1 vreg operand (`a` only)
    if op == MOP_COPY || op == MOP_BLACK_BOX ||
       (op >= MOP_NEG && op <= MOP_BSWAP) ||
       (op >= MOP_FNEG && op <= MOP_FABS) ||
       (op >= MOP_FFLOOR && op <= MOP_FTRUNC) ||
       (op >= MOP_I64_TO_F64 && op <= MOP_F32_TO_F16) ||
       op == MOP_LOAD || op == MOP_PREFETCH ||
       op == MOP_BR || op == MOP_RET ||
       op == MOP_ATOMIC_LOAD || op == MOP_AESKEYGEN || op == MOP_SET_THREAD_PTR ||
       op == MOP_VSPLAT || op == MOP_VLOAD ||
       op == MOP_VSQRT || op == MOP_VABS || op == MOP_VMOVEMASK ||
       op == MOP_VWIDEN || op == MOP_VEXTRACT || op == MOP_VREDUCE
    {
        return 1
    }
    // 3 vreg operands (`a`, `b`, `c`)
    if op == MOP_SELECT || op == MOP_FFMA || op == MOP_STORE_IDX ||
       op == MOP_MEMCPY || op == MOP_MEMSET || op == MOP_MEMMOVE ||
       op == MOP_ATOMIC_CAS || op == MOP_SHA256RNDS2 || op == MOP_CPUID ||
       op == MOP_VFMA || op == MOP_VBLEND
    {
        return 7
    }
    // All remaining ops take 2 vreg operands (`a`, `b`; note `MOP_LOAD_IDX`/`MOP_LEA`
    // hold immediate scale in `c`, `MOP_VSHUF` has optional `b >= 0`)
    3
}

// ===========================================================================
// 4. Flat-SoA `MirMod` Representation
// ===========================================================================

pub struct MirMod {
    // Functions
    pub fn_names: StrVec,
    pub fn_name_map: StrMap,
    pub fn_flags: Vec[i64],
    pub fn_nparams: Vec[i64],
    pub fn_ret_ty: Vec[i64],
    pub fn_entry_bb: Vec[i64],
    pub fn_bb_first: Vec[i64],
    pub fn_bb_last: Vec[i64],
    pub fn_bb_count: Vec[i64],
    pub fn_vreg_count: Vec[i64],
    pub fn_frame_size: Vec[i64],
    pub fn_param_vregs_start: Vec[i64],
    pub fn_param_vregs: Vec[i64],

    // Basic Blocks (module-wide IDs, doubly-linked per function)
    pub bb_first: Vec[i64],
    pub bb_last: Vec[i64],
    pub bb_fn: Vec[i64],
    pub bb_fn_prev: Vec[i64],
    pub bb_fn_next: Vec[i64],
    pub bb_dead: Vec[i64],
    pub bb_loop_depth: Vec[i64],

    // Instructions (module-wide IDs, intrusive doubly-linked list per BB)
    pub in_op: Vec[i64],
    pub in_ty: Vec[i64],
    pub in_sub: Vec[i64],
    pub in_dst: Vec[i64],
    pub in_a: Vec[i64],
    pub in_b: Vec[i64],
    pub in_c: Vec[i64],
    pub in_imm: Vec[i64],
    pub in_bb: Vec[i64],
    pub in_prev: Vec[i64],
    pub in_next: Vec[i64],
    pub in_dead: Vec[i64],
    pub in_aux_start: Vec[i64],
    pub in_aux_len: Vec[i64],

    // Aux pools (calls/syscalls: aux_a=arg vregs; phis: aux_a=pred_bb, aux_b=val_vreg)
    pub aux_a: Vec[i64],
    pub aux_b: Vec[i64],

    // Virtual Registers (module-wide unique IDs 0..V-1)
    pub vreg_ty: Vec[i64],
    pub vreg_def: Vec[i64],

    // Read-only data pool with deduplicated string interning
    pub rodata: Bytes,
    pub ro_offs: Vec[i64],
    pub ro_lens: Vec[i64],
    pub ro_str_map: StrMap,

    // Globals
    pub glob_names: StrVec,
    pub glob_name_map: StrMap,
    pub glob_sizes: Vec[i64],
    pub glob_init_i64: Vec[i64],
    pub glob_ro_id: Vec[i64],

    // External symbols
    pub ext_syms: StrVec,
    pub ext_sym_map: StrMap,
}

impl MirMod {
    pub fn __drop(mut self) {
        let _fn_names = mir_take_strings(take self.fn_names)
        let _fn_name_map = mir_take_strmap(take self.fn_name_map)
        let _fn_flags = mir_take_vec(take self.fn_flags)
        let _fn_nparams = mir_take_vec(take self.fn_nparams)
        let _fn_ret_ty = mir_take_vec(take self.fn_ret_ty)
        let _fn_entry_bb = mir_take_vec(take self.fn_entry_bb)
        let _fn_bb_first = mir_take_vec(take self.fn_bb_first)
        let _fn_bb_last = mir_take_vec(take self.fn_bb_last)
        let _fn_bb_count = mir_take_vec(take self.fn_bb_count)
        let _fn_vreg_count = mir_take_vec(take self.fn_vreg_count)
        let _fn_frame_size = mir_take_vec(take self.fn_frame_size)
        let _fn_param_vregs_start = mir_take_vec(take self.fn_param_vregs_start)
        let _fn_param_vregs = mir_take_vec(take self.fn_param_vregs)
        let _bb_first = mir_take_vec(take self.bb_first)
        let _bb_last = mir_take_vec(take self.bb_last)
        let _bb_fn = mir_take_vec(take self.bb_fn)
        let _bb_fn_prev = mir_take_vec(take self.bb_fn_prev)
        let _bb_fn_next = mir_take_vec(take self.bb_fn_next)
        let _bb_dead = mir_take_vec(take self.bb_dead)
        let _bb_loop_depth = mir_take_vec(take self.bb_loop_depth)
        let _in_op = mir_take_vec(take self.in_op)
        let _in_ty = mir_take_vec(take self.in_ty)
        let _in_sub = mir_take_vec(take self.in_sub)
        let _in_dst = mir_take_vec(take self.in_dst)
        let _in_a = mir_take_vec(take self.in_a)
        let _in_b = mir_take_vec(take self.in_b)
        let _in_c = mir_take_vec(take self.in_c)
        let _in_imm = mir_take_vec(take self.in_imm)
        let _in_bb = mir_take_vec(take self.in_bb)
        let _in_prev = mir_take_vec(take self.in_prev)
        let _in_next = mir_take_vec(take self.in_next)
        let _in_dead = mir_take_vec(take self.in_dead)
        let _in_aux_start = mir_take_vec(take self.in_aux_start)
        let _in_aux_len = mir_take_vec(take self.in_aux_len)
        let _aux_a = mir_take_vec(take self.aux_a)
        let _aux_b = mir_take_vec(take self.aux_b)
        let _vreg_ty = mir_take_vec(take self.vreg_ty)
        let _vreg_def = mir_take_vec(take self.vreg_def)
        let _rodata = mir_take_bytes(take self.rodata)
        let _ro_offs = mir_take_vec(take self.ro_offs)
        let _ro_lens = mir_take_vec(take self.ro_lens)
        let _ro_str_map = mir_take_strmap(take self.ro_str_map)
        let _glob_names = mir_take_strings(take self.glob_names)
        let _glob_name_map = mir_take_strmap(take self.glob_name_map)
        let _glob_sizes = mir_take_vec(take self.glob_sizes)
        let _glob_init_i64 = mir_take_vec(take self.glob_init_i64)
        let _glob_ro_id = mir_take_vec(take self.glob_ro_id)
        let _ext_syms = mir_take_strings(take self.ext_syms)
        let _ext_sym_map = mir_take_strmap(take self.ext_sym_map)
    }
}

// Collection fields do not get implicit destructors in the bootstrap compiler.
// Move them into named owned locals so normal scope exit releases their storage.
// The collection must come from a dying owner, never from a borrowed field.
pub fn mir_take_vec(take v: Vec[i64]) -> Vec[i64] { v }
pub fn mir_take_map(take m: HashMap) -> HashMap { m }
fn mir_take_strings(take v: StrVec) -> StrVec { v }
fn mir_take_strmap(take m: StrMap) -> StrMap { m }
fn mir_take_bytes(take b: Bytes) -> Bytes { b }

/// Creates a new empty MIR module.
pub fn mir_new() -> MirMod {
    MirMod {
        fn_names: StrVec.with_capacity(32),
        fn_name_map: StrMap.with_capacity(32),
        fn_flags: Vec[i64].with_capacity(32),
        fn_nparams: Vec[i64].with_capacity(32),
        fn_ret_ty: Vec[i64].with_capacity(32),
        fn_entry_bb: Vec[i64].with_capacity(32),
        fn_bb_first: Vec[i64].with_capacity(32),
        fn_bb_last: Vec[i64].with_capacity(32),
        fn_bb_count: Vec[i64].with_capacity(32),
        fn_vreg_count: Vec[i64].with_capacity(32),
        fn_frame_size: Vec[i64].with_capacity(32),
        fn_param_vregs_start: Vec[i64].with_capacity(32),
        fn_param_vregs: Vec[i64].with_capacity(64),

        bb_first: Vec[i64].with_capacity(128),
        bb_last: Vec[i64].with_capacity(128),
        bb_fn: Vec[i64].with_capacity(128),
        bb_fn_prev: Vec[i64].with_capacity(128),
        bb_fn_next: Vec[i64].with_capacity(128),
        bb_dead: Vec[i64].with_capacity(128),
        bb_loop_depth: Vec[i64].with_capacity(128),

        in_op: Vec[i64].with_capacity(512),
        in_ty: Vec[i64].with_capacity(512),
        in_sub: Vec[i64].with_capacity(512),
        in_dst: Vec[i64].with_capacity(512),
        in_a: Vec[i64].with_capacity(512),
        in_b: Vec[i64].with_capacity(512),
        in_c: Vec[i64].with_capacity(512),
        in_imm: Vec[i64].with_capacity(512),
        in_bb: Vec[i64].with_capacity(512),
        in_prev: Vec[i64].with_capacity(512),
        in_next: Vec[i64].with_capacity(512),
        in_dead: Vec[i64].with_capacity(512),
        in_aux_start: Vec[i64].with_capacity(512),
        in_aux_len: Vec[i64].with_capacity(512),

        aux_a: Vec[i64].with_capacity(256),
        aux_b: Vec[i64].with_capacity(256),

        vreg_ty: Vec[i64].with_capacity(512),
        vreg_def: Vec[i64].with_capacity(512),

        rodata: Bytes.with_capacity(1024),
        ro_offs: Vec[i64].with_capacity(64),
        ro_lens: Vec[i64].with_capacity(64),
        ro_str_map: StrMap.with_capacity(64),

        glob_names: StrVec.with_capacity(32),
        glob_name_map: StrMap.with_capacity(32),
        glob_sizes: Vec[i64].with_capacity(32),
        glob_init_i64: Vec[i64].with_capacity(32),
        glob_ro_id: Vec[i64].with_capacity(32),

        ext_syms: StrVec.with_capacity(32),
        ext_sym_map: StrMap.with_capacity(32),
    }
}

// ===========================================================================
// 5. Module Builder & Mutator API
// ===========================================================================

/// Interns a NUL-terminated UTF-8 string into `m.rodata` (deduplicated).
/// Returns its `ro_id`. `m.ro_lens[ro_id]` stores the byte length excluding NUL.
pub fn mir_intern_str(mut m: MirMod, s: str) -> i64 {
    if m.ro_str_map.contains(s) {
        return m.ro_str_map.get_or(s, -1)
    }
    let ro_id = m.ro_offs.len()
    let off = m.rodata.len()
    let slen = str.len(s)
    m.rodata.push_str(s)
    m.rodata.push(0)
    m.ro_offs.push(off)
    m.ro_lens.push(slen)
    m.ro_str_map.insert(s, ro_id)
    ro_id
}

/// Appends raw immutable bytes into `m.rodata` and returns its `ro_id`.
pub fn mir_intern_bytes(mut m: MirMod, b: Bytes) -> i64 {
    let ro_id = m.ro_offs.len()
    let off = m.rodata.len()
    let blen = b.len()
    m.rodata.push_bytes(b)
    m.ro_offs.push(off)
    m.ro_lens.push(blen)
    ro_id
}

/// Adds a global variable (zero or integer initialized); deduplicates by name.
pub fn mir_add_global(mut m: MirMod, name: str, size: i64, init_i64: i64) -> i64 {
    if m.glob_name_map.contains(name) {
        return m.glob_name_map.get_or(name, -1)
    }
    let gid = m.glob_names.len()
    m.glob_names.push(name)
    m.glob_name_map.insert(name, gid)
    m.glob_sizes.push(size)
    m.glob_init_i64.push(init_i64)
    m.glob_ro_id.push(-1)
    gid
}

/// Adds a global variable initialized from a `rodata` entry (`ro_id`).
pub fn mir_add_global_ro(mut m: MirMod, name: str, size: i64, ro_id: i64) -> i64 {
    if m.glob_name_map.contains(name) {
        return m.glob_name_map.get_or(name, -1)
    }
    let gid = m.glob_names.len()
    m.glob_names.push(name)
    m.glob_name_map.insert(name, gid)
    m.glob_sizes.push(size)
    m.glob_init_i64.push(0)
    m.glob_ro_id.push(ro_id)
    gid
}

/// Interns an external symbol name (e.g., `extern "C"` / `dlopen`) and returns its ID.
pub fn mir_add_ext_sym(mut m: MirMod, name: str) -> i64 {
    if m.ext_sym_map.contains(name) {
        return m.ext_sym_map.get_or(name, -1)
    }
    let eid = m.ext_syms.len()
    m.ext_syms.push(name)
    m.ext_sym_map.insert(name, eid)
    eid
}

/// Declares a function in the MIR module and returns its `fn_id`.
pub fn mir_add_fn(mut m: MirMod, name: str, nparams: i64, ret_ty: i64, flags: i64) -> i64 {
    let fid = m.fn_names.len()
    m.fn_names.push(name)
    m.fn_name_map.insert(name, fid)
    m.fn_flags.push(flags)
    m.fn_nparams.push(nparams)
    m.fn_ret_ty.push(ret_ty)
    m.fn_entry_bb.push(-1)
    m.fn_bb_first.push(-1)
    m.fn_bb_last.push(-1)
    m.fn_bb_count.push(0)
    m.fn_vreg_count.push(0)
    m.fn_frame_size.push(0)
    m.fn_param_vregs_start.push(m.fn_param_vregs.len())
    var i: i64 = 0
    while i < nparams {
        m.fn_param_vregs.push(-1)
        i += 1
    }
    fid
}

/// Looks up a function ID by name, or returns `-1` if not found.
pub fn mir_find_fn(m: MirMod, name: str) -> i64 {
    m.fn_name_map.get_or(name, -1)
}

/// Records the SSA vreg for parameter `idx` of function `fid`.
pub fn mir_set_param_vreg(mut m: MirMod, fid: i64, idx: i64, vreg: i64) {
    if fid < 0 || fid >= m.fn_nparams.len() { return }
    if idx < 0 || idx >= m.fn_nparams[fid] { return }
    let base = m.fn_param_vregs_start[fid]
    m.fn_param_vregs[base + idx] = vreg
}

/// Appends a new basic block to function `fid` and returns its `bb_id`.
/// The first block added to `fid` automatically becomes `fn_entry_bb[fid]`.
pub fn mir_add_bb(mut m: MirMod, fid: i64) -> i64 {
    let bbid = m.bb_first.len()
    let prev_last = m.fn_bb_last[fid]
    m.bb_first.push(-1)
    m.bb_last.push(-1)
    m.bb_fn.push(fid)
    m.bb_fn_prev.push(prev_last)
    m.bb_fn_next.push(-1)
    m.bb_dead.push(0)
    m.bb_loop_depth.push(0)
    if prev_last >= 0 {
        m.bb_fn_next[prev_last] = bbid
    } else {
        m.fn_bb_first[fid] = bbid
    }
    m.fn_bb_last[fid] = bbid
    m.fn_bb_count[fid] = m.fn_bb_count[fid] + 1
    if m.fn_entry_bb[fid] < 0 {
        m.fn_entry_bb[fid] = bbid
    }
    bbid
}

/// Marks a basic block dead and removes all its instructions.
pub fn mir_mark_bb_dead(mut m: MirMod, bb: i64) {
    if bb < 0 || bb >= m.bb_dead.len() || m.bb_dead[bb] != 0 { return }
    var cur = m.bb_first[bb]
    while cur >= 0 {
        let nxt = m.in_next[cur]
        mir_remove_inst(mut m, cur)
        cur = nxt
    }
    m.bb_dead[bb] = 1
}

/// Allocates a new module-wide unique virtual register of type `ty`.
pub fn mir_new_vreg(mut m: MirMod, ty: i64) -> i64 {
    let v = m.vreg_ty.len()
    m.vreg_ty.push(ty)
    m.vreg_def.push(-1)
    v
}

// Internal: allocate an unlinked instruction record.
fn mir_alloc_inst(mut m: MirMod, op: i64, ty: i64, sub: i64, dst: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let iid = m.in_op.len()
    m.in_op.push(op)
    m.in_ty.push(ty)
    m.in_sub.push(sub)
    m.in_dst.push(dst)
    m.in_a.push(a)
    m.in_b.push(b)
    m.in_c.push(c)
    m.in_imm.push(imm)
    m.in_bb.push(-1)
    m.in_prev.push(-1)
    m.in_next.push(-1)
    m.in_dead.push(0)
    m.in_aux_start.push(0)
    m.in_aux_len.push(0)
    if dst >= 0 && dst < m.vreg_def.len() {
        m.vreg_def[dst] = iid
    }
    iid
}

// Internal: record MOP_ARG destination in fn_param_vregs and track fn_vreg_count.
fn mir_note_inst_in_bb(mut m: MirMod, bb: i64, iid: i64) {
    let fid = m.bb_fn[bb]
    if fid < 0 || fid >= m.fn_nparams.len() { return }
    let dst = m.in_dst[iid]
    if dst >= 0 {
        m.fn_vreg_count[fid] = m.fn_vreg_count[fid] + 1
    }
    let op = m.in_op[iid]
    if op == MOP_ARG && dst >= 0 {
        let idx = m.in_imm[iid]
        if idx >= 0 && idx < m.fn_nparams[fid] {
            m.fn_param_vregs[m.fn_param_vregs_start[fid] + idx] = dst
        }
    } else if (op == MOP_COPY && m.in_sub[iid] != 0) || (op == MOP_BR && m.in_sub[iid] == MH_ASSUME) {
        m.fn_flags[fid] |= MF_HAS_HINTS
    }
}

// Internal: append instruction at the end of `bb`.
fn mir_link_end(mut m: MirMod, bb: i64, iid: i64) {
    let last = m.bb_last[bb]
    m.in_bb[iid] = bb
    m.in_prev[iid] = last
    m.in_next[iid] = -1
    if last >= 0 {
        m.in_next[last] = iid
    } else {
        m.bb_first[bb] = iid
    }
    m.bb_last[bb] = iid
    mir_note_inst_in_bb(mut m, bb, iid)
}

// Internal: prepend instruction at the very front of `bb`.
fn mir_link_front(mut m: MirMod, bb: i64, iid: i64) {
    let first = m.bb_first[bb]
    m.in_bb[iid] = bb
    m.in_prev[iid] = -1
    m.in_next[iid] = first
    if first >= 0 {
        m.in_prev[first] = iid
    } else {
        m.bb_last[bb] = iid
    }
    m.bb_first[bb] = iid
    mir_note_inst_in_bb(mut m, bb, iid)
}

// Internal: link instruction immediately before `before_inst`.
fn mir_link_before(mut m: MirMod, before_inst: i64, iid: i64) {
    let bb = m.in_bb[before_inst]
    let prev = m.in_prev[before_inst]
    m.in_bb[iid] = bb
    m.in_prev[iid] = prev
    m.in_next[iid] = before_inst
    m.in_prev[before_inst] = iid
    if prev >= 0 {
        m.in_next[prev] = iid
    } else {
        m.bb_first[bb] = iid
    }
    mir_note_inst_in_bb(mut m, bb, iid)
}

// Internal: link instruction immediately after `after_inst`.
fn mir_link_after(mut m: MirMod, after_inst: i64, iid: i64) {
    let bb = m.in_bb[after_inst]
    let next = m.in_next[after_inst]
    m.in_bb[iid] = bb
    m.in_prev[iid] = after_inst
    m.in_next[iid] = next
    m.in_next[after_inst] = iid
    if next >= 0 {
        m.in_prev[next] = iid
    } else {
        m.bb_last[bb] = iid
    }
    mir_note_inst_in_bb(mut m, bb, iid)
}

/// Appends an instruction to the end of basic block `bb` and returns its `iid`.
pub fn mir_emit(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64, dst: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let iid = mir_alloc_inst(mut m, op, ty, sub, dst, a, b, c, imm)
    mir_link_end(mut m, bb, iid)
    iid
}

/// Emits an instruction immediately before `before_inst` in the same basic block.
pub fn mir_emit_before(mut m: MirMod, before_inst: i64, op: i64, ty: i64, sub: i64, dst: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let iid = mir_alloc_inst(mut m, op, ty, sub, dst, a, b, c, imm)
    mir_link_before(mut m, before_inst, iid)
    iid
}

/// Emits an instruction immediately after `after_inst` in the same basic block.
pub fn mir_emit_after(mut m: MirMod, after_inst: i64, op: i64, ty: i64, sub: i64, dst: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let iid = mir_alloc_inst(mut m, op, ty, sub, dst, a, b, c, imm)
    mir_link_after(mut m, after_inst, iid)
    iid
}

/// Emits a call, tailcall, or syscall instruction (`MOP_CALL*`, `MOP_TAILCALL*`, `MOP_SYSCALL`)
/// with variable-length argument vregs copied into `m.aux_a`.
pub fn mir_emit_call(mut m: MirMod, bb: i64, op: i64, ty: i64, dst: i64, a: i64, imm: i64, args: Vec[i64]) -> i64 {
    let iid = mir_alloc_inst(mut m, op, ty, 0, dst, a, -1, -1, imm)
    let start = m.aux_a.len()
    let n = args.len()
    var i: i64 = 0
    while i < n {
        m.aux_a.push(args[i])
        m.aux_b.push(0)
        i += 1
    }
    m.in_aux_start[iid] = start
    m.in_aux_len[iid] = n
    mir_link_end(mut m, bb, iid)
    iid
}

// Internal: link a `MOP_PHI` right after any existing leading `MOP_PHI`s in `bb`.
fn mir_link_phi(mut m: MirMod, bb: i64, iid: i64) {
    let first = m.bb_first[bb]
    if first < 0 || m.in_op[first] != MOP_PHI {
        mir_link_front(mut m, bb, iid)
        return
    }
    var last_phi = first
    var nxt = m.in_next[last_phi]
    while nxt >= 0 && m.in_op[nxt] == MOP_PHI {
        last_phi = nxt
        nxt = m.in_next[last_phi]
    }
    mir_link_after(mut m, last_phi, iid)
}

/// Emits a `MOP_PHI` instruction at the start of `bb` (preserving leading-PHI order).
/// `bbs` and `vals` hold parallel `(pred_bb, incoming_vreg)` pairs.
pub fn mir_emit_phi(mut m: MirMod, bb: i64, ty: i64, dst: i64, bbs: Vec[i64], vals: Vec[i64]) -> i64 {
    let iid = mir_alloc_inst(mut m, MOP_PHI, ty, 0, dst, -1, -1, -1, 0)
    let n = if bbs.len() < vals.len() { bbs.len() } else { vals.len() }
    let start = m.aux_a.len()
    var i: i64 = 0
    while i < n {
        m.aux_a.push(bbs[i])
        m.aux_b.push(vals[i])
        i += 1
    }
    m.in_aux_start[iid] = start
    m.in_aux_len[iid] = n
    mir_link_phi(mut m, bb, iid)
    iid
}

/// Unlinks instruction `iid` cleanly from its basic block and marks `in_dead[iid] = 1`.
pub fn mir_remove_inst(mut m: MirMod, iid: i64) {
    if iid < 0 || iid >= m.in_op.len() || m.in_dead[iid] != 0 { return }
    let bb = m.in_bb[iid]
    let prev = m.in_prev[iid]
    let next = m.in_next[iid]
    if prev >= 0 {
        m.in_next[prev] = next
    } else if bb >= 0 {
        m.bb_first[bb] = next
    }
    if next >= 0 {
        m.in_prev[next] = prev
    } else if bb >= 0 {
        m.bb_last[bb] = prev
    }
    m.in_prev[iid] = -1
    m.in_next[iid] = -1
    m.in_dead[iid] = 1
    let dst = m.in_dst[iid]
    if dst >= 0 && dst < m.vreg_def.len() && m.vreg_def[dst] == iid {
        m.vreg_def[dst] = -1
    }
}

/// Replaces every use of virtual register `old_v` with `new_v` across all live
/// instructions of function `fid`.
pub fn mir_replace_all_uses(mut m: MirMod, fid: i64, old_v: i64, new_v: i64) {
    if old_v == new_v || old_v < 0 { return }
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)
                if (mask & 1) != 0 && m.in_a[iid] == old_v { m.in_a[iid] = new_v }
                if (mask & 2) != 0 && m.in_b[iid] == old_v { m.in_b[iid] = new_v }
                if (mask & 4) != 0 && m.in_c[iid] == old_v { m.in_c[iid] = new_v }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    if op == MOP_PHI {
                        while k < ln {
                            if m.aux_b[st + k] == old_v { m.aux_b[st + k] = new_v }
                            k += 1
                        }
                    } else {
                        while k < ln {
                            if m.aux_a[st + k] == old_v { m.aux_a[st + k] = new_v }
                            k += 1
                        }
                    }
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
}

// ===========================================================================
// 6. Basic Block Successors & RPO Block Enumeration
// ===========================================================================

/// Returns the number of unique CFG successors of basic block `bb` (0, 1, or 2).
pub fn mir_bb_succ_count(m: MirMod, bb: i64) -> i64 {
    if bb < 0 || bb >= m.bb_last.len() || m.bb_dead[bb] != 0 { return 0 }
    let term = m.bb_last[bb]
    if term < 0 || m.in_dead[term] != 0 { return 0 }
    let op = m.in_op[term]
    if op == MOP_JMP { return 1 }
    if op == MOP_BR {
        let tbb = m.in_b[term]
        let fbb = m.in_c[term]
        if tbb == fbb { return 1 }
        return 2
    }
    if op == MOP_BR_ICMP {
        let imm = m.in_imm[term]
        let tbb = mir_unpack_true_bb(imm)
        let fbb = mir_unpack_false_bb(imm)
        if tbb == fbb { return 1 }
        return 2
    }
    0
}

/// Returns the `idx`-th successor basic block ID of `bb` (or `-1` if out of bounds).
pub fn mir_bb_succ_at(m: MirMod, bb: i64, idx: i64) -> i64 {
    if bb < 0 || bb >= m.bb_last.len() || m.bb_dead[bb] != 0 { return -1 }
    let term = m.bb_last[bb]
    if term < 0 || m.in_dead[term] != 0 { return -1 }
    let op = m.in_op[term]
    if op == MOP_JMP {
        if idx == 0 { return m.in_imm[term] }
        return -1
    }
    if op == MOP_BR {
        if idx == 0 { return m.in_b[term] }
        if idx == 1 && m.in_c[term] != m.in_b[term] { return m.in_c[term] }
        return -1
    }
    if op == MOP_BR_ICMP {
        let imm = m.in_imm[term]
        let tbb = mir_unpack_true_bb(imm)
        let fbb = mir_unpack_false_bb(imm)
        if idx == 0 { return tbb }
        if idx == 1 && fbb != tbb { return fbb }
        return -1
    }
    -1
}

/// Returns the list of unique successor basic block IDs of `bb`.
pub fn mir_bb_succs(m: MirMod, bb: i64) -> Vec[i64] {
    let cnt = mir_bb_succ_count(m, bb)
    var out = Vec[i64].with_capacity(cnt)
    var i: i64 = 0
    while i < cnt {
        out.push(mir_bb_succ_at(m, bb, i))
        i += 1
    }
    out
}

/// Returns all non-dead basic blocks attached to function `fid` in creation order.
pub fn mir_fn_all_bbs(m: MirMod, fid: i64) -> Vec[i64] {
    var out = Vec[i64].with_capacity(m.fn_bb_count[fid])
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            out.push(bb)
        }
        bb = m.bb_fn_next[bb]
    }
    out
}

pub fn mir_branch_hint(m: MirMod, iid: i64) -> i64 {
    if m.in_op[iid] == MOP_BR { return m.in_sub[iid] }
    if m.in_op[iid] == MOP_BR_ICMP && m.in_c[iid] >= 0 { return m.in_c[iid] }
    0
}

/// Returns all live reachable basic blocks of function `fid` in Reverse Postorder (RPO).
/// Visit the cold successor first so that the expected one comes first after
/// reversal. Unannotated branches favor the true successor and loop body.
pub fn mir_fn_bbs(m: MirMod, fid: i64) -> Vec[i64] {
    if fid < 0 || fid >= m.fn_entry_bb.len() {
        return Vec[i64].new()
    }
    let entry = m.fn_entry_bb[fid]
    let total_bbs = m.bb_first.len()
    if entry < 0 || entry >= total_bbs || m.bb_dead[entry] != 0 {
        return Vec[i64].new()
    }

    var visited = HashSet.with_capacity(m.fn_bb_count[fid])
    var stk_bb = Vec[i64].with_capacity(m.fn_bb_count[fid] + 4)
    var stk_si = Vec[i64].with_capacity(m.fn_bb_count[fid] + 4)
    var postorder = Vec[i64].with_capacity(m.fn_bb_count[fid] + 4)

    let _ = visited.insert(entry)
    stk_bb.push(entry)
    stk_si.push(0)

    while stk_bb.len() > 0 {
        let top = stk_bb.len() - 1
        let b = stk_bb[top]
        let si = stk_si[top]
        let scnt = mir_bb_succ_count(m, b)
        if si < scnt {
            stk_si[top] = si + 1
            let cold_true = scnt == 2 && mir_branch_hint(m, m.bb_last[b]) == MH_UNLIKELY
            let s = mir_bb_succ_at(m, b, if cold_true { si } else { scnt - 1 - si })
            if s >= 0 && s < total_bbs && m.bb_dead[s] == 0 && m.bb_fn[s] == fid && visited.insert(s) {
                stk_bb.push(s)
                stk_si.push(0)
            }
        } else {
            let _ = stk_bb.pop()
            let _ = stk_si.pop()
            postorder.push(b)
        }
    }

    let n = postorder.len()
    var rpo = Vec[i64].with_capacity(n)
    var i: i64 = n - 1
    while i >= 0 {
        rpo.push(postorder[i])
        i -= 1
    }
    rpo
}

// ===========================================================================
// 7. CFG, Dominator Tree, Dominance Frontiers & Natural Loops (`MirCfg`)
// ===========================================================================

pub struct MirCfg {
    pub fid: i64,
    pub n_rpo: i64,
    pub rpo: Vec[i64],          // rpo_idx -> bb_id
    pub bb_to_rpo: HashMap,     // bb_id -> rpo_idx, reachable blocks only
    pub rpo_idx: Vec[i64],      // dense compatibility index populated by mir_build_cfg only
    pub pred_start: Vec[i64],   // indexed by rpo_idx
    pub pred_len: Vec[i64],     // indexed by rpo_idx
    pub preds: Vec[i64],        // predecessor rpo_idx values
    pub succ_start: Vec[i64],   // indexed by rpo_idx
    pub succ_len: Vec[i64],     // indexed by rpo_idx
    pub succs: Vec[i64],        // successor rpo_idx values
    pub idom: Vec[i64],         // indexed by rpo_idx -> immediate dominator rpo_idx (idom[0] == 0)
    pub dom_start: Vec[i64],    // indexed by rpo_idx
    pub dom_len: Vec[i64],      // indexed by rpo_idx
    pub dom_ch: Vec[i64],       // dominator tree children (rpo_idx)
    pub dom_pre: Vec[i64],      // dominator subtree interval [dom_pre, dom_end)
    pub dom_end: Vec[i64],
    pub df_start: Vec[i64],     // indexed by rpo_idx
    pub df_len: Vec[i64],       // indexed by rpo_idx
    pub df_nodes: Vec[i64],     // dominance frontier nodes (rpo_idx)
    pub is_loop_hdr: Vec[i64],  // indexed by rpo_idx -> 1 if natural loop header else 0
    pub loop_depth: Vec[i64],   // indexed by rpo_idx -> natural loop nesting depth
    pub loop_hdr: Vec[i64],     // indexed by rpo_idx -> innermost natural loop header rpo_idx (-1 if none)
}

impl MirCfg {
    pub fn __drop(mut self) {
        let _rpo = mir_take_vec(take self.rpo)
        let _bb_to_rpo = mir_take_map(take self.bb_to_rpo)
        let _rpo_idx = mir_take_vec(take self.rpo_idx)
        let _pred_start = mir_take_vec(take self.pred_start)
        let _pred_len = mir_take_vec(take self.pred_len)
        let _preds = mir_take_vec(take self.preds)
        let _succ_start = mir_take_vec(take self.succ_start)
        let _succ_len = mir_take_vec(take self.succ_len)
        let _succs = mir_take_vec(take self.succs)
        let _idom = mir_take_vec(take self.idom)
        let _dom_start = mir_take_vec(take self.dom_start)
        let _dom_len = mir_take_vec(take self.dom_len)
        let _dom_ch = mir_take_vec(take self.dom_ch)
        let _dom_pre = mir_take_vec(take self.dom_pre)
        let _dom_end = mir_take_vec(take self.dom_end)
        let _df_start = mir_take_vec(take self.df_start)
        let _df_len = mir_take_vec(take self.df_len)
        let _df_nodes = mir_take_vec(take self.df_nodes)
        let _is_loop_hdr = mir_take_vec(take self.is_loop_hdr)
        let _loop_depth = mir_take_vec(take self.loop_depth)
        let _loop_hdr = mir_take_vec(take self.loop_hdr)
    }
}

// Cooper-Harvey-Kennedy dominator tree finger intersection in RPO space.
fn chk_intersect(idom: Vec[i64], b1_0: i64, b2_0: i64) -> i64 {
    var f1 = b1_0
    var f2 = b2_0
    while f1 != f2 {
        while f1 > f2 {
            f1 = idom[f1]
        }
        while f2 > f1 {
            f2 = idom[f2]
        }
    }
    f1
}

/// Returns `true` iff block `a_rpo` dominates block `b_rpo` in `cfg`.
pub fn mir_dominates(cfg: MirCfg, a_rpo: i64, b_rpo: i64) -> bool {
    if a_rpo < 0 || b_rpo < 0 || a_rpo >= cfg.n_rpo || b_rpo >= cfg.n_rpo {
        return false
    }
    let pos = cfg.dom_pre[b_rpo]
    cfg.dom_pre[a_rpo] <= pos && pos < cfg.dom_end[a_rpo]
}

/// Convenience wrapper: returns `true` iff basic block `a_bb` dominates `b_bb` in `cfg`.
pub fn mir_dominates_bb(cfg: MirCfg, a_bb: i64, b_bb: i64) -> bool {
    mir_dominates(cfg, cfg.bb_to_rpo.get_or(a_bb, -1), cfg.bb_to_rpo.get_or(b_bb, -1))
}

/// Includes a dense module-wide inverse index for callers that use `cfg.rpo_idx[bb]`.
/// Passes iterating over a module should use `mir_build_local_cfg` instead.
pub fn mir_build_cfg(m: MirMod, fid: i64) -> MirCfg {
    var cfg = mir_build_local_cfg(m, fid)
    var bi: i64 = 0
    while bi < m.bb_first.len() {
        cfg.rpo_idx.push(-1)
        bi += 1
    }
    var r: i64 = 0
    while r < cfg.n_rpo {
        cfg.rpo_idx[cfg.rpo[r]] = r
        r += 1
    }
    cfg
}

/// Builds the CFG, dominator tree, dominance frontiers and natural loop nesting
/// with function-local storage. Look up block IDs with `cfg.bb_to_rpo.get_or(bb, -1)`.
pub fn mir_build_local_cfg(m: MirMod, fid: i64) -> MirCfg {
    mir_analyze_cfg(m, fid, CFG_FULL)
}

// Later levels include the earlier analyses. Only SSA construction needs
// dominance frontiers, and pruning branches needs just the reachable edges.
pub const CFG_EDGES: i64 = 0
pub const CFG_DOMINATORS: i64 = 1
pub const CFG_LOOPS: i64 = 2
pub const CFG_FULL: i64 = 3

pub fn mir_analyze_cfg(m: MirMod, fid: i64, level: i64) -> MirCfg {
    let total_bbs = m.bb_first.len()
    let rpo_list = mir_fn_bbs(m, fid)
    let n = rpo_list.len()
    let nd = if level >= CFG_DOMINATORS { n } else { 0 }
    let nl = if level >= CFG_LOOPS { n } else { 0 }
    let nf = if level >= CFG_FULL { n } else { 0 }
    var cfg = MirCfg {
        fid: fid,
        n_rpo: n,
        rpo: Vec[i64].with_capacity(n),
        bb_to_rpo: HashMap.with_capacity(n),
        rpo_idx: Vec[i64].new(),
        pred_start: Vec[i64].zeroed(n),
        pred_len: Vec[i64].zeroed(n),
        preds: Vec[i64].with_capacity(n * 2),
        succ_start: Vec[i64].zeroed(n),
        succ_len: Vec[i64].zeroed(n),
        succs: Vec[i64].with_capacity(n * 2),
        idom: Vec[i64].with_capacity(nd),
        dom_start: Vec[i64].zeroed(nd),
        dom_len: Vec[i64].zeroed(nd),
        dom_ch: Vec[i64].with_capacity(nd),
        dom_pre: Vec[i64].zeroed(nd),
        dom_end: Vec[i64].zeroed(nd),
        df_start: Vec[i64].zeroed(nf),
        df_len: Vec[i64].zeroed(nf),
        df_nodes: Vec[i64].with_capacity(nf),
        is_loop_hdr: Vec[i64].zeroed(nl),
        loop_depth: Vec[i64].zeroed(nl),
        loop_hdr: Vec[i64].with_capacity(nl),
    }

    if n == 0 {
        return cfg
    }

    // 1. Copy RPO list and build inverse rpo_idx map
    var r: i64 = 0
    while r < n {
        let bb = rpo_list[r]
        cfg.rpo.push(bb)
        cfg.bb_to_rpo.insert(bb, r)
        if r < nd { cfg.idom.push(-1) }
        if r < nl { cfg.loop_hdr.push(-1) }
        r += 1
    }

    // 2. Build CSR succs & count predecessors in RPO space
    var pred_cnt = Vec[i64].zeroed(n)
    r = 0
    while r < n {
        let bb = cfg.rpo[r]
        cfg.succ_start[r] = cfg.succs.len()
        let scnt = mir_bb_succ_count(m, bb)
        var si: i64 = 0
        while si < scnt {
            let sbb = mir_bb_succ_at(m, bb, si)
            if sbb >= 0 && sbb < total_bbs {
                let sr = cfg.bb_to_rpo.get_or(sbb, -1)
                if sr >= 0 {
                    cfg.succs.push(sr)
                    pred_cnt[sr] = pred_cnt[sr] + 1
                }
            }
            si += 1
        }
        cfg.succ_len[r] = cfg.succs.len() - cfg.succ_start[r]
        r += 1
    }

    // Prefix-sum predecessor offsets and scatter edges
    var total_edges: i64 = 0
    r = 0
    while r < n {
        cfg.pred_start[r] = total_edges
        cfg.pred_len[r] = pred_cnt[r]
        total_edges += pred_cnt[r]
        r += 1
    }
    var pred_cur = Vec[i64].zeroed(n)
    var ei: i64 = 0
    while ei < total_edges {
        cfg.preds.push(0)
        ei += 1
    }
    r = 0
    while r < n {
        let ss = cfg.succ_start[r]
        let sl = cfg.succ_len[r]
        var k: i64 = 0
        while k < sl {
            let sr = cfg.succs[ss + k]
            let pos = cfg.pred_start[sr] + pred_cur[sr]
            cfg.preds[pos] = r
            pred_cur[sr] = pred_cur[sr] + 1
            k += 1
        }
        r += 1
    }

    if level == CFG_EDGES { return cfg }

    // 3. Cooper-Harvey-Kennedy iterative dominator algorithm
    cfg.idom[0] = 0
    var changed = true
    while changed {
        changed = false
        r = 1
        while r < n {
            let ps = cfg.pred_start[r]
            let pl = cfg.pred_len[r]
            var new_idom: i64 = -1
            var k: i64 = 0
            while k < pl {
                let p = cfg.preds[ps + k]
                if cfg.idom[p] >= 0 {
                    if new_idom < 0 {
                        new_idom = p
                    } else {
                        new_idom = chk_intersect(cfg.idom, p, new_idom)
                    }
                }
                k += 1
            }
            if new_idom >= 0 && cfg.idom[r] != new_idom {
                cfg.idom[r] = new_idom
                changed = true
            }
            r += 1
        }
    }

    // 4. Build dominator tree children CSR (`dom_start`, `dom_len`, `dom_ch`)
    var dom_cnt = Vec[i64].zeroed(n)
    r = 1
    while r < n {
        let d = cfg.idom[r]
        if d >= 0 {
            dom_cnt[d] = dom_cnt[d] + 1
        }
        r += 1
    }
    var total_dom_ch: i64 = 0
    r = 0
    while r < n {
        cfg.dom_start[r] = total_dom_ch
        cfg.dom_len[r] = dom_cnt[r]
        total_dom_ch += dom_cnt[r]
        r += 1
    }
    var dom_cur = Vec[i64].zeroed(n)
    ei = 0
    while ei < total_dom_ch {
        cfg.dom_ch.push(0)
        ei += 1
    }
    r = 1
    while r < n {
        let d = cfg.idom[r]
        if d >= 0 {
            let pos = cfg.dom_start[d] + dom_cur[d]
            cfg.dom_ch[pos] = r
            dom_cur[d] = dom_cur[d] + 1
        }
        r += 1
    }

    // An iterative preorder gives constant-time dominance queries even when
    // the dominator tree is a long chain. Reuse the child counts as cursors.
    var path = Vec[i64].with_capacity(n)
    path.push(0)
    var order: i64 = 1
    while path.len() > 0 {
        let node = path[path.len() - 1]
        if dom_cur[node] == 0 {
            cfg.dom_end[node] = order
            let _ = path.pop()
        } else {
            dom_cur[node] = dom_cur[node] - 1
            let child = cfg.dom_ch[cfg.dom_start[node] + dom_cur[node]]
            cfg.dom_pre[child] = order
            order += 1
            path.push(child)
        }
    }

    if level == CFG_DOMINATORS { return cfg }

    if level == CFG_FULL {
        // 5. Compute Dominance Frontiers (Cooper-Harvey-Kennedy)
        var df_last = Vec[i64].zeroed(n)
        var df_cnt = Vec[i64].zeroed(n)
        r = 0
        while r < n {
            df_last[r] = -1
            r += 1
        }
        var df_from = Vec[i64].with_capacity(n * 2)
        var df_to = Vec[i64].with_capacity(n * 2)

        r = 0
        while r < n {
            let pl = cfg.pred_len[r]
            if pl >= 2 {
                let ps = cfg.pred_start[r]
                let idom_r = cfg.idom[r]
                var k: i64 = 0
                while k < pl {
                    var runner = cfg.preds[ps + k]
                    while runner >= 0 && runner != idom_r {
                        if df_last[runner] != r {
                            df_last[runner] = r
                            df_from.push(runner)
                            df_to.push(r)
                            df_cnt[runner] = df_cnt[runner] + 1
                        }
                        if runner == 0 { break }
                        runner = cfg.idom[runner]
                    }
                    k += 1
                }
            }
            r += 1
        }

        var total_df: i64 = 0
        r = 0
        while r < n {
            cfg.df_start[r] = total_df
            cfg.df_len[r] = df_cnt[r]
            total_df += df_cnt[r]
            r += 1
        }
        var df_cur = Vec[i64].zeroed(n)
        ei = 0
        while ei < total_df {
            cfg.df_nodes.push(0)
            ei += 1
        }
        var di: i64 = 0
        let ndf = df_from.len()
        while di < ndf {
            let u = df_from[di]
            let v = df_to[di]
            let pos = cfg.df_start[u] + df_cur[u]
            cfg.df_nodes[pos] = v
            df_cur[u] = df_cur[u] + 1
            di += 1
        }
    }

    // 6. Natural Loops & Nesting Depth
    // Back-edge u -> h iff h dominates u. All back-edges sharing header h form
    // one natural loop (prevents double-counting loops with multiple `continue`s).
    r = 0
    while r < n {
        let ss = cfg.succ_start[r]
        let sl = cfg.succ_len[r]
        var k: i64 = 0
        while k < sl {
            let h = cfg.succs[ss + k]
            if mir_dominates(cfg, h, r) {
                cfg.is_loop_hdr[h] = 1
            }
            k += 1
        }
        r += 1
    }

    var in_loop_stamp = Vec[i64].zeroed(n)
    var work = Vec[i64].with_capacity(n)
    var stamp: i64 = 0
    var h: i64 = 0
    while h < n {
        if cfg.is_loop_hdr[h] != 0 {
            stamp += 1
            work.clear()
            in_loop_stamp[h] = stamp
            cfg.loop_depth[h] = cfg.loop_depth[h] + 1
            if cfg.loop_hdr[h] < 0 || h > cfg.loop_hdr[h] {
                cfg.loop_hdr[h] = h
            }

            // Seed reverse-DFS worklist with every back-edge tail u -> h
            let ps = cfg.pred_start[h]
            let pl = cfg.pred_len[h]
            var k: i64 = 0
            while k < pl {
                let u = cfg.preds[ps + k]
                if mir_dominates(cfg, h, u) && in_loop_stamp[u] != stamp {
                    in_loop_stamp[u] = stamp
                    work.push(u)
                }
                k += 1
            }

            while work.len() > 0 {
                let cur = work.pop()
                cfg.loop_depth[cur] = cfg.loop_depth[cur] + 1
                if cfg.loop_hdr[cur] < 0 || h > cfg.loop_hdr[cur] {
                    cfg.loop_hdr[cur] = h
                }
                let cps = cfg.pred_start[cur]
                let cpl = cfg.pred_len[cur]
                var pk: i64 = 0
                while pk < cpl {
                    let p = cfg.preds[cps + pk]
                    if in_loop_stamp[p] != stamp {
                        in_loop_stamp[p] = stamp
                        work.push(p)
                    }
                    pk += 1
                }
            }
        }
        h += 1
    }

    cfg
}

/// Copies computed natural loop depths from `cfg` into `m.bb_loop_depth`.
pub fn mir_apply_loop_depths(mut m: MirMod, cfg: MirCfg) {
    var r: i64 = 0
    while r < cfg.n_rpo {
        let bb = cfg.rpo[r]
        m.bb_loop_depth[bb] = cfg.loop_depth[r]
        r += 1
    }
}

// ===========================================================================
// 8. Pruned SSA Construction (`mir_mem2reg`)
// ===========================================================================

// Materializes a canonical zero/undef constant for `ty` at the start of `entry_bb`
// (immediately after any leading `MOP_PHI`s so PHI-at-start invariants always hold).
fn mir_emit_undef_const(mut m: MirMod, entry_bb: i64, ty: i64) -> i64 {
    if ty == MT_F64 || ty == MT_F32 {
        let v = mir_new_vreg(mut m, ty)
        let iid = mir_alloc_inst(mut m, MOP_CONST_F64, ty, 0, v, -1, -1, -1, 0)
        mir_link_phi(mut m, entry_bb, iid)
        return v
    }
    if ty == MT_V128 || ty == MT_V256 {
        let sc = mir_new_vreg(mut m, MT_I64)
        let sc_iid = mir_alloc_inst(mut m, MOP_CONST_I64, MT_I64, 0, sc, -1, -1, -1, 0)
        mir_link_phi(mut m, entry_bb, sc_iid)
        let vv = mir_new_vreg(mut m, ty)
        let vsub = if ty == MT_V128 { VSUB_I64X2 } else { VSUB_I64X4 }
        let _ = mir_emit_after(mut m, sc_iid, MOP_VSPLAT, ty, vsub, vv, sc, -1, -1, 0)
        return vv
    }
    let v = mir_new_vreg(mut m, ty)
    let iid = mir_alloc_inst(mut m, MOP_CONST_I64, ty, 0, v, -1, -1, -1, 0)
    mir_link_phi(mut m, entry_bb, iid)
    v
}

// Helper: mark an alloca slot non-promotable if `v` refers to a candidate slot.
fn mem2reg_mark_escaped(vreg_to_cand: HashMap, mut cand_ok: Vec[i64], v: i64) {
    let c = vreg_to_cand.get_or(v, -1)
    if c >= 0 { cand_ok[c] = 0 }
}

// A promoted load forwards the exact stored vreg. A narrow integer memory
// access truncates on store and extends on load, even for matching width tags.
fn mem2reg_can_forward(mw: i64, ty: i64, size: i64) -> bool {
    if mw < 0 { return true } // unused slot
    if mw >= 1000 { return mir_ty_is_vec(ty) && size >= mir_ty_size(ty) }
    if size < mir_mw_bytes(mw) { return false }
    if mw == MW_I64 { return mir_ty_is_int(ty) }
    if mw == MW_F64 { return ty == MT_F64 }
    if mw == MW_F32 { return ty == MT_F32 }
    if mw == MW_V128 { return ty == MT_V128 }
    if mw == MW_V256 { return ty == MT_V256 }
    false
}

/// Promotes all non-escaping scalar, float, pointer, and SIMD `MOP_ALLOCA` slots
/// in function `fid` into minimal pruned SSA virtual registers with `MOP_PHI` nodes
/// at Iterated Dominance Frontiers and iterative Cytron et al. dominator-tree renaming.
///
/// An alloca is promotable iff every use across all live blocks of `fid` is:
///   - `MOP_LOAD` / `MOP_VLOAD` with `a == alloca_vreg` and `imm == 0`, or
///   - `MOP_STORE` / `MOP_VSTORE` with `a == alloca_vreg`, `b != alloca_vreg`, and `imm == 0`,
/// with consistent memory width/type, dominated by the alloca's block, and unused in
/// unreachable live blocks.
///
/// Returns the number of promoted allocas.
pub fn mir_mem2reg(mut m: MirMod, fid: i64) -> i64 {
    let cfg = mir_build_local_cfg(m, fid)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return 0 }
    mir_apply_loop_depths(mut m, cfg)

    // An entry back-edge has no explicit initial edge for a loop-carried PHI.
    if cfg.pred_len[0] != 0 { return 0 }

    let nvregs0 = m.vreg_ty.len()
    var vreg_to_cand = HashMap.new()

    // 1. Discover candidate `MOP_ALLOCA` instructions in reachable blocks
    var cand_iid = Vec[i64].with_capacity(32)
    var cand_rpo = Vec[i64].with_capacity(32)
    var cand_ok = Vec[i64].with_capacity(32)
    var cand_mw = Vec[i64].with_capacity(32)
    var cand_ty = Vec[i64].with_capacity(32)

    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == MOP_ALLOCA {
                let dst = m.in_dst[iid]
                if dst >= 0 && dst < nvregs0 {
                    let cid = cand_iid.len()
                    vreg_to_cand.insert(dst, cid)
                    cand_iid.push(iid)
                    cand_rpo.push(r)
                    cand_ok.push(1)
                    cand_mw.push(-1)
                    cand_ty.push(-1)
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let n_cand = cand_iid.len()
    if n_cand == 0 { return 0 }

    // 2. Escape, dominance, and width/type consistency analysis across ALL live blocks of `fid`
    var cur_bb = m.fn_bb_first[fid]
    while cur_bb >= 0 {
        if m.bb_dead[cur_bb] == 0 {
            let use_rpo = cfg.bb_to_rpo.get_or(cur_bb, -1)
            var iid = m.bb_first[cur_bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)
                let a = m.in_a[iid]
                let b = m.in_b[iid]
                let c = m.in_c[iid]

                let is_scalar_ld = op == MOP_LOAD && m.in_imm[iid] == 0
                let is_vec_ld = op == MOP_VLOAD && m.in_imm[iid] == 0
                let is_scalar_st = op == MOP_STORE && m.in_imm[iid] == 0
                let is_vec_st = op == MOP_VSTORE && m.in_imm[iid] == 0

                if is_scalar_ld || is_vec_ld {
                    if a >= 0 && a < nvregs0 {
                        let cid = vreg_to_cand.get_or(a, -1)
                        if cid >= 0 && cand_ok[cid] != 0 {
                            if use_rpo < 0 || !mir_dominates(cfg, cand_rpo[cid], use_rpo) {
                                cand_ok[cid] = 0
                            } else {
                                let mw_tag = if is_vec_ld { 1000 + m.in_sub[iid] } else { m.in_sub[iid] }
                                let ty = m.in_ty[iid]
                                if cand_mw[cid] < 0 {
                                    cand_mw[cid] = mw_tag
                                    cand_ty[cid] = ty
                                } else if cand_mw[cid] != mw_tag {
                                    cand_ok[cid] = 0
                                } else if cand_ty[cid] != ty {
                                    if !mir_ty_is_int(cand_ty[cid]) || !mir_ty_is_int(ty) {
                                        cand_ok[cid] = 0
                                    }
                                }
                            }
                        }
                    }
                } else if is_scalar_st || is_vec_st {
                    // Storing the alloca's own address into memory escapes it!
                    mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, b)
                    if a >= 0 && a < nvregs0 {
                        let cid = vreg_to_cand.get_or(a, -1)
                        if cid >= 0 && cand_ok[cid] != 0 {
                            if use_rpo < 0 || !mir_dominates(cfg, cand_rpo[cid], use_rpo) || b < 0 || b >= nvregs0 {
                                cand_ok[cid] = 0
                            } else {
                                let mw_tag = if is_vec_st { 1000 + m.in_sub[iid] } else { m.in_sub[iid] }
                                let val_ty = m.vreg_ty[b]
                                if cand_mw[cid] < 0 {
                                    cand_mw[cid] = mw_tag
                                    cand_ty[cid] = val_ty
                                } else if cand_mw[cid] != mw_tag {
                                    cand_ok[cid] = 0
                                } else if cand_ty[cid] != val_ty {
                                    if !mir_ty_is_int(cand_ty[cid]) || !mir_ty_is_int(val_ty) {
                                        cand_ok[cid] = 0
                                    }
                                }
                            }
                        }
                    }
                } else {
                    // Any other instruction referencing a candidate alloca vreg escapes it
                    if (mask & 1) != 0 { mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, a) }
                    if (mask & 2) != 0 { mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, b) }
                    if (mask & 4) != 0 { mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, c) }
                    if (mask & 8) != 0 {
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        var k: i64 = 0
                        if op == MOP_PHI {
                            while k < ln {
                                mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, m.aux_b[st + k])
                                k += 1
                            }
                        } else {
                            while k < ln {
                                mem2reg_mark_escaped(vreg_to_cand, mut cand_ok, m.aux_a[st + k])
                                k += 1
                            }
                        }
                    }
                }
                iid = m.in_next[iid]
            }
        }
        cur_bb = m.bb_fn_next[cur_bb]
    }

    // 3. Compact promotable slots (0..n_slots-1)
    var slot_alloca = Vec[i64].with_capacity(n_cand)
    var slot_rpo = Vec[i64].with_capacity(n_cand)
    var slot_ty = Vec[i64].with_capacity(n_cand)
    var vreg_to_slot = HashMap.with_capacity(n_cand)

    var ci: i64 = 0
    while ci < n_cand {
        if cand_ok[ci] != 0 && mem2reg_can_forward(cand_mw[ci], cand_ty[ci], m.in_imm[cand_iid[ci]]) {
            let sid = slot_alloca.len()
            let aiid = cand_iid[ci]
            let avreg = m.in_dst[aiid]
            let sty = if cand_ty[ci] > MT_VOID { cand_ty[ci] } else { MT_I64 }
            slot_alloca.push(aiid)
            slot_rpo.push(cand_rpo[ci])
            slot_ty.push(sty)
            vreg_to_slot.insert(avreg, sid)
        }
        ci += 1
    }

    let n_slots = slot_alloca.len()
    if n_slots == 0 { return 0 }

    // 4. Per-slot def blocks, upward-exposed uses & def-kills for pruned SSA PHI insertion
    // Group accesses by slot using CSR storage, avoiding a slots × blocks matrix.
    var acc_cnt = Vec[i64].zeroed(n_slots)
    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op == MOP_LOAD || op == MOP_VLOAD || op == MOP_STORE || op == MOP_VSTORE {
                let a = m.in_a[iid]
                if a >= 0 && a < nvregs0 {
                    let sid = vreg_to_slot.get_or(a, -1)
                    if sid >= 0 {
                        acc_cnt[sid] = acc_cnt[sid] + 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    var acc_start = Vec[i64].zeroed(n_slots)
    var total_acc: i64 = 0
    var s: i64 = 0
    while s < n_slots {
        acc_start[s] = total_acc
        total_acc += acc_cnt[s]
        s += 1
    }
    var acc_cur = Vec[i64].zeroed(n_slots)
    var acc_rpo = Vec[i64].zeroed(total_acc)
    var acc_is_store = Vec[i64].zeroed(total_acc)

    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op == MOP_LOAD || op == MOP_VLOAD || op == MOP_STORE || op == MOP_VSTORE {
                let a = m.in_a[iid]
                if a >= 0 && a < nvregs0 {
                    let sid = vreg_to_slot.get_or(a, -1)
                    if sid >= 0 {
                        let pos = acc_start[sid] + acc_cur[sid]
                        acc_rpo[pos] = r
                        acc_is_store[pos] = if op == MOP_STORE || op == MOP_VSTORE { 1 } else { 0 }
                        acc_cur[sid] = acc_cur[sid] + 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    // 5. Insert minimal pruned MOP_PHI nodes at Iterated Dominance Frontiers
    var ue_stamp = Vec[i64].zeroed(n_rpo)
    var kill_stamp = Vec[i64].zeroed(n_rpo)
    var live_in_stamp = Vec[i64].zeroed(n_rpo)
    var phi_stamp = Vec[i64].zeroed(n_rpo)
    var work_stamp = Vec[i64].zeroed(n_rpo)
    var work = Vec[i64].with_capacity(n_rpo)

    // Only PHIs are allocated during placement, so their instruction IDs
    // are contiguous even when the original function's IDs are interleaved.
    let first_new_phi = m.in_op.len()
    var new_phi_slots = Vec[i64].with_capacity(n_slots * 2)

    // Also track which slots can safely be promoted (reject if live_in escapes alloca dom region)
    var slot_active = Vec[i64].zeroed(n_slots)
    s = 0
    while s < n_slots {
        slot_active[s] = 1
        s += 1
    }

    var stamp: i64 = 0
    s = 0
    while s < n_slots {
        stamp += 1
        let a_st = acc_start[s]
        let a_ln = acc_cnt[s]
        if a_ln > 0 {
            // Compute upward-exposed uses and def-kills per block (accesses are in block-instruction order)
            var k: i64 = 0
            while k < a_ln {
                let br = acc_rpo[a_st + k]
                if acc_is_store[a_st + k] != 0 {
                    kill_stamp[br] = stamp
                } else {
                    if kill_stamp[br] != stamp {
                        ue_stamp[br] = stamp
                    }
                }
                k += 1
            }

            // Backward liveness propagation to find all blocks where slot `s` is live-in
            work.clear()
            k = 0
            while k < a_ln {
                let br = acc_rpo[a_st + k]
                if ue_stamp[br] == stamp && live_in_stamp[br] != stamp {
                    live_in_stamp[br] = stamp
                    work.push(br)
                }
                k += 1
            }
            while work.len() > 0 {
                let cur = work.pop()
                let ps = cfg.pred_start[cur]
                let pl = cfg.pred_len[cur]
                var pi: i64 = 0
                while pi < pl {
                    let p = cfg.preds[ps + pi]
                    if kill_stamp[p] != stamp && live_in_stamp[p] != stamp {
                        live_in_stamp[p] = stamp
                        work.push(p)
                    }
                    pi += 1
                }
            }

            // Seed IDF worklist with all def blocks (blocks that store to slot `s`)
            work.clear()
            k = 0
            while k < a_ln {
                if acc_is_store[a_st + k] != 0 {
                    let br = acc_rpo[a_st + k]
                    if work_stamp[br] != stamp {
                        work_stamp[br] = stamp
                        work.push(br)
                    }
                }
                k += 1
            }

            // Iterated Dominance Frontier + Pruned PHI placement
            let a_rpo = slot_rpo[s]
            var idf_blocks = Vec[i64].with_capacity(8)
            var ok_slot = true
            while work.len() > 0 {
                let b = work.pop()
                let dfs = cfg.df_start[b]
                let dfl = cfg.df_len[b]
                var di: i64 = 0
                while di < dfl {
                    let d = cfg.df_nodes[dfs + di]
                    if phi_stamp[d] != stamp {
                        phi_stamp[d] = stamp
                        if live_in_stamp[d] == stamp {
                            if d == 0 || !mir_dominates(cfg, a_rpo, d) {
                                ok_slot = false
                            } else {
                                idf_blocks.push(d)
                                if work_stamp[d] != stamp {
                                    work_stamp[d] = stamp
                                    work.push(d)
                                }
                            }
                        }
                    }
                    di += 1
                }
            }

            if !ok_slot {
                slot_active[s] = 0
                let av = m.in_dst[slot_alloca[s]]
                let _ = vreg_to_slot.remove(av)
            } else {
                var pi: i64 = 0
                let np = idf_blocks.len()
                while pi < np {
                    let d = idf_blocks[pi]
                    let d_bb = cfg.rpo[d]
                    let dst = mir_new_vreg(mut m, slot_ty[s])
                    let phi_iid = mir_alloc_inst(mut m, MOP_PHI, slot_ty[s], 0, dst, -1, -1, -1, 0)
                    let ps = cfg.pred_start[d]
                    let pl = cfg.pred_len[d]
                    let aux_st = m.aux_a.len()
                    var pk: i64 = 0
                    while pk < pl {
                        m.aux_a.push(cfg.rpo[cfg.preds[ps + pk]])
                        m.aux_b.push(-1)
                        pk += 1
                    }
                    m.in_aux_start[phi_iid] = aux_st
                    m.in_aux_len[phi_iid] = pl
                    mir_link_phi(mut m, d_bb, phi_iid)
                    new_phi_slots.push(s)
                    pi += 1
                }
            }
        }
        s += 1
    }

    let end_new_phi = m.in_op.len()

    // 6. Iterative Cytron et al. Dominator-Tree SSA Renaming
    let entry_bb = cfg.rpo[0]
    var cur_def = Vec[i64].zeroed(n_slots)
    var undef_vreg = Vec[i64].zeroed(n_slots)
    s = 0
    while s < n_slots {
        cur_def[s] = -1
        undef_vreg[s] = -1
        s += 1
    }

    // Each store resolves prior loads in dominator order. PHIs have fresh
    // destinations, so every remap points directly at a surviving definition.
    var vreg_remap = HashMap.with_capacity(total_acc)

    var undo_slot = Vec[i64].with_capacity(n_slots * 4)
    var undo_prev = Vec[i64].with_capacity(n_slots * 4)

    // Explicit dominator-tree DFS stack: (node_rpo, next_child_idx, undo_mark)
    var dfs_node = Vec[i64].with_capacity(n_rpo)
    var dfs_ch = Vec[i64].with_capacity(n_rpo)
    var dfs_mark = Vec[i64].with_capacity(n_rpo)
    var dfs_entered = Vec[i64].with_capacity(n_rpo)

    dfs_node.push(0)
    dfs_ch.push(0)
    dfs_mark.push(0)
    dfs_entered.push(0)

    while dfs_node.len() > 0 {
        let top = dfs_node.len() - 1
        let r_node = dfs_node[top]

        if dfs_entered[top] == 0 {
            dfs_entered[top] = 1
            dfs_mark[top] = undo_slot.len()
            let bb = cfg.rpo[r_node]

            // 6a. Process all instructions in `bb`
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]

                if op == MOP_PHI && iid >= first_new_phi && iid < end_new_phi {
                    let sid = new_phi_slots[iid - first_new_phi]
                    undo_slot.push(sid)
                    undo_prev.push(cur_def[sid])
                    cur_def[sid] = m.in_dst[iid]
                } else if (op == MOP_LOAD || op == MOP_VLOAD) && m.in_imm[iid] == 0 {
                    let a = m.in_a[iid]
                    let sid = vreg_to_slot.get_or(a, -1)
                    if sid >= 0 {
                        var val = cur_def[sid]
                        if val < 0 {
                            if undef_vreg[sid] < 0 {
                                undef_vreg[sid] = mir_emit_undef_const(mut m, entry_bb, slot_ty[sid])
                            }
                            val = undef_vreg[sid]
                        }
                        let dst = m.in_dst[iid]
                        if dst >= 0 { vreg_remap.insert(dst, val) }
                        mir_remove_inst(mut m, iid)
                    }
                } else if (op == MOP_STORE || op == MOP_VSTORE) && m.in_imm[iid] == 0 {
                    let a = m.in_a[iid]
                    let sid = vreg_to_slot.get_or(a, -1)
                    if sid >= 0 {
                        let stored = vreg_remap.get_or(m.in_b[iid], m.in_b[iid])
                        undo_slot.push(sid)
                        undo_prev.push(cur_def[sid])
                        cur_def[sid] = stored
                        mir_remove_inst(mut m, iid)
                    }
                }
                iid = nxt
            }

            // 6b. Fill newly-inserted PHI incoming operands in all CFG successors of `r_node`
            let ss = cfg.succ_start[r_node]
            let sl = cfg.succ_len[r_node]
            var sk: i64 = 0
            while sk < sl {
                let succ_r = cfg.succs[ss + sk]
                let succ_bb = cfg.rpo[succ_r]
                var piid = m.bb_first[succ_bb]
                while piid >= 0 && m.in_op[piid] == MOP_PHI {
                    if piid >= first_new_phi && piid < end_new_phi {
                        let sid = new_phi_slots[piid - first_new_phi]
                        var val = cur_def[sid]
                        if val < 0 {
                            if undef_vreg[sid] < 0 {
                                undef_vreg[sid] = mir_emit_undef_const(mut m, entry_bb, slot_ty[sid])
                            }
                            val = undef_vreg[sid]
                        }
                        let ast = m.in_aux_start[piid]
                        let aln = m.in_aux_len[piid]
                        var ak: i64 = 0
                        while ak < aln {
                            if m.aux_a[ast + ak] == bb {
                                m.aux_b[ast + ak] = val
                            }
                            ak += 1
                        }
                    }
                    piid = m.in_next[piid]
                }
                sk += 1
            }
        }

        // 6c. Descend to next dominator-tree child, or pop and unwind undo stack
        let ci_idx = dfs_ch[top]
        let dlen = cfg.dom_len[r_node]
        if ci_idx < dlen {
            dfs_ch[top] = ci_idx + 1
            let child_r = cfg.dom_ch[cfg.dom_start[r_node] + ci_idx]
            dfs_node.push(child_r)
            dfs_ch.push(0)
            dfs_mark.push(0)
            dfs_entered.push(0)
        } else {
            let mark = dfs_mark[top]
            while undo_slot.len() > mark {
                let sk = undo_slot.pop()
                let pv = undo_prev.pop()
                cur_def[sk] = pv
            }
            let _ = dfs_node.pop()
            let _ = dfs_ch.pop()
            let _ = dfs_mark.pop()
            let _ = dfs_entered.pop()
        }
    }

    // 7. Remove promoted `MOP_ALLOCA` instructions & count promoted slots
    var promoted: i64 = 0
    s = 0
    while s < n_slots {
        if slot_active[s] != 0 {
            mir_remove_inst(mut m, slot_alloca[s])
            promoted += 1
        }
        s += 1
    }

    // 8. Rewrite all remapped load vregs across all live instructions of `fid`
    if vreg_remap.is_empty() { return promoted }
    cur_bb = m.fn_bb_first[fid]
    while cur_bb >= 0 {
        if m.bb_dead[cur_bb] == 0 {
            var iid = m.bb_first[cur_bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)
                if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                    m.in_a[iid] = vreg_remap.get_or(m.in_a[iid], m.in_a[iid])
                }
                if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                    m.in_b[iid] = vreg_remap.get_or(m.in_b[iid], m.in_b[iid])
                }
                if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                    m.in_c[iid] = vreg_remap.get_or(m.in_c[iid], m.in_c[iid])
                }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    if op == MOP_PHI {
                        while k < ln {
                            if m.aux_b[st + k] >= 0 {
                                m.aux_b[st + k] = vreg_remap.get_or(m.aux_b[st + k], m.aux_b[st + k])
                            }
                            k += 1
                        }
                    } else {
                        while k < ln {
                            if m.aux_a[st + k] >= 0 {
                                m.aux_a[st + k] = vreg_remap.get_or(m.aux_a[st + k], m.aux_a[st + k])
                            }
                            k += 1
                        }
                    }
                }
                iid = m.in_next[iid]
            }
        }
        cur_bb = m.bb_fn_next[cur_bb]
    }

    promoted
}

// ===========================================================================
// 9. SSA & Structural Verifier (`mir_verify`)
// ===========================================================================

fn mir_verr(fname: str, bb: i64, iid: i64, msg: str) -> str {
    var sb = StringBuilder.with_capacity(96)
    sb.push_str("fn @")
    sb.push_str(fname)
    if bb >= 0 {
        sb.push_str(" bb")
        sb.push_i64(bb)
    }
    if iid >= 0 {
        sb.push_str(" inst#")
        sb.push_i64(iid)
    }
    sb.push_str(": ")
    sb.push_str(msg)
    sb.finish()
}

fn mir_verify_vreg_use(
    m: MirMod,
    cfg: MirCfg,
    inst_ord: Vec[i64],
    fname: str,
    fid: i64,
    use_bb: i64,
    use_iid: i64,
    v: i64
) -> str {
    if v < 0 || v >= m.vreg_ty.len() {
        return mir_verr(fname, use_bb, use_iid, str.concat("out-of-range vreg %", str.from_i64(v)))
    }
    let def_iid = m.vreg_def[v]
    if def_iid < 0 || def_iid >= m.in_op.len() || m.in_dead[def_iid] != 0 || m.in_dst[def_iid] != v {
        return mir_verr(fname, use_bb, use_iid, str.concat("use of undefined vreg %", str.from_i64(v)))
    }
    let def_bb = m.in_bb[def_iid]
    if def_bb < 0 || def_bb >= m.bb_fn.len() || m.bb_dead[def_bb] != 0 || m.bb_fn[def_bb] != fid {
        return mir_verr(fname, use_bb, use_iid, str.concat("vreg %", str.concat(str.from_i64(v), " defined outside function")))
    }
    let def_rpo = cfg.bb_to_rpo.get_or(def_bb, -1)
    let use_rpo = cfg.bb_to_rpo.get_or(use_bb, -1)
    if def_rpo < 0 {
        return mir_verr(fname, use_bb, use_iid, str.concat("vreg %", str.concat(str.from_i64(v), " defined in unreachable block")))
    }
    if def_bb == use_bb {
        if inst_ord[def_iid] >= inst_ord[use_iid] {
            return mir_verr(fname, use_bb, use_iid, str.concat("vreg %", str.concat(str.from_i64(v), " used before definition in same block")))
        }
    } else if !mir_dominates(cfg, def_rpo, use_rpo) {
        return mir_verr(fname, use_bb, use_iid, str.concat("vreg %", str.concat(str.from_i64(v), " def does not dominate use")))
    }
    ""
}

/// Verifies structural and SSA invariants of the entire MIR module:
///   - Acyclic, consistent doubly-linked BB lists per function and instruction lists per BB
///   - Every live block is non-empty and ends in a single terminator with valid targets
///   - Every `MOP_PHI` is grouped at the very beginning of its block and matches reachable predecessors
///   - Every vreg has a single live definition that strictly dominates every use
///   - All call/extern/rodata/global references are in bounds
///
/// Returns `""` on success, or a descriptive error message on the first violation.
pub fn mir_verify(m: MirMod) -> str {
    let n_fns = m.fn_names.len()
    let n_bbs = m.bb_first.len()
    let n_insts = m.in_op.len()
    let n_vregs = m.vreg_ty.len()

    var inst_ord = Vec[i64].zeroed(n_insts)
    var phi_seen = Vec[i64].zeroed(n_bbs)
    var seen_def = Vec[i64].zeroed(n_vregs)
    var vi: i64 = 0
    while vi < n_vregs {
        seen_def[vi] = -1
        vi += 1
    }

    var fid: i64 = 0
    while fid < n_fns {
        let fname = m.fn_names.get(fid)

        // 1. Verify function BB intrusive linked list (no cycles, consistent prev/next/last)
        var bb = m.fn_bb_first[fid]
        var prev_bb: i64 = -1
        var bb_steps: i64 = 0
        while bb >= 0 {
            bb_steps += 1
            if bb_steps > n_bbs {
                return mir_verr(fname, bb, -1, "cycle detected in function basic block list")
            }
            if bb >= n_bbs {
                return mir_verr(fname, bb, -1, "basic block ID out of range")
            }
            if m.bb_fn[bb] != fid {
                return mir_verr(fname, bb, -1, "basic block belongs to wrong function")
            }
            if m.bb_fn_prev[bb] != prev_bb {
                return mir_verr(fname, bb, -1, "broken bb_fn_prev back-link")
            }
            prev_bb = bb
            bb = m.bb_fn_next[bb]
        }
        if prev_bb != m.fn_bb_last[fid] {
            return mir_verr(fname, prev_bb, -1, "fn_bb_last mismatch")
        }

        let entry = m.fn_entry_bb[fid]
        if entry >= 0 {
            if entry >= n_bbs || m.bb_fn[entry] != fid || m.bb_dead[entry] != 0 {
                return mir_verr(fname, entry, -1, "invalid or dead entry block")
            }
        }

        // 2. Verify every live block's instruction linked list, PHIs, terminators, and single-def SSA
        bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 {
                var iid = m.bb_first[bb]
                if iid < 0 {
                    if m.bb_last[bb] != -1 {
                        return mir_verr(fname, bb, -1, "empty block has non-empty bb_last")
                    }
                    return mir_verr(fname, bb, -1, "live block is empty (missing terminator)")
                }

                var prev_iid: i64 = -1
                var steps: i64 = 0
                var saw_non_phi = false
                var saw_term = false

                while iid >= 0 {
                    steps += 1
                    if steps > n_insts {
                        return mir_verr(fname, bb, iid, "cycle detected in block instruction list")
                    }
                    if iid >= n_insts {
                        return mir_verr(fname, bb, iid, "instruction ID out of range")
                    }
                    if m.in_dead[iid] != 0 {
                        return mir_verr(fname, bb, iid, "dead instruction still linked in block")
                    }
                    if m.in_bb[iid] != bb {
                        return mir_verr(fname, bb, iid, "instruction in_bb mismatch")
                    }
                    if m.in_prev[iid] != prev_iid {
                        return mir_verr(fname, bb, iid, "broken in_prev back-link")
                    }
                    if saw_term {
                        return mir_verr(fname, bb, iid, "instruction appears after block terminator")
                    }

                    inst_ord[iid] = steps
                    let op = m.in_op[iid]
                    if op == MOP_BLACK_BOX && (m.in_ty[iid] != MT_I64 || m.in_dst[iid] < 0 ||
                       m.in_a[iid] < 0 || m.in_a[iid] >= n_vregs || !mir_ty_is_int(m.vreg_ty[m.in_a[iid]]) ||
                       m.in_b[iid] >= 0 || m.in_c[iid] >= 0) {
                        return mir_verr(fname, bb, iid, "black_box requires one integer operand and an i64 result")
                    }
                    if op == MOP_VINSERT || op == MOP_VEXTRACT {
                        let lane = m.in_imm[iid]
                        if lane < 0 || lane >= mir_vsub_lane_count(m.in_sub[iid]) {
                            return mir_verr(fname, bb, iid, "SIMD lane index out of bounds")
                        }
                    }
                    if op == MOP_SET_THREAD_PTR && (m.in_ty[iid] != MT_VOID || m.in_dst[iid] >= 0 ||
                       m.in_a[iid] < 0 || m.in_b[iid] >= 0 || m.in_c[iid] >= 0) {
                        return mir_verr(fname, bb, iid, "set_thread_ptr requires one address and no result")
                    }
                    if op == MOP_THREAD_PTR && (m.in_ty[iid] != MT_PTR || m.in_dst[iid] < 0 ||
                       m.in_a[iid] >= 0 || m.in_b[iid] >= 0 || m.in_c[iid] >= 0) {
                        return mir_verr(fname, bb, iid, "thread_ptr requires a pointer result and no input operands")
                    }
                    if op == MOP_PHI {
                        if saw_non_phi {
                            return mir_verr(fname, bb, iid, "phi instruction not at start of block")
                        }
                    } else {
                        saw_non_phi = true
                    }

                    if mir_is_terminator(op) {
                        saw_term = true
                        // Check branch target blocks are valid live blocks in `fid`
                        if op == MOP_JMP {
                            let tgt = m.in_imm[iid]
                            if tgt < 0 || tgt >= n_bbs || m.bb_dead[tgt] != 0 || m.bb_fn[tgt] != fid {
                                return mir_verr(fname, bb, iid, "jmp target block invalid")
                            }
                        } else if op == MOP_BR {
                            let tbb = m.in_b[iid]
                            let fbb = m.in_c[iid]
                            if tbb < 0 || tbb >= n_bbs || m.bb_dead[tbb] != 0 || m.bb_fn[tbb] != fid {
                                return mir_verr(fname, bb, iid, "br true target block invalid")
                            }
                            if fbb < 0 || fbb >= n_bbs || m.bb_dead[fbb] != 0 || m.bb_fn[fbb] != fid {
                                return mir_verr(fname, bb, iid, "br false target block invalid")
                            }
                        } else if op == MOP_BR_ICMP {
                            let tbb = mir_unpack_true_bb(m.in_imm[iid])
                            let fbb = mir_unpack_false_bb(m.in_imm[iid])
                            if tbb < 0 || tbb >= n_bbs || m.bb_dead[tbb] != 0 || m.bb_fn[tbb] != fid {
                                return mir_verr(fname, bb, iid, "br_icmp true target block invalid")
                            }
                            if fbb < 0 || fbb >= n_bbs || m.bb_dead[fbb] != 0 || m.bb_fn[fbb] != fid {
                                return mir_verr(fname, bb, iid, "br_icmp false target block invalid")
                            }
                        }
                    }

                    // Reject corrupt auxiliary ranges before indexing either pool.
                    if (mir_op_vreg_mask(op) & 8) != 0 {
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        if st < 0 || ln < 0 || st > m.aux_a.len() || ln > m.aux_a.len() - st ||
                           (op == MOP_PHI && (st > m.aux_b.len() || ln > m.aux_b.len() - st))
                        {
                            return mir_verr(fname, bb, iid, "auxiliary operand range out of bounds")
                        }
                        if op == MOP_SYSCALL && (ln > 6 || (m.in_sub[iid] == 1 && ln != 6)) {
                            return mir_verr(fname, bb, iid, "invalid syscall argument count")
                        }
                    }

                    // Check constant/call symbol table references
                    if op == MOP_TRAP && (m.in_imm[iid] < -1 || m.in_imm[iid] >= m.ro_offs.len()) {
                        return mir_verr(fname, bb, iid, "trap ro_id out of range")
                    }
                    if op == MOP_CONST_STR && (m.in_imm[iid] < 0 || m.in_imm[iid] >= m.ro_offs.len()) {
                        return mir_verr(fname, bb, iid, "const_str ro_id out of range")
                    }
                    if op == MOP_CONST_GLOBAL && (m.in_imm[iid] < 0 || m.in_imm[iid] >= m.glob_names.len()) {
                        return mir_verr(fname, bb, iid, "const_global glob_id out of range")
                    }
                    if (op == MOP_CONST_FN || op == MOP_CALL || op == MOP_TAILCALL) &&
                       (m.in_imm[iid] < 0 || m.in_imm[iid] >= n_fns)
                    {
                        return mir_verr(fname, bb, iid, "function ID out of range")
                    }
                    if op == MOP_CALL_EXT && (m.in_imm[iid] < 0 || m.in_imm[iid] >= m.ext_syms.len()) {
                        return mir_verr(fname, bb, iid, "ext_sym_id out of range")
                    }

                    // Check single static assignment definition
                    let dst = m.in_dst[iid]
                    if dst >= 0 {
                        if dst >= n_vregs {
                            return mir_verr(fname, bb, iid, "dst vreg out of range")
                        }
                        if op == MOP_THREAD_PTR && m.vreg_ty[dst] != MT_PTR {
                            return mir_verr(fname, bb, iid, "thread_ptr destination must be a pointer")
                        }
                        if seen_def[dst] >= 0 {
                            return mir_verr(fname, bb, iid, str.concat("vreg %", str.concat(str.from_i64(dst), " defined more than once")))
                        }
                        if m.vreg_def[dst] != iid {
                            return mir_verr(fname, bb, iid, str.concat("vreg_def mismatch for %", str.from_i64(dst)))
                        }
                        seen_def[dst] = iid
                    }

                    prev_iid = iid
                    iid = m.in_next[iid]
                }

                if prev_iid != m.bb_last[bb] {
                    return mir_verr(fname, bb, prev_iid, "bb_last mismatch")
                }
                if !saw_term {
                    return mir_verr(fname, bb, prev_iid, "block does not end in a terminator")
                }
            }
            bb = m.bb_fn_next[bb]
        }

        // 3. Build CFG and verify SSA dominance and PHI predecessor completeness on reachable blocks
        if entry >= 0 {
            let cfg = mir_analyze_cfg(m, fid, CFG_DOMINATORS)
            var r: i64 = 0
            while r < cfg.n_rpo {
                let rbb = cfg.rpo[r]
                var iid = m.bb_first[rbb]
                while iid >= 0 {
                    let op = m.in_op[iid]
                    let mask = mir_op_vreg_mask(op)

                    if op == MOP_PHI {
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        let ps = cfg.pred_start[r]
                        let pl = cfg.pred_len[r]

                        if pl == 0 {
                            return mir_verr(fname, rbb, iid, "phi has no reachable predecessor")
                        }
                        // Mark incoming IDs with the instruction's unique stamp. This
                        // avoids rescanning all operands for every predecessor.
                        let stamp = iid + 1
                        // Verify every incoming (pred_bb, val) pair in the PHI and check duplicates
                        var k: i64 = 0
                        while k < ln {
                            let pred_bb = m.aux_a[st + k]
                            let val = m.aux_b[st + k]
                            if pred_bb < 0 || pred_bb >= n_bbs || m.bb_fn[pred_bb] != fid {
                                return mir_verr(fname, rbb, iid, "phi incoming block invalid")
                            }
                            if phi_seen[pred_bb] == stamp {
                                return mir_verr(fname, rbb, iid, str.concat("phi has duplicate incoming bb", str.from_i64(pred_bb)))
                            }
                            phi_seen[pred_bb] = stamp
                            let pred_r = cfg.bb_to_rpo.get_or(pred_bb, -1)
                            if pred_r >= 0 {
                                if mir_bb_succ_at(m, pred_bb, 0) != rbb && mir_bb_succ_at(m, pred_bb, 1) != rbb {
                                    return mir_verr(fname, rbb, iid, str.concat("phi incoming bb", str.concat(str.from_i64(pred_bb), " is not a predecessor")))
                                }
                                if val < 0 || val >= n_vregs {
                                    return mir_verr(fname, rbb, iid, "phi incoming vreg out of range")
                                }
                                let def_iid = m.vreg_def[val]
                                if def_iid < 0 || def_iid >= n_insts || m.in_dead[def_iid] != 0 || m.in_dst[def_iid] != val {
                                    return mir_verr(fname, rbb, iid, str.concat("phi uses undefined vreg %", str.from_i64(val)))
                                }
                                let def_bb = m.in_bb[def_iid]
                                let def_r = cfg.bb_to_rpo.get_or(def_bb, -1)
                                if def_r < 0 || !mir_dominates(cfg, def_r, pred_r) {
                                    return mir_verr(fname, rbb, iid, str.concat("phi incoming vreg %", str.concat(str.from_i64(val), " does not dominate predecessor")))
                                }
                            }
                            k += 1
                        }
                        var pi: i64 = 0
                        while pi < pl {
                            let pred_bb = cfg.rpo[cfg.preds[ps + pi]]
                            if phi_seen[pred_bb] != stamp {
                                return mir_verr(fname, rbb, iid, str.concat("phi missing incoming edge from bb", str.from_i64(pred_bb)))
                            }
                            pi += 1
                        }
                    } else {
                        if (mask & 1) != 0 {
                            let a = m.in_a[iid]
                            // MOP_RET and optional-a ops allow a == -1
                            if a >= 0 || (op != MOP_RET && op != MOP_SYSCALL) {
                                if a >= 0 {
                                    let err = mir_verify_vreg_use(m, cfg, inst_ord, fname, fid, rbb, iid, a)
                                    if str.len(err) > 0 { return err }
                                } else {
                                    return mir_verr(fname, rbb, iid, "missing required operand a")
                                }
                            }
                        }
                        if (mask & 2) != 0 {
                            let b = m.in_b[iid]
                            if b >= 0 {
                                let err = mir_verify_vreg_use(m, cfg, inst_ord, fname, fid, rbb, iid, b)
                                if str.len(err) > 0 { return err }
                            } else if op != MOP_LEA && op != MOP_VSHUF && op != MOP_CPUID {
                                return mir_verr(fname, rbb, iid, "missing required operand b")
                            }
                        }
                        if (mask & 4) != 0 {
                            let c = m.in_c[iid]
                            if c >= 0 {
                                let err = mir_verify_vreg_use(m, cfg, inst_ord, fname, fid, rbb, iid, c)
                                if str.len(err) > 0 { return err }
                            } else if op != MOP_SHA256RNDS2 && op != MOP_CPUID {
                                return mir_verr(fname, rbb, iid, "missing required operand c")
                            }
                        }
                        if (mask & 8) != 0 {
                            let st = m.in_aux_start[iid]
                            let ln = m.in_aux_len[iid]
                            var k: i64 = 0
                            while k < ln {
                                let arg_v = m.aux_a[st + k]
                                let err = mir_verify_vreg_use(m, cfg, inst_ord, fname, fid, rbb, iid, arg_v)
                                if str.len(err) > 0 { return err }
                                k += 1
                            }
                        }
                    }
                    iid = m.in_next[iid]
                }
                r += 1
            }
        }

        fid += 1
    }

    ""
}

// ===========================================================================
// 10. Deterministic Textual Pretty-Printer (`mir_dump` / `mir_dump_fn`)
// ===========================================================================

fn sb_push_hex_nibble(mut sb: StringBuilder, n: i64) {
    let d = n & 15
    if d < 10 {
        sb.push_byte(48 + d)
    } else {
        sb.push_byte(87 + d)
    }
}

fn sb_push_escaped_ro(mut sb: StringBuilder, rodata: Bytes, off: i64, len: i64) {
    sb.push_byte(34) // '"'
    var i: i64 = 0
    while i < len {
        let ch = rodata[off + i]
        if ch == 10 {
            sb.push_str("\\n")
        } else if ch == 13 {
            sb.push_str("\\r")
        } else if ch == 9 {
            sb.push_str("\\t")
        } else if ch == 34 {
            sb.push_str("\\\"")
        } else if ch == 92 {
            sb.push_str("\\\\")
        } else if ch >= 32 && ch <= 126 {
            sb.push_byte(ch)
        } else {
            sb.push_str("\\x")
            sb_push_hex_nibble(mut sb, ch >> 4)
            sb_push_hex_nibble(mut sb, ch)
        }
        i += 1
    }
    sb.push_byte(34) // '"'
}

fn sb_push_vreg(mut sb: StringBuilder, v: i64) {
    sb.push_byte(37) // '%'
    sb.push_i64(v)
}

fn sb_push_bb(mut sb: StringBuilder, bb: i64) {
    sb.push_str("bb")
    sb.push_i64(bb)
}

fn sb_push_call_args(mut sb: StringBuilder, m: MirMod, iid: i64) {
    sb.push_byte(40) // '('
    let st = m.in_aux_start[iid]
    let ln = m.in_aux_len[iid]
    var k: i64 = 0
    while k < ln {
        if k > 0 { sb.push_str(", ") }
        sb_push_vreg(mut sb, m.aux_a[st + k])
        k += 1
    }
    sb.push_byte(41) // ')'
}

fn mir_dump_inst_into(mut sb: StringBuilder, m: MirMod, iid: i64) {
    let op = m.in_op[iid]
    let ty = m.in_ty[iid]
    let sub = m.in_sub[iid]
    let dst = m.in_dst[iid]
    let a = m.in_a[iid]
    let b = m.in_b[iid]
    let c = m.in_c[iid]
    let imm = m.in_imm[iid]

    sb.push_str("  ")
    if dst >= 0 {
        sb_push_vreg(mut sb, dst)
        sb.push_byte(58) // ':'
        sb.push_str(mir_ty_name(ty))
        sb.push_str(" = ")
    }
    sb.push_str(mir_op_name(op))

    if op == MOP_CONST_I64 || op == MOP_ARG {
        sb.push_byte(32)
        sb.push_i64(imm)
    } else if op == MOP_CONST_F64 {
        sb.push_byte(32)
        sb.push_f64(math.f64_from_bits(imm))
    } else if op == MOP_CONST_STR {
        sb.push_str(" ro")
        sb.push_i64(imm)
    } else if op == MOP_CONST_GLOBAL {
        sb.push_str(" @")
        if imm >= 0 && imm < m.glob_names.len() {
            sb.push_str(m.glob_names.get(imm))
        } else {
            sb.push_i64(imm)
        }
    } else if op == MOP_CONST_FN {
        sb.push_str(" @")
        if imm >= 0 && imm < m.fn_names.len() {
            sb.push_str(m.fn_names.get(imm))
        } else {
            sb.push_i64(imm)
        }
    } else if op == MOP_ALLOCA {
        sb.push_str(" size=")
        sb.push_i64(imm)
        sb.push_str(", align=")
        sb.push_i64(sub)
    } else if op == MOP_PHI {
        sb.push_str(" [")
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var k: i64 = 0
        while k < ln {
            if k > 0 { sb.push_str(", ") }
            sb_push_bb(mut sb, m.aux_a[st + k])
            sb.push_str(": ")
            sb_push_vreg(mut sb, m.aux_b[st + k])
            k += 1
        }
        sb.push_byte(93) // ']'
    } else if op == MOP_ICMP || op == MOP_FCMP {
        sb.push_byte(32)
        sb.push_str(mir_cc_name(sub))
        sb.push_byte(32)
        sb_push_vreg(mut sb, a)
        sb.push_str(", ")
        sb_push_vreg(mut sb, b)
    } else if op == MOP_LOAD {
        sb.push_byte(46) // '.'
        sb.push_str(mir_mw_name(sub))
        sb.push_str(" [")
        sb_push_vreg(mut sb, a)
        if imm != 0 {
            if imm > 0 { sb.push_byte(43) }
            sb.push_i64(imm)
        }
        sb.push_byte(93)
    } else if op == MOP_STORE {
        sb.push_byte(46)
        sb.push_str(mir_mw_name(sub))
        sb.push_str(" [")
        sb_push_vreg(mut sb, a)
        if imm != 0 {
            if imm > 0 { sb.push_byte(43) }
            sb.push_i64(imm)
        }
        sb.push_str("], ")
        sb_push_vreg(mut sb, b)
    } else if op == MOP_LOAD_IDX {
        sb.push_byte(46)
        sb.push_str(mir_mw_name(sub))
        sb.push_str(" [")
        sb_push_vreg(mut sb, a)
        sb.push_str(" + ")
        sb_push_vreg(mut sb, b)
        sb.push_byte(42) // '*'
        sb.push_i64(c)
        if imm != 0 {
            if imm > 0 { sb.push_byte(43) }
            sb.push_i64(imm)
        }
        sb.push_byte(93)
    } else if op == MOP_STORE_IDX {
        let mw = mir_unpack_store_idx_mw(sub)
        let sc = mir_unpack_store_idx_scale(sub)
        sb.push_byte(46)
        sb.push_str(mir_mw_name(mw))
        sb.push_str(" [")
        sb_push_vreg(mut sb, a)
        sb.push_str(" + ")
        sb_push_vreg(mut sb, b)
        sb.push_byte(42)
        sb.push_i64(sc)
        if imm != 0 {
            if imm > 0 { sb.push_byte(43) }
            sb.push_i64(imm)
        }
        sb.push_str("], ")
        sb_push_vreg(mut sb, c)
    } else if op == MOP_LEA {
        sb.push_str(" [")
        sb_push_vreg(mut sb, a)
        if b >= 0 {
            sb.push_str(" + ")
            sb_push_vreg(mut sb, b)
            sb.push_byte(42)
            sb.push_i64(c)
        }
        if imm != 0 {
            if imm > 0 { sb.push_byte(43) }
            sb.push_i64(imm)
        }
        sb.push_byte(93)
    } else if op == MOP_JMP {
        sb.push_byte(32)
        sb_push_bb(mut sb, imm)
    } else if op == MOP_BR {
        if sub == MH_LIKELY { sb.push_str(".likely") }
        if sub == MH_UNLIKELY { sb.push_str(".unlikely") }
        if sub == MH_ASSUME { sb.push_str(".assume") }
        sb.push_byte(32)
        sb_push_vreg(mut sb, a)
        sb.push_str(", ")
        sb_push_bb(mut sb, b)
        sb.push_str(", ")
        sb_push_bb(mut sb, c)
    } else if op == MOP_BR_ICMP {
        if c == MH_LIKELY { sb.push_str(".likely") }
        if c == MH_UNLIKELY { sb.push_str(".unlikely") }
        sb.push_byte(32)
        sb.push_str(mir_cc_name(sub))
        sb.push_byte(32)
        sb_push_vreg(mut sb, a)
        sb.push_str(", ")
        sb_push_vreg(mut sb, b)
        sb.push_str(", ")
        sb_push_bb(mut sb, mir_unpack_true_bb(imm))
        sb.push_str(", ")
        sb_push_bb(mut sb, mir_unpack_false_bb(imm))
    } else if op == MOP_RET {
        if a >= 0 {
            sb.push_byte(32)
            sb_push_vreg(mut sb, a)
        }
    } else if op == MOP_CALL || op == MOP_TAILCALL {
        sb.push_str(" @")
        if imm >= 0 && imm < m.fn_names.len() {
            sb.push_str(m.fn_names.get(imm))
        } else {
            sb.push_i64(imm)
        }
        sb_push_call_args(mut sb, m, iid)
    } else if op == MOP_CALL_EXT {
        sb.push_str(" @")
        if imm >= 0 && imm < m.ext_syms.len() {
            sb.push_str(m.ext_syms.get(imm))
        } else {
            sb.push_i64(imm)
        }
        sb_push_call_args(mut sb, m, iid)
    } else if op == MOP_CALL_IND || op == MOP_TAILCALL_IND {
        sb.push_byte(32)
        sb_push_vreg(mut sb, a)
        sb_push_call_args(mut sb, m, iid)
    } else if op == MOP_SYSCALL {
        if sub == 1 { sb.push_str(".clone") }
        sb.push_byte(32)
        if a >= 0 {
            sb_push_vreg(mut sb, a)
        } else {
            sb.push_i64(imm)
        }
        sb_push_call_args(mut sb, m, iid)
    } else if op == MOP_TRAP {
        if imm >= 0 {
            sb.push_str(" ro")
            sb.push_i64(imm)
        }
    } else if op >= MOP_VSPLAT && op <= MOP_VSHL {
        sb.push_byte(46)
        sb.push_str(mir_vsub_name(sub))
        if op == MOP_VLOAD {
            sb.push_str(" [")
            sb_push_vreg(mut sb, a)
            if imm != 0 {
                if imm > 0 { sb.push_byte(43) }
                sb.push_i64(imm)
            }
            sb.push_byte(93)
        } else if op == MOP_VSTORE {
            sb.push_str(" [")
            sb_push_vreg(mut sb, a)
            if imm != 0 {
                if imm > 0 { sb.push_byte(43) }
                sb.push_i64(imm)
            }
            sb.push_str("], ")
            sb_push_vreg(mut sb, b)
        } else {
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && a >= 0 {
                sb.push_byte(32)
                sb_push_vreg(mut sb, a)
            }
            if (mask & 2) != 0 && b >= 0 {
                sb.push_str(", ")
                sb_push_vreg(mut sb, b)
            }
            if (mask & 4) != 0 && c >= 0 {
                sb.push_str(", ")
                sb_push_vreg(mut sb, c)
            }
            if imm != 0 || op == MOP_VWIDEN || op == MOP_VEXTRACT || op == MOP_VINSERT ||
               op == MOP_VSHUF || op == MOP_VREDUCE || op == MOP_VCMP {
                sb.push_str(", imm=")
                sb.push_i64(imm)
            }
        }
    } else {
        let mask = mir_op_vreg_mask(op)
        var first_op = true
        if (mask & 1) != 0 && a >= 0 {
            sb.push_byte(32)
            sb_push_vreg(mut sb, a)
            first_op = false
        }
        if (mask & 2) != 0 && b >= 0 {
            if first_op { sb.push_byte(32) } else { sb.push_str(", ") }
            sb_push_vreg(mut sb, b)
            first_op = false
        }
        if (mask & 4) != 0 && c >= 0 {
            if first_op { sb.push_byte(32) } else { sb.push_str(", ") }
            sb_push_vreg(mut sb, c)
            first_op = false
        }
        if (op == MOP_PREFETCH || op == MOP_FENCE || op == MOP_ATOMIC_LOAD || op == MOP_ATOMIC_STORE) && sub != 0 {
            sb.push_str(" sub=")
            sb.push_i64(sub)
        }
        if (op == MOP_AESKEYGEN || op == MOP_PCLMUL) && imm != 0 {
            sb.push_str(", imm=")
            sb.push_i64(imm)
        }
    }
    sb.push_byte(10) // '\n'
}

fn sb_push_fn_flags(mut sb: StringBuilder, flags: i64) {
    if flags == 0 { return }
    sb.push_str(" [")
    var any = false
    if (flags & MF_INLINE) != 0 { sb.push_str("inline"); any = true }
    if (flags & MF_NOINLINE) != 0 { if any { sb.push_str(", ") }; sb.push_str("noinline"); any = true }
    if (flags & MF_HOT) != 0 { if any { sb.push_str(", ") }; sb.push_str("hot"); any = true }
    if (flags & MF_COLD) != 0 { if any { sb.push_str(", ") }; sb.push_str("cold"); any = true }
    if (flags & MF_EXPORT) != 0 { if any { sb.push_str(", ") }; sb.push_str("export"); any = true }
    if (flags & MF_LEAF) != 0 { if any { sb.push_str(", ") }; sb.push_str("leaf"); any = true }
    if (flags & MF_TAIL_CALLER) != 0 { if any { sb.push_str(", ") }; sb.push_str("tail_caller"); any = true }
    sb.push_byte(93)
}

fn mir_dump_fn_into(mut sb: StringBuilder, m: MirMod, fid: i64) {
    sb.push_str("fn @")
    sb.push_str(m.fn_names.get(fid))
    sb.push_str("(nparams=")
    sb.push_i64(m.fn_nparams[fid])
    sb.push_str(") -> ")
    sb.push_str(mir_ty_name(m.fn_ret_ty[fid]))
    sb_push_fn_flags(mut sb, m.fn_flags[fid])

    if m.fn_entry_bb[fid] < 0 {
        sb.push_str(" ; decl\n")
        return
    }
    sb.push_str(" {\n")

    let rpo = mir_fn_bbs(m, fid)
    var dumped = HashSet.with_capacity(rpo.len())

    var ri: i64 = 0
    while ri < rpo.len() {
        let bb = rpo[ri]
        let _ = dumped.insert(bb)
        sb_push_bb(mut sb, bb)
        sb.push_str(": ; loop_depth=")
        sb.push_i64(m.bb_loop_depth[bb])
        sb.push_byte(10)
        var iid = m.bb_first[bb]
        while iid >= 0 {
            mir_dump_inst_into(mut sb, m, iid)
            iid = m.in_next[iid]
        }
        ri += 1
    }

    // Also print any unreachable live blocks so debugging never hides IR
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 && !dumped.contains(bb) {
            sb_push_bb(mut sb, bb)
            sb.push_str(": ; unreachable\n")
            var iid = m.bb_first[bb]
            while iid >= 0 {
                mir_dump_inst_into(mut sb, m, iid)
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    sb.push_str("}\n")
}

/// Returns a deterministic textual dump of a single function `fid`.
pub fn mir_dump_fn(m: MirMod, fid: i64) -> str {
    var sb = StringBuilder.with_capacity(512)
    mir_dump_fn_into(mut sb, m, fid)
    sb.finish()
}

/// Returns a clean, deterministic, human-readable textual dump of the entire MIR module.
pub fn mir_dump(m: MirMod) -> str {
    var sb = StringBuilder.with_capacity(2048)

    if m.ro_offs.len() > 0 {
        sb.push_str("; rodata\n")
        var i: i64 = 0
        while i < m.ro_offs.len() {
            sb.push_str("ro")
            sb.push_i64(i)
            sb.push_str(" = ")
            sb_push_escaped_ro(mut sb, m.rodata, m.ro_offs[i], m.ro_lens[i])
            sb.push_str(" (len=")
            sb.push_i64(m.ro_lens[i])
            sb.push_str(")\n")
            i += 1
        }
        sb.push_byte(10)
    }

    if m.glob_names.len() > 0 {
        sb.push_str("; globals\n")
        var i: i64 = 0
        while i < m.glob_names.len() {
            sb.push_str("global @")
            sb.push_str(m.glob_names.get(i))
            sb.push_str(" size=")
            sb.push_i64(m.glob_sizes[i])
            if m.glob_ro_id[i] >= 0 {
                sb.push_str(" init=ro")
                sb.push_i64(m.glob_ro_id[i])
            } else {
                sb.push_str(" init=")
                sb.push_i64(m.glob_init_i64[i])
            }
            sb.push_byte(10)
            i += 1
        }
        sb.push_byte(10)
    }

    if m.ext_syms.len() > 0 {
        sb.push_str("; externs\n")
        var i: i64 = 0
        while i < m.ext_syms.len() {
            sb.push_str("extern @")
            sb.push_str(m.ext_syms.get(i))
            sb.push_byte(10)
            i += 1
        }
        sb.push_byte(10)
    }

    var fid: i64 = 0
    while fid < m.fn_names.len() {
        if fid > 0 { sb.push_byte(10) }
        mir_dump_fn_into(mut sb, m, fid)
        fid += 1
    }

    sb.finish()
}
