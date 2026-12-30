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
use std.sys
use std.thread.{ThreadPool}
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
    let rk = ra.vreg_remat_kind[v]
    if rk == 1 {
        mov_ri64(mut a, scratch, ra.vreg_remat_val[v])
        return scratch
    }
    if rk == 2 {
        lea_rm(mut a, scratch, RBP, ra.vreg_remat_val[v])
        return scratch
    }
    mov_rm(mut a, scratch, RBP, ra.vreg_spill_off[v])
    scratch
}

fn load_gpr_into(mut a: X64Asm, ra: RegAllocResult, v: i64, dst_reg: i64) {
    let loc = ra.vreg_loc[v]
    if loc >= 0 {
        if loc != dst_reg {
            mov_rr(mut a, dst_reg, loc)
        }
        return
    }
    let rk = ra.vreg_remat_kind[v]
    if rk == 1 {
        mov_ri64(mut a, dst_reg, ra.vreg_remat_val[v])
        return
    }
    if rk == 2 {
        lea_rm(mut a, dst_reg, RBP, ra.vreg_remat_val[v])
        return
    }
    mov_rm(mut a, dst_reg, RBP, ra.vreg_spill_off[v])
}

fn load_gpr_noflags(mut a: X64Asm, ra: RegAllocResult, v: i64, scratch: i64) -> i64 {
    let loc = ra.vreg_loc[v]
    if loc >= 0 { return loc }
    let rk = ra.vreg_remat_kind[v]
    if rk == 1 {
        mov_ri64_noflags(mut a, scratch, ra.vreg_remat_val[v])
        return scratch
    }
    if rk == 2 {
        lea_rm(mut a, scratch, RBP, ra.vreg_remat_val[v])
        return scratch
    }
    mov_rm(mut a, scratch, RBP, ra.vreg_spill_off[v])
    scratch
}

fn load_gpr_into_noflags(mut a: X64Asm, ra: RegAllocResult, v: i64, dst_reg: i64) {
    let loc = ra.vreg_loc[v]
    if loc >= 0 {
        if loc != dst_reg {
            mov_rr(mut a, dst_reg, loc)
        }
        return
    }
    let rk = ra.vreg_remat_kind[v]
    if rk == 1 {
        mov_ri64_noflags(mut a, dst_reg, ra.vreg_remat_val[v])
        return
    }
    if rk == 2 {
        lea_rm(mut a, dst_reg, RBP, ra.vreg_remat_val[v])
        return
    }
    mov_rm(mut a, dst_reg, RBP, ra.vreg_spill_off[v])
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
        vmovsd_xm(mut a, scratch, RBP, off)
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
                vmovapd_xx(mut a, dst_x, loc)
            }
        }
    } else {
        let off = ra.vreg_spill_off[v]
        if ty == MT_V256 {
            vmovdqu_ym(mut a, dst_x, RBP, off)
        } else if ty == MT_V128 {
            vmovdqu_xm(mut a, dst_x, RBP, off)
        } else {
            vmovsd_xm(mut a, dst_x, RBP, off)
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
                vmovapd_xx(mut a, loc, src_x)
            }
        }
    } else {
        let off = ra.vreg_spill_off[v]
        if ty == MT_V256 {
            vmovdqu_my(mut a, RBP, off, src_x)
        } else if ty == MT_V128 {
            vmovdqu_mx(mut a, RBP, off, src_x)
        } else {
            vmovsd_mx(mut a, RBP, off, src_x)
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

fn try_emit_shrinkwrap_fast_ret(mut a: X64Asm, m: MirMod, fid: i64, ra: RegAllocResult) {
    if ra.omit_fp || ra.cfg_n_rpo < 2 || ra.cfg_pred_len[0] != 0 { return }
    let ret_ty = m.fn_ret_ty[fid]
    if x64_ty_is_xmm(ret_ty) { return }
    let entry = ra.rpo[0]
    var br_bb = entry
    var term = m.bb_last[entry]
    var via_hdr = false
    if term < 0 { return }
    // Ensure entry block has ONLY MOP_ARG / MOP_CONST_I64 before its terminator
    var scan = m.bb_first[entry]
    while scan >= 0 && scan != term {
        let sop = m.in_op[scan]
        if sop != MOP_ARG && sop != MOP_CONST_I64 && sop != MOP_NOP { return }
        scan = m.in_next[scan]
    }
    // Also peek through `entry -> jmp hdr_bb` (e.g., post-TCO / post-accum-TCO loop header!)
    if m.in_op[term] == MOP_JMP {
        let hdr = m.in_imm[term]
        let hterm = m.bb_last[hdr]
        if hterm < 0 || m.in_op[hterm] != MOP_BR_ICMP { return }
        var hscan = m.bb_first[hdr]
        while hscan >= 0 && hscan != hterm {
            let hop = m.in_op[hscan]
            if hop != MOP_PHI && hop != MOP_CONST_I64 && hop != MOP_NOP { return }
            hscan = m.in_next[hscan]
        }
        br_bb = hdr
        term = hterm
        via_hdr = true
    } else if m.in_op[term] != MOP_BR_ICMP {
        return
    }

    var va = m.in_a[term]
    var vb = m.in_b[term]
    var cc = m.in_sub[term]
    let tbb = mir_unpack_true_bb(m.in_imm[term])
    let fbb = mir_unpack_false_bb(m.in_imm[term])
    if tbb == fbb { return }
    // Match `val <cc> const_imm32`
    var imm: i64 = 0
    if x64_imm_operand(m, MOP_ICMP, va, vb) == 2 {
        imm = const_i64_val(m, vb)
    } else if x64_imm_operand(m, MOP_ICMP, va, vb) == 1 {
        imm = const_i64_val(m, va)
        va = vb
        cc = mir_cc_swap(cc)
    } else {
        return
    }
    // If comparing a PHI in `hdr`, resolve its incoming value from `entry`
    if via_hdr && va >= 0 && m.vreg_def[va] >= 0 {
        let da = m.vreg_def[va]
        if m.in_bb[da] == br_bb && m.in_op[da] == MOP_PHI {
            let st = m.in_aux_start[da]
            let ln = m.in_aux_len[da]
            var ev: i64 = -1
            var k: i64 = 0
            while k < ln {
                if m.aux_a[st + k] == entry { ev = m.aux_b[st + k]; break }
                k += 1
            }
            if ev < 0 { return }
            va = ev
        }
    }
    // Check that `va` is one of the first 6 incoming GPR parameters
    let nparams = m.fn_nparams[fid]
    let pbase = m.fn_param_vregs_start[fid]
    var arg_reg: i64 = -1
    var int_idx: i64 = 0
    var pi: i64 = 0
    while pi < nparams {
        let pv = m.fn_param_vregs[pbase + pi]
        let pty = if pv >= 0 && pv < m.vreg_ty.len() { m.vreg_ty[pv] } else { MT_I64 }
        if !x64_ty_is_xmm(pty) {
            if pv == va && int_idx < 6 {
                arg_reg = x64_sysv_int_reg(int_idx)
                break
            }
            int_idx += 1
        }
        pi += 1
    }
    if arg_reg < 0 { return }

    // Check if `tbb` (or `fbb`) is a pure immediate/void early return block
    // (including post-accum-TCO `ret (add acc_phi_0, const_c)`)
    var fast_xcc = mir_cc_to_xcc(cc)
    var found = false
    var ret_has_val = false
    var ret_imm: i64 = 0
    var side: i64 = 0
    while side < 2 && !found {
        let cbb = if side == 0 { tbb } else { fbb }
        let cterm = m.bb_last[cbb]
        if cterm >= 0 && m.in_op[cterm] == MOP_RET {
            let rv = m.in_a[cterm]
            var pure_ret = true
            var add_iid: i64 = -1
            var ci = m.bb_first[cbb]
            while ci >= 0 && ci != cterm {
                let cop = m.in_op[ci]
                if cop == MOP_CONST_I64 || cop == MOP_NOP {
                    // ok
                } else if via_hdr && cop == MOP_ADD && m.in_dst[ci] == rv && add_iid < 0 {
                    add_iid = ci
                } else {
                    pure_ret = false
                    break
                }
                ci = m.in_next[ci]
            }
            if pure_ret {
                if rv < 0 && add_iid < 0 {
                    found = true
                    ret_has_val = false
                    fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                } else if add_iid < 0 && rv >= 0 && m.vreg_def[rv] >= 0 &&
                          m.in_dead[m.vreg_def[rv]] == 0 && m.in_op[m.vreg_def[rv]] == MOP_CONST_I64
                {
                    found = true
                    ret_has_val = true
                    ret_imm = m.in_imm[m.vreg_def[rv]]
                    fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                } else if add_iid >= 0 {
                    // Evaluate `add(a, b)` on entry where each operand is const or entry-const PHI
                    let aa = m.in_a[add_iid]
                    let ab = m.in_b[add_iid]
                    var ok_a = false
                    var val_a: i64 = 0
                    var ok_b = false
                    var val_b: i64 = 0
                    if aa >= 0 && m.vreg_def[aa] >= 0 {
                        let d0 = m.vreg_def[aa]
                        if m.in_op[d0] == MOP_CONST_I64 { ok_a = true; val_a = m.in_imm[d0] }
                        else if m.in_bb[d0] == br_bb && m.in_op[d0] == MOP_PHI {
                            let st = m.in_aux_start[d0]
                            let ln = m.in_aux_len[d0]
                            var k: i64 = 0
                            while k < ln {
                                if m.aux_a[st + k] == entry {
                                    let ev = m.aux_b[st + k]
                                    if ev >= 0 && m.vreg_def[ev] >= 0 && m.in_op[m.vreg_def[ev]] == MOP_CONST_I64 {
                                        ok_a = true
                                        val_a = m.in_imm[m.vreg_def[ev]]
                                    }
                                    break
                                }
                                k += 1
                            }
                        }
                    }
                    if ab >= 0 && m.vreg_def[ab] >= 0 {
                        let d1 = m.vreg_def[ab]
                        if m.in_op[d1] == MOP_CONST_I64 { ok_b = true; val_b = m.in_imm[d1] }
                        else if m.in_bb[d1] == br_bb && m.in_op[d1] == MOP_PHI {
                            let st = m.in_aux_start[d1]
                            let ln = m.in_aux_len[d1]
                            var k: i64 = 0
                            while k < ln {
                                if m.aux_a[st + k] == entry {
                                    let ev = m.aux_b[st + k]
                                    if ev >= 0 && m.vreg_def[ev] >= 0 && m.in_op[m.vreg_def[ev]] == MOP_CONST_I64 {
                                        ok_b = true
                                        val_b = m.in_imm[m.vreg_def[ev]]
                                    }
                                    break
                                }
                                k += 1
                            }
                        }
                    }
                    if ok_a && ok_b {
                        found = true
                        ret_has_val = true
                        ret_imm = val_a + val_b
                        fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                    }
                }
            }
        } else if cterm >= 0 && m.in_op[cterm] == MOP_JMP {
            // Also recognize `cbb -> jmp ret_bb` where `ret_bb` merges a constant into `MOP_RET`
            // (e.g. `match t { .Leaf => 1, .Node(...) => ... }` in recursive functions).
            var pure_jmp = true
            var ci = m.bb_first[cbb]
            while ci >= 0 && ci != cterm {
                let cop = m.in_op[ci]
                if cop != MOP_CONST_I64 && cop != MOP_NOP {
                    pure_jmp = false
                    break
                }
                ci = m.in_next[ci]
            }
            if pure_jmp {
                let jbb = m.in_imm[cterm]
                let jterm = m.bb_last[jbb]
                if jterm >= 0 && m.in_op[jterm] == MOP_RET {
                    var pure_jret = true
                    var ji = m.bb_first[jbb]
                    while ji >= 0 && ji != jterm {
                        let jop = m.in_op[ji]
                        if jop != MOP_PHI && jop != MOP_CONST_I64 && jop != MOP_NOP {
                            pure_jret = false
                            break
                        }
                        ji = m.in_next[ji]
                    }
                    if pure_jret {
                        let jrv = m.in_a[jterm]
                        if jrv < 0 {
                            found = true
                            ret_has_val = false
                            fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                        } else if m.vreg_def[jrv] >= 0 && m.in_dead[m.vreg_def[jrv]] == 0 {
                            let jd = m.vreg_def[jrv]
                            if m.in_op[jd] == MOP_CONST_I64 {
                                found = true
                                ret_has_val = true
                                ret_imm = m.in_imm[jd]
                                fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                            } else if m.in_bb[jd] == jbb && m.in_op[jd] == MOP_PHI {
                                let st = m.in_aux_start[jd]
                                let ln = m.in_aux_len[jd]
                                var k: i64 = 0
                                while k < ln {
                                    if m.aux_a[st + k] == cbb {
                                        let ev = m.aux_b[st + k]
                                        if ev >= 0 && m.vreg_def[ev] >= 0 && m.in_dead[m.vreg_def[ev]] == 0 &&
                                           m.in_op[m.vreg_def[ev]] == MOP_CONST_I64
                                        {
                                            found = true
                                            ret_has_val = true
                                            ret_imm = m.in_imm[m.vreg_def[ev]]
                                            fast_xcc = if side == 0 { mir_cc_to_xcc(cc) } else { xcc_invert(mir_cc_to_xcc(cc)) }
                                        }
                                        break
                                    }
                                    k += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        side += 1
    }
    if !found { return }

    let lbl_slow = x64_new_label(mut a)
    if imm == 0 {
        test_rr(mut a, arg_reg, arg_reg)
    } else {
        cmp_ri(mut a, arg_reg, imm)
    }
    jcc_lbl(mut a, xcc_invert(fast_xcc), lbl_slow)
    if ret_has_val {
        mov_ri64(mut a, RAX, ret_imm)
    }
    ret(mut a)
    x64_bind_label(mut a, lbl_slow)
}

fn emit_prologue(mut a: X64Asm, m: MirMod, fid: i64, mut ra: RegAllocResult) {
    try_emit_shrinkwrap_fast_ret(mut a, m, fid, ra)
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
    pc_clear(mut ra.pc)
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
            pc_add(mut ra.pc, dk, dv, sk, sv)
        }
        pi += 1
    }
    x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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

fn emit_phi_edge_copies(mut a: X64Asm, m: MirMod, mut ra: RegAllocResult, pred_bb: i64, succ_bb: i64) {
    var iid = m.bb_first[succ_bb]
    if iid < 0 || m.in_op[iid] != MOP_PHI { return }
    pc_clear(mut ra.pc)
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
                        pc_add(mut ra.pc, dk, dv, sk, sv)
                    }
                    break
                }
                k += 1
            }
        }
        iid = m.in_next[iid]
    }
    x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
            vxorpd_128(mut a, dx, dx, dx)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, bits)
            vmovq_xr(mut a, dx, SCRATCH_GPR)
            if ty == MT_F32 {
                vcvtsd2ss(mut a, dx, dx, dx)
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
        if ra.vreg_loc[dst] < 0 && ra.vreg_spill_off[dst] == 0 { return }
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
                    // Non-commutative SUB: `a - b = (-b) + a` in 2 instructions, 0 scratch!
                    neg_r(mut a, dloc)
                    add_rr(mut a, dloc, aloc)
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

    // Case 2: `a` in GPR, `b` spilled/remat
    if aloc >= 0 && bloc < 0 {
        load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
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

    // Case 3: `a` spilled/remat, `b` in GPR
    if aloc < 0 && bloc >= 0 {
        if dloc >= 0 && dloc != bloc {
            load_gpr_into(mut a, ra, va, dloc)
            emit_gpr_binop_rr(mut a, op, dloc, bloc)
        } else {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            emit_gpr_binop_rr(mut a, op, SCRATCH_GPR, bloc)
            store_gpr(mut a, ra, dst, SCRATCH_GPR)
        }
        return
    }

    // Case 4: Both `a` and `b` spilled/remat
    if dloc >= 0 {
        load_gpr_into(mut a, ra, va, dloc)
        load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
        emit_gpr_binop_rr(mut a, op, dloc, SCRATCH_GPR)
    } else {
        push_r(mut a, RAX)
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        load_gpr_into(mut a, ra, vb, RAX)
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

    // Only preserve RAX/RDX when actually live across this instruction!
    let smask = ra.div_save_mask[iid]
    let save_rax = (smask & 1) != 0 && dloc != RAX
    let save_rdx = (smask & 2) != 0 && dloc != RDX
    if save_rax { push_r(mut a, RAX) }
    if save_rdx { push_r(mut a, RDX) }

    // Keep `b` in its own GPR when it is not RAX/RDX (avoids redundant `mov r11, b`).
    let bloc = ra.vreg_loc[vb]
    let br = if bloc >= 0 && bloc != RAX && bloc != RDX { bloc } else { SCRATCH_GPR }
    if br == SCRATCH_GPR {
        load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
    }
    load_gpr_into(mut a, ra, va, RAX)

    if op == MOP_SDIV || op == MOP_SREM {
        cqo(mut a)
        idiv_r(mut a, br)
    } else if op == MOP_UDIV || op == MOP_UREM {
        xor_rr(mut a, RDX, RDX)
        div_r(mut a, br)
    } else {
        // MOP_MULHI_U: sub=0 -> unsigned `mul`, sub=1 -> signed `imul` (128-bit RDX:RAX)
        if m.in_sub[iid] != 0 {
            imul_r(mut a, br)
        } else {
            mul_r(mut a, br)
        }
    }

    let res_reg = if op == MOP_SREM || op == MOP_UREM || op == MOP_MULHI_U { RDX } else { RAX }
    store_gpr(mut a, ra, dst, res_reg)

    if save_rdx { pop_r(mut a, RDX) }
    if save_rax { pop_r(mut a, RAX) }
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

// Computes signed add/sub/mul into `SCRATCH_GPR` leaving OF and SF set.
fn emit_ovf_flags(mut a: X64Asm, m: MirMod, ra: RegAllocResult, op: i64, va: i64, vb: i64) {
    let folded = x64_imm_operand(m, op, va, vb)
    if folded == 2 {
        let imm = const_i64_val(m, vb)
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            add_ri(mut a, SCRATCH_GPR, imm)
        } else if op == MOP_SSUB_SAT || op == MOP_SSUB_OVF {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            sub_ri(mut a, SCRATCH_GPR, imm)
        } else {
            let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
            imul_rri(mut a, SCRATCH_GPR, ar, imm)
        }
        return
    }
    if folded == 1 {
        let imm = const_i64_val(m, va)
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
            add_ri(mut a, SCRATCH_GPR, imm)
        } else {
            let br = load_gpr(mut a, ra, vb, SCRATCH_GPR)
            imul_rri(mut a, SCRATCH_GPR, br, imm)
        }
        return
    }
    let aloc = ra.vreg_loc[va]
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
    } else if aloc >= 0 && op != MOP_SSUB_SAT && op != MOP_SSUB_OVF {
        load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            add_rr(mut a, SCRATCH_GPR, aloc)
        } else {
            imul_rr(mut a, SCRATCH_GPR, aloc)
        }
    } else {
        push_r(mut a, RAX)
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        load_gpr_into(mut a, ra, vb, RAX)
        if op == MOP_SADD_SAT || op == MOP_SADD_OVF {
            add_rr(mut a, SCRATCH_GPR, RAX)
        } else if op == MOP_SSUB_SAT || op == MOP_SSUB_OVF {
            sub_rr(mut a, SCRATCH_GPR, RAX)
        } else {
            imul_rr(mut a, SCRATCH_GPR, RAX)
        }
        pop_r(mut a, RAX)
    }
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
    emit_ovf_flags(mut a, m, ra, op, va, vb)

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
        let imm = const_i64_val(m, vb)
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        if imm == 0 {
            test_rr(mut a, ar, ar)
        } else {
            cmp_ri(mut a, ar, imm)
        }
        return mir_cc_to_xcc(cc)
    }
    if folded == 1 {
        let imm = const_i64_val(m, va)
        let br = load_gpr(mut a, ra, vb, SCRATCH_GPR)
        if imm == 0 {
            test_rr(mut a, br, br)
        } else {
            cmp_ri(mut a, br, imm)
        }
        return mir_cc_to_xcc(mir_cc_swap(cc))
    }
    let aloc = ra.vreg_loc[va]
    let bloc = ra.vreg_loc[vb]
    if aloc >= 0 && bloc >= 0 {
        cmp_rr(mut a, aloc, bloc)
    } else if aloc >= 0 {
        load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
        cmp_rr(mut a, aloc, SCRATCH_GPR)
    } else if bloc >= 0 {
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        cmp_rr(mut a, SCRATCH_GPR, bloc)
    } else {
        push_r(mut a, RAX)
        load_gpr_into(mut a, ra, va, SCRATCH_GPR)
        load_gpr_into(mut a, ra, vb, RAX)
        cmp_rr(mut a, SCRATCH_GPR, RAX)
        pop_r(mut a, RAX)
    }
    mir_cc_to_xcc(cc)
}

fn emit_gpr_select_with_flags(mut a: X64Asm, ra: RegAllocResult, xcc: i64, dst: i64, vt: i64, vf: i64) {
    let dloc = ra.vreg_loc[dst]
    let tloc = ra.vreg_loc[vt]
    if dloc >= 0 {
        if dloc == tloc {
            let fr = load_gpr_noflags(mut a, ra, vf, SCRATCH_GPR)
            cmovcc_rr(mut a, xcc_invert(xcc), dloc, fr)
        } else {
            load_gpr_into_noflags(mut a, ra, vf, dloc)
            let tr = load_gpr_noflags(mut a, ra, vt, SCRATCH_GPR)
            cmovcc_rr(mut a, xcc, dloc, tr)
        }
    } else {
        let lbl_f = x64_new_label(mut a)
        let lbl_done = x64_new_label(mut a)
        jcc_lbl(mut a, xcc_invert(xcc), lbl_f)
        load_gpr_into(mut a, ra, vt, SCRATCH_GPR)
        jmp_lbl(mut a, lbl_done)
        x64_bind_label(mut a, lbl_f)
        load_gpr_into(mut a, ra, vf, SCRATCH_GPR)
        x64_bind_label(mut a, lbl_done)
        mov_mr(mut a, RBP, ra.vreg_spill_off[dst], SCRATCH_GPR)
    }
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
    let cr = load_gpr(mut a, ra, vcond, SCRATCH_GPR)
    test_rr(mut a, cr, cr) // sets ZF=(cond==0); noflags loads preserve RFLAGS!
    emit_gpr_select_with_flags(mut a, ra, XCC_NE, dst, vt, vf)
}

// ===========================================================================
// 7. Scalar Floating-Point (`f64` / `f32`) & Casts
// ===========================================================================

fn emit_scalar_fp_binop3(mut a: X64Asm, op: i64, is_f32: bool, dst: i64, s1: i64, s2: i64) {
    if is_f32 {
        if op == MOP_FADD { vaddss(mut a, dst, s1, s2) }
        else if op == MOP_FSUB { vsubss(mut a, dst, s1, s2) }
        else if op == MOP_FMUL { vmulss(mut a, dst, s1, s2) }
        else if op == MOP_FDIV { vdivss(mut a, dst, s1, s2) }
        else if op == MOP_FMIN { vminss(mut a, dst, s1, s2) }
        else if op == MOP_FMAX { vmaxss(mut a, dst, s1, s2) }
    } else {
        if op == MOP_FADD { vaddsd(mut a, dst, s1, s2) }
        else if op == MOP_FSUB { vsubsd(mut a, dst, s1, s2) }
        else if op == MOP_FMUL { vmulsd(mut a, dst, s1, s2) }
        else if op == MOP_FDIV { vdivsd(mut a, dst, s1, s2) }
        else if op == MOP_FMIN { vminsd(mut a, dst, s1, s2) }
        else if op == MOP_FMAX { vmaxsd(mut a, dst, s1, s2) }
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

    // 3-address AVX scalar float ALU: FADD, FSUB, FMUL, FDIV, FMIN, FMAX
    if op == MOP_FADD || op == MOP_FSUB || op == MOP_FMUL || op == MOP_FDIV ||
       op == MOP_FMIN || op == MOP_FMAX
    {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        emit_scalar_fp_binop3(mut a, op, is_f32, dx, ax, bx)
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FNEG {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 {
            mov_ri64(mut a, SCRATCH_GPR, 0x80000000)
            vmovd_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, 1 << 63)
            vmovq_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        }
        vxorpd_128(mut a, dx, ax, SCRATCH_XMM1)
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FABS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFF)
            vmovd_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        } else {
            mov_ri64(mut a, SCRATCH_GPR, 0x7FFFFFFFFFFFFFFF)
            vmovq_xr(mut a, SCRATCH_XMM1, SCRATCH_GPR)
        }
        vandpd_128(mut a, dx, ax, SCRATCH_XMM1)
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FSQRT {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if is_f32 { vsqrtss(mut a, dx, ax, ax) } else { vsqrtsd(mut a, dx, ax, ax) }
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
        } else if aloc >= 0 {
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM1)
            if is_f32 { vfmadd231ss(mut a, SCRATCH_XMM1, aloc, bx) }
            else { vfmadd231sd(mut a, SCRATCH_XMM1, aloc, bx) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM1)
        } else if bloc >= 0 {
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM1)
            if is_f32 { vfmadd231ss(mut a, SCRATCH_XMM1, ax, bloc) }
            else { vfmadd231sd(mut a, SCRATCH_XMM1, ax, bloc) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM1)
        } else {
            // All three of dst, va, vb are spilled; temporarily borrow XMM0 via frame scratch
            if ra.uses_ymm { vmovdqu_my(mut a, RBP, ra.scratch_off, XMM0) }
            else { vmovdqu_mx(mut a, RBP, ra.scratch_off, XMM0) }
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, XMM0)
            if is_f32 { vfmadd231ss(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231sd(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            store_xmm(mut a, m, ra, dst, XMM0)
            if ra.uses_ymm { vmovdqu_ym(mut a, XMM0, RBP, ra.scratch_off) }
            else { vmovdqu_xm(mut a, XMM0, RBP, ra.scratch_off) }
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
            vcvtss2sd(mut a, dx, ax, ax)
            vroundsd(mut a, dx, dx, dx, mode)
            vcvtsd2ss(mut a, dx, dx, dx)
        } else {
            vroundsd(mut a, dx, ax, ax, mode)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_FCMP {
        // Full IEEE-754 NaN-safe comparison via `vucomisd` / `vucomiss`
        let cc = m.in_sub[iid]
        let cmp_f32 = m.vreg_ty[va] == MT_F32
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)

        if cc == CC_EQ {
            // Ordered equal: ZF == 1 && PF == 0
            if cmp_f32 { vucomiss(mut a, ax, bx) } else { vucomisd(mut a, ax, bx) }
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
            if cmp_f32 { vucomiss(mut a, ax, bx) } else { vucomisd(mut a, ax, bx) }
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
            if cmp_f32 { vucomiss(mut a, ax, bx) } else { vucomisd(mut a, ax, bx) }
            setcc(mut a, XCC_A, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else if cc == CC_SGE || cc == CC_UGE {
            if cmp_f32 { vucomiss(mut a, ax, bx) } else { vucomisd(mut a, ax, bx) }
            setcc(mut a, XCC_AE, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else if cc == CC_SLT || cc == CC_ULT {
            // Swap operands + `seta` guarantees NaN returns 0 (false)!
            if cmp_f32 { vucomiss(mut a, bx, ax) } else { vucomisd(mut a, bx, ax) }
            setcc(mut a, XCC_A, dr)
            movzx_r64_r8(mut a, dr, dr)
        } else {
            // CC_SLE / CC_ULE: swap operands + `setae` guarantees NaN returns 0!
            if cmp_f32 { vucomiss(mut a, bx, ax) } else { vucomisd(mut a, bx, ax) }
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
        // Break false dependency on previous upper lanes of `dx` (zero-cost idiom)
        vxorpd_128(mut a, dx, dx, dx)
        if is_f32 { vcvtsi2ss_xr(mut a, dx, dx, ar) } else { vcvtsi2sd_xr(mut a, dx, dx, ar) }
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F64_TO_I64 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        if m.vreg_ty[va] == MT_F32 { vcvttss2si_rx(mut a, dr, ax) } else { vcvttsd2si_rx(mut a, dr, ax) }
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_F64_TO_F32 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        vcvtsd2ss(mut a, dx, ax, ax)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F32_TO_F64 {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        vcvtss2sd(mut a, dx, ax, ax)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F64_TO_BITS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        vmovq_rx(mut a, dr, ax)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_BITS_TO_F64 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        vmovq_xr(mut a, dx, ar)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F32_TO_BITS {
        let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
        vmovd_rx(mut a, dr, ax)
        store_gpr(mut a, ra, dst, dr)
    } else if op == MOP_BITS_TO_F32 {
        let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        vmovd_xr(mut a, dx, ar)
        store_xmm(mut a, m, ra, dst, dx)
    } else if op == MOP_F16_TO_F32 {
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        if x64_ty_is_xmm(m.vreg_ty[va]) {
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            vcvtph2ps_128(mut a, dx, ax)
        } else {
            let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
            vmovd_xr(mut a, SCRATCH_XMM0, ar)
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
        if mw == MW_F32 { vmovss_xm(mut a, dx, base, disp) }
        else if mw == MW_F64 { vmovsd_xm(mut a, dx, base, disp) }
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
    if mw == MW_F32 { vmovss_mx(mut a, base, disp, val_reg) }
    else if mw == MW_F64 { vmovsd_mx(mut a, base, disp, val_reg) }
    else if mw == MW_V128 { vmovdqu_mx(mut a, base, disp, val_reg) }
    else if mw == MW_V256 { vmovdqu_my(mut a, base, disp, val_reg) }
    else if mw == MW_I64 { mov_mr(mut a, base, disp, val_reg) }
    else if mw == MW_U8 || mw == MW_I8 { mov_m8_r(mut a, base, disp, val_reg) }
    else if mw == MW_U16 || mw == MW_I16 { mov_m16_r(mut a, base, disp, val_reg) }
    else { mov_m32_r(mut a, base, disp, val_reg) }
}

// Materializes `base + idx * scale + disp` into `target_gpr` (may use `target_gpr`).
// For a `[base + idx*scale + disp]` access where exactly one of `vbase`/`vidx` lacks a
// register, loads that operand into `SCRATCH_GPR` (only when `sib_ok`) and returns the
// register to use for the requested side (`want_base`), or the plain location otherwise.
// Call once with `want_base = true` and then with `false`; only the spilled side emits code.
fn sib_spill_fixup(mut a: X64Asm, ra: RegAllocResult, vbase: i64, vidx: i64, sib_ok: bool, want_base: bool) -> i64 {
    let bloc = ra.vreg_loc[vbase]
    let iloc = ra.vreg_loc[vidx]
    if !sib_ok || (bloc < 0 && iloc < 0) || (bloc >= 0 && iloc >= 0) {
        return if want_base { bloc } else { iloc }
    }
    if want_base {
        if bloc < 0 {
            load_gpr_into(mut a, ra, vbase, SCRATCH_GPR)
            return SCRATCH_GPR
        }
        return bloc
    }
    if iloc < 0 {
        load_gpr_into(mut a, ra, vidx, SCRATCH_GPR)
        return SCRATCH_GPR
    }
    iloc
}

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

fn isel_mem_op(mut a: X64Asm, m: MirMod, mut ra: RegAllocResult, iid: i64) {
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
            } else if ra.vreg_loc[vb] < 0 && ra.vreg_remat_kind[vb] == 1 &&
                      fits_i32(ra.vreg_remat_val[vb]) && (sub == MW_I64 || sub == MW_U8 || sub == MW_I8)
            {
                if sub == MW_I64 { mov_m64_i(mut a, RBP, aoff + disp, ra.vreg_remat_val[vb]) }
                else { mov_m8_i(mut a, RBP, aoff + disp, ra.vreg_remat_val[vb]) }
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
            if ra.vreg_remat_kind[vb] == 1 && fits_i32(ra.vreg_remat_val[vb]) &&
               (sub == MW_I64 || sub == MW_U8 || sub == MW_I8)
            {
                if sub == MW_I64 { mov_m64_i(mut a, aloc, disp, ra.vreg_remat_val[vb]) }
                else { mov_m8_i(mut a, aloc, disp, ra.vreg_remat_val[vb]) }
            } else {
                load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
                emit_store_mw_reg(mut a, sub, aloc, disp, SCRATCH_GPR)
            }
        } else if bloc >= 0 && fits_i32(disp) {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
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
        let is_x = sub == MW_F32 || sub == MW_F64 || sub == MW_V128 || sub == MW_V256
        let sib_ok = (scale == 1 || scale == 2 || scale == 4 || scale == 8) && fits_i32(disp) &&
                     (!is_x || sub == MW_F64 || sub == MW_F32)
        // Exactly one spilled operand: reload it into the scratch GPR and keep the SIB form
        // (avoids the push/pop + shl/add address-materialization fallback in hot loops).
        let bloc = sib_spill_fixup(mut a, ra, va, vb, sib_ok, true)
        let iloc = sib_spill_fixup(mut a, ra, va, vb, sib_ok, false)
        let valid_sib = bloc >= 0 && iloc >= 0 && sib_ok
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
        } else if valid_sib && (sub == MW_F64 || sub == MW_F32) {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if sub == MW_F64 { vmovsd_xm_sib(mut a, dx, bloc, iloc, scale, disp) }
            else { vmovss_xm_sib(mut a, dx, bloc, iloc, scale, disp) }
            store_xmm(mut a, m, ra, dst, dx)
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
        let vloc = ra.vreg_loc[vc]
        let val_ok = if is_x { mw == MW_F64 || mw == MW_F32 }
                     else { vloc >= 0 || (ra.vreg_remat_kind[vc] == 1 && fits_i32(ra.vreg_remat_val[vc])) }
        let sib_ok = (scale == 1 || scale == 2 || scale == 4 || scale == 8) && fits_i32(disp) && val_ok
        let bloc = sib_spill_fixup(mut a, ra, va, vb, sib_ok, true)
        let iloc = sib_spill_fixup(mut a, ra, va, vb, sib_ok, false)
        let valid_sib = bloc >= 0 && iloc >= 0 && sib_ok
        if valid_sib && !is_x && vloc >= 0 {
            if mw == MW_I64 { mov_mr_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else if mw == MW_U8 || mw == MW_I8 { mov_m8_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else if mw == MW_U16 || mw == MW_I16 { mov_m16_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
            else { mov_m32_r_sib(mut a, bloc, iloc, scale, disp, vloc) }
        } else if valid_sib && !is_x && ra.vreg_remat_kind[vc] == 1 && fits_i32(ra.vreg_remat_val[vc]) {
            let imm = ra.vreg_remat_val[vc]
            if mw == MW_I64 { mov_m64_i_sib(mut a, bloc, iloc, scale, disp, imm) }
            else if mw == MW_U8 || mw == MW_I8 { mov_m8_i_sib(mut a, bloc, iloc, scale, disp, imm) }
            else if mw == MW_U16 || mw == MW_I16 { mov_m16_i_sib(mut a, bloc, iloc, scale, disp, imm) }
            else { mov_m32_i_sib(mut a, bloc, iloc, scale, disp, imm) }
        } else if valid_sib && (mw == MW_F64 || mw == MW_F32) {
            let vx = load_xmm(mut a, m, ra, vc, SCRATCH_XMM0)
            if mw == MW_F64 { vmovsd_mx_sib(mut a, bloc, iloc, scale, disp, vx) }
            else { vmovss_mx_sib(mut a, bloc, iloc, scale, disp, vx) }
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
                load_gpr_into(mut a, ra, vc, RAX)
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
        pc_clear(mut ra.pc)
        let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
        let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
        let k2 = pc_vreg_kind(m, ra, vc); let v2 = pc_vreg_val(ra, vc)
        pc_add(mut ra.pc, PC_GPR, RDI, k0, v0)
        pc_add(mut ra.pc, PC_GPR, RSI, k1, v1)
        pc_add(mut ra.pc, PC_GPR, RCX, k2, v2)
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
        pc_clear(mut ra.pc)
        let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
        let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
        let k2 = pc_vreg_kind(m, ra, vc); let v2 = pc_vreg_val(ra, vc)
        pc_add(mut ra.pc, PC_GPR, RDI, k0, v0)
        pc_add(mut ra.pc, PC_GPR, RAX, k1, v1)
        pc_add(mut ra.pc, PC_GPR, RCX, k2, v2)
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
        pc_clear(mut ra.pc)
        let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
        let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
        let k2 = pc_vreg_kind(m, ra, vc); let v2 = pc_vreg_val(ra, vc)
        pc_add(mut ra.pc, PC_GPR, RDI, k0, v0)
        pc_add(mut ra.pc, PC_GPR, RSI, k1, v1)
        pc_add(mut ra.pc, PC_GPR, RCX, k2, v2)
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)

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

fn isel_call(mut a: X64Asm, m: MirMod, mut ra: RegAllocResult, iid: i64, is_tail: bool) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let st = m.in_aux_start[iid]
    let ln = m.in_aux_len[iid]

    // 1. Classify arguments into register args (int 0..5, flt 0..7) vs stack overflow args
    ra.stk_vregs.clear()
    ra.stk_offs.clear()
    pc_clear(mut ra.pc)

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
                pc_add(mut ra.pc, dk, x64_sysv_flt_reg(flt_idx), sk, sv)
                flt_idx += 1
            } else {
                let ssz = x64_ty_spill_size(ty)
                if ssz == 32 { stack_ymm = true }
                stk_bytes = align_up(stk_bytes, ssz)
                ra.stk_vregs.push(av)
                ra.stk_offs.push(stk_bytes)
                stk_bytes += ssz
            }
        } else {
            if int_idx < 6 {
                pc_add(mut ra.pc, PC_GPR, x64_sysv_int_reg(int_idx), sk, sv)
                int_idx += 1
            } else {
                ra.stk_vregs.push(av)
                ra.stk_offs.push(stk_bytes)
                stk_bytes += 8
            }
        }
        k += 1
    }

    // For indirect call/tailcall, route fn_ptr into R10 simultaneously in parallel copy!
    let is_ind = op == MOP_CALL_IND || op == MOP_TAILCALL_IND
    if is_ind {
        let fp = m.in_a[iid]
        let fpk = pc_vreg_kind(m, ra, fp)
        let fpv = pc_vreg_val(ra, fp)
        pc_add(mut ra.pc, PC_GPR, R10, fpk, fpv)
    }

    // The allocator keeps a frame for calls with stack arguments. The return
    // address at [rbp + 8] remains in place across the tail jump.
    if is_tail && tail_args_fit(m, ra.fid, stk_bytes, stack_ymm) {
        var si = 0
        while si < ra.stk_vregs.len() {
            let av = ra.stk_vregs[si]
            let ty = m.vreg_ty[av]
            let dk = if ty == MT_V256 { PC_MEM_RBP_YMM256 }
                else if ty == MT_V128 { PC_MEM_RBP_XMM128 }
                else if x64_ty_is_xmm(ty) { PC_MEM_RBP_XMM64 }
                else { PC_MEM_RBP_GPR }
            let sk = pc_vreg_kind(m, ra, av)
            let sv = pc_vreg_val(ra, av)
            pc_add(mut ra.pc, dk, 16 + ra.stk_offs[si], sk, sv)
            si += 1
        }
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
        while si < ra.stk_vregs.len() {
            let av = ra.stk_vregs[si]
            let off = ra.stk_offs[si]
            let ty = m.vreg_ty[av]
            if x64_ty_is_xmm(ty) {
                let ax = load_xmm(mut a, m, ra, av, SCRATCH_XMM0)
                if ty == MT_V256 { vmovdqu_my(mut a, RSP, off, ax) }
                else if ty == MT_V128 { vmovdqu_mx(mut a, RSP, off, ax) }
                else { vmovsd_mx(mut a, RSP, off, ax) }
            } else if ra.vreg_remat_kind[av] == 1 {
                mov_ri64(mut a, SCRATCH_GPR, ra.vreg_remat_val[av])
                mov_mr(mut a, RSP, off, SCRATCH_GPR)
            } else {
                let ar = load_gpr(mut a, ra, av, SCRATCH_GPR)
                mov_mr(mut a, RSP, off, ar)
            }
            si += 1
        }
    }

    // Marshal all register arguments (and R10 fn_ptr if indirect) cleanly
    x64_emit_parallel_copies_mut(mut a, mut ra.pc)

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

fn isel_sys_atomic_hw(mut a: X64Asm, m: MirMod, mut ra: RegAllocResult, iid: i64) {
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
        pc_clear(mut ra.pc)
        if va >= 0 {
            let sk = pc_vreg_kind(m, ra, va)
            let sv = pc_vreg_val(ra, va)
            pc_add(mut ra.pc, PC_GPR, RAX, sk, sv)
        } else {
            pc_add(mut ra.pc, PC_GPR, RAX, PC_IMM64, m.in_imm[iid])
        }
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var k: i64 = 0
        while k < ln && k < 6 {
            let av = m.aux_a[st + k]
            let sreg = sysv_syscall_arg_reg(k)
            let sk = pc_vreg_kind(m, ra, av)
            let sv = pc_vreg_val(ra, av)
            pc_add(mut ra.pc, PC_GPR, sreg, sk, sv)
            k += 1
        }
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
            load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
            mov_mr(mut a, aloc, 0, SCRATCH_GPR)
        } else if bloc >= 0 {
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            mov_mr(mut a, SCRATCH_GPR, 0, bloc)
        } else {
            push_r(mut a, RAX)
            load_gpr_into(mut a, ra, va, SCRATCH_GPR)
            load_gpr_into(mut a, ra, vb, RAX)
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
            load_gpr_into(mut a, ra, va, RAX)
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
        pc_clear(mut ra.pc)
        let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
        let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
        let k2 = pc_vreg_kind(m, ra, vc); let v2 = pc_vreg_val(ra, vc)
        pc_add(mut ra.pc, PC_GPR, RDX, k0, v0)
        pc_add(mut ra.pc, PC_GPR, RAX, k1, v1)
        pc_add(mut ra.pc, PC_GPR, RCX, k2, v2)
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)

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
                load_gpr_into(mut a, ra, va, RAX)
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
            pc_clear(mut ra.pc)
            let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
            let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
            pc_add(mut ra.pc, PC_GPR, RDX, k0, v0)
            pc_add(mut ra.pc, PC_GPR, RCX, k1, v1)
            x64_emit_parallel_copies_mut(mut a, mut ra.pc)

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
        pc_clear(mut ra.pc)
        let k0 = pc_vreg_kind(m, ra, va); let v0 = pc_vreg_val(ra, va)
        let k1 = pc_vreg_kind(m, ra, vb); let v1 = pc_vreg_val(ra, vb)
        pc_add(mut ra.pc, PC_GPR, RDI, k0, v0)
        pc_add(mut ra.pc, PC_GPR, RSI, k1, v1)
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)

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
                load_gpr_into(mut a, ra, vb, SCRATCH_GPR)
                if op == MOP_CRC32_U64 { crc32_r64_r64(mut a, dr, SCRATCH_GPR) }
                else { crc32_r64_r8(mut a, dr, SCRATCH_GPR) }
            } else {
                push_r(mut a, RAX)
                load_gpr_into(mut a, ra, va, SCRATCH_GPR)
                load_gpr_into(mut a, ra, vb, RAX)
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
        let dloc = ra.vreg_loc[dst]
        let bloc = ra.vreg_loc[vb]
        let dx = if dloc >= 0 && dloc != bloc { dloc } else { SCRATCH_XMM0 }
        let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        load_xmm_into(mut a, m, ra, va, dx)
        if op == MOP_AESENC { aesenc(mut a, dx, bx) }
        else if op == MOP_AESENCLAST { aesenclast(mut a, dx, bx) }
        else if op == MOP_PCLMUL { pclmulqdq(mut a, dx, bx, m.in_imm[iid]) }
        else if op == MOP_SHA256MSG1 { sha256msg1(mut a, dx, bx) }
        else { sha256msg2(mut a, dx, bx) }
        store_xmm(mut a, m, ra, dst, dx)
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
        let bloc = ra.vreg_loc[vb]
        let cloc = if vc >= 0 { ra.vreg_loc[vc] } else { -1 }
        let need_load_x0 = vc >= 0 && cloc != XMM0
        let need_save_x0 = need_load_x0 && dloc != XMM0
        let in_place = dloc >= 0 && dloc != bloc && !(vc >= 0 && dloc == XMM0) && !(need_load_x0 && dloc == cloc)
        let dx = if in_place { dloc } else { SCRATCH_XMM0 }
        if need_save_x0 {
            // SCRATCH_XMM1 may be needed for a spilled second operand.
            if ra.uses_ymm { vmovdqu_yy(mut a, SCRATCH_XMM2, YMM0) }
            else { vmovdqu_xx(mut a, SCRATCH_XMM2, XMM0) }
        }
        load_xmm_into(mut a, m, ra, va, dx)
        var bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
        if need_load_x0 {
            // If `b` was in XMM0, move `b` aside before setting XMM0 = wk
            if bx == XMM0 && !need_save_x0 {
                vmovdqu_xx(mut a, SCRATCH_XMM1, XMM0)
                bx = SCRATCH_XMM1
            } else if bx == XMM0 && need_save_x0 {
                bx = SCRATCH_XMM2
            }
            load_xmm_into(mut a, m, ra, vc, XMM0)
        }
        sha256rnds2(mut a, dx, bx)
        if need_save_x0 {
            if ra.uses_ymm { vmovdqu_yy(mut a, YMM0, SCRATCH_XMM2) }
            else { vmovdqu_xx(mut a, XMM0, SCRATCH_XMM2) }
        }
        store_xmm(mut a, m, ra, dst, dx)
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
        pc_clear(mut ra.pc)
        if vc >= 0 {
            let kc = pc_vreg_kind(m, ra, vc); let vc_v = pc_vreg_val(ra, vc)
            pc_add(mut ra.pc, PC_GPR, R10, kc, vc_v)
        }
        let ka = pc_vreg_kind(m, ra, va); let va_v = pc_vreg_val(ra, va)
        pc_add(mut ra.pc, PC_GPR, RAX, ka, va_v)
        if vb >= 0 {
            let kb = pc_vreg_kind(m, ra, vb); let vb_v = pc_vreg_val(ra, vb)
            pc_add(mut ra.pc, PC_GPR, RCX, kb, vb_v)
        } else {
            pc_add(mut ra.pc, PC_GPR, RCX, PC_IMM64, 0)
        }
        x64_emit_parallel_copies_mut(mut a, mut ra.pc)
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
        if db >= 0 && m.in_dead[db] == 0 && m.in_op[db] == MOP_VSPLAT {
            let scalar = m.in_a[db]
            let ds = m.vreg_def[scalar]
            if ds >= 0 && m.in_dead[ds] == 0 && m.in_op[ds] == MOP_CONST_I64 {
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
        // Fast path: uniform constant shift count -> single immediate shift instruction!
        let db = m.vreg_def[vb]
        if db >= 0 && m.in_dead[db] == 0 && m.in_op[db] == MOP_VSPLAT {
            let scalar = m.in_a[db]
            let ds = m.vreg_def[scalar]
            if ds >= 0 && m.in_dead[ds] == 0 && m.in_op[ds] == MOP_CONST_I64 {
                let cnt = m.in_imm[ds] & (bytes * 8 - 1)
                if bytes == 4 {
                    vpshiftd_imm(mut a, wide, left, arith, dx, ax, cnt)
                } else if arith {
                    if wide { vpxor(mut a, SCRATCH_XMM2, SCRATCH_XMM2, SCRATCH_XMM2) }
                    else { vpxor_128(mut a, SCRATCH_XMM2, SCRATCH_XMM2, SCRATCH_XMM2) }
                    vpcmpq(mut a, wide, true, SCRATCH_XMM2, SCRATCH_XMM2, ax)
                    if wide { vpxor(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM2) }
                    else { vpxor_128(mut a, SCRATCH_XMM0, ax, SCRATCH_XMM2) }
                    vpshiftq_imm(mut a, wide, false, SCRATCH_XMM0, SCRATCH_XMM0, cnt)
                    if wide { vpxor(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
                    else { vpxor_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM2) }
                } else {
                    vpshiftq_imm(mut a, wide, left, dx, ax, cnt)
                }
                store_xmm(mut a, m, ra, dst, dx)
                return
            }
        }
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
            if sub == VSUB_F64X4 { vmovupd_ym(mut a, dx, RBP, aoff + imm) }
            else if sub == VSUB_F64X2 { vmovupd_xm(mut a, dx, RBP, aoff + imm) }
            else if sub == VSUB_F32X8 { vmovups_ym(mut a, dx, RBP, aoff + imm) }
            else if is_256 { vmovdqu_ym(mut a, dx, RBP, aoff + imm) }
            else { vmovdqu_xm(mut a, dx, RBP, aoff + imm) }
        } else if fits_i32(imm) {
            let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
            if sub == VSUB_F64X4 { vmovupd_ym(mut a, dx, br, imm) }
            else if sub == VSUB_F64X2 { vmovupd_xm(mut a, dx, br, imm) }
            else if sub == VSUB_F32X8 { vmovups_ym(mut a, dx, br, imm) }
            else if is_256 { vmovdqu_ym(mut a, dx, br, imm) }
            else { vmovdqu_xm(mut a, dx, br, imm) }
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, imm, SCRATCH_GPR)
            if sub == VSUB_F64X4 { vmovupd_ym(mut a, dx, SCRATCH_GPR, 0) }
            else if sub == VSUB_F64X2 { vmovupd_xm(mut a, dx, SCRATCH_GPR, 0) }
            else if sub == VSUB_F32X8 { vmovups_ym(mut a, dx, SCRATCH_GPR, 0) }
            else if is_256 { vmovdqu_ym(mut a, dx, SCRATCH_GPR, 0) }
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
            if sub == VSUB_F64X4 { vmovupd_my(mut a, RBP, aoff + imm, vx) }
            else if sub == VSUB_F64X2 { vmovupd_mx(mut a, RBP, aoff + imm, vx) }
            else if sub == VSUB_F32X8 { vmovups_my(mut a, RBP, aoff + imm, vx) }
            else if vec_256 { vmovdqu_my(mut a, RBP, aoff + imm, vx) }
            else { vmovdqu_mx(mut a, RBP, aoff + imm, vx) }
        } else if fits_i32(imm) {
            let br = load_gpr(mut a, ra, va, SCRATCH_GPR)
            if sub == VSUB_F64X4 { vmovupd_my(mut a, br, imm, vx) }
            else if sub == VSUB_F64X2 { vmovupd_mx(mut a, br, imm, vx) }
            else if sub == VSUB_F32X8 { vmovups_my(mut a, br, imm, vx) }
            else if vec_256 { vmovdqu_my(mut a, br, imm, vx) }
            else { vmovdqu_mx(mut a, br, imm, vx) }
        } else {
            emit_compute_sib_addr(mut a, ra, va, -1, 1, imm, SCRATCH_GPR)
            if sub == VSUB_F64X4 { vmovupd_my(mut a, SCRATCH_GPR, 0, vx) }
            else if sub == VSUB_F64X2 { vmovupd_mx(mut a, SCRATCH_GPR, 0, vx) }
            else if sub == VSUB_F32X8 { vmovups_my(mut a, SCRATCH_GPR, 0, vx) }
            else if vec_256 { vmovdqu_my(mut a, SCRATCH_GPR, 0, vx) }
            else { vmovdqu_mx(mut a, SCRATCH_GPR, 0, vx) }
        }
        return
    }

    if dst < 0 { return }

    if op == MOP_VSPLAT {
        if ra.vreg_loc[dst] < 0 && ra.vreg_spill_off[dst] == 0 { return }
        let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
        var sx = SCRATCH_XMM0
        if x64_ty_is_xmm(m.vreg_ty[va]) {
            sx = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
        } else {
            let ar = load_gpr(mut a, ra, va, SCRATCH_GPR)
            vmovq_xr(mut a, SCRATCH_XMM0, ar)
        }
        if sub == VSUB_U8X16 { vpbroadcastb_128(mut a, dx, sx) }
        else if sub == VSUB_U8X32 { vpbroadcastb(mut a, dx, sx) }
        else if sub == VSUB_I32X4 { vpbroadcastd_128(mut a, dx, sx) }
        else if sub == VSUB_I32X8 { vpbroadcastd(mut a, dx, sx) }
        else if sub == VSUB_I64X2 { vpbroadcastq_128(mut a, dx, sx) }
        else if sub == VSUB_I64X4 { vpbroadcastq(mut a, dx, sx) }
        else if sub == VSUB_F64X2 { vmovddup_128(mut a, dx, sx) }
        else if sub == VSUB_F64X4 { vbroadcastsd(mut a, dx, sx) }
        else if sub == VSUB_F32X4 { vbroadcastss_128(mut a, dx, sx) }
        else { vbroadcastss(mut a, dx, sx) }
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
        if imm == 1 {
            vpmullw(mut a, is_256, dx, ax, bx)
        } else if imm == 2 {
            vpmulhuw(mut a, is_256, dx, ax, bx)
        } else if vsub_lane_bytes(sub) == 1 {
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
        } else if aloc >= 0 {
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM1)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, SCRATCH_XMM1, aloc, bx) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, SCRATCH_XMM1, aloc, bx) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, SCRATCH_XMM1, aloc, bx) }
            else { vfmadd231pd(mut a, SCRATCH_XMM1, aloc, bx) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM1)
        } else if bloc >= 0 {
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vc, SCRATCH_XMM1)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, SCRATCH_XMM1, ax, bloc) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, SCRATCH_XMM1, ax, bloc) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, SCRATCH_XMM1, ax, bloc) }
            else { vfmadd231pd(mut a, SCRATCH_XMM1, ax, bloc) }
            store_xmm(mut a, m, ra, dst, SCRATCH_XMM1)
        } else {
            // All three of dst, va, vb are spilled; temporarily borrow XMM0 via frame scratch
            if ra.uses_ymm { vmovdqu_my(mut a, RBP, ra.scratch_off, XMM0) }
            else { vmovdqu_mx(mut a, RBP, ra.scratch_off, XMM0) }
            load_xmm_into(mut a, m, ra, va, SCRATCH_XMM0)
            load_xmm_into(mut a, m, ra, vb, SCRATCH_XMM1)
            load_xmm_into(mut a, m, ra, vc, XMM0)
            if sub == VSUB_F32X4 { vfmadd231ps_128(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F32X8 { vfmadd231ps(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            else if sub == VSUB_F64X2 { vfmadd231pd_128(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            else { vfmadd231pd(mut a, XMM0, SCRATCH_XMM0, SCRATCH_XMM1) }
            store_xmm(mut a, m, ra, dst, XMM0)
            if ra.uses_ymm { vmovdqu_ym(mut a, XMM0, RBP, ra.scratch_off) }
            else { vmovdqu_xm(mut a, XMM0, RBP, ra.scratch_off) }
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
        } else if sub == VSUB_I32X4 {
            vpshufd_128(mut a, dx, ax, imm)
        } else if sub == VSUB_I64X2 {
            vpalignr_128(mut a, dx, ax, bx, imm)
        } else if sub == VSUB_I64X4 {
            if imm == 0 {
                if dx != ax { vmovdqu_xx(mut a, dx, ax) }
            } else {
                vextracti128(mut a, dx, ax, 1)
            }
        } else if is_256 {
            vpshufb(mut a, dx, ax, bx)
        } else {
            vpshufb_128(mut a, dx, ax, bx)
        }
        store_xmm(mut a, m, ra, dst, dx)
        return
    }

    if op == MOP_VMADDUBSW || op == MOP_VMADDWD {
        if imm == 1 {
            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if op == MOP_VMADDUBSW { vpmaddubsw(mut a, dx, ax, bx) }
            else { vpmaddwd(mut a, dx, ax, bx) }
            store_xmm(mut a, m, ra, dst, dx)
            return
        }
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
        // Register-only fast paths for f64x2 / f64x4 extraction (zero memory traffic!)
        if is_flt && (sub == VSUB_F64X2 || sub == VSUB_F64X4) {
            let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
            if lane == 0 {
                if dx != ax { vmovapd_xx(mut a, dx, ax) }
            } else if lane == 1 {
                vunpckhpd_128(mut a, dx, ax, ax)
            } else if lane == 2 {
                vextractf128(mut a, dx, ax, 1)
            } else {
                vextractf128(mut a, SCRATCH_XMM0, ax, 1)
                vunpckhpd_128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM0)
            }
            store_xmm(mut a, m, ra, dst, dx)
            return
        }
        // Lane 0 register fast path (zero memory traffic!)
        if lane == 0 {
            if is_flt {
                let dx = dst_xmm_or(ra, dst, SCRATCH_XMM0)
                if dx != ax { vmovapd_xx(mut a, dx, ax) }
                if lbytes == 4 && ty == MT_F64 { vcvtss2sd(mut a, dx, dx, dx) }
                store_xmm(mut a, m, ra, dst, dx)
            } else {
                let dr = dst_gpr_or(ra, dst, SCRATCH_GPR)
                if lbytes == 8 { vmovq_rx(mut a, dr, ax) }
                else if lbytes == 4 { vmovd_rx(mut a, dr, ax); movsx_r64_r32(mut a, dr, dr) }
                else { vmovd_rx(mut a, dr, ax); and_ri(mut a, dr, 0xFF) }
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
            if lbytes == 4 { vmovss_xm(mut a, dx, RBP, loff) }
            else { vmovsd_xm(mut a, dx, RBP, loff) }
            if lbytes == 4 && ty == MT_F64 { vcvtss2sd(mut a, dx, dx, dx) }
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
            if lbytes == 4 { vmovss_mx(mut a, RBP, loff, bx) }
            else { vmovsd_mx(mut a, RBP, loff, bx) }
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
                vmovapd_xx(mut a, dx, ax)
            }
            let pair = if vec_256 { dx } else { ax }
            vunpckhpd_128(mut a, SCRATCH_XMM1, pair, pair)
            vaddsd(mut a, dx, dx, SCRATCH_XMM1)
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
    mut ra: RegAllocResult,
    bb: i64,
    next_bb: i64,
    xcc: i64,
    tbb: i64,
    fbb: i64,
) {
    let t_lbl = ra.bb_lbls[ra.bb_rpo[tbb] - 1]
    let f_lbl = ra.bb_lbls[ra.bb_rpo[fbb] - 1]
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
        emit_phi_edge_copies(mut a, m, mut ra, bb, fbb)
        if fbb != next_bb {
            jmp_lbl(mut a, f_lbl)
        }
        return
    }

    // Case 3: Only true edge needs PHI copies (inline true trampoline)
    if need_t && !need_f {
        jcc_lbl(mut a, xcc_invert(xcc), f_lbl)
        emit_phi_edge_copies(mut a, m, mut ra, bb, tbb)
        if tbb != next_bb {
            jmp_lbl(mut a, t_lbl)
        }
        return
    }

    // Case 4: Both edges need PHI copies (split both critical edges inline!)
    let lbl_true_edge = x64_new_label(mut a)
    jcc_lbl(mut a, xcc, lbl_true_edge)
    emit_phi_edge_copies(mut a, m, mut ra, bb, fbb)
    jmp_lbl(mut a, f_lbl)
    x64_bind_label(mut a, lbl_true_edge)
    emit_phi_edge_copies(mut a, m, mut ra, bb, tbb)
    if tbb != next_bb {
        jmp_lbl(mut a, t_lbl)
    }
}

fn is_pure_br_icmp_hdr(m: MirMod, bb: i64) -> bool {
    let hterm = m.bb_last[bb]
    if hterm < 0 || m.in_op[hterm] != MOP_BR_ICMP { return false }
    let tbb = mir_unpack_true_bb(m.in_imm[hterm])
    let fbb = mir_unpack_false_bb(m.in_imm[hterm])
    if tbb == fbb { return false }
    var hi = m.bb_first[bb]
    while hi >= 0 && hi != hterm {
        let hop = m.in_op[hi]
        if hop != MOP_PHI && hop != MOP_NOP { return false }
        hi = m.in_next[hi]
    }
    true
}

fn isel_terminator(
    mut a: X64Asm,
    m: MirMod,
    mut ra: RegAllocResult,
    bb: i64,
    cur_rpo: i64,
    next_bb: i64,
    iid: i64,
) {
    let op = m.in_op[iid]

    if op == MOP_JMP {
        let tgt = m.in_imm[iid]
        emit_phi_edge_copies(mut a, m, mut ra, bb, tgt)
        // Bottom-test folding on loop back-edges: if `tgt` is a pure `PHI + BR_ICMP`
        // loop header, duplicate its compare+branch directly at the latch to eliminate
        // the unconditional back-edge `jmp` and turn the loop into bottom-tested form.
        if tgt != next_bb && tgt != bb && ra.cfg_loop_depth[cur_rpo] > 0 {
            let tr = ra.bb_rpo[tgt] - 1
            if tr >= 0 && ra.cfg_is_loop_hdr[tr] != 0 && is_pure_br_icmp_hdr(m, tgt) {
                let hterm = m.bb_last[tgt]
                let tbb = mir_unpack_true_bb(m.in_imm[hterm])
                let fbb = mir_unpack_false_bb(m.in_imm[hterm])
                let xcc = emit_icmp_flags(mut a, m, ra, m.in_a[hterm], m.in_b[hterm], m.in_sub[hterm])
                emit_cond_branch_with_phis(mut a, m, mut ra, tgt, next_bb, xcc, tbb, fbb)
                return
            }
        }
        if tgt != next_bb {
            jmp_lbl(mut a, ra.bb_lbls[ra.bb_rpo[tgt] - 1])
        }
        return
    }

    if op == MOP_BR {
        let tbb = m.in_b[iid]
        let fbb = m.in_c[iid]
        if tbb == fbb {
            emit_phi_edge_copies(mut a, m, mut ra, bb, tbb)
            if tbb != next_bb { jmp_lbl(mut a, ra.bb_lbls[ra.bb_rpo[tbb] - 1]) }
            return
        }
        let cr = load_gpr(mut a, ra, m.in_a[iid], SCRATCH_GPR)
        test_rr(mut a, cr, cr)
        emit_cond_branch_with_phis(mut a, m, mut ra, bb, next_bb, XCC_NE, tbb, fbb)
        return
    }

    if op == MOP_BR_ICMP {
        let imm = m.in_imm[iid]
        let tbb = mir_unpack_true_bb(imm)
        let fbb = mir_unpack_false_bb(imm)
        if tbb == fbb {
            emit_phi_edge_copies(mut a, m, mut ra, bb, tbb)
            if tbb != next_bb { jmp_lbl(mut a, ra.bb_lbls[ra.bb_rpo[tbb] - 1]) }
            return
        }
        let xcc = emit_icmp_flags(mut a, m, ra, m.in_a[iid], m.in_b[iid], m.in_sub[iid])
        emit_cond_branch_with_phis(mut a, m, mut ra, bb, next_bb, xcc, tbb, fbb)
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
        isel_call(mut a, m, mut ra, iid, true)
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

// O(1) exact check using `ra.vreg_uses[v]` counted during register allocation.
fn vreg_used_outside_sel_chain(m: MirMod, ra: RegAllocResult, v: i64, first_sel: i64, after_sel: i64) -> bool {
    var inside: i64 = 0
    var cur = first_sel
    while cur >= 0 && cur != after_sel {
        let op = m.in_op[cur]
        let mask = ra.op_mask_tbl[op]
        if (mask & 1) != 0 && m.in_a[cur] == v { inside += 1 }
        if (mask & 2) != 0 && m.in_b[cur] == v { inside += 1 }
        if (mask & 4) != 0 && m.in_c[cur] == v { inside += 1 }
        if (mask & 8) != 0 {
            let st = m.in_aux_start[cur]
            let ln = m.in_aux_len[cur]
            var k: i64 = 0
            while k < ln {
                let av = if op == MOP_PHI { m.aux_b[st + k] } else { m.aux_a[st + k] }
                if av == v { inside += 1 }
                k += 1
            }
        }
        cur = m.in_next[cur]
    }
    ra.vreg_uses[v] > inside
}

fn x64_codegen_fn_into(mut a: X64Asm, m: MirMod, fid: i64, mut ra: RegAllocResult) {
    x64_regalloc_fn_into(m, fid, a.darwin, mut ra)
    let n_rpo = ra.cfg_n_rpo
    if n_rpo == 0 { return }

    x64_align(mut a, 16)
    x64_mark_fn(mut a, fid)

    // Pre-allocate an assembly label for every reachable RPO basic block
    ra.bb_lbls.clear()
    var r: i64 = 0
    while r < n_rpo {
        ra.bb_lbls.push(x64_new_label(mut a))
        r += 1
    }

    // Emit function prologue & ABI parameter unpacking (with shrink-wrapped early return)
    emit_prologue(mut a, m, fid, mut ra)

    // Build block emission order: sink cold trap blocks (`MOP_UNREACHABLE`) and
    // cold slow-path call blocks inside loops (e.g. `grace_vec_grow`) to the end
    // so hot fast paths fall straight through in dense L1i cache lines.
    ra.emit_order.clear()
    if n_rpo == 1 {
        ra.emit_order.push(0)
        if ra.is_cold.len() == 0 { ra.is_cold.push(0) } else { ra.is_cold[0] = 0 }
        if ra.align_body.len() == 0 { ra.align_body.push(0) } else { ra.align_body[0] = 0 }
    } else {
        while ra.bb_has_call.len() < n_rpo { ra.bb_has_call.push(0) }
        while ra.is_cold.len() < n_rpo { ra.is_cold.push(0) }
        while ra.align_body.len() < n_rpo { ra.align_body.push(0) }
        r = 0
        while r < n_rpo {
            ra.bb_has_call[r] = 0
            ra.is_cold[r] = 0
            ra.align_body[r] = 0
            r += 1
        }
        r = 0
        while r < n_rpo {
            let bb = ra.rpo[r]
            if ra.cfg_has_back_edge {
                var ci = m.bb_first[bb]
                while ci >= 0 {
                    let cop = m.in_op[ci]
                    if cop == MOP_CALL || cop == MOP_CALL_IND || cop == MOP_CALL_EXT {
                        ra.bb_has_call[r] = 1
                        break
                    }
                    ci = m.in_next[ci]
                }
            }
            if r > 0 {
                let term = m.bb_last[bb]
                if term >= 0 && m.in_op[term] == MOP_UNREACHABLE {
                    ra.is_cold[r] = 1
                }
            }
            if ra.cfg_is_loop_hdr[r] != 0 && is_pure_br_icmp_hdr(m, bb) {
                let hterm = m.bb_last[bb]
                let tbb = mir_unpack_true_bb(m.in_imm[hterm])
                let fbb = mir_unpack_false_bb(m.in_imm[hterm])
                let tr = ra.bb_rpo[tbb] - 1
                let fr = ra.bb_rpo[fbb] - 1
                if tr > 0 && ra.cfg_loop_depth[tr] >= ra.cfg_loop_depth[r] { ra.align_body[tr] = 1 }
                if fr > 0 && ra.cfg_loop_depth[fr] >= ra.cfg_loop_depth[r] { ra.align_body[fr] = 1 }
            }
            r += 1
        }
        if ra.cfg_has_back_edge {
            r = 1
            while r < n_rpo {
                if ra.is_cold[r] == 0 && ra.bb_has_call[r] != 0 && ra.cfg_loop_depth[r] > 0 &&
                   ra.cfg_is_loop_hdr[r] == 0 && ra.cfg_pred_len[r] == 1
                {
                    let pr = ra.cfg_preds[ra.cfg_pred_start[r]]
                    if ra.cfg_loop_depth[pr] == ra.cfg_loop_depth[r] && ra.cfg_succ_len[pr] == 2 {
                        let s0 = ra.cfg_succs[ra.cfg_succ_start[pr]]
                        let s1 = ra.cfg_succs[ra.cfg_succ_start[pr] + 1]
                        let sib = if s0 == r { s1 } else { s0 }
                        if sib != r && ra.cfg_loop_depth[sib] == ra.cfg_loop_depth[r] && ra.bb_has_call[sib] == 0 {
                            ra.is_cold[r] = 1
                        }
                    }
                }
                r += 1
            }
        }
        r = 0
        while r < n_rpo {
            if ra.is_cold[r] == 0 { ra.emit_order.push(r) }
            r += 1
        }
        r = 0
        while r < n_rpo {
            if ra.is_cold[r] != 0 { ra.emit_order.push(r) }
            r += 1
        }
    }

    // Emit every reachable block in hot-first order
    var ei: i64 = 0
    while ei < n_rpo {
        r = ra.emit_order[ei]
        let bb = ra.rpo[r]
        let next_bb = if ei + 1 < n_rpo { ra.rpo[ra.emit_order[ei + 1]] } else { -1 }

        // Align natural loop headers and bottom-tested loop bodies to 16 bytes
        if r > 0 && ra.is_cold[r] == 0 && (ra.cfg_is_loop_hdr[r] != 0 || ra.align_body[r] != 0) {
            x64_align(mut a, 16)
        }
        x64_bind_label(mut a, ra.bb_lbls[r])

        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if ((a.windows || a.darwin) && op == MOP_SYSCALL) || (!a.darwin && op == MOP_SET_THREAD_PTR) {
                let os = if a.windows { "Windows" } else if a.darwin { "Darwin" } else { "Linux" }
                a.error = os + " x64 cannot emit " + mir_op_name(op) + " in " + m.fn_names.get(fid)
                x64_regalloc_finish_fn(mut ra)
                return
            }
            if op == MOP_NOP || op == MOP_PHI || op == MOP_ARG {
                // Handled at prologue or predecessor edges
            } else if (op >= MOP_CONST_I64 && op <= MOP_ALLOCA) || op == MOP_BLACK_BOX {
                isel_const_copy_alloca(mut a, m, ra, iid)
            } else if op == MOP_ADD || op == MOP_SUB || op == MOP_MUL ||
                      op == MOP_AND || op == MOP_OR || op == MOP_XOR
            {
                // Fuse adjacent `MOP_AND(x, imm32)` + `MOP_ICMP(and_v, 0)` + GPR `MOP_SELECT` chain
                // (or `MOP_BR_ICMP(and_v, 0)` without PHI copies) directly into `test r, imm32`!
                if op == MOP_AND && m.in_dst[iid] >= 0 {
                    let adst = m.in_dst[iid]
                    let folded = x64_imm_operand(m, MOP_AND, m.in_a[iid], m.in_b[iid])
                    let nxt_i = m.in_next[iid]
                    if folded != 0 && nxt_i >= 0 {
                        let x_v = if folded == 1 { m.in_b[iid] } else { m.in_a[iid] }
                        let imm_v = if folded == 1 { m.in_a[iid] } else { m.in_b[iid] }
                        let mask_imm = const_i64_val(m, imm_v)
                        let nop = m.in_op[nxt_i]
                        if (nop == MOP_ICMP || nop == MOP_BR_ICMP) &&
                           (m.in_sub[nxt_i] == CC_EQ || m.in_sub[nxt_i] == CC_NE) &&
                           m.in_a[nxt_i] == adst &&
                           x64_imm_operand(m, MOP_ICMP, m.in_a[nxt_i], m.in_b[nxt_i]) == 2 &&
                           const_i64_val(m, m.in_b[nxt_i]) == 0
                        {
                            let xcc = if m.in_sub[nxt_i] == CC_EQ { XCC_E } else { XCC_NE }
                            if nop == MOP_ICMP && m.in_dst[nxt_i] >= 0 {
                                let cdst = m.in_dst[nxt_i]
                                let first_sel = m.in_next[nxt_i]
                                var scan = first_sel
                                var chain_len: i64 = 0
                                while scan >= 0 && m.in_op[scan] == MOP_SELECT &&
                                      m.in_a[scan] == cdst && m.in_b[scan] != cdst && m.in_c[scan] != cdst &&
                                      m.in_b[scan] != adst && m.in_c[scan] != adst &&
                                      m.in_dst[scan] >= 0 && !x64_ty_is_xmm(m.in_ty[scan]) &&
                                      ra.vreg_loc[m.in_dst[scan]] >= 0
                                {
                                    chain_len += 1
                                    scan = m.in_next[scan]
                                }
                                if chain_len > 0 &&
                                   !vreg_used_outside_sel_chain(m, ra, adst, nxt_i, first_sel) &&
                                   !vreg_used_outside_sel_chain(m, ra, cdst, first_sel, scan)
                                {
                                    let xr = load_gpr(mut a, ra, x_v, SCRATCH_GPR)
                                    test_ri(mut a, xr, mask_imm)
                                    var si = first_sel
                                    while si != scan {
                                        emit_gpr_select_with_flags(mut a, ra, xcc, m.in_dst[si], m.in_b[si], m.in_c[si])
                                        si = m.in_next[si]
                                    }
                                    iid = scan
                                    continue
                                }
                            } else if nop == MOP_BR_ICMP {
                                let tbb = mir_unpack_true_bb(m.in_imm[nxt_i])
                                let fbb = mir_unpack_false_bb(m.in_imm[nxt_i])
                                if !phi_edge_needs_copy(m, ra, bb, tbb) &&
                                   !phi_edge_needs_copy(m, ra, bb, fbb) &&
                                   !vreg_used_outside_sel_chain(m, ra, adst, nxt_i, m.in_next[nxt_i])
                                {
                                    let xr = load_gpr(mut a, ra, x_v, SCRATCH_GPR)
                                    test_ri(mut a, xr, mask_imm)
                                    let tr_idx = ra.bb_rpo[tbb] - 1
                                    let fr_idx = ra.bb_rpo[fbb] - 1
                                    let t_lbl = ra.bb_lbls[if tr_idx >= 0 { tr_idx } else { 0 }]
                                    let f_lbl = ra.bb_lbls[if fr_idx >= 0 { fr_idx } else { 0 }]
                                    if fbb == next_bb {
                                        jcc_lbl(mut a, xcc, t_lbl)
                                    } else if tbb == next_bb {
                                        jcc_lbl(mut a, xcc_invert(xcc), f_lbl)
                                    } else {
                                        jcc_lbl(mut a, xcc, t_lbl)
                                        jmp_lbl(mut a, f_lbl)
                                    }
                                    iid = m.in_next[nxt_i]
                                    continue
                                }
                            }
                        }
                    }
                }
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
                if (op == MOP_SADD_OVF || op == MOP_SSUB_OVF || op == MOP_SMUL_OVF) && m.in_dst[iid] >= 0 {
                    let odst = m.in_dst[iid]
                    let nxt_i = m.in_next[iid]
                    if nxt_i >= 0 && m.in_op[nxt_i] == MOP_BR && m.in_a[nxt_i] == odst &&
                       !vreg_used_outside_sel_chain(m, ra, odst, nxt_i, m.in_next[nxt_i])
                    {
                        let tbb = m.in_b[nxt_i]
                        let fbb = m.in_c[nxt_i]
                        if tbb == fbb {
                            emit_phi_edge_copies(mut a, m, mut ra, bb, tbb)
                            if tbb != next_bb {
                                jmp_lbl(mut a, ra.bb_lbls[ra.bb_rpo[tbb] - 1])
                            }
                        } else {
                            emit_ovf_flags(mut a, m, ra, op, m.in_a[iid], m.in_b[iid])
                            emit_cond_branch_with_phis(mut a, m, mut ra, bb, next_bb, XCC_O, tbb, fbb)
                        }
                        iid = m.in_next[nxt_i]
                        continue
                    }
                }
                isel_int_unary_sat_ovf(mut a, m, ra, iid)
            } else if op == MOP_ICMP || op == MOP_SELECT {
                // Fuse `MOP_ICMP` + consecutive GPR `MOP_SELECT` chain into direct `cmp/test` + `cmovcc`!
                if op == MOP_ICMP && m.in_dst[iid] >= 0 {
                    let cdst = m.in_dst[iid]
                    let first_sel = m.in_next[iid]
                    var scan = first_sel
                    var chain_len: i64 = 0
                    while scan >= 0 && m.in_op[scan] == MOP_SELECT &&
                          m.in_a[scan] == cdst && m.in_b[scan] != cdst && m.in_c[scan] != cdst &&
                          m.in_dst[scan] >= 0 && !x64_ty_is_xmm(m.in_ty[scan]) &&
                          ra.vreg_loc[m.in_dst[scan]] >= 0
                    {
                        chain_len += 1
                        scan = m.in_next[scan]
                    }
                    if chain_len > 0 && !vreg_used_outside_sel_chain(m, ra, cdst, first_sel, scan) {
                        let xcc = emit_icmp_flags(mut a, m, ra, m.in_a[iid], m.in_b[iid], m.in_sub[iid])
                        var si = first_sel
                        while si != scan {
                            emit_gpr_select_with_flags(mut a, ra, xcc, m.in_dst[si], m.in_b[si], m.in_c[si])
                            si = m.in_next[si]
                        }
                        iid = scan
                        continue
                    }
                }
                isel_icmp_select(mut a, m, ra, iid)
            } else if op >= MOP_FADD && op <= MOP_F32_TO_F16 {
                // Fuse single-use `MOP_FMUL` + `MOP_FSUB` (`c - a*b`) into `vfnmadd231sd`!
                if op == MOP_FMUL && m.in_ty[iid] == MT_F64 && m.in_dst[iid] >= 0 {
                    let nxt_i = m.in_next[iid]
                    let mv = m.in_dst[iid]
                    if nxt_i >= 0 && m.in_op[nxt_i] == MOP_FSUB && m.in_ty[nxt_i] == MT_F64 &&
                       m.in_dst[nxt_i] >= 0 && m.in_b[nxt_i] == mv && m.in_a[nxt_i] != mv &&
                       !vreg_used_outside_sel_chain(m, ra, mv, nxt_i, m.in_next[nxt_i])
                    {
                        let va = m.in_a[iid]
                        let vb = m.in_b[iid]
                        let vc = m.in_a[nxt_i]
                        let fdst = m.in_dst[nxt_i]
                        let dloc = ra.vreg_loc[fdst]
                        let aloc = ra.vreg_loc[va]
                        let bloc = ra.vreg_loc[vb]
                        if dloc >= 0 && dloc != aloc && dloc != bloc {
                            load_xmm_into(mut a, m, ra, vc, dloc)
                            let ax = load_xmm(mut a, m, ra, va, SCRATCH_XMM0)
                            let bx = load_xmm(mut a, m, ra, vb, SCRATCH_XMM1)
                            vfnmadd231sd(mut a, dloc, ax, bx)
                            iid = m.in_next[nxt_i]
                            continue
                        }
                    }
                }
                isel_float_op(mut a, m, ra, iid)
            } else if op >= MOP_LOAD && op <= MOP_PREFETCH {
                isel_mem_op(mut a, m, mut ra, iid)
            } else if op >= MOP_JMP && op <= MOP_UNREACHABLE {
                isel_terminator(mut a, m, mut ra, bb, r, next_bb, iid)
            } else if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT {
                isel_call(mut a, m, mut ra, iid, false)
            } else if op >= MOP_SYSCALL && op <= MOP_SET_THREAD_PTR {
                isel_sys_atomic_hw(mut a, m, mut ra, iid)
            } else if op >= MOP_VSPLAT && op <= MOP_VSHL {
                // Fuse `vextract.f64x4/f64x2 (lane 0)` + `fadd`/`fsub` (eliminates redundant lane-0 `vmovapd`!)
                if op == MOP_VEXTRACT && (m.in_sub[iid] == VSUB_F64X2 || m.in_sub[iid] == VSUB_F64X4) &&
                   m.in_imm[iid] == 0 && m.in_dst[iid] >= 0
                {
                    let ev0 = m.in_dst[iid]
                    let i1 = m.in_next[iid]
                    if i1 >= 0 && (m.in_op[i1] == MOP_FADD || m.in_op[i1] == MOP_FSUB) &&
                       m.in_ty[i1] == MT_F64 && m.in_dst[i1] >= 0 &&
                       ((m.in_b[i1] == ev0 && m.in_a[i1] != ev0) ||
                        (m.in_op[i1] == MOP_FADD && m.in_a[i1] == ev0 && m.in_b[i1] != ev0)) &&
                       !vreg_used_outside_sel_chain(m, ra, ev0, i1, m.in_next[i1])
                    {
                        let other_v = if m.in_b[i1] == ev0 { m.in_a[i1] } else { m.in_b[i1] }
                        let vx = load_xmm(mut a, m, ra, m.in_a[iid], SCRATCH_XMM0)
                        let ox = load_xmm(mut a, m, ra, other_v, SCRATCH_XMM1)
                        let dx = dst_xmm_or(ra, m.in_dst[i1], SCRATCH_XMM0)
                        if m.in_op[i1] == MOP_FADD { vaddsd(mut a, dx, ox, vx) }
                        else { vsubsd(mut a, dx, ox, vx) }
                        store_xmm(mut a, m, ra, m.in_dst[i1], dx)
                        iid = m.in_next[i1]
                        continue
                    }
                }
                // Fuse `vextract.f64x4 (lane 2) + fadd/fsub + vextract.f64x4 (lane 3) + fadd/fsub`
                // into a single `vextractf128` + `vaddsd/vsubsd` + `vunpckhpd` + `vaddsd/vsubsd`!
                if op == MOP_VEXTRACT && m.in_sub[iid] == VSUB_F64X4 && m.in_imm[iid] == 2 && m.in_dst[iid] >= 0 {
                    let vec_v = m.in_a[iid]
                    let ev2 = m.in_dst[iid]
                    let i1 = m.in_next[iid]
                    if i1 >= 0 && (m.in_op[i1] == MOP_FADD || m.in_op[i1] == MOP_FSUB) &&
                       m.in_ty[i1] == MT_F64 && m.in_dst[i1] >= 0 &&
                       ((m.in_b[i1] == ev2 && m.in_a[i1] != ev2) ||
                        (m.in_op[i1] == MOP_FADD && m.in_a[i1] == ev2 && m.in_b[i1] != ev2))
                    {
                        let acc1 = if m.in_b[i1] == ev2 { m.in_a[i1] } else { m.in_b[i1] }
                        let acc2 = m.in_dst[i1]
                        let i2 = m.in_next[i1]
                        if i2 >= 0 && m.in_op[i2] == MOP_VEXTRACT && m.in_sub[i2] == VSUB_F64X4 &&
                           m.in_imm[i2] == 3 && m.in_a[i2] == vec_v && m.in_dst[i2] >= 0
                        {
                            let ev3 = m.in_dst[i2]
                            let i3 = m.in_next[i2]
                            if i3 >= 0 && (m.in_op[i3] == MOP_FADD || m.in_op[i3] == MOP_FSUB) &&
                               m.in_ty[i3] == MT_F64 && m.in_dst[i3] >= 0 &&
                               ((m.in_a[i3] == acc2 && m.in_b[i3] == ev3) ||
                                (m.in_op[i3] == MOP_FADD && m.in_a[i3] == ev3 && m.in_b[i3] == acc2)) &&
                               !vreg_used_outside_sel_chain(m, ra, ev2, i1, m.in_next[i1]) &&
                               !vreg_used_outside_sel_chain(m, ra, acc2, i3, m.in_next[i3]) &&
                               !vreg_used_outside_sel_chain(m, ra, ev3, i3, m.in_next[i3])
                            {
                                let vx = load_xmm(mut a, m, ra, vec_v, SCRATCH_XMM0)
                                vextractf128(mut a, SCRATCH_XMM1, vx, 1)
                                let ax = load_xmm(mut a, m, ra, acc1, SCRATCH_XMM0)
                                let dx = dst_xmm_or(ra, m.in_dst[i3], SCRATCH_XMM0)
                                if m.in_op[i1] == MOP_FADD { vaddsd(mut a, dx, ax, SCRATCH_XMM1) }
                                else { vsubsd(mut a, dx, ax, SCRATCH_XMM1) }
                                vunpckhpd_128(mut a, SCRATCH_XMM1, SCRATCH_XMM1, SCRATCH_XMM1)
                                if m.in_op[i3] == MOP_FADD { vaddsd(mut a, dx, dx, SCRATCH_XMM1) }
                                else { vsubsd(mut a, dx, dx, SCRATCH_XMM1) }
                                store_xmm(mut a, m, ra, m.in_dst[i3], dx)
                                iid = m.in_next[i3]
                                continue
                            }
                        }
                    }
                }
                // Fuse register-only `VSPLAT + VINSERT*` packing of f64x4 / f64x2 (zero memory!)
                if op == MOP_VSPLAT && m.in_dst[iid] >= 0 &&
                   (m.in_sub[iid] == VSUB_F64X4 || m.in_sub[iid] == VSUB_F64X2)
                {
                    let psub = m.in_sub[iid]
                    let v0 = m.in_dst[iid]
                    let i1 = m.in_next[iid]
                    if i1 >= 0 && m.in_op[i1] == MOP_VINSERT && m.in_sub[i1] == psub &&
                       m.in_a[i1] == v0 && m.in_imm[i1] == 1 && m.in_dst[i1] >= 0 &&
                       !vreg_used_outside_sel_chain(m, ra, v0, i1, m.in_next[i1])
                    {
                        if psub == VSUB_F64X2 {
                            let ax = load_xmm(mut a, m, ra, m.in_a[iid], SCRATCH_XMM0)
                            let bx = load_xmm(mut a, m, ra, m.in_b[i1], SCRATCH_XMM1)
                            let dx = dst_xmm_or(ra, m.in_dst[i1], SCRATCH_XMM0)
                            vunpcklpd_128(mut a, dx, ax, bx)
                            store_xmm(mut a, m, ra, m.in_dst[i1], dx)
                            iid = m.in_next[i1]
                            continue
                        }
                        let v1 = m.in_dst[i1]
                        let i2 = m.in_next[i1]
                        if i2 >= 0 && m.in_op[i2] == MOP_VINSERT && m.in_sub[i2] == VSUB_F64X4 &&
                           m.in_a[i2] == v1 && m.in_imm[i2] == 2 && m.in_dst[i2] >= 0 &&
                           !vreg_used_outside_sel_chain(m, ra, v1, i2, m.in_next[i2])
                        {
                            let v2 = m.in_dst[i2]
                            let i3 = m.in_next[i2]
                            if i3 >= 0 && m.in_op[i3] == MOP_VINSERT && m.in_sub[i3] == VSUB_F64X4 &&
                               m.in_a[i3] == v2 && m.in_imm[i3] == 3 && m.in_dst[i3] >= 0 &&
                               !vreg_used_outside_sel_chain(m, ra, v2, i3, m.in_next[i3])
                            {
                                let dloc = ra.vreg_loc[m.in_dst[i3]]
                                let cloc = ra.vreg_loc[m.in_b[i2]]
                                let eloc = ra.vreg_loc[m.in_b[i3]]
                                let ax = load_xmm(mut a, m, ra, m.in_a[iid], SCRATCH_XMM0)
                                let bx = load_xmm(mut a, m, ra, m.in_b[i1], SCRATCH_XMM1)
                                if dloc >= 0 && dloc != cloc && dloc != eloc {
                                    vunpcklpd_128(mut a, dloc, ax, bx)
                                    let cx = load_xmm(mut a, m, ra, m.in_b[i2], SCRATCH_XMM0)
                                    let ex = load_xmm(mut a, m, ra, m.in_b[i3], SCRATCH_XMM1)
                                    vunpcklpd_128(mut a, SCRATCH_XMM0, cx, ex)
                                    vinsertf128(mut a, dloc, dloc, SCRATCH_XMM0, 1)
                                } else {
                                    vunpcklpd_128(mut a, SCRATCH_XMM0, ax, bx)
                                    vmovdqu_mx(mut a, RBP, ra.scratch_off, SCRATCH_XMM0)
                                    let cx = load_xmm(mut a, m, ra, m.in_b[i2], SCRATCH_XMM0)
                                    let ex = load_xmm(mut a, m, ra, m.in_b[i3], SCRATCH_XMM1)
                                    vunpcklpd_128(mut a, SCRATCH_XMM1, cx, ex)
                                    vmovdqu_xm(mut a, SCRATCH_XMM0, RBP, ra.scratch_off)
                                    let dx = dst_xmm_or(ra, m.in_dst[i3], SCRATCH_XMM0)
                                    vinsertf128(mut a, dx, SCRATCH_XMM0, SCRATCH_XMM1, 1)
                                    store_xmm(mut a, m, ra, m.in_dst[i3], dx)
                                }
                                iid = m.in_next[i3]
                                continue
                            }
                        }
                    }
                }
                // Fuse single-use `MOP_VLOAD.f64x4` + `MOP_VFMA.f64x4` into memory-operand `vfmadd231pd`!
                if op == MOP_VLOAD && m.in_sub[iid] == VSUB_F64X4 && m.in_dst[iid] >= 0 {
                    let nxt_i = m.in_next[iid]
                    let ld_v = m.in_dst[iid]
                    let disp = m.in_imm[iid]
                    let base_v = m.in_a[iid]
                    if nxt_i >= 0 && m.in_op[nxt_i] == MOP_VFMA && m.in_sub[nxt_i] == VSUB_F64X4 &&
                       m.in_dst[nxt_i] >= 0 && fits_i32(disp) && try_alloca_rbp_off(m, ra, base_v) == 0 &&
                       m.in_c[nxt_i] != ld_v &&
                       ((m.in_a[nxt_i] == ld_v && m.in_b[nxt_i] != ld_v) ||
                        (m.in_b[nxt_i] == ld_v && m.in_a[nxt_i] != ld_v))
                    {
                        let other_v = if m.in_a[nxt_i] == ld_v { m.in_b[nxt_i] } else { m.in_a[nxt_i] }
                        let acc_v = m.in_c[nxt_i]
                        let fma_dst = m.in_dst[nxt_i]
                        let dloc = ra.vreg_loc[fma_dst]
                        let oloc = ra.vreg_loc[other_v]
                        if dloc >= 0 && dloc != oloc &&
                           !vreg_used_outside_sel_chain(m, ra, ld_v, nxt_i, m.in_next[nxt_i])
                        {
                            load_xmm_into(mut a, m, ra, acc_v, dloc)
                            let ox = load_xmm(mut a, m, ra, other_v, SCRATCH_XMM0)
                            let br = load_gpr(mut a, ra, base_v, SCRATCH_GPR)
                            vfmadd231pd_m(mut a, dloc, ox, br, disp)
                            iid = m.in_next[nxt_i]
                            continue
                        }
                    }
                }
                isel_simd_op(mut a, m, ra, iid)
            }
            iid = m.in_next[iid]
        }
        ei += 1
    }

    x64_patch_labels(mut a)
    x64_regalloc_finish_fn(mut ra)
}

fn x64_codegen_shard(m: MirMod, fid_lo: i64, fid_hi: i64, mut a: X64Asm) {
    if fid_lo >= fid_hi { return }
    var ra = x64_regalloc_new_worker(m)
    var fid: i64 = fid_lo
    while fid < fid_hi {
        if m.fn_entry_bb[fid] >= 0 {
            x64_codegen_fn_into(mut a, m, fid, mut ra)
            if str.len(a.error) != 0 { return }
        }
        fid += 1
    }
}

fn x64_merge_shard(mut dst: X64Asm, src: X64Asm, fid_lo: i64, fid_hi: i64) {
    if str.len(dst.error) != 0 { return }
    if str.len(src.error) != 0 {
        dst.error = src.error
        return
    }
    if src.code.len() == 0 { return }
    x64_align(mut dst, 16)
    let base_off = dst.code.len()
    dst.code.push_bytes(src.code)
    let n_offs = src.fn_offs.len()
    while dst.fn_offs.len() < fid_hi && dst.fn_offs.len() < n_offs {
        dst.fn_offs.push(-1)
    }
    var fid: i64 = fid_lo
    let lim = if fid_hi < n_offs { fid_hi } else { n_offs }
    while fid < lim {
        let off = src.fn_offs[fid]
        if off >= 0 {
            dst.fn_offs[fid] = base_off + off
        }
        fid += 1
    }
    let n_rel = src.rel_pos.len()
    var k: i64 = 0
    while k < n_rel {
        dst.rel_pos.push(base_off + src.rel_pos[k])
        dst.rel_kind.push(src.rel_kind[k])
        dst.rel_sym.push(src.rel_sym[k])
        dst.rel_addend.push(src.rel_addend[k])
        k += 1
    }
}

fn x64_new_shard(windows: bool, darwin: bool, est_code: i64, est_rel: i64) -> X64Asm {
    var s = x64_new()
    s.windows = windows
    s.darwin = darwin
    if est_code > 4096 { s.code.reserve(est_code) }
    if est_rel > 64 {
        s.rel_pos.reserve(est_rel)
        s.rel_kind.reserve(est_rel)
        s.rel_sym.reserve(est_rel)
        s.rel_addend.reserve(est_rel)
    }
    s
}

/// Compiles all defined functions in `m` directly into assembler `a`.
/// Uses deterministic balanced multi-threaded sharding on large modules, producing
/// bit-for-bit identical machine code independent of CPU count or thread scheduling.
pub fn x64_codegen_module_into(m: MirMod, mut a: X64Asm) {
    let nfns = m.fn_names.len()
    let ninsts = m.in_op.len()
    if ninsts > 512 {
        a.code.reserve(ninsts * 4)
        let est_rel = ninsts / 8
        a.rel_pos.reserve(est_rel)
        a.rel_kind.reserve(est_rel)
        a.rel_sym.reserve(est_rel)
        a.rel_addend.reserve(est_rel)
    }
    if nfns > 32 { a.fn_offs.reserve(nfns) }

    var n_shards: i64 = 1
    if a.code.len() == 0 && ninsts >= 16000 && nfns >= 32 {
        let cpus = sys.cpu_count()
        if cpus >= 6 && ninsts >= 80000 { n_shards = 6 }
        else if cpus >= 4 { n_shards = 4 }
        else if cpus >= 2 { n_shards = 2 }
    }

    if n_shards == 1 {
        x64_codegen_shard(m, 0, nfns, mut a)
        return
    }

    // Partition [0..nfns) into `n_shards` contiguous ranges balanced by basic-block count.
    var total_w: i64 = 0
    var fi: i64 = 0
    while fi < nfns {
        if m.fn_entry_bb[fi] >= 0 {
            let w = m.fn_bb_count[fi]
            total_w += if w > 0 { w } else { 1 }
        }
        fi += 1
    }
    var cuts = Vec[i64].zeroed(7)
    cuts[0] = 0
    var acc: i64 = 0
    var si: i64 = 1
    fi = 0
    while fi < nfns && si < n_shards {
        if m.fn_entry_bb[fi] >= 0 {
            let w = m.fn_bb_count[fi]
            acc += if w > 0 { w } else { 1 }
            if acc * n_shards >= total_w * si {
                cuts[si] = fi + 1
                si += 1
            }
        }
        fi += 1
    }
    while si <= n_shards {
        cuts[si] = nfns
        si += 1
    }

    let est_c = (ninsts * 4) / n_shards
    let est_r = (ninsts / 8) / n_shards
    let win = a.windows
    let dar = a.darwin
    var s1 = x64_new_shard(win, dar, est_c, est_r)
    var s2 = x64_new_shard(win, dar, if n_shards > 2 { est_c } else { 0 }, if n_shards > 2 { est_r } else { 0 })
    var s3 = x64_new_shard(win, dar, if n_shards > 3 { est_c } else { 0 }, if n_shards > 3 { est_r } else { 0 })
    var s4 = x64_new_shard(win, dar, if n_shards > 4 { est_c } else { 0 }, if n_shards > 4 { est_r } else { 0 })
    var s5 = x64_new_shard(win, dar, if n_shards > 5 { est_c } else { 0 }, if n_shards > 5 { est_r } else { 0 })

    let c0 = cuts[0]; let c1 = cuts[1]; let c2 = cuts[2]
    let c3 = cuts[3]; let c4 = cuts[4]; let c5 = cuts[5]; let c6 = cuts[6]

    let pool = ThreadPool.new(n_shards - 1)
    if c1 < c2 {
        if !pool.submit(|| { x64_codegen_shard(m, c1, c2, mut s1) }) {
            x64_codegen_shard(m, c1, c2, mut s1)
        }
    }
    if n_shards > 2 && c2 < c3 {
        if !pool.submit(|| { x64_codegen_shard(m, c2, c3, mut s2) }) {
            x64_codegen_shard(m, c2, c3, mut s2)
        }
    }
    if n_shards > 3 && c3 < c4 {
        if !pool.submit(|| { x64_codegen_shard(m, c3, c4, mut s3) }) {
            x64_codegen_shard(m, c3, c4, mut s3)
        }
    }
    if n_shards > 4 && c4 < c5 {
        if !pool.submit(|| { x64_codegen_shard(m, c4, c5, mut s4) }) {
            x64_codegen_shard(m, c4, c5, mut s4)
        }
    }
    if n_shards > 5 && c5 < c6 {
        if !pool.submit(|| { x64_codegen_shard(m, c5, c6, mut s5) }) {
            x64_codegen_shard(m, c5, c6, mut s5)
        }
    }
    x64_codegen_shard(m, c0, c1, mut a)
    pool.wait()

    x64_merge_shard(mut a, s1, c1, c2)
    if n_shards > 2 { x64_merge_shard(mut a, s2, c2, c3) }
    if n_shards > 3 { x64_merge_shard(mut a, s3, c3, c4) }
    if n_shards > 4 { x64_merge_shard(mut a, s4, c4, c5) }
    if n_shards > 5 { x64_merge_shard(mut a, s5, c5, c6) }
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

    inp.rodata.reserve(m.rodata.len())
    inp.rodata.push_bytes(m.rodata)
    inp.ro_offs.reserve(m.ro_offs.len())
    var i: i64 = 0
    while i < m.ro_offs.len() {
        inp.ro_offs.push(m.ro_offs[i])
        i += 1
    }
    inp.glob_sizes.reserve(m.glob_sizes.len())
    inp.glob_init_i64.reserve(m.glob_sizes.len())
    inp.glob_ro_id.reserve(m.glob_sizes.len())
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
