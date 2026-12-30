// compiler/mir_opt.grace — Industrial-Grade SSA Optimizing Pipeline for Grace's
// Pure-Grace Native Compiler Backend (`MirMod`).
//
// Passes (every pass strictly preserves `mir_verify(m) == ""`):
//   1. `mir_mem2reg`       — Pruned SSA construction (from `compiler.mir`)
//   2. `opt_copy_prop`     — Copy propagation & trivial PHI elimination (union-find)
//   3. `opt_sccp`          — Wegman-Zadeck Sparse Conditional Constant Propagation
//                            (int/float/compare/select folding + dead-branch pruning)
//   4. `opt_instcombine`   — Algebraic identities, strength reduction (`shl`/`lea`/
//                            `lshr`/`and`), constant reassociation, addressing-mode
//                            fusion (`LOAD`/`STORE` -> `LOAD_IDX`/`STORE_IDX`/`LEA`),
//                            and compare+branch fusion (`ICMP`+`BR` -> `BR_ICMP`)
//   5. `opt_gvn`           — Dominator-tree scoped GVN / CSE with commutative
//                            canonicalization and O(1) LIFO scope unwinding
//   6. `opt_licm`          — Natural-loop invariant code motion with automatic
//                            preheader creation and trap/alias-safe load hoisting
//   7. `opt_tco_to_loop`   — Self tail-recursion (`TAILCALL` or `CALL`+`RET`) to
//                            zero-overhead loop transformation with parameter PHIs
//   8. `opt_inline`        — Bounded function inlining supporting single/multiple
//                            returns, void returns, noreturn callees, tailcall
//                            lowering, and loop-safe `ALLOCA` hoisting
//   9. `opt_dce`           — Mark-and-sweep SSA dead code elimination
//      `opt_cfg_simplify`  — Unreachable block removal, single-pred block merging,
//                            empty trampoline collapse, and dead PHI edge pruning
//  10. `opt_analyze_leaf`  — Exact `MF_LEAF` attribute computation
//
// Driver: `pub fn mir_optimize(mut m: MirMod, opt_level: i64)`

use std.str
use std.math
use std.bits
use std.collections.{HashMap}
use compiler.mir.*

// ===========================================================================
// 1. Constants & Low-Level MIR Manipulation Helpers
// ===========================================================================

const INT64_MIN: i64 = -9223372036854775807 - 1
const DISP32_MIN: i64 = -2147483648
const DISP32_MAX: i64 = 2147483647

// SCCP Lattice States
const LAT_TOP: i64       = 0
const LAT_CONST_I64: i64 = 1
const LAT_CONST_F64: i64 = 2
const LAT_OVERDEF: i64   = 3

fn mir_is_disp32(d: i64) -> bool {
    d >= DISP32_MIN && d <= DISP32_MAX
}

fn mir_is_pow2_u64(v: i64) -> bool {
    v != 0 && (v & bits.sub_wrap(v, 1)) == 0
}

// Unlinks `iid` from its current BB WITHOUT marking it dead or clearing `vreg_def`.
fn mir_unlink_inst(mut m: MirMod, iid: i64) {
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
    m.in_bb[iid] = -1
    m.in_prev[iid] = -1
    m.in_next[iid] = -1
}

// Moves live instruction `iid` to immediately before `before_inst`.
fn mir_move_inst_before(mut m: MirMod, iid: i64, before_inst: i64) {
    if iid == before_inst || iid < 0 || before_inst < 0 { return }
    mir_unlink_inst(mut m, iid)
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
}

// Moves live instruction `iid` to the very end of `dst_bb`.
fn mir_move_inst_end(mut m: MirMod, iid: i64, dst_bb: i64) {
    if iid < 0 || dst_bb < 0 { return }
    mir_unlink_inst(mut m, iid)
    let last = m.bb_last[dst_bb]
    m.in_bb[iid] = dst_bb
    m.in_prev[iid] = last
    m.in_next[iid] = -1
    if last >= 0 {
        m.in_next[last] = iid
    } else {
        m.bb_first[dst_bb] = iid
    }
    m.bb_last[dst_bb] = iid
}

// Returns the first non-PHI instruction in `bb` (guaranteed >= 0 for any valid block).
fn mir_first_non_phi(m: MirMod, bb: i64) -> i64 {
    var iid = m.bb_first[bb]
    while iid >= 0 && m.in_op[iid] == MOP_PHI {
        iid = m.in_next[iid]
    }
    iid
}

// Rewrites terminator `term` in-place to `MOP_JMP target_bb`.
fn mir_set_term_jmp(mut m: MirMod, term: i64, target_bb: i64) {
    m.in_op[term] = MOP_JMP
    m.in_ty[term] = MT_VOID
    m.in_sub[term] = 0
    m.in_dst[term] = -1
    m.in_a[term] = -1
    m.in_b[term] = -1
    m.in_c[term] = -1
    m.in_imm[term] = target_bb
    m.in_aux_len[term] = 0
}

// Redirects all outgoing CFG edges of `bb` targeting `old_tgt` to `new_tgt`.
// Simplifies `BR`/`BR_ICMP` to `JMP` if both targets become equal.
fn mir_redirect_term(mut m: MirMod, bb: i64, old_tgt: i64, new_tgt: i64) -> bool {
    if bb < 0 || m.bb_dead[bb] != 0 { return false }
    let term = m.bb_last[bb]
    if term < 0 || m.in_dead[term] != 0 { return false }
    let op = m.in_op[term]
    if op == MOP_JMP {
        if m.in_imm[term] == old_tgt {
            m.in_imm[term] = new_tgt
            return true
        }
        return false
    }
    if op == MOP_BR {
        var changed = false
        if m.in_b[term] == old_tgt { m.in_b[term] = new_tgt; changed = true }
        if m.in_c[term] == old_tgt { m.in_c[term] = new_tgt; changed = true }
        if changed && m.in_b[term] == m.in_c[term] {
            mir_set_term_jmp(mut m, term, m.in_b[term])
        }
        return changed
    }
    if op == MOP_BR_ICMP {
        var tbb = mir_unpack_true_bb(m.in_imm[term])
        var fbb = mir_unpack_false_bb(m.in_imm[term])
        var changed = false
        if tbb == old_tgt { tbb = new_tgt; changed = true }
        if fbb == old_tgt { fbb = new_tgt; changed = true }
        if changed {
            if tbb == fbb {
                mir_set_term_jmp(mut m, term, tbb)
            } else {
                m.in_imm[term] = mir_pack_bb_pair(tbb, fbb)
            }
        }
        return changed
    }
    false
}

// ===========================================================================
// 2. PHI Edge & Compact Union-Find Remap Helpers
// ===========================================================================

fn phi_find_val(m: MirMod, phi_iid: i64, pred_bb: i64) -> i64 {
    let st = m.in_aux_start[phi_iid]
    let ln = m.in_aux_len[phi_iid]
    var k: i64 = 0
    while k < ln {
        if m.aux_a[st + k] == pred_bb {
            return m.aux_b[st + k]
        }
        k += 1
    }
    -1
}

fn phi_has_pred_inst(m: MirMod, phi_iid: i64, pred_bb: i64) -> bool {
    let st = m.in_aux_start[phi_iid]
    let ln = m.in_aux_len[phi_iid]
    var k: i64 = 0
    while k < ln {
        if m.aux_a[st + k] == pred_bb { return true }
        k += 1
    }
    false
}

fn phi_remove_pred_inst(mut m: MirMod, phi_iid: i64, pred_bb: i64) -> bool {
    let st = m.in_aux_start[phi_iid]
    let ln = m.in_aux_len[phi_iid]
    var w: i64 = 0
    var k: i64 = 0
    var removed = false
    while k < ln {
        if m.aux_a[st + k] == pred_bb {
            removed = true
        } else {
            if w != k {
                m.aux_a[st + w] = m.aux_a[st + k]
                m.aux_b[st + w] = m.aux_b[st + k]
            }
            w += 1
        }
        k += 1
    }
    m.in_aux_len[phi_iid] = w
    removed
}

fn phi_add_entry_inst(mut m: MirMod, phi_iid: i64, pred_bb: i64, val: i64) {
    let old_st = m.in_aux_start[phi_iid]
    let old_ln = m.in_aux_len[phi_iid]
    let new_st = m.aux_a.len()
    var k: i64 = 0
    while k < old_ln {
        m.aux_a.push(m.aux_a[old_st + k])
        m.aux_b.push(m.aux_b[old_st + k])
        k += 1
    }
    m.aux_a.push(pred_bb)
    m.aux_b.push(val)
    m.in_aux_start[phi_iid] = new_st
    m.in_aux_len[phi_iid] = old_ln + 1
}

// Replaces incoming `old_pred` with `new_pred` in all leading PHIs of `bb`.
fn phi_replace_pred(mut m: MirMod, bb: i64, old_pred: i64, new_pred: i64) {
    if bb < 0 || m.bb_dead[bb] != 0 || old_pred == new_pred { return }
    var iid = m.bb_first[bb]
    while iid >= 0 && m.in_op[iid] == MOP_PHI {
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var k: i64 = 0
        while k < ln {
            if m.aux_a[st + k] == old_pred {
                m.aux_a[st + k] = new_pred
            }
            k += 1
        }
        iid = m.in_next[iid]
    }
}

// Prunes all PHI incoming edges in reachable blocks of `fid` whose `pred_bb` is
// no longer an actual reachable CFG predecessor of that block.
fn mir_prune_dead_phi_edges(mut m: MirMod, fid: i64) -> i64 {
    let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
    mir_prune_phi_edges(mut m, cfg)
}

fn mir_prune_phi_edges(mut m: MirMod, cfg: MirCfg) -> i64 {
    var pruned: i64 = 0
    var incoming = Vec[i64].zeroed(cfg.n_rpo)
    var r: i64 = 0
    while r < cfg.n_rpo {
        let bb = cfg.rpo[r]
        let ps = cfg.pred_start[r]
        let pl = cfg.pred_len[r]
        var iid = m.bb_first[bb]
        while iid >= 0 && m.in_op[iid] == MOP_PHI {
            let st = m.in_aux_start[iid]
            let ln = m.in_aux_len[iid]
            // Consume each reachable predecessor once, dropping duplicates.
            let stamp = iid + 1
            var pi: i64 = 0
            while pi < pl {
                incoming[cfg.preds[ps + pi]] = stamp
                pi += 1
            }
            var w: i64 = 0
            var k: i64 = 0
            while k < ln {
                let pbb = m.aux_a[st + k]
                let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                if pr >= 0 && incoming[pr] == stamp {
                    incoming[pr] = 0
                    if w != k {
                        m.aux_a[st + w] = pbb
                        m.aux_b[st + w] = m.aux_b[st + k]
                    }
                    w += 1
                } else {
                    pruned += 1
                }
                k += 1
            }
            m.in_aux_len[iid] = w
            iid = m.in_next[iid]
        }
        r += 1
    }
    pruned
}

// Only distinct roots are linked, so paths are acyclic. Walk all the way to
// the surviving definition even for chains visited in reverse definition order.
fn umap_find(mut umap: HashMap, v0: i64) -> i64 {
    var v = v0
    while true {
        let nxt = umap.get_or(v, -1)
        if nxt < 0 || nxt == v { break }
        v = nxt
    }
    if v != v0 {
        var cur = v0
        while cur != v {
            let nxt = umap.get_or(cur, -1)
            if nxt < 0 || nxt == cur { break }
            umap.insert(cur, v)
            cur = nxt
        }
    }
    v
}

fn umap_merge(mut umap: HashMap, old_v: i64, new_v: i64) {
    if old_v < 0 || new_v < 0 || old_v == new_v { return }
    let r_old = umap_find(mut umap, old_v)
    let r_new = umap_find(mut umap, new_v)
    if r_old != r_new {
        umap.insert(r_old, r_new)
    }
}

// Rewrites every vreg operand in all live instructions of `fid` via `umap`.
fn mir_apply_umap(mut m: MirMod, fid: i64, mut umap: HashMap) {
    if umap.is_empty() { return }
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)
                if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                    m.in_a[iid] = umap_find(mut umap, m.in_a[iid])
                }
                if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                    m.in_b[iid] = umap_find(mut umap, m.in_b[iid])
                }
                if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                    m.in_c[iid] = umap_find(mut umap, m.in_c[iid])
                }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    if op == MOP_PHI {
                        while k < ln {
                            if m.aux_b[st + k] >= 0 {
                                m.aux_b[st + k] = umap_find(mut umap, m.aux_b[st + k])
                            }
                            k += 1
                        }
                    } else {
                        while k < ln {
                            if m.aux_a[st + k] >= 0 {
                                m.aux_a[st + k] = umap_find(mut umap, m.aux_a[st + k])
                            }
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

// Checks if `v` is defined by a live `MOP_CONST_I64`.
fn mir_is_const_i64(m: MirMod, v: i64) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    d >= 0 && m.in_dead[d] == 0 && m.in_op[d] == MOP_CONST_I64
}

fn mir_const_i64_val(m: MirMod, v: i64) -> i64 {
    m.in_imm[m.vreg_def[v]]
}

// ===========================================================================
// 3. Pass 2: Copy Propagation & Trivial PHI Elimination (`opt_copy_prop`)
// ===========================================================================

fn types_copy_compat(t1: i64, t2: i64) -> bool {
    if t1 == t2 { return true }
    if mir_ty_is_int(t1) && mir_ty_is_int(t2) { return true }
    false
}

/// Follows `MOP_COPY` chains and eliminates trivial `MOP_PHI` nodes (where all
/// non-self incoming operands resolve to a single vreg) to a fixed point.
/// Returns the total number of copies and trivial PHIs eliminated.
pub fn opt_copy_prop(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_elim: i64 = 0
    var umap = HashMap.with_capacity(64)

    var round: i64 = 0
    while round < 32 {
        round += 1
        var round_elim: i64 = 0
        umap.clear()

        var bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 {
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let nxt = m.in_next[iid]
                    let op = m.in_op[iid]
                    if op == MOP_COPY {
                        let dst = m.in_dst[iid]
                        let src = umap_find(mut umap, m.in_a[iid])
                        if dst >= 0 && src >= 0 && dst != src &&
                           types_copy_compat(m.vreg_ty[dst], m.vreg_ty[src])
                        {
                            umap_merge(mut umap, dst, src)
                            mir_remove_inst(mut m, iid)
                            round_elim += 1
                        }
                    } else if op == MOP_PHI {
                        let dst = m.in_dst[iid]
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        if dst >= 0 && ln > 0 {
                            var uniq: i64 = -1
                            var trivial = true
                            var k: i64 = 0
                            while k < ln {
                                let v = umap_find(mut umap, m.aux_b[st + k])
                                if v != dst {
                                    if uniq < 0 {
                                        uniq = v
                                    } else if v != uniq {
                                        trivial = false
                                        break
                                    }
                                }
                                k += 1
                            }
                            if trivial && uniq >= 0 && uniq != dst {
                                umap_merge(mut umap, dst, uniq)
                                mir_remove_inst(mut m, iid)
                                round_elim += 1
                            }
                        }
                    }
                    iid = nxt
                }
            }
            bb = m.bb_fn_next[bb]
        }

        if round_elim == 0 { break }
        mir_apply_umap(mut m, fid, mut umap)
        total_elim += round_elim
    }
    total_elim
}

// ===========================================================================
// 4. Pass 3: Sparse Conditional Constant Propagation (`opt_sccp`)
// ===========================================================================

fn eval_icmp_const(cc: i64, va: i64, vb: i64) -> i64 {
    if cc == CC_EQ { return if va == vb { 1 } else { 0 } }
    if cc == CC_NE { return if va != vb { 1 } else { 0 } }
    if cc == CC_SLT { return if va < vb { 1 } else { 0 } }
    if cc == CC_SLE { return if va <= vb { 1 } else { 0 } }
    if cc == CC_SGT { return if va > vb { 1 } else { 0 } }
    if cc == CC_SGE { return if va >= vb { 1 } else { 0 } }
    if cc == CC_ULT { return if bits.ult(va, vb) { 1 } else { 0 } }
    if cc == CC_ULE { return if bits.ule(va, vb) { 1 } else { 0 } }
    if cc == CC_UGT { return if bits.ugt(va, vb) { 1 } else { 0 } }
    if cc == CC_UGE { return if bits.uge(va, vb) { 1 } else { 0 } }
    0
}

fn eval_icmp_same(cc: i64) -> i64 {
    if cc == CC_EQ || cc == CC_SLE || cc == CC_SGE || cc == CC_ULE || cc == CC_UGE {
        return 1
    }
    0
}

// Evaluate the predicate without triggering checked arithmetic in the compiler.
fn eval_signed_overflow(op: i64, a: i64, b: i64) -> i64 {
    if op == MOP_SADD_OVF {
        let sum = bits.add_wrap(a, b)
        return if ((a ^ sum) & (b ^ sum)) < 0 { 1 } else { 0 }
    }
    if op == MOP_SSUB_OVF {
        let diff = bits.sub_wrap(a, b)
        return if ((a ^ b) & (a ^ diff)) < 0 { 1 } else { 0 }
    }
    // Correct the unsigned high half for each negative operand. A signed
    // product fits if its high half is the sign extension of its low half.
    var hi = bits.mul_u128_hi(a, b)
    if a < 0 { hi = bits.sub_wrap(hi, b) }
    if b < 0 { hi = bits.sub_wrap(hi, a) }
    let lo = bits.mul_wrap(a, b)
    if hi == (lo >> 63) { 0 } else { 1 }
}

fn eval_fcmp_const(cc: i64, va_bits: i64, vb_bits: i64) -> i64 {
    let fa = math.f64_from_bits(va_bits)
    let fb = math.f64_from_bits(vb_bits)
    let is_nan = (fa != fa) || (fb != fb)
    if is_nan {
        if cc == CC_NE { return 1 }
        return 0
    }
    if cc == CC_EQ { return if fa == fb { 1 } else { 0 } }
    if cc == CC_NE { return if fa != fb { 1 } else { 0 } }
    if cc == CC_SLT || cc == CC_ULT { return if fa < fb { 1 } else { 0 } }
    if cc == CC_SLE || cc == CC_ULE { return if fa <= fb { 1 } else { 0 } }
    if cc == CC_SGT || cc == CC_UGT { return if fa > fb { 1 } else { 0 } }
    if cc == CC_SGE || cc == CC_UGE { return if fa >= fb { 1 } else { 0 } }
    0
}

fn sccp_vreg_id(mut v2l: HashMap, mut l2v: Vec[i64], v: i64) -> i64 {
    let existing = v2l.get_or(v, -1)
    if existing >= 0 { return existing }
    let idx = l2v.len()
    v2l.insert(v, idx)
    l2v.push(v)
    idx
}

fn sccp_find_edge(cfg: MirCfg, from_r: i64, to_r: i64) -> i64 {
    let ss = cfg.succ_start[from_r]
    let sl = cfg.succ_len[from_r]
    var k: i64 = 0
    while k < sl {
        if cfg.succs[ss + k] == to_r {
            return ss + k
        }
        k += 1
    }
    -1
}

fn sccp_mark_edge(
    cfg: MirCfg,
    from_r: i64,
    to_r: i64,
    mut edge_exec: Vec[i64],
    mut cfg_wl: Vec[i64]
) {
    let e = sccp_find_edge(cfg, from_r, to_r)
    if e >= 0 && edge_exec[e] == 0 {
        edge_exec[e] = 1
        cfg_wl.push(e)
    }
}

fn sccp_lat_merge(
    lv: i64,
    new_st: i64,
    new_val: i64,
    mut lat_st: Vec[i64],
    mut lat_val: Vec[i64],
    mut ssa_wl: Vec[i64]
) {
    if lv < 0 || new_st == LAT_TOP { return }
    let cur_st = lat_st[lv]
    if cur_st == LAT_OVERDEF { return }
    if cur_st == LAT_TOP {
        lat_st[lv] = new_st
        lat_val[lv] = new_val
        ssa_wl.push(lv)
        return
    }
    if new_st == cur_st && new_val == lat_val[lv] {
        return
    }
    lat_st[lv] = LAT_OVERDEF
    ssa_wl.push(lv)
}

// Evaluates `MOP_ICMP` / `MOP_BR_ICMP` condition in the SCCP lattice.
// Writes result `(out_st, out_val)` into `res_pair[0..1]`.
fn sccp_eval_icmp(
    m: MirMod,
    v2l: HashMap,
    lat_st: Vec[i64],
    lat_val: Vec[i64],
    cc: i64,
    a: i64,
    b: i64,
    mut res_pair: Vec[i64]
) {
    if a < 0 || b < 0 {
        res_pair[0] = LAT_OVERDEF
        res_pair[1] = 0
        return
    }
    let op_ty = m.vreg_ty[a]
    if op_ty != MT_I64 && op_ty != MT_PTR && op_ty != MT_BOOL {
        res_pair[0] = LAT_OVERDEF
        res_pair[1] = 0
        return
    }
    let la = v2l.get_or(a, -1)
    let lb = v2l.get_or(b, -1)
    let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
    let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }
    if a == b && sa != LAT_TOP {
        res_pair[0] = LAT_CONST_I64
        res_pair[1] = eval_icmp_same(cc)
        return
    }
    if sa == LAT_TOP || sb == LAT_TOP {
        res_pair[0] = LAT_TOP
        res_pair[1] = 0
        return
    }
    if sa == LAT_CONST_I64 && sb == LAT_CONST_I64 {
        res_pair[0] = LAT_CONST_I64
        res_pair[1] = eval_icmp_const(cc, lat_val[la], lat_val[lb])
        return
    }
    res_pair[0] = LAT_OVERDEF
    res_pair[1] = 0
}

// Evaluates a single non-PHI instruction in the SCCP lattice.
fn sccp_eval_inst(
    m: MirMod,
    cfg: MirCfg,
    r: i64,
    iid: i64,
    v2l: HashMap,
    edge_exec: Vec[i64],
    mut lat_st: Vec[i64],
    mut lat_val: Vec[i64],
    mut ssa_wl: Vec[i64],
    mut res_pair: Vec[i64]
) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    if dst < 0 { return }
    let ldst = v2l.get_or(dst, -1)
    if ldst < 0 || lat_st[ldst] == LAT_OVERDEF { return }
    let ty = m.in_ty[iid]

    if op == MOP_CONST_I64 {
        sccp_lat_merge(ldst, LAT_CONST_I64, m.in_imm[iid], mut lat_st, mut lat_val, mut ssa_wl)
        return
    }
    if op == MOP_CONST_F64 {
        sccp_lat_merge(ldst, LAT_CONST_F64, m.in_imm[iid], mut lat_st, mut lat_val, mut ssa_wl)
        return
    }
    if op == MOP_COPY {
        let la = v2l.get_or(m.in_a[iid], -1)
        if la >= 0 {
            sccp_lat_merge(ldst, lat_st[la], lat_val[la], mut lat_st, mut lat_val, mut ssa_wl)
        } else {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }
    if op == MOP_PHI {
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var acc_st: i64 = LAT_TOP
        var acc_val: i64 = 0
        var k: i64 = 0
        while k < ln {
            let pbb = m.aux_a[st + k]
            let pr = cfg.bb_to_rpo.get_or(pbb, -1)
            if pr >= 0 {
                let e = sccp_find_edge(cfg, pr, r)
                if e >= 0 && edge_exec[e] != 0 {
                    let lv = v2l.get_or(m.aux_b[st + k], -1)
                    let vst = if lv >= 0 { lat_st[lv] } else { LAT_OVERDEF }
                    if vst == LAT_OVERDEF {
                        acc_st = LAT_OVERDEF
                        break
                    } else if vst == LAT_CONST_I64 || vst == LAT_CONST_F64 {
                        let vval = lat_val[lv]
                        if acc_st == LAT_TOP {
                            acc_st = vst
                            acc_val = vval
                        } else if acc_st != vst || acc_val != vval {
                            acc_st = LAT_OVERDEF
                            break
                        }
                    }
                }
            }
            k += 1
        }
        sccp_lat_merge(ldst, acc_st, acc_val, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    if op == MOP_ICMP {
        sccp_eval_icmp(m, v2l, lat_st, lat_val, m.in_sub[iid], m.in_a[iid], m.in_b[iid], mut res_pair)
        sccp_lat_merge(ldst, res_pair[0], res_pair[1], mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    if op == MOP_SELECT {
        let lc = v2l.get_or(m.in_a[iid], -1)
        let lt = v2l.get_or(m.in_b[iid], -1)
        let lf = v2l.get_or(m.in_c[iid], -1)
        let sc = if lc >= 0 { lat_st[lc] } else { LAT_OVERDEF }
        if sc == LAT_TOP { return }
        if sc == LAT_CONST_I64 {
            let pick = if lat_val[lc] != 0 { lt } else { lf }
            if pick >= 0 {
                sccp_lat_merge(ldst, lat_st[pick], lat_val[pick], mut lat_st, mut lat_val, mut ssa_wl)
            } else {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            }
            return
        }
        // Condition is OVERDEF: still constant if both arms are equal constant
        let st_t = if lt >= 0 { lat_st[lt] } else { LAT_OVERDEF }
        let st_f = if lf >= 0 { lat_st[lf] } else { LAT_OVERDEF }
        if st_t == LAT_OVERDEF || st_f == LAT_OVERDEF {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        } else if (st_t == LAT_CONST_I64 || st_t == LAT_CONST_F64) &&
                  st_t == st_f && lat_val[lt] == lat_val[lf]
        {
            sccp_lat_merge(ldst, st_t, lat_val[lt], mut lat_st, mut lat_val, mut ssa_wl)
        } else if st_t != LAT_TOP && st_f != LAT_TOP {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }

    // Integer unary ALU
    if op >= MOP_NEG && op <= MOP_BSWAP {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        let narrow_swap = op == MOP_BSWAP && (ty == MT_I16 || ty == MT_I32)
        if sa != LAT_CONST_I64 || (ty != MT_I64 && ty != MT_PTR && !narrow_swap) {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let va = lat_val[la]
        var rval: i64 = 0
        if op == MOP_NEG { rval = bits.sub_wrap(0, va) }
        else if op == MOP_NOT { rval = va ^ -1 }
        else if op == MOP_CLZ { rval = bits.clz(va) }
        else if op == MOP_CTZ { rval = bits.ctz(va) }
        else if op == MOP_POPCNT { rval = bits.popcnt(va) }
        else if op == MOP_BSWAP {
            if m.in_sub[iid] == 2 || ty == MT_I16 { rval = bits.bswap16(va) }
            else if m.in_sub[iid] == 4 || ty == MT_I32 { rval = bits.bswap32(va) }
            else { rval = bits.bswap64(va) }
        }
        sccp_lat_merge(ldst, LAT_CONST_I64, rval, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    // Integer binary ALU
    if (op >= MOP_ADD && op <= MOP_ASHR) || op == MOP_ROTL || op == MOP_ROTR ||
       (op >= MOP_SADD_SAT && op <= MOP_SMUL_OVF)
    {
        if ty != MT_I64 && ty != MT_PTR && ty != MT_BOOL {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let la = v2l.get_or(m.in_a[iid], -1)
        let lb = v2l.get_or(m.in_b[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }

        // Absorbing elements (valid even when the other operand is OVERDEF)
        if op == MOP_MUL || op == MOP_AND {
            if (sa == LAT_CONST_I64 && lat_val[la] == 0) ||
               (sb == LAT_CONST_I64 && lat_val[lb] == 0)
            {
                sccp_lat_merge(ldst, LAT_CONST_I64, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
        }
        if op == MOP_OR && (ty == MT_I64 || ty == MT_PTR) {
            if (sa == LAT_CONST_I64 && lat_val[la] == -1) ||
               (sb == LAT_CONST_I64 && lat_val[lb] == -1)
            {
                sccp_lat_merge(ldst, LAT_CONST_I64, -1, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
        }
        if sa == LAT_TOP || sb == LAT_TOP { return }
        if sa != LAT_CONST_I64 || sb != LAT_CONST_I64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let va = lat_val[la]
        let vb = lat_val[lb]
        var rval: i64 = 0
        if op == MOP_ADD { rval = bits.add_wrap(va, vb) }
        else if op == MOP_SUB { rval = bits.sub_wrap(va, vb) }
        else if op == MOP_MUL { rval = bits.mul_wrap(va, vb) }
        else if op == MOP_SDIV {
            if vb == 0 || (va == INT64_MIN && vb == -1) || ty == MT_BOOL {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            rval = va / vb
        } else if op == MOP_SREM {
            if vb == 0 || (va == INT64_MIN && vb == -1) || ty == MT_BOOL {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            rval = va % vb
        } else if op == MOP_UDIV {
            if vb == 0 || ty == MT_BOOL {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            rval = bits.udiv(va, vb)
        } else if op == MOP_UREM {
            if vb == 0 || ty == MT_BOOL {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            rval = bits.urem(va, vb)
        } else if op == MOP_MULHI_U {
            if ty == MT_BOOL {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            rval = bits.mul_u128_hi(va, vb)
        } else if op == MOP_AND { rval = va & vb }
        else if op == MOP_OR { rval = va | vb }
        else if op == MOP_XOR { rval = va ^ vb }
        else if op == MOP_SHL { rval = va << (vb & 63) }
        else if op == MOP_LSHR { rval = bits.lshr(va, vb & 63) }
        else if op == MOP_ASHR { rval = va >> (vb & 63) }
        else if op == MOP_ROTL { rval = bits.rotl(va, vb & 63) }
        else if op == MOP_ROTR { rval = bits.rotr(va, vb & 63) }
        else if op == MOP_SADD_SAT { rval = math.saturating_add(va, vb) }
        else if op == MOP_SSUB_SAT { rval = math.saturating_sub(va, vb) }
        else if op >= MOP_SADD_OVF { rval = eval_signed_overflow(op, va, vb) }
        if ty == MT_BOOL { rval = rval & 1 }
        sccp_lat_merge(ldst, LAT_CONST_I64, rval, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    // Pure LEA with constant base (and optional constant index)
    if op == MOP_LEA && (ty == MT_I64 || ty == MT_PTR) {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa != LAT_CONST_I64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        var res = bits.add_wrap(lat_val[la], m.in_imm[iid])
        if m.in_b[iid] >= 0 {
            let lb = v2l.get_or(m.in_b[iid], -1)
            let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }
            if sb == LAT_TOP { return }
            if sb != LAT_CONST_I64 {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            res = bits.add_wrap(res, bits.mul_wrap(lat_val[lb], m.in_c[iid]))
        }
        sccp_lat_merge(ldst, LAT_CONST_I64, res, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    // Float binary ALU (`FADD`, `FSUB`, `FMUL`, `FDIV`, `FMIN`, `FMAX`)
    if (op >= MOP_FADD && op <= MOP_FDIV) || op == MOP_FMIN || op == MOP_FMAX {
        if ty != MT_F64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let la = v2l.get_or(m.in_a[iid], -1)
        let lb = v2l.get_or(m.in_b[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }
        if sa == LAT_TOP || sb == LAT_TOP { return }
        if sa != LAT_CONST_F64 || sb != LAT_CONST_F64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let fa = math.f64_from_bits(lat_val[la])
        let fb = math.f64_from_bits(lat_val[lb])
        var rf: f64 = 0.0
        if op == MOP_FADD { rf = fa + fb }
        else if op == MOP_FSUB { rf = fa - fb }
        else if op == MOP_FMUL { rf = fa * fb }
        else if op == MOP_FDIV { rf = fa / fb }
        // MINSD/MAXSD select the right operand on equal or unordered inputs.
        else if op == MOP_FMIN { rf = if fa < fb { fa } else { fb } }
        else if op == MOP_FMAX { rf = if fa > fb { fa } else { fb } }
        sccp_lat_merge(ldst, LAT_CONST_F64, math.f64_to_bits(rf), mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    // Float unary (`FNEG`, `FSQRT`, `FABS`, `FFLOOR`, `FCEIL`, `FROUND`, `FTRUNC`)
    if op == MOP_FNEG || op == MOP_FSQRT || op == MOP_FABS ||
       (op >= MOP_FFLOOR && op <= MOP_FTRUNC)
    {
        if ty != MT_F64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa != LAT_CONST_F64 {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
            return
        }
        let va = lat_val[la]
        var rbits: i64 = va
        if op == MOP_FNEG {
            rbits = va ^ INT64_MIN
        } else if op == MOP_FABS {
            rbits = va & 0x7FFFFFFFFFFFFFFF
        } else if op == MOP_FSQRT {
            rbits = math.f64_to_bits(math.sqrt(math.f64_from_bits(va)))
        } else {
            let fa = math.f64_from_bits(va)
            if (va & 0x7FF0000000000000) == 0x7FF0000000000000 {
                sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
            // Values at or above 2^52 in magnitude already have no fractional bits.
            var rounded = fa
            if math.fabs(fa) < 4503599627370496.0 { rounded = (fa as i64) as f64 }
            if op == MOP_FFLOOR { rounded = math.floor(fa) }
            else if op == MOP_FCEIL { rounded = math.ceil(fa) }
            else if op == MOP_FROUND {
                let frac = math.fabs(fa - rounded)
                if frac == 0.5 {
                    // Keep the target's tie-breaking mode.
                    sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
                    return
                }
                if frac > 0.5 {
                    rounded = if fa < 0.0 { rounded - 1.0 } else { rounded + 1.0 }
                }
            }
            rbits = math.f64_to_bits(rounded)
            if rounded == 0.0 { rbits = va & INT64_MIN }
        }
        sccp_lat_merge(ldst, LAT_CONST_F64, rbits, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    if op == MOP_FFMA && ty == MT_F64 {
        let la = v2l.get_or(m.in_a[iid], -1)
        let lb = v2l.get_or(m.in_b[iid], -1)
        let lc = v2l.get_or(m.in_c[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }
        let sc = if lc >= 0 { lat_st[lc] } else { LAT_OVERDEF }
        if sa == LAT_TOP || sb == LAT_TOP || sc == LAT_TOP { return }
        if sa == LAT_CONST_F64 && sb == LAT_CONST_F64 && sc == LAT_CONST_F64 {
            let r = math.fma(math.f64_from_bits(lat_val[la]),
                             math.f64_from_bits(lat_val[lb]),
                             math.f64_from_bits(lat_val[lc]))
            sccp_lat_merge(ldst, LAT_CONST_F64, math.f64_to_bits(r), mut lat_st, mut lat_val, mut ssa_wl)
        } else {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }

    if op == MOP_FCMP {
        let a = m.in_a[iid]
        if a >= 0 && m.vreg_ty[a] == MT_F64 {
            let la = v2l.get_or(a, -1)
            let lb = v2l.get_or(m.in_b[iid], -1)
            let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
            let sb = if lb >= 0 { lat_st[lb] } else { LAT_OVERDEF }
            if sa == LAT_TOP || sb == LAT_TOP { return }
            if sa == LAT_CONST_F64 && sb == LAT_CONST_F64 {
                let cv = eval_fcmp_const(m.in_sub[iid], lat_val[la], lat_val[lb])
                sccp_lat_merge(ldst, LAT_CONST_I64, cv, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
        }
        sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }

    // Float <-> Int / Bits casts
    if op == MOP_I64_TO_F64 {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_I64 {
            let fb = math.f64_to_bits(lat_val[la] as f64)
            sccp_lat_merge(ldst, LAT_CONST_F64, fb, mut lat_st, mut lat_val, mut ssa_wl)
        } else {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }
    if op == MOP_F64_TO_I64 {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_F64 {
            let fa = math.f64_from_bits(lat_val[la])
            if fa == fa && fa >= -9223372036854775808.0 && fa < 9223372036854775808.0 {
                sccp_lat_merge(ldst, LAT_CONST_I64, fa as i64, mut lat_st, mut lat_val, mut ssa_wl)
                return
            }
        }
        sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        return
    }
    if op == MOP_F64_TO_BITS {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_F64 {
            sccp_lat_merge(ldst, LAT_CONST_I64, lat_val[la], mut lat_st, mut lat_val, mut ssa_wl)
        } else {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }
    if op == MOP_BITS_TO_F64 {
        let la = v2l.get_or(m.in_a[iid], -1)
        let sa = if la >= 0 { lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_I64 {
            sccp_lat_merge(ldst, LAT_CONST_F64, lat_val[la], mut lat_st, mut lat_val, mut ssa_wl)
        } else {
            sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
        }
        return
    }

    // All other value-producing instructions (ARG, ALLOCA, LOAD, CALL, etc.) are OVERDEF
    sccp_lat_merge(ldst, LAT_OVERDEF, 0, mut lat_st, mut lat_val, mut ssa_wl)
}

fn sccp_visit_term(
    m: MirMod,
    cfg: MirCfg,
    r: i64,
    term: i64,
    v2l: HashMap,
    lat_st: Vec[i64],
    lat_val: Vec[i64],
    mut edge_exec: Vec[i64],
    mut cfg_wl: Vec[i64],
    mut res_pair: Vec[i64]
) {
    let op = m.in_op[term]
    if op == MOP_JMP {
        let tgt = m.in_imm[term]
        if tgt >= 0 {
            let tr = cfg.bb_to_rpo.get_or(tgt, -1)
            if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
        }
        return
    }
    if op == MOP_BR {
        let tbb = m.in_b[term]
        let fbb = m.in_c[term]
        let tr = cfg.bb_to_rpo.get_or(tbb, -1)
        let fr = cfg.bb_to_rpo.get_or(fbb, -1)
        if tbb == fbb {
            if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
            return
        }
        let lc = v2l.get_or(m.in_a[term], -1)
        let sc = if lc >= 0 { lat_st[lc] } else { LAT_OVERDEF }
        if sc == LAT_TOP { return }
        if sc == LAT_CONST_I64 {
            if lat_val[lc] != 0 {
                if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
            } else {
                if fr >= 0 { sccp_mark_edge(cfg, r, fr, mut edge_exec, mut cfg_wl) }
            }
            return
        }
        if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
        if fr >= 0 { sccp_mark_edge(cfg, r, fr, mut edge_exec, mut cfg_wl) }
        return
    }
    if op == MOP_BR_ICMP {
        let tbb = mir_unpack_true_bb(m.in_imm[term])
        let fbb = mir_unpack_false_bb(m.in_imm[term])
        let tr = cfg.bb_to_rpo.get_or(tbb, -1)
        let fr = cfg.bb_to_rpo.get_or(fbb, -1)
        if tbb == fbb {
            if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
            return
        }
        sccp_eval_icmp(m, v2l, lat_st, lat_val, m.in_sub[term], m.in_a[term], m.in_b[term], mut res_pair)
        if res_pair[0] == LAT_TOP { return }
        if res_pair[0] == LAT_CONST_I64 {
            if res_pair[1] != 0 {
                if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
            } else {
                if fr >= 0 { sccp_mark_edge(cfg, r, fr, mut edge_exec, mut cfg_wl) }
            }
            return
        }
        if tr >= 0 { sccp_mark_edge(cfg, r, tr, mut edge_exec, mut cfg_wl) }
        if fr >= 0 { sccp_mark_edge(cfg, r, fr, mut edge_exec, mut cfg_wl) }
    }
}

/// Wegman-Zadeck Sparse Conditional Constant Propagation & dead-branch folding.
/// Returns the number of folded instructions, branches, and dead blocks eliminated.
pub fn opt_sccp(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return 0 }

    // 1. Index local vregs and build compact CSR def-use chains in reachable blocks
    var v2l = HashMap.with_capacity(64)
    var l2v = Vec[i64].with_capacity(64)
    var use_pair_lv = Vec[i64].with_capacity(128)
    var use_pair_iid = Vec[i64].with_capacity(128)
    var use_pair_r = Vec[i64].with_capacity(128)

    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let dst = m.in_dst[iid]
            if dst >= 0 {
                let _ = sccp_vreg_id(mut v2l, mut l2v, dst)
            }
            let op = m.in_op[iid]
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                let lv = sccp_vreg_id(mut v2l, mut l2v, m.in_a[iid])
                use_pair_lv.push(lv); use_pair_iid.push(iid); use_pair_r.push(r)
            }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                let lv = sccp_vreg_id(mut v2l, mut l2v, m.in_b[iid])
                use_pair_lv.push(lv); use_pair_iid.push(iid); use_pair_r.push(r)
            }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                let lv = sccp_vreg_id(mut v2l, mut l2v, m.in_c[iid])
                use_pair_lv.push(lv); use_pair_iid.push(iid); use_pair_r.push(r)
            }
            if (mask & 8) != 0 {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var k: i64 = 0
                if op == MOP_PHI {
                    while k < ln {
                        if m.aux_b[st + k] >= 0 {
                            let lv = sccp_vreg_id(mut v2l, mut l2v, m.aux_b[st + k])
                            use_pair_lv.push(lv); use_pair_iid.push(iid); use_pair_r.push(r)
                        }
                        k += 1
                    }
                } else {
                    while k < ln {
                        if m.aux_a[st + k] >= 0 {
                            let lv = sccp_vreg_id(mut v2l, mut l2v, m.aux_a[st + k])
                            use_pair_lv.push(lv); use_pair_iid.push(iid); use_pair_r.push(r)
                        }
                        k += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let nv = l2v.len()
    let nu = use_pair_lv.len()
    var use_cnt = Vec[i64].zeroed(nv)
    var ui: i64 = 0
    while ui < nu {
        let lv = use_pair_lv[ui]
        use_cnt[lv] = use_cnt[lv] + 1
        ui += 1
    }
    var use_start = Vec[i64].zeroed(nv)
    var off: i64 = 0
    var lv_i: i64 = 0
    while lv_i < nv {
        use_start[lv_i] = off
        off += use_cnt[lv_i]
        lv_i += 1
    }
    var use_cur = Vec[i64].zeroed(nv)
    var use_iids = Vec[i64].zeroed(nu)
    var use_rs = Vec[i64].zeroed(nu)
    ui = 0
    while ui < nu {
        let lv = use_pair_lv[ui]
        let pos = use_start[lv] + use_cur[lv]
        use_iids[pos] = use_pair_iid[ui]
        use_rs[pos] = use_pair_r[ui]
        use_cur[lv] = use_cur[lv] + 1
        ui += 1
    }

    // 2. Initialize lattice, executable blocks/edges, and worklists
    var lat_st = Vec[i64].zeroed(nv)
    var lat_val = Vec[i64].zeroed(nv)
    var bb_exec = Vec[i64].zeroed(n_rpo)
    var edge_exec = Vec[i64].zeroed(cfg.succs.len())
    var cfg_wl = Vec[i64].with_capacity(n_rpo * 2)
    var ssa_wl = Vec[i64].with_capacity(nv * 2)
    var res_pair = Vec[i64].zeroed(2)

    // Seed entry block (r = 0)
    bb_exec[0] = 1
    var entry_iid = m.bb_first[cfg.rpo[0]]
    while entry_iid >= 0 {
        if mir_is_terminator(m.in_op[entry_iid]) {
            sccp_visit_term(m, cfg, 0, entry_iid, v2l, lat_st, lat_val, mut edge_exec, mut cfg_wl, mut res_pair)
        } else {
            sccp_eval_inst(m, cfg, 0, entry_iid, v2l, edge_exec, mut lat_st, mut lat_val, mut ssa_wl, mut res_pair)
        }
        entry_iid = m.in_next[entry_iid]
    }

    // 3. Worklist fixed-point propagation
    while cfg_wl.len() > 0 || ssa_wl.len() > 0 {
        while cfg_wl.len() > 0 {
            let e = cfg_wl.pop()
            let dst_r = cfg.succs[e]
            let dst_bb = cfg.rpo[dst_r]
            if bb_exec[dst_r] == 0 {
                bb_exec[dst_r] = 1
                var iid = m.bb_first[dst_bb]
                while iid >= 0 {
                    if mir_is_terminator(m.in_op[iid]) {
                        sccp_visit_term(m, cfg, dst_r, iid, v2l, lat_st, lat_val, mut edge_exec, mut cfg_wl, mut res_pair)
                    } else {
                        sccp_eval_inst(m, cfg, dst_r, iid, v2l, edge_exec, mut lat_st, mut lat_val, mut ssa_wl, mut res_pair)
                    }
                    iid = m.in_next[iid]
                }
            } else {
                // Block already visited: re-evaluate its leading PHIs with the new incoming edge
                var iid = m.bb_first[dst_bb]
                while iid >= 0 && m.in_op[iid] == MOP_PHI {
                    sccp_eval_inst(m, cfg, dst_r, iid, v2l, edge_exec, mut lat_st, mut lat_val, mut ssa_wl, mut res_pair)
                    iid = m.in_next[iid]
                }
            }
        }

        while ssa_wl.len() > 0 {
            let lv = ssa_wl.pop()
            let ust = use_start[lv]
            let uln = use_cnt[lv]
            var k: i64 = 0
            while k < uln {
                let ur = use_rs[ust + k]
                if bb_exec[ur] != 0 {
                    let uiid = use_iids[ust + k]
                    if mir_is_terminator(m.in_op[uiid]) {
                        sccp_visit_term(m, cfg, ur, uiid, v2l, lat_st, lat_val, mut edge_exec, mut cfg_wl, mut res_pair)
                    } else {
                        sccp_eval_inst(m, cfg, ur, uiid, v2l, edge_exec, mut lat_st, mut lat_val, mut ssa_wl, mut res_pair)
                    }
                }
                k += 1
            }
        }
    }

    // 4. Materialize constants and fold constant branches
    var changes: i64 = 0
    var cfg_changed = false
    r = 0
    while r < n_rpo {
        if bb_exec[r] != 0 {
            let bb = cfg.rpo[r]
            let first_non_phi = mir_first_non_phi(m, bb)
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                if dst >= 0 && op != MOP_CONST_I64 && op != MOP_CONST_F64 {
                    let ldst = v2l.get_or(dst, -1)
                    if ldst >= 0 {
                        let st = lat_st[ldst]
                        if st == LAT_CONST_I64 || st == LAT_CONST_F64 {
                            let new_op = if st == LAT_CONST_I64 { MOP_CONST_I64 } else { MOP_CONST_F64 }
                            m.in_op[iid] = new_op
                            m.in_sub[iid] = 0
                            m.in_a[iid] = -1
                            m.in_b[iid] = -1
                            m.in_c[iid] = -1
                            m.in_imm[iid] = lat_val[ldst]
                            m.in_aux_len[iid] = 0
                            if op == MOP_PHI && first_non_phi >= 0 {
                                mir_move_inst_before(mut m, iid, first_non_phi)
                            }
                            changes += 1
                        }
                    }
                }
                iid = nxt
            }

            // Fold constant branch terminators
            let term = m.bb_last[bb]
            let top = m.in_op[term]
            if top == MOP_BR {
                let tbb = m.in_b[term]
                let fbb = m.in_c[term]
                if tbb == fbb {
                    mir_set_term_jmp(mut m, term, tbb)
                    changes += 1
                    cfg_changed = true
                } else {
                    let lc = v2l.get_or(m.in_a[term], -1)
                    if lc >= 0 && lat_st[lc] == LAT_CONST_I64 {
                        let tgt = if lat_val[lc] != 0 { tbb } else { fbb }
                        mir_set_term_jmp(mut m, term, tgt)
                        changes += 1
                        cfg_changed = true
                    }
                }
            } else if top == MOP_BR_ICMP {
                let tbb = mir_unpack_true_bb(m.in_imm[term])
                let fbb = mir_unpack_false_bb(m.in_imm[term])
                if tbb == fbb {
                    mir_set_term_jmp(mut m, term, tbb)
                    changes += 1
                    cfg_changed = true
                } else {
                    sccp_eval_icmp(m, v2l, lat_st, lat_val, m.in_sub[term], m.in_a[term], m.in_b[term], mut res_pair)
                    if res_pair[0] == LAT_CONST_I64 {
                        let tgt = if res_pair[1] != 0 { tbb } else { fbb }
                        mir_set_term_jmp(mut m, term, tgt)
                        changes += 1
                        cfg_changed = true
                    }
                }
            }
        }
        r += 1
    }

    // 5. Mark non-executable blocks dead & prune dead PHI edges
    let entry = m.fn_entry_bb[fid]
    var cur_bb = m.fn_bb_first[fid]
    while cur_bb >= 0 {
        if m.bb_dead[cur_bb] == 0 && cur_bb != entry {
            let cr = cfg.bb_to_rpo.get_or(cur_bb, -1)
            if cr < 0 || bb_exec[cr] == 0 {
                mir_mark_bb_dead(mut m, cur_bb)
                changes += 1
                cfg_changed = true
            }
        }
        cur_bb = m.bb_fn_next[cur_bb]
    }

    if cfg_changed {
        let _ = mir_prune_dead_phi_edges(mut m, fid)
    }

    changes
}

// ===========================================================================
// 5. Pass 4: Algebraic Simplification, Strength Reduction & Combining
//    (`opt_instcombine`)
// ===========================================================================

fn ic_emit_const_i64_before(mut m: MirMod, before_iid: i64, ty: i64, val: i64) -> i64 {
    let cv = mir_new_vreg(mut m, ty)
    let _ = mir_emit_before(mut m, before_iid, MOP_CONST_I64, ty, 0, cv, -1, -1, -1, val)
    cv
}

fn ic_to_copy(mut m: MirMod, iid: i64, src: i64) {
    m.in_op[iid] = MOP_COPY
    m.in_sub[iid] = 0
    m.in_a[iid] = src
    m.in_b[iid] = -1
    m.in_c[iid] = -1
    m.in_imm[iid] = 0
}

fn ic_to_const_i64(mut m: MirMod, iid: i64, val: i64) {
    m.in_op[iid] = MOP_CONST_I64
    m.in_sub[iid] = 0
    m.in_a[iid] = -1
    m.in_b[iid] = -1
    m.in_c[iid] = -1
    m.in_imm[iid] = val
}

// Matches `v` as a scaled index (`SHL(idx, 0..3)` or `MUL(idx, 1/2/4/8)`).
// Returns scale (1, 2, 4, 8) and writes `idx` into `out_idx[0]`, or returns 0.
fn ic_match_scaled_idx(m: MirMod, v: i64, mut out_idx: Vec[i64]) -> i64 {
    if v < 0 || v >= m.vreg_def.len() { return 0 }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return 0 }
    let dty = m.in_ty[d]
    if dty != MT_I64 && dty != MT_PTR { return 0 }
    let op = m.in_op[d]
    if op == MOP_SHL && mir_is_const_i64(m, m.in_b[d]) {
        let sh = mir_const_i64_val(m, m.in_b[d])
        if sh >= 0 && sh <= 3 {
            out_idx[0] = m.in_a[d]
            return 1 << sh
        }
    }
    if op == MOP_MUL && mir_is_const_i64(m, m.in_b[d]) {
        let sc = mir_const_i64_val(m, m.in_b[d])
        if sc == 1 || sc == 2 || sc == 4 || sc == 8 {
            out_idx[0] = m.in_a[d]
            return sc
        }
    }
    0
}

/// Performs algebraic simplification, strength reduction (`shl`, `lea`, `lshr`, `and`),
/// constant reassociation, addressing-mode fusion (`LOAD`/`STORE` -> `LOAD_IDX`/
/// `STORE_IDX`/`LEA`), and compare+branch fusion (`ICMP`+`BR` -> `BR_ICMP`).
/// Returns the number of rewrites performed.
pub fn opt_instcombine(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_changes: i64 = 0
    var out_idx = Vec[i64].zeroed(1)

    var round: i64 = 0
    while round < 4 {
        round += 1
        var round_changes: i64 = 0
        var made_copy = false
        var cfg_changed = false

        let rpo = mir_fn_bbs(m, fid)
        var ri: i64 = 0
        while ri < rpo.len() {
            let bb = rpo[ri]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]
                let ty = m.in_ty[iid]

                // 1. Canonicalize commutative ops so constant is on RHS (`b`)
                if op == MOP_ADD || op == MOP_MUL || op == MOP_AND ||
                   op == MOP_OR || op == MOP_XOR
                {
                    if mir_is_const_i64(m, m.in_a[iid]) && !mir_is_const_i64(m, m.in_b[iid]) {
                        let tmp = m.in_a[iid]
                        m.in_a[iid] = m.in_b[iid]
                        m.in_b[iid] = tmp
                    }
                } else if op == MOP_ICMP || op == MOP_BR_ICMP {
                    if mir_is_const_i64(m, m.in_a[iid]) && !mir_is_const_i64(m, m.in_b[iid]) {
                        let tmp = m.in_a[iid]
                        m.in_a[iid] = m.in_b[iid]
                        m.in_b[iid] = tmp
                        m.in_sub[iid] = mir_cc_swap(m.in_sub[iid])
                    }
                }

                let a = m.in_a[iid]
                let b = m.in_b[iid]
                let is_i64_like = ty == MT_I64 || ty == MT_PTR

                // 2. Algebraic identities, strength reduction & constant reassociation
                if op == MOP_ADD {
                    if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_ADD && mir_is_const_i64(m, m.in_b[da]) {
                                // (x + c1) + c2 -> x + (c1 + c2)
                                let x = m.in_a[da]
                                let csum = bits.add_wrap(mir_const_i64_val(m, m.in_b[da]), cb)
                                if csum == 0 {
                                    ic_to_copy(mut m, iid, x)
                                    made_copy = true
                                } else {
                                    let cv = ic_emit_const_i64_before(mut m, iid, ty, csum)
                                    m.in_a[iid] = x
                                    m.in_b[iid] = cv
                                }
                                round_changes += 1
                            } else if m.in_dead[da] == 0 && m.in_op[da] == MOP_SUB && mir_is_const_i64(m, m.in_b[da]) {
                                // (x - c1) + c2 -> x + (c2 - c1)
                                let x = m.in_a[da]
                                let cdiff = bits.sub_wrap(cb, mir_const_i64_val(m, m.in_b[da]))
                                if cdiff == 0 {
                                    ic_to_copy(mut m, iid, x)
                                    made_copy = true
                                } else {
                                    let cv = ic_emit_const_i64_before(mut m, iid, ty, cdiff)
                                    m.in_a[iid] = x
                                    m.in_b[iid] = cv
                                }
                                round_changes += 1
                            } else if m.in_dead[da] == 0 && m.in_op[da] == MOP_LEA {
                                // LEA(base, idx, sc, d) + c -> LEA(base, idx, sc, d + c)
                                let new_disp = bits.add_wrap(m.in_imm[da], cb)
                                if mir_is_disp32(new_disp) {
                                    m.in_op[iid] = MOP_LEA
                                    m.in_sub[iid] = 0
                                    m.in_a[iid] = m.in_a[da]
                                    m.in_b[iid] = m.in_b[da]
                                    m.in_c[iid] = m.in_c[da]
                                    m.in_imm[iid] = new_disp
                                    round_changes += 1
                                }
                            }
                        }
                    } else if is_i64_like {
                        // ADD(base, SHL(idx, 0..3)) -> LEA(base, idx, 1<<s, 0)
                        let sc_b = ic_match_scaled_idx(m, b, mut out_idx)
                        if sc_b > 0 {
                            m.in_op[iid] = MOP_LEA
                            m.in_sub[iid] = 0
                            m.in_a[iid] = a
                            m.in_b[iid] = out_idx[0]
                            m.in_c[iid] = sc_b
                            m.in_imm[iid] = 0
                            round_changes += 1
                        } else {
                            let sc_a = ic_match_scaled_idx(m, a, mut out_idx)
                            if sc_a > 0 {
                                m.in_op[iid] = MOP_LEA
                                m.in_sub[iid] = 0
                                m.in_a[iid] = b
                                m.in_b[iid] = out_idx[0]
                                m.in_c[iid] = sc_a
                                m.in_imm[iid] = 0
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_SUB {
                    if a == b {
                        ic_to_const_i64(mut m, iid, 0)
                        round_changes += 1
                    } else if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_ADD && mir_is_const_i64(m, m.in_b[da]) {
                                // (x + c1) - c2 -> x + (c1 - c2)
                                let x = m.in_a[da]
                                let cdiff = bits.sub_wrap(mir_const_i64_val(m, m.in_b[da]), cb)
                                if cdiff == 0 {
                                    ic_to_copy(mut m, iid, x)
                                    made_copy = true
                                } else {
                                    let cv = ic_emit_const_i64_before(mut m, iid, ty, cdiff)
                                    m.in_op[iid] = MOP_ADD
                                    m.in_a[iid] = x
                                    m.in_b[iid] = cv
                                }
                                round_changes += 1
                            } else if m.in_dead[da] == 0 && m.in_op[da] == MOP_SUB && mir_is_const_i64(m, m.in_b[da]) {
                                // (x - c1) - c2 -> x - (c1 + c2)
                                let x = m.in_a[da]
                                let csum = bits.add_wrap(mir_const_i64_val(m, m.in_b[da]), cb)
                                if csum == 0 {
                                    ic_to_copy(mut m, iid, x)
                                    made_copy = true
                                } else {
                                    let cv = ic_emit_const_i64_before(mut m, iid, ty, csum)
                                    m.in_a[iid] = x
                                    m.in_b[iid] = cv
                                }
                                round_changes += 1
                            }
                        }
                    } else if mir_is_const_i64(m, a) && mir_const_i64_val(m, a) == 0 {
                        m.in_op[iid] = MOP_NEG
                        m.in_a[iid] = b
                        m.in_b[iid] = -1
                        round_changes += 1
                    }
                } else if op == MOP_MUL {
                    if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_const_i64(mut m, iid, 0)
                            round_changes += 1
                        } else if cb == 1 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if cb == -1 && is_i64_like {
                            m.in_op[iid] = MOP_NEG
                            m.in_a[iid] = a
                            m.in_b[iid] = -1
                            round_changes += 1
                        } else if is_i64_like && mir_is_pow2_u64(cb) {
                            // x * 2^k -> shl x, k
                            let k = bits.ctz(cb)
                            let kv = ic_emit_const_i64_before(mut m, iid, MT_I64, k)
                            m.in_op[iid] = MOP_SHL
                            m.in_a[iid] = a
                            m.in_b[iid] = kv
                            round_changes += 1
                        } else if is_i64_like && (cb == 3 || cb == 5 || cb == 9) {
                            // x * 3/5/9 -> LEA(x, x, 2/4/8, 0)
                            m.in_op[iid] = MOP_LEA
                            m.in_sub[iid] = 0
                            m.in_a[iid] = a
                            m.in_b[iid] = a
                            m.in_c[iid] = cb - 1
                            m.in_imm[iid] = 0
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_MUL && mir_is_const_i64(m, m.in_b[da]) {
                                let x = m.in_a[da]
                                let cprod = bits.mul_wrap(mir_const_i64_val(m, m.in_b[da]), cb)
                                let cv = ic_emit_const_i64_before(mut m, iid, ty, cprod)
                                m.in_a[iid] = x
                                m.in_b[iid] = cv
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_SDIV {
                    if mir_is_const_i64(m, b) && mir_const_i64_val(m, b) == 1 {
                        ic_to_copy(mut m, iid, a)
                        made_copy = true
                        round_changes += 1
                    }
                } else if op == MOP_SREM {
                    if mir_is_const_i64(m, b) && mir_const_i64_val(m, b) == 1 {
                        ic_to_const_i64(mut m, iid, 0)
                        round_changes += 1
                    }
                } else if op == MOP_UDIV {
                    if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 1 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if is_i64_like && mir_is_pow2_u64(cb) {
                            let k = bits.ctz(cb)
                            let kv = ic_emit_const_i64_before(mut m, iid, MT_I64, k)
                            m.in_op[iid] = MOP_LSHR
                            m.in_a[iid] = a
                            m.in_b[iid] = kv
                            round_changes += 1
                        }
                    }
                } else if op == MOP_UREM {
                    if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 1 {
                            ic_to_const_i64(mut m, iid, 0)
                            round_changes += 1
                        } else if is_i64_like && mir_is_pow2_u64(cb) {
                            let mv = ic_emit_const_i64_before(mut m, iid, ty, bits.sub_wrap(cb, 1))
                            m.in_op[iid] = MOP_AND
                            m.in_a[iid] = a
                            m.in_b[iid] = mv
                            round_changes += 1
                        }
                    }
                } else if op == MOP_AND {
                    if a == b {
                        ic_to_copy(mut m, iid, a)
                        made_copy = true
                        round_changes += 1
                    } else if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_const_i64(mut m, iid, 0)
                            round_changes += 1
                        } else if cb == -1 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_AND && mir_is_const_i64(m, m.in_b[da]) {
                                let x = m.in_a[da]
                                let cv = ic_emit_const_i64_before(mut m, iid, ty, mir_const_i64_val(m, m.in_b[da]) & cb)
                                m.in_a[iid] = x
                                m.in_b[iid] = cv
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_OR {
                    if a == b {
                        ic_to_copy(mut m, iid, a)
                        made_copy = true
                        round_changes += 1
                    } else if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if cb == -1 && is_i64_like {
                            ic_to_const_i64(mut m, iid, -1)
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_OR && mir_is_const_i64(m, m.in_b[da]) {
                                let x = m.in_a[da]
                                let cv = ic_emit_const_i64_before(mut m, iid, ty, mir_const_i64_val(m, m.in_b[da]) | cb)
                                m.in_a[iid] = x
                                m.in_b[iid] = cv
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_XOR {
                    if a == b {
                        ic_to_const_i64(mut m, iid, 0)
                        round_changes += 1
                    } else if mir_is_const_i64(m, b) {
                        let cb = mir_const_i64_val(m, b)
                        if cb == 0 {
                            ic_to_copy(mut m, iid, a)
                            made_copy = true
                            round_changes += 1
                        } else if is_i64_like && a >= 0 && m.vreg_def[a] >= 0 {
                            let da = m.vreg_def[a]
                            if m.in_dead[da] == 0 && m.in_op[da] == MOP_XOR && mir_is_const_i64(m, m.in_b[da]) {
                                let x = m.in_a[da]
                                let cx = mir_const_i64_val(m, m.in_b[da]) ^ cb
                                if cx == 0 {
                                    ic_to_copy(mut m, iid, x)
                                    made_copy = true
                                } else {
                                    let cv = ic_emit_const_i64_before(mut m, iid, ty, cx)
                                    m.in_a[iid] = x
                                    m.in_b[iid] = cv
                                }
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_SHL || op == MOP_LSHR || op == MOP_ASHR {
                    if mir_is_const_i64(m, b) && (mir_const_i64_val(m, b) & 63) == 0 {
                        ic_to_copy(mut m, iid, a)
                        made_copy = true
                        round_changes += 1
                    } else if mir_is_const_i64(m, a) && mir_const_i64_val(m, a) == 0 {
                        ic_to_const_i64(mut m, iid, 0)
                        round_changes += 1
                    }
                } else if op == MOP_NOT {
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_NOT {
                            ic_to_copy(mut m, iid, m.in_a[da])
                            made_copy = true
                            round_changes += 1
                        }
                    }
                } else if op == MOP_NEG {
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_NEG {
                            ic_to_copy(mut m, iid, m.in_a[da])
                            made_copy = true
                            round_changes += 1
                        }
                    }
                } else if op == MOP_FNEG {
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_FNEG {
                            ic_to_copy(mut m, iid, m.in_a[da])
                            made_copy = true
                            round_changes += 1
                        }
                    }
                } else if op == MOP_SELECT {
                    let c = m.in_c[iid]
                    if b == c {
                        ic_to_copy(mut m, iid, b)
                        made_copy = true
                        round_changes += 1
                    } else if mir_is_const_i64(m, a) {
                        let pick = if mir_const_i64_val(m, a) != 0 { b } else { c }
                        ic_to_copy(mut m, iid, pick)
                        made_copy = true
                        round_changes += 1
                    }
                } else if op == MOP_ICMP {
                    if a == b {
                        ic_to_const_i64(mut m, iid, eval_icmp_same(m.in_sub[iid]))
                        round_changes += 1
                    } else if mir_is_const_i64(m, b) && mir_const_i64_val(m, b) == 0 &&
                              a >= 0 && m.vreg_def[a] >= 0
                    {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_ICMP {
                            let cc = m.in_sub[iid]
                            if cc == CC_EQ {
                                m.in_sub[iid] = mir_cc_invert(m.in_sub[da])
                                m.in_a[iid] = m.in_a[da]
                                m.in_b[iid] = m.in_b[da]
                                round_changes += 1
                            } else if cc == CC_NE {
                                ic_to_copy(mut m, iid, a)
                                made_copy = true
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_LOAD {
                    // Addressing-mode fusion for MOP_LOAD
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 {
                            let dop = m.in_op[da]
                            let disp = m.in_imm[iid]
                            if dop == MOP_ADD {
                                let da_a = m.in_a[da]
                                let da_b = m.in_b[da]
                                if mir_is_const_i64(m, da_b) {
                                    let nd = bits.add_wrap(disp, mir_const_i64_val(m, da_b))
                                    if mir_is_disp32(nd) {
                                        m.in_a[iid] = da_a
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                } else if mir_is_const_i64(m, da_a) {
                                    let nd = bits.add_wrap(disp, mir_const_i64_val(m, da_a))
                                    if mir_is_disp32(nd) {
                                        m.in_a[iid] = da_b
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                } else {
                                    let sc_b = ic_match_scaled_idx(m, da_b, mut out_idx)
                                    if sc_b > 0 {
                                        m.in_op[iid] = MOP_LOAD_IDX
                                        m.in_a[iid] = da_a
                                        m.in_b[iid] = out_idx[0]
                                        m.in_c[iid] = sc_b
                                        round_changes += 1
                                    } else {
                                        let sc_a = ic_match_scaled_idx(m, da_a, mut out_idx)
                                        if sc_a > 0 {
                                            m.in_op[iid] = MOP_LOAD_IDX
                                            m.in_a[iid] = da_b
                                            m.in_b[iid] = out_idx[0]
                                            m.in_c[iid] = sc_a
                                            round_changes += 1
                                        }
                                    }
                                }
                            } else if dop == MOP_SUB && mir_is_const_i64(m, m.in_b[da]) {
                                let nd = bits.sub_wrap(disp, mir_const_i64_val(m, m.in_b[da]))
                                if mir_is_disp32(nd) {
                                    m.in_a[iid] = m.in_a[da]
                                    m.in_imm[iid] = nd
                                    round_changes += 1
                                }
                            } else if dop == MOP_LEA {
                                let nd = bits.add_wrap(disp, m.in_imm[da])
                                if mir_is_disp32(nd) {
                                    if m.in_b[da] >= 0 {
                                        m.in_op[iid] = MOP_LOAD_IDX
                                        m.in_a[iid] = m.in_a[da]
                                        m.in_b[iid] = m.in_b[da]
                                        m.in_c[iid] = m.in_c[da]
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    } else {
                                        m.in_a[iid] = m.in_a[da]
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                }
                            }
                        }
                    }
                } else if op == MOP_LOAD_IDX {
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_ADD && mir_is_const_i64(m, m.in_b[da]) {
                            let nd = bits.add_wrap(m.in_imm[iid], mir_const_i64_val(m, m.in_b[da]))
                            if mir_is_disp32(nd) {
                                m.in_a[iid] = m.in_a[da]
                                m.in_imm[iid] = nd
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_STORE {
                    // Addressing-mode fusion for MOP_STORE
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 {
                            let dop = m.in_op[da]
                            let disp = m.in_imm[iid]
                            let mw = m.in_sub[iid]
                            let val_v = m.in_b[iid]
                            if dop == MOP_ADD {
                                let da_a = m.in_a[da]
                                let da_b = m.in_b[da]
                                if mir_is_const_i64(m, da_b) {
                                    let nd = bits.add_wrap(disp, mir_const_i64_val(m, da_b))
                                    if mir_is_disp32(nd) {
                                        m.in_a[iid] = da_a
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                } else if mir_is_const_i64(m, da_a) {
                                    let nd = bits.add_wrap(disp, mir_const_i64_val(m, da_a))
                                    if mir_is_disp32(nd) {
                                        m.in_a[iid] = da_b
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                } else {
                                    let sc_b = ic_match_scaled_idx(m, da_b, mut out_idx)
                                    if sc_b > 0 {
                                        m.in_op[iid] = MOP_STORE_IDX
                                        m.in_a[iid] = da_a
                                        m.in_b[iid] = out_idx[0]
                                        m.in_c[iid] = val_v
                                        m.in_sub[iid] = mir_pack_store_idx_sub(mw, sc_b)
                                        round_changes += 1
                                    } else {
                                        let sc_a = ic_match_scaled_idx(m, da_a, mut out_idx)
                                        if sc_a > 0 {
                                            m.in_op[iid] = MOP_STORE_IDX
                                            m.in_a[iid] = da_b
                                            m.in_b[iid] = out_idx[0]
                                            m.in_c[iid] = val_v
                                            m.in_sub[iid] = mir_pack_store_idx_sub(mw, sc_a)
                                            round_changes += 1
                                        }
                                    }
                                }
                            } else if dop == MOP_SUB && mir_is_const_i64(m, m.in_b[da]) {
                                let nd = bits.sub_wrap(disp, mir_const_i64_val(m, m.in_b[da]))
                                if mir_is_disp32(nd) {
                                    m.in_a[iid] = m.in_a[da]
                                    m.in_imm[iid] = nd
                                    round_changes += 1
                                }
                            } else if dop == MOP_LEA {
                                let nd = bits.add_wrap(disp, m.in_imm[da])
                                if mir_is_disp32(nd) {
                                    if m.in_b[da] >= 0 {
                                        m.in_op[iid] = MOP_STORE_IDX
                                        m.in_a[iid] = m.in_a[da]
                                        m.in_b[iid] = m.in_b[da]
                                        m.in_c[iid] = val_v
                                        m.in_sub[iid] = mir_pack_store_idx_sub(mw, m.in_c[da])
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    } else {
                                        m.in_a[iid] = m.in_a[da]
                                        m.in_imm[iid] = nd
                                        round_changes += 1
                                    }
                                }
                            }
                        }
                    }
                } else if op == MOP_STORE_IDX {
                    if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_ADD && mir_is_const_i64(m, m.in_b[da]) {
                            let nd = bits.add_wrap(m.in_imm[iid], mir_const_i64_val(m, m.in_b[da]))
                            if mir_is_disp32(nd) {
                                m.in_a[iid] = m.in_a[da]
                                m.in_imm[iid] = nd
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_BR {
                    // Compare + Branch fusion: ICMP + BR -> BR_ICMP
                    let tbb = m.in_b[iid]
                    let fbb = m.in_c[iid]
                    if tbb == fbb {
                        mir_set_term_jmp(mut m, iid, tbb)
                        cfg_changed = true
                        round_changes += 1
                    } else if a >= 0 && m.vreg_def[a] >= 0 {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 {
                            if m.in_op[da] == MOP_ICMP {
                                m.in_op[iid] = MOP_BR_ICMP
                                m.in_ty[iid] = MT_VOID
                                m.in_c[iid] = if m.in_sub[iid] != 0 { m.in_sub[iid] } else { -1 }
                                m.in_sub[iid] = m.in_sub[da]
                                m.in_a[iid] = m.in_a[da]
                                m.in_b[iid] = m.in_b[da]
                                m.in_imm[iid] = mir_pack_bb_pair(tbb, fbb)
                                round_changes += 1
                            } else if m.in_op[da] == MOP_XOR && mir_is_const_i64(m, m.in_b[da]) &&
                                      mir_const_i64_val(m, m.in_b[da]) == 1 &&
                                      m.in_a[da] >= 0 && m.vreg_ty[m.in_a[da]] == MT_BOOL
                            {
                                // br (xor bool_cond, 1), T, F -> br bool_cond, F, T
                                m.in_a[iid] = m.in_a[da]
                                m.in_b[iid] = fbb
                                m.in_c[iid] = tbb
                                if m.in_sub[iid] == MH_LIKELY { m.in_sub[iid] = MH_UNLIKELY }
                                else if m.in_sub[iid] == MH_UNLIKELY { m.in_sub[iid] = MH_LIKELY }
                                round_changes += 1
                            }
                        }
                    }
                } else if op == MOP_BR_ICMP {
                    let tbb = mir_unpack_true_bb(m.in_imm[iid])
                    let fbb = mir_unpack_false_bb(m.in_imm[iid])
                    if tbb == fbb {
                        mir_set_term_jmp(mut m, iid, tbb)
                        cfg_changed = true
                        round_changes += 1
                    } else if a == b {
                        let tgt = if eval_icmp_same(m.in_sub[iid]) != 0 { tbb } else { fbb }
                        mir_set_term_jmp(mut m, iid, tgt)
                        cfg_changed = true
                        round_changes += 1
                    }
                }

                iid = nxt
            }
            ri += 1
        }

        if made_copy {
            let _ = opt_copy_prop(mut m, fid)
        }
        if cfg_changed {
            let _ = mir_prune_dead_phi_edges(mut m, fid)
        }
        total_changes += round_changes
        if round_changes == 0 { break }
    }

    total_changes
}

// ===========================================================================
// 6. Pass 5: Dominator-Scoped GVN / CSE (`opt_gvn`)
// ===========================================================================

fn gvn_is_eligible(op: i64) -> bool {
    if op == MOP_VDIV { return false }
    if op >= MOP_CONST_I64 && op <= MOP_CONST_FN { return true }
    if op >= MOP_ADD && op <= MOP_SMUL_OVF { return true }
    if op == MOP_ICMP || op == MOP_SELECT { return true }
    if op >= MOP_FADD && op <= MOP_F32_TO_F16 { return true }
    if op == MOP_LEA { return true }
    if op >= MOP_CRC32_U64 && op <= MOP_SHA256MSG2 { return true }
    if op == MOP_VSPLAT || (op >= MOP_VADD && op <= MOP_VSHL) { return true }
    false
}

fn gvn_is_commutative(op: i64) -> bool {
    op == MOP_ADD || op == MOP_MUL || op == MOP_MULHI_U ||
    op == MOP_AND || op == MOP_OR || op == MOP_XOR ||
    op == MOP_SADD_SAT || op == MOP_SADD_OVF || op == MOP_SMUL_OVF ||
    op == MOP_FADD || op == MOP_FMUL ||
    op == MOP_VADD || op == MOP_VMUL ||
    op == MOP_VAND || op == MOP_VOR || op == MOP_VXOR
}

fn gvn_hash(op: i64, sub: i64, ty: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    var h = bits.mul_wrap(op ^ 0x9E3779B97F4A7C15, 0xBF58476D1CE4E5B9)
    h = bits.mul_wrap(h ^ sub, 0x94D049BB133111EB)
    h = bits.mul_wrap(h ^ ty, 0xBF58476D1CE4E5B9)
    h = bits.mul_wrap(h ^ a, 0x94D049BB133111EB)
    h = bits.mul_wrap(h ^ b, 0xBF58476D1CE4E5B9)
    h = bits.mul_wrap(h ^ c, 0x94D049BB133111EB)
    h = bits.mul_wrap(h ^ imm, 0x9E3779B97F4A7C15)
    h ^ bits.lshr(h, 31)
}

/// Dominator-tree scoped Global Value Numbering / Common Subexpression Elimination.
/// Deduplicates pure computations, constants, compares, and LEAs across dominating
/// blocks with commutative canonicalization and O(1) LIFO scope pop.
/// Returns the number of redundant instructions eliminated.
pub fn opt_gvn(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_DOMINATORS)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return 0 }

    // Count instructions to size hash buckets appropriately (power of 2)
    var est_insts: i64 = 0
    var r: i64 = 0
    while r < n_rpo {
        var iid = m.bb_first[cfg.rpo[r]]
        while iid >= 0 {
            est_insts += 1
            iid = m.in_next[iid]
        }
        r += 1
    }
    var nbuckets: i64 = 64
    while nbuckets < est_insts * 2 {
        nbuckets = nbuckets * 2
    }
    let bmask = nbuckets - 1

    var buckets = Vec[i64].zeroed(nbuckets)
    var bi: i64 = 0
    while bi < nbuckets {
        buckets[bi] = -1
        bi += 1
    }

    // Scoped LIFO entry stack with intrusive hash chains
    var ent_op = Vec[i64].with_capacity(est_insts)
    var ent_sub = Vec[i64].with_capacity(est_insts)
    var ent_ty = Vec[i64].with_capacity(est_insts)
    var ent_a = Vec[i64].with_capacity(est_insts)
    var ent_b = Vec[i64].with_capacity(est_insts)
    var ent_c = Vec[i64].with_capacity(est_insts)
    var ent_imm = Vec[i64].with_capacity(est_insts)
    var ent_vreg = Vec[i64].with_capacity(est_insts)
    var ent_bucket = Vec[i64].with_capacity(est_insts)
    var ent_prev = Vec[i64].with_capacity(est_insts)

    var umap = HashMap.with_capacity(64)
    var eliminated: i64 = 0

    // Iterative dominator-tree preorder DFS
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
            dfs_mark[top] = ent_op.len()
            let bb = cfg.rpo[r_node]

            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)

                // Rewrite operands on-the-fly for cascading GVN within dominated blocks
                if !umap.is_empty() {
                    if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                        m.in_a[iid] = umap_find(mut umap, m.in_a[iid])
                    }
                    if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                        m.in_b[iid] = umap_find(mut umap, m.in_b[iid])
                    }
                    if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                        m.in_c[iid] = umap_find(mut umap, m.in_c[iid])
                    }
                }

                let dst = m.in_dst[iid]
                if dst >= 0 && gvn_is_eligible(op) {
                    var ksub = m.in_sub[iid]
                    let kty = m.in_ty[iid]
                    var ka = if (mask & 1) != 0 { m.in_a[iid] } else { -1 }
                    var kb = if (mask & 2) != 0 { m.in_b[iid] } else { -1 }
                    var kc = if (mask & 4) != 0 || op == MOP_LEA { m.in_c[iid] } else { -1 }
                    // Includes SIMD modes such as saturating add/sub and widening flags.
                    let kimm = m.in_imm[iid]

                    // Canonicalize commutative operations
                    if gvn_is_commutative(op) {
                        if ka > kb {
                            let tmp = ka; ka = kb; kb = tmp
                        }
                    } else if op == MOP_ICMP || op == MOP_FCMP {
                        if ka > kb {
                            let tmp = ka; ka = kb; kb = tmp
                            ksub = mir_cc_swap(ksub)
                        }
                    } else if op == MOP_LEA && kc == 1 && kb >= 0 && ka > kb {
                        let tmp = ka; ka = kb; kb = tmp
                    }

                    let h = gvn_hash(op, ksub, kty, ka, kb, kc, kimm) & bmask
                    var found_v: i64 = -1
                    var cur = buckets[h]
                    while cur >= 0 {
                        if ent_op[cur] == op && ent_sub[cur] == ksub && ent_ty[cur] == kty &&
                           ent_a[cur] == ka && ent_b[cur] == kb && ent_c[cur] == kc &&
                           ent_imm[cur] == kimm
                        {
                            found_v = ent_vreg[cur]
                            break
                        }
                        cur = ent_prev[cur]
                    }

                    if found_v >= 0 {
                        umap_merge(mut umap, dst, found_v)
                        mir_remove_inst(mut m, iid)
                        eliminated += 1
                    } else {
                        let idx = ent_op.len()
                        ent_op.push(op)
                        ent_sub.push(ksub)
                        ent_ty.push(kty)
                        ent_a.push(ka)
                        ent_b.push(kb)
                        ent_c.push(kc)
                        ent_imm.push(kimm)
                        ent_vreg.push(dst)
                        ent_bucket.push(h)
                        ent_prev.push(buckets[h])
                        buckets[h] = idx
                    }
                }
                iid = nxt
            }
        }

        let ci = dfs_ch[top]
        if ci < cfg.dom_len[r_node] {
            dfs_ch[top] = ci + 1
            let child_r = cfg.dom_ch[cfg.dom_start[r_node] + ci]
            dfs_node.push(child_r)
            dfs_ch.push(0)
            dfs_mark.push(0)
            dfs_entered.push(0)
        } else {
            // Unwind scoped hash table entries in exact LIFO order
            let mark = dfs_mark[top]
            while ent_op.len() > mark {
                let idx = ent_op.len() - 1
                let h = ent_bucket[idx]
                buckets[h] = ent_prev[idx]
                let _ = ent_op.pop()
                let _ = ent_sub.pop()
                let _ = ent_ty.pop()
                let _ = ent_a.pop()
                let _ = ent_b.pop()
                let _ = ent_c.pop()
                let _ = ent_imm.pop()
                let _ = ent_vreg.pop()
                let _ = ent_bucket.pop()
                let _ = ent_prev.pop()
            }
            let _ = dfs_node.pop()
            let _ = dfs_ch.pop()
            let _ = dfs_mark.pop()
            let _ = dfs_entered.pop()
        }
    }

    if eliminated > 0 {
        mir_apply_umap(mut m, fid, mut umap)
    }
    eliminated
}

// ===========================================================================
// 7. Pass 6: Loop-Invariant Code Motion (`opt_licm`)
// ===========================================================================

fn licm_is_pure_hoistable(op: i64) -> bool {
    if op == MOP_VDIV { return false }
    if op >= MOP_CONST_I64 && op <= MOP_CONST_FN { return true }
    if op == MOP_COPY { return true }
    if op == MOP_ADD || op == MOP_SUB || op == MOP_MUL || op == MOP_MULHI_U { return true }
    if op >= MOP_AND && op <= MOP_SMUL_OVF { return true }
    if op == MOP_ICMP || op == MOP_SELECT { return true }
    if op >= MOP_FADD && op <= MOP_F32_TO_F16 { return true }
    if op == MOP_LEA { return true }
    if op >= MOP_CRC32_U64 && op <= MOP_SHA256MSG2 { return true }
    if op == MOP_VSPLAT || (op >= MOP_VADD && op <= MOP_VSHL) { return true }
    false
}

fn licm_writes_memory(op: i64) -> bool {
    if op == MOP_STORE || op == MOP_STORE_IDX || op == MOP_VSTORE { return true }
    if op == MOP_MEMCPY || op == MOP_MEMSET || op == MOP_MEMMOVE { return true }
    if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT { return true }
    if op == MOP_TAILCALL || op == MOP_TAILCALL_IND || op == MOP_SYSCALL { return true }
    if op == MOP_FIBER_SWAP || op == MOP_FENCE || op == MOP_CPUID { return true }
    if op >= MOP_ATOMIC_LOAD && op <= MOP_ATOMIC_XOR { return true }
    false
}

fn licm_may_trap_or_exit(op: i64) -> bool {
    if op == MOP_TRAP || op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT { return true }
    if op == MOP_SYSCALL || op == MOP_SDIV || op == MOP_SREM || op == MOP_UDIV || op == MOP_UREM || op == MOP_VDIV {
        return true
    }
    false
}

// Returns true if `MOP_LOAD` at `iid` accesses an in-bounds alloca or global slot
// (provably non-trapping even if hoisted speculatively).
fn licm_load_is_safe_base(m: MirMod, iid: i64) -> bool {
    let addr = m.in_a[iid]
    if addr < 0 || addr >= m.vreg_def.len() { return false }
    let d = m.vreg_def[addr]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let disp = m.in_imm[iid]
    let width = mir_mw_bytes(m.in_sub[iid])
    if disp < 0 { return false }
    let op = m.in_op[d]
    if op == MOP_ALLOCA {
        return disp + width <= m.in_imm[d]
    }
    if op == MOP_CONST_GLOBAL {
        let gid = m.in_imm[d]
        if gid >= 0 && gid < m.glob_sizes.len() {
            return disp + width <= m.glob_sizes[gid]
        }
    }
    false
}

// Checks whether a single vreg operand `v` is loop-invariant for header `h_rpo`:
// either defined in a block strictly dominating `h_rpo`, or already marked hoisted.
fn licm_vreg_is_inv(m: MirMod, cfg: MirCfg, h_rpo: i64, hoisted_map: HashMap, v: i64) -> bool {
    if v < 0 { return true }
    if v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    if hoisted_map.contains(d) { return true }
    let def_bb = m.in_bb[d]
    if def_bb < 0 { return false }
    let def_r = cfg.bb_to_rpo.get_or(def_bb, -1)
    def_r >= 0 && def_r != h_rpo && mir_dominates(cfg, def_r, h_rpo)
}

fn licm_inst_operands_inv(m: MirMod, cfg: MirCfg, h_rpo: i64, hoisted_map: HashMap, iid: i64) -> bool {
    let op = m.in_op[iid]
    let mask = mir_op_vreg_mask(op)
    if (mask & 1) != 0 && !licm_vreg_is_inv(m, cfg, h_rpo, hoisted_map, m.in_a[iid]) { return false }
    if (mask & 2) != 0 && !licm_vreg_is_inv(m, cfg, h_rpo, hoisted_map, m.in_b[iid]) { return false }
    if (mask & 4) != 0 && !licm_vreg_is_inv(m, cfg, h_rpo, hoisted_map, m.in_c[iid]) { return false }
    if (mask & 8) != 0 { return false }
    true
}

// Finds or inserts a dedicated dominating preheader block for natural loop header `h_rpo`.
// Returns the preheader `bb_id`, or `-1` if none can be formed (e.g. entry block loop).
fn licm_ensure_preheader(
    mut m: MirMod,
    fid: i64,
    cfg: MirCfg,
    h_rpo: i64,
    in_loop: Vec[i64]
) -> i64 {
    if h_rpo == 0 { return -1 }
    let hdr_bb = cfg.rpo[h_rpo]
    let ps = cfg.pred_start[h_rpo]
    let pl = cfg.pred_len[h_rpo]

    var out_preds = Vec[i64].with_capacity(pl)
    var k: i64 = 0
    while k < pl {
        let pr = cfg.preds[ps + k]
        if in_loop[pr] == 0 {
            out_preds.push(pr)
        }
        k += 1
    }
    if out_preds.len() == 0 { return -1 }

    // Fast path: single outside predecessor ending in `MOP_JMP hdr_bb` is already a preheader!
    if out_preds.len() == 1 {
        let p_bb = cfg.rpo[out_preds[0]]
        let p_term = m.bb_last[p_bb]
        if p_term >= 0 && m.in_op[p_term] == MOP_JMP && m.in_imm[p_term] == hdr_bb {
            return p_bb
        }
    }

    // Create a fresh dedicated preheader block jumping unconditionally to `hdr_bb`
    let pre_bb = mir_add_bb(mut m, fid)
    let _ = mir_emit(mut m, pre_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr_bb)

    if out_preds.len() == 1 {
        let p_bb = cfg.rpo[out_preds[0]]
        let _ = mir_redirect_term(mut m, p_bb, hdr_bb, pre_bb)
        phi_replace_pred(mut m, hdr_bb, p_bb, pre_bb)
        return pre_bb
    }

    // Multiple outside predecessors: split outside PHI entries into `pre_bb`
    var phi_iid = m.bb_first[hdr_bb]
    while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI {
        var pbbs = Vec[i64].with_capacity(out_preds.len())
        var pvals = Vec[i64].with_capacity(out_preds.len())
        var all_same = true
        var first_val: i64 = -1
        var oi: i64 = 0
        while oi < out_preds.len() {
            let p_bb = cfg.rpo[out_preds[oi]]
            let val = phi_find_val(m, phi_iid, p_bb)
            pbbs.push(p_bb)
            pvals.push(val)
            if oi == 0 {
                first_val = val
            } else if val != first_val {
                all_same = false
            }
            let _ = phi_remove_pred_inst(mut m, phi_iid, p_bb)
            oi += 1
        }
        var pre_val = first_val
        if !all_same {
            let pty = m.in_ty[phi_iid]
            pre_val = mir_new_vreg(mut m, pty)
            let _ = mir_emit_phi(mut m, pre_bb, pty, pre_val, pbbs, pvals)
        }
        phi_add_entry_inst(mut m, phi_iid, pre_bb, pre_val)
        phi_iid = m.in_next[phi_iid]
    }

    var oi: i64 = 0
    while oi < out_preds.len() {
        let p_bb = cfg.rpo[out_preds[oi]]
        let _ = mir_redirect_term(mut m, p_bb, hdr_bb, pre_bb)
        oi += 1
    }

    pre_bb
}

/// Loop-Invariant Code Motion across all natural loops of `fid` (innermost first).
/// Hoists pure loop-invariant computations and trap/alias-safe loads into a
/// dominating preheader (created on demand).
/// Returns the total number of instructions hoisted.
pub fn opt_licm(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_hoisted: i64 = 0

    // Iterate so inner-to-outer hoisting across nested loops converges cleanly
    var pass: i64 = 0
    while pass < 8 {
        pass += 1
        let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
        let n_rpo = cfg.n_rpo
        if n_rpo == 0 { break }

        // Collect all loop headers and sort descending by (loop_depth, rpo) -> innermost first
        var hdrs = Vec[i64].with_capacity(8)
        var r: i64 = 0
        while r < n_rpo {
            if cfg.is_loop_hdr[r] != 0 {
                hdrs.push(r)
            }
            r += 1
        }
        if hdrs.len() == 0 { break }

        // Insertion sort by descending (loop_depth[h], h)
        var si: i64 = 1
        while si < hdrs.len() {
            let key = hdrs[si]
            let kd = cfg.loop_depth[key]
            var sj = si - 1
            while sj >= 0 &&
                  (cfg.loop_depth[hdrs[sj]] < kd ||
                   (cfg.loop_depth[hdrs[sj]] == kd && hdrs[sj] < key))
            {
                hdrs[sj + 1] = hdrs[sj]
                sj -= 1
            }
            hdrs[sj + 1] = key
            si += 1
        }

        var pass_hoisted: i64 = 0
        var cfg_dirty = false
        var hi: i64 = 0
        while hi < hdrs.len() && !cfg_dirty {
            let h = hdrs[hi]
            if h > 0 {
                // Collect exact natural loop body via reverse DFS from back-edge tails
                var in_loop = Vec[i64].zeroed(n_rpo)
                var work = Vec[i64].with_capacity(n_rpo)
                in_loop[h] = 1

                let ps = cfg.pred_start[h]
                let pl = cfg.pred_len[h]
                var pk: i64 = 0
                while pk < pl {
                    let u = cfg.preds[ps + pk]
                    if mir_dominates(cfg, h, u) && in_loop[u] == 0 {
                        in_loop[u] = 1
                        work.push(u)
                    }
                    pk += 1
                }
                while work.len() > 0 {
                    let cur = work.pop()
                    let cps = cfg.pred_start[cur]
                    let cpl = cfg.pred_len[cur]
                    var ck: i64 = 0
                    while ck < cpl {
                        let p = cfg.preds[cps + ck]
                        if in_loop[p] == 0 {
                            in_loop[p] = 1
                            work.push(p)
                        }
                        ck += 1
                    }
                }

                // Collect loop blocks in RPO order and verify reducibility (h dominates all)
                var loop_blocks = Vec[i64].with_capacity(16)
                var reducible = true
                var loop_writes_mem = false
                var lr: i64 = 0
                while lr < n_rpo {
                    if in_loop[lr] != 0 {
                        if !mir_dominates(cfg, h, lr) {
                            reducible = false
                            break
                        }
                        loop_blocks.push(lr)
                        var iid = m.bb_first[cfg.rpo[lr]]
                        while iid >= 0 {
                            if licm_writes_memory(m.in_op[iid]) {
                                loop_writes_mem = true
                            }
                            iid = m.in_next[iid]
                        }
                    }
                    lr += 1
                }

                if reducible {
                    // Iteratively discover hoistable instructions in dependency order
                    var hoist_list = Vec[i64].with_capacity(16)
                    var hoisted_map = HashMap.with_capacity(32)
                    var grew = true
                    while grew {
                        grew = false
                        var lbi: i64 = 0
                        while lbi < loop_blocks.len() {
                            let br = loop_blocks[lbi]
                            let bb = cfg.rpo[br]
                            var seen_trap_in_hdr = false
                            var iid = m.bb_first[bb]
                            while iid >= 0 {
                                let op = m.in_op[iid]
                                if !hoisted_map.contains(iid) {
                                    var can_hoist = false
                                    if licm_is_pure_hoistable(op) {
                                        can_hoist = true
                                    } else if !loop_writes_mem &&
                                              (op == MOP_LOAD || op == MOP_LOAD_IDX || op == MOP_VLOAD)
                                    {
                                        // Safe to hoist load if guaranteed executed in header before traps,
                                        // or if loading directly from an alloca/global base
                                        if (br == h && !seen_trap_in_hdr) ||
                                           (op == MOP_LOAD && licm_load_is_safe_base(m, iid))
                                        {
                                            can_hoist = true
                                        }
                                    }
                                    if can_hoist && licm_inst_operands_inv(m, cfg, h, hoisted_map, iid) {
                                        hoisted_map.insert(iid, 1)
                                        hoist_list.push(iid)
                                        grew = true
                                    }
                                }
                                if br == h && licm_may_trap_or_exit(op) {
                                    seen_trap_in_hdr = true
                                }
                                iid = m.in_next[iid]
                            }
                            lbi += 1
                        }
                    }

                    if hoist_list.len() > 0 {
                        let old_n_bbs = m.bb_first.len()
                        let pre_bb = licm_ensure_preheader(mut m, fid, cfg, h, in_loop)
                        if pre_bb >= 0 {
                            let pre_term = m.bb_last[pre_bb]
                            var ki: i64 = 0
                            while ki < hoist_list.len() {
                                mir_move_inst_before(mut m, hoist_list[ki], pre_term)
                                ki += 1
                            }
                            pass_hoisted += hoist_list.len()
                            if m.bb_first.len() != old_n_bbs {
                                cfg_dirty = true
                            }
                        }
                    }
                }
            }
            hi += 1
        }

        total_hoisted += pass_hoisted
        if pass_hoisted == 0 { break }
    }

    total_hoisted
}

// ===========================================================================
// 8. Pass 7: Self Tail-Recursion to Loop Transformation (`opt_tco_to_loop`)
// ===========================================================================

/// Rewrites self tail-recursive calls (`MOP_TAILCALL @fid` or `MOP_CALL @fid`
/// immediately followed by `MOP_RET` of that call's destination) into a zero-overhead
/// loop with `MOP_PHI` nodes for every parameter in a dedicated loop header.
/// Returns the number of tail-recursive sites transformed (0 if not applicable).
pub fn opt_tco_to_loop(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let entry = m.fn_entry_bb[fid]
    let nparams = m.fn_nparams[fid]
    let ret_ty = m.fn_ret_ty[fid]

    let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
    if cfg.n_rpo == 0 { return 0 }
    // Require clean entry block with no incoming CFG back-edges
    if cfg.pred_len[0] != 0 { return 0 }

    // Detect if any non-promoted `MOP_ALLOCA` remains (could escape into Form B CALL+RET)
    var has_alloca = false
    var ri: i64 = 0
    while ri < cfg.n_rpo {
        var iid = m.bb_first[cfg.rpo[ri]]
        while iid >= 0 {
            if m.in_op[iid] == MOP_ALLOCA { has_alloca = true }
            iid = m.in_next[iid]
        }
        ri += 1
    }

    // 1. Discover self tail-call sites in reachable blocks
    var site_bb = Vec[i64].with_capacity(4)
    var site_call = Vec[i64].with_capacity(4)
    var site_is_tail = Vec[i64].with_capacity(4) // 1 = MOP_TAILCALL, 0 = MOP_CALL + MOP_RET

    ri = 0
    while ri < cfg.n_rpo {
        let bb = cfg.rpo[ri]
        let term = m.bb_last[bb]
        if term >= 0 {
            let top = m.in_op[term]
            if top == MOP_TAILCALL && m.in_imm[term] == fid && m.in_aux_len[term] == nparams {
                site_bb.push(bb)
                site_call.push(term)
                site_is_tail.push(1)
            } else if top == MOP_RET && !has_alloca {
                let prev = m.in_prev[term]
                if prev >= 0 && m.in_op[prev] == MOP_CALL &&
                   m.in_imm[prev] == fid && m.in_aux_len[prev] == nparams
                {
                    let ret_a = m.in_a[term]
                    let call_dst = m.in_dst[prev]
                    let matches_ret = (ret_ty == MT_VOID && ret_a < 0) ||
                                      (ret_a >= 0 && ret_a == call_dst)
                    if matches_ret {
                        site_bb.push(bb)
                        site_call.push(prev)
                        site_is_tail.push(0)
                    }
                }
            }
        }
        ri += 1
    }

    let n_sites = site_bb.len()
    if n_sites == 0 { return 0 }

    // 2. Collect `MOP_ARG` vregs defined in `entry`
    var param_vregs = Vec[i64].zeroed(nparams)
    var param_tys = Vec[i64].zeroed(nparams)
    var pi: i64 = 0
    while pi < nparams {
        param_vregs[pi] = -1
        param_tys[pi] = MT_I64
        pi += 1
    }
    var eiid = m.bb_first[entry]
    while eiid >= 0 {
        if m.in_op[eiid] == MOP_ARG {
            let idx = m.in_imm[eiid]
            let dst = m.in_dst[eiid]
            if idx >= 0 && idx < nparams && dst >= 0 {
                param_vregs[idx] = dst
                param_tys[idx] = m.in_ty[eiid]
            }
        }
        eiid = m.in_next[eiid]
    }

    // 3. Split `entry` -> `entry` (holding only MOP_ARG / MOP_ALLOCA + JMP hdr_bb) and `hdr_bb`
    let hdr_bb = mir_add_bb(mut m, fid)
    var cur = m.bb_first[entry]
    while cur >= 0 {
        let nxt = m.in_next[cur]
        let op = m.in_op[cur]
        if op != MOP_ARG && op != MOP_ALLOCA {
            mir_move_inst_end(mut m, cur, hdr_bb)
        }
        cur = nxt
    }

    // Update any PHI in successors of `hdr_bb` that previously named `entry`
    let scnt = mir_bb_succ_count(m, hdr_bb)
    var sk: i64 = 0
    while sk < scnt {
        let sbb = mir_bb_succ_at(m, hdr_bb, sk)
        phi_replace_pred(mut m, sbb, entry, hdr_bb)
        sk += 1
    }

    // If any tail-call site was originally inside `entry`, it now lives in `hdr_bb`
    var si: i64 = 0
    while si < n_sites {
        if site_bb[si] == entry {
            site_bb[si] = hdr_bb
        }
        si += 1
    }

    // Terminate `entry` with unconditional jump to `hdr_bb`
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr_bb)

    // 4. Allocate loop-header PHIs for each active parameter and rewrite all uses
    var param_phis = Vec[i64].zeroed(nparams)
    pi = 0
    while pi < nparams {
        param_phis[pi] = -1
        if param_vregs[pi] >= 0 {
            let pv = mir_new_vreg(mut m, param_tys[pi])
            param_phis[pi] = pv
            mir_replace_all_uses(mut m, fid, param_vregs[pi], pv)
        }
        pi += 1
    }

    // Emit the parameter PHIs in `hdr_bb` (after replacing uses so unchanged args reference `pv`!)
    pi = 0
    while pi < nparams {
        if param_vregs[pi] >= 0 {
            var pbbs = Vec[i64].with_capacity(n_sites + 1)
            var pvals = Vec[i64].with_capacity(n_sites + 1)
            pbbs.push(entry)
            pvals.push(param_vregs[pi])
            si = 0
            while si < n_sites {
                let ciid = site_call[si]
                let arg_v = m.aux_a[m.in_aux_start[ciid] + pi]
                pbbs.push(site_bb[si])
                pvals.push(arg_v)
                si += 1
            }
            let _ = mir_emit_phi(mut m, hdr_bb, param_tys[pi], param_phis[pi], pbbs, pvals)
        }
        pi += 1
    }

    // 5. Rewrite each self tail-call site into `MOP_JMP hdr_bb`
    si = 0
    while si < n_sites {
        let sbb = site_bb[si]
        let ciid = site_call[si]
        if site_is_tail[si] != 0 {
            mir_set_term_jmp(mut m, ciid, hdr_bb)
        } else {
            let ret_term = m.bb_last[sbb]
            mir_remove_inst(mut m, ciid)
            mir_set_term_jmp(mut m, ret_term, hdr_bb)
        }
        si += 1
    }

    n_sites
}

// ===========================================================================
// 9. Pass 8: Bounded Function Inlining (`opt_inline`)
// ===========================================================================

const INLINE_SMALL_LIMIT: i64     = 35
const INLINE_ATTR_LIMIT: i64      = 150
const INLINE_CALLER_MAX_INSTS: i64 = 400
const INLINE_MAX_PER_CALLER: i64  = 16
const INLINE_MAX_MODULE: i64      = 256
// Give explicit @inline calls in @hot functions a separate, bounded pass.
// Otherwise ordinary helpers earlier in declaration order exhaust the budget
// before the optimizer reaches large inner loops.
const INLINE_HOT_ATTR_LIMIT: i64 = 384
const INLINE_HOT_CALLER_MAX: i64 = 2048
const INLINE_HOT_MAX_MODULE: i64 = 512
const INLINE_HOT_MAX_GROWTH: i64 = 32768

fn count_fn_live_insts(m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let rpo = mir_fn_bbs(m, fid)
    var cnt: i64 = 0
    var ri: i64 = 0
    while ri < rpo.len() {
        var iid = m.bb_first[rpo[ri]]
        while iid >= 0 {
            cnt += 1
            iid = m.in_next[iid]
        }
        ri += 1
    }
    cnt
}

fn fn_is_self_recursive(m: MirMod, fid: i64) -> bool {
    let rpo = mir_fn_bbs(m, fid)
    var ri: i64 = 0
    while ri < rpo.len() {
        var iid = m.bb_first[rpo[ri]]
        while iid >= 0 {
            let op = m.in_op[iid]
            if (op == MOP_CALL || op == MOP_TAILCALL) && m.in_imm[iid] == fid {
                return true
            }
            iid = m.in_next[iid]
        }
        ri += 1
    }
    false
}

fn inline_remap_v(vmap: HashMap, v: i64) -> i64 {
    if v < 0 { return -1 }
    vmap.get_or(v, v)
}

// Inlines `callee_fid` at `call_iid` (inside `call_bb` of `caller_fid`).
// Returns true on success.
fn inline_call_site(mut m: MirMod, caller_fid: i64, call_bb: i64, call_iid: i64, callee_fid: i64) -> bool {
    let nparams = m.fn_nparams[callee_fid]
    if m.in_aux_len[call_iid] != nparams { return false }
    let callee_bbs = mir_fn_bbs(m, callee_fid)
    if callee_bbs.len() == 0 { return false }

    let call_dst = m.in_dst[call_iid]
    let call_ty = m.in_ty[call_iid]
    let caller_entry = m.fn_entry_bb[caller_fid]

    // Snapshot call arguments
    var call_args = Vec[i64].with_capacity(nparams)
    let ast = m.in_aux_start[call_iid]
    var ai: i64 = 0
    while ai < nparams {
        call_args.push(m.aux_a[ast + ai])
        ai += 1
    }

    // 1. Split `call_bb` right after `call_iid` into `call_bb` and `cont_bb`
    let cont_bb = mir_add_bb(mut m, caller_fid)
    var cur = m.in_next[call_iid]
    while cur >= 0 {
        let nxt = m.in_next[cur]
        mir_move_inst_end(mut m, cur, cont_bb)
        cur = nxt
    }

    // Update successor PHIs that previously had `call_bb` as predecessor -> `cont_bb`
    let cont_scnt = mir_bb_succ_count(m, cont_bb)
    var sk: i64 = 0
    while sk < cont_scnt {
        let sbb = mir_bb_succ_at(m, cont_bb, sk)
        phi_replace_pred(mut m, sbb, call_bb, cont_bb)
        sk += 1
    }

    // Remove the original call instruction from `call_bb`
    mir_remove_inst(mut m, call_iid)

    // 2. Allocate cloned basic blocks & vreg map for `callee_fid`
    var bb_map = HashMap.with_capacity(callee_bbs.len() * 2)
    var vreg_map = HashMap.with_capacity(64)

    var bi: i64 = 0
    while bi < callee_bbs.len() {
        let old_bb = callee_bbs[bi]
        let new_bb = mir_add_bb(mut m, caller_fid)
        bb_map.insert(old_bb, new_bb)
        bi += 1
    }

    // Pre-allocate destination vregs (enables cyclic/forward PHI references in loops)
    bi = 0
    while bi < callee_bbs.len() {
        let old_bb = callee_bbs[bi]
        var iid = m.bb_first[old_bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let old_dst = m.in_dst[iid]
            if old_dst >= 0 {
                if op == MOP_ARG {
                    let pidx = m.in_imm[iid]
                    if pidx >= 0 && pidx < nparams {
                        vreg_map.insert(old_dst, call_args[pidx])
                    }
                } else {
                    let nv = mir_new_vreg(mut m, m.vreg_ty[old_dst])
                    vreg_map.insert(old_dst, nv)
                }
            }
            iid = m.in_next[iid]
        }
        bi += 1
    }

    // 3. Clone callee instructions into cloned blocks and collect return edges
    var ret_bbs = Vec[i64].with_capacity(4)
    var ret_vals = Vec[i64].with_capacity(4)

    bi = 0
    while bi < callee_bbs.len() {
        let old_bb = callee_bbs[bi]
        let new_bb = bb_map.get_or(old_bb, -1)
        var iid = m.bb_first[old_bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let ty = m.in_ty[iid]
            let sub = m.in_sub[iid]
            let old_dst = m.in_dst[iid]
            let new_dst = if old_dst >= 0 { vreg_map.get_or(old_dst, -1) } else { -1 }
            let imm = m.in_imm[iid]

            if op == MOP_ARG {
                // Parameters were wired directly to caller's argument vregs
            } else if op == MOP_ALLOCA {
                // Hoist inlined stack allocations to caller entry block (loop-safe!)
                let first_np = mir_first_non_phi(m, caller_entry)
                if first_np >= 0 {
                    let _ = mir_emit_before(mut m, first_np, MOP_ALLOCA, ty, sub, new_dst, -1, -1, -1, imm)
                } else {
                    let _ = mir_emit(mut m, caller_entry, MOP_ALLOCA, ty, sub, new_dst, -1, -1, -1, imm)
                }
            } else if op == MOP_PHI {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var pbbs = Vec[i64].with_capacity(ln)
                var pvals = Vec[i64].with_capacity(ln)
                var k: i64 = 0
                while k < ln {
                    let old_pbb = m.aux_a[st + k]
                    if bb_map.contains(old_pbb) {
                        pbbs.push(bb_map.get_or(old_pbb, -1))
                        pvals.push(inline_remap_v(vreg_map, m.aux_b[st + k]))
                    }
                    k += 1
                }
                let _ = mir_emit_phi(mut m, new_bb, ty, new_dst, pbbs, pvals)
            } else if op == MOP_RET {
                let rv = inline_remap_v(vreg_map, m.in_a[iid])
                ret_bbs.push(new_bb)
                ret_vals.push(rv)
                let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, cont_bb)
            } else if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                // Convert callee's tailcall to normal call + jump to `cont_bb`
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var nargs = Vec[i64].with_capacity(ln)
                var k: i64 = 0
                while k < ln {
                    nargs.push(inline_remap_v(vreg_map, m.aux_a[st + k]))
                    k += 1
                }
                let lowered_op = if op == MOP_TAILCALL { MOP_CALL } else { MOP_CALL_IND }
                let na = if op == MOP_TAILCALL_IND { inline_remap_v(vreg_map, m.in_a[iid]) } else { -1 }
                var tv: i64 = -1
                if call_dst >= 0 {
                    tv = mir_new_vreg(mut m, call_ty)
                }
                let cty = if call_dst >= 0 { call_ty } else { MT_VOID }
                let _ = mir_emit_call(mut m, new_bb, lowered_op, cty, tv, na, imm, nargs)
                ret_bbs.push(new_bb)
                ret_vals.push(tv)
                let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, cont_bb)
            } else if op == MOP_JMP {
                let nt = bb_map.get_or(imm, imm)
                let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, nt)
            } else if op == MOP_BR {
                let na = inline_remap_v(vreg_map, m.in_a[iid])
                let nt = bb_map.get_or(m.in_b[iid], m.in_b[iid])
                let nf = bb_map.get_or(m.in_c[iid], m.in_c[iid])
                let _ = mir_emit(mut m, new_bb, MOP_BR, MT_VOID, sub, -1, na, nt, nf, 0)
            } else if op == MOP_BR_ICMP {
                let na = inline_remap_v(vreg_map, m.in_a[iid])
                let nb = inline_remap_v(vreg_map, m.in_b[iid])
                let ot = mir_unpack_true_bb(imm)
                let of = mir_unpack_false_bb(imm)
                let nt = bb_map.get_or(ot, ot)
                let nf = bb_map.get_or(of, of)
                let _ = mir_emit(mut m, new_bb, MOP_BR_ICMP, MT_VOID, sub, -1, na, nb, m.in_c[iid], mir_pack_bb_pair(nt, nf))
            } else if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_SYSCALL {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var nargs = Vec[i64].with_capacity(ln)
                var k: i64 = 0
                while k < ln {
                    nargs.push(inline_remap_v(vreg_map, m.aux_a[st + k]))
                    k += 1
                }
                let mask = mir_op_vreg_mask(op)
                let na = if (mask & 1) != 0 { inline_remap_v(vreg_map, m.in_a[iid]) } else { -1 }
                let cloned = mir_emit_call(mut m, new_bb, op, ty, new_dst, na, imm, nargs)
                // Preserve the clone trampoline marker on MOP_SYSCALL.
                m.in_sub[cloned] = sub
            } else {
                let mask = mir_op_vreg_mask(op)
                let na = if (mask & 1) != 0 { inline_remap_v(vreg_map, m.in_a[iid]) } else { m.in_a[iid] }
                let nb = if (mask & 2) != 0 { inline_remap_v(vreg_map, m.in_b[iid]) } else { m.in_b[iid] }
                let nc = if (mask & 4) != 0 { inline_remap_v(vreg_map, m.in_c[iid]) } else { m.in_c[iid] }
                let _ = mir_emit(mut m, new_bb, op, ty, sub, new_dst, na, nb, nc, imm)
            }

            iid = m.in_next[iid]
        }
        bi += 1
    }

    // 4. Jump from `call_bb` into cloned callee entry
    let callee_entry_new = bb_map.get_or(callee_bbs[0], -1)
    let _ = mir_emit(mut m, call_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, callee_entry_new)

    // 5. Wire return value(s) into `cont_bb`
    if ret_bbs.len() == 0 {
        // Callee never returns: `cont_bb` and any blocks only reachable from it are dead
        let cfg_after = mir_analyze_cfg(m, caller_fid, CFG_EDGES)
        var dbb = m.fn_bb_first[caller_fid]
        while dbb >= 0 {
            if m.bb_dead[dbb] == 0 && dbb != caller_entry {
                let r = cfg_after.bb_to_rpo.get_or(dbb, -1)
                if r < 0 {
                    mir_mark_bb_dead(mut m, dbb)
                }
            }
            dbb = m.bb_fn_next[dbb]
        }
        let _ = mir_prune_dead_phi_edges(mut m, caller_fid)
    } else if ret_bbs.len() == 1 {
        if call_dst >= 0 && ret_vals[0] >= 0 {
            mir_replace_all_uses(mut m, caller_fid, call_dst, ret_vals[0])
        }
    } else {
        if call_dst >= 0 {
            let _ = mir_emit_phi(mut m, cont_bb, call_ty, call_dst, ret_bbs, ret_vals)
        }
    }

    true
}

/// Inlines callees marked `MF_INLINE` or small non-recursive functions (`<= 35` insts,
/// not `MF_NOINLINE`/`MF_COLD`) within bounded caller and module budgets.
/// Returns the total number of call sites inlined.
pub fn opt_inline(mut m: MirMod) -> i64 {
    let n_fns = m.fn_names.len()
    if n_fns == 0 { return 0 }

    var total_inlined: i64 = 0
    var round: i64 = 0
    var ordinary_limit = INLINE_MAX_MODULE
    while round < 3 && total_inlined < ordinary_limit {
        let priority = round == 0
        let limit = if priority { INLINE_HOT_MAX_MODULE } else { ordinary_limit }
        let attr_limit = if priority { INLINE_HOT_ATTR_LIMIT } else { INLINE_ATTR_LIMIT }
        let caller_limit = if priority { INLINE_HOT_CALLER_MAX } else { INLINE_CALLER_MAX_INSTS }

        // Precompute function sizes and direct self-recursion flags
        var fn_size = Vec[i64].zeroed(n_fns)
        var fn_rec = Vec[i64].zeroed(n_fns)
        var fid: i64 = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                fn_size[fid] = count_fn_live_insts(m, fid)
                fn_rec[fid] = if fn_is_self_recursive(m, fid) { 1 } else { 0 }
            }
            fid += 1
        }

        var round_inlined: i64 = 0
        var growth = 0
        fid = 0
        while fid < n_fns && total_inlined < limit {
            if m.fn_entry_bb[fid] >= 0 && (!priority || (m.fn_flags[fid] & MF_HOT) != 0) {
                var caller_inlines: i64 = 0
                var caller_size = fn_size[fid]
                var bb = m.fn_bb_first[fid]
                while bb >= 0 && caller_inlines < INLINE_MAX_PER_CALLER && total_inlined < limit {
                    if m.bb_dead[bb] == 0 {
                        var iid = m.bb_first[bb]
                        while iid >= 0 {
                            let nxt = m.in_next[iid]
                            if m.in_op[iid] == MOP_CALL {
                                let callee = m.in_imm[iid]
                                if callee >= 0 && callee < n_fns && callee != fid &&
                                   m.fn_entry_bb[callee] >= 0 && fn_rec[callee] == 0
                                {
                                    let cflags = m.fn_flags[callee]
                                    let csize = fn_size[callee]
                                    let forbidden = (cflags & (MF_NOINLINE | MF_COLD)) != 0
                                    let want_inline = ((cflags & MF_INLINE) != 0 && csize <= attr_limit) ||
                                                      (!priority && csize > 0 && csize <= INLINE_SMALL_LIMIT)
                                    let fits_budget = caller_size + csize <= caller_limit &&
                                        (!priority || growth + csize <= INLINE_HOT_MAX_GROWTH)
                                    let ret_ok = m.in_dst[iid] < 0 || m.fn_ret_ty[callee] != MT_VOID
                                    if !forbidden && want_inline && fits_budget && ret_ok {
                                        if inline_call_site(mut m, fid, bb, iid, callee) {
                                            growth += csize
                                            caller_inlines += 1
                                            caller_size += csize
                                            fn_size[fid] = caller_size
                                            if fn_is_self_recursive(m, fid) {
                                                fn_rec[fid] = 1
                                            }
                                            round_inlined += 1
                                            total_inlined += 1
                                            // Rest of `bb` moved to `cont_bb` at end of BB list
                                            break
                                        }
                                    }
                                }
                            }
                            iid = nxt
                        }
                    }
                    bb = m.bb_fn_next[bb]
                }
            }
            fid += 1
        }

        if priority { ordinary_limit += round_inlined }
        else if round_inlined == 0 { break }
        round += 1
    }

    total_inlined
}

// ===========================================================================
// 10. Pass 9a & 9b: Mark-and-Sweep DCE (`opt_dce`) & CFG Simplify (`opt_cfg_simplify`)
// ===========================================================================

/// Mark-and-sweep SSA Dead Code Elimination: marks all side-effecting instructions,
/// terminators, and `MOP_ARG`s as live, backward-propagates liveness through all
/// operands and PHI incoming values, and deletes unmarked instructions (including
/// dead PHI cycles and unused allocas).
/// Returns the number of instructions removed.
pub fn opt_dce(mut m: MirMod, fid: i64) -> i64 {
    var live = Bytes.zeroed(m.in_op.len())
    var work = Vec[i64].with_capacity(64)
    dce_sweep(mut m, fid, mut live, mut work)
}

// Definition IDs are already indexed by SSA register. Walk that table
// directly and clear only marks in the current function during sweeping.
@inline
fn dce_visit(m: MirMod, v: i64, mut live: Bytes, mut work: Vec[i64]) {
    if v < 0 { return }
    let def = m.vreg_def[v]
    if def >= 0 && live[def] == 0 {
        live[def] = 1
        work.push(def)
    }
}

fn dce_sweep(mut m: MirMod, fid: i64, mut live: Bytes, mut work: Vec[i64]) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    // Inlining and subsequent passes can append new instruction IDs.
    while live.len() < m.in_op.len() { live.push(0) }
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if mir_has_side_effects(op) || op == MOP_ARG {
                    live[iid] = 1
                    work.push(iid)
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    while work.len() > 0 {
        let iid = work.pop()
        let op = m.in_op[iid]
        let mask = mir_op_vreg_mask(op)
        if (mask & 1) != 0 { dce_visit(m, m.in_a[iid], mut live, mut work) }
        if (mask & 2) != 0 { dce_visit(m, m.in_b[iid], mut live, mut work) }
        if (mask & 4) != 0 { dce_visit(m, m.in_c[iid], mut live, mut work) }
        if (mask & 8) != 0 {
            var j = m.in_aux_start[iid]
            let end = j + m.in_aux_len[iid]
            while j < end {
                let v = if op == MOP_PHI { m.aux_b[j] } else { m.aux_a[j] }
                dce_visit(m, v, mut live, mut work)
                j += 1
            }
        }
    }
    var removed: i64 = 0
    bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let next = m.in_next[iid]
                if live[iid] == 0 {
                    mir_remove_inst(mut m, iid)
                    removed += 1
                } else {
                    live[iid] = 0
                }
                iid = next
            }
        }
        bb = m.bb_fn_next[bb]
    }
    removed
}

/// Simplifies the CFG of function `fid`:
///   - Collapses degenerate `BR`/`BR_ICMP` with identical targets into `JMP`
///   - Marks unreachable blocks dead and prunes dead PHI edges
///   - Merges single-predecessor jump chains (`A -> B` where `A` ends in `JMP B` and `B` has 1 pred)
///   - Eliminates empty jump-only trampoline blocks when PHI-safe
/// Returns the total number of CFG simplifications performed.
pub fn opt_cfg_simplify(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let entry = m.fn_entry_bb[fid]
    var total_changes: i64 = 0

    var iter: i64 = 0
    while iter < 64 {
        iter += 1
        var changed: i64 = 0

        // 1. Simplify degenerate conditional branches (`tbb == fbb`)
        var bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 {
                let term = m.bb_last[bb]
                if term >= 0 {
                    let top = m.in_op[term]
                    if top == MOP_BR && m.in_b[term] == m.in_c[term] {
                        mir_set_term_jmp(mut m, term, m.in_b[term])
                        changed += 1
                    } else if top == MOP_BR_ICMP {
                        let tbb = mir_unpack_true_bb(m.in_imm[term])
                        let fbb = mir_unpack_false_bb(m.in_imm[term])
                        if tbb == fbb {
                            mir_set_term_jmp(mut m, term, tbb)
                            changed += 1
                        }
                    }
                }
            }
            bb = m.bb_fn_next[bb]
        }

        // 2. Remove unreachable blocks and prune stale PHI edges
        let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
        bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 && bb != entry {
                let r = cfg.bb_to_rpo.get_or(bb, -1)
                if r < 0 {
                    mir_mark_bb_dead(mut m, bb)
                    changed += 1
                }
            }
            bb = m.bb_fn_next[bb]
        }
        // Removing unreachable blocks and stale PHI operands cannot change the reachable CFG.
        changed += mir_prune_phi_edges(mut m, cfg)

        // 3. Merge whole single-predecessor jump chains. Replacing A -> B
        // with B's successors preserves predecessor counts on surviving blocks.
        var did_merge = false
        var merged_phis = HashMap.new()
        var r: i64 = 0
        while r < cfg.n_rpo {
            let bb_a = cfg.rpo[r]
            let term_a = m.bb_last[bb_a]
            if term_a >= 0 && m.in_op[term_a] == MOP_JMP {
                let bb_b = m.in_imm[term_a]
                if bb_b != bb_a && bb_b != entry && bb_b >= 0 {
                    let rb = cfg.bb_to_rpo.get_or(bb_b, -1)
                    if rb >= 0 && cfg.pred_len[rb] == 1 {
                        // Resolve any 1-pred leading PHIs in `bb_b`
                        var piid = m.bb_first[bb_b]
                        while piid >= 0 && m.in_op[piid] == MOP_PHI {
                            let pnxt = m.in_next[piid]
                            let dst = m.in_dst[piid]
                            let val = if m.in_aux_len[piid] > 0 { m.aux_b[m.in_aux_start[piid]] } else { -1 }
                            if dst >= 0 && val >= 0 && val != dst {
                                umap_merge(mut merged_phis, dst, val)
                            }
                            mir_remove_inst(mut m, piid)
                            piid = pnxt
                        }

                        // Remove `JMP bb_b` from `bb_a` and move all remaining insts of `bb_b` to `bb_a`
                        mir_remove_inst(mut m, term_a)
                        var biid = m.bb_first[bb_b]
                        while biid >= 0 {
                            let bnxt = m.in_next[biid]
                            mir_move_inst_end(mut m, biid, bb_a)
                            biid = bnxt
                        }

                        // Update PHIs in successors of `bb_a` (`bb_b` -> `bb_a`)
                        let scnt = mir_bb_succ_count(m, bb_a)
                        var sk: i64 = 0
                        while sk < scnt {
                            let sbb = mir_bb_succ_at(m, bb_a, sk)
                            phi_replace_pred(mut m, sbb, bb_b, bb_a)
                            sk += 1
                        }

                        m.bb_dead[bb_b] = 1
                        changed += 1
                        did_merge = true
                        // The new terminator of A may continue the same chain.
                        continue
                    }
                }
            }
            r += 1
        }

        if did_merge {
            mir_apply_umap(mut m, fid, mut merged_phis)
            total_changes += changed
            continue
        }

        // 4. Eliminate empty jump-only trampoline blocks (`P -> T -> S`)
        // A redirect changes the destination's predecessor list. Defer only
        // those destinations to the next round, keeping other lists usable.
        var pred_changed = Vec[i64].zeroed(cfg.n_rpo)
        r = 1
        while r < cfg.n_rpo {
            let bb_t = cfg.rpo[r]
            if bb_t != entry && pred_changed[r] == 0 {
                let first_t = m.bb_first[bb_t]
                let last_t = m.bb_last[bb_t]
                if first_t >= 0 && first_t == last_t && m.in_op[first_t] == MOP_JMP {
                    let bb_s = m.in_imm[first_t]
                    if bb_s != bb_t && bb_s >= 0 && m.bb_dead[bb_s] == 0 {
                        let ps = cfg.pred_start[r]
                        let pl = cfg.pred_len[r]
                        // Verify PHI safety in `bb_s` for all predecessors of `bb_t`
                        var safe = true
                        var phi_iid = m.bb_first[bb_s]
                        while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI && safe {
                            let val_t = phi_find_val(m, phi_iid, bb_t)
                            if val_t < 0 {
                                safe = false
                            } else {
                                var pk: i64 = 0
                                while pk < pl {
                                    let p_bb = cfg.rpo[cfg.preds[ps + pk]]
                                    if phi_has_pred_inst(m, phi_iid, p_bb) {
                                        if phi_find_val(m, phi_iid, p_bb) != val_t {
                                            safe = false
                                            break
                                        }
                                    }
                                    pk += 1
                                }
                            }
                            phi_iid = m.in_next[phi_iid]
                        }

                        if safe && pl > 0 {
                            // Update PHIs in `bb_s`: replace `bb_t` with all predecessors of `bb_t`
                            phi_iid = m.bb_first[bb_s]
                            while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI {
                                let val_t = phi_find_val(m, phi_iid, bb_t)
                                let _ = phi_remove_pred_inst(mut m, phi_iid, bb_t)
                                var pk: i64 = 0
                                while pk < pl {
                                    let p_bb = cfg.rpo[cfg.preds[ps + pk]]
                                    if !phi_has_pred_inst(m, phi_iid, p_bb) {
                                        phi_add_entry_inst(mut m, phi_iid, p_bb, val_t)
                                    }
                                    pk += 1
                                }
                                phi_iid = m.in_next[phi_iid]
                            }

                            // Redirect all predecessors of `bb_t` to jump directly to `bb_s`
                            var pk: i64 = 0
                            while pk < pl {
                                let p_bb = cfg.rpo[cfg.preds[ps + pk]]
                                let _ = mir_redirect_term(mut m, p_bb, bb_t, bb_s)
                                pk += 1
                            }

                            mir_mark_bb_dead(mut m, bb_t)
                            pred_changed[cfg.bb_to_rpo.get_or(bb_s, -1)] = 1
                            changed += 1
                        }
                    }
                }
            }
            r += 1
        }

        total_changes += changed
        if changed == 0 { break }
    }

    // Eliminate any single-incoming trivial PHIs exposed by CFG merges/pruning
    let _ = opt_copy_prop(mut m, fid)
    total_changes
}

// ===========================================================================
// 11. Pass 10: Function Leaf Attribute Analysis (`opt_analyze_leaf`)
// ===========================================================================

/// Sets `MF_LEAF` on every defined function containing zero `MOP_CALL`,
/// `MOP_CALL_IND`, `MOP_CALL_EXT`, `MOP_SYSCALL`, or `MOP_FIBER_SWAP`
/// instructions, and clears `MF_LEAF` otherwise.
pub fn opt_analyze_leaf(mut m: MirMod) {
    let n_fns = m.fn_names.len()
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            var is_leaf = true
            let bbs = mir_fn_bbs(m, fid)
            var bi: i64 = 0
            while bi < bbs.len() && is_leaf {
                let bb = bbs[bi]
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let op = m.in_op[iid]
                    if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
                       op == MOP_SYSCALL || op == MOP_FIBER_SWAP
                    {
                        is_leaf = false
                        break
                    }
                    iid = m.in_next[iid]
                }
                bi += 1
            }
            if is_leaf {
                m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF
            } else {
                m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1)
            }
        }
        fid += 1
    }
}

// ===========================================================================
// 12. Top-Level Optimizing Pipeline Driver (`mir_optimize`)
// ===========================================================================

fn mir_refresh_loop_depths(mut m: MirMod) {
    let n_fns = m.fn_names.len()
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
            mir_apply_loop_depths(mut m, cfg)
        }
        fid += 1
    }
}

// Equal constants can have different SSA names. All other operands must
// match by identity, including loads, calls and black_box results.
fn same_hint_operand(m: MirMod, x: i64, y: i64) -> bool {
    x == y || (mir_is_const_i64(m, x) && mir_is_const_i64(m, y) &&
        mir_const_i64_val(m, x) == mir_const_i64_val(m, y))
}

// Match an integer predicate, its converse or its negation. No ordering
// implications are transferred between signed and unsigned comparisons.
fn assumed_icmp(m: MirMod, fact: i64, candidate: i64) -> i64 {
    let a = m.in_a[fact]
    let b = m.in_b[fact]
    var cc = m.in_sub[fact]
    if !same_hint_operand(m, a, m.in_a[candidate]) || !same_hint_operand(m, b, m.in_b[candidate]) {
        if !same_hint_operand(m, a, m.in_b[candidate]) || !same_hint_operand(m, b, m.in_a[candidate]) { return -1 }
        cc = mir_cc_swap(cc)
    }
    if cc == m.in_sub[candidate] { return 1 }
    if mir_cc_invert(cc) == m.in_sub[candidate] { return 0 }
    -1
}

fn apply_assumption(mut m: MirMod, cfg: MirCfg, term: i64) {
    let cond = m.in_a[term]
    let fact = m.vreg_def[cond]
    let next = m.in_b[term]
    mir_set_term_jmp(mut m, term, next)
    let start = cfg.bb_to_rpo.get_or(next, -1)
    if start <= 0 || cfg.pred_len[start] != 1 { return }
    // The fact is valid only where control necessarily passed this assume.
    // Facts about a pre-loop or pre-assignment value cannot affect a new SSA
    // definition. Removing branches can only strengthen dominance.
    var r = start
    while r < cfg.n_rpo {
        if mir_dominates(cfg, start, r) {
            var iid = m.bb_first[cfg.rpo[r]]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_BR && m.in_a[iid] == cond {
                    mir_set_term_jmp(mut m, iid, m.in_b[iid])
                } else if op == MOP_SELECT && m.in_a[iid] == cond {
                    ic_to_copy(mut m, iid, m.in_b[iid])
                } else if (op == MOP_ICMP || op == MOP_BR_ICMP) && fact >= 0 && m.in_op[fact] == MOP_ICMP {
                    let known = assumed_icmp(m, fact, iid)
                    if known >= 0 {
                        if op == MOP_ICMP { ic_to_const_i64(mut m, iid, known) }
                        else {
                            let pair = m.in_imm[iid]
                            let target = if known != 0 { mir_unpack_true_bb(pair) } else { mir_unpack_false_bb(pair) }
                            mir_set_term_jmp(mut m, iid, target)
                        }
                    }
                }
                iid = m.in_next[iid]
            }
        }
        r += 1
    }
}

// Run after mem2reg so a condition held in a local retains its prediction.
// Only the annotated use is biased, never unrelated branches on the input.
fn lower_hints(mut m: MirMod, fid: i64, release: bool) {
    var assume = false
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        let term = m.bb_last[bb]
        if m.bb_dead[bb] == 0 && term >= 0 && m.in_op[term] == MOP_BR {
            let d = m.vreg_def[m.in_a[term]]
            if m.in_sub[term] == MH_ASSUME { assume = true }
            else if d >= 0 && m.in_op[d] == MOP_COPY &&
                    (m.in_sub[d] == MH_LIKELY || m.in_sub[d] == MH_UNLIKELY) {
                m.in_sub[term] = m.in_sub[d]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    let _ = opt_copy_prop(mut m, fid)
    if release && assume {
        let cfg = mir_analyze_cfg(m, fid, CFG_DOMINATORS)
        var r = 0
        while r < cfg.n_rpo {
            let term = m.bb_last[cfg.rpo[r]]
            if m.in_op[term] == MOP_BR && m.in_sub[term] == MH_ASSUME {
                apply_assumption(mut m, cfg, term)
            }
            r += 1
        }
        let _ = mir_prune_dead_phi_edges(mut m, fid)
        let _ = opt_cfg_simplify(mut m, fid)
    }
    m.fn_flags[fid] &= ~MF_HAS_HINTS
}

/// Runs Grace's SSA optimizing pipeline across all functions in `m`:
///   - `opt_level == 0`: `mir_mem2reg` + `opt_analyze_leaf`
///   - `opt_level == 1`: `mir_mem2reg` + `copy_prop` + `sccp` + `instcombine`
///                       + `dce` + `cfg_simplify` + `analyze_leaf`
///   - `opt_level >= 2`: `mir_mem2reg` -> `tco_to_loop` -> `inline`
///                       -> 2 rounds of (`sccp` -> `instcombine` -> `gvn` -> `licm`
///                                       -> `copy_prop` -> `dce` -> `cfg_simplify`)
///                       -> final `instcombine` + `dce` -> `analyze_leaf`
pub fn mir_optimize(mut m: MirMod, opt_level: i64) {
    let n_fns = m.fn_names.len()

    // Stage 1: Pruned SSA construction (`mem2reg`) for every function
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            let _ = mir_mem2reg(mut m, fid)
            if (m.fn_flags[fid] & MF_HAS_HINTS) != 0 { lower_hints(mut m, fid, opt_level > 0) }
        }
        fid += 1
    }

    if opt_level <= 0 {
        opt_analyze_leaf(mut m)
        return
    }

    var live = Bytes.zeroed(m.in_op.len())
    var work = Vec[i64].with_capacity(64)
    if opt_level == 1 {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                let _ = opt_copy_prop(mut m, fid)
                let _ = opt_sccp(mut m, fid)
                let _ = opt_instcombine(mut m, fid)
                let _ = dce_sweep(mut m, fid, mut live, mut work)
                let _ = opt_cfg_simplify(mut m, fid)
            }
            fid += 1
        }
        mir_refresh_loop_depths(mut m)
        opt_analyze_leaf(mut m)
        return
    }

    // opt_level >= 2: Full industrial SSA optimizing pipeline
    // Stage 2: Self tail-recursion -> loop transformation
    fid = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            let _ = opt_tco_to_loop(mut m, fid)
        }
        fid += 1
    }

    // Stage 3: Bounded function inlining
    let n_inlined = opt_inline(mut m)

    // Promote any newly non-escaping stack allocas exposed by inlining
    if n_inlined > 0 {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                let _ = mir_mem2reg(mut m, fid)
            }
            fid += 1
        }
    }

    // Stage 4: Two rounds of core SSA scalar/loop/CFG optimizations
    var round: i64 = 0
    while round < 2 {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                let _ = opt_sccp(mut m, fid)
                let _ = opt_instcombine(mut m, fid)
                let _ = opt_gvn(mut m, fid)
                let _ = opt_licm(mut m, fid)
                let _ = opt_copy_prop(mut m, fid)
                let _ = dce_sweep(mut m, fid, mut live, mut work)
                let _ = opt_cfg_simplify(mut m, fid)
            }
            fid += 1
        }
        round += 1
    }

    // Stage 5: Final combining (re-fuse `BR_ICMP` & `LOAD_IDX`/`STORE_IDX`) + clean DCE
    fid = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            let _ = opt_instcombine(mut m, fid)
            let _ = dce_sweep(mut m, fid, mut live, mut work)
        }
        fid += 1
    }

    // Stage 6: Refresh loop depths and exact `MF_LEAF` attributes
    mir_refresh_loop_depths(mut m)
    opt_analyze_leaf(mut m)
}
