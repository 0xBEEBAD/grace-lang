// x86-64 instruction selection and native code generation for Linux, macOS and Windows.
//
// The selector lowers `MirMod` into `X64Asm` and handles
//   - System V AMD64 ABI prologue/epilogue (frameless leaf `omit_fp` optimization,
//     16-byte stack alignment at every call site, >6 int / >8 float stack args,
//     16-byte aligned loop headers)
//   - Constants, alloca address folding, 2-/3-address integer ALU with immediate
//     folding, signed/unsigned div/rem/mulhi, immediate & variable shifts/rotates,
//     bitops (lzcnt/tzcnt/popcnt/bswap), saturating & overflow-checked arithmetic
//   - Full scalar IEEE-754 `f64`/`f32` math (including FMA3, SSE4.1 rounding,
//     NaN-accurate `ucomisd`/`ucomiss`, F16C half-precision casts)
//   - All 11 memory widths (`MW_I64..MW_V256`), SIB indexed loads/stores/LEA,
//     `rep movsb`/`rep stosb` memcpy/memset & overlap-safe memmove, prefetch
//   - SSA `MOP_PHI` parallel-copy edge lowering with inline critical-edge
//     trampolines and fallthrough elision for `MOP_JMP`/`MOP_BR`/`MOP_BR_ICMP`
//   - Direct, indirect and external calls, including tail jumps when stack arguments fit
//   - Linux x86_64 `MOP_SYSCALL`, hardware atomics (`LOCK XADD/XCHG/CMPXCHG/AND/OR/XOR`),
//     `MOP_FIBER_SWAP`, CRC32C, AES-NI, PCLMULQDQ, SHA-NI, RDTSC, CPUID
//   - Full 128-bit XMM and 256-bit AVX2/FMA3/F16C SIMD (`MOP_VSPLAT..MOP_VSHL`)

use std.str
use std.fs
use std.collections.{HashMap}
use compiler.mir.*
use compiler.x64_enc.*
use compiler.x64_regalloc.*
use compiler.elf_linker.*

// ===========================================================================
// 1. Small Encoding, Type & Constant-Folding Helpers
// ===========================================================================

fn fits_i32(v: i64) -> bool {
    v >= -2147483648 && v <= 2147483647
}

fn align_up(v: i64, align: i64) -> i64 {
    if align <= 1 { return v }
    let rem = v % align
    if rem == 0 { return v }
    v + (align - rem)
}

fn const_i64_val(m: MirMod, v: i64) -> i64 {
    m.in_imm[m.vreg_def[v]]
}

// If `v` is defined by a live `MOP_ALLOCA` in a framed function, returns its
// negative RBP offset (< 0) for direct `[rbp + off + disp]` folding; else 0.
fn try_alloca_rbp_off(m: MirMod, ra: RegAllocResult, v: i64) -> i64 {
    if ra.omit_fp || v < 0 || v >= m.vreg_def.len() { return 0 }
    let di = m.vreg_def[v]
    if di < 0 || di >= m.in_op.len() || m.in_dead[di] != 0 { return 0 }
    if m.in_op[di] != MOP_ALLOCA || m.in_sub[di] > 16 { return 0 }
    if di >= ra.alloca_off.len() { return 0 }
    ra.alloca_off[di]
}

fn mir_cc_to_xcc(cc: i64) -> i64 {
    if cc == CC_EQ { return XCC_E }
    if cc == CC_NE { return XCC_NE }
    if cc == CC_SLT { return XCC_L }
    if cc == CC_SLE { return XCC_LE }
    if cc == CC_SGT { return XCC_G }
    if cc == CC_SGE { return XCC_GE }
    if cc == CC_ULT { return XCC_B }
    if cc == CC_ULE { return XCC_BE }
    if cc == CC_UGT { return XCC_A }
    if cc == CC_UGE { return XCC_AE }
    XCC_E
}

fn xcc_invert(xcc: i64) -> i64 {
    xcc ^ 1
}

fn mir_cc_to_vcmp(cc: i64) -> i64 {
    if cc == CC_EQ { return VCMP_EQ_OQ }
    if cc == CC_NE { return VCMP_NEQ_UQ }
    if cc == CC_SLT || cc == CC_ULT { return VCMP_LT_OS }
    if cc == CC_SLE || cc == CC_ULE { return VCMP_LE_OS }
    if cc == CC_SGT || cc == CC_UGT { return VCMP_GT_OS }
    if cc == CC_SGE || cc == CC_UGE { return VCMP_GE_OS }
    VCMP_EQ_OQ
}

fn vsub_is_256(sub: i64) -> bool {
    sub == VSUB_U8X32 || sub == VSUB_I32X8 || sub == VSUB_I64X4 ||
    sub == VSUB_F32X8 || sub == VSUB_F64X4
}

fn vsub_lane_bytes(sub: i64) -> i64 {
    if sub == VSUB_U8X16 || sub == VSUB_U8X32 { return 1 }
    if sub == VSUB_I32X4 || sub == VSUB_I32X8 || sub == VSUB_F32X4 || sub == VSUB_F32X8 { return 4 }
    8
}

fn vsub_is_float(sub: i64) -> bool {
    sub == VSUB_F32X4 || sub == VSUB_F32X8 || sub == VSUB_F64X2 || sub == VSUB_F64X4
}

fn sysv_syscall_arg_reg(idx: i64) -> i64 {
    if idx == 0 { return RDI }
    if idx == 1 { return RSI }
    if idx == 2 { return RDX }
    if idx == 3 { return R10 }
    if idx == 4 { return R8 }
    if idx == 5 { return R9 }
    -1
}

// Intra-function `call rel32` to a local label (patched by `x64_patch_labels`).
fn call_lbl(mut a: X64Asm, lbl: i64) {
    a.code.push(0xE8)
    let pos = a.code.len()
    a.fix_pos.push(pos)
    a.fix_lbl.push(lbl)
    a.fix_is_rel8.push(0)
    a.code.push_u32_le(0)
}

// VEX-encoded VCMPPD (128-bit or 256-bit) using public `vex3` from `x64_enc`.
fn emit_vcmppd(mut a: X64Asm, is_256: bool, dst: i64, s1: i64, s2: i64, pred: i64) {
    let l = if is_256 { 1 } else { 0 }
    vex3(mut a, 1, 1, l, 0, (dst >> 3) & 1, 0, (s2 >> 3) & 1, s1)
    a.code.push(0xC2)
    a.code.push(0xC0 | ((dst & 7) << 3) | (s2 & 7))
    a.code.push(pred & 0x1F)
}

// ===========================================================================
// 2. Operand Load / Store Helpers (Register or Spill Slot)
// ===========================================================================

fn dst_gpr_or(ra: RegAllocResult, v: i64, fallback: i64) -> i64 {
    if v >= 0 && v < ra.vreg_loc.len() && ra.vreg_loc[v] >= 0 {
        return ra.vreg_loc[v]
    }
    fallback
}

fn dst_xmm_or(ra: RegAllocResult, v: i64, fallback: i64) -> i64 {
    if v >= 0 && v < ra.vreg_loc.len() && ra.vreg_loc[v] >= 0 {
        return ra.vreg_loc[v]
    }
    fallback
}

fn load_gpr(mut a: X64Asm, ra: RegAllocResult, v: i64, scratch: i64) -> i64 {
    let loc = ra.vreg_loc[v]
    if loc >= 0 { return loc }
    mov_rm(mut a, scratch, RBP, ra.vreg_spill_off[v])
    scratch
}

fn load_gpr_into(mut a: X64Asm, ra: RegAllocResult, v: i64, dst_reg: i64) {
    let loc = ra.vreg_loc[v]
    if loc >= 0 {
        if loc != dst_reg {
            mov_rr(mut a, dst_reg, loc)
        }
    } else {
        mov_rm(mut a, dst_reg, RBP, ra.vreg_spill_off[v])
    }
}

fn store_gpr(mut a: X64Asm, ra: RegAllocResult, v: i64, src_reg: i64) {
    if v < 0 { return }
    let loc = ra.vreg_loc[v]
    if loc >= 0 {
        if loc != src_reg {
            mov_rr(mut a, loc, src_reg)
        }
    } else {
        mov_mr(mut a, RBP, ra.vreg_spill_off[v], src_reg)
    }
}

fn load_xmm(mut a: X64Asm, m: MirMod, ra: RegAllocResult, v: i64, scratch: i64) -> i64 {
    let loc = ra.vreg_loc[v]
    if loc >= 0 { return loc }
    let ty = m.vreg_ty[v]
    let off = ra.vreg_spill_off[v]
    if ty == MT_V256 {
        vmovdqu_ym(mut a, scratch, RBP, off)
    } else if ty == MT_V128 {
        vmovdqu_xm(mut a, scratch, RBP, off)
    } else {
        movsd_xm(mut a, scratch, RBP, off)
    }
    scratch
}

fn load_xmm_into(mut a: X64Asm, m: MirMod, ra: RegAllocResult, v: i64, dst_x: i64) {
    let loc = ra.vreg_loc[v]
    let ty = m.vreg_ty[v]
    if loc >= 0 {
        if loc != dst_x {
            if ty == MT_V256 {
                vmovdqu_yy(mut a, dst_x, loc)
            } else if ty == MT_V128 {
                vmovdqu_xx(mut a, dst_x, loc)
            } else {
                movsd_xx(mut a, dst_x, loc)
            }
        }
    } else {
        let off = ra.vreg_spill_off[v]
        if ty == MT_V256 {
            vmovdqu_ym(mut a, dst_x, RBP, off)
        } else if ty == MT_V128 {
            vmovdqu_xm(mut a, dst_x, RBP, off)
        } else {
            movsd_xm(mut a, dst_x, RBP, off)
        }
    }
}

fn store_xmm(mut a: X64Asm, m: MirMod, ra: RegAllocResult, v: i64, src_x: i64) {
    if v < 0 { return }
    let loc = ra.vreg_loc[v]
    let ty = m.vreg_ty[v]
    if loc >= 0 {
        if loc != src_x {
            if ty == MT_V256 {
                vmovdqu_yy(mut a, loc, src_x)
            } else if ty == MT_V128 {
                vmovdqu_xx(mut a, loc, src_x)
            } else {
                movsd_xx(mut a, loc, src_x)
            }
        }
    } else {
        let off = ra.vreg_spill_off[v]
        if ty == MT_V256 {
            vmovdqu_my(mut a, RBP, off, src_x)
        } else if ty == MT_V128 {
            vmovdqu_mx(mut a, RBP, off, src_x)
        } else {
            movsd_mx(mut a, RBP, off, src_x)
        }
    }
}

// Picks a temporary GPR distinct from `SCRATCH_GPR`, `RBP`, `RSP`, `ex1`, `ex2`.
fn pick_aux_gpr(ex1: i64, ex2: i64) -> i64 {
    if RAX != ex1 && RAX != ex2 { return RAX }
    if RCX != ex1 && RCX != ex2 { return RCX }
    RDX
}

// ===========================================================================
// 3. Prologue, Epilogue & System V ABI Parameter Unpacking
// ===========================================================================

// Windows grows the committed stack one guard page at a time. Touch every
// page we cross before storing locals or outgoing arguments there. R11 is
// reserved by the allocator and is never an incoming or outgoing argument.
fn emit_stack_reserve(mut a: X64Asm, size: i64) {
    if size <= 0 { return }
    if !a.windows || size < 4096 {
        sub_ri(mut a, RSP, size)
        return
    }
    let pages = size / 4096
    let probe = x64_new_label(mut a)
    if pages > 1 { mov_ri64(mut a, SCRATCH_GPR, pages) }
    x64_bind_label(mut a, probe)
    sub_ri(mut a, RSP, 4096)
    // test dword ptr [rsp], eax reads memory without clobbering any value.
    a.code.push(0x85); a.code.push(0x04); a.code.push(0x24)
    if pages > 1 {
        sub_ri(mut a, SCRATCH_GPR, 1)
        jcc_lbl(mut a, XCC_NE, probe)
    }
    if size % 4096 != 0 {
        sub_ri(mut a, RSP, size % 4096)
        a.code.push(0x85); a.code.push(0x04); a.code.push(0x24)
    }
}

fn emit_prologue(mut a: X64Asm, m: MirMod, fid: i64, ra: RegAllocResult) {
    if !ra.omit_fp {
        push_r(mut a, RBP)
        mov_rr(mut a, RBP, RSP)
        emit_stack_reserve(mut a, ra.frame_size)
        // Save actually-used callee-saved GPRs at [rbp - 8], [rbp - 16], ...
        var off: i64 = -8
        var ci: i64 = 0
        while ci < 5 {
            let creg = x64_callee_saved_at(ci)
            if ((ra.used_callee_mask >> creg) & 1) != 0 {
                mov_mr(mut a, RBP, off, creg)
                off -= 8
            }
            ci += 1
        }
    }

    // Move all incoming System V AMD64 parameters into their allocated locations
    // via a single zero-clobbering parallel copy!
    let nparams = m.fn_nparams[fid]
    if nparams <= 0 { return }
    let pbase = m.fn_param_vregs_start[fid]
    var pc = pc_new()
    var int_idx: i64 = 0
    var flt_idx: i64 = 0
    var stk_off: i64 = 0
    var pi: i64 = 0
    while pi < nparams {
        let pv = m.fn_param_vregs[pbase + pi]
        var ty = MT_I64
        if pv >= 0 && pv < m.vreg_ty.len() {
            ty = m.vreg_ty[pv]
        }
        var sk: i64 = PC_GPR
        var sv: i64 = 0
        if x64_ty_is_xmm(ty) {
            if flt_idx < 8 {
                if ty == MT_V256 {
                    sk = PC_YMM256
                } else if ty == MT_V128 {
                    sk = PC_XMM128
                } else {
                    sk = PC_XMM64
                }
                sv = x64_sysv_flt_reg(flt_idx)
                flt_idx += 1
            } else {
                let ssz = x64_ty_spill_size(ty)
                stk_off = align_up(stk_off, ssz)
                if !ra.omit_fp {
                    sk = if ty == MT_V256 { PC_MEM_RBP_YMM256 } else if ty == MT_V128 { PC_MEM_RBP_XMM128 } else { PC_MEM_RBP_XMM64 }
                    sv = 16 + stk_off
                } else {
                    sk = if ty == MT_V256 { PC_MEM_RSP_YMM256 } else if ty == MT_V128 { PC_MEM_RSP_XMM128 } else { PC_MEM_RSP_XMM64 }
                    sv = 8 + stk_off
                }
                stk_off += ssz
            }
        } else {
            if int_idx < 6 {
                sk = PC_GPR
                sv = x64_sysv_int_reg(int_idx)
                int_idx += 1
            } else {
                if !ra.omit_fp {
                    sk = PC_MEM_RBP_GPR
                    sv = 16 + stk_off
                } else {
                    sk = PC_MEM_RSP_GPR
                    sv = 8 + stk_off
                }
                stk_off += 8
            }
        }

        if pv >= 0 && (ra.vreg_loc[pv] >= 0 || ra.vreg_spill_off[pv] != 0) {
            let dk = pc_vreg_kind(m, ra, pv)
            let dv = pc_vreg_val(ra, pv)
            pc_add(mut pc, dk, dv, sk, sv)
        }
        pi += 1
    }
    x64_emit_parallel_copies(mut a, pc)
}

fn emit_epilogue_teardown(mut a: X64Asm, ra: RegAllocResult) {
    if ra.omit_fp { return }
    var off: i64 = -8
    var ci: i64 = 0
    while ci < 5 {
        let creg = x64_callee_saved_at(ci)
        if ((ra.used_callee_mask >> creg) & 1) != 0 {
            mov_rm(mut a, creg, RBP, off)
            off -= 8
        }
        ci += 1
    }
    if ra.frame_size > 0 {
        mov_rr(mut a, RSP, RBP)
    }
    pop_r(mut a, RBP)
}

// ===========================================================================
// 4. SSA PHI Edge Resolution
// ===========================================================================

fn phi_edge_needs_copy(m: MirMod, ra: RegAllocResult, pred_bb: i64, succ_bb: i64) -> bool {
    var iid = m.bb_first[succ_bb]
    while iid >= 0 && m.in_op[iid] == MOP_PHI {
        let dst = m.in_dst[iid]
        if dst >= 0 && (ra.vreg_loc[dst] >= 0 || ra.vreg_spill_off[dst] != 0) {
            let st = m.in_aux_start[iid]
            let ln = m.in_aux_len[iid]
            var k: i64 = 0
            while k < ln {
                if m.aux_a[st + k] == pred_bb {
                    let val = m.aux_b[st + k]
                    if val >= 0 && val != dst {
                        let dk = pc_vreg_kind(m, ra, dst)
                        let dv = pc_vreg_val(ra, dst)
                        let sk = pc_vreg_kind(m, ra, val)
                        let sv = pc_vreg_val(ra, val)
                        if dk != sk || dv != sv {
                            return true
                        }
                    }
                    break
                }
                k += 1
            }
        }
        iid = m.in_next[iid]
    }
    false
}

fn emit_phi_edge_copies(mut a: X64Asm, m: MirMod, ra: RegAllocResult, pred_bb: i64, succ_bb: i64) {
    var iid = m.bb_first[succ_bb]
    if iid < 0 || m.in_op[iid] != MOP_PHI { return }
    var pc = pc_new()
    while iid >= 0 && m.in_op[iid] == MOP_PHI {
        let dst = m.in_dst[iid]
        if dst >= 0 && (ra.vreg_loc[dst] >= 0 || ra.vreg_spill_off[dst] != 0) {
            let st = m.in_aux_start[iid]
            let ln = m.in_aux_len[iid]
            var k: i64 = 0
            while k < ln {
                if m.aux_a[st + k] == pred_bb {
                    let val = m.aux_b[st + k]
                    if val >= 0 {
                        let dk = pc_vreg_kind(m, ra, dst)
                        let dv = pc_vreg_val(ra, dst)
                        let sk = pc_vreg_kind(m, ra, val)
                        let sv = pc_vreg_val(ra, val)
                        pc_add(mut pc, dk, dv, sk, sv)
                    }
                    break
                }
                k += 1
            }
        }
        iid = m.in_next[iid]
    }
    x64_emit_parallel_copies(mut a, pc)
}

// ===========================================================================
// 5. Constants, Copy, Alloca
// ===========================================================================

fn isel_const_copy_alloca(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let ty = m.in_ty[iid]
    let dst = m.in_dst[iid]
    if dst < 0 { return }

    if op == MOP_CONST_I64 {
        if ra.vreg_loc[dst] < 0 && ra.vreg_spill_off[dst] == 0 { return }
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        mov_ri64(mut a, dr, m.in_imm[iid])
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_CONST_F64 {
        let bits = m.in_imm[iid]
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if bits == 0 {
            xorpd(mut a, dx, dx)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, bits)
            movq_xr(mut a, dx, SCRATCH_GPR)
            if ty == MT_F32 {
                cvtsd2ss(mut a, dx, dx)
            }
        }
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_CONST_STR {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        lea_rip_ro(mut a, dr, m.in_imm[iid], 0)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_CONST_GLOBAL {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        lea_rip_glob(mut a, dr, m.in_imm[iid], 0)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_CONST_FN {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        lea_rip_fn(mut a, dr, m.in_imm[iid])
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_ALLOCA {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        lea_rm(mut a, dr, RBP, ra.alloca_off[iid])
        if m.in_sub[iid] > 16 { and_ri(mut a, dr, -m.in_sub[iid]) }
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_COPY || op == MOP_BLACK_BOX {
        let src = m.in_a[iid]
        if x64_ty_is_xmm(ty) {
            let sx = load_xmm(mut a, m, ra, src, SCRATCH_XMM0)
            store_xmm(mut a, m, ra, dst, sx)
        } else {
            let sr = load_gpr(mut a, ra, src, SCRATCH_GPR)
            store_gpr(mut a, ra, dst, sr)
        }
    }
}

// ===========================================================================
// 6. Integer ALU, Div/Rem/MulHi, Shifts/Rotates, BitOps, Sat/Ovf, ICmp, Select
// ===========================================================================

fn emit_gpr_binop_rr(mut a: X64Asm, op: i64, dst: i64, src: i64) {
    if op == MOP_ADD {
        add_rr(mut a, dst, src)
    } else if op == MOP_SUB {
        sub_rr(mut a, dst, src)
    } else if op == MOP_MUL {
        imul_rr(mut a, dst, src)
    } else if op == MOP_AND {
        and_rr(mut a, dst, src)
    } else if op == MOP_OR {
        or_rr(mut a, dst, src)
    } else if op == MOP_XOR {
        xor_rr(mut a, dst, src)
    }
}

fn emit_gpr_binop_ri(mut a: X64Asm, op: i64, dst: i64, imm: i64) {
    if op == MOP_ADD {
        add_ri(mut a, dst, imm)
    } else if op == MOP_SUB {
        sub_ri(mut a, dst, imm)
    } else if op == MOP_MUL {
        imul_rri(mut a, dst, dst, imm)
    } else if op == MOP_AND {
        and_ri(mut a, dst, imm)
    } else if op == MOP_OR {
        or_ri(mut a, dst, imm)
    } else if op == MOP_XOR {
        xor_ri(mut a, dst, imm)
    }
}

fn isel_int_binop(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    var va = m.in_a[iid]
    var vb = m.in_b[iid]
    if dst < 0 { return }

    let is_comm = op == MOP_ADD || op == MOP_MUL || op == MOP_AND || op == MOP_OR || op == MOP_XOR

    // Immediate folding fast path (including 3-address LEA & IMUL-imm!)
    let folded = x64_imm_operand(m, op, va, vb)
    if folded == 1 {
        let tmp = va
        va = vb
        vb = tmp
    }
    if folded != 0 {
        let imm = const_i64_val(m, vb)
        let dloc = ra.vreg_loc[dst]
        let aloc = ra.vreg_loc[va]
        if op == MOP_ADD && dloc >= 0 && aloc >= 0 && dloc != aloc {
            lea_rm(mut a, dloc, aloc, imm)
            return
        }
        if op == MOP_SUB && dloc >= 0 && aloc >= 0 && dloc != aloc && imm > -2147483648 {
            lea_rm(mut a, dloc, aloc, -imm)
            return
        }
        if op == MOP_MUL && dloc >= 0 && aloc >= 0 {
            imul_rri(mut a, dloc, aloc, imm)
            return
        }
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        load_gpr_into(mut a, ra, va, dr)
        emit_gpr_binop_ri(mut a, op, dr, imm)
        store_gpr(mut a, ra, dst, dr)
        return
    }

    let dloc = ra.vreg_loc[dst]
    let aloc = ra.vreg_loc[va]
    let bloc = ra.vreg_loc[vb]

    // Case 1: Both operands in physical GPRs
    if aloc >= 0 && bloc >= 0 {
        if dloc >= 0 {
            if dloc == aloc {
                emit_gpr_binop_rr(mut a, op, dloc, bloc)
            } else if dloc == bloc {
                if is_comm {
                    emit_gpr_binop_rr(mut a, op, dloc, aloc)
                } else {
                    mov_rr(mut a, SCRATCH_GPR, bloc)
                    mov_rr(mut a, dloc, aloc)
                    emit_gpr_binop_rr(mut a, op, dloc, SCRATCH_GPR)
                }
            } else if op == MOP_ADD {
                lea_sib(mut a, dloc, aloc, bloc, 1, 0)
            } else {
                mov_rr(mut a, dloc, aloc)
                emit_gpr_binop_rr(mut a, op, dloc, bloc)
            }
        } else {
            mov_rr(mut a, SCRATCH_GPR, aloc)
            emit_gpr_binop_rr(mut a, op, SCRATCH_GPR, bloc)
            mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
        }
        return
    }

    // Case 2: `a` in GPR, `b` spilled
    if aloc >= 0 && bloc < 0 {
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
        if dloc >= 0 {
            if dloc != aloc { mov_rr(mut a, dloc, aloc) }
            emit_gpr_binop_rr(mut a, op, dloc, SCRATCH_GPR)
        } else if is_comm {
            emit_gpr_binop_rr(mut a, op, SCRATCH_GPR, aloc)
            mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
        } else {
            // Non-commutative SUB (`a - b = (-b) + a`) without extra temp reg!
            neg_r(mut a, SCRATCH_GPR)
            add_rr(mut a, SCRATCH_GPR, aloc)
            mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
        }
        return
    }

    // Case 3: `a` spilled, `b` in GPR
    if aloc < 0 && bloc >= 0 {
        if dloc >= 0 && dloc != bloc {
            mov_rm(mut a, dloc, RBP, ra.vreg_spill_off[va])
            emit_gpr_binop_rr(mut a, op, dloc, bloc)
        } else {
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
            emit_gpr_binop_rr(mut a, op, SCRATCH_GPR, bloc)
            store_gpr(mut a, ra, dst, SCRATCH_GPR)
        }
        return
    }

    // Case 4: Both `a` and `b` spilled
    if dloc >= 0 {
        mov_rm(mut a, dloc, RBP, ra.vreg_spill_off[va])
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
        emit_gpr_binop_rr(mut a, op, dloc, SCRATCH_GPR)
    } else {
        push_r(mut a, RAX)
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
        mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vb])
        emit_gpr_binop_rr(mut a, op, SCRATCH_GPR, RAX)
        mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
        pop_r(mut a, RAX)
    }
}

fn isel_int_div_mulhi(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let dloc = if dst >= 0 { ra.vreg_loc[dst] } else { -1 }

    // Preserve RAX and RDX unless they are the destination register itself
    if dloc != RAX { push_r(mut a, RAX) }
    if dloc != RDX { push_r(mut a, RDX) }

    // Load `b` into R11 FIRST (before modifying RAX/RDX, in case `b` lives in RAX/RDX!)
    load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
    load_gpr_into(mut a, ra, va, RAX)

    if op == MOP_SDIV || op == MOP_SREM {
        cqo(mut a)
        idiv_r(mut a, SCRATCH_GPR)
    } else if op == MOP_UDIV || op == MOP_UREM {
        xor_rr(mut a, RDX, RDX)
        div_r(mut a, SCRATCH_GPR)
    } else {
        // MOP_MULHI_U: unsigned 128-bit product RDX:RAX = RAX * R11
        mul_r(mut a, SCRATCH_GPR)
    }

    let res_reg = if op == MOP_SREM || op == MOP_UREM || op == MOP_MULHI_U { RDX } else { RAX }
    store_gpr(mut a, ra, dst, res_reg)

    if dloc != RDX { pop_r(mut a, RDX) }
    if dloc != RAX { pop_r(mut a, RAX) }
}

fn isel_int_shift(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    if dst < 0 { return }

    // Immediate shift/rotate fast path (zero RCX pressure!)
    if x64_imm_operand(m, op, va, vb) == 2 {
        let amt = const_i64_val(m, vb) & 63
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        load_gpr_into(mut a, ra, va, dr)
        if amt != 0 {
            if op == MOP_SHL { shl_ri(mut a, dr, amt) }
            else if op == MOP_LSHR { shr_ri(mut a, dr, amt) }
            else if op == MOP_ASHR { sar_ri(mut a, dr, amt) }
            else if op == MOP_ROTL { rol_ri(mut a, dr, amt) }
            else if op == MOP_ROTR { ror_ri(mut a, dr, amt) }
        }
        store_gpr(mut a, ra, dst, dr)
        return
    }

    let dloc = ra.vreg_loc[dst]
    if dloc != RCX { push_r(mut a, RCX) }
    // Load `a` into R11 FIRST (in case `a` is in RCX), then `b` into RCX
    load_gpr_into(mut a, ra, va, SCRATCH_GPR)
    load_gpr_into(mut a, ra, vb, RCX)
    if op == MOP_SHL { shl_cl(mut a, SCRATCH_GPR) }
    else if op == MOP_LSHR { shr_cl(mut a, SCRATCH_GPR) }
    else if op == MOP_ASHR { sar_cl(mut a, SCRATCH_GPR) }
    else if op == MOP_ROTL { rol_cl(mut a, SCRATCH_GPR) }
    else if op == MOP_ROTR { ror_cl(mut a, SCRATCH_GPR) }
    store_gpr(mut a, ra, dst, SCRATCH_GPR)
    if dloc != RCX { pop_r(mut a, RCX) }
}

fn isel_int_unary_sat_ovf(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    if dst < 0 { return }

    if op == MOP_NEG || op == MOP_NOT || op == MOP_BSWAP {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        load_gpr_into(mut a, ra, va, dr)
        if op == MOP_NEG {
            neg_r(mut a, dr)
        } else if op == MOP_NOT {
            not_r(mut a, dr)
        } else if m.in_sub[iid] == 2 || m.in_ty[iid] == MT_I16 {
            bswap_r32(mut a, dr)
            shr_ri(mut a, dr, 16)
        } else if m.in_sub[iid] == 4 || m.in_ty[iid] == MT_I32 {
            bswap_r32(mut a, dr)
        } else {
            bswap_r64(mut a, dr)
        }
        store_gpr(mut a, ra, dst, dr)
        return
    }

    if op == MOP_CLZ || op == MOP_CTZ || op == MOP_POPCNT {
        let sr = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        if op == MOP_CLZ { lzcnt_rr(mut a, dr, sr) }
        else if op == MOP_CTZ { tzcnt_rr(mut a, dr, sr) }
        else { popcnt_rr(mut a, dr, sr) }
        store_gpr(mut a, ra, dst, dr)
        return
    }

    // The checked arithmetic instructions return the overflow predicate.
    // The frontend supplies the branch and the source-specific trap.
    let bloc = ra.vreg_loc[vb]
    if bloc >= 0 {
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            add_rr(mut a, SCRATCH_GPR, bloc)
        } else if op == MOP_SSUB_SAT || op == MOP_SSUB_OVF {
            sub_rr(mut a, SCRATCH_GPR, bloc)
        } else {
            imul_rr(mut a, SCRATCH_GPR, bloc)
        }
    } else {
        push_r(mut a, RAX)
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vb])
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            add_rr(mut a, SCRATCH_GPR, RAX)
        } else if op == MOP_SSUB_SAT || op == MOP_SSUB_OVF {
            sub_rr(mut a, SCRATCH_GPR, RAX)
        } else {
            imul_rr(mut a, SCRATCH_GPR, RAX)
        }
        pop_r(mut a, RAX)
    }

    if op == MOP_SADD_OVF || op == MOP_SSUB_OVF || op == MOP_SMUL_OVF {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        setcc(mut a, XCC_O, dr)
        movzx_r64_r8(mut a, dr, dr)
        store_gpr(mut a, ra, dst, dr)
        return
    }

    let lbl_ok = x64_new_label(mut a)
    jcc_lbl(mut a, XCC_NO, lbl_ok)
    // Overflow wraps to the opposite sign, so SF=1 selects INT64_MAX.
    let lbl_pos = x64_new_label(mut a)
    jcc_lbl(mut a, XCC_S, lbl_pos)
    mov_ri64(mut a, SCRATCH_GPR, 1 << 63)
    jmp_lbl(mut a, lbl_ok)
    x64_bind_label(mut a, lbl_pos)
    mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFFFFFFFFFF)
    x64_bind_label(mut a, lbl_ok)
    store_gpr(mut a, ra, dst, SCRATCH_GPR)
}

// Emits `cmp` for `(va, vb)` with possible immediate folding and returns the
// effective x86_64 condition code (swapped if operands were swapped).
fn emit_icmp_flags(mut a: X64Asm, m: MirMod, ra: RegAllocResult, va: i64, vb: i64, cc: i64) -> i64 {
    let folded = x64_imm_operand(m, MOP_ICMP, va, vb)
    if folded == 2 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        cmp_ri(mut a, ar, const_i64_val(m, vb))
        return mir_cc_to_xcc(cc)
    }
    if folded == 1 {
        let br = load_gpr(mut a, ra, vb, SCRATCH_GPR)
        cmp_ri(mut a, br, const_i64_val(m, va))
        return mir_cc_to_xcc(mir_cc_swap(cc))
    }
    let aloc = ra.vreg_loc[va]
    let bloc = ra.vreg_loc[vb]
    if aloc >= 0 && bloc >= 0 {
        cmp_rr(mut a, aloc, bloc)
    } else if aloc >= 0 {
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
        cmp_rr(mut a, aloc, SCRATCH_GPR)
    } else if bloc >= 0 {
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
        cmp_rr(mut a, SCRATCH_GPR, bloc)
    } else {
        push_r(mut a, RAX)
        mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
        mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vb])
        cmp_rr(mut a, SCRATCH_GPR, RAX)
        pop_r(mut a, RAX)
    }
    mir_cc_to_xcc(cc)
}

fn isel_icmp_select(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    if dst < 0 { return }

    if op == MOP_ICMP {
        let xcc = emit_icmp_flags(mut a, m, ra, m.in_a[iid], m.in_b[iid], m.in_sub[iid])
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        setcc(mut a, xcc, dr)
        movzx_r64_r8(mut a, dr, dr)
        store_gpr(mut a, ra, dst, dr)
        return
    }

    // MOP_SELECT: dst = cond ? tval : fval
    let ty = m.in_ty[iid]
    let vcond = m.in_a[iid]
    let vt = m.in_b[iid]
    let vf = m.in_c[iid]

    if x64_ty_is_xmm(ty) {
        let cr = load_gpr(mut a, ra, vcond, SCRATCH_GPR)
        test_rr(mut a, cr, cr)
        let lbl_f = x64_new_label(mut a)
        let lbl_done = x64_new_label(mut a)
        jcc_lbl(mut a, XCC_E, lbl_f)
        let tx = load_xmm(mut a, m, ra, vt, SCRATCH_XMM0)
        store_xmm(mut a, m, ra, dst, tx)
        jmp_lbl(mut a, lbl_done)
        x64_bind_label(mut a, lbl_f)
        let fx = load_xmm(mut a, m, ra, vf, SCRATCH_XMM0)
        store_xmm(mut a, m, ra, dst, fx)
        x64_bind_label(mut a, lbl_done)
        return
    }

    // GPR MOP_SELECT using branchless `test` + `cmovcc`!
    let dloc = ra.vreg_loc[dst]
    let tloc = ra.vreg_loc[vt]
    let cr = load_gpr(mut a, ra, vcond, SCRATCH_GPR)
    test_rr(mut a, cr, cr) // sets ZF=(cond==0); subsequent movs preserve RFLAGS!

    if dloc >= 0 {
        if dloc == tloc {
            let fr = load_gpr(mut a, ra, vf, SCRATCH_GPR)
            cmovcc_rr(mut a, XCC_E, dloc, fr)
        } else {
            load_gpr_into(mut a, ra, vf, dloc)
            let tr = load_gpr(mut a, ra, vt, SCRATCH_GPR)
            cmovcc_rr(mut a, XCC_NE, dloc, tr)
        }
    } else {
        let lbl_f = x64_new_label(mut a)
        let lbl_done = x64_new_label(mut a)
        jcc_lbl(mut a, XCC_E, lbl_f)
        load_gpr_into(mut a, ra, vt, SCRATCH_GPR)
        jmp_lbl(mut a, lbl_done)
        x64_bind_label(mut a, lbl_f)
        load_gpr_into(mut a, ra, vf, SCRATCH_GPR)
        x64_bind_label(mut a, lbl_done)
        mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
    }
}

// ===========================================================================
// 7. Scalar Floating-Point (`f64` / `f32`) & Casts
// ===========================================================================

fn emit_scalar_fp_binop(mut a: X64Asm, op: i64, is_f32: bool, dst: i64, src: i64) {
    if is_f32 {
        if op == MOP_FADD { addss(mut a, dst, src) }
        else if op == MOP_FSUB { subss(mut a, dst, src) }
        else if op == MOP_FMUL { mulss(mut a, dst, src) }
        else if op == MOP_FDIV { divss(mut a, dst, src) }
        else if op == MOP_FMIN { vminps_128(mut a, dst, dst, src) }
        else if op == MOP_FMAX { vmaxps_128(mut a, dst, dst, src) }
    } else {
        if op == MOP_FADD { addsd(mut a, dst, src) }
        else if op == MOP_FSUB { subsd(mut a, dst, src) }
        else if op == MOP_FMUL { mulsd(mut a, dst, src) }
        else if op == MOP_FDIV { divsd(mut a, dst, src) }
        else if op == MOP_FMIN { minsd(mut a, dst, src) }
        else if op == MOP_FMAX { maxsd(mut a, dst, src) }
    }
}

fn isel_float_op(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let ty = m.in_ty[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let vc = m.in_c[iid]
    if dst < 0 { return }

    let is_f32 = ty == MT_F32

    // Binary float ALU: FADD, FSUB, FMUL, FDIV, FMIN, FMAX
    if op == MOP_FADD || op == MOP_FSUB || op == MOP_FMUL || op == MOP_FDIV ||
       op == MOP_FMIN || op == MOP_FMAX
    {
        let dloc = ra.vreg_loc[dst]
        let bloc = ra.vreg_loc[vb]
        let br = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        if dloc >= 0 && dloc != br {
            load_xmm_into(mut a, m, ra, va, dloc)
            emit_scalar_fp_binop(mut a, op, is_f32, dloc, br)
        } else {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            emit_scalar_fp_binop(mut a, op, is_f32, SCRATCH_XMM0, br)
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM0)
        }
        let _ = bloc
        return
    }

    if op == MOP_FNEG {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        load_xmm_into(mut a, m, ra, va, dx)
        if is_f32 {
            mov_ri64(mut a, SCRATCH_GPR, 0x80000000)
            movd_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, 1 << 63)
            movq_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        }
        xorpd(mut a, dx, SCRATCH_XMM1)
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FABS {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        load_xmm_into(mut a, m, ra, va, dx)
        if is_f32 {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFF)
            movd_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFFFFFFFFFF)
            movq_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        }
        andpd(mut a, dx, SCRATCH_XMM1)
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FSQRT {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 { sqrtss(mut a, dx, ax) } else { sqrtsd(mut a, dx, ax) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FFMA {
        // dst = a * b + c (using `vfmadd231sd dst, s1, s2` -> `dst = s1*s2 + dst`)
        let dloc = ra.vreg_loc[dst]
        let aloc = ra.vreg_loc[va]
        let bloc = ra.vreg_loc[vb]
        if dloc >= 0 && dloc != aloc && dloc != bloc {
            load_xmm_into(mut a, m, ra, vc, dloc)
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            if is_f32 { vfmadd231ss(mut a, dloc, ax, bx) } else { vfmadd231sd(mut a, dloc, ax, bx) }
        } else if dloc >= 0 {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, dloc)
            if is_f32 { vfmadd231ss(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231sd(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
        } else {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM2)
            if is_f32 { vfmadd231ss(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231sd(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM2)
        }
        return
    }

    if op == MOP_FFLOOR || op == MOP_FCEIL || op == MOP_FROUND || op == MOP_FTRUNC {
        let mode =
            if op == MOP_FFLOOR { ROUND_FLOOR }
            else if op == MOP_FCEIL { ROUND_CEIL }
            else if op == MOP_FROUND { ROUND_NEAREST }
            else { ROUND_TRUNC }
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 {
            cvtss2sd(mut a, dx, ax)
            roundsd(mut a, dx, dx, mode)
            cvtsd2ss(mut a, dx, dx)
        } else {
            roundsd(mut a, dx, ax, mode)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FCMP {
        // Full IEEE-754 NaN-safe comparison via `ucomisd` / `ucomiss`
        let cc = m.in_sub[iid]
        let cmp_f32 = m.vreg_ty[va] == MT_F32
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)

        if cc == CC_EQ {
            // Ordered equal: ZF == 1 && PF == 0
            if cmp_f32 { ucomiss(mut a, ax, bx) } else { ucomisd(mut a, ax, bx) }
            if dr == SCRATCH_GPR {
                push_r(mut a, RAX)
                setcc(mut a, XCC_E, RAX)
                setcc(mut a, XCC_NP, SCRATCH_GPR)
                and_rr(mut a, SCRATCH_GPR, RAX)
                movzx_r64_r8(mut a, SCRATCH_GPR, SCRATCH_GPR)
                pop_r(mut a, RAX)
            } else {
                setcc(mut a, XCC_E, dr)
                setcc(mut a, XCC_NP, SCRATCH_GPR)
                and_rr(mut a, dr, SCRATCH_GPR)
                movzx_r64_r8(mut a, dr, dr)
            }
        } else if cc == CC_NE {
            // Unordered or not-equal: ZF == 0 || PF == 1
            if cmp_f32 { ucomiss(mut a, ax, bx) } else { ucomisd(mut a, ax, bx) }
            if dr == SCRATCH_GPR {
                push_r(mut a, RAX)
                setcc(mut a, XCC_NE, RAX)
                setcc(mut a, XCC_P, SCRATCH_GPR)
                or_rr(mut a, SCRATCH_GPR, RAX)
                movzx_r64_r8(mut a, SCRATCH_GPR, SCRATCH_GPR)
                pop_r(mut a, RAX)
            } else {
                setcc(mut a, XCC_NE, dr)
                setcc(mut a, XCC_P, SCRATCH_GPR)
                or_rr(mut a, dr, SCRATCH_GPR)
                movzx_r64_r8(mut a, dr, dr)
            }
        } else if cc == CC_SGT || cc == CC_UGT {
            if cmp_f32 { ucomiss(mut a, ax, bx) } else { ucomisd(mut a, ax, bx) }
            setcc(mut a, XCC_A, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else if cc == CC_SGE || cc == CC_UGE {
            if cmp_f32 { ucomiss(mut a, ax, bx) } else { ucomisd(mut a, ax, bx) }
            setcc(mut a, XCC_AE, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else if cc == CC_SLT || cc == CC_ULT {
            // Swap operands + `seta` guarantees NaN returns 0 (false)!
            if cmp_f32 { ucomiss(mut a, bx, ax) } else { ucomisd(mut a, bx, ax) }
            setcc(mut a, XCC_A, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else {
            // CC_SLE / CC_ULE: swap operands + `setae` guarantees NaN returns 0!
            if cmp_f32 { ucomiss(mut a, bx, ax) } else { ucomisd(mut a, bx, ax) }
            setcc(mut a, XCC_AE, dr)
            movzx_r64_r8(mut a, dr, dr)
        }
        store_gpr(mut a, ra, dst, dr)
        return
    }

    // Float / Int / Bit / F16 Casts
    if op == MOP_I64_TO_F64 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 { cvtsi2ss_xr(mut a, dx, ar) } else { cvtsi2sd_xr(mut a, dx, ar) }
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F64_TO_I64 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        if m.vreg_ty[va] == MT_F32 { cvttss2si_rx(mut a, dr, ax) } else { cvttsd2si_rx(mut a, dr, ax) }
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_F64_TO_F32 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        cvtsd2ss(mut a, dx, ax)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F32_TO_F64 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        cvtss2sd(mut a, dx, ax)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F64_TO_BITS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        movq_rx(mut a, dr, ax)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_BITS_TO_F64 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        movq_xr(mut a, dx, ar)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F32_TO_BITS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        movd_rx(mut a, dr, ax)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_BITS_TO_F32 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        movd_xr(mut a, dx, ar)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F16_TO_F32 {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if x64_ty_is_xmm(m.vreg_ty[va]) {
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            vcvtph2ps_128(mut a, dx, ax)
        } else {
            let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
            movd_xr(mut a, SCRATCH_XMM0, ar)
            vcvtph2ps_128(mut a, dx, SCRATCH_XMM0)
        }
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F32_TO_F16 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        vcvtps2ph_128(mut a, SCRATCH_XMM1, ax, ROUND_NEAREST)
        if x64_ty_is_xmm(ty) {
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM1)
        } else {
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            movd_rx(mut a, dr, SCRATCH_XMM1)
            and_ri(mut a, dr, 0xFFFF)
            store_gpr(mut a, ra, dst, dr)
        }
    }
}

// ===========================================================================
// 8. Memory Operations (LOAD / STORE / SIB / LEA / MEMCPY / MEMSET / MEMMOVE)
// ===========================================================================

fn emit_load_mw(mut a: X64Asm, m: MirMod, ra: RegAllocResult, mw: i64, dst: i64, base: i64, disp: i64) {
    if mw == MW_F32 || mw == MW_F64 || mw == MW_V128 || mw == MW_V256 {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if mw == MW_F32 { movss_xm(mut a, dx, base, disp) }
        else if mw == MW_F64 { movsd_xm(mut a, dx, base, disp) }
        else if mw == MW_V128 { vmovdqu_xm(mut a, dx, base, disp) }
        else { vmovdqu_ym(mut a, dx, base, disp) }
        store_xmm(mut a, m, ra, dst, dx)
    } else {
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        if mw == MW_I64 { mov_rm(mut a, dr, base, disp) }
        else if mw == MW_U8 { movzx_r64_m8(mut a, dr, base, disp) }
        else if mw == MW_I8 { movsx_r64_m8(mut a, dr, base, disp) }
        else if mw == MW_U16 { movzx_r64_m16(mut a, dr, base, disp) }
        else if mw == MW_I16 { movsx_r64_m16(mut a, dr, base, disp) }
        else if mw == MW_U32 { mov_r32_m32(mut a, dr, base, disp) }
        else { movsx_r64_m32(mut a, dr, base, disp) }
        store_gpr(mut a, ra, dst, dr)
    }
}

fn emit_store_mw_reg(mut a: X64Asm, mw: i64, base: i64, disp: i64, val_reg: i64) {
    if mw == MW_F32 { movss_mx(mut a, base, disp, val_reg) }
    else if mw == MW_F64 { movsd_mx(mut a, base, disp, val_reg) }
    else if mw == MW_V128 { vmovdqu_mx(mut a, base, disp, val_reg) }
    else if mw == MW_V256 { vmovdqu_my(mut a, base, disp, val_reg) }
    else if mw == MW_I64 { mov_mr(mut a, base, disp, val_reg) }
    else if mw == MW_U8 || mw == MW_I8 { mov_m8_r(mut a, base, disp, val_reg) }
    else if mw == MW_U16 || mw == MW_I16 { mov_m16_r(mut a, base, disp, val_reg) }
    else { mov_m32_r(mut a, base, disp, val_reg) }
}

// Materializes `base + idx * scale + disp` into `target_gpr` (may use `target_gpr`).
fn emit_compute_sib_addr(
    mut a: X64Asm,
    ra: RegAllocResult,
    vbase: i64,
    vidx: i64,
    scale: i64,
    disp: i64,
    target: i64,
) {
    let bloc = ra.vreg_loc[vbase]
    let iloc = if vidx >= 0 { ra.vreg_loc[vidx] } else { -1 }
    let valid_scale = scale == 1 || scale == 2 || scale == 4 || scale == 8

    if vidx < 0 {
        if bloc >= 0 && fits_i32(disp) {
            lea_rm(mut a, target, bloc, disp)
        } else {
            load_gpr_into(mut a, ra, vbase, target)
            if disp != 0 {
                if fits_i32(disp) {
                    add_ri(mut a, target, disp)
                } else {
                    let aux = pick_aux_gpr(target, -1)
                    push_r(mut a, aux)
                    mov_ri64(mut a, aux, disp)
                    add_rr(mut a, target, aux)
                    pop_r(mut a, aux)
                }
            }
        }
        return
    }

    if bloc >= 0 && iloc >= 0 && valid_scale && fits_i32(disp) {
        lea_sib(mut a, target, bloc, iloc, scale, disp)
        return
    }

    // General fallback handling spilled base/idx, non-SIB scale, or 64-bit disp
    let aux = pick_aux_gpr(target, bloc)
    push_r(mut a, aux)
    load_gpr_into(mut a, ra, vidx, aux)
    if scale == 2 { shl_ri(mut a, aux, 1) }
    else if scale == 4 { shl_ri(mut a, aux, 2) }
    else if scale == 8 { shl_ri(mut a, aux, 3) }
    else if scale != 1 { imul_rri(mut a, aux, aux, scale) }
    load_gpr_into(mut a, ra, vbase, target)
    add_rr(mut a, target, aux)
    if disp != 0 {
        if fits_i32(disp) {
            add_ri(mut a, target, disp)
        } else {
            mov_ri64(mut a, aux, disp)
            add_rr(mut a, target, aux)
        }
    }
    pop_r(mut a, aux)
}

fn isel_mem_op(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let sub = m.in_sub[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let vc = m.in_c[iid]
    let disp = m.in_imm[iid]

    if op == MOP_LOAD {
        if dst < 0 { return }
        let aoff = try_alloca_rbp_off(m, ra, va)
        if aoff < 0 && fits_i32(aoff + disp) {
            emit_load_mw(mut a, m, ra, sub, dst, RBP, aoff + disp)
            return
        }
        if fits_i32(disp) {
            let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
            emit_load_mw(mut a, m, ra, sub, dst, br, disp)
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, disp, SCRATCH_GPR)
            emit_load_mw(mut a, m, ra, sub, dst, SCRATCH_GPR, 0)
        }
        return
    }

    if op == MOP_STORE {
        let is_x = sub == MW_F32 || sub == MW_F64 || sub == MW_V128 || sub == MW_V256
        let aoff = try_alloca_rbp_off(m, ra, va)
        if aoff < 0 && fits_i32(aoff + disp) {
            if is_x {
                let vx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM0)
                emit_store_mw_reg(mut a, sub, RBP, aoff + disp, vx)
            } else {
                let vr = load_gpr(mut a, ra, vb, SCRATCH_GPR)
                emit_store_mw_reg(mut a, sub, RBP, aoff + disp, vr)
            }
            return
        }
        if is_x {
            let vx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM0)
            if fits_i32(disp) {
                let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
                emit_store_mw_reg(mut a, sub, br, disp, vx)
            } else {
                emit_compute_sib_addr(mut a, ra, va, -1, 1, disp, SCRATCH_GPR)
                emit_store_mw_reg(mut a, sub, SCRATCH_GPR, 0, vx)
            }
            return
        }
        // GPR store: handle both-spilled cleanly
        let aloc = ra.vreg_loc[va]
        let bloc = ra.vreg_loc[vb]
        if aloc >= 0 && bloc >= 0 && fits_i32(disp) {
            emit_store_mw_reg(mut a, sub, aloc, disp, bloc)
        } else if aloc >= 0 && fits_i32(disp) {
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
            emit_store_mw_reg(mut a, sub, aloc, disp, SCRATCH_GPR)
        } else if bloc >= 0 && fits_i32(disp) {
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
            emit_store_mw_reg(mut a, sub, SCRATCH_GPR, disp, bloc)
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, disp, SCRATCH_GPR)
            let aux = pick_aux_gpr(-1, -1)
            push_r(mut a, aux)
            load_gpr_into(mut a, ra, vb, aux)
            emit_store_mw_reg(mut a, sub, SCRATCH_GPR, 0, aux)
            pop_r(mut a, aux)
        }
        return
    }

    if op == MOP_LOAD_IDX {
        if dst < 0 { return }
        let scale = vc
        let bloc = ra.vreg_loc[va]
        let iloc = ra.vreg_loc[vb]
        let valid_sib = bloc >= 0 && iloc >= 0 &&
            (scale == 1 || scale == 2 || scale == 4 || scale == 8) &&
            fits_i32(disp)
        let is_x = sub == MW_F32 || sub == MW_F64 || sub == MW_V128 || sub == MW_V256
        if valid_sib && !is_x {
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            if sub == MW_I64 { mov_rm_sib(mut a, dr, bloc, iloc, scale, disp) }
            else if sub == MW_U8 { movzx_r64_m8_sib(mut a, dr, bloc, iloc, scale, disp) }
            else if sub == MW_I8 { movsx_r64_m8_sib(mut a, dr, bloc, iloc, scale, disp) }
            else if sub == MW_U16 { movzx_r64_m16_sib(mut a, dr, bloc, iloc, scale, disp) }
            else if sub == MW_I16 { movsx_r64_m16_sib(mut a, dr, bloc, iloc, scale, disp) }
            else if sub == MW_U32 { mov_r32_m32_sib(mut a, dr, bloc, iloc, scale, disp) }
            else { movsx_r64_m32_sib(mut a, dr, bloc, iloc, scale, disp) }
            store_gpr(mut a, ra, dst, dr)
        } else {
            emit_compute_sib_addr(mut a, ra, va, vb, scale, disp, SCRATCH_GPR)
            emit_load_mw(mut a, m, ra, sub, dst, SCRATCH_GPR, 0)
        }
        return
    }

    if op == MOP_STORE_IDX {
        let mw = mir_unpack_store_idx_mw(sub)
        let scale = mir_unpack_store_idx_scale(sub)
        let is_x = mw == MW_F32 || mw == MW_F64 || mw == MW_V128 || mw == MW_V256
        let bloc = ra.vreg_loc[va]
        let iloc = ra.vreg_loc[vb]
        let vloc = ra.vreg_loc[vc]
        let valid_sib = bloc >= 0 && iloc >= 0 &&
            (scale == 1 || scale == 2 || scale == 4 || scale == 8) &&
            fits_i32(disp)
        if valid_sib && !is_x && vloc >= 0 {
            if mw == MW_I64 { mov_mr_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else if mw == MW_U8 || mw == MW_I8 { mov_m8_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else if mw == MW_U16 || mw == MW_I16 { mov_m16_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else { mov_m32_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
        } else if is_x {
            emit_compute_sib_addr(mut a, ra, va, vb, scale, disp, SCRATCH_GPR)
            let vx = load_xmm(mut a, m, ra, vc, SCRATCH_XMM0)
            emit_store_mw_reg(mut a, mw, SCRATCH_GPR, 0, vx)
        } else {
            emit_compute_sib_addr(mut a, ra, va, vb, scale, disp, SCRATCH_GPR)
            if vloc >= 0 {
                emit_store_mw_reg(mut a, mw, SCRATCH_GPR, 0, vloc)
            } else {
                push_r(mut a, RAX)
                mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vc])
                emit_store_mw_reg(mut a, mw, SCRATCH_GPR, 0, RAX)
                pop_r(mut a, RAX)
            }
        }
        return
    }

    if op == MOP_LEA {
        if dst < 0 { return }
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        emit_compute_sib_addr(mut a, ra, va, vb, vc, disp, dr)
        store_gpr(mut a, ra, dst, dr)
        return
    }

    if op == MOP_MEMCPY {
        push_r(mut a, RDI)
        push_r(mut a, RSI)
        push_r(mut a, RCX)
        var pc = pc_new()
        pc_add(mut pc, PC_GPR, RDI, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        pc_add(mut pc, PC_GPR, RSI, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vc), pc_vreg_val(ra, vc))
        x64_emit_parallel_copies(mut a, pc)
        rep_movsb(mut a)
        pop_r(mut a, RCX)
        pop_r(mut a, RSI)
        pop_r(mut a, RDI)
        return
    }

    if op == MOP_MEMSET {
        push_r(mut a, RDI)
        push_r(mut a, RAX)
        push_r(mut a, RCX)
        var pc = pc_new()
        pc_add(mut pc, PC_GPR, RDI, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        pc_add(mut pc, PC_GPR, RAX, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vc), pc_vreg_val(ra, vc))
        x64_emit_parallel_copies(mut a, pc)
        rep_stosb(mut a)
        pop_r(mut a, RCX)
        pop_r(mut a, RAX)
        pop_r(mut a, RDI)
        return
    }

    if op == MOP_MEMMOVE {
        push_r(mut a, RDI)
        push_r(mut a, RSI)
        push_r(mut a, RCX)
        var pc = pc_new()
        pc_add(mut pc, PC_GPR, RDI, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        pc_add(mut pc, PC_GPR, RSI, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vc), pc_vreg_val(ra, vc))
        x64_emit_parallel_copies(mut a, pc)

        let lbl_fwd = x64_new_label(mut a)
        let lbl_bwd = x64_new_label(mut a)
        let lbl_done = x64_new_label(mut a)

        test_rr(mut a, RCX, RCX)
        jcc_lbl(mut a, XCC_E, lbl_done)
        // If dst <= src or dst >= src + len, forward rep movsb is overlap-safe!
        cmp_rr(mut a, RDI, RSI)
        jcc_lbl(mut a, XCC_BE, lbl_fwd)
        lea_sib(mut a, SCRATCH_GPR, RSI, RCX, 1, 0)
        cmp_rr(mut a, RDI, SCRATCH_GPR)
        jcc_lbl(mut a, XCC_AE, lbl_fwd)

        // Backward byte copy loop (preserves DF=0 invariant!)
        x64_bind_label(mut a, lbl_bwd)
        sub_ri(mut a, RCX, 1)
        movzx_r64_m8_sib(mut a, SCRATCH_GPR, RSI, RCX, 1, 0)
        mov_m8_r_sib(mut a, RDI, RCX, 1, 0, SCRATCH_GPR)
        test_rr(mut a, RCX, RCX)
        jcc_lbl(mut a, XCC_NE, lbl_bwd)
        jmp_lbl(mut a, lbl_done)

        x64_bind_label(mut a, lbl_fwd)
        rep_movsb(mut a)
        x64_bind_label(mut a, lbl_done)

        pop_r(mut a, RCX)
        pop_r(mut a, RSI)
        pop_r(mut a, RDI)
        return
    }

    if op == MOP_PREFETCH {
        let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
        prefetcht0_m(mut a, br, 0)
    }
}

// ===========================================================================
// 9. Calls & Tail Calls (System V AMD64 ABI)
// ===========================================================================

// A tail jump may reuse the caller-provided stack argument area only when
// both its size and alignment meet the callee's requirements.
fn tail_args_fit(m: MirMod, fid: i64, bytes: i64, needs_ymm: bool) -> bool {
    if bytes == 0 { return true }
    let start = m.fn_param_vregs_start[fid]
    var ints = 0
    var vectors = 0
    var size = 0
    var aligned_ymm = false
    var i = 0
    while i < m.fn_nparams[fid] {
        let v = m.fn_param_vregs[start + i]
        let ty = if v >= 0 { m.vreg_ty[v] } else { MT_I64 }
        if x64_ty_is_xmm(ty) {
            vectors += 1
            if vectors > 8 {
                let width = x64_ty_spill_size(ty)
                if width == 32 { aligned_ymm = true }
                size = align_up(size, width) + width
            }
        } else {
            ints += 1
            if ints > 6 { size += 8 }
        }
        i += 1
    }
    size >= bytes && (!needs_ymm || aligned_ymm)
}

fn isel_call(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64, is_tail: bool) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let st = m.in_aux_start[iid]
    let ln = m.in_aux_len[iid]

    // 1. Classify arguments into register args (int 0..5, flt 0..7) vs stack overflow args
    var stk_vregs = Vec[i64].with_capacity(4)
    var stk_offs = Vec[i64].with_capacity(4)
    var reg_pc = pc_new()

    var int_idx: i64 = 0
    var flt_idx: i64 = 0
    var stk_bytes: i64 = 0
    var stack_ymm = false
    var register_ymm = false

    var k: i64 = 0
    while k < ln {
        let av = m.aux_a[st + k]
        let ty = m.vreg_ty[av]
        let sk = pc_vreg_kind(m, ra, av)
        let sv = pc_vreg_val(ra, av)

        if x64_ty_is_xmm(ty) {
            if flt_idx < 8 {
                if ty == MT_V256 { register_ymm = true }
                let dk = if ty == MT_V256 { PC_YMM256 } else if ty == MT_V128 { PC_XMM128 } else { PC_XMM64 }
                pc_add(mut reg_pc, dk, x64_sysv_flt_reg(flt_idx), sk, sv)
                flt_idx += 1
            } else {
                let ssz = x64_ty_spill_size(ty)
                if ssz == 32 { stack_ymm = true }
                stk_bytes = align_up(stk_bytes, ssz)
                stk_vregs.push(av)
                stk_offs.push(stk_bytes)
                stk_bytes += ssz
            }
        } else {
            if int_idx < 6 {
                pc_add(mut reg_pc, PC_GPR, x64_sysv_int_reg(int_idx), sk, sv)
                int_idx += 1
            } else {
                stk_vregs.push(av)
                stk_offs.push(stk_bytes)
                stk_bytes += 8
            }
        }
        k += 1
    }

    // For indirect call/tailcall, route fn_ptr into R10 simultaneously in parallel copy!
    let is_ind = op == MOP_CALL_IND || op == MOP_TAILCALL_IND
    if is_ind {
        let fp = m.in_a[iid]
        pc_add(mut reg_pc, PC_GPR, R10, pc_vreg_kind(m, ra, fp), pc_vreg_val(ra, fp))
    }

    // The allocator keeps a frame for calls with stack arguments. The return
    // address at [rbp + 8] remains in place across the tail jump.
    if is_tail && tail_args_fit(m, ra.fid, stk_bytes, stack_ymm) {
        var si = 0
        while si < stk_vregs.len() {
            let av = stk_vregs[si]
            let ty = m.vreg_ty[av]
            let dk = if ty == MT_V256 { PC_MEM_RBP_YMM256 }
                else if ty == MT_V128 { PC_MEM_RBP_XMM128 }
                else if x64_ty_is_xmm(ty) { PC_MEM_RBP_XMM64 }
                else { PC_MEM_RBP_GPR }
            pc_add(mut reg_pc, dk, 16 + stk_offs[si], pc_vreg_kind(m, ra, av), pc_vreg_val(ra, av))
            si += 1
        }
        x64_emit_parallel_copies(mut a, reg_pc)
        emit_epilogue_teardown(mut a, ra)
        if op == MOP_TAILCALL {
            jmp_fn(mut a, m.in_imm[iid])
        } else {
            jmp_r(mut a, R10)
        }
        return
    }

    // 3. Regular call (or stack-overflowing tail call fallback):
    //    Allocate 16-byte aligned outgoing stack arg area first (uses RSP; locals use RBP!)
    let stk_alloc = align_up(stk_bytes, 16)
    if stk_alloc > 0 {
        emit_stack_reserve(mut a, stk_alloc)
        if stack_ymm { and_ri(mut a, RSP, -32) }
        var si: i64 = 0
        while si < stk_vregs.len() {
            let av = stk_vregs[si]
            let off = stk_offs[si]
            let ty = m.vreg_ty[av]
            if x64_ty_is_xmm(ty) {
                let ax = load_xmm(mut a, m, ra, av, SCRATCH_XMM0)
                if ty == MT_V256 { vmovdqu_my(mut a, RSP, off, ax) }
                else if ty == MT_V128 { vmovdqu_mx(mut a, RSP, off, ax) }
                else { movsd_mx(mut a, RSP, off, ax) }
            } else {
                let ar = load_gpr(mut a, ra, av, SCRATCH_GPR)
                mov_mr(mut a, RSP, off, ar)
            }
            si += 1
        }
    }

    // Marshal all register arguments (and R10 fn_ptr if indirect) cleanly
    x64_emit_parallel_copies(mut a, reg_pc)

    if op == MOP_CALL_EXT {
        if ra.uses_ymm && !register_ymm {
            vzeroupper(mut a)
        }
        // System V AMD64 variadic ABI: AL = number of XMM args passed in registers
        mov_ri64(mut a, RAX, flt_idx)
        call_ext(mut a, m.in_imm[iid])
    } else if op == MOP_CALL || op == MOP_TAILCALL {
        call_fn(mut a, m.in_imm[iid])
    } else {
        call_r(mut a, R10)
    }

    if stack_ymm {
        lea_rm(mut a, RSP, RBP, -ra.frame_size)
    } else if stk_alloc > 0 {
        add_ri(mut a, RSP, stk_alloc)
    }

    if is_tail {
        // Fallback tail call with stack args: return value is already in RAX/XMM0
        emit_epilogue_teardown(mut a, ra)
        ret(mut a)
        return
    }

    if dst >= 0 {
        if x64_ty_is_xmm(m.in_ty[iid]) {
            store_xmm(mut a, m, ra, dst, XMM0)
        } else {
            store_gpr(mut a, ra, dst, RAX)
        }
    }
}

// ===========================================================================
// 10. Syscalls, Atomics, Fiber Swap, Hardware Crypto, RDTSC & CPUID
// ===========================================================================

fn isel_sys_atomic_hw(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let vc = m.in_c[iid]

    if op == MOP_THREAD_PTR {
        // Darwin owns GS. R15 is reserved throughout Grace code and preserved
        // by System V callees, including libSystem.
        if a.darwin {
            store_gpr(mut a, ra, dst, R15)
            return
        }
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        mov_gs_disp(mut a, dr, if a.windows { 0x28 } else { 0 })
        store_gpr(mut a, ra, dst, dr)
        return
    }

    if op == MOP_SET_THREAD_PTR {
        load_gpr_into(mut a, ra, va, R15)
        return
    }

    if op == MOP_SYSCALL {
        var pc = pc_new()
        if va >= 0 {
            pc_add(mut pc, PC_GPR, RAX, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        } else {
            pc_add(mut pc, PC_GPR, RAX, PC_IMM64, m.in_imm[iid])
        }
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var k: i64 = 0
        while k < ln && k < 6 {
            let av = m.aux_a[st + k]
            let sreg = sysv_syscall_arg_reg(k)
            pc_add(mut pc, PC_GPR, sreg, pc_vreg_kind(m, ra, av), pc_vreg_val(ra, av))
            k += 1
        }
        x64_emit_parallel_copies(mut a, pc)
        if m.in_sub[iid] == 1 {
            // __sys.clone passes the trampoline and its argument in R8/R9.
            // Save them on the child stack before SYS_clone switches RSP.
            // The child must not access any of the parent's spills or frame.
            sub_ri(mut a, RSI, 16)
            mov_mr(mut a, RSI, 0, R8)
            mov_mr(mut a, RSI, 8, R9)
            xor_rr(mut a, R8, R8)
            syscall(mut a)
            let parent = x64_new_label(mut a)
            test_rr(mut a, RAX, RAX)
            jcc_lbl(mut a, XCC_NE, parent)
            pop_r(mut a, SCRATCH_GPR)
            pop_r(mut a, RDI)
            xor_rr(mut a, RBP, RBP)
            call_r(mut a, SCRATCH_GPR)
            // If the trampoline returns, exit the calling thread only.
            xor_rr(mut a, RDI, RDI)
            mov_ri64(mut a, RAX, 60)
            syscall(mut a)
            ud2(mut a)
            x64_bind_label(mut a, parent)
        } else {
            syscall(mut a)
        }
        if dst >= 0 {
            store_gpr(mut a, ra, dst, RAX)
        }
        return
    }

    if op == MOP_ATOMIC_LOAD {
        let pr = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        mov_rm(mut a, dr, pr, 0)
        store_gpr(mut a, ra, dst, dr)
        return
    }

    if op == MOP_ATOMIC_STORE {
        let aloc = ra.vreg_loc[va]
        let bloc = ra.vreg_loc[vb]
        if aloc >= 0 && bloc >= 0 {
            mov_mr(mut a, aloc, 0, bloc)
        } else if aloc >= 0 {
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
            mov_mr(mut a, aloc, 0, SCRATCH_GPR)
        } else if bloc >= 0 {
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
            mov_mr(mut a, SCRATCH_GPR, 0, bloc)
        } else {
            push_r(mut a, RAX)
            mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[va])
            mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vb])
            mov_mr(mut a, SCRATCH_GPR, 0, RAX)
            pop_r(mut a, RAX)
        }
        mfence(mut a)
        return
    }

    if op == MOP_ATOMIC_XADD || op == MOP_ATOMIC_XCHG {
        let aloc = ra.vreg_loc[va]
        if aloc >= 0 {
            load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
            if op == MOP_ATOMIC_XADD {
                lock_xadd_mr(mut a, aloc, 0, SCRATCH_GPR)
            } else {
                xchg_mr(mut a, aloc, 0, SCRATCH_GPR)
            }
            store_gpr(mut a, ra, dst, SCRATCH_GPR)
        } else {
            let dloc = if dst >= 0 { ra.vreg_loc[dst] } else { -1 }
            if dloc != RAX { push_r(mut a, RAX) }
            load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
            mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[va])
            if op == MOP_ATOMIC_XADD {
                lock_xadd_mr(mut a, RAX, 0, SCRATCH_GPR)
            } else {
                xchg_mr(mut a, RAX, 0, SCRATCH_GPR)
            }
            store_gpr(mut a, ra, dst, SCRATCH_GPR)
            if dloc != RAX { pop_r(mut a, RAX) }
        }
        return
    }

    if op == MOP_ATOMIC_CAS {
        let dloc = if dst >= 0 { ra.vreg_loc[dst] } else { -1 }
        if dloc != RAX { push_r(mut a, RAX) }
        if dloc != RCX { push_r(mut a, RCX) }
        if dloc != RDX { push_r(mut a, RDX) }
        var pc = pc_new()
        pc_add(mut pc, PC_GPR, RDX, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        pc_add(mut pc, PC_GPR, RAX, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vc), pc_vreg_val(ra, vc))
        x64_emit_parallel_copies(mut a, pc)

        lock_cmpxchg_mr(mut a, RDX, 0, RCX)
        if dst >= 0 {
            if m.in_ty[iid] == MT_BOOL {
                setcc(mut a, XCC_E, SCRATCH_GPR)
                movzx_r64_r8(mut a, SCRATCH_GPR, SCRATCH_GPR)
                store_gpr(mut a, ra, dst, SCRATCH_GPR)
            } else {
                store_gpr(mut a, ra, dst, RAX)
            }
        }
        if dloc != RDX { pop_r(mut a, RDX) }
        if dloc != RCX { pop_r(mut a, RCX) }
        if dloc != RAX { pop_r(mut a, RAX) }
        return
    }

    if op == MOP_ATOMIC_AND || op == MOP_ATOMIC_OR || op == MOP_ATOMIC_XOR {
        if dst < 0 {
            // Void atomic bitop: single `LOCK AND/OR/XOR [ptr], val`
            let aloc = ra.vreg_loc[va]
            if aloc >= 0 {
                load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
                if op == MOP_ATOMIC_AND { lock_and_mr(mut a, aloc, 0, SCRATCH_GPR) }
                else if op == MOP_ATOMIC_OR { lock_or_mr(mut a, aloc, 0, SCRATCH_GPR) }
                else { lock_xor_mr(mut a, aloc, 0, SCRATCH_GPR) }
            } else {
                push_r(mut a, RAX)
                load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
                mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[va])
                if op == MOP_ATOMIC_AND { lock_and_mr(mut a, RAX, 0, SCRATCH_GPR) }
                else if op == MOP_ATOMIC_OR { lock_or_mr(mut a, RAX, 0, SCRATCH_GPR) }
                else { lock_xor_mr(mut a, RAX, 0, SCRATCH_GPR) }
                pop_r(mut a, RAX)
            }
        } else {
            // Fetch-and-op returning previous value via lock-free CAS loop
            let dloc = ra.vreg_loc[dst]
            if dloc != RAX { push_r(mut a, RAX) }
            if dloc != RCX { push_r(mut a, RCX) }
            if dloc != RDX { push_r(mut a, RDX) }
            var pc = pc_new()
            pc_add(mut pc, PC_GPR, RDX, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
            pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
            x64_emit_parallel_copies(mut a, pc)

            mov_rm(mut a, RAX, RDX, 0)
            let lbl_retry = x64_new_label(mut a)
            x64_bind_label(mut a, lbl_retry)
            mov_rr(mut a, SCRATCH_GPR, RAX)
            if op == MOP_ATOMIC_AND { and_rr(mut a, SCRATCH_GPR, RCX) }
            else if op == MOP_ATOMIC_OR { or_rr(mut a, SCRATCH_GPR, RCX) }
            else { xor_rr(mut a, SCRATCH_GPR, RCX) }
            lock_cmpxchg_mr(mut a, RDX, 0, SCRATCH_GPR)
            jcc_lbl(mut a, XCC_NE, lbl_retry)
            store_gpr(mut a, ra, dst, RAX)

            if dloc != RDX { pop_r(mut a, RDX) }
            if dloc != RCX { pop_r(mut a, RCX) }
            if dloc != RAX { pop_r(mut a, RAX) }
        }
        return
    }

    if op == MOP_FENCE {
        mfence(mut a)
        return
    }

    if op == MOP_PAUSE {
        pause(mut a)
        return
    }

    if op == MOP_FIBER_SWAP {
        // Inline context switch: pushes resume RIP + callee-saved regs (rbx..r15),
        // stores RSP into [old_sp_ptr], loads RSP = new_sp, pops r15..rbx, returns!
        var pc = pc_new()
        pc_add(mut pc, PC_GPR, RDI, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        pc_add(mut pc, PC_GPR, RSI, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        x64_emit_parallel_copies(mut a, pc)

        let lbl_swap = x64_new_label(mut a)
        let lbl_resumed = x64_new_label(mut a)
        call_lbl(mut a, lbl_swap)
        jmp_lbl(mut a, lbl_resumed)
        x64_bind_label(mut a, lbl_swap)
        push_r(mut a, RBX)
        push_r(mut a, RBP)
        push_r(mut a, R12)
        push_r(mut a, R13)
        push_r(mut a, R14)
        push_r(mut a, R15)
        mov_mr(mut a, RDI, 0, RSP)
        mov_rr(mut a, RSP, RSI)
        pop_r(mut a, R15)
        pop_r(mut a, R14)
        pop_r(mut a, R13)
        pop_r(mut a, R12)
        pop_r(mut a, RBP)
        pop_r(mut a, RBX)
        ret(mut a)
        x64_bind_label(mut a, lbl_resumed)
        return
    }

    if op == MOP_CRC32_U64 || op == MOP_CRC32_U8 {
        if dst < 0 { return }
        let dloc = ra.vreg_loc[dst]
        let bloc = ra.vreg_loc[vb]
        if dloc >= 0 && bloc >= 0 && dloc != bloc {
            load_gpr_into(mut a, ra, va, dloc)
            if op == MOP_CRC32_U64 { crc32_r64_r64(mut a, dloc, bloc) }
            else { crc32_r64_r8(mut a, dloc, bloc) }
        } else if bloc >= 0 {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            if op == MOP_CRC32_U64 { crc32_r64_r64(mut a, SCRATCH_GPR, bloc) }
            else { crc32_r64_r8(mut a, SCRATCH_GPR, bloc) }
            store_gpr(mut a, ra, dst, SCRATCH_GPR)
        } else {
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            if dr != SCRATCH_GPR {
                load_gpr_into(mut a, ra, va, dr)
                mov_rm(mut a, SCRATCH_GPR, RBP, ra.vreg_spill_off[vb])
                if op == MOP_CRC32_U64 { crc32_r64_r64(mut a, dr, SCRATCH_GPR) }
                else { crc32_r64_r8(mut a, dr, SCRATCH_GPR) }
            } else {
                push_r(mut a, RAX)
                load_gpr_into(mut a, ra, va, SCRATCH_GPR)
                mov_rm(mut a, RAX, RBP, ra.vreg_spill_off[vb])
                if op == MOP_CRC32_U64 { crc32_r64_r64(mut a, SCRATCH_GPR, RAX) }
                else { crc32_r64_r8(mut a, SCRATCH_GPR, RAX) }
                mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
                pop_r(mut a, RAX)
            }
        }
        return
    }

    if op == MOP_AESENC || op == MOP_AESENCLAST || op == MOP_PCLMUL ||
       op == MOP_SHA256MSG1 || op == MOP_SHA256MSG2
    {
        if dst < 0 { return }
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
        if op == MOP_AESENC { aesenc(mut a, SCRATCH_XMM0, bx) }
        else if op == MOP_AESENCLAST { aesenclast(mut a, SCRATCH_XMM0, bx) }
        else if op == MOP_PCLMUL { pclmulqdq(mut a, SCRATCH_XMM0, bx, m.in_imm[iid]) }
        else if op == MOP_SHA256MSG1 { sha256msg1(mut a, SCRATCH_XMM0, bx) }
        else { sha256msg2(mut a, SCRATCH_XMM0, bx) }
        store_xmm(mut a, m, ra, dst, SCRATCH_XMM0)
        return
    }

    if op == MOP_AESKEYGEN {
        if dst < 0 { return }
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        aeskeygenassist(mut a, dx, ax, m.in_imm[iid])
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_SHA256RNDS2 {
        if dst < 0 { return }
        let dloc = ra.vreg_loc[dst]
        let need_save_x0 = vc >= 0 && dloc != XMM0
        if need_save_x0 {
            // SCRATCH_XMM1 may be needed for a spilled second operand.
            if ra.uses_ymm { vmovdqu_yy(mut a, SCRATCH_XMM2, YMM0) }
            else { vmovdqu_xx(mut a, SCRATCH_XMM2, XMM0) }
        }
        load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
        var bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        if vc >= 0 {
            // If `b` was in XMM0, move `b` aside before setting XMM0 = wk
            if bx == XMM0 && !need_save_x0 {
                vmovdqu_xx(mut a, SCRATCH_XMM1, XMM0)
                bx = SCRATCH_XMM1
            } else if bx == XMM0 && need_save_x0 {
                bx = SCRATCH_XMM2
            }
            load_xmm_into(mut a, m, ra, vc, XMM0)
        }
        sha256rnds2(mut a, SCRATCH_XMM0, bx)
        if need_save_x0 {
            if ra.uses_ymm { vmovdqu_yy(mut a, YMM0, SCRATCH_XMM2) }
            else { vmovdqu_xx(mut a, XMM0, SCRATCH_XMM2) }
        }
        store_xmm(mut a, m, ra, dst, SCRATCH_XMM0)
        return
    }

    if op == MOP_RDTSC {
        if dst < 0 { return }
        let dloc = ra.vreg_loc[dst]
        if dloc != RAX { push_r(mut a, RAX) }
        if dloc != RDX { push_r(mut a, RDX) }
        rdtsc(mut a)
        shl_ri(mut a, RDX, 32)
        or_rr(mut a, RAX, RDX)
        store_gpr(mut a, ra, dst, RAX)
        if dloc != RDX { pop_r(mut a, RDX) }
        if dloc != RAX { pop_r(mut a, RAX) }
        return
    }

    if op == MOP_CPUID {
        let dloc = if dst >= 0 { ra.vreg_loc[dst] } else { -1 }
        if dloc != RAX { push_r(mut a, RAX) }
        if dloc != RBX { push_r(mut a, RBX) }
        if dloc != RCX { push_r(mut a, RCX) }
        if dloc != RDX { push_r(mut a, RDX) }
        if vc >= 0 && dloc != R10 { push_r(mut a, R10) }
        var pc = pc_new()
        if vc >= 0 {
            pc_add(mut pc, PC_GPR, R10, pc_vreg_kind(m, ra, vc), pc_vreg_val(ra, vc))
        }
        pc_add(mut pc, PC_GPR, RAX, pc_vreg_kind(m, ra, va), pc_vreg_val(ra, va))
        if vb >= 0 {
            pc_add(mut pc, PC_GPR, RCX, pc_vreg_kind(m, ra, vb), pc_vreg_val(ra, vb))
        } else {
            pc_add(mut pc, PC_GPR, RCX, PC_IMM64, 0)
        }
        x64_emit_parallel_copies(mut a, pc)
        cpuid(mut a)
        if vc >= 0 {
            mov_m32_r(mut a, R10, 0, RAX)
            mov_m32_r(mut a, R10, 4, RBX)
            mov_m32_r(mut a, R10, 8, RCX)
            mov_m32_r(mut a, R10, 12, RDX)
            if dloc != R10 { pop_r(mut a, R10) }
        }
        let which = m.in_sub[iid]
        let out_r =
            if which == 1 { RBX }
            else if which == 2 { RCX }
            else if which == 3 { RDX }
            else { RAX }
        store_gpr(mut a, ra, dst, out_r)
        if dloc != RDX { pop_r(mut a, RDX) }
        if dloc != RCX { pop_r(mut a, RCX) }
        if dloc != RBX { pop_r(mut a, RBX) }
        if dloc != RAX { pop_r(mut a, RAX) }
    }
}

// ===========================================================================
// 11. Full 128-bit XMM & 256-bit AVX2/FMA3/F16C SIMD Lowering
// ===========================================================================

// AVX2 has word shifts but no byte shift. Mask the bits that would
// otherwise leak between neighbors in the same 16-bit word.
fn emit_byte_shift(mut a: X64Asm, wide: bool, left: bool, dst: i64, src: i64, count: i64) {
    let mask = if left { (255 << count) & 255 } else { 255 >> count }
    vpshiftw(mut a, wide, left, dst, src, count)
    mov_ri64(mut a, SCRATCH_GPR, mask)
    movd_xr(mut a, SCRATCH_XMM2, SCRATCH_GPR)
    if wide {
        vpbroadcastb(mut a, SCRATCH_XMM2, SCRATCH_XMM2)
        vpand(mut a, dst, dst, SCRATCH_XMM2)
    } else {
        vpbroadcastb_128(mut a, SCRATCH_XMM2, SCRATCH_XMM2)
        vpand_128(mut a, dst, dst, SCRATCH_XMM2)
    }
}

fn isel_vector_shift(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let sub = m.in_sub[iid]
    let wide = vsub_is_256(sub)
    let bytes = vsub_lane_bytes(sub)
    let left = m.in_op[iid] == MOP_VSHL
    let arith = !left && m.in_imm[iid] == 1
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
    let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
    if bytes == 1 {
        // A constant count splat (e.g. extracting high nibbles) only needs
        // one masked word shift regardless of the number of lanes.
        let db = m.vreg_def[vb]
        if db >= 0 && m.in_op[db] == MOP_VSPLAT {
            let scalar = m.in_a[db]
            let ds = m.vreg_def[scalar]
            if ds >= 0 && m.in_op[ds] == MOP_CONST_I64 {
                emit_byte_shift(mut a, wide, left, dx, ax, m.in_imm[ds] & 7)
                store_xmm(mut a, m, ra, dst, dx)
                return
            }
        }
        // A variable count is a three-stage barrel shifter. Move the relevant
        // count bit to each byte's MSB for VPBLENDVB, preserving lane order.
        var input = ax
        var i = 0
        while i < 3 {
            emit_byte_shift(mut a, wide, left, SCRATCH_XMM1, input, 1 << i)
            let counts = load_xmm(mut a, m, ra, vb, SCRATCH_XMM2)
            vpshiftw(mut a, wide, true, SCRATCH_XMM2, counts, 7 - i)
            let output = if i == 2 { dx } else { SCRATCH_XMM0 }
            if wide { vpblendvb(mut a, output, input, SCRATCH_XMM1, SCRATCH_XMM2) }
            else { vpblendvb_128(mut a, output, input, SCRATCH_XMM1, SCRATCH_XMM2) }
            input = output
            i += 1
        }
    } else {
        // Mask counts to Grace's lane width; x86 saturates unmasked counts.
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        mov_ri64(mut a, SCRATCH_GPR, bytes * 8 - 1)
        movd_xr(mut a, SCRATCH_XMM2, SCRATCH_GPR)
        if wide {
            if bytes == 4 { vpbroadcastd(mut a, SCRATCH_XMM2, SCRATCH_XMM2) }
            else { vpbroadcastq(mut a, SCRATCH_XMM2, SCRATCH_XMM2) }
            vpand(mut a, SCRATCH_XMM1, bx, SCRATCH_XMM2)
        } else {
            if bytes == 4 { vpbroadcastd_128(mut a, SCRATCH_XMM2, SCRATCH_XMM2) }
            else { vpbroadcastq_128(mut a, SCRATCH_XMM2, SCRATCH_XMM2) }
            vpand_128(mut a, SCRATCH_XMM1, bx, SCRATCH_XMM2)
        }
        if arith && bytes == 8 {
            // AVX2 lacks VPSRAVQ. Complement negative inputs around a
            // logical shift to fill the vacated high bits with ones.
            if wide { vpxor(mut a, SCRATCH_XMM2, SCRATCH_XMM2, SCRATCH_XMM2) }
            else { vpxor_128(mut a, SCRATCH_XMM2, SCRATCH_XMM2, SCRATCH_XMM2) }
            vpcmpq(mut a, wide, true, SCRATCH_XMM2, SCRATCH_XMM2, ax)
            if wide { vpxor(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM2) }
            else { vpxor_128(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM2) }
            vpshiftv(mut a, wide, true, false, false, SCRATCH_XMM0, SCRATCH_XMM0, SCRATCH_XMM1)
            if wide { vpxor(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
            else { vpxor_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
        } else {
            vpshiftv(mut a, wide, bytes == 8, left, arith, dx, ax, SCRATCH_XMM1)
        }
    }
    store_xmm(mut a, m, ra, dst, dx)
}

// AVX2 does not provide packed integer division. Keep all precision by
// performing one exact hardware division per lane. Extending narrow signed
// lanes to i64 makes INT32_MIN / -1 safe before narrowing the result.
fn isel_vector_int_div(mut a: X64Asm, ra: RegAllocResult, sub: i64, dx: i64, ax: i64, bx: i64) {
    let wide = vsub_is_256(sub)
    let bytes = vsub_lane_bytes(sub)
    if wide {
        vmovdqu_my(mut a, RBP, ra.scratch_off, ax)
        vmovdqu_my(mut a, RBP, ra.scratch_off + 32, bx)
    } else {
        vmovdqu_mx(mut a, RBP, ra.scratch_off, ax)
        vmovdqu_mx(mut a, RBP, ra.scratch_off + 32, bx)
    }
    push_r(mut a, RAX)
    push_r(mut a, RDX)
    let zero = x64_new_label(mut a)
    let done = x64_new_label(mut a)
    var lane = 0
    while lane < mir_vsub_lane_count(sub) {
        let off = ra.scratch_off + lane * bytes
        if bytes == 1 {
            movzx_r64_m8(mut a, RAX, RBP, off)
            movzx_r64_m8(mut a, SCRATCH_GPR, RBP, off + 32)
        } else if bytes == 4 {
            movsx_r64_m32(mut a, RAX, RBP, off)
            movsx_r64_m32(mut a, SCRATCH_GPR, RBP, off + 32)
        } else {
            mov_rm(mut a, RAX, RBP, off)
            mov_rm(mut a, SCRATCH_GPR, RBP, off + 32)
        }
        test_rr(mut a, SCRATCH_GPR, SCRATCH_GPR)
        jcc_lbl(mut a, XCC_E, zero)
        if bytes == 8 {
            // NEG wraps INT64_MIN, whereas IDIV would raise #DE for this case.
            let divide = x64_new_label(mut a)
            let store = x64_new_label(mut a)
            cmp_ri(mut a, SCRATCH_GPR, -1)
            jcc_lbl(mut a, XCC_NE, divide)
            neg_r(mut a, RAX)
            jmp_lbl(mut a, store)
            x64_bind_label(mut a, divide)
            cqo(mut a)
            idiv_r(mut a, SCRATCH_GPR)
            x64_bind_label(mut a, store)
            mov_mr(mut a, RBP, off, RAX)
        } else {
            cqo(mut a)
            idiv_r(mut a, SCRATCH_GPR)
            if bytes == 1 { mov_m8_r(mut a, RBP, off, RAX) }
            else { mov_m32_r(mut a, RBP, off, RAX) }
        }
        lane += 1
    }
    pop_r(mut a, RDX)
    pop_r(mut a, RAX)
    if wide { vmovdqu_ym(mut a, dx, RBP, ra.scratch_off) }
    else { vmovdqu_xm(mut a, dx, RBP, ra.scratch_off) }
    jmp_lbl(mut a, done)
    x64_bind_label(mut a, zero)
    if !a.windows && !a.darwin {
        mov_ri64(mut a, RDI, 101)
        mov_ri64(mut a, RAX, 231)
        syscall(mut a)
    }
    ud2(mut a)
    x64_bind_label(mut a, done)
}

fn isel_simd_op(mut a: X64Asm, m: MirMod, ra: RegAllocResult, iid: i64) {
    let op = m.in_op[iid]
    let sub = m.in_sub[iid]
    let ty = m.in_ty[iid]
    let dst = m.in_dst[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let vc = m.in_c[iid]
    let imm = m.in_imm[iid]
    let is_256 = vsub_is_256(sub) || ty == MT_V256

    if op == MOP_VSHR || op == MOP_VSHL {
        isel_vector_shift(mut a, m, ra, iid)
        return
    }

    if op == MOP_VLOAD {
        if dst < 0 { return }
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        let aoff = try_alloca_rbp_off(m, ra, va)
        if aoff < 0 && fits_i32(aoff + imm) {
            if is_256 { vmovdqu_ym(mut a, dx, RBP, aoff + imm) }
            else { vmovdqu_xm(mut a, dx, RBP, aoff + imm) }
        } else if fits_i32(imm) {
            let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
            if is_256 { vmovdqu_ym(mut a, dx, br, imm) }
            else { vmovdqu_xm(mut a, dx, br, imm) }
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, imm, SCRATCH_GPR)
            if is_256 { vmovdqu_ym(mut a, dx, SCRATCH_GPR, 0) }
            else { vmovdqu_xm(mut a, dx, SCRATCH_GPR, 0) }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VSTORE {
        let vec_256 = vsub_is_256(sub) || m.vreg_ty[vb] == MT_V256
        let vx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM0)
        let aoff = try_alloca_rbp_off(m, ra, va)
        if aoff < 0 && fits_i32(aoff + imm) {
            if vec_256 { vmovdqu_my(mut a, RBP, aoff + imm, vx) }
            else { vmovdqu_mx(mut a, RBP, aoff + imm, vx) }
        } else if fits_i32(imm) {
            let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
            if vec_256 { vmovdqu_my(mut a, br, imm, vx) }
            else { vmovdqu_mx(mut a, br, imm, vx) }
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, imm, SCRATCH_GPR)
            if vec_256 { vmovdqu_my(mut a, SCRATCH_GPR, 0, vx) }
            else { vmovdqu_mx(mut a, SCRATCH_GPR, 0, vx) }
        }
        return
    }

    if dst < 0 { return }

    if op == MOP_VSPLAT {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        // Put scalar into low lane of SCRATCH_XMM0
        if x64_ty_is_xmm(m.vreg_ty[va]) {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
        } else {
            let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
            movq_xr(mut a, SCRATCH_XMM0, ar)
        }
        if sub == VSUB_U8X16 { vpbroadcastb_128(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_U8X32 { vpbroadcastb(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_I32X4 { vpbroadcastd_128(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_I32X8 { vpbroadcastd(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_I64X2 || sub == VSUB_F64X2 { vpbroadcastq_128(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_I64X4 || sub == VSUB_F64X4 { vpbroadcastq(mut a, dx, SCRATCH_XMM0) }
        else if sub == VSUB_F32X4 { vbroadcastss_128(mut a, dx, SCRATCH_XMM0) }
        else { vbroadcastss(mut a, dx, SCRATCH_XMM0) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if (op == MOP_VADD || op == MOP_VSUB) && imm == 1 && vsub_lane_bytes(sub) == 1 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if op == MOP_VADD { vpaddusb(mut a, is_256, dx, ax, bx) }
        else { vpsubusb(mut a, is_256, dx, ax, bx) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VADD {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_U8X16 { vpaddb_128(mut a, dx, ax, bx) }
        else if sub == VSUB_U8X32 { vpaddb(mut a, dx, ax, bx) }
        else if sub == VSUB_I32X4 { vpaddd_128(mut a, dx, ax, bx) }
        else if sub == VSUB_I32X8 { vpaddd(mut a, dx, ax, bx) }
        else if sub == VSUB_I64X2 { vpaddq_128(mut a, dx, ax, bx) }
        else if sub == VSUB_I64X4 { vpaddq(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X4 { vaddps_128(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X8 { vaddps(mut a, dx, ax, bx) }
        else if sub == VSUB_F64X2 { vaddpd_128(mut a, dx, ax, bx) }
        else { vaddpd(mut a, dx, ax, bx) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VSUB {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_U8X16 { vpsubb_128(mut a, dx, ax, bx) }
        else if sub == VSUB_U8X32 { vpsubb(mut a, dx, ax, bx) }
        else if sub == VSUB_I32X4 { vpsubd_128(mut a, dx, ax, bx) }
        else if sub == VSUB_I32X8 { vpsubd(mut a, dx, ax, bx) }
        else if sub == VSUB_I64X2 { vpsubq_128(mut a, dx, ax, bx) }
        else if sub == VSUB_I64X4 { vpsubq(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X4 { vsubps_128(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X8 { vsubps(mut a, dx, ax, bx) }
        else if sub == VSUB_F64X2 { vsubpd_128(mut a, dx, ax, bx) }
        else { vsubpd(mut a, dx, ax, bx) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VMUL {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if vsub_lane_bytes(sub) == 1 {
            // Multiply even bytes in place and odd bytes after a word shift.
            vpmullw(mut a, is_256, SCRATCH_XMM2, ax, bx)
            vpshiftw(mut a, is_256, true, SCRATCH_XMM2, SCRATCH_XMM2, 8)
            vpshiftw(mut a, is_256, false, SCRATCH_XMM2, SCRATCH_XMM2, 8)
            vpshiftw(mut a, is_256, false, SCRATCH_XMM0, ax, 8)
            vpshiftw(mut a, is_256, false, SCRATCH_XMM1, bx, 8)
            vpmullw(mut a, is_256, SCRATCH_XMM0, SCRATCH_XMM0, SCRATCH_XMM1)
            vpshiftw(mut a, is_256, true, SCRATCH_XMM0, SCRATCH_XMM0, 8)
            if is_256 { vpor(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
            else { vpor_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
        }
        else if sub == VSUB_I32X4 { vpmulld_128(mut a, dx, ax, bx) }
        else if sub == VSUB_I32X8 { vpmulld(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X4 { vmulps_128(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X8 { vmulps(mut a, dx, ax, bx) }
        else if sub == VSUB_F64X2 { vmulpd_128(mut a, dx, ax, bx) }
        else if sub == VSUB_F64X4 { vmulpd(mut a, dx, ax, bx) }
        else {
            // Lane-wise 64-bit integer multiply for I64X2 / I64X4 via 64B scratch slot
            let lanes = if sub == VSUB_I64X4 { 4 } else { 2 }
            if lanes == 4 {
                vmovdqu_my(mut a, RBP, ra.scratch_off, ax)
                vmovdqu_my(mut a, RBP, ra.scratch_off + 32, bx)
            } else {
                vmovdqu_mx(mut a, RBP, ra.scratch_off, ax)
                vmovdqu_mx(mut a, RBP, ra.scratch_off + 32, bx)
            }
            push_r(mut a, RAX)
            var li: i64 = 0
            while li < lanes {
                mov_rm(mut a, RAX, RBP, ra.scratch_off + li * 8)
                mov_rm(mut a, SCRATCH_GPR, RBP, ra.scratch_off + 32 + li * 8)
                imul_rr(mut a, RAX, SCRATCH_GPR)
                mov_mr(mut a, RBP, ra.scratch_off + li * 8, RAX)
                li += 1
            }
            pop_r(mut a, RAX)
            if lanes == 4 { vmovdqu_ym(mut a, dx, RBP, ra.scratch_off) }
            else { vmovdqu_xm(mut a, dx, RBP, ra.scratch_off) }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VDIV {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if !vsub_is_float(sub) { isel_vector_int_div(mut a, ra, sub, dx, ax, bx) }
        else if sub == VSUB_F32X4 { vdivps_128(mut a, dx, ax, bx) }
        else if sub == VSUB_F32X8 { vdivps(mut a, dx, ax, bx) }
        else if sub == VSUB_F64X2 { vdivpd_128(mut a, dx, ax, bx) }
        else { vdivpd(mut a, dx, ax, bx) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VFMA {
        // dst = a * b + c using `vfmadd231* dst, a, b`
        let dloc = ra.vreg_loc[dst]
        let aloc = ra.vreg_loc[va]
        let bloc = ra.vreg_loc[vb]
        if dloc >= 0 && dloc != aloc && dloc != bloc {
            load_xmm_into(mut a, m, ra, vc, dloc)
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, dloc, ax, bx) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, dloc, ax, bx) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, dloc, ax, bx) }
            else { vfmadd231pd(mut a, dloc, ax, bx) }
        } else if dloc >= 0 {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, dloc)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231pd(mut a, dloc, SCRATCH_XMM0, SCRATCH_XMM1) }
        } else {
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM2)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231pd(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM2)
        }
        return
    }

    if op == MOP_VMIN || op == MOP_VMAX {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_I64X2 || sub == VSUB_I64X4 {
            let lhs = if op == MOP_VMIN { bx } else { ax }
            let rhs = if op == MOP_VMIN { ax } else { bx }
            vpcmpq(mut a, is_256, true, SCRATCH_XMM2, lhs, rhs)
            if is_256 { vpblendvb(mut a, dx, bx, ax, SCRATCH_XMM2) }
            else { vpblendvb_128(mut a, dx, bx, ax, SCRATCH_XMM2) }
        } else if op == MOP_VMIN {
            if sub == VSUB_U8X16 { vpminub_128(mut a, dx, ax, bx) }
            else if sub == VSUB_U8X32 { vpminub(mut a, dx, ax, bx) }
            else if sub == VSUB_I32X4 { vpminsd_128(mut a, dx, ax, bx) }
            else if sub == VSUB_I32X8 { vpminsd(mut a, dx, ax, bx) }
            else if sub == VSUB_F32X4 { vminps_128(mut a, dx, ax, bx) }
            else if sub == VSUB_F32X8 { vminps(mut a, dx, ax, bx) }
            else if sub == VSUB_F64X2 { vminpd_128(mut a, dx, ax, bx) }
            else { vminpd(mut a, dx, ax, bx) }
        } else {
            if sub == VSUB_U8X16 { vpmaxub_128(mut a, dx, ax, bx) }
            else if sub == VSUB_U8X32 { vpmaxub(mut a, dx, ax, bx) }
            else if sub == VSUB_I32X4 { vpmaxsd_128(mut a, dx, ax, bx) }
            else if sub == VSUB_I32X8 { vpmaxsd(mut a, dx, ax, bx) }
            else if sub == VSUB_F32X4 { vmaxps_128(mut a, dx, ax, bx) }
            else if sub == VSUB_F32X8 { vmaxps(mut a, dx, ax, bx) }
            else if sub == VSUB_F64X2 { vmaxpd_128(mut a, dx, ax, bx) }
            else { vmaxpd(mut a, dx, ax, bx) }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VSQRT {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_F32X4 { vsqrtps_128(mut a, dx, ax) }
        else if sub == VSUB_F32X8 { vsqrtps(mut a, dx, ax) }
        else if sub == VSUB_F64X2 { vsqrtpd_128(mut a, dx, ax) }
        else { vsqrtpd(mut a, dx, ax) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VABS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_F32X4 || sub == VSUB_F32X8 {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFF)
            movd_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
            if is_256 {
                vpbroadcastd(mut a, SCRATCH_XMM1, SCRATCH_XMM1)
                vpand(mut a, dx, ax, SCRATCH_XMM1)
            } else {
                vpbroadcastd_128(mut a, SCRATCH_XMM1, SCRATCH_XMM1)
                vpand_128(mut a, dx, ax, SCRATCH_XMM1)
            }
        } else if sub == VSUB_F64X2 || sub == VSUB_F64X4 {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFFFFFFFFFF)
            movq_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
            if is_256 {
                vpbroadcastq(mut a, SCRATCH_XMM1, SCRATCH_XMM1)
                vpand(mut a, dx, ax, SCRATCH_XMM1)
            } else {
                vpbroadcastq_128(mut a, SCRATCH_XMM1, SCRATCH_XMM1)
                vpand_128(mut a, dx, ax, SCRATCH_XMM1)
            }
        } else if sub == VSUB_I32X4 {
            vpxor_128(mut a, SCRATCH_XMM1, SCRATCH_XMM1, SCRATCH_XMM1)
            vpsubd_128(mut a, SCRATCH_XMM1, SCRATCH_XMM1, ax)
            vpmaxsd_128(mut a, dx, ax, SCRATCH_XMM1)
        } else {
            vpxor(mut a, SCRATCH_XMM1, SCRATCH_XMM1, SCRATCH_XMM1)
            vpsubd(mut a, SCRATCH_XMM1, SCRATCH_XMM1, ax)
            vpmaxsd(mut a, dx, ax, SCRATCH_XMM1)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VAND || op == MOP_VOR || op == MOP_VXOR {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if op == MOP_VAND {
            if is_256 { vpand(mut a, dx, ax, bx) } else { vpand_128(mut a, dx, ax, bx) }
        } else if op == MOP_VOR {
            if is_256 { vpor(mut a, dx, ax, bx) } else { vpor_128(mut a, dx, ax, bx) }
        } else {
            if is_256 { vpxor(mut a, dx, ax, bx) } else { vpxor_128(mut a, dx, ax, bx) }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VCMP {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        let pred = mir_cc_to_vcmp(imm)
        if sub == VSUB_F32X4 {
            vcmpps_128(mut a, dx, ax, bx, pred)
        } else if sub == VSUB_F32X8 {
            vcmpps(mut a, dx, ax, bx, pred)
        } else if sub == VSUB_F64X2 || sub == VSUB_F64X4 {
            emit_vcmppd(mut a, is_256, dx, ax, bx, pred)
        } else {
            let nbytes = vsub_lane_bytes(sub)
            let equal = imm == CC_EQ || imm == CC_NE
            var invert = imm == CC_NE || imm == CC_SGE || imm == CC_SLE || imm == CC_UGE || imm == CC_ULE
            let swap = imm == CC_SLT || imm == CC_SGE || imm == CC_ULT || imm == CC_UGE
            let lhs = if swap { bx } else { ax }
            let rhs = if swap { ax } else { bx }
            if nbytes == 1 && imm >= CC_ULT {
                // max(lhs,rhs) == rhs iff lhs <= rhs, for unsigned lanes.
                if is_256 {
                    vpmaxub(mut a, SCRATCH_XMM2, lhs, rhs)
                    vpcmpeqb(mut a, dx, SCRATCH_XMM2, rhs)
                } else {
                    vpmaxub_128(mut a, SCRATCH_XMM2, lhs, rhs)
                    vpcmpeqb_128(mut a, dx, SCRATCH_XMM2, rhs)
                }
                invert = !invert
            } else if nbytes == 1 {
                if !equal { vpcmpgtb(mut a, is_256, dx, lhs, rhs) }
                else if is_256 { vpcmpeqb(mut a, dx, lhs, rhs) }
                else { vpcmpeqb_128(mut a, dx, lhs, rhs) }
            } else if nbytes == 4 {
                if equal && is_256 { vpcmpeqd(mut a, dx, lhs, rhs) }
                else if equal { vpcmpeqd_128(mut a, dx, lhs, rhs) }
                else if is_256 { vpcmpgtd(mut a, dx, lhs, rhs) }
                else { vpcmpgtd_128(mut a, dx, lhs, rhs) }
            } else {
                vpcmpq(mut a, is_256, !equal, dx, lhs, rhs)
            }
            if invert {
                if is_256 {
                    vpcmpeqd(mut a, SCRATCH_XMM2, dx, dx)
                    vpxor(mut a, dx, dx, SCRATCH_XMM2)
                } else {
                    vpcmpeqd_128(mut a, SCRATCH_XMM2, dx, dx)
                    vpxor_128(mut a, dx, dx, SCRATCH_XMM2)
                }
            }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VBLEND {
        // MIR operands are (mask, if_true, if_false). Hardware selects its
        // second source whenever the corresponding mask bit is set.
        let mask = load_xmm(mut a, m, ra, va, SCRATCH_XMM2)
        let t = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let f = load_xmm(mut a, m, ra, vc, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_256 { vpblendvb(mut a, dx, f, t, mask) }
        else { vpblendvb_128(mut a, dx, f, t, mask) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VMOVEMASK {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        if vsub_lane_bytes(sub) == 8 { vmovmskpd(mut a, is_256, dr, ax) }
        else if sub == VSUB_F32X4 || sub == VSUB_I32X4 { vmovmskps_128(mut a, dr, ax) }
        else if sub == VSUB_F32X8 || sub == VSUB_I32X8 { vmovmskps(mut a, dr, ax) }
        else if is_256 { vpmovmskb(mut a, dr, ax) }
        else { vpmovmskb_128(mut a, dr, ax) }
        store_gpr(mut a, ra, dst, dr)
        return
    }

    if op == MOP_VSHUF {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = if vb >= 0 { load_xmm(mut a, m, ra, vb, SCRATCH_XMM1) } else { ax }
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if sub == VSUB_F32X4 {
            vshufps_128(mut a, dx, ax, bx, imm)
        } else if sub == VSUB_F32X8 {
            vshufps(mut a, dx, ax, bx, imm)
        } else if is_256 {
            vpshufb(mut a, dx, ax, bx)
        } else {
            vpshufb_128(mut a, dx, ax, bx)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VMADDUBSW || op == MOP_VMADDWD {
        // Widen before multiplication. Direct VPMADDUBSW would saturate sums
        // outside [-32768, 32767] even though the API returns i32 lanes.
        let signed = op == MOP_VMADDWD
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        let both_halves = m.vreg_ty[va] == MT_V256
        vpmovbw(mut a, signed, SCRATCH_XMM0, ax)
        vpmovbw(mut a, true, SCRATCH_XMM1, bx)
        vpmaddwd(mut a, SCRATCH_XMM2, SCRATCH_XMM0, SCRATCH_XMM1)
        if both_halves {
            // The allocated inputs are still live until the destination is
            // written. For a spill, read just its upper half from its slot.
            if ra.vreg_loc[va] < 0 { vmovdqu_xm(mut a, SCRATCH_XMM0, RBP, ra.vreg_spill_off[va] + 16) }
            else { vextracti128(mut a, SCRATCH_XMM0, ax, 1) }
            if ra.vreg_loc[vb] < 0 { vmovdqu_xm(mut a, SCRATCH_XMM1, RBP, ra.vreg_spill_off[vb] + 16) }
            else { vextracti128(mut a, SCRATCH_XMM1, bx, 1) }
            vpmovbw(mut a, signed, SCRATCH_XMM0, SCRATCH_XMM0)
            vpmovbw(mut a, true, SCRATCH_XMM1, SCRATCH_XMM1)
            vpmaddwd(mut a, SCRATCH_XMM0, SCRATCH_XMM0, SCRATCH_XMM1)
            vpaddd(mut a, dx, SCRATCH_XMM2, SCRATCH_XMM0)
            store_xmm(mut a, m, ra, dst, dx)
        } else {
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM2)
        }
        return
    }

    if op == MOP_VPACK {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if vb >= 0 && sub == VSUB_U8X16 {
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            vinserti128(mut a, dx, ax, bx, 1)
        } else if vb >= 0 {
            // Truncate to a byte first. Each AVX2 pack works within 128-bit
            // halves, so reorder 64-bit chunks after each packing step.
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            if sub == VSUB_I32X8 {
                mov_ri64(mut a, SCRATCH_GPR, 255)
                movd_xr(mut a, SCRATCH_XMM2, SCRATCH_GPR)
                vpbroadcastd(mut a, SCRATCH_XMM2, SCRATCH_XMM2)
                vpand(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM2)
                vpand(mut a, SCRATCH_XMM1, bx, SCRATCH_XMM2)
                vpackusdw(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM1)
            } else {
                vpackuswb(mut a, dx, ax, bx)
            }
            vpermq(mut a, dx, dx, 0xD8)
        } else if m.vreg_ty[va] == MT_V256 {
            vcvtps2ph(mut a, dx, ax, ROUND_NEAREST)
        } else {
            vcvtps2ph_128(mut a, dx, ax, ROUND_NEAREST)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VWIDEN {
        var ax = SCRATCH_XMM0
        if x64_ty_is_xmm(m.vreg_ty[va]) {
            ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        } else {
            let bits = load_gpr(mut a, ra, va, SCRATCH_GPR)
            movq_xr(mut a, ax, bits)
        }
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        let signed = (imm & 1) != 0
        if imm == 4 {
            if vsub_is_float(sub) { vcvtdq2ps(mut a, is_256, dx, ax) }
            else { vcvttps2dq(mut a, is_256, dx, ax) }
        } else if sub == VSUB_F32X8 {
            vcvtph2ps(mut a, dx, ax)
        } else if sub == VSUB_F32X4 {
            vcvtph2ps_128(mut a, dx, ax)
        } else if (imm & 2) != 0 {
            vpmovwd(mut a, is_256, signed, dx, ax)
        } else if is_256 {
            if signed { vpmovsxbd(mut a, dx, ax) } else { vpmovzxbd(mut a, dx, ax) }
        } else {
            if signed { vpmovsxbd_128(mut a, dx, ax) } else { vpmovzxbd_128(mut a, dx, ax) }
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VEXTRACT {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let lane = imm
        let lbytes = vsub_lane_bytes(sub)
        let is_flt = vsub_is_float(sub)
        // Lane 0 register fast path (zero memory traffic!)
        if lane == 0 {
            if is_flt {
                let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
                if lbytes == 4 { movss_xx(mut a, dx, ax) } else { movsd_xx(mut a, dx, ax) }
                if lbytes == 4 && ty == MT_F64 { cvtss2sd(mut a, dx, dx) }
                store_xmm(mut a, m, ra, dst, dx)
            } else {
                let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
                if lbytes == 8 { movq_rx(mut a, dr, ax) }
                else if lbytes == 4 { movd_rx(mut a, dr, ax); movsx_r64_r32(mut a, dr, dr) }
                else { movd_rx(mut a, dr, ax); and_ri(mut a, dr, 0xFF) }
                store_gpr(mut a, ra, dst, dr)
            }
            return
        }
        // Arbitrary lane via frame scratch area
        if is_256 { vmovdqu_my(mut a, RBP, ra.scratch_off, ax) }
        else { vmovdqu_mx(mut a, RBP, ra.scratch_off, ax) }
        let loff = ra.scratch_off + lane * lbytes
        if is_flt {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if lbytes == 4 { movss_xm(mut a, dx, RBP, loff) }
            else { movsd_xm(mut a, dx, RBP, loff) }
            if lbytes == 4 && ty == MT_F64 { cvtss2sd(mut a, dx, dx) }
            store_xmm(mut a, m, ra, dst, dx)
        } else {
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            if lbytes == 8 { mov_rm(mut a, dr, RBP, loff) }
            else if lbytes == 4 { movsx_r64_m32(mut a, dr, RBP, loff) }
            else { movzx_r64_m8(mut a, dr, RBP, loff) }
            store_gpr(mut a, ra, dst, dr)
        }
        return
    }

    if op == MOP_VINSERT {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let lbytes = vsub_lane_bytes(sub)
        let loff = ra.scratch_off + imm * lbytes
        if is_256 { vmovdqu_my(mut a, RBP, ra.scratch_off, ax) }
        else { vmovdqu_mx(mut a, RBP, ra.scratch_off, ax) }
        if vsub_is_float(sub) {
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            if lbytes == 4 { movss_mx(mut a, RBP, loff, bx) }
            else { movsd_mx(mut a, RBP, loff, bx) }
        } else {
            let br = load_gpr(mut a, ra, vb, SCRATCH_GPR)
            if lbytes == 8 { mov_mr(mut a, RBP, loff, br) }
            else if lbytes == 4 { mov_m32_r(mut a, RBP, loff, br) }
            else { mov_m8_r(mut a, RBP, loff, br) }
        }
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_256 { vmovdqu_ym(mut a, dx, RBP, ra.scratch_off) }
        else { vmovdqu_xm(mut a, dx, RBP, ra.scratch_off) }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VREDUCE {
        // Horizontal lane reduction (`imm`: 0=sum, 1=min, 2=max)
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let vec_256 = vsub_is_256(sub) || m.vreg_ty[va] == MT_V256

        if imm == 0 && !vsub_is_float(sub) {
            // VPSADBW widens groups of eight unsigned bytes. For signed i32
            // lanes, widen to i64 before the first add so large sums are exact.
            var sums = ax
            var four = vec_256
            if vsub_lane_bytes(sub) == 1 {
                vpxor(mut a, SCRATCH_XMM1, SCRATCH_XMM1, SCRATCH_XMM1)
                vpsadbw(mut a, vec_256, SCRATCH_XMM0, ax, SCRATCH_XMM1)
                sums = SCRATCH_XMM0
            } else if vsub_lane_bytes(sub) == 4 {
                if vec_256 {
                    vextracti128(mut a, SCRATCH_XMM1, ax, 1)
                    vpmovsxdq(mut a, SCRATCH_XMM1, SCRATCH_XMM1)
                }
                vpmovsxdq(mut a, SCRATCH_XMM0, ax)
                if vec_256 { vpaddq(mut a, SCRATCH_XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
                sums = SCRATCH_XMM0
                four = true
            }
            if four {
                vextracti128(mut a, SCRATCH_XMM1, sums, 1)
                vpaddq_128(mut a, SCRATCH_XMM0, sums, SCRATCH_XMM1)
                sums = SCRATCH_XMM0
            }
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            vshufps_128(mut a, SCRATCH_XMM1, sums, sums, 0x4E)
            vpaddq_128(mut a, SCRATCH_XMM0, sums, SCRATCH_XMM1)
            movq_rx(mut a, dr, SCRATCH_XMM0)
            store_gpr(mut a, ra, dst, dr)
            return
        }

        // Hardware AVX fast paths for float horizontal sum (`imm == 0`)
        if imm == 0 && sub == VSUB_F32X8 {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            vextractf128(mut a, SCRATCH_XMM1, ax, 1)
            vaddps_128(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM1)
            vhaddps_128(mut a, SCRATCH_XMM0, SCRATCH_XMM0, SCRATCH_XMM0)
            vhaddps_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM0)
            if ty == MT_F64 { cvtss2sd(mut a, dx, dx) }
            store_xmm(mut a, m, ra, dst, dx)
            return
        }
        if imm == 0 && sub == VSUB_F32X4 {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            vhaddps_128(mut a, SCRATCH_XMM0, ax, ax)
            vhaddps_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM0)
            if ty == MT_F64 { cvtss2sd(mut a, dx, dx) }
            store_xmm(mut a, m, ra, dst, dx)
            return
        }
        if imm == 0 && (sub == VSUB_F64X4 || sub == VSUB_F64X2) {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if vec_256 {
                vextractf128(mut a, SCRATCH_XMM1, ax, 1)
                vaddpd_128(mut a, dx, ax, SCRATCH_XMM1)
            } else if dx != ax {
                movsd_xx(mut a, dx, ax)
            }
            let pair = if vec_256 { dx } else { ax }
            vshufps_128(mut a, SCRATCH_XMM1, pair, pair, 0x4E)
            addsd(mut a, dx, SCRATCH_XMM1)
            store_xmm(mut a, m, ra, dst, dx)
            return
        }

        // General unrolled reduction via frame scratch area (covers ALL VSUB_* & sum/min/max)
        if vec_256 { vmovdqu_my(mut a, RBP, ra.scratch_off, ax) }
        else { vmovdqu_mx(mut a, RBP, ra.scratch_off, ax) }
        let lanes = mir_vsub_lane_count(sub)
        let lbytes = vsub_lane_bytes(sub)

        if vsub_is_float(sub) {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if lbytes == 4 { movss_xm(mut a, dx, RBP, ra.scratch_off) }
            else { movsd_xm(mut a, dx, RBP, ra.scratch_off) }
            var li: i64 = 1
            while li < lanes {
                let loff = ra.scratch_off + li * lbytes
                if lbytes == 4 {
                    movss_xm(mut a, SCRATCH_XMM1, RBP, loff)
                    if imm == 1 { vminps_128(mut a, dx, dx, SCRATCH_XMM1) }
                    else if imm == 2 { vmaxps_128(mut a, dx, dx, SCRATCH_XMM1) }
                    else { addss(mut a, dx, SCRATCH_XMM1) }
                } else {
                    movsd_xm(mut a, SCRATCH_XMM1, RBP, loff)
                    if imm == 1 { minsd(mut a, dx, SCRATCH_XMM1) }
                    else if imm == 2 { maxsd(mut a, dx, SCRATCH_XMM1) }
                    else { addsd(mut a, dx, SCRATCH_XMM1) }
                }
                li += 1
            }
            if lbytes == 4 && ty == MT_F64 { cvtss2sd(mut a, dx, dx) }
            store_xmm(mut a, m, ra, dst, dx)
        } else {
            let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
            let need_aux = dr == SCRATCH_GPR
            if need_aux { push_r(mut a, RAX) }
            let acc = if need_aux { RAX } else { dr }
            if lbytes == 8 { mov_rm(mut a, acc, RBP, ra.scratch_off) }
            else if lbytes == 4 { movsx_r64_m32(mut a, acc, RBP, ra.scratch_off) }
            else { movzx_r64_m8(mut a, acc, RBP, ra.scratch_off) }
            var li: i64 = 1
            while li < lanes {
                let loff = ra.scratch_off + li * lbytes
                if lbytes == 8 { mov_rm(mut a, SCRATCH_GPR, RBP, loff) }
                else if lbytes == 4 { movsx_r64_m32(mut a, SCRATCH_GPR, RBP, loff) }
                else { movzx_r64_m8(mut a, SCRATCH_GPR, RBP, loff) }
                if imm == 1 {
                    cmp_rr(mut a, SCRATCH_GPR, acc)
                    cmovcc_rr(mut a, XCC_L, acc, SCRATCH_GPR)
                } else if imm == 2 {
                    cmp_rr(mut a, SCRATCH_GPR, acc)
                    cmovcc_rr(mut a, XCC_G, acc, SCRATCH_GPR)
                } else {
                    add_rr(mut a, acc, SCRATCH_GPR)
                }
                li += 1
            }
            if need_aux {
                mov_mr(mut a, RBP, ra.vreg_spill_off[dst], RAX)
                pop_r(mut a, RAX)
            }
        }
    }
}

// ===========================================================================
// 12. Terminators (JMP, BR, BR_ICMP, RET, TAILCALL*, TRAP, UNREACHABLE)
// ===========================================================================

fn emit_cond_branch_with_phis(
    mut a: X64Asm,
    m: MirMod,
    ra: RegAllocResult,
    bb: i64,
    next_bb: i64,
    xcc: i64,
    tbb: i64,
    fbb: i64,
    rpo_idx: HashMap,
    bb_lbls: Vec[i64],
) {
    let t_lbl = bb_lbls[rpo_idx.get_or(tbb, -1)]
    let f_lbl = bb_lbls[rpo_idx.get_or(fbb, -1)]
    let need_t = phi_edge_needs_copy(m, ra, bb, tbb)
    let need_f = phi_edge_needs_copy(m, ra, bb, fbb)

    // Case 1: Neither edge needs PHI copies (optimal fallthrough!)
    if !need_t && !need_f {
        if tbb == next_bb {
            jcc_lbl(mut a, xcc_invert(xcc), f_lbl)
        } else if fbb == next_bb {
            jcc_lbl(mut a, xcc, t_lbl)
        } else {
            jcc_lbl(mut a, xcc, t_lbl)
            jmp_lbl(mut a, f_lbl)
        }
        return
    }

    // Case 2: Only false edge needs PHI copies (inline false trampoline)
    if !need_t && need_f {
        jcc_lbl(mut a, xcc, t_lbl)
        emit_phi_edge_copies(mut a, m, ra, bb, fbb)
        if fbb != next_bb {
            jmp_lbl(mut a, f_lbl)
        }
        return
    }

    // Case 3: Only true edge needs PHI copies (inline true trampoline)
    if need_t && !need_f {
        jcc_lbl(mut a, xcc_invert(xcc), f_lbl)
        emit_phi_edge_copies(mut a, m, ra, bb, tbb)
        if tbb != next_bb {
            jmp_lbl(mut a, t_lbl)
        }
        return
    }

    // Case 4: Both edges need PHI copies (split both critical edges inline!)
    let lbl_true_edge = x64_new_label(mut a)
    jcc_lbl(mut a, xcc, lbl_true_edge)
    emit_phi_edge_copies(mut a, m, ra, bb, fbb)
    jmp_lbl(mut a, f_lbl)
    x64_bind_label(mut a, lbl_true_edge)
    emit_phi_edge_copies(mut a, m, ra, bb, tbb)
    if tbb != next_bb {
        jmp_lbl(mut a, t_lbl)
    }
}

fn isel_terminator(
    mut a: X64Asm,
    m: MirMod,
    ra: RegAllocResult,
    bb: i64,
    next_bb: i64,
    iid: i64,
    rpo_idx: HashMap,
    bb_lbls: Vec[i64],
) {
    let op = m.in_op[iid]

    if op == MOP_JMP {
        let tgt = m.in_imm[iid]
        emit_phi_edge_copies(mut a, m, ra, bb, tgt)
        if tgt != next_bb {
            jmp_lbl(mut a, bb_lbls[rpo_idx.get_or(tgt, -1)])
        }
        return
    }

    if op == MOP_BR {
        let tbb = m.in_b[iid]
        let fbb = m.in_c[iid]
        if tbb == fbb {
            emit_phi_edge_copies(mut a, m, ra, bb, tbb)
            if tbb != next_bb { jmp_lbl(mut a, bb_lbls[rpo_idx.get_or(tbb, -1)]) }
            return
        }
        let cr = load_gpr(mut a, ra, m.in_a[iid], SCRATCH_GPR)
        test_rr(mut a, cr, cr)
        emit_cond_branch_with_phis(mut a, m, ra, bb, next_bb, XCC_NE, tbb, fbb, rpo_idx, bb_lbls)
        return
    }

    if op == MOP_BR_ICMP {
        let imm = m.in_imm[iid]
        let tbb = mir_unpack_true_bb(imm)
        let fbb = mir_unpack_false_bb(imm)
        if tbb == fbb {
            emit_phi_edge_copies(mut a, m, ra, bb, tbb)
            if tbb != next_bb { jmp_lbl(mut a, bb_lbls[rpo_idx.get_or(tbb, -1)]) }
            return
        }
        let xcc = emit_icmp_flags(mut a, m, ra, m.in_a[iid], m.in_b[iid], m.in_sub[iid])
        emit_cond_branch_with_phis(mut a, m, ra, bb, next_bb, xcc, tbb, fbb, rpo_idx, bb_lbls)
        return
    }

    if op == MOP_RET {
        let rv = m.in_a[iid]
        if rv >= 0 {
            if x64_ty_is_xmm(m.vreg_ty[rv]) {
                load_xmm_into(mut a, m, ra, rv, XMM0)
            } else {
                load_gpr_into(mut a, ra, rv, RAX)
            }
        }
        emit_epilogue_teardown(mut a, ra)
        ret(mut a)
        return
    }

    if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
        isel_call(mut a, m, ra, iid, true)
        return
    }

    if op == MOP_TRAP {
        if a.windows || a.darwin { ud2(mut a); return }
        let ro_id = m.in_imm[iid]
        if ro_id >= 0 && ro_id < m.ro_lens.len() {
            mov_ri64(mut a, RAX, 1) // SYS_write
            mov_ri64(mut a, RDI, 2) // stderr
            lea_rip_ro(mut a, RSI, ro_id, 0)
            mov_ri64(mut a, RDX, m.ro_lens[ro_id])
            syscall(mut a)
        }
        mov_ri64(mut a, RDI, 101)
        mov_ri64(mut a, RAX, 231) // SYS_exit_group
        syscall(mut a)
        ud2(mut a)
        return
    }

    if op == MOP_UNREACHABLE {
        ud2(mut a)
    }
}

// ===========================================================================
// 13. Function & Module Codegen Entrypoints
// ===========================================================================

/// Compiles function `fid` of `m` into `a` (runs `x64_regalloc_fn`, emits
/// prologue/blocks/instructions/epilogue, and patches intra-function labels).
pub fn x64_codegen_fn(mut a: X64Asm, m: MirMod, fid: i64) {
    if fid < 0 || fid >= m.fn_entry_bb.len() { return }
    if m.fn_entry_bb[fid] < 0 { return }

    var ra = x64_regalloc_new(m)
    x64_codegen_fn_into(mut a, m, fid, mut ra)
}

fn x64_codegen_fn_into(mut a: X64Asm, m: MirMod, fid: i64, mut ra: RegAllocResult) {
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    x64_regalloc_target_into(m, cfg, a.darwin, mut ra)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return }

    x64_align(mut a, 16)
    x64_mark_fn(mut a, fid)

    // Pre-allocate an assembly label for every reachable RPO basic block
    var bb_lbls = Vec[i64].with_capacity(n_rpo)
    var r: i64 = 0
    while r < n_rpo {
        bb_lbls.push(x64_new_label(mut a))
        r += 1
    }

    // Emit function prologue & ABI parameter unpacking
    emit_prologue(mut a, m, fid, ra)

    // Emit every reachable block in canonical RPO order
    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        let next_bb = if r + 1 < n_rpo { cfg.rpo[r + 1] } else { -1 }

        // Align natural loop headers (and blocks with loop_depth > 0 that are headers) to 16 bytes
        if r > 0 && (cfg.is_loop_hdr[r] != 0 || m.bb_loop_depth[bb] > 0) {
            if cfg.is_loop_hdr[r] != 0 {
                x64_align(mut a, 16)
            }
        }
        x64_bind_label(mut a, bb_lbls[r])

        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if ((a.windows || a.darwin) && op == MOP_SYSCALL) || (!a.darwin && op == MOP_SET_THREAD_PTR) {
                let os = if a.windows { "Windows" } else if a.darwin { "Darwin" } else { "Linux" }
                a.error = os + " x64 cannot emit " + mir_op_name(op) + " in " + m.fn_names.get(fid)
                return
            }
            if op == MOP_NOP || op == MOP_PHI || op == MOP_ARG {
                // Handled at prologue or predecessor edges
            } else if (op >= MOP_CONST_I64 && op <= MOP_ALLOCA) || op == MOP_BLACK_BOX {
                isel_const_copy_alloca(mut a, m, ra, iid)
            } else if op == MOP_ADD || op == MOP_SUB || op == MOP_MUL ||
                      op == MOP_AND || op == MOP_OR || op == MOP_XOR
            {
                isel_int_binop(mut a, m, ra, iid)
            } else if op == MOP_SDIV || op == MOP_SREM || op == MOP_UDIV ||
                      op == MOP_UREM || op == MOP_MULHI_U
            {
                isel_int_div_mulhi(mut a, m, ra, iid)
            } else if op == MOP_SHL || op == MOP_LSHR || op == MOP_ASHR ||
                      op == MOP_ROTL || op == MOP_ROTR
            {
                isel_int_shift(mut a, m, ra, iid)
            } else if (op >= MOP_NEG && op <= MOP_BSWAP) || (op >= MOP_SADD_SAT && op <= MOP_SMUL_OVF) {
                isel_int_unary_sat_ovf(mut a, m, ra, iid)
            } else if op == MOP_ICMP || op == MOP_SELECT {
                isel_icmp_select(mut a, m, ra, iid)
            } else if op >= MOP_FADD && op <= MOP_F32_TO_F16 {
                isel_float_op(mut a, m, ra, iid)
            } else if op >= MOP_LOAD && op <= MOP_PREFETCH {
                isel_mem_op(mut a, m, ra, iid)
            } else if op >= MOP_JMP && op <= MOP_UNREACHABLE {
                isel_terminator(mut a, m, ra, bb, next_bb, iid, cfg.bb_to_rpo, bb_lbls)
            } else if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT {
                isel_call(mut a, m, ra, iid, false)
            } else if op >= MOP_SYSCALL && op <= MOP_SET_THREAD_PTR {
                isel_sys_atomic_hw(mut a, m, ra, iid)
            } else if op >= MOP_VSPLAT && op <= MOP_VSHL {
                isel_simd_op(mut a, m, ra, iid)
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    x64_patch_labels(mut a)
}

/// Compiles all defined functions in `m` directly into assembler `a`.
pub fn x64_codegen_module_into(m: MirMod, mut a: X64Asm) {
    let nfns = m.fn_names.len()
    var ra = x64_regalloc_new(m)
    var fid: i64 = 0
    while fid < nfns {
        if m.fn_entry_bb[fid] >= 0 {
            x64_codegen_fn_into(mut a, m, fid, mut ra)
            if str.len(a.error) != 0 { return }
        }
        fid += 1
    }
}

/// Compiles all defined functions in `m` and returns the assembled `X64Asm`.
pub fn x64_codegen_to_asm(m: MirMod) -> X64Asm {
    var a = x64_new()
    x64_codegen_module_into(m, mut a)
    a
}

/// Darwin uses the System V calling convention and reserves R15 for TLS.
pub fn x64_codegen_to_asm_darwin(m: MirMod) -> X64Asm {
    var a = x64_new()
    a.darwin = true
    x64_codegen_module_into(m, mut a)
    a
}

/// Emit Windows x64 machine code. Grace functions use the same internal
/// calling convention on both platforms. The PE linker bridges imports.
/// The caller must check `error` before linking.
pub fn x64_codegen_to_asm_windows(m: MirMod) -> X64Asm {
    var a = x64_new()
    a.windows = true
    x64_codegen_module_into(m, mut a)
    a
}

/// End-to-end native codegen pipeline: compiles `MirMod` -> x86_64 machine code ->
/// standalone Linux ELF-64 executable written to `out_path`.
/// Returns total ELF file size in bytes on success, or `0` on failure.
pub fn x64_codegen_module(
    m: MirMod,
    entry_fn: i64,
    init_fn: i64,
    out_path: str,
    use_ret_as_exit: bool,
) -> i64 with fs.Write {
    x64_codegen_module_ex(m, entry_fn, init_fn, out_path, use_ret_as_exit, false)
}

/// Select the Linux loader ABI for programs with live external imports.
pub fn x64_codegen_module_ex(
    m: MirMod, entry_fn: i64, init_fn: i64, out_path: str,
    use_ret_as_exit: bool, musl: bool,
) -> i64 with fs.Write {
    var inp = elf_input_new(entry_fn, init_fn)
    inp.musl = musl
    inp.pthread_create_global = m.glob_name_map.get_or("gm_std_rt_ulinux__g_linux_pthread_create", -1)
    inp.pthread_join_global = m.glob_name_map.get_or("gm_std_rt_ulinux__g_linux_pthread_join", -1)
    x64_codegen_module_into(m, mut inp.asm)
    if str.len(inp.asm.error) != 0 { return 0 }

    inp.rodata.push_bytes(m.rodata)
    var i: i64 = 0
    while i < m.ro_offs.len() {
        inp.ro_offs.push(m.ro_offs[i])
        i += 1
    }
    i = 0
    while i < m.glob_sizes.len() {
        inp.glob_sizes.push(m.glob_sizes[i])
        inp.glob_init_i64.push(m.glob_init_i64[i])
        inp.glob_ro_id.push(m.glob_ro_id[i])
        i += 1
    }
    i = 0
    while i < m.ext_syms.len() {
        inp.ext_syms.push(m.ext_syms.get(i))
        i += 1
    }

    elf_link_ex(inp, out_path, use_ret_as_exit)
}
