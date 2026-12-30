// compiler/mir_own.grace — CFG/MIR-Level Ownership, Lifetime & Borrow Safety Verifier.
//
// Runs directly on freshly lowered MIR (right after `mir_lower_module`, before
// `mir_optimize`) with ZERO runtime overhead and linear O(N) per-module work:
//   1. `mir_stack_escape`: Rejects returning raw pointers derived from local
//      `MOP_ALLOCA` stack allocations across branches, loops, phis, and slots
//      (excluding caller-passed params and sret pair returns).
//   2. `mir_use_after_free` / `mir_double_free`: CFG-sensitive dataflow tracking
//      freed heap pointers and non-nulled slots across branches and loop backedges
//      (respecting compiler nulling `store [slot], 0`, re-initialization stores,
//      and container init calls).
//   3. `mir_borrow_invalidated`: CFG-sensitive container borrow invalidation
//      detecting element/buffer pointers derived from `load [vec + 0]` that remain
//      used or returned after `grace_vec_grow`, `grace_buf_grow`, `grace_vec_free`,
//      `grace_vec_drop_buf`, `grace_bytes_*` reallocation/free on the same container.

use std.str
use std.collections.{HashMap}
use compiler.ast.{ast_init, g_ast_inited, diag_error}
use compiler.mir.*

// ===========================================================================
// 1. Runtime Function Classification
// ===========================================================================

const OFN_FREE_PTR: i64    = 1 // Frees the pointer passed as arg 0
const OFN_VEC_REALLOC: i64 = 2 // May reallocate or free data buffer at [arg0 + 0]
const OFN_INIT_BUF: i64    = 4 // Re-initializes stack-unboxed header at arg 0
const OFN_IS_RT: i64       = 8 // Internal std.rt_* runtime implementation

const MAX_DATAFLOW_ITERS: i64 = 64
const MAX_TRACKED_CONTS: i64  = 62

fn own_name_is(name: str, base: str) -> bool {
    if str.eq(name, base) { return true }
    let nlen = str.len(name)
    let blen = str.len(base)
    if nlen <= blen + 2 { return false }
    if !str.ends_with(name, base) { return false }
    let p = nlen - blen
    str.byte_at(name, p - 1) == 95 && str.byte_at(name, p - 2) == 95
}

fn own_classify_fn(name: str) -> i64 {
    var fl: i64 = 0
    if str.starts_with(name, "gm_std_rt_") {
        fl = fl | OFN_IS_RT
    }
    // Heap pointer free routines (arg 0 freed)
    if own_name_is(name, "grace_free") ||
        own_name_is(name, "grace_str_free") ||
        own_name_is(name, "grace_vec_free") ||
        own_name_is(name, "grace_bytes_free") ||
        own_name_is(name, "grace_strvec_free") ||
        own_name_is(name, "grace_sb_free") ||
        own_name_is(name, "grace_map_free") ||
        own_name_is(name, "grace_set_free") ||
        own_name_is(name, "grace_strmap_free") ||
        own_name_is(name, "grace_dict_free") ||
        own_name_is(name, "grace_deque_free") ||
        own_name_is(name, "grace_heap_free")
    {
        fl = fl | OFN_FREE_PTR
    }
    // Container reallocation / buffer-free routines (buffer at [arg0 + 0] invalidated)
    if own_name_is(name, "grace_vec_grow") ||
        own_name_is(name, "grace_vec_push") ||
        own_name_is(name, "grace_buf_grow") ||
        own_name_is(name, "grace_buf_reserve") ||
        own_name_is(name, "grace_buf_resize_zeroed") ||
        own_name_is(name, "grace_vec_free") ||
        own_name_is(name, "grace_vec_drop_buf") ||
        own_name_is(name, "grace_bytes_free") ||
        own_name_is(name, "grace_bytes_drop_buf") ||
        own_name_is(name, "grace_bytes_push") ||
        own_name_is(name, "grace_bytes_push_str") ||
        own_name_is(name, "grace_bytes_push_bytes") ||
        own_name_is(name, "grace_bytes_push_bytes_slice") ||
        own_name_is(name, "grace_bytes_reserve") ||
        own_name_is(name, "grace_bytes_resize_zeroed")
    {
        fl = fl | OFN_VEC_REALLOC
    }
    // Buffer header re-initialization routines
    if own_name_is(name, "grace_vec_init") ||
        own_name_is(name, "grace_vec_init_cap") ||
        own_name_is(name, "grace_vec_init_zeroed") ||
        own_name_is(name, "grace_buf_init_cap") ||
        own_name_is(name, "grace_buf_init_zeroed") ||
        own_name_is(name, "grace_bytes_init") ||
        own_name_is(name, "grace_bytes_init_cap") ||
        own_name_is(name, "grace_bytes_init_zeroed")
    {
        fl = fl | OFN_INIT_BUF
    }
    fl
}

// ===========================================================================
// 2. Compact Multi-Word Bitset Helpers
// ===========================================================================

@inline
fn bs_get(words: Vec[i64], base: i64, bit: i64) -> i64 {
    (words[base + (bit >> 6)] >> (bit & 63)) & 1
}

@inline
fn bs_set(mut words: Vec[i64], base: i64, bit: i64) {
    let wi = base + (bit >> 6)
    words[wi] = words[wi] | (1 << (bit & 63))
}

@inline
fn bs_clear(mut words: Vec[i64], base: i64, bit: i64) {
    let wi = base + (bit >> 6)
    words[wi] = words[wi] & ~(1 << (bit & 63))
}

@inline
fn bs_assign(mut words: Vec[i64], base: i64, bit: i64, val: i64) {
    if val != 0 { bs_set(mut words, base, bit) }
    else { bs_clear(mut words, base, bit) }
}

fn bs_zero_range(mut words: Vec[i64], base: i64, nwords: i64) {
    var w: i64 = 0
    while w < nwords {
        words[base + w] = 0
        w += 1
    }
}

fn bs_or_into(mut dst: Vec[i64], dst_base: i64, src: Vec[i64], src_base: i64, nwords: i64) {
    var w: i64 = 0
    while w < nwords {
        dst[dst_base + w] = dst[dst_base + w] | src[src_base + w]
        w += 1
    }
}

fn bs_copy_check_changed(mut dst: Vec[i64], dst_base: i64, src: Vec[i64], src_base: i64, nwords: i64) -> bool {
    var changed = false
    var w: i64 = 0
    while w < nwords {
        let nv = src[src_base + w]
        if dst[dst_base + w] != nv {
            dst[dst_base + w] = nv
            changed = true
        }
        w += 1
    }
    changed
}

// ===========================================================================
// 3. Shared Per-Function Dense Vreg Indexing
// ===========================================================================

fn own_get_lv(v: i64, mut v2l: Vec[i64], mut l2v: Vec[i64]) -> i64 {
    if v < 0 || v >= v2l.len() { return -1 }
    let ex = v2l[v]
    if ex >= 0 { return ex }
    let lv = l2v.len()
    v2l[v] = lv
    l2v.push(v)
    lv
}

fn own_emit_diag(code: str, msg: str, help: str, mut out_msgs: StrVec, emit_diags: bool) {
    out_msgs.push(str.concat(code, str.concat(": ", msg)))
    if emit_diags {
        if g_ast_inited == 0 { ast_init() }
        diag_error(code, msg, 0, 0, help)
    }
}

// Helper: packs `(a, b)` into one 64-bit HashMap key.
@inline
fn own_pack2(a: i64, b: i64) -> i64 {
    (a << 32) | (b & 0xFFFFFFFF)
}

// ===========================================================================
// 4. Check (a): Returning Pointers to Local Stack Allocas (`mir_stack_escape`)
// ===========================================================================

fn own_check_stack_escape(
    m: MirMod,
    fid: i64,
    fname: str,
    cfg: MirCfg,
    v2l: Vec[i64],
    n_lv: i64,
    lv_alloca: Vec[i64],
    lv_alloca_off: Vec[i64],
    mut out_msgs: StrVec,
    emit_diags: bool,
) -> i64 {
    if m.fn_ret_ty[fid] == MT_VOID { return 0 }
    let n_rpo = cfg.n_rpo

    // Collect `(alloca_id, offset)` slot keys that are loaded anywhere in `fid`.
    var skey_map = HashMap.with_capacity(16)
    var n_skeys: i64 = 0
    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == MOP_LOAD {
                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                if la >= 0 && lv_alloca[la] >= 0 {
                    let key = own_pack2(lv_alloca[la], lv_alloca_off[la] + m.in_imm[iid])
                    if !skey_map.contains(key) {
                        skey_map.insert(key, n_skeys)
                        n_skeys += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let nwords = if n_skeys == 0 { 1 } else { (n_skeys + 63) >> 6 }
    var out_slots = Vec[i64].zeroed(n_rpo * nwords)
    var cur_slots = Vec[i64].zeroed(nwords)
    var v_is_local = Vec[i64].zeroed(n_lv)

    var iter: i64 = 0
    var changed = true
    while changed && iter < MAX_DATAFLOW_ITERS {
        changed = false
        iter += 1
        r = 0
        while r < n_rpo {
            bs_zero_range(mut cur_slots, 0, nwords)
            let ps = cfg.pred_start[r]
            let pl = cfg.pred_len[r]
            var k: i64 = 0
            while k < pl {
                let p = cfg.preds[ps + k]
                bs_or_into(mut cur_slots, 0, out_slots, p * nwords, nwords)
                k += 1
            }

            let bb = cfg.rpo[r]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                let ldst = if dst >= 0 { v2l[dst] } else { -1 }

                if op == MOP_ALLOCA {
                    if ldst >= 0 && v_is_local[ldst] == 0 {
                        v_is_local[ldst] = 1
                        changed = true
                    }
                } else if op == MOP_COPY || op == MOP_LEA {
                    if ldst >= 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let nv = if la >= 0 { v_is_local[la] } else { 0 }
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_ADD {
                    if ldst >= 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let nv = (if la >= 0 { v_is_local[la] } else { 0 }) | (if lb >= 0 { v_is_local[lb] } else { 0 })
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_SUB {
                    if ldst >= 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let va = if la >= 0 { v_is_local[la] } else { 0 }
                        let vb = if lb >= 0 { v_is_local[lb] } else { 0 }
                        let nv = if va != 0 && vb == 0 { 1 } else { 0 }
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_SELECT {
                    if ldst >= 0 {
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                        let nv = (if lb >= 0 { v_is_local[lb] } else { 0 }) | (if lc >= 0 { v_is_local[lc] } else { 0 })
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_PHI {
                    if ldst >= 0 {
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        var nv: i64 = 0
                        var pi: i64 = 0
                        while pi < ln {
                            let av = m.aux_b[st + pi]
                            if av >= 0 && v_is_local[v2l[av]] != 0 {
                                nv = 1
                                break
                            }
                            pi += 1
                        }
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_LOAD {
                    if ldst >= 0 && n_skeys > 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        var nv: i64 = 0
                        if la >= 0 && lv_alloca[la] >= 0 {
                            let sk = skey_map.get_or(own_pack2(lv_alloca[la], lv_alloca_off[la] + m.in_imm[iid]), -1)
                            if sk >= 0 {
                                nv = bs_get(cur_slots, 0, sk)
                            }
                        }
                        if v_is_local[ldst] != nv {
                            v_is_local[ldst] = nv
                            changed = true
                        }
                    }
                } else if op == MOP_STORE {
                    if n_skeys > 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        if la >= 0 && lv_alloca[la] >= 0 {
                            let sk = skey_map.get_or(own_pack2(lv_alloca[la], lv_alloca_off[la] + m.in_imm[iid]), -1)
                            if sk >= 0 {
                                let bv = if lb >= 0 { v_is_local[lb] } else { 0 }
                                bs_assign(mut cur_slots, 0, sk, bv)
                            }
                        }
                    }
                }
                iid = m.in_next[iid]
            }

            if bs_copy_check_changed(mut out_slots, r * nwords, cur_slots, 0, nwords) {
                changed = true
            }
            r += 1
        }
    }

    // Converged check on every MOP_RET in `fid`.
    var errs: i64 = 0
    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        let term = m.bb_last[bb]
        if term >= 0 && m.in_op[term] == MOP_RET {
            let rv = m.in_a[term]
            if rv >= 0 && v_is_local[v2l[rv]] != 0 {
                errs += 1
                own_emit_diag(
                    "mir_stack_escape",
                    str.concat("function `", str.concat(fname, "` returns pointer derived from local stack allocation")),
                    "return an owned value or a reference borrowed from a caller parameter",
                    mut out_msgs,
                    emit_diags
                )
            }
        }
        r += 1
    }
    errs
}

// ===========================================================================
// 5. Check (b): Use-After-Free & Double-Free on MIR CFG
// ===========================================================================

fn own_is_mem_deref_op(op: i64) -> bool {
    op == MOP_LOAD || op == MOP_STORE || op == MOP_LOAD_IDX || op == MOP_STORE_IDX ||
        op == MOP_VLOAD || op == MOP_VSTORE ||
        (op >= MOP_ATOMIC_LOAD && op <= MOP_ATOMIC_XOR)
}

// Checks whether `free_iid` inside `bb` is followed in the same basic block
// by a nulling `store [slot_ai + 0], 0` before any conflicting load/deref.
fn own_bb_nulls_slot_after(
    m: MirMod,
    free_iid: i64,
    slot_ai: i64,
    v2l: Vec[i64],
    lv_alloca: Vec[i64],
    lv_alloca_off: Vec[i64],
    lv_is_zero: Vec[i64],
) -> bool {
    if slot_ai < 0 { return false }
    var cur = m.in_next[free_iid]
    while cur >= 0 {
        let op = m.in_op[cur]
        if op == MOP_STORE && m.in_imm[cur] == 0 {
            let la = if m.in_a[cur] >= 0 { v2l[m.in_a[cur]] } else { -1 }
            let lb = if m.in_b[cur] >= 0 { v2l[m.in_b[cur]] } else { -1 }
            if la >= 0 && lv_alloca[la] == slot_ai && lv_alloca_off[la] == 0 {
                return lb >= 0 && lv_is_zero[lb] != 0
            }
        } else if op == MOP_LOAD && m.in_imm[cur] == 0 {
            let la = if m.in_a[cur] >= 0 { v2l[m.in_a[cur]] } else { -1 }
            if la >= 0 && lv_alloca[la] == slot_ai && lv_alloca_off[la] == 0 {
                return false
            }
        }
        cur = m.in_next[cur]
    }
    false
}

fn own_check_uaf_double_free(
    m: MirMod,
    fname: str,
    cfg: MirCfg,
    fn_kind: Vec[i64],
    v2l: Vec[i64],
    n_lv: i64,
    n_allocas: i64,
    lv_alloca: Vec[i64],
    lv_alloca_off: Vec[i64],
    lv_is_zero: Vec[i64],
    lv_root: Vec[i64],
    lv_from_slot: Vec[i64],
    lv_derived: Vec[i64],
    mut out_msgs: StrVec,
    emit_diags: bool,
) -> i64 {
    let n_rpo = cfg.n_rpo

    // Step 1: Collect tracked freed-vreg targets and non-nulled freed-slot targets.
    var lv_to_fv = Vec[i64].with_capacity(n_lv)
    var i: i64 = 0
    while i < n_lv { lv_to_fv.push(-1); i += 1 }
    var n_fv: i64 = 0

    var ai_to_fs = Vec[i64].with_capacity(n_allocas)
    i = 0
    while i < n_allocas { ai_to_fs.push(-1); i += 1 }
    var n_fs: i64 = 0

    // Map free call iid -> 1 if its source slot is nulled later in the same BB.
    var free_nulls_slot = HashMap.with_capacity(16)

    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == MOP_CALL && m.in_aux_len[iid] >= 1 {
                let callee = m.in_imm[iid]
                if callee >= 0 && callee < fn_kind.len() && (fn_kind[callee] & OFN_FREE_PTR) != 0 {
                    let arg0_v = m.aux_a[m.in_aux_start[iid]]
                    if arg0_v >= 0 {
                        let l0 = v2l[arg0_v]
                        if lv_is_zero[l0] == 0 {
                            let root = lv_root[l0]
                            if lv_to_fv[root] < 0 {
                                lv_to_fv[root] = n_fv
                                n_fv += 1
                            }
                            let s_ai = lv_from_slot[l0]
                            if s_ai >= 0 {
                                if own_bb_nulls_slot_after(m, iid, s_ai, v2l, lv_alloca, lv_alloca_off, lv_is_zero) {
                                    free_nulls_slot.insert(iid, 1)
                                } else if ai_to_fs[s_ai] < 0 {
                                    ai_to_fs[s_ai] = n_fs
                                    n_fs += 1
                                }
                            } else if lv_alloca[l0] >= 0 && lv_alloca_off[l0] == 0 {
                                let dai = lv_alloca[l0]
                                if ai_to_fs[dai] < 0 {
                                    ai_to_fs[dai] = n_fs
                                    n_fs += 1
                                }
                            }
                        }
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    if n_fv == 0 && n_fs == 0 { return 0 }

    // Step 2: If any non-nulled freed slots exist, collect vregs that can load
    // or derive from those slots so cross-block uses of loaded dangling pointers
    // are tracked in the bitset too.
    var lv_to_tv = Vec[i64].with_capacity(n_lv)
    i = 0
    while i < n_lv { lv_to_tv.push(-1); i += 1 }
    var n_tv: i64 = 0

    if n_fs > 0 {
        var grow = true
        while grow {
            grow = false
            r = 0
            while r < n_rpo {
                let bb = cfg.rpo[r]
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let dst = m.in_dst[iid]
                    if dst >= 0 {
                        let ldst = v2l[dst]
                        if lv_to_tv[ldst] < 0 {
                            let op = m.in_op[iid]
                            var hit = false
                            if op == MOP_LOAD && m.in_imm[iid] == 0 {
                                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                                if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 && ai_to_fs[lv_alloca[la]] >= 0 {
                                    hit = true
                                }
                            } else if op == MOP_COPY || op == MOP_LEA {
                                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                                if la >= 0 && lv_to_tv[la] >= 0 { hit = true }
                            } else if op == MOP_ADD {
                                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                                let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                                if (la >= 0 && lv_to_tv[la] >= 0) || (lb >= 0 && lv_to_tv[lb] >= 0) { hit = true }
                            } else if op == MOP_SUB {
                                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                                let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                                if la >= 0 && lv_to_tv[la] >= 0 && (lb < 0 || lv_to_tv[lb] < 0) { hit = true }
                            } else if op == MOP_SELECT {
                                let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                                let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                                if (lb >= 0 && lv_to_tv[lb] >= 0) || (lc >= 0 && lv_to_tv[lc] >= 0) { hit = true }
                            } else if op == MOP_PHI {
                                let st = m.in_aux_start[iid]
                                let ln = m.in_aux_len[iid]
                                var pi: i64 = 0
                                while pi < ln {
                                    let av = m.aux_b[st + pi]
                                    if av >= 0 && lv_to_tv[v2l[av]] >= 0 { hit = true; break }
                                    pi += 1
                                }
                            }
                            if hit {
                                lv_to_tv[ldst] = n_tv
                                n_tv += 1
                                grow = true
                            }
                        }
                    }
                    iid = m.in_next[iid]
                }
                r += 1
            }
        }
    }

    let fs_base = n_fv
    let tv_base = n_fv + n_fs
    let nbits = n_fv + n_fs + n_tv
    let nwords = (nbits + 63) >> 6
    var out_bits = Vec[i64].zeroed(n_rpo * nwords)
    var cur = Vec[i64].zeroed(nwords)

    // Step 3: Forward CFG dataflow fixpoint.
    var iter: i64 = 0
    var changed = true
    while changed && iter < MAX_DATAFLOW_ITERS {
        changed = false
        iter += 1
        r = 0
        while r < n_rpo {
            bs_zero_range(mut cur, 0, nwords)
            let ps = cfg.pred_start[r]
            let pl = cfg.pred_len[r]
            var k: i64 = 0
            while k < pl {
                let p = cfg.preds[ps + k]
                bs_or_into(mut cur, 0, out_bits, p * nwords, nwords)
                k += 1
            }

            let bb = cfg.rpo[r]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                let ldst = if dst >= 0 { v2l[dst] } else { -1 }

                // Redefinition of a tracked SSA vreg clears its freed bit (vital for loops).
                if ldst >= 0 {
                    let fvi = lv_to_fv[ldst]
                    if fvi >= 0 { bs_clear(mut cur, 0, fvi) }
                }

                // Update tainted-from-freed-slot vreg bits.
                if ldst >= 0 && lv_to_tv[ldst] >= 0 {
                    let tvi = tv_base + lv_to_tv[ldst]
                    var tv_val: i64 = 0
                    if op == MOP_LOAD && m.in_imm[iid] == 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                            let fsi = ai_to_fs[lv_alloca[la]]
                            if fsi >= 0 { tv_val = bs_get(cur, 0, fs_base + fsi) }
                        }
                    } else if op == MOP_COPY || op == MOP_LEA {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        if la >= 0 && lv_to_tv[la] >= 0 { tv_val = bs_get(cur, 0, tv_base + lv_to_tv[la]) }
                    } else if op == MOP_ADD {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        if la >= 0 && lv_to_tv[la] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[la]) != 0 { tv_val = 1 }
                        if lb >= 0 && lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { tv_val = 1 }
                    } else if op == MOP_SUB {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        if la >= 0 && lv_to_tv[la] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[la]) != 0 &&
                            (lb < 0 || lv_to_tv[lb] < 0)
                        {
                            tv_val = 1
                        }
                    } else if op == MOP_SELECT {
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                        if lb >= 0 && lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { tv_val = 1 }
                        if lc >= 0 && lv_to_tv[lc] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lc]) != 0 { tv_val = 1 }
                    } else if op == MOP_PHI {
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        var pi: i64 = 0
                        while pi < ln {
                            let pbb = m.aux_a[st + pi]
                            let av = m.aux_b[st + pi]
                            let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                            if pr >= 0 && av >= 0 {
                                let lav = v2l[av]
                                if lv_to_tv[lav] >= 0 && bs_get(out_bits, pr * nwords, tv_base + lv_to_tv[lav]) != 0 {
                                    tv_val = 1
                                    break
                                }
                                let fvi = lv_to_fv[lv_derived[lav]]
                                if fvi >= 0 && bs_get(out_bits, pr * nwords, fvi) != 0 {
                                    tv_val = 1
                                    break
                                }
                            }
                            pi += 1
                        }
                    }
                    bs_assign(mut cur, 0, tvi, tv_val)
                }

                // Store into a tracked freed slot re-initializes or nulls it (clears freed bit),
                // unless storing a value that is itself already freed.
                if op == MOP_STORE && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                        let fsi = ai_to_fs[lv_alloca[la]]
                        if fsi >= 0 {
                            var val_freed: i64 = 0
                            if lb >= 0 && lv_is_zero[lb] == 0 {
                                let rfv = lv_to_fv[lv_derived[lb]]
                                if rfv >= 0 && bs_get(cur, 0, rfv) != 0 { val_freed = 1 }
                                if lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { val_freed = 1 }
                            }
                            bs_assign(mut cur, 0, fs_base + fsi, val_freed)
                        }
                    }
                } else if op == MOP_CALL {
                    let callee = m.in_imm[iid]
                    let ck = if callee >= 0 && callee < fn_kind.len() { fn_kind[callee] } else { 0 }
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    if (ck & OFN_FREE_PTR) != 0 && ln >= 1 {
                        let arg0_v = m.aux_a[st]
                        if arg0_v >= 0 {
                            let l0 = v2l[arg0_v]
                            if lv_is_zero[l0] == 0 {
                                let fvi = lv_to_fv[lv_root[l0]]
                                if fvi >= 0 { bs_set(mut cur, 0, fvi) }
                                let s_ai = lv_from_slot[l0]
                                if s_ai >= 0 {
                                    if !free_nulls_slot.contains(iid) {
                                        let fsi = ai_to_fs[s_ai]
                                        if fsi >= 0 { bs_set(mut cur, 0, fs_base + fsi) }
                                    }
                                } else if lv_alloca[l0] >= 0 && lv_alloca_off[l0] == 0 {
                                    let fsi = ai_to_fs[lv_alloca[l0]]
                                    if fsi >= 0 { bs_set(mut cur, 0, fs_base + fsi) }
                                }
                            }
                        }
                    } else if (ck & OFN_INIT_BUF) != 0 && ln >= 1 {
                        let arg0_v = m.aux_a[st]
                        if arg0_v >= 0 {
                            let l0 = v2l[arg0_v]
                            let fvi = lv_to_fv[lv_root[l0]]
                            if fvi >= 0 { bs_clear(mut cur, 0, fvi) }
                            if lv_alloca[l0] >= 0 {
                                let fsi = ai_to_fs[lv_alloca[l0]]
                                if fsi >= 0 { bs_clear(mut cur, 0, fs_base + fsi) }
                            }
                        }
                    } else {
                        // Passing a local alloca by address to a non-free call may re-initialize it.
                        var ai_idx: i64 = 0
                        while ai_idx < ln {
                            let av = m.aux_a[st + ai_idx]
                            if av >= 0 {
                                let lav = v2l[av]
                                if lv_alloca[lav] >= 0 && lv_alloca_off[lav] == 0 {
                                    let fsi = ai_to_fs[lv_alloca[lav]]
                                    if fsi >= 0 { bs_clear(mut cur, 0, fs_base + fsi) }
                                }
                            }
                            ai_idx += 1
                        }
                    }
                }
                iid = m.in_next[iid]
            }

            if bs_copy_check_changed(mut out_bits, r * nwords, cur, 0, nwords) {
                changed = true
            }
            r += 1
        }
    }

    // Step 4: Final verification pass over converged CFG states.
    var errs: i64 = 0
    r = 0
    while r < n_rpo {
        bs_zero_range(mut cur, 0, nwords)
        let ps = cfg.pred_start[r]
        let pl = cfg.pred_len[r]
        var k: i64 = 0
        while k < pl {
            let p = cfg.preds[ps + k]
            bs_or_into(mut cur, 0, out_bits, p * nwords, nwords)
            k += 1
        }

        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let dst = m.in_dst[iid]
            let ldst = if dst >= 0 { v2l[dst] } else { -1 }

            // Check uses BEFORE side effects of `iid`.
            if own_is_mem_deref_op(op) {
                let av = m.in_a[iid]
                if av >= 0 {
                    let la = v2l[av]
                    let is_direct_slot_rw = (op == MOP_LOAD || op == MOP_STORE) &&
                        m.in_imm[iid] == 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0
                    var uaf = false
                    let fvi = lv_to_fv[lv_derived[la]]
                    if fvi >= 0 && bs_get(cur, 0, fvi) != 0 { uaf = true }
                    if !is_direct_slot_rw && lv_to_tv[la] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[la]) != 0 { uaf = true }
                    if uaf {
                        errs += 1
                        own_emit_diag(
                            "mir_use_after_free",
                            str.concat("use of freed heap memory in function `", str.concat(fname, "`")),
                            "do not dereference a pointer after freeing it or re-initialize the slot before reuse",
                            mut out_msgs,
                            emit_diags
                        )
                    }
                }
            } else if op == MOP_MEMCPY || op == MOP_MEMMOVE || op == MOP_MEMSET {
                var check_v = m.in_a[iid]
                var pass_m: i64 = 0
                while pass_m < 2 {
                    if pass_m == 1 {
                        if op == MOP_MEMSET { break }
                        check_v = m.in_b[iid]
                    }
                    if check_v >= 0 {
                        let lv = v2l[check_v]
                        let fvi = lv_to_fv[lv_derived[lv]]
                        let bad = (fvi >= 0 && bs_get(cur, 0, fvi) != 0) ||
                            (lv_to_tv[lv] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lv]) != 0)
                        if bad {
                            errs += 1
                            own_emit_diag(
                                "mir_use_after_free",
                                str.concat("memory transfer on freed pointer in function `", str.concat(fname, "`")),
                                "ensure memory buffers remain live across copy/fill operations",
                                mut out_msgs,
                                emit_diags
                            )
                        }
                    }
                    pass_m += 1
                }
            } else if op == MOP_RET {
                let rv = m.in_a[iid]
                if rv >= 0 {
                    let lrv = v2l[rv]
                    let fvi = lv_to_fv[lv_derived[lrv]]
                    let bad = (fvi >= 0 && bs_get(cur, 0, fvi) != 0) ||
                        (lv_to_tv[lrv] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lrv]) != 0)
                    if bad {
                        errs += 1
                        own_emit_diag(
                            "mir_use_after_free",
                            str.concat("returning freed pointer from function `", str.concat(fname, "`")),
                            "do not free a value before returning it",
                            mut out_msgs,
                            emit_diags
                        )
                    }
                }
            } else if op == MOP_CALL {
                let callee = m.in_imm[iid]
                let ck = if callee >= 0 && callee < fn_kind.len() { fn_kind[callee] } else { 0 }
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                if (ck & OFN_FREE_PTR) != 0 && ln >= 1 {
                    let arg0_v = m.aux_a[st]
                    if arg0_v >= 0 {
                        let l0 = v2l[arg0_v]
                        if lv_is_zero[l0] == 0 {
                            var dfree = false
                            let fvi = lv_to_fv[lv_root[l0]]
                            if fvi >= 0 && bs_get(cur, 0, fvi) != 0 { dfree = true }
                            if lv_to_tv[l0] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[l0]) != 0 { dfree = true }
                            if lv_alloca[l0] >= 0 && lv_alloca_off[l0] == 0 {
                                let fsi = ai_to_fs[lv_alloca[l0]]
                                if fsi >= 0 && bs_get(cur, 0, fs_base + fsi) != 0 { dfree = true }
                            }
                            if dfree {
                                errs += 1
                                own_emit_diag(
                                    "mir_double_free",
                                    str.concat("double free of heap pointer in function `", str.concat(fname, "`")),
                                    "free each allocation at most once along every control-flow path",
                                    mut out_msgs,
                                    emit_diags
                                )
                            }
                        }
                    }
                } else if (ck & OFN_INIT_BUF) == 0 {
                    var ai_idx: i64 = 0
                    while ai_idx < ln {
                        let av = m.aux_a[st + ai_idx]
                        if av >= 0 {
                            let lav = v2l[av]
                            let fvi = lv_to_fv[lv_derived[lav]]
                            let bad = (fvi >= 0 && bs_get(cur, 0, fvi) != 0) ||
                                (lv_to_tv[lav] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lav]) != 0)
                            if bad {
                                errs += 1
                                own_emit_diag(
                                    "mir_use_after_free",
                                    str.concat("passing freed pointer to call in function `", str.concat(fname, "`")),
                                    "do not pass a value after freeing it",
                                    mut out_msgs,
                                    emit_diags
                                )
                            }
                        }
                        ai_idx += 1
                    }
                }
            }

            // Apply identical transfer update as fixpoint loop.
            if ldst >= 0 {
                let fvi = lv_to_fv[ldst]
                if fvi >= 0 { bs_clear(mut cur, 0, fvi) }
            }
            if ldst >= 0 && lv_to_tv[ldst] >= 0 {
                let tvi = tv_base + lv_to_tv[ldst]
                var tv_val: i64 = 0
                if op == MOP_LOAD && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                        let fsi = ai_to_fs[lv_alloca[la]]
                        if fsi >= 0 { tv_val = bs_get(cur, 0, fs_base + fsi) }
                    }
                } else if op == MOP_COPY || op == MOP_LEA {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 && lv_to_tv[la] >= 0 { tv_val = bs_get(cur, 0, tv_base + lv_to_tv[la]) }
                } else if op == MOP_ADD {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_to_tv[la] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[la]) != 0 { tv_val = 1 }
                    if lb >= 0 && lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { tv_val = 1 }
                } else if op == MOP_SUB {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_to_tv[la] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[la]) != 0 &&
                        (lb < 0 || lv_to_tv[lb] < 0)
                    {
                        tv_val = 1
                    }
                } else if op == MOP_SELECT {
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                    if lb >= 0 && lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { tv_val = 1 }
                    if lc >= 0 && lv_to_tv[lc] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lc]) != 0 { tv_val = 1 }
                } else if op == MOP_PHI {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var pi: i64 = 0
                    while pi < ln {
                        let pbb = m.aux_a[st + pi]
                        let av = m.aux_b[st + pi]
                        let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                        if pr >= 0 && av >= 0 {
                            let lav = v2l[av]
                            if lv_to_tv[lav] >= 0 && bs_get(out_bits, pr * nwords, tv_base + lv_to_tv[lav]) != 0 {
                                tv_val = 1
                                break
                            }
                            let fvi = lv_to_fv[lv_derived[lav]]
                            if fvi >= 0 && bs_get(out_bits, pr * nwords, fvi) != 0 {
                                tv_val = 1
                                break
                            }
                        }
                        pi += 1
                    }
                }
                bs_assign(mut cur, 0, tvi, tv_val)
            }
            if op == MOP_STORE && m.in_imm[iid] == 0 {
                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                    let fsi = ai_to_fs[lv_alloca[la]]
                    if fsi >= 0 {
                        var val_freed: i64 = 0
                        if lb >= 0 && lv_is_zero[lb] == 0 {
                            let rfv = lv_to_fv[lv_derived[lb]]
                            if rfv >= 0 && bs_get(cur, 0, rfv) != 0 { val_freed = 1 }
                            if lv_to_tv[lb] >= 0 && bs_get(cur, 0, tv_base + lv_to_tv[lb]) != 0 { val_freed = 1 }
                        }
                        bs_assign(mut cur, 0, fs_base + fsi, val_freed)
                    }
                }
            } else if op == MOP_CALL {
                let callee = m.in_imm[iid]
                let ck = if callee >= 0 && callee < fn_kind.len() { fn_kind[callee] } else { 0 }
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                if (ck & OFN_FREE_PTR) != 0 && ln >= 1 {
                    let arg0_v = m.aux_a[st]
                    if arg0_v >= 0 {
                        let l0 = v2l[arg0_v]
                        if lv_is_zero[l0] == 0 {
                            let fvi = lv_to_fv[lv_root[l0]]
                            if fvi >= 0 { bs_set(mut cur, 0, fvi) }
                            let s_ai = lv_from_slot[l0]
                            if s_ai >= 0 {
                                if !free_nulls_slot.contains(iid) {
                                    let fsi = ai_to_fs[s_ai]
                                    if fsi >= 0 { bs_set(mut cur, 0, fs_base + fsi) }
                                }
                            } else if lv_alloca[l0] >= 0 && lv_alloca_off[l0] == 0 {
                                let fsi = ai_to_fs[lv_alloca[l0]]
                                if fsi >= 0 { bs_set(mut cur, 0, fs_base + fsi) }
                            }
                        }
                    }
                } else if (ck & OFN_INIT_BUF) != 0 && ln >= 1 {
                    let arg0_v = m.aux_a[st]
                    if arg0_v >= 0 {
                        let l0 = v2l[arg0_v]
                        let fvi = lv_to_fv[lv_root[l0]]
                        if fvi >= 0 { bs_clear(mut cur, 0, fvi) }
                        if lv_alloca[l0] >= 0 {
                            let fsi = ai_to_fs[lv_alloca[l0]]
                            if fsi >= 0 { bs_clear(mut cur, 0, fs_base + fsi) }
                        }
                    }
                } else {
                    var ai_idx: i64 = 0
                    while ai_idx < ln {
                        let av = m.aux_a[st + ai_idx]
                        if av >= 0 {
                            let lav = v2l[av]
                            if lv_alloca[lav] >= 0 && lv_alloca_off[lav] == 0 {
                                let fsi = ai_to_fs[lv_alloca[lav]]
                                if fsi >= 0 { bs_clear(mut cur, 0, fs_base + fsi) }
                            }
                        }
                        ai_idx += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }
    errs
}

// ===========================================================================
// 6. Check (c): Container Borrow Invalidation on MIR CFG
// ===========================================================================

const CK_ALLOCA: i64 = 1
const CK_ARG: i64    = 2
const CK_HEAP: i64   = 3
const CK_SLOT: i64   = 4
const CK_FIELD: i64  = 5

fn own_intern_ckey(mut tbl: HashMap, mut next_id: Vec[i64], kind: i64, a: i64, b: i64) -> i64 {
    let packed = (kind << 56) | ((a & 0xFFFFFFF) << 28) | (b & 0xFFFFFFF)
    let ex = tbl.get_or(packed, -1)
    if ex >= 0 { return ex }
    let id = next_id[0]
    next_id[0] = id + 1
    tbl.insert(packed, id)
    id
}

fn own_check_container_borrows(
    m: MirMod,
    fname: str,
    cfg: MirCfg,
    fn_kind: Vec[i64],
    v2l: Vec[i64],
    n_lv: i64,
    n_allocas: i64,
    lv_alloca: Vec[i64],
    lv_alloca_off: Vec[i64],
    lv_is_zero: Vec[i64],
    mut out_msgs: StrVec,
    emit_diags: bool,
) -> i64 {
    let n_rpo = cfg.n_rpo

    // Step 1: Resolve canonical container identity (`lv_ckey`) for every pointer vreg.
    var ckey_tbl = HashMap.with_capacity(32)
    var ckey_next = Vec[i64].with_capacity(1)
    ckey_next.push(0)

    var lv_ckey = Vec[i64].with_capacity(n_lv)
    var i: i64 = 0
    while i < n_lv { lv_ckey.push(-1); i += 1 }

    var slot_ckey = Vec[i64].with_capacity(n_allocas)
    var slot_ckey_multi = Vec[i64].zeroed(n_allocas)
    i = 0
    while i < n_allocas { slot_ckey.push(-1); i += 1 }

    // Seed direct origins: ALLOCA, ARG, CALL results, and COPY chains.
    var pass_c: i64 = 0
    while pass_c < 3 {
        var r: i64 = 0
        while r < n_rpo {
            let bb = cfg.rpo[r]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                let ldst = if dst >= 0 { v2l[dst] } else { -1 }

                if op == MOP_ALLOCA && ldst >= 0 {
                    lv_ckey[ldst] = own_intern_ckey(mut ckey_tbl, mut ckey_next, CK_ALLOCA, lv_alloca[ldst], 0)
                } else if op == MOP_ARG && ldst >= 0 {
                    lv_ckey[ldst] = own_intern_ckey(mut ckey_tbl, mut ckey_next, CK_ARG, m.in_imm[iid], 0)
                } else if (op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT) && ldst >= 0 {
                    lv_ckey[ldst] = own_intern_ckey(mut ckey_tbl, mut ckey_next, CK_HEAP, iid, 0)
                } else if op == MOP_COPY && ldst >= 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 && lv_ckey[la] >= 0 { lv_ckey[ldst] = lv_ckey[la] }
                } else if op == MOP_STORE && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 && lb >= 0 && lv_is_zero[lb] == 0 {
                        let ai = lv_alloca[la]
                        let ck = lv_ckey[lb]
                        if ck >= 0 {
                            if slot_ckey[ai] < 0 {
                                slot_ckey[ai] = ck
                            } else if slot_ckey[ai] != ck {
                                slot_ckey_multi[ai] = 1
                            }
                        } else {
                            slot_ckey_multi[ai] = 1
                        }
                    }
                } else if op == MOP_LOAD && ldst >= 0 && pass_c > 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 {
                        if lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 && m.in_imm[iid] == 0 {
                            let ai = lv_alloca[la]
                            if slot_ckey_multi[ai] == 0 && slot_ckey[ai] >= 0 {
                                lv_ckey[ldst] = slot_ckey[ai]
                            } else {
                                lv_ckey[ldst] = own_intern_ckey(mut ckey_tbl, mut ckey_next, CK_SLOT, ai, 0)
                            }
                        } else if lv_ckey[la] >= 0 && m.in_imm[iid] >= 0 {
                            lv_ckey[ldst] = own_intern_ckey(mut ckey_tbl, mut ckey_next, CK_FIELD, lv_ckey[la], m.in_imm[iid])
                        }
                    }
                }
                iid = m.in_next[iid]
            }
            r += 1
        }
        pass_c += 1
    }

    // Step 2: Register ONLY containers actually passed as arg 0 to a realloc/free routine.
    var ckey_to_cid = HashMap.with_capacity(16)
    var n_conts: i64 = 0
    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == MOP_CALL && m.in_aux_len[iid] >= 1 {
                let callee = m.in_imm[iid]
                if callee >= 0 && callee < fn_kind.len() && (fn_kind[callee] & OFN_VEC_REALLOC) != 0 {
                    let arg0_v = m.aux_a[m.in_aux_start[iid]]
                    if arg0_v >= 0 {
                        let ck = lv_ckey[v2l[arg0_v]]
                        if ck >= 0 && !ckey_to_cid.contains(ck) && n_conts < MAX_TRACKED_CONTS {
                            ckey_to_cid.insert(ck, n_conts)
                            n_conts += 1
                        }
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    if n_conts == 0 { return 0 }

    // Step 3: Propagate buffer-borrow masks (`load [cid + 0]` -> COPY/LEA/ADD/SUB/PHI/SELECT/slot).
    var lv_bmask = Vec[i64].zeroed(n_lv)
    var lv_is_buf_load = Vec[i64].zeroed(n_lv)
    var slot_bmask = Vec[i64].zeroed(n_allocas)

    var grow = true
    var g_iter: i64 = 0
    while grow && g_iter < MAX_DATAFLOW_ITERS {
        grow = false
        g_iter += 1
        r = 0
        while r < n_rpo {
            let bb = cfg.rpo[r]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                let ldst = if dst >= 0 { v2l[dst] } else { -1 }

                if op == MOP_LOAD && ldst >= 0 && m.in_imm[iid] == 0 {
                    let ty = m.in_ty[iid]
                    if ty == MT_PTR || ty == MT_I64 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        if la >= 0 {
                            let ck = lv_ckey[la]
                            let cid = if ck >= 0 { ckey_to_cid.get_or(ck, -1) } else { -1 }
                            if cid >= 0 {
                                let nm = lv_bmask[ldst] | (1 << cid)
                                if nm != lv_bmask[ldst] || lv_is_buf_load[ldst] == 0 {
                                    lv_bmask[ldst] = nm
                                    lv_is_buf_load[ldst] = 1
                                    grow = true
                                }
                            } else if lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                                let sm = slot_bmask[lv_alloca[la]]
                                if sm != 0 {
                                    let nm = lv_bmask[ldst] | sm
                                    if nm != lv_bmask[ldst] {
                                        lv_bmask[ldst] = nm
                                        grow = true
                                    }
                                }
                            }
                        }
                    }
                } else if (op == MOP_COPY || op == MOP_LEA) && ldst >= 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 && lv_bmask[la] != 0 {
                        let nm = lv_bmask[ldst] | lv_bmask[la]
                        if nm != lv_bmask[ldst] { lv_bmask[ldst] = nm; grow = true }
                    }
                } else if op == MOP_ADD && ldst >= 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let mm = (if la >= 0 { lv_bmask[la] } else { 0 }) | (if lb >= 0 { lv_bmask[lb] } else { 0 })
                    if mm != 0 {
                        let nm = lv_bmask[ldst] | mm
                        if nm != lv_bmask[ldst] { lv_bmask[ldst] = nm; grow = true }
                    }
                } else if op == MOP_SUB && ldst >= 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let ma = if la >= 0 { lv_bmask[la] } else { 0 }
                    let mb = if lb >= 0 { lv_bmask[lb] } else { 0 }
                    if ma != 0 && mb == 0 {
                        let nm = lv_bmask[ldst] | ma
                        if nm != lv_bmask[ldst] { lv_bmask[ldst] = nm; grow = true }
                    }
                } else if op == MOP_SELECT && ldst >= 0 {
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                    let mm = (if lb >= 0 { lv_bmask[lb] } else { 0 }) | (if lc >= 0 { lv_bmask[lc] } else { 0 })
                    if mm != 0 {
                        let nm = lv_bmask[ldst] | mm
                        if nm != lv_bmask[ldst] { lv_bmask[ldst] = nm; grow = true }
                    }
                } else if op == MOP_PHI && ldst >= 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var mm: i64 = 0
                    var pi: i64 = 0
                    while pi < ln {
                        let av = m.aux_b[st + pi]
                        if av >= 0 { mm = mm | lv_bmask[v2l[av]] }
                        pi += 1
                    }
                    if mm != 0 {
                        let nm = lv_bmask[ldst] | mm
                        if nm != lv_bmask[ldst] { lv_bmask[ldst] = nm; grow = true }
                    }
                } else if op == MOP_STORE && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 && lb >= 0 && lv_bmask[lb] != 0 {
                        let ai = lv_alloca[la]
                        let nm = slot_bmask[ai] | lv_bmask[lb]
                        if nm != slot_bmask[ai] { slot_bmask[ai] = nm; grow = true }
                    }
                }
                iid = m.in_next[iid]
            }
            r += 1
        }
    }

    // Step 4: Index only buffer-derived vregs and borrow-holding slots.
    var lv_to_bv = Vec[i64].with_capacity(n_lv)
    var bv_mask = Vec[i64].with_capacity(16)
    i = 0
    while i < n_lv {
        if lv_bmask[i] != 0 {
            lv_to_bv.push(bv_mask.len())
            bv_mask.push(lv_bmask[i])
        } else {
            lv_to_bv.push(-1)
        }
        i += 1
    }
    let n_bv = bv_mask.len()
    if n_bv == 0 { return 0 }

    var ai_to_bs = Vec[i64].with_capacity(n_allocas)
    var bs_mask = Vec[i64].with_capacity(8)
    i = 0
    while i < n_allocas {
        if slot_bmask[i] != 0 {
            ai_to_bs.push(bs_mask.len())
            bs_mask.push(slot_bmask[i])
        } else {
            ai_to_bs.push(-1)
        }
        i += 1
    }
    let n_bs = bs_mask.len()

    let bs_inv_base = n_bv
    let bs_act_base = n_bv + n_bs
    let nbits = n_bv + n_bs * 2
    let nwords = (nbits + 63) >> 6

    // Precompute per-container invalidation masks for `bv` bits (O(1) OR on grow/free).
    var cid_bv_inv = Vec[i64].zeroed(n_conts * nwords)
    var bvi: i64 = 0
    while bvi < n_bv {
        let bm = bv_mask[bvi]
        var cid: i64 = 0
        while cid < n_conts {
            if (bm & (1 << cid)) != 0 {
                bs_set(mut cid_bv_inv, cid * nwords, bvi)
            }
            cid += 1
        }
        bvi += 1
    }

    var out_bits = Vec[i64].zeroed(n_rpo * nwords)
    var cur = Vec[i64].zeroed(nwords)

    // Step 5: Forward CFG dataflow fixpoint.
    var iter: i64 = 0
    var changed = true
    while changed && iter < MAX_DATAFLOW_ITERS {
        changed = false
        iter += 1
        r = 0
        while r < n_rpo {
            bs_zero_range(mut cur, 0, nwords)
            let ps = cfg.pred_start[r]
            let pl = cfg.pred_len[r]
            var k: i64 = 0
            while k < pl {
                let p = cfg.preds[ps + k]
                bs_or_into(mut cur, 0, out_bits, p * nwords, nwords)
                k += 1
            }

            let bb = cfg.rpo[r]
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                let ldst = if dst >= 0 { v2l[dst] } else { -1 }

                if ldst >= 0 && lv_to_bv[ldst] >= 0 {
                    let dbv = lv_to_bv[ldst]
                    if lv_is_buf_load[ldst] != 0 {
                        // Fresh load of current container data buffer -> VALID!
                        bs_clear(mut cur, 0, dbv)
                    } else if op == MOP_LOAD && m.in_imm[iid] == 0 {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        var iv: i64 = 0
                        if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                            let bsi = ai_to_bs[lv_alloca[la]]
                            if bsi >= 0 { iv = bs_get(cur, 0, bs_inv_base + bsi) }
                        }
                        bs_assign(mut cur, 0, dbv, iv)
                    } else if op == MOP_COPY || op == MOP_LEA {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let iv = if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }
                        bs_assign(mut cur, 0, dbv, iv)
                    } else if op == MOP_ADD {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let iv = (if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }) |
                            (if lb >= 0 && lv_to_bv[lb] >= 0 { bs_get(cur, 0, lv_to_bv[lb]) } else { 0 })
                        bs_assign(mut cur, 0, dbv, iv)
                    } else if op == MOP_SUB {
                        let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                        let iv = if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }
                        bs_assign(mut cur, 0, dbv, iv)
                    } else if op == MOP_SELECT {
                        let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                        let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                        let iv = (if lb >= 0 && lv_to_bv[lb] >= 0 { bs_get(cur, 0, lv_to_bv[lb]) } else { 0 }) |
                            (if lc >= 0 && lv_to_bv[lc] >= 0 { bs_get(cur, 0, lv_to_bv[lc]) } else { 0 })
                        bs_assign(mut cur, 0, dbv, iv)
                    } else if op == MOP_PHI {
                        // Path-sensitive PHI merge: inspect each incoming value in its predecessor's out-state!
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        var iv: i64 = 0
                        var pi: i64 = 0
                        while pi < ln {
                            let pbb = m.aux_a[st + pi]
                            let av = m.aux_b[st + pi]
                            let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                            if pr >= 0 && av >= 0 {
                                let abv = lv_to_bv[v2l[av]]
                                if abv >= 0 && bs_get(out_bits, pr * nwords, abv) != 0 {
                                    iv = 1
                                    break
                                }
                            }
                            pi += 1
                        }
                        bs_assign(mut cur, 0, dbv, iv)
                    }
                }

                if op == MOP_STORE && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                        let bsi = ai_to_bs[lv_alloca[la]]
                        if bsi >= 0 {
                            if lb >= 0 && lv_to_bv[lb] >= 0 {
                                bs_set(mut cur, 0, bs_act_base + bsi)
                                bs_assign(mut cur, 0, bs_inv_base + bsi, bs_get(cur, 0, lv_to_bv[lb]))
                            } else {
                                bs_clear(mut cur, 0, bs_act_base + bsi)
                                bs_clear(mut cur, 0, bs_inv_base + bsi)
                            }
                        }
                    }
                } else if op == MOP_CALL && m.in_aux_len[iid] >= 1 {
                    let callee = m.in_imm[iid]
                    if callee >= 0 && callee < fn_kind.len() && (fn_kind[callee] & OFN_VEC_REALLOC) != 0 {
                        let arg0_v = m.aux_a[m.in_aux_start[iid]]
                        if arg0_v >= 0 {
                            let ck = lv_ckey[v2l[arg0_v]]
                            let cid = if ck >= 0 { ckey_to_cid.get_or(ck, -1) } else { -1 }
                            if cid >= 0 {
                                bs_or_into(mut cur, 0, cid_bv_inv, cid * nwords, nwords)
                                var bsi: i64 = 0
                                while bsi < n_bs {
                                    if (bs_mask[bsi] & (1 << cid)) != 0 && bs_get(cur, 0, bs_act_base + bsi) != 0 {
                                        bs_set(mut cur, 0, bs_inv_base + bsi)
                                    }
                                    bsi += 1
                                }
                            }
                        }
                    }
                }
                iid = m.in_next[iid]
            }

            if bs_copy_check_changed(mut out_bits, r * nwords, cur, 0, nwords) {
                changed = true
            }
            r += 1
        }
    }

    // Step 6: Final converged verification pass — flag derefs/returns/calls using invalidated borrows.
    var errs: i64 = 0
    r = 0
    while r < n_rpo {
        bs_zero_range(mut cur, 0, nwords)
        let ps = cfg.pred_start[r]
        let pl = cfg.pred_len[r]
        var k: i64 = 0
        while k < pl {
            let p = cfg.preds[ps + k]
            bs_or_into(mut cur, 0, out_bits, p * nwords, nwords)
            k += 1
        }

        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let dst = m.in_dst[iid]
            let ldst = if dst >= 0 { v2l[dst] } else { -1 }

            // Check uses BEFORE updating state.
            if own_is_mem_deref_op(op) {
                let av = m.in_a[iid]
                if av >= 0 {
                    let abv = lv_to_bv[v2l[av]]
                    if abv >= 0 && bs_get(cur, 0, abv) != 0 {
                        errs += 1
                        own_emit_diag(
                            "mir_borrow_invalidated",
                            str.concat("use of invalidated container element pointer after reallocation/free in function `", str.concat(fname, "`")),
                            "copy the element value out or re-index the container after mutating it",
                            mut out_msgs,
                            emit_diags
                        )
                    }
                }
            } else if op == MOP_MEMCPY || op == MOP_MEMMOVE || op == MOP_MEMSET {
                var check_v = m.in_a[iid]
                var pm: i64 = 0
                while pm < 2 {
                    if pm == 1 {
                        if op == MOP_MEMSET { break }
                        check_v = m.in_b[iid]
                    }
                    if check_v >= 0 {
                        let abv = lv_to_bv[v2l[check_v]]
                        if abv >= 0 && bs_get(cur, 0, abv) != 0 {
                            errs += 1
                            own_emit_diag(
                                "mir_borrow_invalidated",
                                str.concat("memory transfer using invalidated container buffer pointer in function `", str.concat(fname, "`")),
                                "reload the container buffer pointer after reallocation",
                                mut out_msgs,
                                emit_diags
                            )
                        }
                    }
                    pm += 1
                }
            } else if op == MOP_RET {
                let rv = m.in_a[iid]
                if rv >= 0 {
                    let abv = lv_to_bv[v2l[rv]]
                    if abv >= 0 && bs_get(cur, 0, abv) != 0 {
                        errs += 1
                        own_emit_diag(
                            "mir_borrow_invalidated",
                            str.concat("returning invalidated container element pointer from function `", str.concat(fname, "`")),
                            "return an owned value instead of a reference into a local or reallocated container",
                            mut out_msgs,
                            emit_diags
                        )
                    }
                }
            } else if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var ai_idx: i64 = 0
                while ai_idx < ln {
                    let av = m.aux_a[st + ai_idx]
                    if av >= 0 {
                        let abv = lv_to_bv[v2l[av]]
                        if abv >= 0 && bs_get(cur, 0, abv) != 0 {
                            errs += 1
                            own_emit_diag(
                                "mir_borrow_invalidated",
                                str.concat("passing invalidated container element pointer to call in function `", str.concat(fname, "`")),
                                "finish using element references before mutating or freeing the container",
                                mut out_msgs,
                                emit_diags
                            )
                        }
                    }
                    ai_idx += 1
                }
            }

            // Apply identical transfer update as fixpoint loop.
            if ldst >= 0 && lv_to_bv[ldst] >= 0 {
                let dbv = lv_to_bv[ldst]
                if lv_is_buf_load[ldst] != 0 {
                    bs_clear(mut cur, 0, dbv)
                } else if op == MOP_LOAD && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    var iv: i64 = 0
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                        let bsi = ai_to_bs[lv_alloca[la]]
                        if bsi >= 0 { iv = bs_get(cur, 0, bs_inv_base + bsi) }
                    }
                    bs_assign(mut cur, 0, dbv, iv)
                } else if op == MOP_COPY || op == MOP_LEA {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let iv = if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }
                    bs_assign(mut cur, 0, dbv, iv)
                } else if op == MOP_ADD {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let iv = (if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }) |
                        (if lb >= 0 && lv_to_bv[lb] >= 0 { bs_get(cur, 0, lv_to_bv[lb]) } else { 0 })
                    bs_assign(mut cur, 0, dbv, iv)
                } else if op == MOP_SUB {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    let iv = if la >= 0 && lv_to_bv[la] >= 0 { bs_get(cur, 0, lv_to_bv[la]) } else { 0 }
                    bs_assign(mut cur, 0, dbv, iv)
                } else if op == MOP_SELECT {
                    let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                    let lc = if m.in_c[iid] >= 0 { v2l[m.in_c[iid]] } else { -1 }
                    let iv = (if lb >= 0 && lv_to_bv[lb] >= 0 { bs_get(cur, 0, lv_to_bv[lb]) } else { 0 }) |
                        (if lc >= 0 && lv_to_bv[lc] >= 0 { bs_get(cur, 0, lv_to_bv[lc]) } else { 0 })
                    bs_assign(mut cur, 0, dbv, iv)
                } else if op == MOP_PHI {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var iv: i64 = 0
                    var pi: i64 = 0
                    while pi < ln {
                        let pbb = m.aux_a[st + pi]
                        let av = m.aux_b[st + pi]
                        let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                        if pr >= 0 && av >= 0 {
                            let abv = lv_to_bv[v2l[av]]
                            if abv >= 0 && bs_get(out_bits, pr * nwords, abv) != 0 {
                                iv = 1
                                break
                            }
                        }
                        pi += 1
                    }
                    bs_assign(mut cur, 0, dbv, iv)
                }
            }
            if op == MOP_STORE && m.in_imm[iid] == 0 {
                let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                let lb = if m.in_b[iid] >= 0 { v2l[m.in_b[iid]] } else { -1 }
                if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                    let bsi = ai_to_bs[lv_alloca[la]]
                    if bsi >= 0 {
                        if lb >= 0 && lv_to_bv[lb] >= 0 {
                            bs_set(mut cur, 0, bs_act_base + bsi)
                            bs_assign(mut cur, 0, bs_inv_base + bsi, bs_get(cur, 0, lv_to_bv[lb]))
                        } else {
                            bs_clear(mut cur, 0, bs_act_base + bsi)
                            bs_clear(mut cur, 0, bs_inv_base + bsi)
                        }
                    }
                }
            } else if op == MOP_CALL && m.in_aux_len[iid] >= 1 {
                let callee = m.in_imm[iid]
                if callee >= 0 && callee < fn_kind.len() && (fn_kind[callee] & OFN_VEC_REALLOC) != 0 {
                    let arg0_v = m.aux_a[m.in_aux_start[iid]]
                    if arg0_v >= 0 {
                        let ck = lv_ckey[v2l[arg0_v]]
                        let cid = if ck >= 0 { ckey_to_cid.get_or(ck, -1) } else { -1 }
                        if cid >= 0 {
                            bs_or_into(mut cur, 0, cid_bv_inv, cid * nwords, nwords)
                            var bsi: i64 = 0
                            while bsi < n_bs {
                                if (bs_mask[bsi] & (1 << cid)) != 0 && bs_get(cur, 0, bs_act_base + bsi) != 0 {
                                    bs_set(mut cur, 0, bs_inv_base + bsi)
                                }
                                bsi += 1
                            }
                        }
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }
    errs
}

// ===========================================================================
// 7. Per-Function Driver & Public Module Entry Points
// ===========================================================================

fn own_check_fn(
    m: MirMod,
    fid: i64,
    fn_kind: Vec[i64],
    op_tbl: Bytes,
    mut v2l: Vec[i64],
    mut l2v: Vec[i64],
    mut out_msgs: StrVec,
    emit_diags: bool,
) -> i64 {
    if m.fn_entry_bb[fid] < 0 { return 0 }
    if (fn_kind[fid] & OFN_IS_RT) != 0 { return 0 }

    // Fast linear pre-scan across live blocks to check which passes apply.
    var has_alloca = false
    var has_ret_val = false
    var has_free = false
    var has_vec_realloc = false

    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_ALLOCA {
                    has_alloca = true
                } else if op == MOP_RET && m.in_a[iid] >= 0 {
                    has_ret_val = true
                } else if op == MOP_CALL {
                    let callee = m.in_imm[iid]
                    if callee >= 0 && callee < fn_kind.len() {
                        let ck = fn_kind[callee]
                        if (ck & OFN_FREE_PTR) != 0 { has_free = true }
                        if (ck & OFN_VEC_REALLOC) != 0 { has_vec_realloc = true }
                    }
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }

    let need_escape = has_alloca && has_ret_val && m.fn_ret_ty[fid] != MT_VOID
    if !need_escape && !has_free && !has_vec_realloc { return 0 }

    let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
    if cfg.n_rpo == 0 { return 0 }

    // Assign compact local vreg IDs `0..n_lv-1` over reachable instructions.
    l2v.clear()
    var r: i64 = 0
    while r < cfg.n_rpo {
        let rbb = cfg.rpo[r]
        var iid = m.bb_first[rbb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let dst = m.in_dst[iid]
            if dst >= 0 { let _ = own_get_lv(dst, mut v2l, mut l2v) }
            let mask = op_tbl[op] & 15
            if (mask & 1) != 0 && m.in_a[iid] >= 0 { let _ = own_get_lv(m.in_a[iid], mut v2l, mut l2v) }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 { let _ = own_get_lv(m.in_b[iid], mut v2l, mut l2v) }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 { let _ = own_get_lv(m.in_c[iid], mut v2l, mut l2v) }
            if (mask & 8) != 0 {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var k: i64 = 0
                if op == MOP_PHI {
                    while k < ln {
                        if m.aux_b[st + k] >= 0 { let _ = own_get_lv(m.aux_b[st + k], mut v2l, mut l2v) }
                        k += 1
                    }
                } else {
                    while k < ln {
                        if m.aux_a[st + k] >= 0 { let _ = own_get_lv(m.aux_a[st + k], mut v2l, mut l2v) }
                        k += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let n_lv = l2v.len()
    var lv_alloca = Vec[i64].with_capacity(n_lv)
    var lv_alloca_off = Vec[i64].zeroed(n_lv)
    var lv_is_zero = Vec[i64].zeroed(n_lv)
    var lv_root = Vec[i64].with_capacity(n_lv)
    var lv_from_slot = Vec[i64].with_capacity(n_lv)
    var lv_derived = Vec[i64].with_capacity(n_lv)

    var li: i64 = 0
    while li < n_lv {
        lv_alloca.push(-1)
        lv_root.push(li)
        lv_from_slot.push(-1)
        lv_derived.push(li)
        li += 1
    }

    // Build local alloca indices, zero constants, copy roots, and slot origins in RPO order.
    var n_allocas: i64 = 0
    r = 0
    while r < cfg.n_rpo {
        let rbb = cfg.rpo[r]
        var iid = m.bb_first[rbb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let dst = m.in_dst[iid]
            if dst >= 0 {
                let ldst = v2l[dst]
                if op == MOP_ALLOCA {
                    lv_alloca[ldst] = n_allocas
                    lv_alloca_off[ldst] = 0
                    n_allocas += 1
                } else if op == MOP_CONST_I64 && m.in_imm[iid] == 0 {
                    lv_is_zero[ldst] = 1
                } else if op == MOP_COPY {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 {
                        lv_is_zero[ldst] = lv_is_zero[la]
                        lv_alloca[ldst] = lv_alloca[la]
                        lv_alloca_off[ldst] = lv_alloca_off[la]
                        lv_root[ldst] = lv_root[la]
                        lv_from_slot[ldst] = lv_from_slot[la]
                        lv_derived[ldst] = lv_derived[la]
                    }
                } else if op == MOP_LEA {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 {
                        lv_derived[ldst] = lv_derived[la]
                        if m.in_b[iid] < 0 {
                            if lv_alloca[la] >= 0 {
                                lv_alloca[ldst] = lv_alloca[la]
                                lv_alloca_off[ldst] = lv_alloca_off[la] + m.in_imm[iid]
                            }
                            if m.in_imm[iid] == 0 {
                                lv_root[ldst] = lv_root[la]
                                lv_from_slot[ldst] = lv_from_slot[la]
                            }
                        }
                    }
                } else if op == MOP_LOAD && m.in_imm[iid] == 0 {
                    let la = if m.in_a[iid] >= 0 { v2l[m.in_a[iid]] } else { -1 }
                    if la >= 0 && lv_alloca[la] >= 0 && lv_alloca_off[la] == 0 {
                        lv_from_slot[ldst] = lv_alloca[la]
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let fname = m.fn_names.get(fid)
    var errs: i64 = 0

    if need_escape && n_allocas > 0 {
        errs += own_check_stack_escape(m, fid, fname, cfg, v2l, n_lv, lv_alloca, lv_alloca_off, mut out_msgs, emit_diags)
    }
    if has_free {
        errs += own_check_uaf_double_free(
            m, fname, cfg, fn_kind, v2l, n_lv, n_allocas,
            lv_alloca, lv_alloca_off, lv_is_zero, lv_root, lv_from_slot, lv_derived,
            mut out_msgs, emit_diags
        )
    }
    if has_vec_realloc {
        errs += own_check_container_borrows(
            m, fname, cfg, fn_kind, v2l, n_lv, n_allocas,
            lv_alloca, lv_alloca_off, lv_is_zero,
            mut out_msgs, emit_diags
        )
    }

    // Reset module-wide `v2l` entries touched by `fid` in O(n_lv).
    li = 0
    while li < n_lv {
        v2l[l2v[li]] = -1
        li += 1
    }
    errs
}

fn own_run_module(m: MirMod, mut out_msgs: StrVec, emit_diags: bool) -> i64 {
    let nfns = m.fn_names.len()
    if nfns == 0 { return 0 }

    var fn_kind = Vec[i64].with_capacity(nfns)
    var fid: i64 = 0
    while fid < nfns {
        fn_kind.push(own_classify_fn(m.fn_names.get(fid)))
        fid += 1
    }

    let op_tbl = mir_op_mask_table()
    let nv = m.vreg_ty.len()
    var v2l = Vec[i64].with_capacity(nv)
    var vi: i64 = 0
    while vi < nv {
        v2l.push(-1)
        vi += 1
    }
    var l2v = Vec[i64].with_capacity(256)

    var total_errs: i64 = 0
    fid = 0
    while fid < nfns {
        total_errs += own_check_fn(m, fid, fn_kind, op_tbl, mut v2l, mut l2v, mut out_msgs, emit_diags)
        fid += 1
    }
    total_errs
}

/// Pure MIR ownership & borrow verifier returning all violation diagnostics as a `StrVec`
/// without mutating global compiler diagnostic state.
pub fn mir_own_verify(m: MirMod) -> StrVec {
    var msgs = StrVec.new()
    let _ = own_run_module(m, mut msgs, false)
    msgs
}

/// Runs the CFG/MIR ownership & borrow safety pass over `m`, emitting `diag_error(...)`
/// for every confirmed violation and returning the total error count.
pub fn mir_check_ownership(m: MirMod) -> i64 {
    var msgs = StrVec.new()
    own_run_module(m, mut msgs, true)
}
