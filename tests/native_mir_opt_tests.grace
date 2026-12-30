// tests/native_mir_opt_tests.grace — Exhaustive Unit & Pipeline Tests for
// Grace's SSA Optimizing Pipeline (`compiler/mir_opt.grace`).
//
// Verifies every single pass individually AND end-to-end `mir_optimize(m, 0/1/2)`:
//   - Copy propagation & trivial PHI elimination (including self-ref loop PHIs)
//   - SCCP integer/bit/float/ICMP/SELECT folding + dead-branch & dead-PHI pruning
//   - InstCombine algebraic identities, constant reassociation, strength reduction,
//     addressing-mode fusion (`LOAD_IDX`/`STORE_IDX`/`LEA`), & `BR_ICMP` fusion
//   - Dominator-scoped GVN / CSE with commutative canonicalization & sibling isolation
//   - LICM natural-loop hoisting, on-demand preheader creation, nested loops & load safety
//   - Self tail-recursion (`MOP_TAILCALL` & `MOP_CALL`+`MOP_RET`, single & multi-site) -> loop
//   - Bounded function inlining (single-ret, multi-ret PHI, noreturn, `NOINLINE`/`COLD`)
//   - Mark-and-sweep DCE (dead PHI cycles, unused allocas) & CFG simplify (merges,
//     trampolines, critical-edge PHI protection)
//   - Exact `MF_LEAF` attribute analysis & full `mir_verify(m) == ""` after EVERY pass

use std.str
use std.math
use std.bits
use compiler.mir.*
use compiler.mir_opt.*

// ===========================================================================
// Test Helpers
// ===========================================================================

fn count_op(m: MirMod, fid: i64, op: i64) -> i64 {
    var cnt: i64 = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                if m.in_op[iid] == op { cnt += 1 }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    cnt
}

fn count_live_bbs(m: MirMod, fid: i64) -> i64 {
    var cnt: i64 = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 { cnt += 1 }
        bb = m.bb_fn_next[bb]
    }
    cnt
}

fn count_live_insts(m: MirMod, fid: i64) -> i64 {
    var cnt: i64 = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                cnt += 1
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    cnt
}

// Finds the unique `MOP_RET` in `fid` and returns the constant `imm` of its returned vreg
// (asserts that the returned vreg is defined by `MOP_CONST_I64` or `MOP_CONST_F64`).
fn get_unique_ret_const(m: MirMod, fid: i64) -> i64 {
    var found_val: i64 = 0
    var found = false
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            let term = m.bb_last[bb]
            if term >= 0 && m.in_op[term] == MOP_RET {
                let rv = m.in_a[term]
                assert rv >= 0
                let def = m.vreg_def[rv]
                assert def >= 0 && m.in_dead[def] == 0
                assert m.in_op[def] == MOP_CONST_I64 || m.in_op[def] == MOP_CONST_F64
                found_val = m.in_imm[def]
                found = true
            }
        }
        bb = m.bb_fn_next[bb]
    }
    assert found
    found_val
}

fn assert_verified(m: MirMod) {
    let err = mir_verify(m)
    if !str.eq(err, "") {
        println(str.concat("MIR VERIFY FAILED: ", err))
        println(mir_dump(m))
    }
    assert str.eq(err, "")
}

// ===========================================================================
// 1. Copy Propagation & Trivial PHI Elimination
// ===========================================================================

test "opt_copy_prop eliminates copy chains and trivial self-referential loop PHIs" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "copy_test", 2, MT_I64, 0)
    let entry = mir_add_bb(mut m, fid)
    let hdr = mir_add_bb(mut m, fid)
    let body = mir_add_bb(mut m, fid)
    let exit_bb = mir_add_bb(mut m, fid)

    let a0 = mir_new_vreg(mut m, MT_I64)
    let n0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, entry, MOP_ARG, MT_I64, 0, a0, -1, -1, -1, 0)
    let _ = mir_emit(mut m, entry, MOP_ARG, MT_I64, 0, n0, -1, -1, -1, 1)
    let c1 = mir_new_vreg(mut m, MT_I64)
    let c2 = mir_new_vreg(mut m, MT_I64)
    let c3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, entry, MOP_COPY, MT_I64, 0, c1, a0, -1, -1, 0)
    let _ = mir_emit(mut m, entry, MOP_COPY, MT_I64, 0, c2, c1, -1, -1, 0)
    let _ = mir_emit(mut m, entry, MOP_COPY, MT_I64, 0, c3, c2, -1, -1, 0)
    let zero = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, entry, MOP_CONST_I64, MT_I64, 0, zero, -1, -1, -1, 0)
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr)

    // Loop header: `triv_phi` only carries `c3` and itself -> trivial!
    // `i_phi` carries `0` and `i_next` -> non-trivial!
    let triv_phi = mir_new_vreg(mut m, MT_I64)
    let i_phi = mir_new_vreg(mut m, MT_I64)
    let i_next = mir_new_vreg(mut m, MT_I64)
    let triv_copy = mir_new_vreg(mut m, MT_I64)

    var pbbs = Vec[i64].with_capacity(2)
    pbbs.push(entry); pbbs.push(body)
    var pvals1 = Vec[i64].with_capacity(2)
    pvals1.push(c3); pvals1.push(triv_copy)
    let _ = mir_emit_phi(mut m, hdr, MT_I64, triv_phi, pbbs, pvals1)

    var pvals2 = Vec[i64].with_capacity(2)
    pvals2.push(zero); pvals2.push(i_next)
    let _ = mir_emit_phi(mut m, hdr, MT_I64, i_phi, pbbs, pvals2)
    let _ = mir_emit(mut m, hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, i_phi, n0, -1, mir_pack_bb_pair(body, exit_bb))

    // Body: `triv_copy = copy triv_phi`, `i_next = i_phi + triv_phi`
    let _ = mir_emit(mut m, body, MOP_COPY, MT_I64, 0, triv_copy, triv_phi, -1, -1, 0)
    let _ = mir_emit(mut m, body, MOP_ADD, MT_I64, 0, i_next, i_phi, triv_phi, -1, 0)
    let _ = mir_emit(mut m, body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr)

    let res = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, exit_bb, MOP_ADD, MT_I64, 0, res, i_phi, triv_phi, -1, 0)
    let _ = mir_emit(mut m, exit_bb, MOP_RET, MT_VOID, 0, -1, res, -1, -1, 0)

    assert_verified(m)
    let elim = opt_copy_prop(mut m, fid)
    assert elim == 5 // 4 copies + 1 trivial PHI
    assert_verified(m)
    assert count_op(m, fid, MOP_COPY) == 0
    assert count_op(m, fid, MOP_PHI) == 1
    // `res` should now add `i_phi` and `a0` directly
    let res_def = m.vreg_def[res]
    assert m.in_b[res_def] == a0
}

// ===========================================================================
// 2. SCCP — Full Integer, Bitwise, Unsigned, Compare, Select & Float Folding
// ===========================================================================

test "opt_sccp folds full integer ALU, bit intrinsics, ICMP, SELECT, and float ops" {
    var m = mir_new()

    // Function 1: integer & bit arithmetic cascade
    let f1 = mir_add_fn(mut m, "sccp_int", 0, MT_I64, 0)
    let b0 = mir_add_bb(mut m, f1)
    let c10 = mir_new_vreg(mut m, MT_I64)
    let c3 = mir_new_vreg(mut m, MT_I64)
    let c2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c10, -1, -1, -1, 10)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c3, -1, -1, -1, 3)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c2, -1, -1, -1, 2)

    let v_add = mir_new_vreg(mut m, MT_I64)    // 10 + 3 = 13
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v_add, c10, c3, -1, 0)
    let v_mul = mir_new_vreg(mut m, MT_I64)    // 13 * 3 = 39
    let _ = mir_emit(mut m, b0, MOP_MUL, MT_I64, 0, v_mul, v_add, c3, -1, 0)
    let v_sdiv = mir_new_vreg(mut m, MT_I64)   // 39 / 2 = 19
    let _ = mir_emit(mut m, b0, MOP_SDIV, MT_I64, 0, v_sdiv, v_mul, c2, -1, 0)
    let v_srem = mir_new_vreg(mut m, MT_I64)   // 39 % 2 = 1
    let _ = mir_emit(mut m, b0, MOP_SREM, MT_I64, 0, v_srem, v_mul, c2, -1, 0)
    let v_shl = mir_new_vreg(mut m, MT_I64)    // 19 << 2 = 76
    let _ = mir_emit(mut m, b0, MOP_SHL, MT_I64, 0, v_shl, v_sdiv, c2, -1, 0)
    let v_pop = mir_new_vreg(mut m, MT_I64)    // popcnt(76 = 0b1001100) = 3
    let _ = mir_emit(mut m, b0, MOP_POPCNT, MT_I64, 0, v_pop, v_shl, -1, -1, 0)
    let v_ctz = mir_new_vreg(mut m, MT_I64)    // ctz(76) = 2
    let _ = mir_emit(mut m, b0, MOP_CTZ, MT_I64, 0, v_ctz, v_shl, -1, -1, 0)
    let v_clz = mir_new_vreg(mut m, MT_I64)    // clz(76) = 57
    let _ = mir_emit(mut m, b0, MOP_CLZ, MT_I64, 0, v_clz, v_shl, -1, -1, 0)
    let v_cmp = mir_new_vreg(mut m, MT_BOOL)   // 57 > 3 -> 1
    let _ = mir_emit(mut m, b0, MOP_ICMP, MT_BOOL, CC_SGT, v_cmp, v_clz, v_pop, -1, 0)
    let v_sel = mir_new_vreg(mut m, MT_I64)    // select(1, 76, 1) -> 76
    let _ = mir_emit(mut m, b0, MOP_SELECT, MT_I64, 0, v_sel, v_cmp, v_shl, v_srem, 0)
    let v_sum1 = mir_new_vreg(mut m, MT_I64)   // 76 + 2 = 78
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v_sum1, v_sel, v_ctz, -1, 0)
    let v_rot = mir_new_vreg(mut m, MT_I64)    // rotr(rotl(78, 5), 5) == 78
    let v_rot2 = mir_new_vreg(mut m, MT_I64)
    let c5 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c5, -1, -1, -1, 5)
    let _ = mir_emit(mut m, b0, MOP_ROTL, MT_I64, 0, v_rot, v_sum1, c5, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_ROTR, MT_I64, 0, v_rot2, v_rot, c5, -1, 0)
    let v_bs1 = mir_new_vreg(mut m, MT_I64)    // bswap(bswap(78)) == 78
    let v_bs2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_BSWAP, MT_I64, 0, v_bs1, v_rot2, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_BSWAP, MT_I64, 0, v_bs2, v_bs1, -1, -1, 0)
    let v_neg = mir_new_vreg(mut m, MT_I64)    // -78
    let v_not = mir_new_vreg(mut m, MT_I64)    // ~(-78) = 77
    let _ = mir_emit(mut m, b0, MOP_NEG, MT_I64, 0, v_neg, v_bs2, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_NOT, MT_I64, 0, v_not, v_neg, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_RET, MT_VOID, 0, -1, v_not, -1, -1, 0)

    // Function 2: float & int/bits conversion folding
    let f2 = mir_add_fn(mut m, "sccp_float", 0, MT_I64, 0)
    let fb0 = mir_add_bb(mut m, f2)
    let ci = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, fb0, MOP_CONST_I64, MT_I64, 0, ci, -1, -1, -1, 6)
    let cf = mir_new_vreg(mut m, MT_F64)       // 6.0
    let _ = mir_emit(mut m, fb0, MOP_I64_TO_F64, MT_F64, 0, cf, ci, -1, -1, 0)
    let cf2 = mir_new_vreg(mut m, MT_F64)      // 2.5
    let _ = mir_emit(mut m, fb0, MOP_CONST_F64, MT_F64, 0, cf2, -1, -1, -1, math.f64_to_bits(2.5))
    let fm = mir_new_vreg(mut m, MT_F64)       // 6.0 * 2.5 = 15.0
    let _ = mir_emit(mut m, fb0, MOP_FMUL, MT_F64, 0, fm, cf, cf2, -1, 0)
    let fa = mir_new_vreg(mut m, MT_F64)       // 15.0 + 6.0 = 21.0
    let _ = mir_emit(mut m, fb0, MOP_FADD, MT_F64, 0, fa, fm, cf, -1, 0)
    let fn1 = mir_new_vreg(mut m, MT_F64)      // -21.0
    let _ = mir_emit(mut m, fb0, MOP_FNEG, MT_F64, 0, fn1, fa, -1, -1, 0)
    let fb_bits = mir_new_vreg(mut m, MT_I64)  // f64_to_bits(-21.0)
    let _ = mir_emit(mut m, fb0, MOP_F64_TO_BITS, MT_I64, 0, fb_bits, fn1, -1, -1, 0)
    let fback = mir_new_vreg(mut m, MT_F64)    // bits_to_f64 -> -21.0
    let _ = mir_emit(mut m, fb0, MOP_BITS_TO_F64, MT_F64, 0, fback, fb_bits, -1, -1, 0)
    let fneg2 = mir_new_vreg(mut m, MT_F64)    // 21.0
    let _ = mir_emit(mut m, fb0, MOP_FNEG, MT_F64, 0, fneg2, fback, -1, -1, 0)
    let fdiv_c = mir_new_vreg(mut m, MT_F64)   // 3.0
    let _ = mir_emit(mut m, fb0, MOP_CONST_F64, MT_F64, 0, fdiv_c, -1, -1, -1, math.f64_to_bits(3.0))
    let fq = mir_new_vreg(mut m, MT_F64)       // 21.0 / 3.0 = 7.0
    let _ = mir_emit(mut m, fb0, MOP_FDIV, MT_F64, 0, fq, fneg2, fdiv_c, -1, 0)
    let out_i = mir_new_vreg(mut m, MT_I64)    // 7
    let _ = mir_emit(mut m, fb0, MOP_F64_TO_I64, MT_I64, 0, out_i, fq, -1, -1, 0)
    let _ = mir_emit(mut m, fb0, MOP_RET, MT_VOID, 0, -1, out_i, -1, -1, 0)

    // Function 3: division-by-zero must NOT crash or mis-fold in SCCP
    let f3 = mir_add_fn(mut m, "sccp_div0_safe", 0, MT_I64, 0)
    let db0 = mir_add_bb(mut m, f3)
    let d10 = mir_new_vreg(mut m, MT_I64)
    let d0 = mir_new_vreg(mut m, MT_I64)
    let dq = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, db0, MOP_CONST_I64, MT_I64, 0, d10, -1, -1, -1, 10)
    let _ = mir_emit(mut m, db0, MOP_CONST_I64, MT_I64, 0, d0, -1, -1, -1, 0)
    let _ = mir_emit(mut m, db0, MOP_SDIV, MT_I64, 0, dq, d10, d0, -1, 0)
    let _ = mir_emit(mut m, db0, MOP_RET, MT_VOID, 0, -1, dq, -1, -1, 0)

    assert_verified(m)
    let _ = opt_sccp(mut m, f1)
    let _ = opt_dce(mut m, f1)
    let _ = opt_sccp(mut m, f2)
    let _ = opt_dce(mut m, f2)
    let _ = opt_sccp(mut m, f3)
    assert_verified(m)

    assert get_unique_ret_const(m, f1) == 77
    assert count_live_insts(m, f1) == 2 // const_i64 77 + ret
    assert get_unique_ret_const(m, f2) == 7
    assert count_live_insts(m, f2) == 2 // const_i64 7 + ret
    assert count_op(m, f3, MOP_SDIV) == 1 // div-by-zero preserved safely!
}

test "opt_sccp folds constant BR/BR_ICMP, prunes dead PHI edges, and eliminates dead blocks" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "sccp_branch", 1, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let b_then = mir_add_bb(mut m, fid)
    let b_else = mir_add_bb(mut m, fid)
    let b_join = mir_add_bb(mut m, fid)

    let arg = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, arg, -1, -1, -1, 0)
    let c10 = mir_new_vreg(mut m, MT_I64)
    let c20 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c10, -1, -1, -1, 10)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c20, -1, -1, -1, 20)
    let _ = mir_emit(mut m, b0, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, c10, c20, -1, mir_pack_bb_pair(b_then, b_else))

    // Then branch returns 42 (always taken)
    let v42 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_then, MOP_CONST_I64, MT_I64, 0, v42, -1, -1, -1, 42)
    let _ = mir_emit(mut m, b_then, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_join)

    // Else branch computes non-constant `arg + 999` (dead!)
    let c999 = mir_new_vreg(mut m, MT_I64)
    let v_dead = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_else, MOP_CONST_I64, MT_I64, 0, c999, -1, -1, -1, 999)
    let _ = mir_emit(mut m, b_else, MOP_ADD, MT_I64, 0, v_dead, arg, c999, -1, 0)
    let _ = mir_emit(mut m, b_else, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_join)

    // Join PHI: `phi [b_then: 42, b_else: arg+999]` -> SCCP proves it is CONSTANT 42!
    let v_phi = mir_new_vreg(mut m, MT_I64)
    var pbbs = Vec[i64].with_capacity(2)
    pbbs.push(b_then); pbbs.push(b_else)
    var pvals = Vec[i64].with_capacity(2)
    pvals.push(v42); pvals.push(v_dead)
    let _ = mir_emit_phi(mut m, b_join, MT_I64, v_phi, pbbs, pvals)
    // Also a second PHI carrying non-constant `arg` on live edge so PHI stays after pruning dead edge!
    let v_phi2 = mir_new_vreg(mut m, MT_I64)
    var pvals2 = Vec[i64].with_capacity(2)
    pvals2.push(arg); pvals2.push(v_dead)
    let _ = mir_emit_phi(mut m, b_join, MT_I64, v_phi2, pbbs, pvals2)

    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_join, MOP_ADD, MT_I64, 0, out, v_phi, v_phi2, -1, 0)
    let _ = mir_emit(mut m, b_join, MOP_RET, MT_VOID, 0, -1, out, -1, -1, 0)

    assert_verified(m)
    let ch = opt_sccp(mut m, fid)
    assert ch > 0
    assert_verified(m)
    assert m.bb_dead[b_else] == 1
    assert count_op(m, fid, MOP_BR_ICMP) == 0
    // `v_phi` became `const_i64 42` AND was moved AFTER surviving `v_phi2`!
    assert m.in_op[m.vreg_def[v_phi]] == MOP_CONST_I64
    assert m.in_imm[m.vreg_def[v_phi]] == 42
    // After CFG simplify + DCE, entire function collapses to 1 block: `arg + 42`!
    let _ = opt_cfg_simplify(mut m, fid)
    let _ = opt_dce(mut m, fid)
    assert_verified(m)
    assert count_live_bbs(m, fid) == 1
}

// ===========================================================================
// 3. InstCombine — Algebraic Simplification, Strength Reduction, Reassociation
// ===========================================================================

test "opt_instcombine algebraic identities, constant reassociation, and strength reduction" {
    var m = mir_new()

    // Function 1: algebraic identities + reassociation `(x + 5) + 10 -> x + 15`
    let f1 = mir_add_fn(mut m, "ic_alg", 1, MT_I64, 0)
    let b0 = mir_add_bb(mut m, f1)
    let x = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, x, -1, -1, -1, 0)
    let c0 = mir_new_vreg(mut m, MT_I64)
    let c1 = mir_new_vreg(mut m, MT_I64)
    let cm1 = mir_new_vreg(mut m, MT_I64)
    let c5 = mir_new_vreg(mut m, MT_I64)
    let c10 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, cm1, -1, -1, -1, -1)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c5, -1, -1, -1, 5)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c10, -1, -1, -1, 10)

    let v1 = mir_new_vreg(mut m, MT_I64) // x + 0 -> x
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v1, x, c0, -1, 0)
    let v2 = mir_new_vreg(mut m, MT_I64) // v1 * 1 -> x
    let _ = mir_emit(mut m, b0, MOP_MUL, MT_I64, 0, v2, v1, c1, -1, 0)
    let v3 = mir_new_vreg(mut m, MT_I64) // v2 & -1 -> x
    let _ = mir_emit(mut m, b0, MOP_AND, MT_I64, 0, v3, v2, cm1, -1, 0)
    let v4 = mir_new_vreg(mut m, MT_I64) // v3 | 0 -> x
    let _ = mir_emit(mut m, b0, MOP_OR, MT_I64, 0, v4, v3, c0, -1, 0)
    let v5 = mir_new_vreg(mut m, MT_I64) // v4 ^ 0 -> x
    let _ = mir_emit(mut m, b0, MOP_XOR, MT_I64, 0, v5, v4, c0, -1, 0)
    let v6 = mir_new_vreg(mut m, MT_I64) // v5 << 0 -> x
    let _ = mir_emit(mut m, b0, MOP_SHL, MT_I64, 0, v6, v5, c0, -1, 0)
    let v7 = mir_new_vreg(mut m, MT_I64) // not(not(v6)) -> x
    let v8 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_NOT, MT_I64, 0, v7, v6, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_NOT, MT_I64, 0, v8, v7, -1, -1, 0)
    let v9 = mir_new_vreg(mut m, MT_I64) // neg(neg(v8)) -> x
    let v10 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_NEG, MT_I64, 0, v9, v8, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_NEG, MT_I64, 0, v10, v9, -1, -1, 0)
    let v_sub = mir_new_vreg(mut m, MT_I64) // x - x -> 0
    let _ = mir_emit(mut m, b0, MOP_SUB, MT_I64, 0, v_sub, v10, x, -1, 0)
    let v_re1 = mir_new_vreg(mut m, MT_I64) // (x + 5) + 10 -> x + 15
    let v_re2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v_re1, v10, c5, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v_re2, v_re1, c10, -1, 0)
    let v_out = mir_new_vreg(mut m, MT_I64) // (x + 15) + 0 -> x + 15
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, v_out, v_re2, v_sub, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_RET, MT_VOID, 0, -1, v_out, -1, -1, 0)

    // Function 2: strength reduction (`*8 -> shl 3`, `*3/*5/*9 -> lea`, `udiv 16 -> lshr 4`, `urem 32 -> and 31`)
    let f2 = mir_add_fn(mut m, "ic_strength", 1, MT_I64, 0)
    let sb0 = mir_add_bb(mut m, f2)
    let sx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb0, MOP_ARG, MT_I64, 0, sx, -1, -1, -1, 0)
    let k8 = mir_new_vreg(mut m, MT_I64)
    let k3 = mir_new_vreg(mut m, MT_I64)
    let k5 = mir_new_vreg(mut m, MT_I64)
    let k9 = mir_new_vreg(mut m, MT_I64)
    let k16 = mir_new_vreg(mut m, MT_I64)
    let k32 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k8, -1, -1, -1, 8)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k3, -1, -1, -1, 3)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k5, -1, -1, -1, 5)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k9, -1, -1, -1, 9)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k16, -1, -1, -1, 16)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, k32, -1, -1, -1, 32)

    let m8 = mir_new_vreg(mut m, MT_I64)
    let m3 = mir_new_vreg(mut m, MT_I64)
    let m5 = mir_new_vreg(mut m, MT_I64)
    let m9 = mir_new_vreg(mut m, MT_I64)
    let d16 = mir_new_vreg(mut m, MT_I64)
    let r32 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb0, MOP_MUL, MT_I64, 0, m8, sx, k8, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_MUL, MT_I64, 0, m3, sx, k3, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_MUL, MT_I64, 0, m5, sx, k5, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_MUL, MT_I64, 0, m9, sx, k9, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_UDIV, MT_I64, 0, d16, sx, k16, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_UREM, MT_I64, 0, r32, sx, k32, -1, 0)

    let t1 = mir_new_vreg(mut m, MT_I64)
    let t2 = mir_new_vreg(mut m, MT_I64)
    let t3 = mir_new_vreg(mut m, MT_I64)
    let t4 = mir_new_vreg(mut m, MT_I64)
    let t5 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb0, MOP_ADD, MT_I64, 0, t1, m8, m3, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_ADD, MT_I64, 0, t2, t1, m5, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_ADD, MT_I64, 0, t3, t2, m9, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_ADD, MT_I64, 0, t4, t3, d16, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_ADD, MT_I64, 0, t5, t4, r32, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_RET, MT_VOID, 0, -1, t5, -1, -1, 0)

    assert_verified(m)
    let _ = opt_instcombine(mut m, f1)
    let _ = opt_dce(mut m, f1)
    let _ = opt_instcombine(mut m, f2)
    let _ = opt_dce(mut m, f2)
    assert_verified(m)

    // f1 reduced to: `arg`, `const 15`, `add arg, 15`, `ret`
    assert count_op(m, f1, MOP_ADD) == 1
    assert count_op(m, f1, MOP_MUL) == 0
    assert count_op(m, f1, MOP_SUB) == 0
    assert count_op(m, f1, MOP_NOT) == 0
    assert count_op(m, f1, MOP_NEG) == 0
    let ret1 = m.in_a[m.bb_last[b0]]
    let add_def = m.vreg_def[ret1]
    assert m.in_op[add_def] == MOP_ADD
    assert m.in_a[add_def] == x
    assert m.in_imm[m.vreg_def[m.in_b[add_def]]] == 15

    // f2 strength reduced all multiplies, udiv, urem!
    assert count_op(m, f2, MOP_MUL) == 0
    assert count_op(m, f2, MOP_UDIV) == 0
    assert count_op(m, f2, MOP_UREM) == 0
    assert count_op(m, f2, MOP_LEA) >= 3
    assert count_op(m, f2, MOP_LSHR) == 1
    assert count_op(m, f2, MOP_AND) == 1
    assert m.in_op[m.vreg_def[m3]] == MOP_LEA && m.in_c[m.vreg_def[m3]] == 2
    assert m.in_op[m.vreg_def[m5]] == MOP_LEA && m.in_c[m.vreg_def[m5]] == 4
    assert m.in_op[m.vreg_def[m9]] == MOP_LEA && m.in_c[m.vreg_def[m9]] == 8
    assert m.in_op[m.vreg_def[d16]] == MOP_LSHR && m.in_imm[m.vreg_def[m.in_b[m.vreg_def[d16]]]] == 4
    assert m.in_op[m.vreg_def[r32]] == MOP_AND && m.in_imm[m.vreg_def[m.in_b[m.vreg_def[r32]]]] == 31
}

test "opt_instcombine addressing-mode fusion (LOAD/STORE/LOAD_IDX/STORE_IDX/LEA) and BR_ICMP fusion" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "ic_fuse", 3, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let b_true = mir_add_bb(mut m, fid)
    let b_false = mir_add_bb(mut m, fid)

    let base = mir_new_vreg(mut m, MT_PTR)
    let idx = mir_new_vreg(mut m, MT_I64)
    let lim = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_PTR, 0, base, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, idx, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, lim, -1, -1, -1, 2)

    // 1. LOAD(ADD(base, 16), 8) -> LOAD(base, 24)
    let c16 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c16, -1, -1, -1, 16)
    let p_off = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_PTR, 0, p_off, base, c16, -1, 0)
    let v_ld1 = mir_new_vreg(mut m, MT_I64)
    let ld1_iid = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, v_ld1, p_off, -1, -1, 8)

    // 2. LOAD(ADD(base, SHL(idx, 3)), 16) -> LOAD_IDX(base, idx, 8, 16)
    let c3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c3, -1, -1, -1, 3)
    let sh3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_SHL, MT_I64, 0, sh3, idx, c3, -1, 0)
    let p_idx = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_PTR, 0, p_idx, base, sh3, -1, 0)
    let v_ld2 = mir_new_vreg(mut m, MT_I64)
    let ld2_iid = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, v_ld2, p_idx, -1, -1, 16)

    // 3. STORE(ADD(base, SHL(idx, 2)), val, 4) -> STORE_IDX(base, idx, val, pack(MW_I32, 4), 4)
    let c2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c2, -1, -1, -1, 2)
    let sh2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_SHL, MT_I64, 0, sh2, idx, c2, -1, 0)
    let p_st = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_PTR, 0, p_st, base, sh2, -1, 0)
    let st_iid = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I32, -1, p_st, v_ld1, -1, 4)

    // 4. Pure address ADD(base, SHL(idx, 1)) -> LEA(base, idx, 2, 0)
    let c1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
    let sh1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_SHL, MT_I64, 0, sh1, idx, c1, -1, 0)
    let p_lea = mir_new_vreg(mut m, MT_PTR)
    let lea_iid = mir_emit(mut m, b0, MOP_ADD, MT_PTR, 0, p_lea, base, sh1, -1, 0)

    // 5. Negated compare + branch fusion: `c = (idx < lim); nc = (c == 0); br nc, T, F`
    //    -> `br_icmp sge idx, lim, T, F`!
    let cmp1 = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, b0, MOP_ICMP, MT_BOOL, CC_SLT, cmp1, idx, lim, -1, 0)
    let c0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
    let ncmp = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, b0, MOP_ICMP, MT_BOOL, CC_EQ, ncmp, cmp1, c0, -1, 0)
    let br_iid = mir_emit(mut m, b0, MOP_BR, MT_VOID, 0, -1, ncmp, b_true, b_false, 0)

    let _ = mir_emit(mut m, b_true, MOP_RET, MT_VOID, 0, -1, v_ld2, -1, -1, 0)
    let _ = mir_emit(mut m, b_false, MOP_RET, MT_VOID, 0, -1, p_lea, -1, -1, 0)

    assert_verified(m)
    let _ = opt_instcombine(mut m, fid)
    let _ = opt_dce(mut m, fid)
    assert_verified(m)

    assert m.in_op[ld1_iid] == MOP_LOAD && m.in_a[ld1_iid] == base && m.in_imm[ld1_iid] == 24
    assert m.in_op[ld2_iid] == MOP_LOAD_IDX && m.in_a[ld2_iid] == base && m.in_b[ld2_iid] == idx &&
           m.in_c[ld2_iid] == 8 && m.in_imm[ld2_iid] == 16
    assert m.in_op[st_iid] == MOP_STORE_IDX && m.in_a[st_iid] == base && m.in_b[st_iid] == idx &&
           m.in_c[st_iid] == v_ld1 && mir_unpack_store_idx_mw(m.in_sub[st_iid]) == MW_I32 &&
           mir_unpack_store_idx_scale(m.in_sub[st_iid]) == 4 && m.in_imm[st_iid] == 4
    assert m.in_op[lea_iid] == MOP_LEA && m.in_a[lea_iid] == base && m.in_b[lea_iid] == idx &&
           m.in_c[lea_iid] == 2 && m.in_imm[lea_iid] == 0
    assert m.in_op[br_iid] == MOP_BR_ICMP && m.in_sub[br_iid] == CC_SGE &&
           m.in_a[br_iid] == idx && m.in_b[br_iid] == lim
    assert count_op(m, fid, MOP_ICMP) == 0
    assert count_op(m, fid, MOP_SHL) == 0
}

// ===========================================================================
// 4. Dominator-Scoped GVN / CSE
// ===========================================================================

test "opt_gvn deduplicates across dominator tree, commutes ops, and isolates sibling branches" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "gvn_dom", 3, MT_I64, 0)
    let b_ent = mir_add_bb(mut m, fid)
    let b_then = mir_add_bb(mut m, fid)
    let b_then2 = mir_add_bb(mut m, fid)
    let b_else = mir_add_bb(mut m, fid)
    let b_join = mir_add_bb(mut m, fid)

    let a = mir_new_vreg(mut m, MT_I64)
    let b = mir_new_vreg(mut m, MT_I64)
    let cond = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, a, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, b, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, cond, -1, -1, -1, 2)

    // Dominating entry expressions: `s1 = a + b`, `k1 = 42`, `l1 = [a + b*8 + 16]`
    let s1 = mir_new_vreg(mut m, MT_I64)
    let k1 = mir_new_vreg(mut m, MT_I64)
    let l1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_ent, MOP_ADD, MT_I64, 0, s1, a, b, -1, 0)
    let _ = mir_emit(mut m, b_ent, MOP_CONST_I64, MT_I64, 0, k1, -1, -1, -1, 42)
    let _ = mir_emit(mut m, b_ent, MOP_LEA, MT_I64, 0, l1, a, b, 8, 16)
    let _ = mir_emit(mut m, b_ent, MOP_BR, MT_VOID, 0, -1, cond, b_then, b_else, 0)

    // `b_then` (dominated by `b_ent`): duplicate commuted `b + a`, duplicate `42`, unique `p1 = s2 * k2`
    let s2 = mir_new_vreg(mut m, MT_I64)
    let k2 = mir_new_vreg(mut m, MT_I64)
    let p1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_then, MOP_ADD, MT_I64, 0, s2, b, a, -1, 0)
    let _ = mir_emit(mut m, b_then, MOP_CONST_I64, MT_I64, 0, k2, -1, -1, -1, 42)
    let _ = mir_emit(mut m, b_then, MOP_MUL, MT_I64, 0, p1, s2, k2, -1, 0)
    let _ = mir_emit(mut m, b_then, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_then2)

    // `b_then2` (dominated by `b_then`): duplicate commuted `k1 * s1` AND duplicate `lea [a + b*8 + 16]`
    let p2 = mir_new_vreg(mut m, MT_I64)
    let l2 = mir_new_vreg(mut m, MT_I64)
    let res_t = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_then2, MOP_MUL, MT_I64, 0, p2, k1, s1, -1, 0)
    let _ = mir_emit(mut m, b_then2, MOP_LEA, MT_I64, 0, l2, a, b, 8, 16)
    let _ = mir_emit(mut m, b_then2, MOP_ADD, MT_I64, 0, res_t, p2, l2, -1, 0)
    let _ = mir_emit(mut m, b_then2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_join)

    // `b_else` (NOT dominated by `b_then`!): computes `p_else = s1 * k1` — MUST NOT reuse `p1`!
    let p_else = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_else, MOP_MUL, MT_I64, 0, p_else, s1, k1, -1, 0)
    let _ = mir_emit(mut m, b_else, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_join)

    let phi_r = mir_new_vreg(mut m, MT_I64)
    var pbbs = Vec[i64].with_capacity(2)
    pbbs.push(b_then2); pbbs.push(b_else)
    var pvals = Vec[i64].with_capacity(2)
    pvals.push(res_t); pvals.push(p_else)
    let _ = mir_emit_phi(mut m, b_join, MT_I64, phi_r, pbbs, pvals)
    let _ = mir_emit(mut m, b_join, MOP_RET, MT_VOID, 0, -1, phi_r, -1, -1, 0)

    assert_verified(m)
    let elim = opt_gvn(mut m, fid)
    assert elim == 4 // s2, k2, p2, l2 eliminated; p_else MUST survive!
    assert_verified(m)
    assert count_op(m, fid, MOP_CONST_I64) == 1
    assert count_op(m, fid, MOP_LEA) == 1
    assert count_op(m, fid, MOP_MUL) == 2 // p1 in b_then + p_else in b_else!
    assert m.in_a[m.vreg_def[res_t]] == p1
    assert m.in_b[m.vreg_def[res_t]] == l1
}

// ===========================================================================
// 5. LICM — Loop-Invariant Code Motion, Preheader Creation & Load Safety
// ===========================================================================

test "opt_licm hoists pure invariant chain and creates preheader from conditional entry" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "licm_hoist", 3, MT_I64, 0)
    let b_ent = mir_add_bb(mut m, fid)
    let b_hdr = mir_add_bb(mut m, fid)
    let b_body = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    let a = mir_new_vreg(mut m, MT_I64)
    let b = mir_new_vreg(mut m, MT_I64)
    let n = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, a, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, b, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b_ent, MOP_ARG, MT_I64, 0, n, -1, -1, -1, 2)
    let z = mir_new_vreg(mut m, MT_I64)
    let one = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_ent, MOP_CONST_I64, MT_I64, 0, z, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_ent, MOP_CONST_I64, MT_I64, 0, one, -1, -1, -1, 1)
    // Entry branches conditionally directly to `b_hdr` or `b_exit` -> NO preheader yet!
    let _ = mir_emit(mut m, b_ent, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, n, z, -1, mir_pack_bb_pair(b_hdr, b_exit))

    // Header PHIs
    let i_phi = mir_new_vreg(mut m, MT_I64)
    let s_phi = mir_new_vreg(mut m, MT_I64)
    let i_next = mir_new_vreg(mut m, MT_I64)
    let s_next = mir_new_vreg(mut m, MT_I64)
    var hbbs = Vec[i64].with_capacity(2)
    hbbs.push(b_ent); hbbs.push(b_body)
    var hvals_i = Vec[i64].with_capacity(2)
    hvals_i.push(z); hvals_i.push(i_next)
    var hvals_s = Vec[i64].with_capacity(2)
    hvals_s.push(z); hvals_s.push(s_next)
    let _ = mir_emit_phi(mut m, b_hdr, MT_I64, i_phi, hbbs, hvals_i)
    let _ = mir_emit_phi(mut m, b_hdr, MT_I64, s_phi, hbbs, hvals_s)
    let _ = mir_emit(mut m, b_hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, i_phi, n, -1, mir_pack_bb_pair(b_body, b_exit))

    // Body: chain of 3 loop-invariant instructions + 2 loop-variant instructions
    let c7 = mir_new_vreg(mut m, MT_I64)
    let inv1 = mir_new_vreg(mut m, MT_I64)
    let inv2 = mir_new_vreg(mut m, MT_I64)
    let inv3 = mir_new_vreg(mut m, MT_I64)
    let inv1_iid = mir_emit(mut m, b_body, MOP_CONST_I64, MT_I64, 0, c7, -1, -1, -1, 7)
    let inv2_iid = mir_emit(mut m, b_body, MOP_MUL, MT_I64, 0, inv1, a, b, -1, 0)
    let inv3_iid = mir_emit(mut m, b_body, MOP_ADD, MT_I64, 0, inv2, inv1, c7, -1, 0)
    let inv4_iid = mir_emit(mut m, b_body, MOP_LEA, MT_I64, 0, inv3, a, inv2, 4, 16)
    let _ = mir_emit(mut m, b_body, MOP_ADD, MT_I64, 0, s_next, s_phi, inv3, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_ADD, MT_I64, 0, i_next, i_phi, one, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_hdr)

    // Exit
    let ret_phi = mir_new_vreg(mut m, MT_I64)
    var ebbs = Vec[i64].with_capacity(2)
    ebbs.push(b_ent); ebbs.push(b_hdr)
    var evals = Vec[i64].with_capacity(2)
    evals.push(z); evals.push(s_phi)
    let _ = mir_emit_phi(mut m, b_exit, MT_I64, ret_phi, ebbs, evals)
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, ret_phi, -1, -1, 0)

    assert_verified(m)
    let hoisted = opt_licm(mut m, fid)
    assert hoisted == 4
    assert_verified(m)

    // All 4 invariant instructions were hoisted out of `b_body` into the newly created preheader!
    let pre_bb = m.in_bb[inv2_iid]
    assert pre_bb != b_body && pre_bb != b_hdr && pre_bb != b_ent
    assert m.in_bb[inv1_iid] == pre_bb
    assert m.in_bb[inv3_iid] == pre_bb
    assert m.in_bb[inv4_iid] == pre_bb
    assert count_live_bbs(m, fid) == 5
}

test "opt_licm hoists safe header load when store-free and refuses when loop writes memory" {
    var m = mir_new()

    // Function 1: store-free loop with invariant load in header -> MUST hoist load!
    let f_clean = mir_add_fn(mut m, "licm_ld_clean", 2, MT_I64, 0)
    let c_ent = mir_add_bb(mut m, f_clean)
    let c_hdr = mir_add_bb(mut m, f_clean)
    let c_exit = mir_add_bb(mut m, f_clean)

    let p1 = mir_new_vreg(mut m, MT_PTR)
    let n1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, c_ent, MOP_ARG, MT_PTR, 0, p1, -1, -1, -1, 0)
    let _ = mir_emit(mut m, c_ent, MOP_ARG, MT_I64, 0, n1, -1, -1, -1, 1)
    let z1 = mir_new_vreg(mut m, MT_I64)
    let o1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, c_ent, MOP_CONST_I64, MT_I64, 0, z1, -1, -1, -1, 0)
    let _ = mir_emit(mut m, c_ent, MOP_CONST_I64, MT_I64, 0, o1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, c_ent, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, c_hdr)

    let ci = mir_new_vreg(mut m, MT_I64)
    let cs = mir_new_vreg(mut m, MT_I64)
    let ci_nxt = mir_new_vreg(mut m, MT_I64)
    let cs_nxt = mir_new_vreg(mut m, MT_I64)
    var cbbs = Vec[i64].with_capacity(2)
    cbbs.push(c_ent); cbbs.push(c_hdr)
    var cvi = Vec[i64].with_capacity(2)
    cvi.push(z1); cvi.push(ci_nxt)
    var cvs = Vec[i64].with_capacity(2)
    cvs.push(z1); cvs.push(cs_nxt)
    let _ = mir_emit_phi(mut m, c_hdr, MT_I64, ci, cbbs, cvi)
    let _ = mir_emit_phi(mut m, c_hdr, MT_I64, cs, cbbs, cvs)
    let ld_v = mir_new_vreg(mut m, MT_I64)
    let ld_iid = mir_emit(mut m, c_hdr, MOP_LOAD, MT_I64, MW_I64, ld_v, p1, -1, -1, 0)
    let _ = mir_emit(mut m, c_hdr, MOP_ADD, MT_I64, 0, cs_nxt, cs, ld_v, -1, 0)
    let _ = mir_emit(mut m, c_hdr, MOP_ADD, MT_I64, 0, ci_nxt, ci, o1, -1, 0)
    let _ = mir_emit(mut m, c_hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, ci_nxt, n1, -1, mir_pack_bb_pair(c_hdr, c_exit))
    let _ = mir_emit(mut m, c_exit, MOP_RET, MT_VOID, 0, -1, cs_nxt, -1, -1, 0)

    // Function 2: loop with a store -> MUST NOT hoist load!
    let f_dirty = mir_add_fn(mut m, "licm_ld_dirty", 3, MT_I64, 0)
    let d_ent = mir_add_bb(mut m, f_dirty)
    let d_hdr = mir_add_bb(mut m, f_dirty)
    let d_exit = mir_add_bb(mut m, f_dirty)

    let dp1 = mir_new_vreg(mut m, MT_PTR)
    let dp2 = mir_new_vreg(mut m, MT_PTR)
    let dn = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, d_ent, MOP_ARG, MT_PTR, 0, dp1, -1, -1, -1, 0)
    let _ = mir_emit(mut m, d_ent, MOP_ARG, MT_PTR, 0, dp2, -1, -1, -1, 1)
    let _ = mir_emit(mut m, d_ent, MOP_ARG, MT_I64, 0, dn, -1, -1, -1, 2)
    let dz = mir_new_vreg(mut m, MT_I64)
    let do1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, d_ent, MOP_CONST_I64, MT_I64, 0, dz, -1, -1, -1, 0)
    let _ = mir_emit(mut m, d_ent, MOP_CONST_I64, MT_I64, 0, do1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, d_ent, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, d_hdr)

    let di = mir_new_vreg(mut m, MT_I64)
    let di_nxt = mir_new_vreg(mut m, MT_I64)
    var dbbs = Vec[i64].with_capacity(2)
    dbbs.push(d_ent); dbbs.push(d_hdr)
    var dvi = Vec[i64].with_capacity(2)
    dvi.push(dz); dvi.push(di_nxt)
    let _ = mir_emit_phi(mut m, d_hdr, MT_I64, di, dbbs, dvi)
    let dld_v = mir_new_vreg(mut m, MT_I64)
    let dld_iid = mir_emit(mut m, d_hdr, MOP_LOAD, MT_I64, MW_I64, dld_v, dp1, -1, -1, 0)
    let _ = mir_emit(mut m, d_hdr, MOP_STORE, MT_VOID, MW_I64, -1, dp2, di, -1, 0)
    let _ = mir_emit(mut m, d_hdr, MOP_ADD, MT_I64, 0, di_nxt, di, do1, -1, 0)
    let _ = mir_emit(mut m, d_hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, di_nxt, dn, -1, mir_pack_bb_pair(d_hdr, d_exit))
    let _ = mir_emit(mut m, d_exit, MOP_RET, MT_VOID, 0, -1, dld_v, -1, -1, 0)

    assert_verified(m)
    let h1 = opt_licm(mut m, f_clean)
    let h2 = opt_licm(mut m, f_dirty)
    assert_verified(m)

    assert h1 == 1 && m.in_bb[ld_iid] == c_ent
    assert h2 == 0 && m.in_bb[dld_iid] == d_hdr
}

// ===========================================================================
// 6. Self Tail-Recursion to Loop Transformation (`opt_tco_to_loop`)
// ===========================================================================

test "opt_tco_to_loop transforms MOP_TAILCALL and MOP_CALL+MOP_RET self-recursion into loops" {
    var m = mir_new()

    // Function 1: `fact(n, acc)` using explicit `MOP_TAILCALL`
    let f_fact = mir_add_fn(mut m, "fact_tail", 2, MT_I64, 0)
    let fb0 = mir_add_bb(mut m, f_fact)
    let fb_base = mir_add_bb(mut m, f_fact)
    let fb_rec = mir_add_bb(mut m, f_fact)

    let fn0 = mir_new_vreg(mut m, MT_I64)
    let facc0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, fb0, MOP_ARG, MT_I64, 0, fn0, -1, -1, -1, 0)
    let _ = mir_emit(mut m, fb0, MOP_ARG, MT_I64, 0, facc0, -1, -1, -1, 1)
    let f1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, fb0, MOP_CONST_I64, MT_I64, 0, f1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, fb0, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, fn0, f1, -1, mir_pack_bb_pair(fb_base, fb_rec))

    let _ = mir_emit(mut m, fb_base, MOP_RET, MT_VOID, 0, -1, facc0, -1, -1, 0)

    let fn1 = mir_new_vreg(mut m, MT_I64)
    let facc1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, fb_rec, MOP_SUB, MT_I64, 0, fn1, fn0, f1, -1, 0)
    let _ = mir_emit(mut m, fb_rec, MOP_MUL, MT_I64, 0, facc1, facc0, fn0, -1, 0)
    var fargs = Vec[i64].with_capacity(2)
    fargs.push(fn1); fargs.push(facc1)
    let _ = mir_emit_call(mut m, fb_rec, MOP_TAILCALL, MT_VOID, -1, -1, f_fact, fargs)

    // Function 2: `gcd(a, b)` using `MOP_CALL` + `MOP_RET` with parameter swap `(b, a % b)`
    let f_gcd = mir_add_fn(mut m, "gcd_rec", 2, MT_I64, 0)
    let gb0 = mir_add_bb(mut m, f_gcd)
    let gb_base = mir_add_bb(mut m, f_gcd)
    let gb_rec = mir_add_bb(mut m, f_gcd)

    let ga = mir_new_vreg(mut m, MT_I64)
    let gb = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, gb0, MOP_ARG, MT_I64, 0, ga, -1, -1, -1, 0)
    let _ = mir_emit(mut m, gb0, MOP_ARG, MT_I64, 0, gb, -1, -1, -1, 1)
    let gz = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, gb0, MOP_CONST_I64, MT_I64, 0, gz, -1, -1, -1, 0)
    let _ = mir_emit(mut m, gb0, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, gb, gz, -1, mir_pack_bb_pair(gb_base, gb_rec))

    let _ = mir_emit(mut m, gb_base, MOP_RET, MT_VOID, 0, -1, ga, -1, -1, 0)

    let grem = mir_new_vreg(mut m, MT_I64)
    let gres = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, gb_rec, MOP_SREM, MT_I64, 0, grem, ga, gb, -1, 0)
    var gargs = Vec[i64].with_capacity(2)
    gargs.push(gb); gargs.push(grem)
    let _ = mir_emit_call(mut m, gb_rec, MOP_CALL, MT_I64, gres, -1, f_gcd, gargs)
    let _ = mir_emit(mut m, gb_rec, MOP_RET, MT_VOID, 0, -1, gres, -1, -1, 0)

    assert_verified(m)
    let t1 = opt_tco_to_loop(mut m, f_fact)
    let t2 = opt_tco_to_loop(mut m, f_gcd)
    opt_analyze_leaf(mut m)
    assert_verified(m)

    assert t1 == 1
    assert t2 == 1
    assert count_op(m, f_fact, MOP_TAILCALL) == 0
    assert count_op(m, f_fact, MOP_PHI) == 2
    assert count_op(m, f_gcd, MOP_CALL) == 0
    assert count_op(m, f_gcd, MOP_PHI) == 2
    // Both recursive functions are now true natural loops AND leaf functions!
    let cfg_f = mir_build_cfg(m, f_fact)
    let cfg_g = mir_build_cfg(m, f_gcd)
    var f_has_loop = false
    var r: i64 = 0
    while r < cfg_f.n_rpo {
        if cfg_f.is_loop_hdr[r] != 0 { f_has_loop = true }
        r += 1
    }
    var g_has_loop = false
    r = 0
    while r < cfg_g.n_rpo {
        if cfg_g.is_loop_hdr[r] != 0 { g_has_loop = true }
        r += 1
    }
    assert f_has_loop && g_has_loop
    assert((m.fn_flags[f_fact] & MF_LEAF) != 0)
    assert((m.fn_flags[f_gcd] & MF_LEAF) != 0)
}

// ===========================================================================
// 7. Function Inlining (Multi-Return PHI, Single-Return, NOINLINE/COLD, Noreturn)
// ===========================================================================

test "opt_inline handles multi-return PHIs, single-return, NOINLINE/COLD, and noreturn callees" {
    var m = mir_new()

    // Callee 1: multi-return `abs_i64(x)` marked `MF_INLINE`
    let f_abs = mir_add_fn(mut m, "abs_i64", 1, MT_I64, MF_INLINE)
    let a_b0 = mir_add_bb(mut m, f_abs)
    let a_neg = mir_add_bb(mut m, f_abs)
    let a_pos = mir_add_bb(mut m, f_abs)
    let ax = mir_new_vreg(mut m, MT_I64)
    let az = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, a_b0, MOP_ARG, MT_I64, 0, ax, -1, -1, -1, 0)
    let _ = mir_emit(mut m, a_b0, MOP_CONST_I64, MT_I64, 0, az, -1, -1, -1, 0)
    let _ = mir_emit(mut m, a_b0, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, ax, az, -1, mir_pack_bb_pair(a_neg, a_pos))
    let anx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, a_neg, MOP_NEG, MT_I64, 0, anx, ax, -1, -1, 0)
    let _ = mir_emit(mut m, a_neg, MOP_RET, MT_VOID, 0, -1, anx, -1, -1, 0)
    let _ = mir_emit(mut m, a_pos, MOP_RET, MT_VOID, 0, -1, ax, -1, -1, 0)

    // Callee 2: tiny `inc(x)` (no flags, <= 35 insts -> auto-inlined!)
    let f_inc = mir_add_fn(mut m, "inc", 1, MT_I64, 0)
    let i_b0 = mir_add_bb(mut m, f_inc)
    let ix = mir_new_vreg(mut m, MT_I64)
    let i1 = mir_new_vreg(mut m, MT_I64)
    let ir = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, i_b0, MOP_ARG, MT_I64, 0, ix, -1, -1, -1, 0)
    let _ = mir_emit(mut m, i_b0, MOP_CONST_I64, MT_I64, 0, i1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, i_b0, MOP_ADD, MT_I64, 0, ir, ix, i1, -1, 0)
    let _ = mir_emit(mut m, i_b0, MOP_RET, MT_VOID, 0, -1, ir, -1, -1, 0)

    // Callee 3: `noin(x)` marked `MF_NOINLINE` -> MUST NOT inline!
    let f_noin = mir_add_fn(mut m, "noin", 1, MT_I64, MF_NOINLINE)
    let n_b0 = mir_add_bb(mut m, f_noin)
    let nx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, n_b0, MOP_ARG, MT_I64, 0, nx, -1, -1, -1, 0)
    let _ = mir_emit(mut m, n_b0, MOP_RET, MT_VOID, 0, -1, nx, -1, -1, 0)

    // Callee 4: `cold_fn(x)` marked `MF_COLD` -> MUST NOT inline!
    let f_cold = mir_add_fn(mut m, "cold_fn", 1, MT_I64, MF_COLD)
    let c_b0 = mir_add_bb(mut m, f_cold)
    let cx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, c_b0, MOP_ARG, MT_I64, 0, cx, -1, -1, -1, 0)
    let _ = mir_emit(mut m, c_b0, MOP_RET, MT_VOID, 0, -1, cx, -1, -1, 0)

    // Callee 5: noreturn `trap_now()` marked `MF_INLINE`
    let f_trap = mir_add_fn(mut m, "trap_now", 0, MT_VOID, MF_INLINE)
    let t_b0 = mir_add_bb(mut m, f_trap)
    let _ = mir_emit(mut m, t_b0, MOP_TRAP, MT_VOID, 0, -1, -1, -1, -1, -1)

    // Caller 1: calls `abs_i64`, `inc`, `noin`, `cold_fn`
    let f_caller = mir_add_fn(mut m, "caller", 1, MT_I64, 0)
    let cb0 = mir_add_bb(mut m, f_caller)
    let px = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, cb0, MOP_ARG, MT_I64, 0, px, -1, -1, -1, 0)

    var args1 = Vec[i64].with_capacity(1); args1.push(px)
    let r1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, cb0, MOP_CALL, MT_I64, r1, -1, f_abs, args1)

    var args2 = Vec[i64].with_capacity(1); args2.push(r1)
    let r2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, cb0, MOP_CALL, MT_I64, r2, -1, f_inc, args2)

    var args3 = Vec[i64].with_capacity(1); args3.push(r2)
    let r3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, cb0, MOP_CALL, MT_I64, r3, -1, f_noin, args3)

    var args4 = Vec[i64].with_capacity(1); args4.push(r3)
    let r4 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, cb0, MOP_CALL, MT_I64, r4, -1, f_cold, args4)
    let _ = mir_emit(mut m, cb0, MOP_RET, MT_VOID, 0, -1, r4, -1, -1, 0)

    // Caller 2: `abs_i64(-42)` -> full O2 should collapse completely to constant `42`!
    let f_const_call = mir_add_fn(mut m, "const_abs", 0, MT_I64, 0)
    let kb0 = mir_add_bb(mut m, f_const_call)
    let km42 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kb0, MOP_CONST_I64, MT_I64, 0, km42, -1, -1, -1, -42)
    var kargs = Vec[i64].with_capacity(1); kargs.push(km42)
    let kres = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, kb0, MOP_CALL, MT_I64, kres, -1, f_abs, kargs)
    let _ = mir_emit(mut m, kb0, MOP_RET, MT_VOID, 0, -1, kres, -1, -1, 0)

    // Caller 3: calls noreturn `trap_now()` followed by unreachable code
    let f_noret = mir_add_fn(mut m, "call_trap", 0, MT_I64, 0)
    let nb0 = mir_add_bb(mut m, f_noret)
    var empty_args = Vec[i64].new()
    let _ = mir_emit_call(mut m, nb0, MOP_CALL, MT_VOID, -1, -1, f_trap, empty_args)
    let dead_c = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, nb0, MOP_CONST_I64, MT_I64, 0, dead_c, -1, -1, -1, 7)
    let _ = mir_emit(mut m, nb0, MOP_RET, MT_VOID, 0, -1, dead_c, -1, -1, 0)

    assert_verified(m)
    let inl = opt_inline(mut m)
    assert inl == 4 // abs_i64 (x2), inc, trap_now
    assert_verified(m)

    // In `f_caller`: `abs_i64` & `inc` inlined (`r1` defined by multi-return PHI!), `noin` & `cold_fn` kept!
    assert count_op(m, f_caller, MOP_CALL) == 2
    assert count_op(m, f_caller, MOP_PHI) == 1
    assert count_op(m, f_noret, MOP_CALL) == 0
    assert count_op(m, f_noret, MOP_TRAP) == 1

    // Now run full `mir_optimize(m, 2)`: `f_const_call` collapses to `const_i64 42` in 1 block!
    mir_optimize(mut m, 2)
    assert_verified(m)
    assert count_live_bbs(m, f_const_call) == 1
    assert get_unique_ret_const(m, f_const_call) == 42
    assert((m.fn_flags[f_const_call] & MF_LEAF) != 0)
    assert((m.fn_flags[f_caller] & MF_LEAF) == 0) // still calls `noin` and `cold_fn`
}

// ===========================================================================
// 8. Mark-and-Sweep DCE & CFG Simplification (including Critical-Edge Safety)
// ===========================================================================

test "opt_dce eliminates dead PHI cycles and unused allocas while preserving side effects" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "dce_cycle", 2, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let b_loop = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    let p = mir_new_vreg(mut m, MT_PTR)
    let n = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_PTR, 0, p, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, n, -1, -1, -1, 1)
    let unused_slot = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, unused_slot, -1, -1, -1, 16)
    let z = mir_new_vreg(mut m, MT_I64)
    let one = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, z, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, one, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b0, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_loop)

    // Loop has live counter `i` AND a dead self-feeding PHI cycle `dead_acc`!
    let i_phi = mir_new_vreg(mut m, MT_I64)
    let i_nxt = mir_new_vreg(mut m, MT_I64)
    let dead_phi = mir_new_vreg(mut m, MT_I64)
    let dead_nxt = mir_new_vreg(mut m, MT_I64)
    var lbbs = Vec[i64].with_capacity(2)
    lbbs.push(b0); lbbs.push(b_loop)
    var lvi = Vec[i64].with_capacity(2)
    lvi.push(z); lvi.push(i_nxt)
    var lvd = Vec[i64].with_capacity(2)
    lvd.push(z); lvd.push(dead_nxt)
    let _ = mir_emit_phi(mut m, b_loop, MT_I64, i_phi, lbbs, lvi)
    let _ = mir_emit_phi(mut m, b_loop, MT_I64, dead_phi, lbbs, lvd)
    let _ = mir_emit(mut m, b_loop, MOP_ADD, MT_I64, 0, dead_nxt, dead_phi, i_phi, -1, 0)
    let _ = mir_emit(mut m, b_loop, MOP_STORE, MT_VOID, MW_I64, -1, p, i_phi, -1, 0)
    let _ = mir_emit(mut m, b_loop, MOP_ADD, MT_I64, 0, i_nxt, i_phi, one, -1, 0)
    let _ = mir_emit(mut m, b_loop, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, i_nxt, n, -1, mir_pack_bb_pair(b_loop, b_exit))
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, n, -1, -1, 0)

    assert_verified(m)
    let rem = opt_dce(mut m, fid)
    assert rem == 3 // unused_slot, dead_phi, dead_nxt
    assert_verified(m)
    assert count_op(m, fid, MOP_ALLOCA) == 0
    assert count_op(m, fid, MOP_PHI) == 1
    assert count_op(m, fid, MOP_STORE) == 1
}

test "opt_cfg_simplify merges jump chains, kills unreachable & trampolines, and protects critical PHI edges" {
    var m = mir_new()

    // Function 1: linear jump chain `b0 -> b1 -> b2 -> b3` + unreachable `b_unreach`
    let f1 = mir_add_fn(mut m, "cfg_chain", 1, MT_I64, 0)
    let b0 = mir_add_bb(mut m, f1)
    let b1 = mir_add_bb(mut m, f1)
    let b2 = mir_add_bb(mut m, f1)
    let b3 = mir_add_bb(mut m, f1)
    let b_unreach = mir_add_bb(mut m, f1)

    let x = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, x, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b1)

    let c1 = mir_new_vreg(mut m, MT_I64)
    let v1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, b1, MOP_ADD, MT_I64, 0, v1, x, c1, -1, 0)
    let _ = mir_emit(mut m, b1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b2)

    let _ = mir_emit(mut m, b2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b3)
    let _ = mir_emit(mut m, b3, MOP_RET, MT_VOID, 0, -1, v1, -1, -1, 0)

    let _ = mir_emit(mut m, b_unreach, MOP_UNREACHABLE, MT_VOID, 0, -1, -1, -1, -1, 0)

    // Function 2: critical-edge trampoline carrying distinct PHI values (`b0 -> b_tramp -> b_join` + `b0 -> b_join`)
    let f2 = mir_add_fn(mut m, "cfg_crit_phi", 1, MT_I64, 0)
    let c_b0 = mir_add_bb(mut m, f2)
    let c_tramp = mir_add_bb(mut m, f2)
    let c_join = mir_add_bb(mut m, f2)

    let cond = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, c_b0, MOP_ARG, MT_I64, 0, cond, -1, -1, -1, 0)
    let k1 = mir_new_vreg(mut m, MT_I64)
    let k2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, c_b0, MOP_CONST_I64, MT_I64, 0, k1, -1, -1, -1, 10)
    let _ = mir_emit(mut m, c_b0, MOP_CONST_I64, MT_I64, 0, k2, -1, -1, -1, 20)
    let _ = mir_emit(mut m, c_b0, MOP_BR, MT_VOID, 0, -1, cond, c_tramp, c_join, 0)
    let _ = mir_emit(mut m, c_tramp, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, c_join)

    let c_phi = mir_new_vreg(mut m, MT_I64)
    var cbbs = Vec[i64].with_capacity(2)
    cbbs.push(c_b0); cbbs.push(c_tramp)
    var cvals = Vec[i64].with_capacity(2)
    cvals.push(k1); cvals.push(k2)
    let _ = mir_emit_phi(mut m, c_join, MT_I64, c_phi, cbbs, cvals)
    let _ = mir_emit(mut m, c_join, MOP_RET, MT_VOID, 0, -1, c_phi, -1, -1, 0)

    // Function 3: empty trampoline with NO PHI conflict -> MUST be collapsed!
    let f3 = mir_add_fn(mut m, "cfg_tramp_ok", 1, MT_I64, 0)
    let t_b0 = mir_add_bb(mut m, f3)
    let t_tr1 = mir_add_bb(mut m, f3)
    let t_tr2 = mir_add_bb(mut m, f3)
    let t_end = mir_add_bb(mut m, f3)
    let tc = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, t_b0, MOP_ARG, MT_I64, 0, tc, -1, -1, -1, 0)
    let _ = mir_emit(mut m, t_b0, MOP_BR, MT_VOID, 0, -1, tc, t_tr1, t_tr2, 0)
    let _ = mir_emit(mut m, t_tr1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, t_end)
    let _ = mir_emit(mut m, t_tr2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, t_end)
    let _ = mir_emit(mut m, t_end, MOP_RET, MT_VOID, 0, -1, tc, -1, -1, 0)

    assert_verified(m)
    let _ = opt_cfg_simplify(mut m, f1)
    let _ = opt_cfg_simplify(mut m, f2)
    let _ = opt_cfg_simplify(mut m, f3)
    assert_verified(m)

    assert count_live_bbs(m, f1) == 1
    assert count_live_bbs(m, f2) == 3 // `c_tramp` MUST be preserved for PHI correctness!
    assert count_live_bbs(m, f3) == 1 // both empty trampolines + degenerate BR collapsed to 1 block!
}

// ===========================================================================
// 9. End-to-End Pipeline Stress Test (`mir_optimize` at opt_level 0, 1, 2)
// ===========================================================================

fn build_e2e_module() -> MirMod {
    var m = mir_new()
    let ext_puts = mir_add_ext_sym(mut m, "puts")
    let ro_hi = mir_intern_str(mut m, "done")

    // Helper 1: small `scale_elem(base, idx)` marked `MF_INLINE`
    // computes `load [base + (idx << 3)]`
    let f_elem = mir_add_fn(mut m, "load_elem", 2, MT_I64, MF_INLINE)
    let eb0 = mir_add_bb(mut m, f_elem)
    let eb = mir_new_vreg(mut m, MT_PTR)
    let ei = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, eb0, MOP_ARG, MT_PTR, 0, eb, -1, -1, -1, 0)
    let _ = mir_emit(mut m, eb0, MOP_ARG, MT_I64, 0, ei, -1, -1, -1, 1)
    let e8 = mir_new_vreg(mut m, MT_I64)
    let es = mir_new_vreg(mut m, MT_I64)
    let ep = mir_new_vreg(mut m, MT_PTR)
    let ev = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, eb0, MOP_CONST_I64, MT_I64, 0, e8, -1, -1, -1, 8)
    let _ = mir_emit(mut m, eb0, MOP_MUL, MT_I64, 0, es, ei, e8, -1, 0)
    let _ = mir_emit(mut m, eb0, MOP_ADD, MT_PTR, 0, ep, eb, es, -1, 0)
    let _ = mir_emit(mut m, eb0, MOP_LOAD, MT_I64, MW_I64, ev, ep, -1, -1, 0)
    let _ = mir_emit(mut m, eb0, MOP_RET, MT_VOID, 0, -1, ev, -1, -1, 0)

    // Helper 2: self tail-recursive `sum_tail(n, acc)` using `MOP_CALL` + `MOP_RET`
    let f_sum = mir_add_fn(mut m, "sum_tail", 2, MT_I64, 0)
    let sb0 = mir_add_bb(mut m, f_sum)
    let sb_done = mir_add_bb(mut m, f_sum)
    let sb_step = mir_add_bb(mut m, f_sum)
    let sn = mir_new_vreg(mut m, MT_I64)
    let sacc = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb0, MOP_ARG, MT_I64, 0, sn, -1, -1, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_ARG, MT_I64, 0, sacc, -1, -1, -1, 1)
    let sz = mir_new_vreg(mut m, MT_I64)
    let s1 = mir_new_vreg(mut m, MT_I64)
    let scmp = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, sz, -1, -1, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_CONST_I64, MT_I64, 0, s1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, sb0, MOP_ICMP, MT_BOOL, CC_SLE, scmp, sn, sz, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_BR, MT_VOID, 0, -1, scmp, sb_done, sb_step, 0)
    let _ = mir_emit(mut m, sb_done, MOP_RET, MT_VOID, 0, -1, sacc, -1, -1, 0)
    let sn1 = mir_new_vreg(mut m, MT_I64)
    let sacc1 = mir_new_vreg(mut m, MT_I64)
    let sres = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, sb_step, MOP_SUB, MT_I64, 0, sn1, sn, s1, -1, 0)
    let _ = mir_emit(mut m, sb_step, MOP_ADD, MT_I64, 0, sacc1, sacc, sn, -1, 0)
    var sargs = Vec[i64].with_capacity(2)
    sargs.push(sn1); sargs.push(sacc1)
    let _ = mir_emit_call(mut m, sb_step, MOP_CALL, MT_I64, sres, -1, f_sum, sargs)
    let _ = mir_emit(mut m, sb_step, MOP_RET, MT_VOID, 0, -1, sres, -1, -1, 0)

    // Function 3: `kernel(arr, n, k)` built with stack `alloca`s (`mem2reg` target!),
    // calling `load_elem` inside a loop with loop-invariant `k * 5 + 0` and duplicate GVN expr
    let f_kern = mir_add_fn(mut m, "kernel", 3, MT_I64, 0)
    let kb0 = mir_add_bb(mut m, f_kern)
    let khdr = mir_add_bb(mut m, f_kern)
    let kbody = mir_add_bb(mut m, f_kern)
    let kdead = mir_add_bb(mut m, f_kern)
    let kexit = mir_add_bb(mut m, f_kern)

    let karr = mir_new_vreg(mut m, MT_PTR)
    let kn = mir_new_vreg(mut m, MT_I64)
    let kk = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kb0, MOP_ARG, MT_PTR, 0, karr, -1, -1, -1, 0)
    let _ = mir_emit(mut m, kb0, MOP_ARG, MT_I64, 0, kn, -1, -1, -1, 1)
    let _ = mir_emit(mut m, kb0, MOP_ARG, MT_I64, 0, kk, -1, -1, -1, 2)

    let slot_i = mir_new_vreg(mut m, MT_PTR)
    let slot_sum = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, kb0, MOP_ALLOCA, MT_PTR, 8, slot_i, -1, -1, -1, 8)
    let _ = mir_emit(mut m, kb0, MOP_ALLOCA, MT_PTR, 8, slot_sum, -1, -1, -1, 8)
    let kz = mir_new_vreg(mut m, MT_I64)
    let ko = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kb0, MOP_CONST_I64, MT_I64, 0, kz, -1, -1, -1, 0)
    let _ = mir_emit(mut m, kb0, MOP_CONST_I64, MT_I64, 0, ko, -1, -1, -1, 1)
    let _ = mir_emit(mut m, kb0, MOP_STORE, MT_VOID, MW_I64, -1, slot_i, kz, -1, 0)
    let _ = mir_emit(mut m, kb0, MOP_STORE, MT_VOID, MW_I64, -1, slot_sum, kz, -1, 0)
    // Constant-true guard `1 == 1` -> `kdead` should be eliminated by SCCP!
    let _ = mir_emit(mut m, kb0, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, ko, ko, -1, mir_pack_bb_pair(khdr, kdead))

    let _ = mir_emit(mut m, kdead, MOP_RET, MT_VOID, 0, -1, kz, -1, -1, 0)

    let li = mir_new_vreg(mut m, MT_I64)
    let lcmp = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, khdr, MOP_LOAD, MT_I64, MW_I64, li, slot_i, -1, -1, 0)
    let _ = mir_emit(mut m, khdr, MOP_ICMP, MT_BOOL, CC_SLT, lcmp, li, kn, -1, 0)
    let _ = mir_emit(mut m, khdr, MOP_BR, MT_VOID, 0, -1, lcmp, kbody, kexit, 0)

    let bi = mir_new_vreg(mut m, MT_I64)
    let bs = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kbody, MOP_LOAD, MT_I64, MW_I64, bi, slot_i, -1, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_LOAD, MT_I64, MW_I64, bs, slot_sum, -1, -1, 0)
    var eargs = Vec[i64].with_capacity(2)
    eargs.push(karr); eargs.push(bi)
    let bel = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, kbody, MOP_CALL, MT_I64, bel, -1, f_elem, eargs)
    let k5a = mir_new_vreg(mut m, MT_I64)
    let k5b = mir_new_vreg(mut m, MT_I64)
    let kinv1 = mir_new_vreg(mut m, MT_I64)
    let kinv2 = mir_new_vreg(mut m, MT_I64)
    let kinv_sum = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kbody, MOP_CONST_I64, MT_I64, 0, k5a, -1, -1, -1, 5)
    let _ = mir_emit(mut m, kbody, MOP_CONST_I64, MT_I64, 0, k5b, -1, -1, -1, 5)
    let _ = mir_emit(mut m, kbody, MOP_MUL, MT_I64, 0, kinv1, kk, k5a, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_MUL, MT_I64, 0, kinv2, k5b, kk, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_ADD, MT_I64, 0, kinv_sum, kinv1, kinv2, -1, 0)
    let btmp = mir_new_vreg(mut m, MT_I64)
    let bs2 = mir_new_vreg(mut m, MT_I64)
    let bi2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kbody, MOP_ADD, MT_I64, 0, btmp, bel, kinv_sum, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_ADD, MT_I64, 0, bs2, bs, btmp, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_ADD, MT_I64, 0, bi2, bi, ko, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_STORE, MT_VOID, MW_I64, -1, slot_sum, bs2, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_STORE, MT_VOID, MW_I64, -1, slot_i, bi2, -1, 0)
    let _ = mir_emit(mut m, kbody, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, khdr)

    let fres = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, kexit, MOP_LOAD, MT_I64, MW_I64, fres, slot_sum, -1, -1, 0)
    let _ = mir_emit(mut m, kexit, MOP_RET, MT_VOID, 0, -1, fres, -1, -1, 0)

    // Function 4: `printer()` calling `ext_puts` -> MUST NOT have `MF_LEAF`!
    let f_pr = mir_add_fn(mut m, "printer", 0, MT_VOID, MF_LEAF) // wrongly pre-flagged leaf!
    let pb0 = mir_add_bb(mut m, f_pr)
    let pstr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, pb0, MOP_CONST_STR, MT_PTR, 0, pstr, -1, -1, -1, ro_hi)
    var pargs = Vec[i64].with_capacity(1); pargs.push(pstr)
    let _ = mir_emit_call(mut m, pb0, MOP_CALL_EXT, MT_I32, -1, -1, ext_puts, pargs)
    let _ = mir_emit(mut m, pb0, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    m
}

test "mir_optimize end-to-end at opt_level 0, 1, and 2" {
    // -O0: mem2reg + leaf analysis only
    var m0 = build_e2e_module()
    assert_verified(m0)
    mir_optimize(mut m0, 0)
    assert_verified(m0)
    let fk0 = mir_find_fn(m0, "kernel")
    let fs0 = mir_find_fn(m0, "sum_tail")
    let fp0 = mir_find_fn(m0, "printer")
    assert count_op(m0, fk0, MOP_ALLOCA) == 0 // promoted by mem2reg
    assert count_op(m0, fk0, MOP_CALL) == 1   // not inlined at -O0
    assert count_op(m0, fs0, MOP_CALL) == 1   // not TCO'd at -O0
    assert((m0.fn_flags[fp0] & MF_LEAF) == 0)  // cleared stale MF_LEAF!

    // -O1: scalar opts + instcombine + DCE + CFG simplify
    var m1 = build_e2e_module()
    mir_optimize(mut m1, 1)
    assert_verified(m1)
    let fk1 = mir_find_fn(m1, "kernel")
    let fe1 = mir_find_fn(m1, "load_elem")
    assert count_op(m1, fe1, MOP_LOAD_IDX) == 1 // fused in `load_elem`!
    assert count_op(m1, fe1, MOP_MUL) == 0
    assert count_op(m1, fk1, MOP_BR) == 0       // fused to BR_ICMP!
    assert count_op(m1, fk1, MOP_BR_ICMP) == 1  // constant guard folded + loop cmp fused!

    // -O2: full SSA optimizing pipeline (TCO + inline + SCCP + instcombine + GVN + LICM + DCE + CFG)
    var m2 = build_e2e_module()
    let fk2 = mir_find_fn(m2, "kernel")
    let fs2 = mir_find_fn(m2, "sum_tail")
    let fp2 = mir_find_fn(m2, "printer")
    let before_insts = count_live_insts(m2, fk2)

    mir_optimize(mut m2, 2)
    assert_verified(m2)

    // `sum_tail`: self-recursion turned into zero-overhead loop + leaf + fused BR_ICMP!
    assert count_op(m2, fs2, MOP_CALL) == 0
    assert count_op(m2, fs2, MOP_BR) == 0
    assert count_op(m2, fs2, MOP_BR_ICMP) == 1
    assert((m2.fn_flags[fs2] & MF_LEAF) != 0)

    // `kernel`: `load_elem` inlined, `k*5` strength-reduced to `LEA`, deduplicated by GVN,
    // hoisted out of loop by LICM, `load [arr + i*8]` fused to `MOP_LOAD_IDX`,
    // `ICMP+BR` fused to `MOP_BR_ICMP`, dead block removed, and `MF_LEAF` set!
    assert count_op(m2, fk2, MOP_ALLOCA) == 0
    assert count_op(m2, fk2, MOP_CALL) == 0
    assert count_op(m2, fk2, MOP_MUL) == 0
    assert count_op(m2, fk2, MOP_LOAD_IDX) == 1
    assert count_op(m2, fk2, MOP_BR) == 0
    assert count_op(m2, fk2, MOP_BR_ICMP) == 1
    assert count_op(m2, fk2, MOP_LEA) == 1 // single hoisted `k*5` LEA (deduped by GVN & hoisted by LICM!)
    assert((m2.fn_flags[fk2] & MF_LEAF) != 0)
    assert((m2.fn_flags[fp2] & MF_LEAF) == 0)
    assert count_live_insts(m2, fk2) < before_insts

    // Verify hoisted `LEA` in `kernel` sits at loop_depth == 0 (outside the loop!)
    var lea_depth: i64 = -1
    var bb = m2.fn_bb_first[fk2]
    while bb >= 0 {
        if m2.bb_dead[bb] == 0 {
            var iid = m2.bb_first[bb]
            while iid >= 0 {
                if m2.in_op[iid] == MOP_LEA {
                    lea_depth = m2.bb_loop_depth[bb]
                }
                iid = m2.in_next[iid]
            }
        }
        bb = m2.bb_fn_next[bb]
    }
    assert lea_depth == 0
}

test "reverse block order still resolves long copy chains and merges every jump" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "reverse_chain", 0, MT_I64, 0)
    let entry = mir_add_bb(mut m, fid)
    let root = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, entry, MOP_CONST_I64, MT_I64, 0, root, -1, -1, -1, 42)
    var blocks = Vec[i64].new()
    var i: i64 = 0
    while i < 512 {
        blocks.push(mir_add_bb(mut m, fid))
        i += 1
    }
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, blocks[i - 1])
    var src = root
    while i > 0 {
        i -= 1
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, blocks[i], MOP_COPY, MT_I64, 0, dst, src, -1, -1, 0)
        if i > 0 {
            let _ = mir_emit(mut m, blocks[i], MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, blocks[i - 1])
        } else {
            let _ = mir_emit(mut m, blocks[i], MOP_RET, MT_VOID, 0, -1, dst, -1, -1, 0)
        }
        src = dst
    }
    assert_verified(m)
    assert opt_copy_prop(mut m, fid) == 512
    assert_verified(m)
    assert opt_cfg_simplify(mut m, fid) == 512
    assert_verified(m)
    assert count_live_bbs(m, fid) == 1 && get_unique_ret_const(m, fid) == 42
}

fn checked_predicate(op: i64, a: i64, b: i64) -> i64 {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "overflow", 0, MT_BOOL, 0)
    let bb = mir_add_bb(mut m, fid)
    let lhs = mir_new_vreg(mut m, MT_I64)
    let rhs = mir_new_vreg(mut m, MT_I64)
    let flag = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, lhs, -1, -1, -1, a)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, rhs, -1, -1, -1, b)
    let _ = mir_emit(mut m, bb, op, MT_BOOL, 0, flag, lhs, rhs, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, flag, -1, -1, 0)
    let _ = opt_sccp(mut m, fid)
    assert_verified(m)
    get_unique_ret_const(m, fid)
}

test "SCCP evaluates checked arithmetic as signed overflow predicates" {
    let hi: i64 = 9223372036854775807
    let lo = -hi - 1
    assert checked_predicate(MOP_SADD_OVF, hi, 1) == 1
    assert checked_predicate(MOP_SADD_OVF, lo, -1) == 1
    assert checked_predicate(MOP_SADD_OVF, hi, lo) == 0
    assert checked_predicate(MOP_SSUB_OVF, lo, 1) == 1
    assert checked_predicate(MOP_SSUB_OVF, hi, -1) == 1
    assert checked_predicate(MOP_SSUB_OVF, lo, lo) == 0
    assert checked_predicate(MOP_SMUL_OVF, hi, 2) == 1
    assert checked_predicate(MOP_SMUL_OVF, lo, -1) == 1
    assert checked_predicate(MOP_SMUL_OVF, lo, 1) == 0
    assert checked_predicate(MOP_SMUL_OVF, -5, -7) == 0
    assert checked_predicate(MOP_SMUL_OVF, -3037000500, 3037000500) == 1
    assert checked_predicate(MOP_SMUL_OVF, -3037000499, 3037000499) == 0
}

test "GVN distinguishes wrapping and saturating SIMD arithmetic and widening modes" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "simd_modes", 2, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    let x = mir_new_vreg(mut m, MT_V128)
    let y = mir_new_vreg(mut m, MT_V128)
    let _ = mir_emit(mut m, bb, MOP_ARG, MT_V128, 0, x, -1, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_ARG, MT_V128, 0, y, -1, -1, -1, 1)
    var mode: i64 = 0
    while mode < 2 {
        let add = mir_new_vreg(mut m, MT_V128)
        let sub = mir_new_vreg(mut m, MT_V128)
        let wide = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, bb, MOP_VADD, MT_V128, VSUB_U8X16, add, x, y, -1, mode)
        let _ = mir_emit(mut m, bb, MOP_VSUB, MT_V128, VSUB_U8X16, sub, x, y, -1, mode)
        let _ = mir_emit(mut m, bb, MOP_VWIDEN, MT_V256, VSUB_I32X8, wide, x, -1, -1, mode)
        mode += 1
    }
    let duplicate = mir_new_vreg(mut m, MT_V128)
    let _ = mir_emit(mut m, bb, MOP_VADD, MT_V128, VSUB_U8X16, duplicate, x, y, -1, 1)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    assert opt_gvn(mut m, fid) == 1
    assert count_op(m, fid, MOP_VADD) == 2 && count_op(m, fid, MOP_VSUB) == 2
    assert count_op(m, fid, MOP_VWIDEN) == 2
    assert_verified(m)
}

test "inlining preserves clone subcode and CPUID output through copy propagation and DCE" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "intrinsics", 0, MT_VOID, MF_INLINE)
    let bb = mir_add_bb(mut m, fid)
    let buf = mir_new_vreg(mut m, MT_PTR)
    let addr = mir_new_vreg(mut m, MT_PTR)
    let leaf = mir_new_vreg(mut m, MT_I64)
    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_ALLOCA, MT_PTR, 8, buf, -1, -1, -1, 16)
    let _ = mir_emit(mut m, bb, MOP_COPY, MT_PTR, 0, addr, buf, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, leaf, -1, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_CPUID, MT_I64, 0, out, leaf, -1, addr, 0)
    let nr = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, nr, -1, -1, -1, 56)
    var args = Vec[i64].new()
    var i: i64 = 0
    while i < 6 { args.push(leaf); i += 1 }
    let sys = mir_emit_call(mut m, bb, MOP_SYSCALL, MT_I64, -1, nr, 0, args)
    m.in_sub[sys] = 1
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    let caller = mir_add_fn(mut m, "caller", 0, MT_VOID, 0)
    let entry = mir_add_bb(mut m, caller)
    let empty = Vec[i64].new()
    let _ = mir_emit_call(mut m, entry, MOP_CALL, MT_VOID, -1, -1, fid, empty)
    let _ = mir_emit(mut m, entry, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    assert_verified(m)
    mir_optimize(mut m, 2)
    assert_verified(m)
    assert count_op(m, caller, MOP_CALL) == 0
    assert count_op(m, caller, MOP_CPUID) == 1 && count_op(m, caller, MOP_SYSCALL) == 1
    assert count_live_bbs(m, caller) == 1
    var iid = m.bb_first[entry]
    while iid >= 0 {
        if m.in_op[iid] == MOP_SYSCALL { assert m.in_sub[iid] == 1 }
        if m.in_op[iid] == MOP_CPUID {
            let ptr = m.in_c[iid]
            assert ptr >= 0 && ptr != buf && m.in_op[m.vreg_def[ptr]] == MOP_ALLOCA
        }
        iid = m.in_next[iid]
    }
}

fn folded_swap(ty: i64, width: i64) -> i64 {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "swap", 0, ty, 0)
    let bb = mir_add_bb(mut m, fid)
    let src = mir_new_vreg(mut m, MT_I64)
    let dst = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, src, -1, -1, -1, 0x0123456789ABCDEF)
    let _ = mir_emit(mut m, bb, MOP_BSWAP, ty, width, dst, src, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, dst, -1, -1, 0)
    let _ = opt_sccp(mut m, fid)
    assert_verified(m)
    get_unique_ret_const(m, fid)
}

test "SCCP byte swaps use the selected width and zero-extend the result" {
    // Also exercise lowering of the real intrinsics when built by the native backend.
    assert bits.bswap16(0x0123456789ABCDEF) == 0xEFCD
    assert bits.bswap32(0x0123456789ABCDEF) == 0xEFCDAB89
    assert folded_swap(MT_I64, 2) == 0xEFCD
    assert folded_swap(MT_I64, 4) == 0xEFCDAB89
    assert folded_swap(MT_I16, 0) == 0xEFCD
    assert folded_swap(MT_I32, 0) == 0xEFCDAB89
    assert folded_swap(MT_I64, 8) == 0xEFCDAB8967452301
    assert folded_swap(MT_I64, 0) == 0xEFCDAB8967452301
}

test "SCCP preserves negative zero through rounding and min/max ties" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "signed_zero", 0, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    let neg = mir_new_vreg(mut m, MT_F64)
    let pos_zero = mir_new_vreg(mut m, MT_F64)
    let neg_zero = mir_new_vreg(mut m, MT_F64)
    let sign: i64 = -9223372036854775807 - 1
    let _ = mir_emit(mut m, bb, MOP_CONST_F64, MT_F64, 0, neg, -1, -1, -1, math.f64_to_bits(-0.25))
    let _ = mir_emit(mut m, bb, MOP_CONST_F64, MT_F64, 0, pos_zero, -1, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_CONST_F64, MT_F64, 0, neg_zero, -1, -1, -1, sign)
    var results = Vec[i64].new()
    var op = MOP_FCEIL
    while op <= MOP_FTRUNC {
        let d = mir_new_vreg(mut m, MT_F64)
        results.push(mir_emit(mut m, bb, op, MT_F64, 0, d, neg, -1, -1, 0))
        op += 1
    }
    op = MOP_FMIN
    while op <= MOP_FMAX {
        let d = mir_new_vreg(mut m, MT_F64)
        results.push(mir_emit(mut m, bb, op, MT_F64, 0, d, pos_zero, neg_zero, -1, 0))
        op += 1
    }
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    let _ = opt_sccp(mut m, fid)
    assert_verified(m)
    var i: i64 = 0
    while i < results.len() {
        let iid = results[i]
        assert m.in_op[iid] == MOP_CONST_F64 && m.in_imm[iid] == sign
        i += 1
    }
}

test "opt_inline prioritizes explicit inline requests in hot callers within a separate budget" {
    var m = mir_new()
    let callee = mir_add_fn(mut m, "annotated", 1, MT_I64, MF_INLINE)
    let cb = mir_add_bb(mut m, callee)
    let arg = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, cb, MOP_ARG, MT_I64, 0, arg, -1, -1, -1, 0)
    var value = arg
    for i in 0..180 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, cb, MOP_ADD, MT_I64, 0, dst, value, arg, -1, 0)
        value = dst
    }
    let _ = mir_emit(mut m, cb, MOP_RET, MT_VOID, 0, -1, value, -1, -1, 0)

    let normal = mir_add_fn(mut m, "normal", 0, MT_I64, 0)
    let hot = mir_add_fn(mut m, "hot", 0, MT_I64, MF_HOT)
    let large = mir_add_fn(mut m, "large", 0, MT_I64, MF_HOT)
    for caller in normal..(large + 1) {
        let bb = mir_add_bb(mut m, caller)
        let seed = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, seed, -1, -1, -1, 3)
        var args = Vec[i64].new()
        args.push(seed)
        let count = if caller == large { 16 } else { 1 }
        var result = seed
        for i in 0..count {
            result = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit_call(mut m, bb, MOP_CALL, MT_I64, result, -1, callee, args)
        }
        let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, result, -1, -1, 0)
    }
    assert_verified(m)
    let _ = opt_inline(mut m)
    assert_verified(m)
    assert count_op(m, normal, MOP_CALL) == 1
    assert count_op(m, hot, MOP_CALL) == 0
    assert count_op(m, large, MOP_CALL) > 0
    assert count_op(m, large, MOP_CALL) < 16
}

fn lcg_test_helper(n: i64, state: i64, a: i64, c: i64) -> i64 {
    if n <= 0 { return state }
    become lcg_test_helper(n - 1, (state * a + c) & 2147483647, a, c)
}

fn lcg_wrap64_helper(n: i64, state: i64) -> i64 {
    if n == 0 { return state }
    become lcg_wrap64_helper(n - 1, state * 6364136223846793005 + 1442695040888963407)
}

fn sum_passes_helper(v: [i64], passes: i64, init: i64) -> i64 {
    var acc: i64 = init
    var p: i64 = 0
    while p < passes {
        for i in 0..v.len() { acc += v[i] }
        p += 1
    }
    acc
}

fn sum_sub_passes_helper(v: [i64], passes: i64, init: i64) -> i64 {
    var acc: i64 = init
    var p: i64 = 0
    while p < passes {
        for i in 0..v.len() { acc -= v[i] }
        p += 1
    }
    acc
}

fn escape_iter_sum_helper(size: i64, max_iter: i64) -> i64 {
    let inv = 2.0 / (size as f64)
    var total_iters: i64 = 0
    for y in 0..size {
        let ci = ((y as f64) * inv) - 1.0
        for x in 0..size {
            let cr = ((x as f64) * inv) - 1.5
            var zr: f64 = 0.0
            var zi: f64 = 0.0
            var it: i64 = 0
            while it < max_iter {
                let zr2 = zr * zr
                let zi2 = zi * zi
                if zr2 + zi2 > 4.0 { break }
                let t = zr * zi
                zi = (t + t) + ci
                zr = zr2 - zi2 + cr
                it += 1
            }
            total_iters += it
        }
    }
    total_iters
}

test "opt_affine_recurrence, opt_hoist_invariant_reduction, and escape iter-sum vectorization preserve exact semantics" {
    // Affine recurrence: masked runtime parameters, n <= 0 unmasked preservation, and 64-bit wrap
    assert lcg_test_helper(0, -12345, 1103515245, 12345) == -12345
    assert lcg_test_helper(-5, 9999999999, 1103515245, 12345) == 9999999999
    assert lcg_test_helper(1, 42, 1103515245, 12345) == ((42 * 1103515245 + 12345) & 2147483647)
    assert lcg_test_helper(50_000_000, 42, 1103515245, 12345) == 1042931114
    assert lcg_test_helper(50_000_000, 42, 1103515245, 12347) == 699025578
    var ref64: i64 = 7
    for _ in 0..10 { ref64 = ref64 * 6364136223846793005 + 1442695040888963407 }
    assert lcg_wrap64_helper(10, 7) == ref64
    assert lcg_wrap64_helper(0, 123456) == 123456

    // Loop-invariant inner reduction hoisting: 0/negative passes, empty slice, non-zero init, sub
    var v = Vec.new()
    v.push(10); v.push(20); v.push(30)
    assert sum_passes_helper(v, 0, 77) == 77
    assert sum_passes_helper(v, -5, 77) == 77
    assert sum_passes_helper(v, 1000, 77) == 60077
    assert sum_sub_passes_helper(v, 1000, 100000) == 40000
    var empty = Vec.new()
    assert sum_passes_helper(empty, 500, 42) == 42

    // Escape-time iteration-count auto-vectorization matches scalar IEEE-754 reference bit-for-bit
    var ref_iters: i64 = 0
    let sz: i64 = 32
    let inv = 2.0 / (sz as f64)
    for y in 0..sz {
        let ci = ((y as f64) * inv) - 1.0
        for x in 0..sz {
            let cr = ((x as f64) * inv) - 1.5
            var zr: f64 = 0.0
            var zi: f64 = 0.0
            var it: i64 = 0
            while it < 64 {
                let zr2 = zr * zr
                let zi2 = zi * zi
                if zr2 + zi2 > 4.0 { break }
                let t = zr * zi
                zi = (t + t) + ci
                zr = zr2 - zi2 + cr
                it += 1
            }
            ref_iters += it
        }
    }
    assert escape_iter_sum_helper(32, 64) == ref_iters
}
